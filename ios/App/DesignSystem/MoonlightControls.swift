import SwiftUI

// 与移动端 design-system.css 共享视觉尺度，导航栈只负责路由和生命周期。
private struct MoonHeader: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    var title: String
    var back: Bool
    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if back {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("返回")
                    }
                }
                if !title.isEmpty {
                    ToolbarItem(placement: .principal) {
                        Text(title).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                    }
                }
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

private struct MoonDrawer<Actions: View>: ViewModifier {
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
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .presentationDetents(menu ? [.medium, .large] : [.height(310), .medium, .large])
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
    func moonHeader(_ title: String, back: Bool = true) -> some View {
        modifier(MoonHeader(title: title, back: back))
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
                .padding(16)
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
                .padding(16)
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
    @State private var spinning = false
    init(_ title: String = "加载中…") { self.title = title }
    var body: some View {
        HStack(spacing: 10) {
            Circle().trim(from: 0, to: 0.72)
                .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 18, height: 18)
                .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
                .animation(reduceMotion ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
                .onAppear { spinning = true }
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
