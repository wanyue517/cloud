import Foundation

public struct OfflineFileRecord: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(spaceId)_\(nodeId)_\(versionId ?? "current")" }
    public let spaceId: String
    public let nodeId: String
    public let versionId: String?
    public let name: String
    public let mimeType: String
    public let size: Int64
    public let relativePath: String
    public let savedAt: Date

    public func toDriveNode() -> DriveNode {
        DriveNode(
            id: nodeId,
            spaceId: spaceId,
            name: name,
            nodeType: .file,
            size: size,
            mimeType: mimeType,
            currentVersionId: versionId
        )
    }
}

/// 唯一本地缓存与离线文件管理器（离线文件、QuickLook 预览、音频/视频缓存、FileProvider 共享）
public final class OfflineCacheStore: @unchecked Sendable {
    public static let shared = OfflineCacheStore()

    private let fm = FileManager.default
    private let lock = NSLock()
    private let indexFileName = "offline-index.json"
    private let trimLock = NSLock()
    private let trimQueue = DispatchQueue(label: "cloudlane.preview.trim", qos: .utility)
    private var trimPending = false

    private init() {
        try? fm.createDirectory(at: offlineRootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: previewCacheRootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbCacheRootURL, withIntermediateDirectories: true)
        scheduleCacheTrim()
    }

    public var offlineRootURL: URL {
        CloudlaneConfig.sharedContainerURL.appendingPathComponent("OfflineFiles", isDirectory: true)
    }

    public var previewCacheRootURL: URL {
        CloudlaneConfig.cachesDirectoryURL.appendingPathComponent("PreviewCache", isDirectory: true)
    }

    public var thumbCacheRootURL: URL {
        CloudlaneConfig.cachesDirectoryURL.appendingPathComponent("ThumbCache", isDirectory: true)
    }

    public func localURL(for node: DriveNode, versionId: String? = nil, offline: Bool) -> URL {
        let base = offline ? offlineRootURL : previewCacheRootURL
        let folder = base.appendingPathComponent("\(node.spaceId)_\(node.id)_\(versionId ?? "latest")", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = node.name.replacingOccurrences(of: "/", with: "_")
        return folder.appendingPathComponent(safeName.isEmpty ? "file.bin" : safeName)
    }

    public func existingFileURL(for node: DriveNode, versionId: String? = nil) -> URL? {
        let offlineURL = localURL(for: node, versionId: versionId, offline: true)
        if fm.fileExists(atPath: offlineURL.path) { return offlineURL }
        let previewURL = localURL(for: node, versionId: versionId, offline: false)
        if fm.fileExists(atPath: previewURL.path) { return previewURL }
        return nil
    }

    public func commitDownloadedFile(tempURL: URL, destinationURL: URL) throws {
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)
        if destinationURL.standardizedFileURL.path.hasPrefix(previewCacheRootURL.standardizedFileURL.path + "/") {
            scheduleCacheTrim()
        }
    }

    public func saveOfflineRecord(node: DriveNode, versionId: String? = nil, fileURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        var list = loadRecordsUnlocked()
        let rel = fileURL.path.replacingOccurrences(of: offlineRootURL.path, with: "")
        let record = OfflineFileRecord(
            spaceId: node.spaceId,
            nodeId: node.id,
            versionId: versionId,
            name: node.name,
            mimeType: node.mimeType,
            size: (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? node.size,
            relativePath: rel,
            savedAt: Date()
        )
        list.removeAll { $0.id == record.id }
        list.insert(record, at: 0)
        persistRecordsUnlocked(list)
    }

    public func listOfflineRecords() -> [OfflineFileRecord] {
        lock.lock()
        defer { lock.unlock() }
        return loadRecordsUnlocked().filter { record in
            let fullPath = offlineRootURL.path + record.relativePath
            return fm.fileExists(atPath: fullPath)
        }
    }

    public func removeOfflineRecord(_ record: OfflineFileRecord) {
        lock.lock()
        defer { lock.unlock() }
        let fullURL = URL(fileURLWithPath: offlineRootURL.path + record.relativePath)
        try? fm.removeItem(at: fullURL.deletingLastPathComponent())
        var list = loadRecordsUnlocked()
        list.removeAll { $0.id == record.id }
        persistRecordsUnlocked(list)
    }

    // 合并连续的缩略图写入，避免每张图片都遍历缓存目录。
    func scheduleCacheTrim() {
        lock.lock()
        defer { lock.unlock() }
        guard !trimPending else { return }
        trimPending = true
        trimQueue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.trimPending = false
            self.lock.unlock()
            self.enforceCacheLimit()
        }
    }

    public func enforceCacheLimit() {
        trimLock.lock()
        defer { trimLock.unlock() }
        let mb = UserDefaults.standard.object(forKey: "cloudlane.cache.limitMB") as? Int ?? 1024
        guard mb > 0 else { return }
        Self.trim(roots: [previewCacheRootURL, thumbCacheRootURL], limit: Int64(mb) * 1_048_576)
    }

    static func trim(roots: [URL], limit: Int64) {
        guard limit > 0 else { return }
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        var files: [(url: URL, size: Int64, date: Date)] = []
        var used: Int64 = 0
        for root in roots {
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in entries {
                guard let attrs = try? url.resourceValues(forKeys: keys),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true, let bytes = attrs.fileSize else { continue }
                files.append((url, Int64(bytes), attrs.contentModificationDate ?? .distantPast))
                used += Int64(bytes)
            }
        }
        guard used > limit else { return }
        for file in files.sorted(by: { $0.date < $1.date }) {
            if used <= limit { break }
            do {
                try fm.removeItem(at: file.url)
                used -= file.size
            } catch { continue }
        }
    }

    // MARK: - Cache Stats & Cleanup

    public struct CacheStats: Sendable {
        public let offlineBytes: Int64
        public let previewBytes: Int64
        public let thumbnailBytes: Int64
        public var totalBytes: Int64 { offlineBytes + previewBytes + thumbnailBytes }
    }

    public func computeStats() -> CacheStats {
        CacheStats(
            offlineBytes: directorySize(at: offlineRootURL),
            previewBytes: directorySize(at: previewCacheRootURL),
            thumbnailBytes: directorySize(at: thumbCacheRootURL)
        )
    }

    public func clearPreviewAndThumbCaches() {
        try? fm.removeItem(at: previewCacheRootURL)
        try? fm.removeItem(at: thumbCacheRootURL)
        try? fm.createDirectory(at: previewCacheRootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: thumbCacheRootURL, withIntermediateDirectories: true)
    }

    public func clearAllOfflineFiles() {
        lock.lock()
        defer { lock.unlock() }
        try? fm.removeItem(at: offlineRootURL)
        try? fm.createDirectory(at: offlineRootURL, withIntermediateDirectories: true)
        persistRecordsUnlocked([])
    }

    private func directorySize(at url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let info = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), info.isRegularFile == true, let size = info.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private func loadRecordsUnlocked() -> [OfflineFileRecord] {
        let url = offlineRootURL.appendingPathComponent(indexFileName)
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([OfflineFileRecord].self, from: data) else {
            return []
        }
        return records
    }

    private func persistRecordsUnlocked(_ records: [OfflineFileRecord]) {
        let url = offlineRootURL.appendingPathComponent(indexFileName)
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
