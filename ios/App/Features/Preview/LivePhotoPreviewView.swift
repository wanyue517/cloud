import CloudlaneKit
import Photos
import PhotosUI
import SwiftUI

/// 原生实况照片播放器（基于系统 PHLivePhotoView，支持长按 3D 触感播放 + 无损回存系统相册为实况）
struct LivePhotoPreviewView: View {
    let node: DriveNode

    @State private var livePhoto: PHLivePhoto?
    @State private var composedPair: (photoURL: URL, videoURL: URL)?
    @State private var loading = true
    @State private var saving = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            if let livePhoto {
                NativePHLivePhotoRepresentable(livePhoto: livePhoto)
                    .ignoresSafeArea(edges: .bottom)

                HStack(spacing: 16) {
                    Label("长按画面播放实况", systemImage: "livephoto")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task { await saveToSystemPhotos() }
                    } label: {
                        if saving {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("存为系统实况", systemImage: "square.and.arrow.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(saving)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding()
            } else if loading {
                ProgressView("正在组装系统实况照片...")
            } else {
                EmptyStateView(icon: "livephoto.slash", title: "实况加载失败", subtitle: errorMessage ?? "请稍后重试")
            }
        }
        .task { await loadLivePhoto() }
    }

    private func loadLivePhoto() async {
        loading = true
        defer { loading = false }
        do {
            let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("cloudlane-live-preview-\(node.id)", isDirectory: true)
            try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            async let photoTemp = DriveAPI.downloadLivePhotoPart(spaceId: node.spaceId, nodeId: node.id, kind: "photo", versionId: node.currentVersionId)
            async let videoTemp = DriveAPI.downloadLivePhotoPart(spaceId: node.spaceId, nodeId: node.id, kind: "video", versionId: node.currentVersionId)
            let (rawPhoto, rawVideo) = try await (photoTemp, videoTemp)

            let composed = try await LivePhotoComposer.compose(photo: rawPhoto, video: rawVideo, directory: workDir)
            composedPair = composed

            let loaded: PHLivePhoto? = await withCheckedContinuation { continuation in
                var resumed = false
                PHLivePhoto.request(
                    withResourceFileURLs: [composed.photoURL, composed.videoURL],
                    placeholderImage: nil,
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
                errorMessage = "系统实况视图解析失败"
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveToSystemPhotos() async {
        guard let pair = composedPair else { return }
        saving = true
        defer { saving = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: pair.photoURL, options: nil)
                request.addResource(with: .pairedVideo, fileURL: pair.videoURL, options: nil)
            }
            ToastCenter.shared.show("已无损保存为系统实况照片")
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
