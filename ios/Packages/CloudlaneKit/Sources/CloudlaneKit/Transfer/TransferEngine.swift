import CryptoKit
import Foundation
import Observation

public enum TransferKind: String, Codable, Sendable {
    case upload
    case download
}

public enum TransferStatus: String, Codable, Sendable {
    case queued
    case hashing
    case transferring
    case finalizing
    case paused
    case completed
    case failed
    case cancelled
}

public struct TransferTaskItem: Identifiable, Sendable, Hashable {
    public let id: String
    public let kind: TransferKind
    public let name: String
    public let spaceId: String
    public let parentId: String
    public let nodeId: String?
    public let localURL: URL
    public let totalBytes: Int64
    public var transferredBytes: Int64
    public var status: TransferStatus
    public var statusDetail: String
    public var errorMessage: String?
    public var uploadSessionId: String?
    public var resultingNodeId: String?
    public let createdAt: Date

    public var progress: Double {
        guard totalBytes > 0 else { return status == .completed ? 1 : 0 }
        return min(1.0, max(0.0, Double(transferredBytes) / Double(totalBytes)))
    }
}

/// 流式 SHA-256 计算工具（4MB 分块读取，大文件不占内存）
public enum StreamHasher {
    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let bufferSize = 4 * 1024 * 1024
        while let chunk = try handle.read(upToCount: bufferSize), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// 唯一传输引擎（手动上传、相册备份、文档扫描、离线下载、Share Extension、File Provider 全部复用）
@MainActor
@Observable
public final class TransferEngine {
    public static let shared = TransferEngine()

    public private(set) var tasks: [TransferTaskItem] = []
    public var maxConcurrentTransfers: Int = 3

    private var runningJobs: [String: Task<Void, Never>] = [:]

    private init() {}

    public var activeCount: Int {
        tasks.filter { [.queued, .hashing, .transferring, .finalizing].contains($0.status) }.count
    }

    public var overallProgress: Double {
        let active = tasks.filter { [.queued, .hashing, .transferring, .finalizing].contains($0.status) }
        guard !active.isEmpty else { return 0 }
        let total = active.reduce(Int64(0)) { $0 + max(1, $1.totalBytes) }
        let done = active.reduce(Int64(0)) { $0 + min($1.totalBytes, $1.transferredBytes) }
        return Double(done) / Double(max(1, total))
    }

    // MARK: - Enqueue APIs

    @discardableResult
    public func enqueueUpload(
        fileURL: URL,
        spaceId: String,
        parentId: String,
        displayName: String? = nil,
        backupConflict: String? = nil
    ) -> TransferTaskItem {
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let item = TransferTaskItem(
            id: UUID().uuidString,
            kind: .upload,
            name: displayName ?? fileURL.lastPathComponent,
            spaceId: spaceId,
            parentId: parentId,
            nodeId: nil,
            localURL: fileURL,
            totalBytes: size,
            transferredBytes: 0,
            status: .queued,
            statusDetail: "等待上传",
            errorMessage: nil,
            uploadSessionId: nil,
            resultingNodeId: nil,
            createdAt: Date()
        )
        tasks.insert(item, at: 0)
        scheduleNext(backupConflict: backupConflict)
        syncLiveActivity()
        return item
    }

    /// 三段式备份流水线专用：完成「哈希 → 建会话 → 后台托管分片上传」后立即返回收尾凭据，不阻塞等待服务端 /finalize 合并
    public struct PipelineUploadReceipt: Sendable {
        public let uploadId: String
        public let sha256: String
        public let backupConflict: String?
        public let completedFileId: String?
        var outcome: String? = nil
    }

    public nonisolated static func uploadPartsForPipeline(
        fileURL: URL,
        spaceId: String,
        parentId: String,
        displayName: String,
        backupConflict: String?,
        wifiOnly: Bool, requestId: String, digest: String, protocolVersion: Int,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> PipelineUploadReceipt {
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        onProgress?(0.08, "准备中")
        let sha256 = digest
        try Task.checkCancellation()
        onProgress?(0.15, "准备中")

        let mime = CloudlaneFormatters.mimeType(for: fileURL)
        var session = try await DriveAPI.createUploadSession(
            spaceId: spaceId,
            parentId: parentId,
            name: displayName,
            size: size,
            mimeType: mime,
            expectedSha256: sha256,
            backupConflict: backupConflict, requestId: requestId, backupProtocol: String(protocolVersion)
        )

        // 秒传或跳过直接完成，无需进传输与收尾池
        if session.status == "COMPLETED" && (session.fileId ?? "").isEmpty {
            throw CloudlaneError.networkError("未收到云端文件编号")
        }
        if session.status == "COMPLETED" || session.status == "SKIPPED" {
            onProgress?(1.0, "已完成")
            return PipelineUploadReceipt(uploadId: session.id, sha256: sha256, backupConflict: backupConflict, completedFileId: session.fileId ?? "", outcome: session.backupOutcome)
        }

        if session.status == "PROCESSING" || session.status == "QUEUED" {
            return PipelineUploadReceipt(uploadId: session.id, sha256: sha256, backupConflict: backupConflict, completedFileId: nil)
        }
        var directSucceeded = false
        if session.uploadMode == "DIRECT" {
            var fallbackAllowed = true
            do {
                let direct = try await DriveAPI.directUploadInfo(uploadId: session.id)
                fallbackAllowed = direct.fallbackAllowed ?? true
                let partSize = max(1, session.chunkSize)
                let partCount = max(1, session.chunkCount)
                let uploaded = Set(direct.received ?? session.received ?? [])
                let handle = try FileHandle(forReadingFrom: fileURL)
                defer { try? handle.close() }

                let sliceDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-bg-parts", isDirectory: true)
                try? FileManager.default.createDirectory(at: sliceDir, withIntermediateDirectories: true)

                for index in 0..<partCount {
                    try Task.checkCancellation()
                    if uploaded.contains(index) {
                        let ratio = 0.15 + 0.78 * (Double(index + 1) / Double(partCount))
                        onProgress?(ratio, "\(Int(ratio * 100))%")
                        continue
                    }
                    let presigned = try await DriveAPI.presignedPartURL(uploadId: session.id, partIndex: index)
                    guard let url = URL(string: presigned.uploadUrl), !presigned.uploadUrl.isEmpty else {
                        throw CloudlaneError.networkError("上传地址无效")
                    }
                    try handle.seek(toOffset: UInt64(index) * UInt64(partSize))
                    let chunk = try handle.read(upToCount: partSize) ?? Data()
                    let sliceURL = sliceDir.appendingPathComponent("\(session.id)_\(index)_\(UUID().uuidString).part")
                    try chunk.write(to: sliceURL, options: .atomic)
                    try await BackgroundTransferCoordinator.shared.uploadPartFile(
                        to: url,
                        method: presigned.method ?? "PUT",
                        headers: presigned.headers,
                        fileURL: sliceURL,
                        wifiOnly: wifiOnly,
                        useBackgroundSession: await PhotoBackupEngine.shared.inBackground
                    ) { sent, expected in
                        let partFrac = expected > 0 ? min(1.0, Double(sent) / Double(expected)) : 0
                        let overall = 0.15 + 0.78 * ((Double(index) + partFrac) / Double(partCount))
                        onProgress?(overall, "\(Int(overall * 100))%")
                    }
                }
                directSucceeded = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !fallbackAllowed { throw error }
                session = try await DriveAPI.fallbackUpload(uploadId: session.id)
            }
        }

        if !directSucceeded {
            let chunkSize = max(1, session.chunkSize)
            let chunkCount = max(1, session.chunkCount)
            let received = Set(session.received ?? [])
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            for index in 0..<chunkCount {
                try Task.checkCancellation()
                if received.contains(index) { continue }
                try handle.seek(toOffset: UInt64(index) * UInt64(chunkSize))
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                try await DriveAPI.uploadChunk(uploadId: session.id, index: index, data: chunk, filename: displayName)
                let overall = 0.15 + 0.78 * (Double(index + 1) / Double(chunkCount))
                onProgress?(overall, "\(Int(overall * 100))%")
            }
        }

        onProgress?(0.95, "处理中")
        return PipelineUploadReceipt(uploadId: session.id, sha256: sha256, backupConflict: backupConflict, completedFileId: nil)
    }

    public nonisolated static func finalizePipelineReceipt(_ receipt: PipelineUploadReceipt) async throws -> (String, String?) {
        if let completed = receipt.completedFileId { return (completed, receipt.outcome) }
        var session = try await DriveAPI.finalizeUpload(
            uploadId: receipt.uploadId,
            expectedSha256: receipt.sha256,
            backupConflict: receipt.backupConflict
        )
        var attempts = 0
        while session.status == "QUEUED" || session.status == "PROCESSING" {
            try Task.checkCancellation()
            attempts += 1
            if attempts > 180 {
                throw CloudlaneError.networkError("上传处理超时，请稍后重试")
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            session = try await DriveAPI.getUploadSession(uploadId: receipt.uploadId)
        }
        if session.status == "COMPLETED" && (session.fileId ?? "").isEmpty {
            throw CloudlaneError.networkError("未收到云端文件编号")
        }
        if session.status == "COMPLETED" || session.status == "SKIPPED" {
            return (session.fileId ?? "", session.backupOutcome)
        }
        throw CloudlaneError.networkError(session.completionError ?? session.errorMessage ?? "上传失败")
    }

    /// 供相册备份/文档扫描等需要等待结果的调用方直接复用同一上传管线
    public func uploadAndAwait(
        fileURL: URL,
        spaceId: String,
        parentId: String,
        displayName: String? = nil,
        backupConflict: String? = nil
    ) async throws -> String {
        let item = enqueueUpload(
            fileURL: fileURL,
            spaceId: spaceId,
            parentId: parentId,
            displayName: displayName,
            backupConflict: backupConflict
        )
        while true {
            try Task.checkCancellation()
            if let current = tasks.first(where: { $0.id == item.id }) {
                switch current.status {
                case .completed:
                    return current.resultingNodeId ?? ""
                case .failed:
                    throw CloudlaneError.networkError(current.errorMessage ?? "上传失败")
                case .cancelled:
                    throw CloudlaneError.cancelled
                default:
                    break
                }
            } else {
                throw CloudlaneError.cancelled
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    @discardableResult
    public func enqueueDownload(node: DriveNode, versionId: String? = nil, saveOffline: Bool = true) -> TransferTaskItem {
        let destURL = OfflineCacheStore.shared.localURL(for: node, versionId: versionId, offline: saveOffline)
        let item = TransferTaskItem(
            id: UUID().uuidString,
            kind: .download,
            name: node.name,
            spaceId: node.spaceId,
            parentId: node.parentId,
            nodeId: node.id,
            localURL: destURL,
            totalBytes: node.size,
            transferredBytes: 0,
            status: .queued,
            statusDetail: "等待下载",
            errorMessage: nil,
            uploadSessionId: versionId,
            resultingNodeId: node.id,
            createdAt: Date()
        )
        tasks.insert(item, at: 0)
        scheduleNext(backupConflict: nil)
        syncLiveActivity()
        return item
    }

    // MARK: - Queue Controls

    public func pause(taskId: String) {
        runningJobs[taskId]?.cancel()
        runningJobs.removeValue(forKey: taskId)
        updateTask(taskId) {
            if [.queued, .hashing, .transferring].contains($0.status) {
                $0.status = .paused
                $0.statusDetail = "已暂停"
            }
        }
        scheduleNext(backupConflict: nil)
        syncLiveActivity()
    }

    public func resume(taskId: String) {
        updateTask(taskId) {
            if $0.status == .paused || $0.status == .failed {
                $0.status = .queued
                $0.errorMessage = nil
                $0.statusDetail = "等待恢复"
            }
        }
        scheduleNext(backupConflict: nil)
        syncLiveActivity()
    }

    public func cancel(taskId: String) {
        runningJobs[taskId]?.cancel()
        runningJobs.removeValue(forKey: taskId)
        if let item = tasks.first(where: { $0.id == taskId }), let sessionId = item.uploadSessionId, item.kind == .upload {
            Task { try? await DriveAPI.cancelUploadSession(uploadId: sessionId) }
        }
        updateTask(taskId) {
            $0.status = .cancelled
            $0.statusDetail = "已取消"
        }
        scheduleNext(backupConflict: nil)
        syncLiveActivity()
    }

    public func clearFinished() {
        tasks.removeAll { [.completed, .cancelled].contains($0.status) }
        syncLiveActivity()
    }

    public func pauseAll() {
        let activeIds = tasks.filter { [.queued, .hashing, .transferring].contains($0.status) }.map(\.id)
        for id in activeIds { pause(taskId: id) }
    }

    public func retryAllFailedOrPaused() {
        let ids = tasks.filter { $0.status == .failed || $0.status == .paused }.map(\.id)
        for id in ids { resume(taskId: id) }
    }

    // MARK: - Execution Scheduler

    private func scheduleNext(backupConflict: String?) {
        while runningJobs.count < maxConcurrentTransfers,
              let next = tasks.first(where: { $0.status == .queued && runningJobs[$0.id] == nil }) {
            let taskId = next.id
            let job = Task { [weak self] in
                guard let self else { return }
                if next.kind == .upload {
                    await self.runUpload(taskId: taskId, backupConflict: backupConflict)
                } else {
                    await self.runDownload(taskId: taskId)
                }
                self.runningJobs.removeValue(forKey: taskId)
                self.scheduleNext(backupConflict: nil)
                self.syncLiveActivity()
            }
            runningJobs[taskId] = job
        }
    }

    private func runUpload(taskId: String, backupConflict: String?) async {
        guard let item = tasks.first(where: { $0.id == taskId }) else { return }
        do {
            updateTask(taskId) { $0.status = .hashing; $0.statusDetail = "准备上传" }
            let fileURL = item.localURL
            let sha256 = try await Task.detached(priority: .utility) {
                try StreamHasher.sha256Hex(of: fileURL)
            }.value
            try Task.checkCancellation()

            updateTask(taskId) { $0.status = .transferring; $0.statusDetail = "正在上传" }
            let mime = CloudlaneFormatters.mimeType(for: fileURL)
            var session = try await DriveAPI.createUploadSession(
                spaceId: item.spaceId,
                parentId: item.parentId,
                name: item.name,
                size: item.totalBytes,
                mimeType: mime,
                expectedSha256: sha256,
                backupConflict: backupConflict
            )
            updateTask(taskId) { $0.uploadSessionId = session.id }

            if session.status == "COMPLETED" {
                updateTask(taskId) {
                    $0.transferredBytes = $0.totalBytes
                    $0.status = .completed
                    $0.statusDetail = "上传完成"
                    $0.resultingNodeId = session.fileId
                }
                return
            }

            // 按后端契约：uploadMode == "DIRECT" 时直接上传到对象存储预签名 URL
            var directSucceeded = false
            if session.uploadMode == "DIRECT" {
                var fallbackAllowed = true
                do {
                    let direct = try await DriveAPI.directUploadInfo(uploadId: session.id)
                    fallbackAllowed = direct.fallbackAllowed ?? true
                    try await uploadPartsDirect(taskId: taskId, session: session, direct: direct, fileURL: fileURL)
                    directSucceeded = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if !fallbackAllowed {
                        throw error
                    }
                    session = try await DriveAPI.fallbackUpload(uploadId: session.id)
                }
            }

            if !directSucceeded {
                try await uploadPartsFallback(taskId: taskId, session: session, fileURL: fileURL)
            }

            updateTask(taskId) { $0.status = .finalizing; $0.statusDetail = "即将完成" }
            let finalFileId = try await waitForFinalize(
                uploadId: session.id,
                expectedSha256: sha256,
                backupConflict: backupConflict
            )
            updateTask(taskId) {
                $0.transferredBytes = $0.totalBytes
                $0.status = .completed
                $0.statusDetail = "上传完成"
                $0.resultingNodeId = finalFileId
            }
        } catch is CancellationError {
            // paused or cancelled already updated status
        } catch {
            updateTask(taskId) {
                if $0.status != .paused && $0.status != .cancelled {
                    $0.status = .failed
                    $0.errorMessage = error.localizedDescription
                    $0.statusDetail = "上传失败"
                }
            }
        }
    }

    private func uploadPartsDirect(taskId: String, session: UploadSession, direct: DirectUploadInfo, fileURL: URL) async throws {
        let partSize = max(1, session.chunkSize)
        let partCount = max(1, session.chunkCount)
        let uploaded = Set(direct.received ?? session.received ?? [])
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        for index in 0..<partCount {
            try Task.checkCancellation()
            let offset = UInt64(index) * UInt64(partSize)
            if uploaded.contains(index) {
                let done = min(Int64(offset) + Int64(partSize), tasks.first(where: { $0.id == taskId })?.totalBytes ?? 0)
                updateTask(taskId) { $0.transferredBytes = done }
                continue
            }
            let presigned = try await DriveAPI.presignedPartURL(uploadId: session.id, partIndex: index)
            guard let url = URL(string: presigned.uploadUrl), !presigned.uploadUrl.isEmpty else {
                throw CloudlaneError.networkError("上传地址无效")
            }
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: partSize) ?? Data()
            let sliceDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-bg-parts", isDirectory: true)
            try? FileManager.default.createDirectory(at: sliceDir, withIntermediateDirectories: true)
            let sliceURL = sliceDir.appendingPathComponent("\(session.id)_\(index)_\(UUID().uuidString).part")
            try chunk.write(to: sliceURL, options: .atomic)
            try await BackgroundTransferCoordinator.shared.uploadPartFile(
                to: url,
                method: presigned.method ?? "PUT",
                headers: presigned.headers,
                fileURL: sliceURL,
                wifiOnly: false
            )
            updateTask(taskId) {
                $0.transferredBytes = min($0.totalBytes, Int64(offset) + Int64(chunk.count))
                $0.statusDetail = "正在上传 \(Int($0.progress * 100))%"
            }
            syncLiveActivity()
        }
    }

    private func uploadPartsFallback(taskId: String, session: UploadSession, fileURL: URL) async throws {
        let chunkSize = max(1, session.chunkSize)
        let chunkCount = max(1, session.chunkCount)
        let received = Set(session.received ?? [])
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        for index in 0..<chunkCount {
            try Task.checkCancellation()
            let offset = UInt64(index) * UInt64(chunkSize)
            if received.contains(index) {
                let done = min(Int64(offset) + Int64(chunkSize), tasks.first(where: { $0.id == taskId })?.totalBytes ?? 0)
                updateTask(taskId) { $0.transferredBytes = done }
                continue
            }
            try handle.seek(toOffset: offset)
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            try await DriveAPI.uploadChunk(uploadId: session.id, index: index, data: chunk, filename: session.name)
            updateTask(taskId) {
                $0.transferredBytes = min($0.totalBytes, Int64(offset) + Int64(chunk.count))
                $0.statusDetail = "正在上传 \(Int($0.progress * 100))%"
            }
            syncLiveActivity()
        }
    }

    private func waitForFinalize(uploadId: String, expectedSha256: String?, backupConflict: String?) async throws -> String {
        var session = try await DriveAPI.finalizeUpload(uploadId: uploadId, expectedSha256: expectedSha256, backupConflict: backupConflict)
        var attempts = 0
        while session.status == "QUEUED" || session.status == "PROCESSING" {
            try Task.checkCancellation()
            attempts += 1
            if attempts > 180 {
                throw CloudlaneError.networkError("上传处理超时，请稍后重试")
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            session = try await DriveAPI.getUploadSession(uploadId: uploadId)
        }
        if session.status == "COMPLETED" || session.status == "SKIPPED" {
            return session.fileId ?? ""
        }
        throw CloudlaneError.networkError(session.completionError ?? session.errorMessage ?? "上传失败")
    }

    private func runDownload(taskId: String) async {
        guard let item = tasks.first(where: { $0.id == taskId }), let nodeId = item.nodeId else { return }
        do {
            updateTask(taskId) { $0.status = .transferring; $0.statusDetail = "正在下载" }
            let tempURL: URL
            if let receipt = try? await DriveAPI.downloadURL(spaceId: item.spaceId, nodeId: nodeId, versionId: item.uploadSessionId),
               receipt.mode == "DIRECT",
               let directURL = URL(string: receipt.url) {
                let (downloaded, resp) = try await URLSession.shared.download(from: directURL)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw CloudlaneError.networkError("直链下载失败")
                }
                tempURL = downloaded
            } else {
                let path = "/v1/spaces/\(item.spaceId)/nodes/\(nodeId)/content"
                let (downloaded, _) = try await APIClient.shared.downloadToFile(
                    path,
                    options: APIRequestOptions(query: ["versionId": item.uploadSessionId], timeout: 300)
                )
                tempURL = downloaded
            }

            try OfflineCacheStore.shared.commitDownloadedFile(tempURL: tempURL, destinationURL: item.localURL)
            let finalSize = (try? item.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? item.totalBytes
            let downloadedNode = DriveNode(
                id: nodeId,
                spaceId: item.spaceId,
                parentId: item.parentId,
                name: item.name,
                nodeType: .file,
                size: finalSize,
                mimeType: CloudlaneFormatters.mimeType(for: item.localURL),
                currentVersionId: item.uploadSessionId
            )
            OfflineCacheStore.shared.saveOfflineRecord(node: downloadedNode, versionId: item.uploadSessionId, fileURL: item.localURL)
            updateTask(taskId) {
                $0.transferredBytes = finalSize
                $0.status = .completed
                $0.statusDetail = "已保存到离线文件"
            }
        } catch is CancellationError {
            // handled
        } catch {
            updateTask(taskId) {
                if $0.status != .paused && $0.status != .cancelled {
                    $0.status = .failed
                    $0.errorMessage = error.localizedDescription
                    $0.statusDetail = "下载失败"
                }
            }
        }
    }

    private func updateTask(_ id: String, mutate: (inout TransferTaskItem) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[idx])
    }

    private func syncLiveActivity() {
        let active = tasks.filter { [.queued, .hashing, .transferring, .finalizing].contains($0.status) }
        if active.isEmpty {
            TransferLiveActivityManager.shared.endAll()
        } else if let top = active.first {
            TransferLiveActivityManager.shared.update(
                title: top.kind == .upload ? "正在上传 \(top.name)" : "正在下载 \(top.name)",
                activeCount: active.count,
                progress: overallProgress,
                detail: top.statusDetail
            )
        }
    }
}
