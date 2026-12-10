import BackgroundTasks
import Foundation
import Network
import Observation
import Photos
import UniformTypeIdentifiers
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

public struct PhotoBackupConfig: Codable, Sendable, Equatable {
    public var enabled: Bool = false
    public var targetSpaceId: String = ""
    public var targetParentId: String = "0"
    public var targetFolderName: String = "相册备份"
    public var wifiOnly: Bool = true
    public var chargingOnly: Bool = false
    public var includeVideos: Bool = true
    public var includeLocation: Bool = false
    public var notificationsEnabled: Bool = false
    /// "NEWEST" 或 "OLDEST"，严格对齐旧版 photo-backup.ts
    public var order: String = "NEWEST"
    /// "KEEP_BOTH" | "SKIP" | "REPLACE"，默认 KEEP_BOTH 对齐旧版
    public var conflictPolicy: String = "KEEP_BOTH"
    public var skipIfExistsInCloud: Bool = true
    /// ["Camera"] 表示所有照片与视频；否则为 "album:<localIdentifier>" 集合
    public var selectedAlbumIds: [String] = ["Camera"]
    public var lastRunAt: Date? = nil
}

public struct PhotoAlbumSummary: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let count: Int
}

private struct LegacyNativeBackupConfig: Decodable {
    let enabled: Bool?
    let serverOrigin: String?
    let targetSpaceId: String?
    let targetParentId: String?
    let albums: [String]?
    let order: String?
    let conflictPolicy: String?
    let wifiOnly: Bool?
    let chargingOnly: Bool?
    let includeLocation: Bool?
    let notificationsEnabled: Bool?
}

private struct LegacyCompletedStore: Decodable {
    let ledgerScope: String?
    let completedKeys: [String]?
    let skippedKeys: [String]?
}

/// 原生相册自动备份引擎（100% 对齐旧版 photo-backup-runner.ts 逻辑）
/// - 完整继承旧版 order / albums / conflictPolicy / ledger.json / completed.json
/// - 强制校验仅 Wi-Fi（NWPathMonitor）与仅充电（UIDevice.batteryState）
/// - 账本按 (userId, targetSpaceId, targetParentId) 隔离
/// - 支持指定相册多选、单文件失败跳过继续（连续 3 次暂停）、实况三件套绑定
@MainActor
@Observable
public final class PhotoBackupEngine {
    public static let shared = PhotoBackupEngine()

    public var config: PhotoBackupConfig {
        didSet {
            persistConfig()
            refreshLedgerCounts()
        }
    }
    public private(set) var isRunning = false
    public private(set) var statusText = "未启动"
    public private(set) var activeTaskName = ""
    public private(set) var activeTaskProgress: Double = 0
    public private(set) var backedUpCount = 0
    public private(set) var skippedCount = 0
    public private(set) var albums: [PhotoAlbumSummary] = []
    public private(set) var isOnWiFi = true
    public private(set) var isOnline = true

    private let configKey = "cloudlane.photoBackup.config.v2"
    private let legacyMigratedKey = "cloudlane.photoBackup.legacyMigrated.v2"
    private var runningTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.wanyue.cloudlane.backup.netmonitor")
    private var hasBootstrapped = false
    private var hasRegisteredBgTasks = false

    private init() {
        if let data = CloudlaneConfig.sharedDefaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(PhotoBackupConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = PhotoBackupConfig()
        }
    }

    /// 在首帧渲染完成后安全初始化网络监听与旧版备份账本迁移，避免在 App.init() 阶段触发竞争或 BGTask 异常
    public func bootstrapIfNeeded() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        startNetworkMonitor()
        migrateLegacyBackupStateIfNeeded()
        refreshLedgerCounts()
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                self?.isOnline = online
                self?.isOnWiFi = wifi
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    public var isCharging: Bool {
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let s = UIDevice.current.batteryState
        return s == .charging || s == .full
        #else
        return true
        #endif
    }

    // MARK: - Scoped Ledger & Legacy Migration

    private func scopedLedgerKey(uid: String) -> String {
        let space = config.targetSpaceId.isEmpty ? "none" : config.targetSpaceId
        let parent = config.targetParentId.isEmpty ? "0" : config.targetParentId
        return "cloudlane.photoBackup.ledger.v2:\(uid):\(space):\(parent)"
    }

    private func currentLedgerKey() -> String {
        let uid = SessionManager.shared.currentUser?.id ?? "default"
        return scopedLedgerKey(uid: uid)
    }

    public func refreshLedgerCounts() {
        let all = loadLedger()
        skippedCount = all.filter { $0.hasPrefix("skip:") }.count
        backedUpCount = all.count - skippedCount
    }

    public nonisolated static func legacyCompatibleBackupKey(localIdentifier: String, modificationTimestamp: TimeInterval) -> String {
        "\(localIdentifier)::\(modificationTimestamp)"
    }

    public nonisolated static func backupKey(for asset: PHAsset) -> String {
        legacyCompatibleBackupKey(
            localIdentifier: asset.localIdentifier,
            modificationTimestamp: asset.modificationDate?.timeIntervalSince1970 ?? 0
        )
    }

    /// 强制继承旧版 `LivePhotoPlugin.swift` 落盘的备份顺序、相册列表、冲突策略与账本指纹
    @discardableResult
    public func migrateLegacyBackupStateIfNeeded(force: Bool = false) -> Int {
        if !force && CloudlaneConfig.sharedDefaults.bool(forKey: legacyMigratedKey) {
            return 0
        }

        if let rawConfig = UserDefaults.standard.data(forKey: "cloudlane.native.bgBackup.config.v1"),
           let legacy = try? JSONDecoder().decode(LegacyNativeBackupConfig.self, from: rawConfig) {
            var updated = config
            if let spaceId = legacy.targetSpaceId, !spaceId.isEmpty {
                updated.targetSpaceId = spaceId
                updated.targetParentId = legacy.targetParentId ?? "0"
            }
            if let enabled = legacy.enabled { updated.enabled = enabled }
            if let wifiOnly = legacy.wifiOnly { updated.wifiOnly = wifiOnly }
            if let chargingOnly = legacy.chargingOnly { updated.chargingOnly = chargingOnly }
            if let includeLocation = legacy.includeLocation { updated.includeLocation = includeLocation }
            if let notifications = legacy.notificationsEnabled { updated.notificationsEnabled = notifications }
            if let order = legacy.order, (order == "OLDEST" || order == "NEWEST") {
                updated.order = order
            }
            if let policy = legacy.conflictPolicy, ["KEEP_BOTH", "SKIP", "REPLACE"].contains(policy) {
                updated.conflictPolicy = policy
            }
            if let albums = legacy.albums, !albums.isEmpty {
                updated.selectedAlbumIds = albums
            }
            config = updated
            if ServerConfigStore.shared.serverBaseURL == nil,
               let origin = legacy.serverOrigin, !origin.isEmpty {
                _ = try? ServerConfigStore.shared.save(rawURL: origin)
            }
        }

        var importedKeys = Set<String>()
        if let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            let legacyDir = appSupport.appendingPathComponent("cloudlane-native-backup", isDirectory: true)
            importedKeys.formUnion(Self.extractLegacyLedgerKeys(from: legacyDir))
        }
        // 同时合并 v1 全局账本（若有）
        if let v1 = CloudlaneConfig.sharedDefaults.stringArray(forKey: "cloudlane.photoBackup.ledger") {
            importedKeys.formUnion(v1)
        }

        if !importedKeys.isEmpty {
            var current = loadLedger()
            current.formUnion(importedKeys)
            saveLedger(current)
            refreshLedgerCounts()
            statusText = "已同步 \(backedUpCount) 项备份记录"
        }

        CloudlaneConfig.sharedDefaults.set(true, forKey: legacyMigratedKey)
        return importedKeys.count
    }

    public nonisolated static func extractLegacyLedgerKeys(from directoryURL: URL) -> Set<String> {
        var result = Set<String>()
        let ledgerURL = directoryURL.appendingPathComponent("ledger.json")
        if let data = try? Data(contentsOf: ledgerURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let keys = dict["keys"] as? [String] {
            for key in keys where !key.isEmpty {
                result.insert(key.hasPrefix("skip:") ? String(key.dropFirst(5)) : key)
            }
        }
        let completedURL = directoryURL.appendingPathComponent("completed.json")
        if let data = try? Data(contentsOf: completedURL),
           let completed = try? JSONDecoder().decode(LegacyCompletedStore.self, from: data) {
            for key in completed.completedKeys ?? [] where !key.isEmpty { result.insert(key) }
            for key in completed.skippedKeys ?? [] where !key.isEmpty { result.insert(key) }
        }
        return result
    }

    // MARK: - Background Tasks & Albums

    public func registerBackgroundTasks() {
        guard !hasRegisteredBgTasks else { return }
        hasRegisteredBgTasks = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: CloudlaneConfig.backupProcessingTaskId, using: nil) { task in
            guard let processing = task as? BGProcessingTask else { return }
            Task { @MainActor in
                self.scheduleNextBackgroundRun()
                processing.expirationHandler = {
                    Task { @MainActor in self.stopBackup() }
                }
                let ok = await self.runBackupPass(maxBatch: 25)
                processing.setTaskCompleted(success: ok)
            }
        }
    }

    public func scheduleNextBackgroundRun() {
        guard config.enabled, !config.targetSpaceId.isEmpty else { return }
        let request = BGProcessingTaskRequest(identifier: CloudlaneConfig.backupProcessingTaskId)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = config.chargingOnly
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    public func requestPermissionAndLoadAlbums() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized || status == .limited {
            loadAlbums()
        }
        return status
    }

    public func loadAlbums() {
        let opts = buildBaseFetchOptions()
        var result: [PhotoAlbumSummary] = [
            PhotoAlbumSummary(id: "Camera", title: "所有照片与视频", count: PHAsset.fetchAssets(with: opts).count)
        ]
        for type: PHAssetCollectionType in [.smartAlbum, .album] {
            let collections = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            collections.enumerateObjects { col, _, _ in
                if col.assetCollectionSubtype == .smartAlbumAllHidden { return }
                let count = PHAsset.fetchAssets(in: col, options: opts).count
                if count > 0, let title = col.localizedTitle {
                    result.append(PhotoAlbumSummary(id: "album:\(col.localIdentifier)", title: title, count: count))
                }
            }
        }
        albums = result
    }

    public func startManualBackup() {
        guard !isRunning else { return }
        runningTask = Task {
            _ = await runBackupPass(maxBatch: 100)
        }
    }

    public func stopBackup() {
        runningTask?.cancel()
        runningTask = nil
        isRunning = false
        activeTaskName = ""
        activeTaskProgress = 0
        statusText = "已暂停备份"
    }

    public func syncCloudBaselineOnly() async {
        guard !config.targetSpaceId.isEmpty else {
            statusText = "请先选择备份目标目录"
            return
        }
        isRunning = true
        statusText = "正在同步云端已有记录…"
        defer { isRunning = false }

        let cloudNames = await fetchCloudDirectoryFilenames(spaceId: config.targetSpaceId, parentId: config.targetParentId)
        var ledger = loadLedger()
        let assets = fetchSelectedAssets()
        var matched = 0

        for asset in assets {
            let key = Self.backupKey(for: asset)
            if isAlreadyInLedger(asset: asset, key: key, ledger: ledger) { continue }
            let primaryName = primaryFilename(for: asset)
            if !primaryName.isEmpty && cloudNames.contains(primaryName.lowercased()) {
                ledger.insert(key)
                matched += 1
            }
        }
        saveLedger(ledger)
        refreshLedgerCounts()
        statusText = "已同步 \(matched) 项云端已有文件"
    }

    public func resetLedger() {
        guard !isRunning else { return }
        CloudlaneConfig.sharedDefaults.removeObject(forKey: currentLedgerKey())
        refreshLedgerCounts()
        statusText = "已重置备份记录"
    }

    // MARK: - Condition Check (Strict Parity with shouldRunAutoBackup)

    public func checkBackupConditions() -> (allowed: Bool, reason: String) {
        if config.targetSpaceId.isEmpty { return (false, "请先选择备份目标目录") }
        if config.selectedAlbumIds.isEmpty { return (false, "请至少选择一个相册") }
        if !isOnline { return (false, "当前无网络连接") }
        if config.wifiOnly && !isOnWiFi { return (false, "等待 Wi-Fi 连接") }
        if config.chargingOnly && !isCharging { return (false, "等待接入电源充电") }
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if auth != .authorized && auth != .limited { return (false, "请授权相册访问") }
        return (true, "当前满足自动备份条件")
    }

    // MARK: - Incremental Backup Pass

    @discardableResult
    public func runBackupPass(maxBatch: Int) async -> Bool {
        let check = checkBackupConditions()
        guard check.allowed else {
            statusText = check.reason
            return false
        }

        isRunning = true
        statusText = "正在扫描相册…"
        defer {
            isRunning = false
            activeTaskName = ""
            activeTaskProgress = 0
        }

        var ledger = loadLedger()
        let cloudNames: Set<String> = config.skipIfExistsInCloud
            ? await fetchCloudDirectoryFilenames(spaceId: config.targetSpaceId, parentId: config.targetParentId)
            : []

        let assets = fetchSelectedAssets()
        var uploadedInPass = 0
        var skippedInPass = 0
        var failedInPass = 0
        var consecutiveFailures = 0

        for asset in assets {
            if Task.isCancelled || uploadedInPass >= maxBatch { break }
            let cond = checkBackupConditions()
            if !cond.allowed {
                statusText = cond.reason
                return false
            }

            let key = Self.backupKey(for: asset)
            if isAlreadyInLedger(asset: asset, key: key, ledger: ledger) { continue }

            let name = primaryFilename(for: asset)
            if config.skipIfExistsInCloud, !name.isEmpty, cloudNames.contains(name.lowercased()) {
                ledger.insert(key)
                saveLedger(ledger)
                refreshLedgerCounts()
                skippedInPass += 1
                continue
            }

            activeTaskName = name.isEmpty ? "正在读取相册项目…" : name
            activeTaskProgress = 0.15
            statusText = "正在备份 · 已完成 \(uploadedInPass) 项"

            do {
                if asset.mediaSubtypes.contains(.photoLive) {
                    try await uploadLivePhotoAsset(asset)
                } else {
                    try await uploadSingleAsset(asset)
                }
                ledger.insert(key)
                saveLedger(ledger)
                config.lastRunAt = Date()
                refreshLedgerCounts()
                uploadedInPass += 1
                consecutiveFailures = 0
                activeTaskProgress = 1.0
            } catch is CancellationError {
                return false
            } catch {
                failedInPass += 1
                consecutiveFailures += 1
                if consecutiveFailures >= 3 {
                    statusText = "连续失败 3 项，已暂停：\(error.localizedDescription)"
                    return false
                }
            }
        }

        var parts: [String] = []
        if uploadedInPass > 0 { parts.append("完成 \(uploadedInPass) 项") }
        if skippedInPass > 0 { parts.append("跳过 \(skippedInPass) 项") }
        if failedInPass > 0 { parts.append("失败 \(failedInPass) 项") }
        statusText = parts.isEmpty ? "已是最新，暂无待备份项" : "本次备份" + parts.joined(separator: " · ")
        if config.notificationsEnabled && uploadedInPass > 0 {
            sendCompletionNotification(uploaded: uploadedInPass)
        }
        return failedInPass == 0
    }

    public func requestNotificationPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    private func sendCompletionNotification(uploaded: Int) {
        let content = UNMutableNotificationContent()
        content.title = "挽月云盘"
        content.body = "照片自动备份已完成，本次上传 \(uploaded) 项。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "cloudlane.backup.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Selected Album Fetching (Honors order: NEWEST / OLDEST)

    private func buildBaseFetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: config.order == "OLDEST")]
        if config.includeVideos {
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        } else {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        }
        return options
    }

    private func fetchSelectedAssets() -> [PHAsset] {
        let options = buildBaseFetchOptions()
        if config.selectedAlbumIds.isEmpty || config.selectedAlbumIds.contains("Camera") {
            let fetched = PHAsset.fetchAssets(with: options)
            var list: [PHAsset] = []
            list.reserveCapacity(fetched.count)
            fetched.enumerateObjects { asset, _, _ in list.append(asset) }
            return list
        }

        let ids = config.selectedAlbumIds.compactMap { raw -> String? in
            raw.hasPrefix("album:") ? String(raw.dropFirst(6)) : nil
        }
        guard !ids.isEmpty else { return [] }

        let collections = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: ids, options: nil)
        var seen = Set<String>()
        var combined: [PHAsset] = []
        collections.enumerateObjects { col, _, _ in
            let assets = PHAsset.fetchAssets(in: col, options: options)
            assets.enumerateObjects { asset, _, _ in
                if seen.insert(asset.localIdentifier).inserted {
                    combined.append(asset)
                }
            }
        }
        combined.sort { a, b in
            let da = a.creationDate ?? .distantPast
            let db = b.creationDate ?? .distantPast
            return config.order == "OLDEST" ? da < db : da > db
        }
        return combined
    }

    // MARK: - Asset Export & Live Photo Pairing

    private func uploadSingleAsset(_ asset: PHAsset) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: {
            asset.mediaType == .video
                ? ($0.type == .video || $0.type == .fullSizeVideo)
                : ($0.type == .photo || $0.type == .fullSizePhoto)
        }) ?? resources.first else {
            throw CloudlaneError.fileSystemError("找不到媒体原件")
        }
        let exportedURL = try await exportResource(resource, filename: resource.originalFilename)
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        _ = try await TransferEngine.shared.uploadAndAwait(
            fileURL: exportedURL,
            spaceId: config.targetSpaceId,
            parentId: config.targetParentId,
            displayName: (resource.originalFilename as NSString).lastPathComponent,
            backupConflict: config.conflictPolicy
        )
    }

    private func uploadLivePhotoAsset(_ asset: PHAsset) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let photoRes = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
              let videoRes = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
            try await uploadSingleAsset(asset)
            return
        }

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let photoName = (photoRes.originalFilename as NSString).lastPathComponent
        let stem = (photoName as NSString).deletingPathExtension
        let photoURL = workDir.appendingPathComponent(photoName)
        let videoURL = workDir.appendingPathComponent("\(stem).mov")
        let posterURL = workDir.appendingPathComponent("\(stem)_poster.jpg")

        try await writeResource(photoRes, to: photoURL)
        try await writeResource(videoRes, to: videoURL)
        try? LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)

        let photoNodeId = try await TransferEngine.shared.uploadAndAwait(
            fileURL: photoURL,
            spaceId: config.targetSpaceId,
            parentId: config.targetParentId,
            displayName: photoName,
            backupConflict: "LIVE"
        )
        let videoNodeId = try await TransferEngine.shared.uploadAndAwait(
            fileURL: videoURL,
            spaceId: config.targetSpaceId,
            parentId: config.targetParentId,
            displayName: "\(stem).mov",
            backupConflict: "LIVE"
        )
        var posterNodeId: String?
        if FileManager.default.fileExists(atPath: posterURL.path) {
            posterNodeId = try? await TransferEngine.shared.uploadAndAwait(
                fileURL: posterURL,
                spaceId: config.targetSpaceId,
                parentId: config.targetParentId,
                displayName: "\(stem)_poster.jpg",
                backupConflict: "LIVE"
            )
        }

        if !photoNodeId.isEmpty && !videoNodeId.isEmpty {
            let versions = try? await DriveAPI.versions(spaceId: config.targetSpaceId, nodeId: photoNodeId)
            if let versionId = versions?.first?.id {
                try? await DriveAPI.pairLivePhoto(
                    spaceId: config.targetSpaceId,
                    nodeId: photoNodeId,
                    versionId: versionId,
                    videoNodeId: videoNodeId,
                    posterNodeId: posterNodeId
                )
            }
        }
    }

    // MARK: - Helpers

    private func isAlreadyInLedger(asset: PHAsset, key: String, ledger: Set<String>) -> Bool {
        if ledger.contains(key) || ledger.contains("skip:\(key)") { return true }
        let prefix = asset.localIdentifier + "::"
        return ledger.contains(where: { $0.hasPrefix(prefix) || $0.hasPrefix("skip:\(prefix)") })
    }

    private func primaryFilename(for asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        let res = resources.first(where: {
            asset.mediaType == .video
                ? ($0.type == .video || $0.type == .fullSizeVideo)
                : ($0.type == .photo || $0.type == .fullSizePhoto)
        }) ?? resources.first
        return ((res?.originalFilename ?? "") as NSString).lastPathComponent
    }

    private func fetchCloudDirectoryFilenames(spaceId: String, parentId: String) async -> Set<String> {
        var names = Set<String>()
        var page = 1
        while page <= 50 {
            guard let res = try? await DriveAPI.nodes(spaceId: spaceId, parentId: parentId, page: page, pageSize: 200) else {
                break
            }
            for item in res.items where !item.isFolder {
                names.insert(item.name.lowercased())
            }
            if !res.hasMore { break }
            page += 1
        }
        return names
    }

    private func exportResource(_ resource: PHAssetResource, filename: String) async throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dest = tempDir.appendingPathComponent("\(UUID().uuidString)_\((filename as NSString).lastPathComponent)")
        try await writeResource(resource, to: dest)
        return dest
    }

    private func writeResource(_ resource: PHAssetResource, to dest: URL) async throws {
        let reqOpts = PHAssetResourceRequestOptions()
        reqOpts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: dest, options: reqOpts) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            CloudlaneConfig.sharedDefaults.set(data, forKey: configKey)
        }
    }

    private func loadLedger() -> Set<String> {
        var merged = Set<String>()
        let activeKey = currentLedgerKey()
        if let arr = CloudlaneConfig.sharedDefaults.stringArray(forKey: activeKey) {
            merged.formUnion(arr)
        }
        // 兼容启动时 currentUser 尚未拉取前落到 default 作用域的账本
        let defaultKey = scopedLedgerKey(uid: "default")
        if defaultKey != activeKey,
           let defaultArr = CloudlaneConfig.sharedDefaults.stringArray(forKey: defaultKey),
           !defaultArr.isEmpty {
            merged.formUnion(defaultArr)
            CloudlaneConfig.sharedDefaults.set(Array(merged), forKey: activeKey)
        }
        // 若当前作用域为空，再兜底实时合并旧版 ledger.json / completed.json 与 v1 全局账本
        if merged.isEmpty {
            if let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                let legacyDir = appSupport.appendingPathComponent("cloudlane-native-backup", isDirectory: true)
                merged.formUnion(Self.extractLegacyLedgerKeys(from: legacyDir))
            }
            if let v1 = CloudlaneConfig.sharedDefaults.stringArray(forKey: "cloudlane.photoBackup.ledger") {
                merged.formUnion(v1)
            }
            if !merged.isEmpty {
                CloudlaneConfig.sharedDefaults.set(Array(merged), forKey: activeKey)
            }
        }
        return merged
    }

    private func saveLedger(_ set: Set<String>) {
        CloudlaneConfig.sharedDefaults.set(Array(set), forKey: currentLedgerKey())
    }
}
