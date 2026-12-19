import Foundation
import LocalAuthentication
import Observation

/// 统一错误模型
public enum CloudlaneError: LocalizedError, Sendable {
    case invalidServerURL(String)
    case notConfigured
    case unauthorized(String)
    case privateSpaceLocked(String)
    case apiError(code: Int, message: String, httpStatus: Int?)
    case decodingError(String)
    case networkError(String)
    case cancelled
    case keychainError(OSStatus)
    case fileSystemError(String)
    case biometricUnavailable(String)
    case biometricFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL(let msg): return msg
        case .notConfigured: return "请先配置云盘服务器地址"
        case .unauthorized(let msg): return msg.isEmpty ? "登录已过期，请重新登录" : msg
        case .privateSpaceLocked(let msg): return msg.isEmpty ? "私密空间已锁定，请先解锁" : msg
        case .apiError(_, let msg, _): return msg.isEmpty ? "请求失败" : msg
        case .decodingError(let msg): return "数据解析失败：\(msg)"
        case .networkError(let msg): return msg
        case .cancelled: return "操作已取消"
        case .keychainError(let status): return "安全存储操作失败（\(status)）"
        case .fileSystemError(let msg): return msg
        case .biometricUnavailable(let msg): return msg
        case .biometricFailed(let msg): return msg
        }
    }
}

/// 并发安全的单飞 Token 与私密空间令牌协调器（主 App + Extensions 共享）
public actor TokenCoordinator {
    public static let shared = TokenCoordinator()

    private struct PrivateTokenEntry {
        let token: String
        var expiresAt: Date
        let idleMinutes: Int
    }

    private var refreshTask: Task<String?, Error>?
    private var vaultToken: PrivateTokenEntry?
    private var spaceTokens: [String: PrivateTokenEntry] = [:]
    private var trackedPrivateSpaces: Set<String> = []
    private let lastRefreshKey = "cloudlane.lastSessionRefreshAt"

    public init() {}

    public func accessToken() -> String? {
        KeychainStore.shared.string(for: .accessToken)
    }

    public func refreshToken() -> String? {
        KeychainStore.shared.string(for: .refreshToken)
    }

    public func saveTokens(accessToken: String, refreshToken: String?) throws {
        try KeychainStore.shared.set(accessToken, for: .accessToken)
        if let refreshToken, !refreshToken.isEmpty {
            try KeychainStore.shared.set(refreshToken, for: .refreshToken)
        }
        CloudlaneConfig.sharedDefaults.set(Date().timeIntervalSince1970, forKey: lastRefreshKey)
    }

    public func clearAllTokens() {
        KeychainStore.shared.remove(.accessToken)
        KeychainStore.shared.remove(.refreshToken)
        CloudlaneConfig.sharedDefaults.removeObject(forKey: lastRefreshKey)
        clearPrivateTokens()
    }

    // MARK: - JWT Freshness

    public static func isJWTFresh(_ token: String?, minRemainingSeconds: TimeInterval = 30) -> Bool {
        guard let token, !token.isEmpty else { return false }
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return true }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let payloadData = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let exp = json["exp"] as? TimeInterval else {
            return true
        }
        return Date(timeIntervalSince1970: exp) > Date().addingTimeInterval(minRemainingSeconds)
    }

    // MARK: - Single-flight Refresh

    /// 单飞刷新锁：并发 401 或前后台同时触发时只执行一次 `/v1/auth/refresh`，避免 RefreshToken 被误吊销
    public func refreshAccessTokenSingleFlight(
        executor: @escaping @Sendable (String) async throws -> (accessToken: String, refreshToken: String?)
    ) async throws -> String? {
        if let existing = refreshTask {
            return try await existing.value
        }
        let task = Task<String?, Error> {
            guard let currentRefresh = KeychainStore.shared.string(for: .refreshToken),
                  !currentRefresh.isEmpty else {
                return nil
            }
            let result = try await executor(currentRefresh)
            try self.saveTokens(accessToken: result.accessToken, refreshToken: result.refreshToken)
            return result.accessToken
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    /// 主动静默续登：7 天滑动窗口内超过 minInterval（默认 6 小时）自动静默刷新
    public func needsKeepAliveRefresh(minInterval: TimeInterval = 6 * 60 * 60) -> Bool {
        guard refreshToken() != nil else { return false }
        let last = CloudlaneConfig.sharedDefaults.double(forKey: lastRefreshKey)
        let elapsed = Date().timeIntervalSince1970 - last
        if let token = accessToken(), Self.isJWTFresh(token, minRemainingSeconds: 60), elapsed < minInterval {
            return false
        }
        return true
    }

    // MARK: - Private Space / Vault Token

    public func trackPrivateSpace(_ spaceId: String) {
        trackedPrivateSpaces.insert(spaceId)
    }

    public func isTrackedPrivateSpace(_ spaceId: String) -> Bool {
        trackedPrivateSpaces.contains(spaceId)
    }

    public func setVaultToken(_ token: String, idleMinutes: Int) {
        vaultToken = PrivateTokenEntry(
            token: token,
            expiresAt: Date().addingTimeInterval(TimeInterval(max(1, idleMinutes) * 60)),
            idleMinutes: max(1, idleMinutes)
        )
    }

    public func setPrivateSpaceToken(_ token: String, for spaceId: String, idleMinutes: Int) {
        trackedPrivateSpaces.insert(spaceId)
        spaceTokens[spaceId] = PrivateTokenEntry(
            token: token,
            expiresAt: Date().addingTimeInterval(TimeInterval(max(1, idleMinutes) * 60)),
            idleMinutes: max(1, idleMinutes)
        )
    }

    public func privateToken(for spaceId: String?) -> String? {
        let now = Date()
        if let spaceId, let entry = spaceTokens[spaceId] {
            if entry.expiresAt > now {
                return entry.token
            }
            spaceTokens.removeValue(forKey: spaceId)
        }
        if let vault = vaultToken {
            if vault.expiresAt > now {
                return vault.token
            }
            vaultToken = nil
        }
        return nil
    }

    public func touchPrivateToken(for spaceId: String?) {
        let now = Date()
        if let spaceId, var entry = spaceTokens[spaceId], entry.expiresAt > now {
            entry.expiresAt = now.addingTimeInterval(TimeInterval(entry.idleMinutes * 60))
            spaceTokens[spaceId] = entry
        }
        if var vault = vaultToken, vault.expiresAt > now {
            vault.expiresAt = now.addingTimeInterval(TimeInterval(vault.idleMinutes * 60))
            vaultToken = vault
        }
    }

    public func clearPrivateTokens() {
        vaultToken = nil
        spaceTokens.removeAll()
    }

    public func hasActiveVaultToken() -> Bool {
        guard let vault = vaultToken else { return false }
        return vault.expiresAt > Date()
    }
}

/// 生物识别（Face ID / Touch ID）封装
public enum BiometricAuth {
    public struct Availability: Sendable {
        public let isAvailable: Bool
        public let label: String
        public let isFaceID: Bool
    }

    public static func checkAvailability() -> Availability {
        let context = LAContext()
        var error: NSError?
        let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID:
            return Availability(isAvailable: available, label: "面容 ID", isFaceID: true)
        case .touchID:
            return Availability(isAvailable: available, label: "触控 ID", isFaceID: false)
        case .opticID:
            return Availability(isAvailable: available, label: "虹膜 ID", isFaceID: false)
        default:
            return Availability(isAvailable: false, label: "不支持", isFaceID: false)
        }
    }

    public static func evaluate(reason: String, allowPasscodeFallback: Bool = true) async throws {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = allowPasscodeFallback
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics
        guard context.canEvaluatePolicy(policy, error: &error) else {
            throw CloudlaneError.biometricUnavailable(error?.localizedDescription ?? "当前设备不支持生物识别")
        }
        do {
            let success = try await context.evaluatePolicy(policy, localizedReason: reason)
            guard success else {
                throw CloudlaneError.biometricFailed("身份验证未通过")
            }
        } catch let authError {
            throw CloudlaneError.biometricFailed(authError.localizedDescription)
        }
    }
}

/// 全局应用会话状态（SwiftUI 响应式绑定）
@MainActor
@Observable
public final class SessionManager {
    public static let shared = SessionManager()

    public enum AuthState: Equatable {
        case needsServerConfig
        case unauthenticated
        case authenticated
    }

    public private(set) var authState: AuthState = .needsServerConfig
    public var currentUser: UserProfile? {
        didSet {
            if let uid = currentUser?.id, !uid.isEmpty {
                CloudlaneConfig.sharedDefaults.set(uid, forKey: "cloudlane.lastUserId")
            }
        }
    }
    public var lastKnownUserId: String? {
        let uid = CloudlaneConfig.sharedDefaults.string(forKey: "cloudlane.lastUserId")
        return (uid?.isEmpty == false) ? uid : nil
    }
    public var isVaultUnlocked: Bool = false
    public var isAppLocked: Bool = false

    public var appStartupLockEnabled: Bool {
        get { CloudlaneConfig.sharedDefaults.bool(forKey: "cloudlane.security.startupLock") }
        set { CloudlaneConfig.sharedDefaults.set(newValue, forKey: "cloudlane.security.startupLock") }
    }

    public var backgroundBlurEnabled: Bool {
        get { CloudlaneConfig.sharedDefaults.object(forKey: "cloudlane.security.bgBlur") as? Bool ?? true }
        set { CloudlaneConfig.sharedDefaults.set(newValue, forKey: "cloudlane.security.bgBlur") }
    }

    public var vaultIdleMinutes: Int {
        get {
            let v = CloudlaneConfig.sharedDefaults.integer(forKey: "cloudlane.security.vaultIdleMinutes")
            return v > 0 ? v : 15
        }
        set { CloudlaneConfig.sharedDefaults.set(newValue, forKey: "cloudlane.security.vaultIdleMinutes") }
    }

    private init() {
        bootstrap()
    }

    public func bootstrap() {
        guard ServerConfigStore.shared.serverBaseURL != nil else {
            authState = .needsServerConfig
            return
        }
        let hasToken = KeychainStore.shared.string(for: .accessToken) != nil
            || KeychainStore.shared.string(for: .refreshToken) != nil
        authState = hasToken ? .authenticated : .unauthenticated
        if authState == .authenticated && appStartupLockEnabled {
            isAppLocked = true
        }
    }

    public func markServerConfigured() {
        let hasToken = KeychainStore.shared.string(for: .accessToken) != nil
            || KeychainStore.shared.string(for: .refreshToken) != nil
        authState = hasToken ? .authenticated : .unauthenticated
    }

    public func markAuthenticated(user: UserProfile? = nil) {
        if let user { currentUser = user }
        authState = .authenticated
    }

    public func markUnauthenticated() async {
        await TokenCoordinator.shared.clearAllTokens()
        CloudlaneConfig.sharedDefaults.removeObject(forKey: "cloudlane.lastUserId")
        currentUser = nil
        isVaultUnlocked = false
        isAppLocked = false
        authState = ServerConfigStore.shared.serverBaseURL == nil ? .needsServerConfig : .unauthenticated
    }

    public func unlockAppIfNeeded() async throws {
        guard isAppLocked else { return }
        try await BiometricAuth.evaluate(reason: "验证身份以解锁挽月云盘")
        isAppLocked = false
    }
}
