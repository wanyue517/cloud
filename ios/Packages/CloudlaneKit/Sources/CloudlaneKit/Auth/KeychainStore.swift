import Foundation
import Security

/// 统一 Keychain 存取封装（自动兼容无 AppGroup 免费自签与有 AppGroup 扩展共享）
public final class KeychainStore: @unchecked Sendable {
    public static let shared = KeychainStore()

    private let service = "com.wanyue.cloudlane.keychain"

    private init() {}

    public enum Key: String {
        case accessToken = "cloudlane.accessToken"
        case refreshToken = "cloudlane.refreshToken"
        case vaultBiometricCredential = "cloudlane.vault.biometricCredential"
        case deviceId = "cloudlane.deviceId"
    }

    public func string(for key: Key) -> String? {
        guard let data = data(for: key.rawValue) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ value: String, for key: Key, requireBiometry: Bool = false) throws {
        guard let data = value.data(using: .utf8) else { return }
        try set(data, for: key.rawValue, requireBiometry: requireBiometry)
    }

    public func remove(_ key: Key) {
        delete(account: key.rawValue)
    }

    /// 获取或生成一个持久化的设备唯一标识（用于私密空间生物识别凭据绑定）
    public func getOrCreateDeviceId() -> String {
        if let existing = string(for: .deviceId), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString.lowercased()
        try? set(fresh, for: .deviceId)
        return fresh
    }

    // MARK: - Low-level Keychain

    private func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if CloudlaneConfig.isAppGroupEnabled {
            query[kSecAttrAccessGroup as String] = CloudlaneConfig.appGroupIdentifier
        }
        return query
    }

    private func data(for account: String) -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func set(_ data: Data, for account: String, requireBiometry: Bool) throws {
        delete(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        if requireBiometry {
            var error: Unmanaged<CFError>?
            if let access = SecAccessControlCreateWithFlags(
                nil,
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                .biometryCurrentSet,
                &error
            ) {
                query[kSecAttrAccessControl as String] = access
            } else {
                query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CloudlaneError.keychainError(status)
        }
    }

    private func delete(account: String) {
        let query = baseQuery(account: account)
        SecItemDelete(query as CFDictionary)
    }
}
