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

/// 挽月云盘 · 月光轻拟态设计 Token（1:1 对齐旧版 design-system.css）
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    var colorMode: String {
        didSet { UserDefaults.standard.set(colorMode, forKey: "cloudlane.theme.mode") }
    }
    var accentKey: String {
        didSet { UserDefaults.standard.set(accentKey, forKey: "cloudlane.theme.accent") }
    }

    private init() {
        self.colorMode = UserDefaults.standard.string(forKey: "cloudlane.theme.mode") ?? "system"
        self.accentKey = UserDefaults.standard.string(forKey: "cloudlane.theme.accent") ?? "blue"
    }

    var preferredColorScheme: ColorScheme? {
        switch colorMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var accentColor: Color {
        switch accentKey {
        case "violet": return Color(hex: 0x7C3AED)
        case "green": return Color(hex: 0x10B981)
        case "rose": return Color(hex: 0xE11D48)
        case "orange": return Color(hex: 0xF97316)
        default: return Color(hex: 0x3B82F6)
        }
    }
}

enum MoonlightTheme {
    static let primary = Color(hex: 0x3B82F6)
    static let primaryDeep = Color(hex: 0x2563EB)
    static let danger = Color(hex: 0xDC2626)

    static func pageBase(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x111B2E) : Color(hex: 0xF5F7FD)
    }

    static func foreground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0xEEF3FF) : Color(hex: 0x202E46)
    }

    static func mutedForeground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0xB1BFD5) : Color(hex: 0x61708A)
    }

    static func cardGradient(_ scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            return LinearGradient(colors: [Color(hex: 0x263551), Color(hex: 0x202D47)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return LinearGradient(colors: [Color.white, Color.white.opacity(0.92)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func cardBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color(hex: 0xE7ECF5)
    }

    static func cardShadow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.28) : Color(hex: 0x3E5C8E).opacity(0.09)
    }

    static func insetBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x1A2740) : Color(hex: 0xF3F6FC)
    }

    static func mutedBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x2A3852) : Color(hex: 0xEDF1F9)
    }

    static let avatarGradient = LinearGradient(
        colors: [Color(hex: 0xBFD3FC), Color(hex: 0x819FE4)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let fabGradient = LinearGradient(
        colors: [Color(hex: 0x6AA3FF), Color(hex: 0x3B82F6)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let quotaBarGradient = LinearGradient(
        colors: [Color(hex: 0xA4BCFF), Color(hex: 0x3B82F6)],
        startPoint: .leading,
        endPoint: .trailing
    )

    /// 对齐旧版 CloudIllustration.vue 渐变文件图标配色表
    static func iconGradient(for category: FileCategory, isLivePhoto: Bool) -> [Color] {
        if isLivePhoto { return [Color(hex: 0xFBBF24), Color(hex: 0xF97316)] }
        switch category {
        case .image: return [Color(hex: 0x34D399), Color(hex: 0x0EA5E9)]
        case .video: return [Color(hex: 0x818CF8), Color(hex: 0xEC4899)]
        case .audio: return [Color(hex: 0xA855F7), Color(hex: 0xEC4899)]
        case .pdf: return [Color(hex: 0xF87171), Color(hex: 0xDC2626)]
        case .document, .markdown: return [Color(hex: 0x60A5FA), Color(hex: 0x2563EB)]
        case .spreadsheet: return [Color(hex: 0x34D399), Color(hex: 0x059669)]
        case .presentation: return [Color(hex: 0xFB923C), Color(hex: 0xEA580C)]
        case .archive: return [Color(hex: 0xFBBF24), Color(hex: 0xD97706)]
        case .code: return [Color(hex: 0x6366F1), Color(hex: 0x4F46E5)]
        default: return [Color(hex: 0x94A3B8), Color(hex: 0x64748B)]
        }
    }
}

/// 月光柔美径向光晕页面背景（全 App 统一底板）
struct MoonlightPageBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            MoonlightTheme.pageBase(scheme)
            if scheme == .dark {
                RadialGradient(colors: [Color(hex: 0x213455, alpha: 0.9), .clear], center: .topLeading, startRadius: 10, endRadius: 340)
                RadialGradient(colors: [Color(hex: 0x1B303E, alpha: 0.75), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 300)
            } else {
                RadialGradient(colors: [Color(hex: 0xEAF0FF, alpha: 0.95), .clear], center: .topLeading, startRadius: 10, endRadius: 300)
                RadialGradient(colors: [Color(hex: 0xF0EAFB, alpha: 0.85), .clear], center: .topTrailing, startRadius: 10, endRadius: 260)
                RadialGradient(colors: [Color(hex: 0xE7F7F5, alpha: 0.85), .clear], center: .bottomTrailing, startRadius: 10, endRadius: 280)
            }
        }
        .ignoresSafeArea()
    }
}

/// 月光轻拟态卡片容器（圆角 20pt / 24pt + 微高光描边 + 柔光阴影）
struct MoonlightCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var cornerRadius: CGFloat = 20
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(MoonlightTheme.cardGradient(scheme), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(MoonlightTheme.cardBorder(scheme), lineWidth: 1)
            )
            .shadow(color: MoonlightTheme.cardShadow(scheme), radius: 14, x: 0, y: 6)
    }
}

/// 月光分组列表行（对齐旧版 IosCellGroup / me-menu-group，56pt 行高）
struct MoonlightMenuRow: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let icon: String
    let iconColor: Color
    var badge: String? = nil
    var showDivider: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 28, height: 28)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                Spacer()
                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(hex: 0xFF3B30), in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme).opacity(0.65))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)

            if showDivider {
                Rectangle()
                    .fill(MoonlightTheme.cardBorder(scheme))
                    .frame(height: 0.5)
                    .padding(.leading, 56)
                    .padding(.trailing, 16)
            }
        }
    }
}

/// 月光分段控制器（对齐旧版 m-segmented）
struct MoonlightSegmentedControl<T: Hashable>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let items: [(value: T, title: String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.value) { item in
                let active = selection == item.value
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
                        selection = item.value
                    }
                } label: {
                    Text(item.title)
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? MoonlightTheme.foreground(scheme) : MoonlightTheme.mutedForeground(scheme))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .background(
                            active ? AnyShapeStyle(MoonlightTheme.cardGradient(scheme)) : AnyShapeStyle(Color.clear),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .shadow(color: active ? MoonlightTheme.cardShadow(scheme) : .clear, radius: 4, y: 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(MoonlightTheme.mutedBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.85), lineWidth: 1)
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
                    .buttonStyle(MoonAction(prominent: true))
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

/// 统一节点缩略图/旧版文件夹插画/渐变图标视图（复用 ThumbnailPipeline + FolderFilled/FolderEmpty SVG）
struct NodeThumbnailView: View {
    let node: DriveNode
    var size: CGFloat = 44
    @State private var image: UIImage?

    private var category: FileCategory { FileCategory.detect(node: node) }

    var body: some View {
        ZStack {
            if node.isFolder {
                Image(node.hasContent == false ? "FolderEmpty" : "FolderFilled")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size > 56 ? 16 : 12, style: .continuous))
            } else {
                let colors = MoonlightTheme.iconGradient(for: category, isLivePhoto: node.livePhoto)
                RoundedRectangle(cornerRadius: size > 56 ? 16 : 12, style: .continuous)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: size, height: size)
                    .overlay {
                        VStack(spacing: 2) {
                            Image(systemName: node.livePhoto ? "livephoto" : category.systemImage)
                                .font(.system(size: size * 0.42, weight: .semibold))
                                .foregroundStyle(.white)
                            if size >= 64 && !node.fileExtension.isEmpty {
                                Text(node.fileExtension.uppercased().prefix(4))
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                        }
                    }
            }
            if node.livePhoto && image != nil {
                Image(systemName: "livephoto")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.55), in: Circle())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(3)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(node.id)_\(node.currentVersionId ?? "")") {
            guard !node.isFolder && (category == .image || category == .video) else { return }
            image = await ThumbnailPipeline.shared.thumbnail(for: node, width: Int(size * 2))
        }
    }
}

/// 网格模式自适应满宽 1:1 大图缩略图（占满列宽，视觉占比最大化）
struct NodeGridSquareThumb: View {
    let node: DriveNode
    @State private var image: UIImage?

    private var category: FileCategory { FileCategory.detect(node: node) }

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            ZStack {
                if node.isFolder {
                    Image(node.hasContent == false ? "FolderEmpty" : "FolderFilled")
                        .resizable()
                        .scaledToFit()
                        .padding(10)
                } else if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: side, height: side)
                        .clipped()
                } else {
                    let colors = MoonlightTheme.iconGradient(for: category, isLivePhoto: node.livePhoto)
                    LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: node.livePhoto ? "livephoto" : category.systemImage)
                                    .font(.system(size: side * 0.34, weight: .semibold))
                                    .foregroundStyle(.white)
                                if !node.fileExtension.isEmpty {
                                    Text(node.fileExtension.uppercased().prefix(4))
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.92))
                                }
                            }
                        }
                }
                if node.livePhoto && image != nil {
                    Image(systemName: "livephoto")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.55), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(5)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: "\(node.id)_\(node.currentVersionId ?? "")") {
            guard !node.isFolder && (category == .image || category == .video) else { return }
            image = await ThumbnailPipeline.shared.thumbnail(for: node, width: 320)
        }
    }
}

/// 空状态视图（带旧版 MoonlightCloud 插画）
struct EmptyStateView: View {
    @Environment(\.colorScheme) private var scheme
    let icon: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image("MoonlightCloud")
                .resizable()
                .scaledToFit()
                .frame(width: 124, height: 124)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(MoonlightTheme.foreground(scheme))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .frame(height: 44)
                        .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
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
                    MoonProgressRing(value: engine.overallProgress, size: 16)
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
