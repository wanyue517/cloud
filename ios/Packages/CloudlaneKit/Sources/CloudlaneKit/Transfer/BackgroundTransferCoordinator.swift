import Foundation

/// 高速磁盘流式上传协调器
/// - 前台使用高速 `URLSessionConfiguration.default` + `uploadTask(with:fromFile:)`，避免 `nsurlsessiond` 后台限速与 80–90% 卡顿，同时保持 < 20MB 内存占用
/// - 真正处于后台任务时可按需切到 `URLSessionConfiguration.background` 托管传输
public final class BackgroundTransferCoordinator: NSObject, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    public static let shared = BackgroundTransferCoordinator()

    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<Void, Error>] = [:]
    private var progressHandlers: [Int: @Sendable (Int64, Int64) -> Void] = [:]
    private var tempFiles: [Int: URL] = [:]
    private var backgroundCompletionHandler: (() -> Void)?

    /// 前台高速流式会话（不经 nsurlsessiond 限速，跑满上行带宽）
    private lazy var foregroundFastSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// 后台托管会话（仅用于真正切后台/BGTask 场景）
    private lazy var backgroundSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: CloudlaneConfig.backgroundSessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private override init() {
        super.init()
    }

    public func registerBackgroundCompletionHandler(_ handler: @escaping () -> Void, for identifier: String) {
        lock.lock()
        backgroundCompletionHandler = handler
        lock.unlock()
        _ = backgroundSession
    }

    /// 从磁盘分片文件流式 PUT 上传（前台走高速直连，后台走系统托管，实时回调字节进度）
    public func uploadPartFile(
        to url: URL,
        method: String = "PUT",
        headers: [String: String]? = nil,
        fileURL: URL,
        wifiOnly: Bool = false,
        useBackgroundSession: Bool = false,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws {
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = method
        request.allowsExpensiveNetworkAccess = !wifiOnly
        headers?.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        let session = useBackgroundSession ? backgroundSession : foregroundFastSession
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
