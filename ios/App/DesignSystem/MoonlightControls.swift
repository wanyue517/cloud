import SwiftUI
import UIKit

/// 将手势限定在当前页面，保留系统交互式返回的优先级。
private struct MoonSwipeBridge: UIViewControllerRepresentable {
    let edge: Bool
    let enabled: Bool
    let action: () -> Void

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var edge = false
        var enabled = true
        var action: () -> Void = {}
        private var pan: UIPanGestureRecognizer?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard pan == nil, let host = parent?.view else { return }
            let recognizer: UIPanGestureRecognizer
            if edge {
                let swipe = UIScreenEdgePanGestureRecognizer()
                swipe.edges = .left
                if let system = navigationController?.interactivePopGestureRecognizer, system.isEnabled {
                    swipe.require(toFail: system)
                }
                recognizer = swipe
            } else {
                recognizer = UIPanGestureRecognizer()
            }
            recognizer.maximumNumberOfTouches = 1
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            recognizer.addTarget(self, action: #selector(handle(_:)))
            host.addGestureRecognizer(recognizer)
            pan = recognizer
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            detach()
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard enabled, view.window != nil, view.bounds.contains(touch.location(in: view)),
                  parent?.presentedViewController == nil, navigationController?.presentedViewController == nil else { return false }
            if edge { return true }
            var target = touch.view
            while let current = target, current !== gestureRecognizer.view {
                if current is UIControl { return false }
                if let scroll = current as? UIScrollView,
                   scroll.contentOffset.y > -scroll.adjustedContentInset.top + 2 ||
                   scroll.zoomScale > scroll.minimumZoomScale + 0.01 { return false }
                target = current.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, enabled else { return false }
            let v = pan.velocity(in: view)
            return edge ? v.x > abs(v.y) : v.y > 1.4 * abs(v.x)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard enabled, pan.state == .ended else { return }
            let p = pan.translation(in: view), v = pan.velocity(in: view)
            let distance = edge ? p.x : p.y
            guard distance > abs(edge ? p.y : p.x) * 1.25,
                  distance > (edge ? 64 : 96) || (distance > 36 && (edge ? v.x : v.y) > 800) else { return }
            action()
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.edge = edge
        controller.view.backgroundColor = .clear
        controller.view.isUserInteractionEnabled = false
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.enabled = enabled
        controller.action = action
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.detach() }
}

extension View {
    func previewSwipeDismiss(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        background { MoonSwipeBridge(edge: false, enabled: enabled, action: action) }
    }
}

/// 标题优先居中，仅在两侧操作区宽度不一致且空间不足时偏移。
private struct MoonBarLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: proposal.width ?? sizes.reduce(CGFloat.zero) { $0 + $1.width },
                      height: max(50, sizes.map(\.height).max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let left = subviews[0].sizeThatFits(.unspecified).width
        let right = subviews[2].sizeThatFits(.unspecified).width
        let width = min(subviews[1].sizeThatFits(.unspecified).width, max(0, bounds.width - left - right - 12))
        let x = max(bounds.minX + left + 6, min(bounds.midX - width / 2, bounds.maxX - right - 6 - width))
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}

private struct MoonBarButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(configuration.role == .destructive ? MoonlightTheme.danger : Color.accentColor)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.5 : 1) : 0.38)
    }
}

private struct MoonHeader<Leading: View, Trailing: View>: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let title: String
    let back: Bool
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if back || !title.isEmpty {
                    MoonBarLayout {
                        HStack(spacing: 0) {
                            if back {
                                Button { dismiss() } label: {
                                    Image(systemName: "chevron.backward")
                                        .font(.system(size: 19, weight: .medium))
                                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                                }.accessibilityLabel("返回")
                            }
                            leading()
                        }
                        Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                            .accessibilityAddTraits(.isHeader)
                            .clipped()
                        HStack(spacing: 4) { trailing() }
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .buttonStyle(MoonBarButton())
                    .padding(.horizontal, 16)
                    .background(MoonlightTheme.pageBase(scheme).ignoresSafeArea(edges: .top))
                }
            }
            .background {
                if back { MoonSwipeBridge(edge: true, enabled: true) { dismiss() } }
            }
    }
}

struct MoonPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 12))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
    }
}

struct MoonSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Capsule().fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.23))
                .frame(width: 46, height: 28)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.48)
        .onTapGesture { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { configuration.isOn.toggle() } }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

struct MoonField: TextFieldStyle {
    @Environment(\.colorScheme) private var scheme
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.font(.body).padding(.horizontal, 14).frame(minHeight: 48)
            .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct SheetActionStyle: PrimitiveButtonStyle {
    let selected: (@escaping () -> Void) -> Void
    func makeBody(configuration: Configuration) -> some View {
        Button {
            selected { configuration.trigger() }
        } label: {
            configuration.label
                .font(.body.weight(configuration.role == .cancel ? .regular : .medium))
                .foregroundStyle(configuration.role == .destructive ? MoonlightTheme.danger :
                                (configuration.role == .cancel ? Color.secondary : Color.primary))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.secondary.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }
}

struct MoonDrawer<Actions: View>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var presented: Bool
    var menu = false
    @ViewBuilder var actions: () -> Actions
    @State private var deferred: (() -> Void)?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $presented, onDismiss: {
            let action = deferred
            deferred = nil
            action?()
        }) {
            ScrollView {
                VStack(spacing: 10) {
                    Capsule().fill(.secondary.opacity(0.3)).frame(width: 36, height: 4).padding(.bottom, 8)
                    Text(title).font(.headline).multilineTextAlignment(.center).padding(.bottom, 10)
                    actions()
                        .textFieldStyle(MoonField())
                        .buttonStyle(SheetActionStyle { action in
                            if menu { deferred = action } else { action() }
                            presented = false
                        })
                    if menu {
                        Button("取消") { presented = false }.frame(minHeight: 44)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 12).moonMeasureSheet()
            }
            .scrollBounceBehavior(.basedOnSize)
            .moonFitSheet()
            .presentationBackground(MoonlightTheme.pageBase(scheme))
            .presentationCornerRadius(24)
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled(!menu)
        }
    }
}

struct MoonMenu<Actions: View, Trigger: View>: View {
    @State private var open = false
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var label: () -> Trigger
    var body: some View {
        Button { open = true } label: { label().frame(minHeight: 44) }
            .buttonStyle(.plain)
            .modifier(MoonDrawer(title: "更多操作", presented: $open, menu: true, actions: actions))
    }
}

private struct MoonHold<Actions: View>: ViewModifier {
    @State private var open = false
    @ViewBuilder var actions: () -> Actions
    func body(content: Content) -> some View {
        content.onLongPressGesture { open = true }
            .modifier(MoonDrawer(title: "文件操作", presented: $open, menu: true, actions: actions))
    }
}

extension View {
    func moonHeader<Leading: View, Trailing: View>(
        _ title: String, back: Bool = true,
        @ViewBuilder leading: @escaping () -> Leading = { EmptyView() },
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) -> some View {
        modifier(MoonHeader(title: title, back: back, leading: leading, trailing: trailing))
    }
    func moonPrompt<Actions: View>(_ title: String, isPresented: Binding<Bool>,
                                   @ViewBuilder actions: @escaping () -> Actions) -> some View {
        modifier(MoonDrawer(title: title, presented: isPresented, actions: actions))
    }
    func moonHold<Actions: View>(@ViewBuilder actions: @escaping () -> Actions) -> some View {
        modifier(MoonHold(actions: actions))
    }
}

struct MoonSettingsGroup<Rows: View>: View {
    var title: String
    @ViewBuilder var rows: () -> Rows
    init(_ title: String, @ViewBuilder rows: @escaping () -> Rows) {
        self.title = title
        self.rows = rows
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty { Text(title).font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
            MoonlightCard(cornerRadius: 16, padding: 16) {
                VStack(alignment: .leading, spacing: 8) { rows() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .buttonStyle(.plain)
                    .toggleStyle(MoonSwitch())
                    .font(.body)
            }
        }
    }
}

struct MoonSettingLink: View {
    let title: String
    let value: String
    var body: some View {
        HStack(spacing: 8) {
            Text(title).layoutPriority(1)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }.frame(minHeight: 44).contentShape(Rectangle())
    }
}

struct MoonChoice<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [(Value, String)]
    @State private var opened = false
    var body: some View {
        Button { opened = true } label: {
            MoonSettingLink(title: title, value: choices.first { $0.0 == selection }?.1 ?? "请选择")
        }
        .buttonStyle(.plain)
        .moonPrompt(title, isPresented: $opened) {
            ForEach(choices.indices, id: \.self) { i in
                Button {
                    selection = choices[i].0
                } label: {
                    HStack {
                        Text(choices[i].1)
                        if selection == choices[i].0 { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}


/// 短表单与长列表共用页面边距。列表保留惰性创建，避免一次构建全部核验记录。
struct MoonPage<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16).moonMeasureSheet()
        }
        .scrollDismissesKeyboard(.interactively)
        .textFieldStyle(MoonField())
        .background(MoonlightPageBackground())
    }
}

struct MoonRows<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) { content() }
                .padding(16).moonMeasureSheet()
        }
        .buttonStyle(.plain)
        .background(MoonlightPageBackground())
    }
}

extension View {
    func moonRow() -> some View {
        MoonlightCard(cornerRadius: 16, padding: 12) {
            self.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

struct MoonAction: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let color = configuration.role == .destructive ? MoonlightTheme.danger : Color.accentColor
        return configuration.label.font(.subheadline.weight(.medium))
            .foregroundStyle(prominent ? Color.white : color)
            .padding(.horizontal, 12).frame(minHeight: 34)
            .background(prominent ? color : color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .frame(minHeight: 44).contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}

struct MoonRowAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            if configuration.role != .destructive {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(configuration.role == .destructive ? MoonlightTheme.danger : Color.primary)
        .frame(minHeight: 44).contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct MoonProgressRing: View {
    let value: Double
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let fraction = value.isFinite ? min(1, max(0, value)) : 0
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.16), lineWidth: 3)
            Circle().trim(from: 0, to: CGFloat(fraction))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 0.16), value: fraction)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("进度")
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

struct MoonLoading: View {
    var title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String = "加载中…") { self.title = title }
    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { tick in
                let phase = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9)
                Circle().trim(from: 0, to: 0.72)
                    .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(reduceMotion ? 0 : phase * 400))
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
            if !title.isEmpty { Text(title).font(.subheadline) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title.isEmpty ? "加载中" : title))
    }
}

struct MoonVersionLimit: View {
    @Binding var value: Int
    let maximum: Int
    var body: some View {
        HStack {
            Text("最多保留 \(value) 个版本").monospacedDigit()
            Spacer(minLength: 4)
            Button { value -= 1 } label: {
                Image(systemName: "minus").frame(width: 18)
            }.disabled(value <= 1).accessibilityLabel("减少一个版本")
            Button { value += 1 } label: {
                Image(systemName: "plus").frame(width: 18)
            }.disabled(value >= maximum).accessibilityLabel("增加一个版本")
        }.buttonStyle(MoonAction())
    }
}

private struct SheetBodyHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ContentDetent: ViewModifier {
    let header: CGFloat
    @State private var height: CGFloat = 180

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(SheetBodyHeight.self) { measured in
                guard measured.isFinite, measured > 0 else { return }
                height = ceil(measured) + header
            }
            .presentationDetents([.height(height)])
    }
}

extension View {
    /// 读取滚动容器内部的自然高度，避免把抽屉自身高度反馈给布局。
    func moonMeasureSheet() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: SheetBodyHeight.self, value: proxy.size.height)
            }
        }
    }

    func moonFitSheet(header: CGFloat = 0) -> some View {
        modifier(ContentDetent(header: header))
    }
}
