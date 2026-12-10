import CloudlaneKit
import SwiftUI

/// 服务器地址配置页（首次启动与设置中复用）
struct ServerConfigView: View {
    var onConfigured: (() -> Void)?

    @State private var inputURL: String = ServerConfigStore.shared.serverBaseURL?.absoluteString ?? ""
    @State private var errorMessage: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如 https://cloud.example.com", text: $inputURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("自托管云盘服务器地址")
                } footer: {
                    Text("支持 HTTPS 域名或局域网 http://IP:端口，自动补全 /api 路径。")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                }

                Section {
                    Button {
                        Task { await saveAndContinue() }
                    } label: {
                        HStack {
                            Spacer()
                            if testing { ProgressView() } else { Text("连接并保存").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(testing || inputURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                let history = ServerConfigStore.shared.history
                if !history.isEmpty {
                    Section("历史服务器") {
                        ForEach(history, id: \.self) { item in
                            Button(item) { inputURL = item }
                        }
                    }
                }
            }
            .navigationTitle("服务器配置")
        }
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

/// 邮箱登录 / 注册 / 找回密码一体化认证页
struct AuthView: View {
    enum Mode: String, CaseIterable {
        case login = "登录"
        case register = "注册"
        case reset = "找回密码"
    }

    @State private var mode: Mode = .login
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var loading = false
    @State private var codeSent = false
    @State private var showServerConfig = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.blue.gradient)
                        Text("挽月云盘")
                            .font(.largeTitle.bold())
                        if let server = ServerConfigStore.shared.serverBaseURL?.host {
                            Text(server)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 28)

                    Picker("模式", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { m in Text(m.rawValue).tag(m) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)

                    VStack(spacing: 14) {
                        TextField("邮箱地址", text: $email)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding()
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                        if mode != .login {
                            HStack(spacing: 10) {
                                TextField("邮箱验证码", text: $code)
                                    .keyboardType(.numberPad)
                                    .padding()
                                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                                Button(codeSent ? "重发" : "获取验证码") {
                                    Task { await sendCode() }
                                }
                                .buttonStyle(.bordered)
                                .disabled(email.isEmpty || loading)
                            }
                        }

                        SecureField(mode == .reset ? "新密码" : "密码", text: $password)
                            .padding()
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                        Button {
                            Task { await submit() }
                        } label: {
                            HStack {
                                Spacer()
                                if loading { ProgressView().tint(.white) }
                                else { Text(mode.rawValue).fontWeight(.semibold) }
                                Spacer()
                            }
                            .padding(.vertical, 14)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(loading || email.isEmpty || password.isEmpty || (mode != .login && code.isEmpty))
                    }
                    .padding(.horizontal)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("切换服务器") { showServerConfig = true }
                        .font(.footnote)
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
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(.blue)
            Text("挽月云盘已锁定")
                .font(.title2.bold())
            Button("验证身份解锁") {
                Task {
                    try? await SessionManager.shared.unlockAppIfNeeded()
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .task {
            try? await SessionManager.shared.unlockAppIfNeeded()
        }
    }
}
