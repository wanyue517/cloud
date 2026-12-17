import AVFoundation
import CloudlaneKit
import Photos
import QuickLook
import SwiftUI

private struct ZoomedPreviewKey: PreferenceKey {
    static var defaultValue: Set<String> = []
    static func reduce(value: inout Set<String>, nextValue: () -> Set<String>) {
        value.formUnion(nextValue())
    }
}
struct UnifiedPreviewSheet: View {
    let siblings: [DriveNode]
    var onMutated: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var currentId: String
    @State private var favoriteOverride: [String: Bool] = [:]
    @State private var detailNode: DriveNode?
    @State private var savingFavorites: Set<String> = []
    @State private var controlsVisible = true
    @State private var showActions = false
    @State private var zoomedPages: Set<String> = []

    private var canSwipeDown: Bool {
        if case .video = FileCategory.detect(node: activeNode), !activeNode.livePhoto { return false }
        return !showActions && detailNode == nil && !zoomedPages.contains(currentId)
    }
    @Environment(\.colorScheme) private var scheme

    private var immersive: Bool {
        switch FileCategory.detect(node: activeNode) {
        case .image, .video: return true
        default: return activeNode.livePhoto
        }
    }

    private func page(_ item: DriveNode) -> some View {
        SingleNodePreviewBody(node: item, onMutated: onMutated, isCurrent: item.id == currentId,
                              controlsVisible: $controlsVisible, close: { dismiss() },
                              showActions: { showActions = true })
    }

    init(node: DriveNode, siblings: [DriveNode] = [], onMutated: (() -> Void)? = nil) {
        var seen = Set<String>()
        let list = siblings.filter { seen.insert($0.id).inserted }
        self.siblings = list.contains(where: { $0.id == node.id }) ? list : [node]
        self.onMutated = onMutated
        _currentId = State(initialValue: node.id)
    }

    private var activeNode: DriveNode {
        siblings.first(where: { $0.id == currentId }) ?? siblings[0]
    }

    private var isActiveFavorite: Bool {
        favoriteOverride[activeNode.id] ?? activeNode.favorite
    }

    var body: some View {
        ZStack {
            (immersive ? Color.black : MoonlightTheme.pageBase(scheme)).ignoresSafeArea()
            Group {
                if siblings.count > 1 {
                    TabView(selection: $currentId) {
                        ForEach(siblings) { item in
                            page(item)
                                .tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                } else {
                    page(activeNode)
                }
            }
            .moonHeader(immersive ? "" : activeNode.name, back: false, leading: {
                Button("关闭") { dismiss() }
            }, trailing: {
                Button { showActions = true } label: {
                    Image(systemName: "ellipsis")
                }.accessibilityLabel("文件操作")
            })
            }
            .onPreferenceChange(ZoomedPreviewKey.self) { zoomedPages = $0 }
            .previewSwipeDismiss(enabled: canSwipeDown) { dismiss() }
            .statusBarHidden(immersive && !controlsVisible)
            .onChange(of: currentId) { _, _ in controlsVisible = true }
            .modifier(MoonDrawer(title: activeNode.name, presented: $showActions, menu: true) {

            Button {
                let node = activeNode
                let next = !isActiveFavorite
                guard savingFavorites.insert(node.id).inserted else { return }
                Task {
                    defer { savingFavorites.remove(node.id) }
                    do {
                        try await DriveAPI.setFavorite(spaceId: node.spaceId, nodeId: node.id, enabled: next)
                        favoriteOverride[node.id] = next
                        ToastCenter.shared.show(next ? "已收藏" : "已取消收藏")
                        onMutated?()
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
                }
            } label: {
                Label(isActiveFavorite ? "取消收藏" : "收藏", systemImage: isActiveFavorite ? "star.fill" : "star")
                    .foregroundStyle(isActiveFavorite ? Color.orange : Color.primary)
            }
            .disabled(savingFavorites.contains(activeNode.id))
            .accessibilityLabel(isActiveFavorite ? "取消收藏" : "收藏")
            Button { detailNode = activeNode } label: {
                Label("文件详情", systemImage: "info.circle")
            }.accessibilityLabel("文件详情")
            Button {
                _ = TransferEngine.shared.enqueueDownload(node: activeNode, versionId: activeNode.currentVersionId, saveOffline: true)
                ToastCenter.shared.show("已加入离线下载")
            } label: {
                Label("保存到离线文件", systemImage: "arrow.down.to.line")
            }.accessibilityLabel("保存到离线文件")
        })
        .sheet(item: $detailNode) { node in
            NodeDetailSheet(node: node)
        }
    }
}

private struct SingleNodePreviewBody: View {
    let node: DriveNode
    var onMutated: (() -> Void)?
    let isCurrent: Bool
    @Binding var controlsVisible: Bool
    let close: () -> Void
    let showActions: () -> Void

    private func toggleControls() {
        controlsVisible.toggle()
    }

    private var mediaBar: some View {
        PreviewMediaBar(title: node.name, close: close, showActions: showActions)
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .accessibilityHidden(!controlsVisible)
    }

    @State private var localFileURL: URL?
    @State private var workingFile: PreviewWorkingFile?
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var category: FileCategory { FileCategory.detect(node: node) }

    var body: some View {
        if node.livePhoto {
            LivePhotoPreviewView(node: node, controlsVisible: controlsVisible, toggleControls: toggleControls)
                .overlay(alignment: .top) { mediaBar }
        } else {
            switch category {
            case .image:
                NativeImagePreviewView(node: node, controlsVisible: controlsVisible, toggleControls: toggleControls)
                    .overlay(alignment: .top) { mediaBar }
            case .video:
                if isCurrent {
                    NativeVideoPreviewContainer(node: node, close: close, showActions: showActions)
                } else {
                    Color.black
                }
            case .audio:
                if isCurrent { AudioFullPlayerView(node: node) }
            case .markdown, .code:
                TextCodePreviewView(node: node, isMarkdown: category == .markdown)
            case .archive:
                ArchivePreviewView(node: node)
            case .spreadsheet:
                ExcelPreviewView(node: node)
            default:
                quickLookContainer
            }
        }
    }

    @ViewBuilder
    private var quickLookContainer: some View {
        if let localFileURL {
            QuickLookEditableView(url: localFileURL) { editedURL in
                Task { await uploadAnnotatedVersion(from: editedURL) }
            }
        } else if isLoading {
            MoonLoading("加载中…")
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
            let lease = PreviewWorkingFile(existing)
            workingFile = lease
            localFileURL = lease.url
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
            let lease = PreviewWorkingFile(dest)
            workingFile = lease
            localFileURL = lease.url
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
}

// MARK: - 独立音频播放器视图（悬浮条点击与列表打开共用）

struct AudioFullPlayerView: View {
    let node: DriveNode

    var body: some View {
        let mgr = AudioPlayerManager.shared
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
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
                        .multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
                        .padding(.horizontal)

            VStack(spacing: 6) {
                        Slider(
                            value: Binding(get: { mgr.currentTime }, set: { mgr.seek(to: $0) }),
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

            HStack(spacing: 20) {
                        MoonMenu {
                            ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                Button("\(String(format: "%.3gx", rate))") { mgr.setRate(rate) }
                            }
                        } label: {
                                Text(String(format: "%.3gx", mgr.playbackRate))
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
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear {
            if mgr.currentNode?.id != node.id {
                mgr.play(node: node)
            }
        }
    }
}

// MARK: - 秒开图片预览（双指缩放 + 放大后自由拖动 + 90°旋转 + 查看原图 + 保存相册）

private struct PreviewMediaBar: View {
    let title: String
    let close: () -> Void
    let showActions: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("关闭")
            Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                .truncationMode(.middle).frame(maxWidth: .infinity)
            Button(action: showActions) {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("文件操作")
        }
        .buttonStyle(.plain).foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 12)
        .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .top))
    }
}

struct NativeImagePreviewView: View {
    let node: DriveNode
    let controlsVisible: Bool
    let toggleControls: () -> Void

    @State private var image: UIImage?
    @State private var rawData: Data?
    @State private var isOriginalLoaded = false
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var rotationDegrees: Double = 0
    @State private var saving = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .rotationEffect(.degrees(rotationDegrees))
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = max(1.0, min(5.0, lastScale * value.magnification))
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1.02 {
                                    withAnimation(.spring(response: 0.25)) {
                                        scale = 1.0
                                        lastScale = 1.0
                                        offset = .zero
                                        lastOffset = .zero
                                    }
                                }
                            }
                    )
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.05 else { return }
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                guard scale > 1.05 else { return }
                                lastOffset = offset
                            },
                        including: scale > 1.05 ? .all : .subviews
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.25)) {
                            if scale > 1.2 {
                                scale = 1.0; lastScale = 1.0
                                offset = .zero; lastOffset = .zero
                            } else {
                                scale = 2.5; lastScale = 2.5
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleControls)
            } else if loading {
                MoonLoading("").foregroundStyle(.white).frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                    Text(errorMessage ?? "图片加载失败").font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    Button("重试") { Task { await loadImage(forceOriginal: false) } }
                        .buttonStyle(MoonAction(prominent: true))
                }.frame(maxHeight: .infinity)
            }

            if image != nil && controlsVisible {
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.spring(response: 0.25)) { rotationDegrees += 90 }
                    } label: {
                        Image(systemName: "rotate.right")
                            .foregroundStyle(.white)
                            .padding(8)
                            .background(.white.opacity(0.18), in: Circle())
                    }

                    if !isOriginalLoaded && node.size > 0 {
                        Button {
                            Task { await loadImage(forceOriginal: true) }
                        } label: {
                            Text("原图 \(CloudlaneFormatters.formatBytes(node.size))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.white.opacity(0.18), in: Capsule())
                        }
                        .disabled(loading)
                    }

                    if loading { MoonLoading("").foregroundStyle(.white).controlSize(.small) }

                    Spacer()

                    Button {
                        Task { await saveToPhotos() }
                    } label: {
                        if saving {
                            MoonLoading("").foregroundStyle(.white).controlSize(.small)
                        } else {
                            Label("保存", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(MoonAction(prominent: true))
                    .controlSize(.small)
                    .disabled(saving)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }
        }
        .preference(key: ZoomedPreviewKey.self, value: scale > 1.05 ? [node.id] : [])
        .task { await loadImage(forceOriginal: false) }
    }

    private func loadImage(forceOriginal: Bool) async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        if !forceOriginal,
           let existing = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId),
           let data = try? Data(contentsOf: existing),
           let img = UIImage(data: data) {
            image = img
            rawData = data
            isOriginalLoaded = true
            return
        }

        if image == nil, let thumb = await ThumbnailPipeline.shared.thumbnail(for: node, width: 480) {
            image = thumb
        }

        let query: [String: String?] = ["versionId": node.currentVersionId]
        if !forceOriginal {
            for path in [
                "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/screen",
                "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/image"
            ] {
                if let (data, _) = try? await APIClient.shared.downloadData(path, options: APIRequestOptions(query: query, timeout: 60)),
                   let img = UIImage(data: data) {
                    image = img
                    rawData = data
                    return
                }
            }
        }

        if let receipt = try? await DriveAPI.downloadURL(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId),
           receipt.mode == "DIRECT",
           let url = URL(string: receipt.url),
           let (data, resp) = try? await URLSession.shared.data(from: url),
           let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let img = UIImage(data: data) {
            image = img
            rawData = data
            isOriginalLoaded = true
            return
        }

        if let (data, _) = try? await APIClient.shared.downloadData(
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/content",
            options: APIRequestOptions(query: query, timeout: 90)
        ), let img = UIImage(data: data) {
            image = img
            rawData = data
            isOriginalLoaded = true
            return
        }

        if image == nil { errorMessage = "图片加载失败" }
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

/// 在查看期间保留同卷硬链接，缓存淘汰不会中断 Quick Look，也不会复制大文件。
private final class PreviewWorkingFile {
    let url: URL
    private let directory: URL?

    init(_ source: URL) {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let link = folder.appendingPathComponent(source.lastPathComponent)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.linkItem(at: source, to: link)
            directory = folder
            url = link
        } catch {
            try? fm.removeItem(at: folder)
            directory = nil
            url = source
        }
    }

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}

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

// MARK: - Native Video Player Wrapper (流畅 VIDEO_MP4 + 原画 ORIGINAL 双源切换)

struct NativeVideoPreviewContainer: View {
    let node: DriveNode
    let close: () -> Void
    let showActions: () -> Void
    @State private var previewURL: URL?
    @State private var originalURL: URL?
    @State private var coverThumb: UIImage?
    @State private var resumePos: Double = 0
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let playURL = previewURL ?? originalURL {
                VideoPlayerRepresentable(
                    title: node.name,
                    previewURL: playURL,
                    originalURL: originalURL ?? playURL,
                    mimeType: node.mimeType,
                    resumePos: resumePos, close: close, showActions: showActions
                ) { pos in
                    if pos > 2 {
                        Task { await DriveAPI.saveProgress(spaceId: node.spaceId, nodeId: node.id, type: "VIDEO", position: pos) }
                    }
                }
            } else if let errorMessage {
                EmptyStateView(icon: "film", title: "视频无法播放", subtitle: errorMessage)
            } else {
                ZStack {
                    if let coverThumb {
                        Image(uiImage: coverThumb).resizable().scaledToFit().opacity(0.65)
                    }
                    MoonLoading("").foregroundStyle(.white)
                }
            }
        }
        .overlay(alignment: .top) {
            if previewURL == nil && originalURL == nil {
                PreviewMediaBar(title: node.name, close: close, showActions: showActions)
            }
        }
        .task {
            coverThumb = await ThumbnailPipeline.shared.thumbnail(for: node, width: 480)
            if let local = OfflineCacheStore.shared.existingFileURL(for: node, versionId: node.currentVersionId) {
                previewURL = local
                originalURL = local
                return
            }
            async let progressTask = DriveAPI.getProgress(spaceId: node.spaceId, nodeId: node.id)
            async let mp4Task = try? DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: "VIDEO_MP4")
            async let origTask = try? DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: "ORIGINAL")

            let (progress, mp4Ticket, origTicket) = await (progressTask, mp4Task, origTask)
            resumePos = progress?.positionValue ?? 0
            let mp4 = mp4Ticket.flatMap { ServerConfigStore.shared.resolveAssetURL($0.streamUrl) }
            let orig = origTicket.flatMap { ServerConfigStore.shared.resolveAssetURL($0.streamUrl) }
            if let resolved = mp4 ?? orig {
                previewURL = resolved
                originalURL = orig ?? resolved
            } else if let hlsTicket = try? await DriveAPI.streamTicket(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, assetType: "VIDEO_HLS"),
                      let hls = ServerConfigStore.shared.resolveAssetURL(hlsTicket.streamUrl) {
                previewURL = hls
                originalURL = hls
            } else {
                errorMessage = "无法播放该视频"
            }
        }
    }
}

struct VideoPlayerRepresentable: UIViewControllerRepresentable {
    let title: String
    let previewURL: URL
    let originalURL: URL
    let mimeType: String
    let resumePos: Double
    let close: () -> Void
    let showActions: () -> Void
    let onFinish: (Double) -> Void

    func makeUIViewController(context: Context) -> CloudlaneVideoPlayerController {
        let vc = CloudlaneVideoPlayerController()
        vc.videoTitle = title
        vc.onClose = close
        vc.onFileActions = showActions
        vc.previewSource = (previewURL, mimeType)
        vc.originalSource = (originalURL, mimeType)
        vc.resumePromptPosition = resumePos
        let item = CloudlaneVideoPlayerController.makePlayerItem(url: previewURL, mimeType: mimeType, initialBuffer: 2.0)
        let player = AVPlayer(playerItem: item)
        vc.attachPlayer(player)
        vc.onFinish = { info in
            if let pos = info["currentTime"] as? Double {
                onFinish(pos)
            }
        }
        DispatchQueue.main.async {
            vc.beginInitialPlayback()
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: CloudlaneVideoPlayerController, context: Context) {}

    static func dismantleUIViewController(_ controller: CloudlaneVideoPlayerController, coordinator: ()) {
        controller.detachFromPreview()
    }
}

// MARK: - Markdown 富文本 / 代码分段预览（支持渲染/原文切换 + 分页加载更多）

struct TextCodePreviewView: View {
    let node: DriveNode
    let isMarkdown: Bool

    @State private var text = ""
    @State private var nextOffset = 0
    @State private var hasMore = false
    @State private var renderMarkdown = true
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            if isMarkdown {
                MoonlightSegmentedControl(items: [(true, "排版预览"), (false, "源码")], selection: $renderMarkdown)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            if loading && text.isEmpty {
                MoonLoading("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if isMarkdown && renderMarkdown,
                           let attributed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                            Text(attributed)
                                .font(.body)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(text)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if hasMore {
                            Button("加载更多内容") {
                                Task { await loadMore() }
                            }
                            .buttonStyle(MoonAction())
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding()
                }
            }
        }
        .task { await loadMore() }
    }

    private func loadMore() async {
        loading = true
        defer { loading = false }
        if let chunk = try? await DriveAPI.textChunk(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId, offset: nextOffset) {
            text += chunk.content
            nextOffset = chunk.offset + chunk.bytesRead
            hasMore = chunk.hasMore
        } else if text.isEmpty {
            text = "无法加载文本内容"
        }
    }
}

// MARK: - 压缩包目录钻取 + 点击解压预览

struct ArchivePreviewView: View {
    let node: DriveNode
    @State private var entries: [ArchiveEntry] = []
    @State private var currentPrefix = ""
    @State private var loading = true
    @State private var extractedURL: URL?
    @State private var extracting = false

    private var visibleItems: [(name: String, fullPath: String, isDir: Bool, size: Int64)] {
        var dirs = Set<String>()
        var files: [(String, String, Bool, Int64)] = []
        for entry in entries {
            let norm = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard norm.hasPrefix(currentPrefix) else { continue }
            let rest = String(norm.dropFirst(currentPrefix.count))
            guard !rest.isEmpty else { continue }
            if let slash = rest.firstIndex(of: "/") {
                let dirName = String(rest[..<slash])
                dirs.insert(dirName)
            } else if entry.directory {
                dirs.insert(rest)
            } else {
                files.append((rest, entry.path, false, entry.size))
            }
        }
        let dirRows = dirs.sorted().map { ($0, currentPrefix + $0 + "/", true, Int64(0)) }
        return dirRows + files.sorted { $0.0 < $1.0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !currentPrefix.isEmpty {
                HStack {
                    Button {
                        let parts = currentPrefix.split(separator: "/").dropLast()
                        currentPrefix = parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
                    } label: {
                        Label("返回上一级", systemImage: "chevron.left")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer()
                    Text("/\(currentPrefix)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                Divider()
            }

            if loading {
                MoonLoading("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleItems.isEmpty {
                EmptyStateView(icon: "doc.zipper", title: "目录为空", subtitle: "当前压缩包路径下没有文件")
            } else {
                MoonRows {
                    ForEach(visibleItems, id: \.fullPath) { item in
                        Button {
                            if item.isDir {
                                currentPrefix = item.fullPath
                            } else {
                                Task { await extractAndPreview(path: item.fullPath, name: item.name) }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.isDir ? "folder.fill" : "doc")
                                    .foregroundStyle(item.isDir ? .blue : .secondary)
                                VStack(alignment: .leading) {
                                    Text(item.name).foregroundStyle(.primary)
                                    if !item.isDir {
                                        Text(CloudlaneFormatters.formatBytes(item.size))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if item.isDir {
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                            }.moonRow()
                        }
                    }
                }

            }
        }
        .overlay {
            if extracting {
                MoonLoading("正在打开…")
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .fullScreenCover(isPresented: Binding(get: { extractedURL != nil }, set: { if !$0 { extractedURL = nil } })) {
            if let url = extractedURL {
                NavigationStack {
                    QuickLookEditableView(url: url, onEdited: { _ in })
                        .moonHeader(url.lastPathComponent, back: false, leading: {
                            Button("关闭") { extractedURL = nil }
                        })
                }
                .previewSwipeDismiss { extractedURL = nil }
            }
        }
        .task {
            if let listing = try? await DriveAPI.archiveEntries(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId) {
                entries = listing.entries
            }
            loading = false
        }
    }

    private func extractAndPreview(path: String, name: String) async {
        extracting = true
        defer { extracting = false }
        do {
            let data = try await DriveAPI.archiveExtract(spaceId: node.spaceId, nodeId: node.id, entryPath: path, versionId: node.currentVersionId)
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)_\(name)")
            try data.write(to: dest, options: .atomic)
            extractedURL = dest
        } catch {
            ToastCenter.shared.show("无法打开该文件：\(error.localizedDescription)", isError: true)
        }
    }
}

// MARK: - Excel 多工作表 + 分页加载更多

struct ExcelPreviewView: View {
    let node: DriveNode
    @State private var sheets: [ExcelSheetInfo] = []
    @State private var selectedSheet = 0
    @State private var rows: [[String]] = []
    @State private var hasMore = false
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            if sheets.count > 1 {
                MoonChoice(title: "工作表", selection: $selectedSheet, choices: sheets.map { ($0.index, $0.name) })
                .padding()
                .onChange(of: selectedSheet) { _, idx in
                    rows = []
                    Task { await loadRows(sheetIndex: idx, offset: 0) }
                }
            }
            if loading && rows.isEmpty {
                MoonLoading("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        if hasMore {
                            Button("加载更多行") {
                                Task { await loadRows(sheetIndex: selectedSheet, offset: rows.count) }
                            }
                            .buttonStyle(MoonAction())
                            .padding()
                        }
                    }
                    .padding(8)
                }
            }
        }
        .task {
            if let meta = try? await DriveAPI.excelSheets(spaceId: node.spaceId, nodeId: node.id, versionId: node.currentVersionId) {
                sheets = meta.sheets
                await loadRows(sheetIndex: meta.sheets.first?.index ?? 0, offset: 0)
            }
            loading = false
        }
    }

    private func loadRows(sheetIndex: Int, offset: Int) async {
        loading = true
        defer { loading = false }
        if let page = try? await DriveAPI.excelRows(spaceId: node.spaceId, nodeId: node.id, sheetIndex: sheetIndex, rowOffset: offset, rowLimit: 100, versionId: node.currentVersionId) {
            if offset == 0 { rows = page.rows } else { rows.append(contentsOf: page.rows) }
            hasMore = page.hasMore
        }
    }
}
