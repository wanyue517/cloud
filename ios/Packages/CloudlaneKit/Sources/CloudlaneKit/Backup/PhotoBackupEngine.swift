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

public struct BackupActiveTaskItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public var progress: Double
    public var phaseText: String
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
            if hasBootstrapped {
                handleConfigChanged(oldValue: oldValue, newValue: config)
            }
        }
    }
    public private(set) var isRunning = false
    public private(set) var statusText = "未启动"
    public private(set) var activeTaskName = ""
    public private(set) var activeTaskProgress: Double = 0
    public private(set) var activeTasks: [BackupActiveTaskItem] = []
    public private(set) var batchCompleted: Int = 0
    public private(set) var batchTotal: Int = 0
    public let maxConcurrentUploads: Int = 2
    public private(set) var backedUpCount = 0
    public private(set) var skippedCount = 0
    public private(set) var albums: [PhotoAlbumSummary] = []
    public private(set) var isOnWiFi = true
    public private(set) var isOnline = true
    public private(set) var isInBackground = false
    public private(set) var lastBackgroundScheduleStatus = ""

    private let configKey = "cloudlane.photoBackup.config.v2"
    private let legacyMigratedKey = "cloudlane.photoBackup.legacyMigrated.v2"
    private var runningTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.wanyue.cloudlane.backup.netmonitor")
    private var hasBootstrapped = false
    private var hasRegisteredBgTasks = false
    private var networkMonitorReady = false
    private var bgTaskExpired = false
    private var photoObserver: PhotoLibraryObserverBridge?
    private var failureBackoff: [String: (count: Int, nextRetryAt: Date)] = [:]
    #if canImport(UIKit)
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    #endif

    private init() {
        if let data = CloudlaneConfig.sharedDefaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(PhotoBackupConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = PhotoBackupConfig()
        }
    }

    /// 在首帧渲染完成后安全初始化网络监听、相册变更监听与旧版备份账本迁移
    public func bootstrapIfNeeded() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        startNetworkMonitor()
        migrateLegacyBackupStateIfNeeded()
        refreshLedgerCounts()
        registerPhotoObserverIfAuthorized()
    }

    public func triggerAutoBackupIfEnabled() {
        guard config.enabled, !isRunning else { return }
        guard checkBackupConditions().allowed else { return }
        startManualBackup()
    }

    /// 回到前台：释放短时后台任务句柄并触发增量扫描
    public func handleEnterForeground() {
        isInBackground = false
        endBackgroundTaskIfNeeded()
        bootstrapIfNeeded()
        triggerAutoBackupIfEnabled()
    }

    /// 切到后台：
    /// 1. 预约系统 BGAppRefresh / BGProcessing 任务，供后续锁屏/空闲时继续增量备份
    /// 2. 申请 UIApplication.beginBackgroundTask 延长窗口，让正在进行的上传继续跑完或立刻启动一轮后台托管备份
    public func handleEnterBackground() {
        isInBackground = true
        bootstrapIfNeeded()
        scheduleNextBackgroundRun()

        guard config.enabled else { return }
        guard checkBackupConditions().allowed else { return }

        beginBackgroundTaskIfNeeded()

        if !isRunning {
            runningTask = Task { [weak self] in
                guard let self else { return }
                await APIClient.shared.keepSessionAliveIfNeeded()
                _ = await self.runBackupPass(maxBatch: 20, inBackground: true)
            }
        }
    }

    private func beginBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard backgroundTaskId == .invalid else { return }
        backgroundTaskId = UIApplication.shared.beginBackgroundTask(withName: "CloudlanePhotoBackup") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stopBackup()
                self.scheduleNextBackgroundRun()
                self.endBackgroundTaskIfNeeded()
            }
        }
        #endif
    }

    private func endBackgroundTaskIfNeeded() {
        #if canImport(UIKit)
        guard backgroundTaskId != .invalid else { return }
        let id = backgroundTaskId
        backgroundTaskId = .invalid
        UIApplication.shared.endBackgroundTask(id)
        #endif
    }

    /// 切换「开启相册自动备份」「仅 Wi-Fi」「仅充电」等开关时立即联动启停
    private func handleConfigChanged(oldValue: PhotoBackupConfig, newValue: PhotoBackupConfig) {
        let relevantChanged = oldValue.enabled != newValue.enabled
            || oldValue.wifiOnly != newValue.wifiOnly
            || oldValue.chargingOnly != newValue.chargingOnly
            || oldValue.targetSpaceId != newValue.targetSpaceId
            || oldValue.targetParentId != newValue.targetParentId
            || oldValue.order != newValue.order
            || oldValue.selectedAlbumIds != newValue.selectedAlbumIds
        guard relevantChanged else { return }

        if !newValue.enabled {
            if isRunning { stopBackup() }
            statusText = "已关闭自动备份"
            return
        }
        let cond = checkBackupConditions()
        if !cond.allowed {
            if isRunning { stopBackup() }
            statusText = cond.reason
            return
        }
        if !isRunning {
            startManualBackup()
        }
    }

    private func registerPhotoObserverIfAuthorized() {
        guard photoObserver == nil else { return }
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else { return }
        let bridge = PhotoLibraryObserverBridge { [weak self] in
            Task { @MainActor in
                self?.triggerAutoBackupIfEnabled()
            }
        }
        PHPhotoLibrary.shared().register(bridge)
        photoObserver = bridge
    }

    private func startNetworkMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in
                let wasWiFi = self?.isOnWiFi ?? false
                self?.networkMonitorReady = true
                self?.isOnline = online
                self?.isOnWiFi = wifi
                if online && (wifi || !wasWiFi) {
                    self?.triggerAutoBackupIfEnabled()
                }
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
        let uid = SessionManager.shared.currentUser?.id ?? SessionManager.shared.lastKnownUserId ?? "default"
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
                await self.executeScheduledBackgroundTask(processing, maxBatch: 40)
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: CloudlaneConfig.backupRefreshTaskId, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { return }
            Task { @MainActor in
                await self.executeScheduledBackgroundTask(refresh, maxBatch: 8)
            }
        }
    }

    private func executeScheduledBackgroundTask(_ task: BGTask, maxBatch: Int) async {
        isInBackground = true
        bgTaskExpired = false
        bootstrapIfNeeded()
        scheduleNextBackgroundRun()

        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.bgTaskExpired = true
                self?.stopBackup()
            }
        }

        // 冷启动时给 NWPathMonitor 最多 0.5 秒获取真实网络状态
        if !networkMonitorReady {
            for _ in 0..<5 {
                if networkMonitorReady || bgTaskExpired { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        guard !bgTaskExpired else {
            task.setTaskCompleted(success: false)
            return
        }

        await APIClient.shared.keepSessionAliveIfNeeded()
        let ok = await runBackupPass(maxBatch: maxBatch, inBackground: true)
        task.setTaskCompleted(success: ok && !bgTaskExpired)
    }

    public func scheduleNextBackgroundRun() {
        guard config.enabled, !config.targetSpaceId.isEmpty else {
            lastBackgroundScheduleStatus = ""
            return
        }

        var errors: [String] = []

        let refresh = BGAppRefreshTaskRequest(identifier: CloudlaneConfig.backupRefreshTaskId)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        do {
            try BGTaskScheduler.shared.submit(refresh)
        } catch {
            errors.append("刷新任务: \(error.localizedDescription)")
        }

        let processing = BGProcessingTaskRequest(identifier: CloudlaneConfig.backupProcessingTaskId)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = config.chargingOnly
        processing.earliestBeginDate = Date(timeIntervalSinceNow: 10 * 60)
        do {
            try BGTaskScheduler.shared.submit(processing)
        } catch {
            errors.append("处理任务: \(error.localizedDescription)")
        }

        if errors.isEmpty {
            lastBackgroundScheduleStatus = "已预约后台备份（系统按电量与网络空闲调度）"
        } else {
            lastBackgroundScheduleStatus = "后台调度受限：\(errors.joined(separator: "；"))"
        }
    }

    public func requestPermissionAndLoadAlbums() async -> PHAuthorizationStatus {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized || status == .limited {
            loadAlbums()
            registerPhotoObserverIfAuthorized()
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

    // MARK: - Three-Stage Concurrent Pipeline Backup Pass

    @discardableResult
    public func runBackupPass(maxBatch: Int, inBackground: Bool = false) async -> Bool {
        guard !isRunning else { return false }
        let check = checkBackupConditions()
        guard check.allowed else {
            statusText = check.reason
            endBackgroundTaskIfNeeded()
            return false
        }

        isRunning = true
        batchCompleted = 0
        batchTotal = 0
        activeTasks = []
        statusText = "正在扫描相册…"
        defer {
            isRunning = false
            activeTaskName = ""
            activeTaskProgress = 0
            activeTasks = []
            endBackgroundTaskIfNeeded()
        }

        var ledger = loadLedger()
        let cloudNames: Set<String> = config.skipIfExistsInCloud
            ? await fetchCloudDirectoryFilenames(spaceId: config.targetSpaceId, parentId: config.targetParentId)
            : []

        let allAssets = fetchSelectedAssets()
        let now = Date()
        var pendingQueue: [(asset: PHAsset, key: String, name: String)] = []
        var skippedInPass = 0

        for asset in allAssets {
            if pendingQueue.count >= maxBatch { break }
            let key = Self.backupKey(for: asset)
            if isAlreadyInLedger(asset: asset, key: key, ledger: ledger) { continue }
            if let backoff = failureBackoff[key], backoff.nextRetryAt > now { continue }

            let name = primaryFilename(for: asset)
            if config.skipIfExistsInCloud, !name.isEmpty, cloudNames.contains(name.lowercased()) {
                ledger.insert(key)
                skippedInPass += 1
                continue
            }
            pendingQueue.append((asset, key, name))
        }

        if skippedInPass > 0 {
            saveLedger(ledger)
            refreshLedgerCounts()
        }

        if pendingQueue.isEmpty {
            statusText = skippedInPass > 0 ? "已同步跳过 \(skippedInPass) 项云端已有文件" : "已是最新，暂无待备份项"
            return true
        }

        // 严格 2 路并发（上传 + 收尾完整闭环，避免后端单线程合并堆积与出现 4-6 路虚高并发）
        let maxConcurrency = maxConcurrentUploads
        batchTotal = pendingQueue.count
        batchCompleted = 0
        let targetSpaceId = config.targetSpaceId
        let targetParentId = config.targetParentId
        let conflictPolicy = config.conflictPolicy
        let wifiOnly = config.wifiOnly

        var uploadedInPass = 0
        var failedInPass = 0
        var consecutiveFailures = 0
        var nextIndex = 0

        await withTaskGroup(of: (key: String, name: String, error: Error?).self) { group in
            @MainActor
            func updateActiveTask(id: String, name: String, progress: Double, phase: String) {
                if let idx = activeTasks.firstIndex(where: { $0.id == id }) {
                    activeTasks[idx].progress = progress
                    activeTasks[idx].phaseText = phase
                } else {
                    activeTasks.append(BackupActiveTaskItem(id: id, name: name, progress: progress, phaseText: phase))
                }
            }

            @MainActor
            func removeActiveTask(id: String) {
                activeTasks.removeAll { $0.id == id }
            }

            @MainActor
            func enqueueNext() {
                guard nextIndex < pendingQueue.count, consecutiveFailures < 3, !Task.isCancelled else { return }
                guard checkBackupConditions().allowed else { return }
                let item = pendingQueue[nextIndex]
                nextIndex += 1
                let displayName = item.name.isEmpty ? "相册项目" : item.name
                let useBgSession = inBackground || self.isInBackground
                activeTaskName = displayName
                updateActiveTask(id: item.key, name: displayName, progress: 0.04, phase: "读取中")
                statusText = "正在备份（\(activeTasks.count) 路并发）· \(batchCompleted)/\(batchTotal)"

                group.addTask {
                    let progressCallback: @Sendable (Double, String) -> Void = { p, phase in
                        Task { @MainActor in
                            updateActiveTask(id: item.key, name: displayName, progress: p, phase: phase)
                        }
                    }
                    do {
                        if item.asset.mediaSubtypes.contains(.photoLive) {
                            try await Self.uploadLivePhotoPipeline(
                                asset: item.asset,
                                spaceId: targetSpaceId,
                                parentId: targetParentId,
                                wifiOnly: wifiOnly,
                                useBackgroundSession: useBgSession,
                                onProgress: progressCallback
                            )
                        } else {
                            let receipt = try await Self.uploadSingleAssetPipeline(
                                asset: item.asset,
                                spaceId: targetSpaceId,
                                parentId: targetParentId,
                                conflictPolicy: conflictPolicy,
                                wifiOnly: wifiOnly,
                                useBackgroundSession: useBgSession,
                                onProgress: progressCallback
                            )
                            progressCallback(0.96, "保存中")
                            _ = try await TransferEngine.finalizePipelineReceipt(receipt)
                        }
                        return (item.key, displayName, nil)
                    } catch {
                        return (item.key, displayName, error)
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, pendingQueue.count) {
                enqueueNext()
            }

            while let result = await group.next() {
                removeActiveTask(id: result.key)
                if let error = result.error {
                    if error is CancellationError { break }
                    failedInPass += 1
                    consecutiveFailures += 1
                    let prevCount = failureBackoff[result.key]?.count ?? 0
                    let delay: TimeInterval = prevCount == 0 ? 60 : (prevCount == 1 ? 300 : 1800)
                    failureBackoff[result.key] = (prevCount + 1, Date().addingTimeInterval(delay))
                    if consecutiveFailures >= 3 {
                        group.cancelAll()
                        statusText = "连续失败 3 项，已暂停：\(error.localizedDescription)"
                        break
                    }
                } else {
                    consecutiveFailures = 0
                    failureBackoff.removeValue(forKey: result.key)
                    ledger.insert(result.key)
                    saveLedger(ledger)
                    config.lastRunAt = Date()
                    refreshLedgerCounts()
                    uploadedInPass += 1
                    batchCompleted += 1
                    activeTaskProgress = Double(batchCompleted) / Double(max(1, batchTotal))
                }

                statusText = "正在备份（\(max(1, activeTasks.count)) 路并发）· \(batchCompleted)/\(batchTotal)"
                enqueueNext()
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

    // MARK: - Nonisolated Pipeline Workers (Zero-RAM Disk Streaming)

    private nonisolated static func uploadSingleAssetPipeline(
        asset: PHAsset,
        spaceId: String,
        parentId: String,
        conflictPolicy: String,
        wifiOnly: Bool,
        useBackgroundSession: Bool,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> TransferEngine.PipelineUploadReceipt {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: {
            asset.mediaType == .video
                ? ($0.type == .video || $0.type == .fullSizeVideo)
                : ($0.type == .photo || $0.type == .fullSizePhoto)
        }) ?? resources.first else {
            throw CloudlaneError.fileSystemError("找不到媒体原件")
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-backup", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dest = tempDir.appendingPathComponent("\(UUID().uuidString)_\((resource.originalFilename as NSString).lastPathComponent)")
        try await writeResourceStatic(resource, to: dest)
        defer { try? FileManager.default.removeItem(at: dest) }

        return try await TransferEngine.uploadPartsForPipeline(
            fileURL: dest,
            spaceId: spaceId,
            parentId: parentId,
            displayName: (resource.originalFilename as NSString).lastPathComponent,
            backupConflict: conflictPolicy,
            wifiOnly: wifiOnly,
            useBackgroundSession: useBackgroundSession,
            onProgress: onProgress
        )
    }

    private nonisolated static func uploadLivePhotoPipeline(
        asset: PHAsset,
        spaceId: String,
        parentId: String,
        wifiOnly: Bool,
        useBackgroundSession: Bool,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let photoRes = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
              let videoRes = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
            let receipt = try await uploadSingleAssetPipeline(asset: asset, spaceId: spaceId, parentId: parentId, conflictPolicy: "KEEP_BOTH", wifiOnly: wifiOnly, useBackgroundSession: useBackgroundSession, onProgress: onProgress)
            _ = try await TransferEngine.finalizePipelineReceipt(receipt)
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

        onProgress?(0.06, "读取实况")
        try await writeResourceStatic(photoRes, to: photoURL)
        try await writeResourceStatic(videoRes, to: videoURL)
        try? LivePhotoComposer.writePhoto(source: photoURL, destination: posterURL, identifier: nil, maxPixels: 2048)

        let photoReceipt = try await TransferEngine.uploadPartsForPipeline(
            fileURL: photoURL, spaceId: spaceId, parentId: parentId, displayName: photoName, backupConflict: "LIVE", wifiOnly: wifiOnly, useBackgroundSession: useBackgroundSession
        ) { p, _ in onProgress?(0.10 + p * 0.40, "\(Int((0.10 + p * 0.40) * 100))%") }
        let videoReceipt = try await TransferEngine.uploadPartsForPipeline(
            fileURL: videoURL, spaceId: spaceId, parentId: parentId, displayName: "\(stem).mov", backupConflict: "LIVE", wifiOnly: wifiOnly, useBackgroundSession: useBackgroundSession
        ) { p, _ in onProgress?(0.50 + p * 0.35, "\(Int((0.50 + p * 0.35) * 100))%") }
        var posterReceipt: TransferEngine.PipelineUploadReceipt?
        if FileManager.default.fileExists(atPath: posterURL.path) {
            posterReceipt = try? await TransferEngine.uploadPartsForPipeline(
                fileURL: posterURL, spaceId: spaceId, parentId: parentId, displayName: "\(stem)_poster.jpg", backupConflict: "LIVE", wifiOnly: wifiOnly, useBackgroundSession: useBackgroundSession
            )
        }

        onProgress?(0.92, "关联实况")
        let photoNodeId = try await TransferEngine.finalizePipelineReceipt(photoReceipt)
        let videoNodeId = try await TransferEngine.finalizePipelineReceipt(videoReceipt)
        var posterNodeId: String? = nil
        if let posterReceipt {
            posterNodeId = try? await TransferEngine.finalizePipelineReceipt(posterReceipt)
        }

        if !photoNodeId.isEmpty && !videoNodeId.isEmpty {
            let versions = try? await DriveAPI.versions(spaceId: spaceId, nodeId: photoNodeId)
            if let versionId = versions?.first?.id {
                try? await DriveAPI.pairLivePhoto(
                    spaceId: spaceId,
                    nodeId: photoNodeId,
                    versionId: versionId,
                    videoNodeId: videoNodeId,
                    posterNodeId: posterNodeId
                )
            }
        }
    }

    private nonisolated static func writeResourceStatic(_ resource: PHAssetResource, to dest: URL) async throws {
        let reqOpts = PHAssetResourceRequestOptions()
        reqOpts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: dest, options: reqOpts) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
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

private final class PhotoLibraryObserverBridge: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange()
    }
}
