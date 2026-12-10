import Foundation

public struct APIRequestOptions: Sendable {
    public var query: [String: String?]
    public var headers: [String: String]
    public var skipAuth: Bool
    public var skipRefresh: Bool
    public var privateSpaceId: String?
    public var timeout: TimeInterval

    public init(
        query: [String: String?] = [:],
        headers: [String: String] = [:],
        skipAuth: Bool = false,
        skipRefresh: Bool = false,
        privateSpaceId: String? = nil,
        timeout: TimeInterval = 30
    ) {
        self.query = query
        self.headers = headers
        self.skipAuth = skipAuth
        self.skipRefresh = skipRefresh
        self.privateSpaceId = privateSpaceId
        self.timeout = timeout
    }
}

/// 唯一网络客户端 actor（主 App 与所有 Extensions 共享）
/// - 统一解包 `R<T>`
/// - 同源安全校验（绝不向预签名 OSS/R2 URL 泄露 JWT）
/// - 401 自动单飞刷新并重试一次
/// - 自动注入 `X-Client-Type: IOS`、`X-Device-Name` 与 `X-Private-Token`
public actor APIClient {
    public static let shared = APIClient()

    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            config.waitsForConnectivity = true
            self.session = URLSession(configuration: config)
        }
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    // MARK: - Public Typed Methods

    public func get<T: Decodable>(_ path: String, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "GET", path: path, body: nil as EmptyBody?, options: options)
    }

    public func post<T: Decodable, B: Encodable>(_ path: String, body: B? = nil, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "POST", path: path, body: body, options: options)
    }

    public func post<T: Decodable>(_ path: String, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "POST", path: path, body: nil as EmptyBody?, options: options)
    }

    public func put<T: Decodable, B: Encodable>(_ path: String, body: B? = nil, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "PUT", path: path, body: body, options: options)
    }

    public func put<T: Decodable>(_ path: String, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "PUT", path: path, body: nil as EmptyBody?, options: options)
    }

    public func patch<T: Decodable, B: Encodable>(_ path: String, body: B? = nil, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "PATCH", path: path, body: body, options: options)
    }

    public func delete<T: Decodable>(_ path: String, options: APIRequestOptions = .init()) async throws -> T {
        try await sendJSON(method: "DELETE", path: path, body: nil as EmptyBody?, options: options)
    }

    public func postVoid<B: Encodable>(_ path: String, body: B? = nil, options: APIRequestOptions = .init()) async throws {
        let _: EmptyData = try await sendJSON(method: "POST", path: path, body: body, options: options)
    }

    public func postVoid(_ path: String, options: APIRequestOptions = .init()) async throws {
        let _: EmptyData = try await sendJSON(method: "POST", path: path, body: nil as EmptyBody?, options: options)
    }

    public func putVoid<B: Encodable>(_ path: String, body: B? = nil, options: APIRequestOptions = .init()) async throws {
        let _: EmptyData = try await sendJSON(method: "PUT", path: path, body: body, options: options)
    }

    public func putVoid(_ path: String, options: APIRequestOptions = .init()) async throws {
        let _: EmptyData = try await sendJSON(method: "PUT", path: path, body: nil as EmptyBody?, options: options)
    }

    public func deleteVoid(_ path: String, options: APIRequestOptions = .init()) async throws {
        let _: EmptyData = try await sendJSON(method: "DELETE", path: path, body: nil as EmptyBody?, options: options)
    }

    /// 下载二进制内容到 Data（小文件/缩略图）；大文件走 `downloadToFile` 或 `TransferEngine`
    public func downloadData(_ path: String, options: APIRequestOptions = .init()) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await performRaw(method: "GET", path: path, bodyData: nil, contentType: nil, options: options, retried: false)
        try validateBinaryEnvelopeIfNeeded(data: data, response: response)
        return (data, response)
    }

    /// 流式下载到本地临时文件（避免大文件撑爆内存）
    public func downloadToFile(_ path: String, options: APIRequestOptions = .init()) async throws -> (URL, HTTPURLResponse) {
        var request = try await buildRequest(method: "GET", path: path, bodyData: nil, contentType: nil, options: options)
        request.timeoutInterval = max(options.timeout, 300)
        let (tempURL, resp) = try await session.download(for: request)
        guard let http = resp as? HTTPURLResponse else {
            throw CloudlaneError.networkError("无效的 HTTP 响应")
        }
        if http.statusCode == 401, !options.skipRefresh {
            if let _ = try? await refreshToken(),
               var retryReq = try? await buildRequest(method: "GET", path: path, bodyData: nil, contentType: nil, options: options) {
                retryReq.timeoutInterval = max(options.timeout, 300)
                let (retryURL, retryResp) = try await session.download(for: retryReq)
                guard let retryHTTP = retryResp as? HTTPURLResponse else {
                    throw CloudlaneError.networkError("无效的 HTTP 响应")
                }
                guard (200..<300).contains(retryHTTP.statusCode) else {
                    throw CloudlaneError.apiError(code: retryHTTP.statusCode, message: "文件下载失败（HTTP \(retryHTTP.statusCode)）", httpStatus: retryHTTP.statusCode)
                }
                return (retryURL, retryHTTP)
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CloudlaneError.apiError(code: http.statusCode, message: "文件下载失败（HTTP \(http.statusCode)）", httpStatus: http.statusCode)
        }
        return (tempURL, http)
    }

    /// Multipart 表单上传（用于分片上传与头像上传）
    public func uploadMultipart<T: Decodable>(
        method: String = "POST",
        path: String,
        fieldName: String = "file",
        filename: String,
        mimeType: String = "application/octet-stream",
        fileData: Data,
        extraFields: [String: String] = [:],
        options: APIRequestOptions = .init()
    ) async throws -> T {
        let boundary = "CloudlaneBoundary-\(UUID().uuidString)"
        var body = Data()
        for (key, value) in extraFields {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        let (data, response) = try await performRaw(
            method: method,
            path: path,
            bodyData: body,
            contentType: "multipart/form-data; boundary=\(boundary)",
            options: options,
            retried: false
        )
        return try decodeEnvelope(T.self, from: data, httpStatus: response.statusCode)
    }

    /// 主动静默续登（App 启动或回到前台时调用）
    public func keepSessionAliveIfNeeded() async {
        guard await TokenCoordinator.shared.needsKeepAliveRefresh() else { return }
        _ = try? await refreshToken()
    }

    // MARK: - Internal Request Pipeline

    private struct EmptyBody: Encodable {}

    private func sendJSON<T: Decodable, B: Encodable>(
        method: String,
        path: String,
        body: B?,
        options: APIRequestOptions
    ) async throws -> T {
        let bodyData: Data?
        if let body {
            bodyData = try encoder.encode(body)
        } else {
            bodyData = nil
        }
        let (data, response) = try await performRaw(
            method: method,
            path: path,
            bodyData: bodyData,
            contentType: bodyData != nil ? "application/json; charset=utf-8" : nil,
            options: options,
            retried: false
        )
        return try decodeEnvelope(T.self, from: data, httpStatus: response.statusCode)
    }

    private func performRaw(
        method: String,
        path: String,
        bodyData: Data?,
        contentType: String?,
        options: APIRequestOptions,
        retried: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        let request = try await buildRequest(
            method: method,
            path: path,
            bodyData: bodyData,
            contentType: contentType,
            options: options
        )
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CloudlaneError.cancelled
        } catch {
            throw CloudlaneError.networkError("网络请求失败：\(error.localizedDescription)")
        }

        guard let http = response as? HTTPURLResponse else {
            throw CloudlaneError.networkError("无效的服务端响应")
        }

        // 401 单飞刷新并最多重试一次
        if http.statusCode == 401, !options.skipRefresh, !retried {
            if let _ = try? await refreshToken() {
                return try await performRaw(
                    method: method,
                    path: path,
                    bodyData: bodyData,
                    contentType: contentType,
                    options: options,
                    retried: true
                )
            } else {
                await MainActor.run {
                    Task { await SessionManager.shared.markUnauthenticated() }
                }
                throw CloudlaneError.unauthorized("登录已过期，请重新登录")
            }
        }

        if let spaceId = extractSpaceId(from: path, fallback: options.privateSpaceId) {
            await TokenCoordinator.shared.touchPrivateToken(for: spaceId)
        }

        return (data, http)
    }

    private func buildRequest(
        method: String,
        path: String,
        bodyData: Data?,
        contentType: String?,
        options: APIRequestOptions
    ) async throws -> URLRequest {
        guard let apiBase = ServerConfigStore.shared.apiBaseURL else {
            throw CloudlaneError.notConfigured
        }
        let normalizedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var components = URLComponents(url: apiBase.appendingPathComponent(normalizedPath), resolvingAgainstBaseURL: false)
        if !options.query.isEmpty {
            components?.queryItems = options.query.compactMap { key, value in
                guard let value else { return nil }
                return URLQueryItem(name: key, value: value)
            }
        }
        guard let url = components?.url else {
            throw CloudlaneError.invalidServerURL("无法构建请求地址：\(path)")
        }

        var request = URLRequest(url: url, timeoutInterval: options.timeout)
        request.httpMethod = method
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("IOS", forHTTPHeaderField: "X-Client-Type")
        let deviceName = await CloudlaneConfig.currentDeviceName()
        request.setValue(deviceName, forHTTPHeaderField: "X-Device-Name")
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let trusted = isTrustedOrigin(url: url, expectedBase: apiBase)
        if trusted && !options.skipAuth, let token = await TokenCoordinator.shared.accessToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if trusted && options.headers["X-Private-Token"] == nil {
            let spaceId = extractSpaceId(from: path, fallback: options.privateSpaceId)
            if let pt = await TokenCoordinator.shared.privateToken(for: spaceId) {
                request.setValue(pt, forHTTPHeaderField: "X-Private-Token")
            }
        }

        for (k, v) in options.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        return request
    }

    private func refreshToken() async throws -> String? {
        try await TokenCoordinator.shared.refreshAccessTokenSingleFlight { refreshToken in
            let options = APIRequestOptions(
                headers: [
                    "X-Requested-With": "Cloudlane",
                    "X-Refresh-Token": refreshToken
                ],
                skipAuth: true,
                skipRefresh: true,
                timeout: 20
            )
            let resp: RefreshTokenResponse = try await self.post("/v1/auth/refresh", options: options)
            return (resp.accessToken, resp.refreshToken)
        }
    }

    private func decodeEnvelope<T: Decodable>(_ type: T.Type, from data: Data, httpStatus: Int) throws -> T {
        if data.isEmpty, T.self == EmptyData.self, (200..<300).contains(httpStatus) {
            return EmptyData() as! T
        }
        do {
            let envelope = try decoder.decode(APIEnvelope<T>.self, from: data)
            if envelope.code != 0 {
                if httpStatus == 401 {
                    throw CloudlaneError.unauthorized(envelope.msg ?? "未授权")
                }
                if httpStatus == 423 || envelope.code == 42300 {
                    throw CloudlaneError.privateSpaceLocked(envelope.msg ?? "私密空间已锁定")
                }
                throw CloudlaneError.apiError(code: envelope.code, message: envelope.msg ?? "请求失败", httpStatus: httpStatus)
            }
            if let value = envelope.data {
                return value
            }
            if T.self == EmptyData.self {
                return EmptyData() as! T
            }
            throw CloudlaneError.decodingError("响应 data 字段为空")
        } catch let err as CloudlaneError {
            throw err
        } catch {
            if !(200..<300).contains(httpStatus) {
                throw CloudlaneError.apiError(code: httpStatus, message: "服务端返回 HTTP \(httpStatus)", httpStatus: httpStatus)
            }
            throw CloudlaneError.decodingError(error.localizedDescription)
        }
    }

    private func validateBinaryEnvelopeIfNeeded(data: Data, response: HTTPURLResponse) throws {
        let ct = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if ct.contains("application/json") {
            if let envelope = try? decoder.decode(APIEnvelope<EmptyData>.self, from: data), envelope.code != 0 {
                throw CloudlaneError.apiError(code: envelope.code, message: envelope.msg ?? "文件下载失败", httpStatus: response.statusCode)
            }
        }
        if !(200..<300).contains(response.statusCode) {
            throw CloudlaneError.apiError(code: response.statusCode, message: "文件请求失败（HTTP \(response.statusCode)）", httpStatus: response.statusCode)
        }
    }

    private func isTrustedOrigin(url: URL, expectedBase: URL) -> Bool {
        url.scheme?.lowercased() == expectedBase.scheme?.lowercased()
            && url.host?.lowercased() == expectedBase.host?.lowercased()
            && url.port == expectedBase.port
    }

    private func extractSpaceId(from path: String, fallback: String?) -> String? {
        if let match = path.firstMatch(of: /\/v1\/spaces\/(\d+)\b/) {
            return String(match.1)
        }
        return fallback
    }
}
