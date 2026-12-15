import CoreLocation
import Foundation
import Photos
import UniformTypeIdentifiers

private struct MediaSourcePayload: Encodable {
    struct Album: Encodable { let id, title: String }
    let spaceId, nodeId, versionId, sha256: String
    let platform = "IOS"
    let deviceId, assetId, originalFilename, mediaSubtype: String
    let takenAtMs, modifiedAtMs: Int64?
    let width, height: Int?
    let durationMs: Int64?
    let favorite: Bool
    let nativeFlags: UInt
    let latitude, longitude, altitude: Double?
    let albums: [Album]
}

private struct ContentProof: Encodable {
    let spaceId, parentId, kind, sha256: String
    let size: Int64
    let videoSha256: String?
    let videoSize: Int64?
    let deviceId, assetId: String
    let modifiedAtMs: Int64?
    let originalFilename: String
    let ticket: String?
}

private struct BackupDecision: Decodable { let outcome: String }

struct BackupWorker {
    let config: PhotoBackupConfig
    let scope: String
    let deviceID: String
    let snapshot: BackupIndex
    let preview: Bool
    let validate: @MainActor () throws -> Void
    enum Result { case existing, verified, pending, skipped, committed, replaced, review }

    private func export(_ resource: PHAssetResource, to url: URL) async throws {
        try await validate()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        try Task.checkCancellation()
    }

    func process(_ asset: PHAsset, key: String, saved: BackupStore.Entry,
                 progress: @escaping @Sendable (Double, String) -> Void) async throws -> Result {
        var entry = saved
        let live = asset.mediaSubtypes.contains(.photoLive)
        let kind = live ? "LIVE" : (asset.mediaType == .video ? "VIDEO" : "IMAGE")
        let modified = asset.modificationDate.map { Int64($0.timeIntervalSince1970 * 1000) }
        if entry.tracks.isEmpty && snapshot.matches(id: asset.localIdentifier, modified: modified, kind: kind) {
            return .existing
        }

        let resources = PHAssetResource.assetResources(for: asset)
        guard let original = resources.first(where: {
            asset.mediaType == .video ? ($0.type == .video || $0.type == .fullSizeVideo) :
                ($0.type == .photo || $0.type == .fullSizePhoto)
        }) else { throw CloudlaneError.fileSystemError("原件暂不可用") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = (original.originalFilename as NSString).lastPathComponent
        let ext = UTType(original.uniformTypeIdentifier)?.preferredFilenameExtension ?? (name as NSString).pathExtension
        let file = directory.appendingPathComponent("original." + ext)
        let movie = directory.appendingPathComponent("paired.mov")
        let poster = directory.appendingPathComponent("poster.jpg")
        progress(0.04, "核验原件")
        try await export(original, to: file)
        let sha = try StreamHasher.sha256Hex(of: file)
        func size(_ url: URL) throws -> Int64 {
            guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
                throw CloudlaneError.fileSystemError("原件读取不完整")
            }
            return Int64(bytes)
        }
        var content = BackupIndex.Content(hash: sha, size: try size(file), kind: kind)
        if live {
            guard let video = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else {
                throw CloudlaneError.fileSystemError("实况视频暂不可用")
            }
            try await export(video, to: movie)
            content.videoHash = try StreamHasher.sha256Hex(of: movie)
            content.videoSize = try size(movie)
        }
        let known = snapshot.contains(content)
        if preview && known { return .verified }
        if !known && entry.tracks.isEmpty && snapshot.needsReview(content) { return .review }
        if preview { return .pending }
        try await validate()
        guard let current = PHAsset.fetchAssets(withLocalIdentifiers: [asset.localIdentifier], options: nil).firstObject,
              PhotoBackupEngine.backupKey(for: current) == key else { throw CancellationError() }

        if live && entry.ticket == nil {
            entry.ticket = UUID().uuidString
            try await BackupStore.shared.save(entry, scope: scope, key: key)
        }
        let proof = ContentProof(spaceId: config.targetSpaceId, parentId: config.targetParentId,
            kind: kind, sha256: sha, size: content.size, videoSha256: content.videoHash,
            videoSize: content.videoSize, deviceId: deviceID, assetId: BackupIndex.digest(asset.localIdentifier),
            modifiedAtMs: modified, originalFilename: String(name.prefix(200)), ticket: entry.ticket)
        func reconcile() async throws -> String {
            try await validate()
            let reply: BackupDecision = try await APIClient.shared.post("/v1/media/backup/reconcile", body: proof)
            return reply.outcome
        }
        if live || (known && entry.tracks.isEmpty) {
            switch try await reconcile() {
            case "REUSED": return .existing
            case "RESERVED" where live && !known: break
            case "BUSY": throw CloudlaneError.networkError("另一项任务正在备份此实况，稍后复核")
            default: throw CloudlaneError.networkError("云端内容已变化，等待重新核验")
            }
        }

        // 请求号先于网络请求落盘，响应丢失时重放同一会话。已完成的资源只补写元数据或绑定。
        func transfer(_ role: String, _ url: URL, _ filename: String, _ digest: String) async throws -> String {
            try await validate()
            var track = entry.tracks[role] ?? BackupStore.Track()
            if entry.tracks[role] == nil { track.protocolVersion = live ? 1 : 2 }
            if let prior = track.digest, prior != digest && role != "poster" {
                throw CloudlaneError.fileSystemError("原件内容已变化，请重新核验")
            }
            if let node = track.node { return node }
            track.digest = digest
            entry.tracks[role] = track
            entry.policy = entry.policy ?? config.conflictPolicy
            try await BackupStore.shared.save(entry, scope: scope, key: key)
            try await validate()
            let receipt: TransferEngine.PipelineUploadReceipt
            do {
                receipt = try await TransferEngine.uploadPartsForPipeline(fileURL: url, spaceId: config.targetSpaceId,
                    parentId: config.targetParentId, displayName: filename, backupConflict: live ? "LIVE" : entry.policy,
                    wifiOnly: config.wifiOnly, requestId: track.requestId, digest: digest, protocolVersion: track.protocolVersion ?? 1, onProgress: progress)
            } catch CloudlaneError.apiError(_, _, let status) where status == 404 || status == 410 {
                // 下次先重新拉取云端快照，再为已过期且没有完成结果的会话分配新请求号。
                entry.tracks.removeValue(forKey: role)
                try await BackupStore.shared.save(entry, scope: scope, key: key)
                throw CloudlaneError.networkError("会话已过期，等待重新核验")
            }
            try await validate()
            let (id, outcome) = try await TransferEngine.finalizePipelineReceipt(receipt)
            track.outcome = outcome
            if id.isEmpty {
                guard !live && entry.policy == "SKIP" else { throw CloudlaneError.networkError("上传未完成") }
                return ""
            }
            track.node = id
            entry.tracks[role] = track
            try await BackupStore.shared.save(entry, scope: scope, key: key)
            return id
        }

        let stem = "Live-" + BackupIndex.digest(scope + "|" + key).prefix(32)
        let role = live ? "photo" : "file"
        let node = try await transfer(role, file, live ? stem + "." + ext : name, sha)
        if node.isEmpty { return .skipped }
        try await validate()
        if !live && entry.tracks[role]?.outcome == "REUSED" {
            guard try await reconcile() == "REUSED" else { throw CloudlaneError.networkError("云端文件已变化") }
            return .existing
        }
        if entry.tracks[role]?.version == nil {
            let versions = try await DriveAPI.versions(spaceId: config.targetSpaceId, nodeId: node)
            guard let version = versions.first(where: { $0.current == true }) ?? versions.first,
                  version.sha256 == nil || version.sha256?.lowercased() == sha else {
                throw CloudlaneError.networkError("云端版本已变化")
            }
            entry.tracks[role]?.version = version.id
            try await BackupStore.shared.save(entry, scope: scope, key: key)
        }
        guard let version = entry.tracks[role]?.version else { throw CloudlaneError.networkError("缺少文件版本") }
        var videoID: String?, posterID: String?
        if let videoSHA = content.videoHash {
            videoID = try await transfer("video", movie, stem + ".MOV", videoSHA)
            try LivePhotoComposer.writePhoto(source: file, destination: poster, identifier: nil, maxPixels: 2048)
            posterID = try await transfer("poster", poster, stem + ".preview.jpg", StreamHasher.sha256Hex(of: poster))
        }
        progress(0.97, "保存相册信息")
        var albums: [MediaSourcePayload.Album] = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil).enumerateObjects { album, _, stop in
            if let title = album.localizedTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                albums.append(.init(id: BackupIndex.digest(album.localIdentifier), title: String(title.prefix(120))))
            }
            if albums.count >= 200 { stop.pointee = true }
        }
        let location = config.includeLocation ? asset.location : nil
        let subtype = asset.mediaSubtypes.contains(.photoScreenshot) ? "SCREENSHOT" :
            (asset.mediaSubtypes.contains(.photoPanorama) ? "PANORAMA" : "PHOTO")
        let source = MediaSourcePayload(spaceId: config.targetSpaceId, nodeId: node, versionId: version, sha256: sha,
            deviceId: deviceID, assetId: BackupIndex.digest(asset.localIdentifier), originalFilename: String(name.prefix(200)),
            mediaSubtype: kind == "IMAGE" ? subtype : kind,
            takenAtMs: asset.creationDate.map { Int64($0.timeIntervalSince1970 * 1000) }, modifiedAtMs: modified,
            width: asset.pixelWidth > 0 ? asset.pixelWidth : nil, height: asset.pixelHeight > 0 ? asset.pixelHeight : nil,
            durationMs: asset.duration.isFinite && asset.duration > 0 ? Int64(asset.duration * 1000) : nil,
            favorite: asset.isFavorite, nativeFlags: asset.mediaSubtypes.rawValue,
            latitude: location?.coordinate.latitude, longitude: location?.coordinate.longitude,
            altitude: location.flatMap { $0.verticalAccuracy >= 0 ? $0.altitude : nil }, albums: albums)
        try await validate()
        try await APIClient.shared.postVoid("/v1/media/source", body: source)
        if let videoID, let posterID {
            try await validate()
            try await DriveAPI.pairLivePhoto(spaceId: config.targetSpaceId, nodeId: node, versionId: version,
                                             videoNodeId: videoID, posterNodeId: posterID, backupTicket: entry.ticket)
        }
        return entry.tracks[role]?.outcome == "REPLACED" ? .replaced : .committed
    }
}
