import CloudlaneKit
import QuickLook
import SwiftUI

/// 唯一全格式预览路由容器（QuickLook + Pencil 批注回传新版本 / 原生视频 / 后台音频 / 代码与MD / 压缩包 / Excel）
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
                        ToastCenter.shared.show("已加入离线下载队列")
                    } label: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }
        }
    }

    // MARK: - QuickLook (+ Pencil 批注回传新版本)

    @ViewBuilder
    private var quickLookContainer: some View {
        if let localFileURL {
            QuickLookEditableView(url: localFileURL) { editedURL in
                Task { await uploadAnnotatedVersion(from: editedURL) }
            }
        } else if isLoading {
            ProgressView("正在准备原生预览...")
                .task { await prepareLocalFile() }
        } else {
            EmptyStateView(icon: "exclamationmark.triangle", title: "预览加载失败", subtitle: errorMessage ?? "未知错误", actionTitle: "重试") {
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
            let (temp, _) = try await APIClient.shared.downloadToFile(
                "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/content",
                options: APIRequestOptions(query: ["versionId": node.currentVersionId], timeout: 300)
            )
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
            ToastCenter.shared.show("批注已保存为新版本")
            onMutated?()
        } catch {
            ToastCenter.shared.show("批注回传失败：\(error.localizedDescription)", isError: true)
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
            Text("支持锁屏与后台持续播放")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .onAppear {
            if mgr.currentNode?.id != node.id {
                mgr.play(node: node)
            }
        }
    }
}

// MARK: - QuickLook UIViewControllerRepresentable (支持原生批注回传)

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

// MARK: - Native Video Player Wrapper (复用现有 CloudlaneVideoPlayerController)

struct NativeVideoPreviewContainer: View {
    let node: DriveNode
    @State private var streamURL: URL?
    @State private var resumePos: Double = 0
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let streamURL {
                VideoPlayerRepresentable(title: node.name, url: streamURL, mimeType: node.mimeType, resumePos: resumePos) { pos in
                    if pos > 2 {
                        Task { await DriveAPI.saveProgress(spaceId: node.spaceId, nodeId: node.id, type: "VIDEO", position: pos) }
                    }
                }
            } else if let errorMessage {
                EmptyStateView(icon: "film", title: "视频无法播放", subtitle: errorMessage)
            } else {
                ProgressView("正在解析视频流...")
            }
        }
        .task {
            if let local = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId) {
                streamURL = local
                return
            }
            do {
                async let ticketTask = DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: "ORIGINAL")
                async let progressTask = DriveAPI.getProgress(spaceId: node.spaceId, nodeId: node.id)
                let (ticket, progress) = try await (ticketTask, progressTask)
                resumePos = progress?.positionValue ?? 0
                guard let resolved = ServerConfigStore.shared.resolveAssetURL(ticket.streamUrl) else {
                    errorMessage = "无效的视频流地址"
                    return
                }
                streamURL = resolved
            } catch {
                errorMessage = error.localizedDescription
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
        vc.resumePromptPosition = resumePos
        vc.onFinish = { info in
            if let pos = info["position"] as? Double {
                onFinish(pos)
            }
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
                ProgressView("加载文本中...")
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
                ProgressView("解析压缩包目录...")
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
                EmptyStateView(icon: "doc.zipper", title: "无法解析压缩包", subtitle: "格式不受支持或文件已损坏")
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
                ProgressView("加载表格中...").frame(maxWidth: .infinity, maxHeight: .infinity)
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
