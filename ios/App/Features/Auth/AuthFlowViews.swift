import CloudlaneKit
import SwiftUI

/// 服务器地址配置页（月光轻拟态风格）
struct ServerConfigView: View {
    @Environment(\.colorScheme) private var scheme
    var onConfigured: (() -> Void)?
    var pushed = false

    @State private var inputURL: String = ServerConfigStore.shared.serverBaseURL?.absoluteString ?? ""
    @State private var errorMessage: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            ZStack {
                MoonlightPageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("挽月云盘 · 私人的云端")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                Text("连接服务器")
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                Text("输入你的自托管云盘地址，支持 HTTPS 域名或局域网 IP。")
                                    .font(.caption)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                            Spacer()
                            Image("MoonlightCloud")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 110, height: 110)
                        }
                        .padding(.top, 12)

                        MoonlightCard(cornerRadius: 24, padding: 20) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("服务器地址")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                TextField("例如 https://cloud.example.com", text: $inputURL)
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .padding(.horizontal, 14)
                                    .frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                                if let errorMessage {
                                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                                }

                                Button {
                                    Task { await saveAndContinue() }
                                } label: {
                                    HStack {
                                        Spacer()
                                        if testing { MoonLoading("").foregroundStyle(.white) }
                                        else { Text("连接并保存").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white) }
                                        Spacer()
                                    }
                                    .frame(height: 50)
                                    .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .disabled(testing || inputURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        let history = ServerConfigStore.shared.history
                        if !history.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("历史服务器")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                    .padding(.horizontal, 4)
                                MoonlightCard(cornerRadius: 20, padding: 0) {
                                    VStack(spacing: 0) {
                                        ForEach(Array(history.enumerated()), id: \.offset) { idx, item in
                                            Button {
                                                inputURL = item
                                            } label: {
                                                MoonlightMenuRow(
                                                    title: item,
                                                    icon: "server.rack",
                                                    iconColor: MoonlightTheme.primary,
                                                    showDivider: idx < history.count - 1
                                                )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .moonHeader("", back: pushed)
    }

    private func saveAndContinue() async {
        testing = true
        errorMessage = nil
        defer { testing = false }
        do {
            _ = try ServerConfigStore.shared.save(rawURL: inputURL)
            SessionManager.shared.markServerConfigured()
            onConfigured?()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 1:1 复刻旧版 AuthLayout.vue 的登录/注册/找回密码页
struct AuthView: View {
    enum Mode: String, CaseIterable {
        case login = "登录"
        case register = "注册"
        case reset = "找回密码"
    }

    @Environment(\.colorScheme) private var scheme
    @State private var mode: Mode = .login
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var loading = false
    @State private var codeSent = false
    @State private var showServerConfig = false

    var body: some View {
        NavigationStack {
            ZStack {
                MoonlightPageBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // 顶部 Logo + 标题 + MoonlightCloud 插画（1:1 复刻 AuthLayout.vue）
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image("BrandLogo")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 40, height: 40)
                                    .padding(8)
                                    .background(MoonlightTheme.cardGradient(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    .shadow(color: MoonlightTheme.cardShadow(scheme), radius: 8, y: 3)
                                Spacer()
                                Button {
                                    showServerConfig = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "server.rack")
                                        Text(ServerConfigStore.shared.serverBaseURL?.host ?? "切换服务器")
                                            .lineLimit(1)
                                    }
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(MoonlightTheme.cardGradient(scheme), in: Capsule())
                                }
                            }

                            Text("挽月云盘 · 私人的云端")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                .padding(.top, 6)

                            Text(mode == .login ? "欢迎回来" : (mode == .register ? "创建账号" : "找回密码"))
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(MoonlightTheme.foreground(scheme))

                            HStack(alignment: .center, spacing: 12) {
                                Text("照片、文件与每一次灵感，都在这里，安心等你。")
                                    .font(.caption)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    .lineSpacing(4)
                                Spacer()
                                Image("MoonlightCloud")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 118, height: 118)
                            }
                        }
                        .padding(.top, 16)

                        MoonlightCard(cornerRadius: 28, padding: 20) {
                            VStack(spacing: 14) {
                                MoonlightSegmentedControl(
                                    items: Mode.allCases.map { ($0, $0.rawValue) },
                                    selection: $mode
                                )

                                TextField("邮箱地址", text: $email)
                                    .keyboardType(.emailAddress)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .padding(.horizontal, 14)
                                    .frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                                if mode != .login {
                                    HStack(spacing: 10) {
                                        TextField("邮箱验证码", text: $code)
                                            .keyboardType(.numberPad)
                                            .padding(.horizontal, 14)
                                            .frame(height: 50)
                                            .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        Button(codeSent ? "重发" : "获取验证码") {
                                            Task { await sendCode() }
                                        }
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 14)
                                        .frame(height: 50)
                                        .background(MoonlightTheme.mutedBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        .disabled(email.isEmpty || loading)
                                    }
                                }

                                SecureField(mode == .reset ? "新密码" : "密码", text: $password)
                                    .padding(.horizontal, 14)
                                    .frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                                Button {
                                    Task { await submit() }
                                } label: {
                                    HStack {
                                        Spacer()
                                        if loading { MoonLoading("").foregroundStyle(.white) }
                                        else { Text(mode.rawValue).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white) }
                                        Spacer()
                                    }
                                    .frame(height: 50)
                                    .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .padding(.top, 4)
                                .disabled(loading || email.isEmpty || password.isEmpty || (mode != .login && code.isEmpty))
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 32)
                }
            }
            .sheet(isPresented: $showServerConfig) {
                ServerConfigView(onConfigured: { showServerConfig = false })
            }
        }
    }

    private func sendCode() async {
        loading = true
        defer { loading = false }
        do {
            if mode == .register {
                try await AuthAPI.sendRegisterCode(email: email)
            } else {
                try await AuthAPI.sendPasswordResetCode(email: email)
            }
            codeSent = true
            ToastCenter.shared.show("验证码已发送至邮箱")
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func submit() async {
        loading = true
        defer { loading = false }
        do {
            switch mode {
            case .login:
                _ = try await AuthAPI.loginWithEmail(email: email, password: password)
                let profile = try? await AccountAPI.me()
                SessionManager.shared.markAuthenticated(user: profile)
            case .register:
                try await AuthAPI.registerWithEmail(email: email, code: code, password: password)
                ToastCenter.shared.show("注册成功，请登录")
                mode = .login
            case .reset:
                try await AuthAPI.resetPassword(email: email, code: code, newPassword: password)
                ToastCenter.shared.show("密码已重置，请登录")
                mode = .login
            }
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

/// 启动锁 / 后台隐私遮罩层
struct AppLockOverlayView: View {
    var body: some View {
        VStack(spacing: 20) {
            Image("BrandLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 68, height: 68)
            Text("挽月云盘已锁定")
                .font(.title2.bold())
            Button("验证身份解锁") {
                Task {
                    try? await SessionManager.shared.unlockAppIfNeeded()
                }
            }
            .buttonStyle(MoonAction(prominent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .task {
            try? await SessionManager.shared.unlockAppIfNeeded()
        }
    }
}
