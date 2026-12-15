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
        .onTapGesture { withAnimation(.easeOut(duration: 0.16)) { configuration.isOn.toggle() } }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

private struct MoonField: TextFieldStyle {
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
            Text(title).font(.headline).padding(.leading, 4)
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
