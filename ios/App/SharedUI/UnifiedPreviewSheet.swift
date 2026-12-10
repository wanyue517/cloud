import AVFoundation
import CloudlaneKit
import Photos
import QuickLook
import SwiftUI

/// 唯一全格式预览路由容器（原生图片直看 / 实况 / 原生视频 / 后台音频 / QuickLook + 批注回传 / 文本 / 压缩包 / 表格）
struct UnifiedPreviewSheet: View {
    let node: DriveNode
    var onMutated: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var localFileURL: URL?
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var category: FileCategory { FileCategory.detect(node: node) }

    var body: some View {
        NavigationStack {
            Group {
                if node.livePhoto {
                    LivePhotoPreviewView(node: node)
                } else {
                    switch category {
                    case .image:
                        NativeImagePreviewView(node: node)
                    case .video:
                        NativeVideoPreviewContainer(node: node)
                            .ignoresSafeArea()
                    case .audio:
                        audioPlayerView
                    case .markdown, .code:
                        TextCodePreviewView(node: node)
                    case .archive:
                        ArchivePreviewView(node: node)
                    case .spreadsheet:
                        ExcelPreviewView(node: node)
                    default:
                        quickLookContainer
                    }
                }
            }
            .navigationTitle(node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        _ = TransferEngine.shared.enqueueDownload(node: node, versionId: node.currentVersionId, saveOffline: true)
                        ToastCenter.shared.show("已加入离线下载")
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }
        }
    }

    // MARK: - QuickLook (+ 批注回传新版本)

    @ViewBuilder
    private var quickLookContainer: some View {
        if let localFileURL {
            QuickLookEditableView(url: localFileURL) { editedURL in
                Task { await uploadAnnotatedVersion(from: editedURL) }
            }
        } else if isLoading {
            ProgressView("加载中…")
                .task { await prepareLocalFile() }
        } else {
            EmptyStateView(icon: "exclamationmark.triangle", title: "无法打开文件", subtitle: errorMessage ?? "请稍后重试", actionTitle: "重试") {
                isLoading = true
                errorMessage = nil
                Task { await prepareLocalFile() }
            }
        }
    }

    private func prepareLocalFile() async {
        if let existing = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId) {
            localFileURL = existing
            isLoading = false
            return
        }
        do {
            let dest = OfflineCacheStore.shared.localURL(for: node, versionId: node.currentVersionId, offline: false)
            let temp: URL
            if let receipt = try? await DriveAPI.downloadURL(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId),
               receipt.mode == "DIRECT",
               let directURL = URL(string: receipt.url) {
                let (downloaded, resp) = try await URLSession.shared.download(from: directURL)
                guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw CloudlaneError.networkError("文件加载失败")
                }
                temp = downloaded
            } else {
                let (downloaded, _) = try await APIClient.shared.downloadToFile(
                    "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/content",
                    options: APIRequestOptions(query: ["versionId": node.currentVersionId], timeout: 120)
                )
                temp = downloaded
            }
            try OfflineCacheStore.shared.commitDownloadedFile(tempURL: temp, destinationURL: dest)
            localFileURL = dest
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func uploadAnnotatedVersion(from url: URL) async {
        do {
            let data = try Data(contentsOf: url)
            _ = try await DriveAPI.replaceFile(node, fileData: data)
            ToastCenter.shared.show("修改已保存")
            onMutated?()
        } catch {
            ToastCenter.shared.show("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    // MARK: - Audio Preview

    private var audioPlayerView: some View {
        let mgr = AudioPlayerManager.shared
        return VStack(spacing: 24) {
            Spacer()
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.pink.opacity(0.14))
                .frame(width: 160, height: 160)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(.pink)
                }
            Text(node.name)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { mgr.currentTime },
                        set: { mgr.seek(to: $0) }
                    ),
                    in: 0...max(1, mgr.duration)
                )
                HStack {
                    Text(CloudlaneFormatters.formatDuration(mgr.currentTime))
                    Spacer()
                    Text(CloudlaneFormatters.formatDuration(mgr.duration))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)

            HStack(spacing: 32) {
                Menu("\(String(format: "%.2gx", mgr.playbackRate))") {
                    ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(String(format: "%.2gx", rate))") { mgr.setRate(rate) }
                    }
                }
                .font(.subheadline.weight(.semibold))

                Button { mgr.seek(to: max(0, mgr.currentTime - 15)) } label: {
                    Image(systemName: "gobackward.15").font(.title2)
                }
                Button { mgr.togglePlayPause() } label: {
                    Image(systemName: mgr.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 58))
                }
                Button { mgr.seek(to: min(mgr.duration, mgr.currentTime + 15)) } label: {
                    Image(systemName: "goforward.15").font(.title2)
                }
            }
            Spacer()
        }
        .onAppear {
            if mgr.currentNode?.id != node.id {
                mgr.play(node: node)
            }
        }
    }
}

// MARK: - 秒开原生图片预览（缩略图占位 -> 高清屏显图 -> 支持双指缩放/双击放大/保存相册）

struct NativeImagePreviewView: View {
    let node: DriveNode

    @State private var image: UIImage?
    @State private var rawData: Data?
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var saving = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = max(1.0, min(5.0, lastScale * value.magnification))
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.25)) {
                            scale = scale > 1.2 ? 1.0 : 2.5
                            lastScale = scale
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loading {
                ProgressView()
                    .tint(.white)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.6))
                    Text(errorMessage ?? "图片加载失败")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                    Button("重试") {
                        Task { await loadImage() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if image != nil {
                HStack {
                    if loading {
                        ProgressView().tint(.white).controlSize(.small)
                    }
                    Spacer()
                    Button {
                        Task { await saveToPhotos() }
                    } label: {
                        if saving {
                            ProgressView().tint(.white).controlSize(.small)
                        } else {
                            Label("保存到相册", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(saving)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .task { await loadImage() }
    }

    private func loadImage() async {
        loading = true
        errorMessage = nil

        // 1. 若已有离线/缓存文件，直接秒开
        if let existing = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId),
           let data = try? Data(contentsOf: existing),
           let img = UIImage(data: data) {
            image = img
            rawData = data
            loading = false
            return
        }

        // 2. 先用缩略图占位，避免白屏等待
        if image == nil, let thumb = await ThumbnailPipeline.shared.thumbnail(for: node, width: 480) {
            image = thumb
        }

        // 3. 优先走快速屏显预览图接口 -> 回退原图预览接口 -> 回退直链/内容接口
        let query: [String: String?] = ["versionId": node.currentVersionId]
        let candidatePaths = [
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/screen",
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/image"
        ]
        for path in candidatePaths {
            if let (data, _) = try? await APIClient.shared.downloadData(path, options: APIRequestOptions(query: query, timeout: 60)),
               let img = UIImage(data: data) {
                image = img
                rawData = data
                loading = false
                return
            }
        }

        // 4. 直链下载兜底
        if let receipt = try? await DriveAPI.downloadURL(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId),
           receipt.mode == "DIRECT",
           let url = URL(string: receipt.url),
           let (data, resp) = try? await URLSession.shared.data(from: url),
           let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let img = UIImage(data: data) {
            image = img
            rawData = data
            loading = false
            return
        }

        if let (data, _) = try? await APIClient.shared.downloadData(
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/content",
            options: APIRequestOptions(query: query, timeout: 90)
        ), let img = UIImage(data: data) {
            image = img
            rawData = data
            loading = false
            return
        }

        if image == nil {
            errorMessage = "图片加载失败"
        }
        loading = false
    }

    private func saveToPhotos() async {
        guard let img = image else { return }
        saving = true
        defer { saving = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if let rawData {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: rawData, options: nil)
                } else {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
            }
            ToastCenter.shared.show("已保存到相册")
        } catch {
            ToastCenter.shared.show("保存失败：\(error.localizedDescription)", isError: true)
        }
    }
}

// MARK: - QuickLook UIViewControllerRepresentable

struct QuickLookEditableView: UIViewControllerRepresentable {
    let url: URL
    let onEdited: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, onEdited: onEdited) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        let url: URL
        let onEdited: (URL) -> Void

        init(url: URL, onEdited: @escaping (URL) -> Void) {
            self.url = url
            self.onEdited = onEdited
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
        func previewController(_ controller: QLPreviewController, editingModeFor previewItem: QLPreviewItem) -> QLPreviewItemEditingMode {
            .updateContents
        }
        func previewController(_ controller: QLPreviewController, didUpdateContentsOf previewItem: QLPreviewItem) {
            if let edited = previewItem.previewItemURL {
                onEdited(edited)
            }
        }
    }
}

// MARK: - Native Video Player Wrapper (先展示视频封面 -> 绑定 AVPlayer 自动起播)

struct NativeVideoPreviewContainer: View {
    let node: DriveNode
    @State private var streamURL: URL?
    @State private var coverThumb: UIImage?
    @State private var resumePos: Double = 0
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let streamURL {
                VideoPlayerRepresentable(title: node.name, url: streamURL, mimeType: node.mimeType, resumePos: resumePos) { pos in
                    if pos > 2 {
                        Task { await DriveAPI.saveProgress(spaceId: node.spaceId, nodeId: node.id, type: "VIDEO", position: pos) }
                    }
                }
            } else if let errorMessage {
                EmptyStateView(icon: "film", title: "视频无法播放", subtitle: errorMessage)
            } else {
                ZStack {
                    if let coverThumb {
                        Image(uiImage: coverThumb)
                            .resizable()
                            .scaledToFit()
                            .opacity(0.65)
                    }
                    ProgressView()
                        .tint(.white)
                }
            }
        }
        .task {
            coverThumb = await ThumbnailPipeline.shared.thumbnail(for: node, width: 480)
            if let local = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId) {
                streamURL = local
                return
            }
            do {
                async let progressTask = DriveAPI.getProgress(spaceId: node.spaceId, nodeId: node.id)
                var resolvedURL: URL?
                for assetType in ["ORIGINAL", "VIDEO_MP4", "VIDEO_HLS"] {
                    if let ticket = try? await DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: assetType),
                       let url = ServerConfigStore.shared.resolveAssetURL(ticket.streamUrl) {
                        resolvedURL = url
                        break
                    }
                }
                let progress = await progressTask
                resumePos = progress?.positionValue ?? 0
                if let resolvedURL {
                    streamURL = resolvedURL
                } else {
                    errorMessage = "无法播放该视频"
                }
            }
        }
    }
}

struct VideoPlayerRepresentable: UIViewControllerRepresentable {
    let title: String
    let url: URL
    let mimeType: String
    let resumePos: Double
    let onFinish: (Double) -> Void

    func makeUIViewController(context: Context) -> CloudlaneVideoPlayerController {
        let vc = CloudlaneVideoPlayerController()
        vc.videoTitle = title
        vc.previewSource = (url, mimeType)
        vc.originalSource = (url, mimeType)
        vc.resumePromptPosition = resumePos
        let item = CloudlaneVideoPlayerController.makePlayerItem(url: url, mimeType: mimeType, initialBuffer: 2.0)
        let player = AVPlayer(playerItem: item)
        vc.attachPlayer(player)
        vc.onFinish = { info in
            if let pos = info["position"] as? Double {
                onFinish(pos)
            }
        }
        DispatchQueue.main.async {
            vc.beginInitialPlayback()
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: CloudlaneVideoPlayerController, context: Context) {}
}

// MARK: - Text / Markdown / Code Preview

struct TextCodePreviewView: View {
    let node: DriveNode
    @State private var text = ""
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView("加载中…")
            } else {
                ScrollView {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
            }
        }
        .task {
            if let chunk = try? await DriveAPI.textChunk(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId) {
                text = chunk.content
            } else {
                text = "无法加载文本内容"
            }
            loading = false
        }
    }
}

// MARK: - Archive Preview

struct ArchivePreviewView: View {
    let node: DriveNode
    @State private var listing: ArchiveListing?
    @State private var loading = true

    var body: some View {
        Group {
            if loading {
                ProgressView("加载中…")
            } else if let listing {
                List(listing.entries) { entry in
                    HStack {
                        Image(systemName: entry.directory ? "folder.fill" : "doc")
                            .foregroundStyle(entry.directory ? .blue : .secondary)
                        VStack(alignment: .leading) {
                            Text(entry.path).font(.subheadline)
                            if !entry.directory {
                                Text(CloudlaneFormatters.formatBytes(entry.size))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } else {
                EmptyStateView(icon: "doc.zipper", title: "无法打开压缩包", subtitle: "格式不受支持或文件已损坏")
            }
        }
        .task {
            listing = try? await DriveAPI.archiveEntries(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId)
            loading = false
        }
    }
}

// MARK: - Excel Preview

struct ExcelPreviewView: View {
    let node: DriveNode
    @State private var sheets: [ExcelSheetInfo] = []
    @State private var selectedSheet = 0
    @State private var rows: [[String]] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            if sheets.count > 1 {
                Picker("工作表", selection: $selectedSheet) {
                    ForEach(sheets) { s in Text(s.name).tag(s.index) }
                }
                .pickerStyle(.segmented)
                .padding()
                .onChange(of: selectedSheet) { _, idx in Task { await loadRows(sheetIndex: idx) } }
            }
            if loading {
                ProgressView("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                EmptyStateView(icon: "tablecells", title: "空工作表", subtitle: "当前工作表没有数据")
            } else {
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                            HStack(spacing: 1) {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                    Text(cell)
                                        .font(rIdx == 0 ? .caption.bold() : .caption)
                                        .frame(width: 110, alignment: .leading)
                                        .padding(6)
                                        .background(rIdx == 0 ? Color(.secondarySystemBackground) : Color(.systemBackground))
                                }
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .task {
            if let meta = try? await DriveAPI.excelSheets(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId) {
                sheets = meta.sheets
                await loadRows(sheetIndex: meta.sheets.first?.index ?? 0)
            }
            loading = false
        }
    }

    private func loadRows(sheetIndex: Int) async {
        loading = true
        if let page = try? await DriveAPI.excelRows(spaceId: node.spaceId, nodeId: node.id, sheetIndex: sheetIndex, versionId: node.currentVersionId) {
            rows = page.rows
        }
        loading = false
    }
}
