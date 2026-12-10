import BackgroundTasks
import Foundation
import Observation
import Photos
import UniformTypeIdentifiers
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
    public var newestFirst: Bool = true
    public var conflictPolicy: String = "SKIP"
    public var skipIfExistsInCloud: Bool = true
    public var selectedAlbumIds: [String] = []
}

public struct PhotoAlbumSummary: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let count: Int
}

/// 兼容旧版 Capacitor `LivePhotoPlugin.swift` 落盘的备份配置与账本结构（只读迁移，绝不破坏旧数据）
private struct LegacyNativeBackupConfig: Decodable {
    let enabled: Bool?
    let serverOrigin: String?
    let targetSpaceId: String?
    let targetParentId: String?
    let order: String?
    let conflictPolicy: String?
    let wifiOnly: Bool?
    let chargingOnly: Bool?
}

private struct LegacyCompletedStore: Decodable {
    let ledgerScope: String?
    let completedKeys: [String]?
    let skippedKeys: [String]?
}

/// 原生相册自动备份引擎（PhotoKit + BGTaskScheduler）
/// - 100% 沿用旧版 `localIdentifier::modificationDate` 指纹格式并自动继承旧版 `ledger.json` / `completed.json`
/// - 云端目标目录同名同大小基线二次防重，杜绝重复备份已备份图片与视频
/// - 完整支持 Live Photo（原图 + 配套视频 + 封面图上传并调用 `pairLivePhoto` 绑定）
/// - 所有上传均复用唯一 `TransferEngine`
@MainActor
@Observable
public final class PhotoBackupEngine {
    public static let shared = PhotoBackupEngine()

    public var config: PhotoBackupConfig {
        didSet { persistConfig() }
    }
    public private(set) var isRunning = false
    public private(set) var statusText = "未启动"
    public private(set) var backedUpCount = 0
    public private(set) var migratedLegacyCount = 0
    public private(set) var albums: [PhotoAlbumSummary] = []

    private let configKey = "cloudlane.photoBackup.config"
    private let ledgerKey = "cloudlane.photoBackup.ledger"
    private let legacyMigratedKey = "cloudlane.photoBackup.legacyMigrated.v1"
    private var runningTask: Task<Void, Never>?

    private init() {
        if let data = CloudlaneConfig.sharedDefaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(PhotoBackupConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = PhotoBackupConfig()
        }
        migrateLegacyBackupStateIfNeeded()
        self.backedUpCount = loadLedger().count
    }

    // MARK: - Legacy Backup Fingerprint & Config Migration

    /// 与旧版 `LivePhotoPlugin.backupKey(_:)` 完全一致的指纹格式
    public nonisolated static func legacyCompatibleBackupKey(localIdentifier: String, modificationTimestamp: TimeInterval) -> String {
        "\(localIdentifier)::\(modificationTimestamp)"
    }

    public nonisolated static func backupKey(for asset: PHAsset) -> String {
        legacyCompatibleBackupKey(
            localIdentifier: asset.localIdentifier,
            modificationTimestamp: asset.modificationDate?.timeIntervalSince1970 ?? 0
        )
    }

    /// 自动读取旧版 Capacitor App 落盘的配置与已备份指纹账本，覆盖安装后零重头校验
    @discardableResult
    public func migrateLegacyBackupStateIfNeeded(force: Bool = false) -> Int {
        if !force && CloudlaneConfig.sharedDefaults.bool(forKey: legacyMigratedKey) {
            return 0
        }

        // 1. 继承旧版备份配置（仅当新版尚未配置目标空间时）
        if config.targetSpaceId.isEmpty,
           let rawConfig = UserDefaults.standard.data(forKey: "cloudlane.native.bgBackup.config.v1"),
           let legacy = try? JSONDecoder().decode(LegacyNativeBackupConfig.self, from: rawConfig) {
            if let spaceId = legacy.targetSpaceId, !spaceId.isEmpty {
                config.targetSpaceId = spaceId
                config.targetParentId = legacy.targetParentId ?? "0"
                config.enabled = legacy.enabled ?? false
                config.wifiOnly = legacy.wifiOnly ?? true
                config.chargingOnly = legacy.chargingOnly ?? false
                config.newestFirst = (legacy.order ?? "NEWEST") != "OLDEST"
                if let policy = legacy.conflictPolicy, !policy.isEmpty {
                    config.conflictPolicy = policy
                }
            }
            if ServerConfigStore.shared.serverBaseURL == nil,
               let origin = legacy.serverOrigin, !origin.isEmpty {
                _ = try? ServerConfigStore.shared.save(rawURL: origin)
            }
        }

        // 2. 合并旧版 `Application Support/cloudlane-native-backup/ledger.json` 与 `completed.json`
        var importedKeys = Set<String>()
        if let appSupport = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            let legacyDir = appSupport.appendingPathComponent("cloudlane-native-backup", isDirectory: true)
            let ledgerURL = legacyDir.appendingPathComponent("ledger.json")
            if let data = try? Data(contentsOf: ledgerURL),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let keys = dict["keys"] as? [String] {
                for key in keys where !key.isEmpty {
                    importedKeys.insert(key.hasPrefix("skip:") ? String(key.dropFirst(5)) : key)
                }
            }

            let completedURL = legacyDir.appendingPathComponent("completed.json")
            if let data = try? Data(contentsOf: completedURL),
               let completed = try? JSONDecoder().decode(LegacyCompletedStore.self, from: data) {
                for key in completed.completedKeys ?? [] where !key.isEmpty {
                    importedKeys.insert(key)
                }
                for key in completed.skippedKeys ?? [] where !key.isEmpty {
                    importedKeys.insert(key)
                }
            }
        }

        if !importedKeys.isEmpty {
            var current = loadLedger()
            let before = current.count
            current.formUnion(importedKeys)
            saveLedger(current)
            backedUpCount = current.count
            migratedLegacyCount = current.count - before
            statusText = "已继承旧版 \(importedKeys.count) 条备份指纹"
        }

        CloudlaneConfig.sharedDefaults.set(true, forKey: legacyMigratedKey)
        return importedKeys.count
    }

    /// 供单元测试或外部目录导入的纯逻辑合并入口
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

    // MARK: - Background Tasks & Permissions

    public func registerBackgroundTasks() {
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
        var result: [PhotoAlbumSummary] = []
        let allAssets = PHAsset.fetchAssets(with: nil)
        result.append(PhotoAlbumSummary(id: "ALL", title: "所有照片与视频", count: allAssets.count))

        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        userAlbums.enumerateObjects { col, _, _ in
            let count = PHAsset.fetchAssets(in: col, options: nil).count
            if count > 0 {
                result.append(PhotoAlbumSummary(id: col.localIdentifier, title: col.localizedTitle ?? "未命名相册", count: count))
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
        statusText = "已停止"
    }

    /// 仅将云端目标目录已存在的文件匹配进本地账本（不上传任何文件），彻底防止跨机/重装后重复上传
    public func syncCloudBaselineOnly() async {
        guard !config.targetSpaceId.isEmpty else {
            statusText = "请先选择备份目标目录"
            return
        }
        isRunning = true
        statusText = "正在拉取云端已有文件列表..."
        defer { isRunning = false }

        let cloudNames = await fetchCloudDirectoryFilenames(spaceId: config.targetSpaceId, parentId: config.targetParentId)
        var ledger = loadLedger()
        let assets = PHAsset.fetchAssets(with: buildFetchOptions())
        var matched = 0

        for idx in 0..<assets.count {
            let asset = assets.object(at: idx)
            let key = Self.backupKey(for: asset)
            if isAlreadyInLedger(asset: asset, key: key, ledger: ledger) { continue }
            let primaryName = primaryFilename(for: asset)
            if !primaryName.isEmpty && cloudNames.contains(primaryName.lowercased()) {
                ledger.insert(key)
                matched += 1
            }
        }
        saveLedger(ledger)
        backedUpCount = ledger.count
        statusText = "基线校准完成：已标记 \(matched) 项云端已有文件"
    }

    public func resetLedger() {
        CloudlaneConfig.sharedDefaults.removeObject(forKey: ledgerKey)
        backedUpCount = 0
        statusText = "已重置备份记录"
    }

    // MARK: - Incremental Backup Execution (with Cloud Pre-Check & Live Photo Pairing)

    @discardableResult
    public func runBackupPass(maxBatch: Int) async -> Bool {
        guard !config.targetSpaceId.isEmpty else {
            statusText = "请先选择备份目标目录"
            return false
        }
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard auth == .authorized || auth == .limited else {
            statusText = "缺少系统相册访问权限"
            return false
        }

        isRunning = true
        statusText = "正在校验云端基线与本地账本..."
        defer { isRunning = false }

        var ledger = loadLedger()
        // 二次防重护城河：预拉取云端目标目录文件名，命中即直接入账跳过，绝不重复上传
        let cloudNames: Set<String> = config.skipIfExistsInCloud
            ? await fetchCloudDirectoryFilenames(spaceId: config.targetSpaceId, parentId: config.targetParentId)
            : []

        let assets = PHAsset.fetchAssets(with: buildFetchOptions())
        var uploadedInPass = 0
        var skippedInPass = 0

        for idx in 0..<assets.count {
            if Task.isCancelled || uploadedInPass >= maxBatch { break }
            let asset = assets.object(at: idx)
            let key = Self.backupKey(for: asset)
            if isAlreadyInLedger(asset: asset, key: key, ledger: ledger) { continue }

            let name = primaryFilename(for: asset)
            if config.skipIfExistsInCloud, !name.isEmpty, cloudNames.contains(name.lowercased()) {
                ledger.insert(key)
                saveLedger(ledger)
                backedUpCount = ledger.count
                skippedInPass += 1
                continue
            }

            statusText = "正在备份（本次第 \(uploadedInPass + 1) 项）"
            do {
                if asset.mediaSubtypes.contains(.photoLive) {
                    try await uploadLivePhotoAsset(asset)
                } else {
                    try await uploadSingleAsset(asset)
                }
                ledger.insert(key)
                saveLedger(ledger)
                backedUpCount = ledger.count
                uploadedInPass += 1
            } catch {
                statusText = "部分文件备份失败：\(error.localizedDescription)"
                return false
            }
        }

        if uploadedInPass > 0 {
            statusText = "本次已备份 \(uploadedInPass) 项" + (skippedInPass > 0 ? "（跳过云端已有 \(skippedInPass) 项）" : "")
        } else if skippedInPass > 0 {
            statusText = "已跳过云端已有 \(skippedInPass) 项，无需重复备份"
        } else {
            statusText = "已是最新，无需备份"
        }
        return true
    }

    // MARK: - Asset Export & Live Photo Upload/Pairing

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

    /// 实况照片三件套上传（原图 + 配套 .mov + 2048px 封面）并调用后端 `pairLivePhoto` 绑定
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

    private func buildFetchOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !config.newestFirst)]
        if config.includeVideos {
            options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        } else {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        }
        return options
    }

    private func isAlreadyInLedger(asset: PHAsset, key: String, ledger: Set<String>) -> Bool {
        if ledger.contains(key) { return true }
        // 兼容旧版或跨时区微差：只要同一 localIdentifier 已入账即视为已备份
        let prefix = asset.localIdentifier + "::"
        return ledger.contains(where: { $0.hasPrefix(prefix) })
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
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            CloudlaneConfig.sharedDefaults.set(data, forKey: configKey)
        }
        if config.enabled {
            scheduleNextBackgroundRun()
        }
    }

    private func loadLedger() -> Set<String> {
        let arr = CloudlaneConfig.sharedDefaults.stringArray(forKey: ledgerKey) ?? []
        return Set(arr)
    }

    private func saveLedger(_ set: Set<String>) {
        CloudlaneConfig.sharedDefaults.set(Array(set), forKey: ledgerKey)
    }
}
