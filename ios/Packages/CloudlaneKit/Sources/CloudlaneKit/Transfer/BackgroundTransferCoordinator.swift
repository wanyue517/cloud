import Foundation

/// 系统级后台托管传输协调器（URLSessionConfiguration.background）
/// - 锁屏、切后台、甚至 App 被系统内存回收后仍由 nsurlsessiond 持续上传
/// - 使用 uploadTask(with:fromFile:) 从磁盘流式发送，4K 大视频内存占用恒定 < 20MB
public final class BackgroundTransferCoordinator: NSObject, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    public static let shared = BackgroundTransferCoordinator()

    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<Void, Error>] = [:]
    private var progressHandlers: [Int: @Sendable (Int64, Int64) -> Void] = [:]
    private var tempFiles: [Int: URL] = [:]
    private var backgroundCompletionHandler: (() -> Void)?

    private lazy var wifiOnlySession: URLSession = makeSession(
        identifier: CloudlaneConfig.backgroundSessionIdentifier + ".wifi",
        allowsExpensive: false
    )

    private lazy var anyNetworkSession: URLSession = makeSession(
        identifier: CloudlaneConfig.backgroundSessionIdentifier + ".any",
        allowsExpensive: true
    )

    private override init() {
        super.init()
    }

    private func makeSession(identifier: String, allowsExpensive: Bool) -> URLSession {
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.allowsExpensiveNetworkAccess = allowsExpensive
        config.allowsConstrainedNetworkAccess = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// 供 AppDelegate 转发 `application(_:handleEventsForBackgroundURLSession:completionHandler:)`
    public func registerBackgroundCompletionHandler(_ handler: @escaping () -> Void, for identifier: String) {
        lock.lock()
        backgroundCompletionHandler = handler
        lock.unlock()
        // 触发懒加载确保对应的 URLSession 实例已挂载 delegate
        if identifier.hasSuffix(".wifi") {
            _ = wifiOnlySession
        } else {
            _ = anyNetworkSession
        }
    }

    /// 从磁盘分片文件通过后台托管会话流式 PUT 上传（发送完毕自动清理临时分片文件，实时回调字节进度）
    public func uploadPartFile(
        to url: URL,
        method: String = "PUT",
        headers: [String: String]? = nil,
        fileURL: URL,
        wifiOnly: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        var request = URLRequest(url: url, timeoutInterval: 300)
        request.httpMethod = method
        headers?.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        let session = wifiOnly ? wifiOnlySession : anyNetworkSession
        let task = session.uploadTask(with: request, fromFile: fileURL)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                continuations[task.taskIdentifier] = continuation
                if let onProgress {
                    progressHandlers[task.taskIdentifier] = onProgress
                }
                tempFiles[task.taskIdentifier] = fileURL
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: - URLSessionTaskDelegate

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        lock.lock()
        let handler = progressHandlers[task.taskIdentifier]
        lock.unlock()
        handler?(totalBytesSent, totalBytesExpectedToSend)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = continuations.removeValue(forKey: task.taskIdentifier)
        progressHandlers.removeValue(forKey: task.taskIdentifier)
        let tempFile = tempFiles.removeValue(forKey: task.taskIdentifier)
        lock.unlock()

        if let tempFile {
            try? FileManager.default.removeItem(at: tempFile)
        }

        guard let continuation else { return }

        if let error {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                continuation.resume(throwing: CancellationError())
            } else {
                continuation.resume(throwing: CloudlaneError.networkError(error.localizedDescription))
            }
            return
        }

        if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            continuation.resume(throwing: CloudlaneError.networkError("文件上传失败（HTTP \(http.statusCode)）"))
            return
        }

        continuation.resume()
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock()
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        lock.unlock()
        if let handler {
            DispatchQueue.main.async { handler() }
        }
    }
}
