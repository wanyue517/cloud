import Foundation

public struct SSEEvent: Sendable {
    public let name: String
    public let data: String
}

/// 认证 Server-Sent Events 订阅客户端（支持指数退避自动重连）
public actor SSEClient {
    private var task: Task<Void, Never>?

    public init() {}

    public func subscribe(
        path: String,
        onEvent: @escaping @Sendable (SSEEvent) async -> Void
    ) {
        stop()
        task = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                do {
                    try await self?.streamOnce(path: path, onEvent: onEvent, resetAttempt: { attempt = 0 })
                } catch {
                    // 断线后按指数退避重连，上限 30s
                }
                if Task.isCancelled { break }
                let delaySeconds = min(30.0, pow(2.0, Double(min(attempt, 5))))
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    private func streamOnce(
        path: String,
        onEvent: @escaping @Sendable (SSEEvent) async -> Void,
        resetAttempt: () -> Void
    ) async throws {
        guard let apiBase = ServerConfigStore.shared.apiBaseURL,
              let token = await TokenCoordinator.shared.accessToken() else {
            throw CloudlaneError.unauthorized("缺少访问令牌")
        }
        let normalized = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let url = apiBase.appendingPathComponent(normalized)
        var request = URLRequest(url: url, timeoutInterval: 3600)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("IOS", forHTTPHeaderField: "X-Client-Type")

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CloudlaneError.networkError("SSE 连接失败")
        }
        resetAttempt()

        var eventName = "message"
        var dataLines: [String] = []
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            if line.hasPrefix("event:") {
                let name = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                eventName = name.isEmpty ? "message" : name
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            } else if line.isEmpty {
                if !dataLines.isEmpty {
                    let event = SSEEvent(name: eventName, data: dataLines.joined(separator: "\n"))
                    await onEvent(event)
                }
                eventName = "message"
                dataLines.removeAll(keepingCapacity: true)
            }
        }
    }
}
