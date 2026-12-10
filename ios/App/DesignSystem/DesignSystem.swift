import CloudlaneKit
import Observation
import SwiftUI

public extension Color {
    init(hex: UInt, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

/// 全局轻提示与 10 秒撤销条（所有页面共享）
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()

    struct ToastPayload: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let isError: Bool
        let undoTokenId: String?
    }

    var current: ToastPayload?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ message: String, isError: Bool = false, undoTokenId: String? = nil) {
        dismissTask?.cancel()
        let payload = ToastPayload(message: message, isError: isError, undoTokenId: undoTokenId)
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            current = payload
        }
        let duration: UInt64 = undoTokenId != nil ? 10_000_000_000 : 2_800_000_000
        dismissTask = Task {
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                if self.current?.id == payload.id { self.current = nil }
            }
        }
    }

    func executeUndoIfAvailable(onCompleted: (() -> Void)? = nil) {
        guard let tokenId = current?.undoTokenId else { return }
        dismissTask?.cancel()
        current = nil
        Task {
            do {
                try await DriveAPI.executeUndo(tokenId: tokenId)
                show("已撤销操作")
                onCompleted?()
            } catch {
                show(error.localizedDescription, isError: true)
            }
        }
    }
}

struct ToastOverlayView: View {
    var onUndoSuccess: (() -> Void)?

    var body: some View {
        if let toast = ToastCenter.shared.current {
            HStack(spacing: 12) {
                Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toast.isError ? .red : .green)
                Text(toast.message)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if toast.undoTokenId != nil {
                    Spacer(minLength: 4)
                    Button("撤销") {
                        ToastCenter.shared.executeUndoIfAvailable(onCompleted: onUndoSuccess)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
            .padding(.horizontal, 20)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// 统一节点缩略图/图标视图（复用 ThumbnailPipeline，零重复加载）
struct NodeThumbnailView: View {
    let node: DriveNode
    var size: CGFloat = 44
    @State private var image: UIImage?

    private var category: FileCategory { FileCategory.detect(node: node) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hex: category.tintHex, alpha: 0.14))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: category.systemImage)
                            .font(.system(size: size * 0.44, weight: .semibold))
                            .foregroundStyle(Color(hex: category.tintHex))
                    }
            }
            if node.livePhoto {
                Image(systemName: "livephoto")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.55), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(2)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(node.id)_\(node.currentVersionId ?? "")") {
            guard category == .image || category == .video else { return }
            image = await ThumbnailPipeline.shared.thumbnail(for: node, width: Int(size * 2))
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(subtitle)
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// 全局底部悬浮传输胶囊（点击直达传输中心）
struct TransferProgressCapsule: View {
    let onTap: () -> Void

    var body: some View {
        let engine = TransferEngine.shared
        if engine.activeCount > 0 {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    ProgressView(value: engine.overallProgress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text("传输中 \(engine.activeCount) 项 · \(Int(engine.overallProgress * 100))%")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
            }
            .buttonStyle(.plain)
        }
    }
}
