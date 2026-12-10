import BackgroundTasks
import Foundation
import Observation
import Photos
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
    public var conflictPolicy: String = "KEEP_BOTH"
    public var selectedAlbumIds: [String] = []
}

public struct PhotoAlbumSummary: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let count: Int
}

/// 原生相册自动备份引擎（PhotoKit + BGTaskScheduler；上传完全复用 TransferEngine，零重复上传代码）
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
    public private(set) var albums: [PhotoAlbumSummary] = []

    private let configKey = "cloudlane.photoBackup.config"
    private let ledgerKey = "cloudlane.photoBackup.ledger"
    private var runningTask: Task<Void, Never>?

    private init() {
        if let data = CloudlaneConfig.sharedDefaults.data(forKey: configKey),
           let decoded = try? JSONDecoder().decode(PhotoBackupConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = PhotoBackupConfig()
        }
        self.backedUpCount = loadLedger().count
    }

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

    public func resetLedger() {
        CloudlaneConfig.sharedDefaults.removeObject(forKey: ledgerKey)
        backedUpCount = 0
        statusText = "已重置备份记录"
    }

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
        statusText = "正在扫描相册增量..."
        defer { isRunning = false }

        var ledger = loadLedger()
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !config.newestFirst)]
        if !config.includeVideos {
            options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        }

        let assets = PHAsset.fetchAssets(with: options)
        var uploadedInPass = 0
        let totalCount = assets.count

        for idx in 0..<totalCount {
            if Task.isCancelled || uploadedInPass >= maxBatch { break }
            let asset = assets.object(at: idx)
            let fingerprint = "\(asset.localIdentifier)_\(asset.modificationDate?.timeIntervalSince1970 ?? 0)"
            if ledger.contains(fingerprint) { continue }

            statusText = "正在备份（本次第 \(uploadedInPass + 1) 项）"
            if let exportedURL = await exportPrimaryResource(for: asset) {
                defer { try? FileManager.default.removeItem(at: exportedURL) }
                do {
                    _ = try await TransferEngine.shared.uploadAndAwait(
                        fileURL: exportedURL,
                        spaceId: config.targetSpaceId,
                        parentId: config.targetParentId,
                        displayName: exportedURL.lastPathComponent,
                        backupConflict: config.conflictPolicy
                    )
                    ledger.insert(fingerprint)
                    saveLedger(ledger)
                    backedUpCount = ledger.count
                    uploadedInPass += 1
                } catch {
                    statusText = "部分文件备份失败：\(error.localizedDescription)"
                    return false
                }
            }
        }

        statusText = uploadedInPass > 0 ? "本次已备份 \(uploadedInPass) 项" : "已是最新，无需备份"
        return true
    }

    private func exportPrimaryResource(for asset: PHAsset) async -> URL? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let resource = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }) ?? resources.first else {
            return nil
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-backup", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dest = tempDir.appendingPathComponent("\(UUID().uuidString)_\(resource.originalFilename)")
        let reqOpts = PHAssetResourceRequestOptions()
        reqOpts.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().writeData(for: resource, toFile: dest, options: reqOpts) { error in
                continuation.resume(returning: error == nil ? dest : nil)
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
