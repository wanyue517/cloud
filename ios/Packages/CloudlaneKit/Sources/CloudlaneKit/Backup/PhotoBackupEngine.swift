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

private struct LegacyCompletedStore: Decodable {
    let ledgerScope: String?
    let completedKeys: [String]?
    let skippedKeys: [String]?
}

/// 前台、后台和快捷指令共用同一份任务状态，不信任旧版按文件名生成的完成记录。
@MainActor
@Observable
public final class PhotoBackupEngine {
    public static let shared = PhotoBackupEngine()

    public var config: PhotoBackupConfig {
        didSet {
            guard !changingAccount, !owner.isEmpty, owner == account else { return }
            persistConfig()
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
    public private(set) var isOnWiFi = false
    public private(set) var isOnline = false


    public var inBackground = true
    public private(set) var lastBackgroundScheduleStatus = ""
    public struct CheckItem: Identifiable {
        public let id, name, reason: String
    }
    public private(set) var checkItems: [CheckItem] = []
    public private(set) var found = 0
    public private(set) var pending = 0
    public private(set) var unresolved = 0
    public private(set) var lastSync: Date?
    public private(set) var isPreview = false
    private var owner = ""
    private var configKey: String { "cloudlane.photoBackup.v3." + owner }
    private var runningTask: Task<Bool, Never>?
    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "com.wanyue.cloudlane.backup.netmonitor")
    private var hasBootstrapped = false
    private var hasRegisteredBgTasks = false
    private var photoObserver: PhotoLibraryObserverBridge?
    private var changingAccount = false
    private var rescan = false
    private var bgTaskExpired = false
    #if canImport(UIKit)
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    #endif

    private init() { config = PhotoBackupConfig() }

    private var account: String {
        guard let user = SessionManager.shared.currentUser?.id,
              let server = ServerConfigStore.shared.serverBaseURL else { return "" }
        return BackupIndex.digest(server.absoluteString + "|" + user)
    }
    private var scope: String { owner + ":" + config.targetSpaceId + ":" + config.targetParentId }

    public func bootstrapIfNeeded() {
        if owner != account {
            stopBackup()
            changingAccount = true
            owner = account
            checkItems = []
            pending = 0
            unresolved = 0
            found = 0
            statusText = "未启动"
            let data = CloudlaneConfig.sharedDefaults.data(forKey: configKey)
            config = data.flatMap { try? JSONDecoder().decode(PhotoBackupConfig.self, from: $0) } ?? PhotoBackupConfig()
            changingAccount = false
            refreshLedgerCounts()
        }
        if !hasBootstrapped {
            hasBootstrapped = true
            startNetworkMonitor()
        }
        registerPhotoObserverIfAuthorized()
    }

    public func refreshLedgerCounts() {
        let id = scope
        lastSync = CloudlaneConfig.sharedDefaults.object(forKey: "sync." + id) as? Date
        backedUpCount = 0
        skippedCount = 0
        Task {
            guard let items = try? await BackupStore.shared.load(id), scope == id, !isRunning else { return }
            count(items)
        }
    }
    private func count(_ items: [String: BackupStore.Entry]) {
        backedUpCount = items.values.filter { $0.state == "done" }.count
        skippedCount = items.values.filter { $0.state == "skipped" }.count
    }
    public func triggerAutoBackupIfEnabled() {
        guard config.enabled, !owner.isEmpty, account == owner else { return }
        if isRunning { if !isPreview { rescan = true }; return }
        guard checkBackupConditions().allowed else { return }
        startManualBackup()
    }

    /// 回到前台：结束短时后台续命句柄并触发增量扫描
    public func handleEnterForeground() {
        inBackground = false
        endBackgroundTaskIfNeeded()
        bootstrapIfNeeded()
        triggerAutoBackupIfEnabled()
    }

    /// 切到后台：
    /// 1. 预约 BGAppRefresh / BGProcessing 任务供系统后续空闲唤醒
    /// 2. 申请 UIApplication.beginBackgroundTask 延长执行窗口，保护正在进行的上传或在空闲时立刻拉起一轮后台备份
    public func handleEnterBackground() {
        inBackground = true
        bootstrapIfNeeded()
        scheduleNextBackgroundRun()

        guard config.enabled, !owner.isEmpty, account == owner else { return }
        guard checkBackupConditions().allowed else { return }

        beginBackgroundTaskIfNeeded()

        if !isRunning {
            let id = scope
            let settings = config
            Task { [weak self] in
                guard let self else { return }
                await APIClient.shared.keepSessionAliveIfNeeded()
                guard self.scope == id, self.config == settings, self.inBackground else {
                    self.endBackgroundTaskIfNeeded()
                    return
                }
                _ = await self.runBackupPass(maxBatch: 20)
                self.endBackgroundTaskIfNeeded()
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
    private func handleConfigChanged(oldValue: PhotoBackupConfig, newValue: PhotoBackupConfig) {
        var previous = oldValue
        previous.lastRunAt = newValue.lastRunAt
        guard previous != newValue else { return }
        stopBackup()
        checkItems = []
        found = 0
        pending = 0
        unresolved = 0
        refreshLedgerCounts()
        statusText = newValue.enabled ? "等待备份" : "已关闭自动备份"
        if newValue.enabled { scheduleNextBackgroundRun(); triggerAutoBackupIfEnabled() }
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
                self?.isOnline = online
                self?.isOnWiFi = wifi
                if online && (wifi || !wasWiFi) && self?.inBackground == false {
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

    public nonisolated static func legacyCompatibleBackupKey(localIdentifier: String, modificationTimestamp: TimeInterval) -> String {
        "\(localIdentifier)::\(modificationTimestamp)"
    }

    public nonisolated static func backupKey(for asset: PHAsset) -> String {
        legacyCompatibleBackupKey(
            localIdentifier: asset.localIdentifier,
            modificationTimestamp: asset.modificationDate?.timeIntervalSince1970 ?? 0
        )
    }
    public nonisolated static func extractLegacyLedgerKeys(from directoryURL: URL) -> Set<String> {
        var result = Set<String>()
        let ledgerURL = directoryURL.appendingPathComponent("ledger.json")
        if let data = try? Data(contentsOf: ledgerURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let keys = dict["keys"] as? [String] {
            for key in keys where !key.isEmpty {
                result.insert(key)
            }
        }
        let completedURL = directoryURL.appendingPathComponent("completed.json")
        if let data = try? Data(contentsOf: completedURL),
           let completed = try? JSONDecoder().decode(LegacyCompletedStore.self, from: data) {
            for key in completed.completedKeys ?? [] where !key.isEmpty { result.insert(key) }
            for key in completed.skippedKeys ?? [] where !key.isEmpty { result.insert("skip:" + key) }
        }
        return result
    }

    // MARK: - Background Tasks & Albums

    private func prepareBackgroundAccount() async {
        await APIClient.shared.keepSessionAliveIfNeeded()
        let session = SessionManager.shared
        let origin = ServerConfigStore.shared.serverBaseURL
        if session.authState == .authenticated, session.currentUser == nil,
           let user = try? await AccountAPI.me(), session.authState == .authenticated,
           session.currentUser == nil, ServerConfigStore.shared.serverBaseURL == origin {
            session.currentUser = user
        }
        bootstrapIfNeeded()
        // 等待 NWPathMonitor 首次回调，未知网络不能视为 Wi-Fi。
        for _ in 0..<10 where !isOnline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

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
        inBackground = true
        bgTaskExpired = false
        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                self?.bgTaskExpired = true
                self?.stopBackup()
            }
        }
        await prepareBackgroundAccount()
        guard !bgTaskExpired, config.enabled, !isRunning else {
            task.setTaskCompleted(success: false)
            return
        }
        scheduleNextBackgroundRun()
        let ok = await runBackupPass(maxBatch: maxBatch)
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
            errors.append("刷新任务：\(error.localizedDescription)")
        }

        let processing = BGProcessingTaskRequest(identifier: CloudlaneConfig.backupProcessingTaskId)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = config.chargingOnly
        processing.earliestBeginDate = Date(timeIntervalSinceNow: 10 * 60)
        do {
            try BGTaskScheduler.shared.submit(processing)
        } catch {
            errors.append("处理任务：\(error.localizedDescription)")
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
        let opts = Self.buildBaseFetchOptions(config)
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
        let id = scope
        let settings = config
        Task {
            guard id == scope, config == settings else { return }
            _ = await runBackupPass(maxBatch: .max)
        }
    }
    public func stopBackup() {
        rescan = false
        runningTask?.cancel()
        if isRunning { statusText = "正在暂停" }
    }
    public func syncCloudBaselineOnly() async {
        _ = await runBackupPass(maxBatch: .max, preview: true)
    }
    public func resetLedger() {
        guard !isRunning else { return }
        let id = scope
        isRunning = true
        Task {
            defer { isRunning = false }
            do {
                try await BackupStore.shared.reset(id)
                CloudlaneConfig.sharedDefaults.removeObject(forKey: "sync." + id)
                guard scope == id else { return }
                refreshLedgerCounts()
                statusText = "已重置，本地未完成的任务已保留"
            } catch { statusText = error.localizedDescription }
        }
    }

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


    @discardableResult
    public func runBackupPass(maxBatch: Int, preview: Bool = false, selected: Set<String>? = nil) async -> Bool {
        bootstrapIfNeeded()
        guard !isRunning, !owner.isEmpty, owner == account else { return false }
        let condition = checkBackupConditions()
        guard condition.allowed else { statusText = condition.reason; return false }
        isRunning = true
        isPreview = preview
        rescan = false
        let job = Task { () -> Bool in
            do { return try await self.scan(maxBatch: maxBatch, preview: preview, selected: selected) }
            catch is CancellationError { statusText = "已暂停"; return false }
            catch { statusText = error.localizedDescription; return false }
        }
        runningTask = job
        let ok = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
        runningTask = nil
        isRunning = false
        isPreview = false
        activeTasks = []
        activeTaskName = ""
        endBackgroundTaskIfNeeded()
        if rescan && !inBackground { rescan = false; triggerAutoBackupIfEnabled() }
        return ok
    }

    private func scan(maxBatch: Int, preview: Bool, selected: Set<String>?) async throws -> Bool {
        let id = scope, options = config
        let validate: @MainActor () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard let self, self.scope == id, self.account == self.owner,
                  self.checkBackupConditions().allowed else { throw CancellationError() }
        }
        try validate()
        checkItems = []
        found = 0
        pending = 0
        unresolved = 0
        batchCompleted = 0
        batchTotal = 0
        activeTaskProgress = 0
        statusText = "正在获取云端备份记录"
        let index = try await BackupIndex.fetch(space: options.targetSpaceId, parent: options.targetParentId, scope: id)
        try validate()
        let records = try await BackupStore.shared.load(id)
        let defaults = CloudlaneConfig.sharedDefaults
        let device = defaults.string(forKey: "cloudlane.native.mediaSourceDevice") ?? UUID().uuidString
        defaults.set(device, forKey: "cloudlane.native.mediaSourceDevice")
        let worker = BackupWorker(config: options, scope: id, deviceID: device, snapshot: index,
                                  preview: preview, validate: validate)
        let assets = await Self.fetchSelectedAssets(options, selected: selected)
        if let selected, selected.count != assets.count {
            throw CloudlaneError.networkError("部分项目无访问权限或被备份设置过滤，请重新选择")
        }
        try validate()
        var queue: [(PHAsset,String)] = []
        var deferred = 0, local = 0, skipped = 0
        var resumable: [(PHAsset,String)] = []
        for asset in assets {
            let key = Self.backupKey(for: asset)
            if let row = records[key], !preview {
                if row.state == "done" { local += 1; found += 1; continue }
                if row.state == "skipped" && options.conflictPolicy == "SKIP" { skipped += 1; continue }
                if let date = row.retryAt, date > Date() { deferred += 1; continue }
                if !row.tracks.isEmpty { resumable.append((asset,key)); continue }
            }
            queue.append((asset,key))
        }
        queue = resumable + queue
        batchTotal = queue.count
        unresolved = deferred
        let limit = min(maxBatch, queue.count)
        var cursor = 0, completed = 0, replaced = 0, failures = 0
        var lastError: String?
        typealias Outcome = (String, Result<BackupWorker.Result, Error>)
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            while cursor < limit || !group.isEmpty {
                try validate()
                while cursor < limit && cursor - batchCompleted < maxConcurrentUploads && failures < 3 {
                    let (asset,key) = queue[cursor]
                    cursor += 1
                    var row = records[key] ?? BackupStore.Entry()
                    if row.state == "skipped" { row = BackupStore.Entry() }
                    let saved = row
                    let name = primaryFilename(for: asset)
                    activeTaskName = name
                    activeTasks.append(.init(id: key, name: name, progress: 0, phaseText: "待核验"))
                    group.addTask {
                        do {
                            let result = try await worker.process(asset, key: key, saved: saved) { fraction, phase in
                                Task { @MainActor in
                                    guard let pos = self.activeTasks.firstIndex(where: { $0.id == key }) else { return }
                                    self.activeTasks[pos].progress = fraction
                                    self.activeTasks[pos].phaseText = phase
                                }
                            }
                            return (key, .success(result))
                        } catch { return (key, .failure(error)) }
                    }
                }
                guard let (key, result) = try await group.next() else { break }
                try validate()
                let display = activeTasks.first(where: { $0.id == key })?.name ?? "相册项目"
                activeTasks.removeAll { $0.id == key }
                batchCompleted += 1
                activeTaskProgress = Double(batchCompleted) / Double(max(1,batchTotal))
                var done = BackupStore.Entry()
                done.state = "done"
                switch result {
                case .success(.verified):
                    // 预检只报告内容命中，正式备份时才允许补写来源。
                    found += 1
                case .success(.existing):
                    found += 1
                    if records[key]?.state != "done" { try await BackupStore.shared.save(done, scope: id, key: key) }
                case .success(.pending):
                    // 用户主动复核时，云端已找不到的旧完成记录不能再遮蔽待备份项。
                    if records[key]?.state == "done" {
                        try await BackupStore.shared.save(BackupStore.Entry(), scope: id, key: key)
                    }
                    pending += 1
                    checkItems.append(.init(id: key, name: display, reason: "待备份或继续未完成任务"))
                case .success(.review):
                    unresolved += 1
                    checkItems.append(.init(id: key, name: display, reason: "云端实况资源不完整，暂缓上传"))
                case .success(.skipped):
                    done.state = "skipped"
                    try await BackupStore.shared.save(done, scope: id, key: key)
                    skipped += 1
                case .success(.replaced):
                    try await BackupStore.shared.save(done, scope: id, key: key)
                    replaced += 1
                case .success(.committed):
                    try await BackupStore.shared.save(done, scope: id, key: key)
                    completed += 1
                case .failure(let error):
                    if error is CancellationError { throw CancellationError() }
                    checkItems.append(.init(id: key, name: display, reason: error.localizedDescription))
                    lastError = error.localizedDescription
                    unresolved += 1
                    if !preview {
                        failures += 1
                        try await BackupStore.shared.delay(scope: id, key: key)
                    }
                }
                if case .success = result { failures = 0 }
                statusText = (preview ? "预检" : "核验与备份") + " \(batchCompleted)/\(batchTotal)"
            }
        }
        let all = try await BackupStore.shared.load(id)
        try validate()
        count(all)
        let remaining = queue.count - batchCompleted
        if selected == nil && remaining == 0 && unresolved == 0 {
            lastSync = Date()
            defaults.set(lastSync, forKey: "sync." + id)
        }
        if completed + replaced > 0 {
            config.lastRunAt = Date()
            if options.notificationsEnabled { sendCompletionNotification(uploaded: completed + replaced) }
        }
        statusText = preview ? "只读预检 · 已匹配 \(found) · 待备份 \(pending)" :
            "本机记录 \(local) · 云端复用 \(found - local) · 新增 \(completed) · 更新 \(replaced) · 跳过 \(skipped)"
        if remaining > 0 { statusText += " · 待扫描 \(remaining)" }
        if unresolved > 0 { statusText += " · 待核验 \(unresolved)" }
        if let lastError { statusText += "\n" + lastError }
        return unresolved == 0 && remaining == 0
    }

    public func requestNotificationPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    private func sendCompletionNotification(uploaded: Int) {
        let content = UNMutableNotificationContent()
        content.title = "挽月云盘"
        content.body = "本轮相册备份已提交 \(uploaded) 项。"
        content.sound = .default
        let req = UNNotificationRequest(identifier: "cloudlane.backup.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Selected Album Fetching (Honors order: NEWEST / OLDEST)

    private nonisolated static func buildBaseFetchOptions(_ config: PhotoBackupConfig) -> PHFetchOptions {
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

    private nonisolated static func fetchSelectedAssets(_ config: PhotoBackupConfig, selected: Set<String>?) async -> [PHAsset] {
        let options = buildBaseFetchOptions(config)
        if selected != nil || config.selectedAlbumIds.contains("Camera") {
            let fetched = selected.map { PHAsset.fetchAssets(withLocalIdentifiers: Array($0), options: options) }
                ?? PHAsset.fetchAssets(with: options)
            var list: [PHAsset] = []
            list.reserveCapacity(fetched.count)
            fetched.enumerateObjects { asset, _, _ in list.append(asset) }
            return ordered(list, newest: config.order == "NEWEST")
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
        return ordered(combined, newest: config.order == "NEWEST")
    }

    private nonisolated static func ordered(_ assets: [PHAsset], newest: Bool) -> [PHAsset] {
        assets.sorted { a, b in
            switch (a.creationDate, b.creationDate) {
            case let (a?, b?) where a != b: return newest ? a > b : a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.localIdentifier < b.localIdentifier
            }
        }
    }

    // MARK: - Asset Export & Live Photo Pairing
    private func primaryFilename(for asset: PHAsset) -> String {
        let resources = PHAssetResource.assetResources(for: asset)
        let res = resources.first(where: {
            asset.mediaType == .video
                ? ($0.type == .video || $0.type == .fullSizeVideo)
                : ($0.type == .photo || $0.type == .fullSizePhoto)
        }) ?? resources.first
        return ((res?.originalFilename ?? "") as NSString).lastPathComponent
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            CloudlaneConfig.sharedDefaults.set(data, forKey: configKey)
        }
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
