import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 全局配置与构建 Profile 适配（兼容免费自签 sideload 与完整扩展 full 模式）
public enum CloudlaneConfig {
    public static let bundleIdentifier = "com.wanyue.cloudlane"
    public static let appGroupIdentifier = "group.com.wanyue.cloudlane"
    public static let backgroundSessionIdentifier = "com.wanyue.cloudlane.transfer.background"
    public static let backupProcessingTaskId = "com.wanyue.cloudlane.photo-backup.processing"
    public static let backupRefreshTaskId = "com.wanyue.cloudlane.photo-backup.refresh"

    /// 是否启用了 App Group（在 full Profile 编译时由宏 CLOUDLANE_EXTENSIONS_ENABLED 控制）
    public static var isAppGroupEnabled: Bool {
        #if CLOUDLANE_EXTENSIONS_ENABLED
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) != nil
        #else
        return false
        #endif
    }

    /// 共享 UserDefaults：有 App Group 时与 Extensions 共享，自签模式自动回退 standard
    public static var sharedDefaults: UserDefaults {
        if isAppGroupEnabled, let suite = UserDefaults(suiteName: appGroupIdentifier) {
            return suite
        }
        return .standard
    }

    /// 共享持久化根目录（离线文件、缓存索引、传输队列元数据）
    public static var sharedContainerURL: URL {
        if isAppGroupEnabled,
           let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) {
            return groupURL
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    public static var cachesDirectoryURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    public static func currentDeviceName() async -> String {
        #if canImport(UIKit)
        return await MainActor.run { UIDevice.current.name }
        #else
        return Host.current().localizedName ?? "iOS Device"
        #endif
    }
}

/// 服务器地址持久化管理（所有模块唯一来源）
public final class ServerConfigStore: @unchecked Sendable {
    public static let shared = ServerConfigStore()

    private let key = "cloudlane.serverBaseURL"
    private let historyKey = "cloudlane.serverHistory"
    private let lock = NSLock()

    private init() {}

    /// 规范化后的服务端根地址（不含尾部 `/` 与 `/api`），例如 `https://cloud.example.com`
    public var serverBaseURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let raw = CloudlaneConfig.sharedDefaults.string(forKey: key),
              let normalized = Self.normalizeServerURL(raw) else {
            return nil
        }
        return normalized
    }

    /// API 根地址：`<serverBaseURL>/api`
    public var apiBaseURL: URL? {
        serverBaseURL?.appendingPathComponent("api")
    }

    public var history: [String] {
        lock.lock()
        defer { lock.unlock() }
        return CloudlaneConfig.sharedDefaults.stringArray(forKey: historyKey) ?? []
    }

    @discardableResult
    public func save(rawURL: String) throws -> URL {
        guard let url = Self.normalizeServerURL(rawURL) else {
            throw CloudlaneError.invalidServerURL("请输入有效的 http:// 或 https:// 服务器地址")
        }
        lock.lock()
        defer { lock.unlock() }
        let value = url.absoluteString
        CloudlaneConfig.sharedDefaults.set(value, forKey: key)
        var list = CloudlaneConfig.sharedDefaults.stringArray(forKey: historyKey) ?? []
        list.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }
        list.insert(value, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        CloudlaneConfig.sharedDefaults.set(list, forKey: historyKey)
        return url
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        CloudlaneConfig.sharedDefaults.removeObject(forKey: key)
    }

    /// 将相对路径（如 `/api/v1/...`）或绝对地址解析为完整 URL
    public func resolveAssetURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed), direct.scheme != nil {
            return direct
        }
        guard let base = serverBaseURL else { return nil }
        let path = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        return URL(string: path, relativeTo: base)?.absoluteURL
    }

    public static func normalizeServerURL(_ input: String) -> URL? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.lowercased().hasSuffix("/api") {
            trimmed = String(trimmed.dropLast(4))
        }
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        return components.url
    }
}
