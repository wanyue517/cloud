import CloudlaneKit
import Photos
import PhotosUI
import SwiftUI

/// 原生实况照片播放器
/// - 0ms 缩略图占位 -> 快速高清封面图 -> 后台拉取 photo + .mov 组装系统 PHLivePhotoView（长按播放实况 + 无损回存相册）
struct LivePhotoPreviewView: View {
    let node: DriveNode

    @State private var coverImage: UIImage?
    var controlsVisible: Bool
    var toggleControls: () -> Void
    @State private var livePhoto: PHLivePhoto?
    @State private var composedPair: (photoURL: URL, videoURL: URL)?
    @State private var loadingLive = true
    @State private var liveFailed = false
    @State private var saving = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            if let livePhoto {
                NativePHLivePhotoRepresentable(livePhoto: livePhoto)
                    .simultaneousGesture(TapGesture().onEnded { toggleControls() })
            } else if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleControls)
            } else {
                MoonLoading("").foregroundStyle(.white).frame(maxHeight: .infinity)
            }

            HStack(spacing: 12) {
                if livePhoto != nil {
                    Label("长按播放实况", systemImage: "livephoto")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                } else if loadingLive {
                    HStack(spacing: 6) {
                        MoonLoading("").foregroundStyle(.white).controlSize(.small)
                        Text("加载实况…")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                } else if liveFailed {
                    Button {
                        Task { await loadLiveComponents() }
                    } label: {
                        Label("重试实况", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                    }
                }

                Spacer()

                if composedPair != nil {
                    Button {
                        Task { await saveLivePhotoToSystemPhotos() }
                    } label: {
                        if saving {
                            MoonLoading("").foregroundStyle(.white).controlSize(.small)
                        } else {
                            Label("保存实况", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(MoonAction(prominent: true))
                    .controlSize(.small)
                    .disabled(saving)
                } else if let coverImage {
                    Button {
                        Task { await saveStillToSystemPhotos(coverImage) }
                    } label: {
                        if saving {
                            MoonLoading("").foregroundStyle(.white).controlSize(.small)
                        } else {
                            Label("保存图片", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(MoonAction(prominent: true))
                    .controlSize(.small)
                    .disabled(saving)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .accessibilityHidden(!controlsVisible)
        }
        .task {
            await loadCoverFirst()
            await loadLiveComponents()
        }
    }

    private func loadCoverFirst() async {
        if coverImage == nil, let thumb = await ThumbnailPipeline.shared.thumbnail(for: node, width: 480) {
            coverImage = thumb
        }
        let query: [String: String?] = ["versionId": node.currentVersionId]
        for path in [
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/screen",
            "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/image"
        ] {
            if let (data, _) = try? await APIClient.shared.downloadData(path, options: APIRequestOptions(query: query, timeout: 45)),
               let img = UIImage(data: data) {
                coverImage = img
                return
            }
        }
    }

    private func loadLiveComponents() async {
        loadingLive = true
        liveFailed = false
        defer { loadingLive = false }

        do {
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("cloudlane-live-preview-\(node.id)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            let query: [String: String?] = ["versionId": node.currentVersionId]
            async let photoDataTask = APIClient.shared.downloadData(
                "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/parts/photo",
                options: APIRequestOptions(query: query, timeout: 120)
            )
            async let videoDataTask = APIClient.shared.downloadData(
                "/v1/spaces/\(node.spaceId)/nodes/\(node.id)/live-photo/parts/video",
                options: APIRequestOptions(query: query, timeout: 120)
            )
            let ((photoData, _), (videoData, _)) = try await (photoDataTask, videoDataTask)

            // 必须落盘为带正确扩展名的本地文件，AVURLAsset 才能识别 .mov 视频容器
            let rawPhotoURL = workDir.appendingPathComponent("raw_photo.heic")
            let rawVideoURL = workDir.appendingPathComponent("raw_video.mov")
            try photoData.write(to: rawPhotoURL, options: .atomic)
            try videoData.write(to: rawVideoURL, options: .atomic)

            if coverImage == nil, let img = UIImage(data: photoData) {
                coverImage = img
            }

            let composed = try await LivePhotoComposer.compose(photo: rawPhotoURL, video: rawVideoURL, directory: workDir)
            composedPair = composed

            let loaded: PHLivePhoto? = await withCheckedContinuation { continuation in
                var resumed = false
                PHLivePhoto.request(
                    withResourceFileURLs: [composed.photoURL, composed.videoURL],
                    placeholderImage: coverImage,
                    targetSize: CGSize(width: 2048, height: 2048),
                    contentMode: .aspectFit
                ) { photo, info in
                    let isDegraded = (info[PHLivePhotoInfoIsDegradedKey] as? Bool) ?? false
                    if !isDegraded && !resumed {
                        resumed = true
                        continuation.resume(returning: photo)
                    }
                }
            }
            if let loaded {
                livePhoto = loaded
            } else {
                liveFailed = true
            }
        } catch {
            liveFailed = true
        }
    }

    private func saveLivePhotoToSystemPhotos() async {
        guard let pair = composedPair else { return }
        saving = true
        defer { saving = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: pair.photoURL, options: nil)
                request.addResource(with: .pairedVideo, fileURL: pair.videoURL, options: nil)
            }
            ToastCenter.shared.show("已保存到相册")
        } catch {
            ToastCenter.shared.show("保存失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func saveStillToSystemPhotos(_ image: UIImage) async {
        saving = true
        defer { saving = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            ToastCenter.shared.show("已保存到相册")
        } catch {
            ToastCenter.shared.show("保存失败：\(error.localizedDescription)", isError: true)
        }
    }
}

private struct NativePHLivePhotoRepresentable: UIViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.livePhoto = livePhoto
        view.startPlayback(with: .hint)
        return view
    }

    func updateUIView(_ uiView: PHLivePhotoView, context: Context) {
        uiView.livePhoto = livePhoto
    }
}
