import CloudlaneKit
import SwiftUI

struct SettingsHomeView: View {
    @State private var showLogoutConfirm = false

    var body: some View {
        List {
            Section("云盘与备份") {
                NavigationLink { PhotoBackupSettingsView() } label: {
                    Label("相册自动备份", systemImage: "photo.badge.arrow.down")
                }
                NavigationLink { CacheSettingsView() } label: {
                    Label("存储与缓存清理", systemImage: "internaldrive")
                }
                NavigationLink { ServerConfigView() } label: {
                    Label("服务器地址配置", systemImage: "server.rack")
                }
            }

            Section("账户与安全") {
                NavigationLink { SecuritySettingsView() } label: {
                    Label("安全锁与登录设备", systemImage: "faceid")
                }
            }

            Section {
                Button("退出登录", role: .destructive) {
                    showLogoutConfirm = true
                }
            }
        }
        .navigationTitle("设置")
        .confirmationDialog("确定退出当前账号？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                Task { await AuthAPI.logout() }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

// MARK: - B1-1：相册自动备份（100% 对齐旧版 photo-backup.vue）

struct PhotoBackupSettingsView: View {
    @State private var showFolderPicker = false
    @State private var showPolicySheet = false
    @State private var showAlbumsSheet = false
    @State private var showResetConfirm = false

    private var conflictLabel: String {
        switch PhotoBackupEngine.shared.config.conflictPolicy {
        case "SKIP": return "跳过同名"
        case "REPLACE": return "替换文件"
        default: return "保留两者"
        }
    }

    private var orderLabel: String {
        PhotoBackupEngine.shared.config.order == "OLDEST" ? "最早优先" : "最新优先"
    }

    private var albumsLabel: String {
        let ids = PhotoBackupEngine.shared.config.selectedAlbumIds
        if ids.isEmpty || ids.contains("Camera") { return "所有照片与视频" }
        return "已选择 \(ids.count) 个相册"
    }

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        let cond = engine.checkBackupConditions()

        Form {
            Section {
                Toggle("开启相册自动备份", isOn: $engine.config.enabled)
                HStack {
                    Text(engine.isRunning ? engine.statusText : (engine.statusText == "未启动" ? cond.reason : engine.statusText))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("已备份 \(engine.backedUpCount) 项" + (engine.skippedCount > 0 ? " · 跳过 \(engine.skippedCount)" : ""))
                        .font(.caption.weight(.medium))
                }
                if engine.isRunning && !engine.activeTaskName.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(engine.activeTaskName)
                            .font(.caption)
                            .lineLimit(1)
                        ProgressView(value: engine.activeTaskProgress)
                    }
                }
            } header: {
                Text("自动备份")
            }

            Section("备份目标与条件") {
                Button {
                    showFolderPicker = true
                } label: {
                    LabeledContent("备份目标目录", value: engine.config.targetSpaceId.isEmpty ? "未选择" : engine.config.targetFolderName)
                }
                Toggle("仅 Wi-Fi 下备份", isOn: $engine.config.wifiOnly)
                Toggle("仅充电时备份", isOn: $engine.config.chargingOnly)
                Toggle("同时备份视频", isOn: $engine.config.includeVideos)
                Toggle("跳过云端已有同名文件", isOn: $engine.config.skipIfExistsInCloud)
            }

            Section("策略与相册范围") {
                Button {
                    showPolicySheet = true
                } label: {
                    LabeledContent("备份策略", value: "\(conflictLabel) · \(orderLabel)")
                }
                Button {
                    Task {
                        _ = await engine.requestPermissionAndLoadAlbums()
                        showAlbumsSheet = true
                    }
                } label: {
                    LabeledContent("需要备份的相册", value: albumsLabel)
                }
                if let last = engine.config.lastRunAt {
                    LabeledContent("上次备份", value: last.formatted(date: .abbreviated, time: .shortened))
                }
            }

            Section {
                Button(engine.isRunning ? "暂停备份" : "立即扫描并备份") {
                    if engine.isRunning {
                        engine.stopBackup()
                    } else {
                        Task {
                            _ = await engine.requestPermissionAndLoadAlbums()
                            engine.startManualBackup()
                        }
                    }
                }
                .fontWeight(.semibold)

                Button("同步云端已有记录（仅入账不上传）") {
                    Task {
                        _ = await engine.requestPermissionAndLoadAlbums()
                        await engine.syncCloudBaselineOnly()
                    }
                }
                .disabled(engine.isRunning)

                Button("重置已备份记录", role: .destructive) {
                    showResetConfirm = true
                }
                .disabled(engine.isRunning)
            }
        }
        .navigationTitle("照片备份")
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(title: "选择备份目录", confirmLabel: "设为备份目录") { spaceId, parentId, folderName in
                engine.config.targetSpaceId = spaceId
                engine.config.targetParentId = parentId
                engine.config.targetFolderName = folderName
            }
        }
        .sheet(isPresented: $showPolicySheet) {
            PhotoBackupPolicySheet()
        }
        .sheet(isPresented: $showAlbumsSheet) {
            PhotoBackupAlbumsSheet()
        }
        .confirmationDialog("清空已备份记录后，下次扫描将重新检查相册中的照片，确定重置？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("确认重置", role: .destructive) { engine.resetLedger() }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct PhotoBackupPolicySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        NavigationStack {
            Form {
                Section("同名文件处理") {
                    Picker("冲突策略", selection: $engine.config.conflictPolicy) {
                        Text("保留两者（推荐）").tag("KEEP_BOTH")
                        Text("跳过同名").tag("SKIP")
                        Text("替换文件（新增版本）").tag("REPLACE")
                    }
                    .pickerStyle(.inline)
                }
                Section("扫描顺序") {
                    Picker("备份顺序", selection: $engine.config.order) {
                        Text("最新照片优先（从新到旧）").tag("NEWEST")
                        Text("最早照片优先（从旧到新）").tag("OLDEST")
                    }
                    .pickerStyle(.inline)
                }
            }
            .navigationTitle("备份策略")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

private struct PhotoBackupAlbumsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        NavigationStack {
            List(engine.albums) { album in
                let isAll = album.id == "Camera"
                let selected = engine.config.selectedAlbumIds.contains(album.id)
                Button {
                    if isAll {
                        engine.config.selectedAlbumIds = ["Camera"]
                    } else {
                        var next = engine.config.selectedAlbumIds.filter { $0 != "Camera" }
                        if next.contains(album.id) {
                            next.removeAll { $0 == album.id }
                        } else {
                            next.append(album.id)
                        }
                        engine.config.selectedAlbumIds = next.isEmpty ? ["Camera"] : next
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(album.title).foregroundStyle(.primary)
                            Text("\(album.count) 项").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark").foregroundStyle(.blue)
                        }
                    }
                }
            }
            .navigationTitle("需要备份的相册")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

// MARK: - B1-6：安全设置（含修改登录密码、私密密码管理、面容解锁私密空间、设备下线确认）

struct SecuritySettingsView: View {
    @State private var sessions: [DeviceSessionItem] = []
    @State private var loadingSessions = true
    @State private var showChangeLoginPwd = false
    @State private var showVaultPwdSheet = false
    @State private var revokingSession: DeviceSessionItem?
    @State private var vaultStatus: VaultPasswordStatus?
    @State private var biometricVaultEnabled = KeychainStore.shared.string(for: .vaultBiometricCredential) != nil
    @State private var showEnrollBiometricSheet = false
    @State private var enrollPassword = ""

    private let bio = BiometricAuth.checkAvailability()

    var body: some View {
        @Bindable var session = SessionManager.shared
        Form {
            Section("密码与私密空间") {
                Button("修改登录密码") { showChangeLoginPwd = true }
                Button(vaultStatus?.configured == true ? "修改私密空间密码" : "设置私密空间密码") {
                    showVaultPwdSheet = true
                }
                if bio.isAvailable {
                    Toggle("使用 \(bio.label) 解锁私密空间", isOn: Binding(
                        get: { biometricVaultEnabled },
                        set: { enabled in
                            if enabled {
                                showEnrollBiometricSheet = true
                            } else {
                                Task {
                                    try? await DriveAPI.revokeVaultBiometric()
                                    biometricVaultEnabled = false
                                    ToastCenter.shared.show("已关闭面容解锁私密空间")
                                }
                            }
                        }
                    ))
                }
            }

            Section("应用保护") {
                Toggle("启动时使用 \(bio.label) 解锁", isOn: $session.appStartupLockEnabled)
                    .disabled(!bio.isAvailable)
                Toggle("切入后台时自动隐私模糊", isOn: $session.backgroundBlurEnabled)
                Picker("私密空间空闲自动锁定", selection: $session.vaultIdleMinutes) {
                    Text("5 分钟").tag(5)
                    Text("15 分钟").tag(15)
                    Text("30 分钟").tag(30)
                    Text("60 分钟").tag(60)
                }
            }

            Section("已登录设备") {
                if loadingSessions {
                    ProgressView()
                } else {
                    ForEach(sessions) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.deviceName).font(.subheadline.weight(.medium))
                                    if item.current {
                                        Text("本机")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(.blue.opacity(0.15), in: Capsule())
                                            .foregroundStyle(.blue)
                                    }
                                }
                                Text("\(item.clientType) · \(item.ipAddress) · \(CloudlaneFormatters.formatDate(item.lastUsedAt))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !item.current {
                                Button("下线", role: .destructive) {
                                    revokingSession = item
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("账户与安全")
        .sheet(isPresented: $showChangeLoginPwd) { ChangeLoginPasswordSheet() }
        .sheet(isPresented: $showVaultPwdSheet) {
            VaultPasswordManageSheet(configured: vaultStatus?.configured == true) {
                Task { vaultStatus = try? await DriveAPI.vaultPasswordStatus() }
            }
        }
        .alert("开启面容解锁私密空间", isPresented: $showEnrollBiometricSheet) {
            SecureField("请输入当前私密空间密码", text: $enrollPassword)
            Button("取消", role: .cancel) { enrollPassword = "" }
            Button("确认开启") {
                let pwd = enrollPassword
                enrollPassword = ""
                Task {
                    do {
                        _ = try await DriveAPI.enrollVaultBiometric(password: pwd, idleMinutes: SessionManager.shared.vaultIdleMinutes)
                        biometricVaultEnabled = true
                        ToastCenter.shared.show("已开启面容解锁私密空间")
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
                }
            }
        }
        .confirmationDialog("确定强制下线该设备？", isPresented: Binding(
            get: { revokingSession != nil },
            set: { if !$0 { revokingSession = nil } }
        ), titleVisibility: .visible) {
            Button("下线设备", role: .destructive) {
                guard let target = revokingSession else { return }
                revokingSession = nil
                Task {
                    try? await AccountAPI.revokeSession(id: target.id)
                    sessions.removeAll { $0.id == target.id }
                    ToastCenter.shared.show("已下线设备")
                }
            }
            Button("取消", role: .cancel) { revokingSession = nil }
        }
        .task {
            async let s = try? AccountAPI.listSessions()
            async let v = try? DriveAPI.vaultPasswordStatus()
            sessions = await s ?? []
            vaultStatus = await v
            loadingSessions = false
        }
    }
}

private struct ChangeLoginPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirm = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                SecureField("当前登录密码", text: $current)
                SecureField("新登录密码（至少 8 位）", text: $next)
                SecureField("确认新密码", text: $confirm)
                Button {
                    Task { await save() }
                } label: {
                    if saving { ProgressView() } else { Text("保存新密码").fontWeight(.semibold) }
                }
                .disabled(saving || current.isEmpty || next.count < 8 || next != confirm)
            }
            .navigationTitle("修改登录密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await AccountAPI.changePassword(currentPassword: current, newPassword: next)
            ToastCenter.shared.show("登录密码已修改")
            dismiss()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

private struct VaultPasswordManageSheet: View {
    let configured: Bool
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirm = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                if configured {
                    SecureField("当前私密密码", text: $current)
                }
                SecureField("新私密密码（至少 6 位）", text: $next)
                SecureField("确认新密码", text: $confirm)
                Button {
                    Task { await save() }
                } label: {
                    if saving { ProgressView() } else { Text("保存").fontWeight(.semibold) }
                }
                .disabled(saving || (configured && current.isEmpty) || next.count < 6 || next != confirm)
            }
            .navigationTitle(configured ? "修改私密密码" : "设置私密密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            if configured {
                _ = try await DriveAPI.changeVaultPassword(currentPassword: current, newPassword: next)
            } else {
                _ = try await DriveAPI.setupVaultPassword(next)
            }
            ToastCenter.shared.show("私密密码已保存")
            onSaved()
            dismiss()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

struct CacheSettingsView: View {
    @State private var stats = OfflineCacheStore.shared.computeStats()
    @State private var showClearOfflineConfirm = false

    var body: some View {
        Form {
            Section("本地占用") {
                LabeledContent("离线文件", value: CloudlaneFormatters.formatBytes(stats.offlineBytes))
                LabeledContent("预览临时缓存", value: CloudlaneFormatters.formatBytes(stats.previewBytes))
                LabeledContent("缩略图缓存", value: CloudlaneFormatters.formatBytes(stats.thumbnailBytes))
                LabeledContent("合计", value: CloudlaneFormatters.formatBytes(stats.totalBytes))
            }
            Section {
                Button("清理预览与缩略图缓存") {
                    OfflineCacheStore.shared.clearPreviewAndThumbCaches()
                    Task { await ThumbnailPipeline.shared.clearMemory() }
                    stats = OfflineCacheStore.shared.computeStats()
                    ToastCenter.shared.show("已清理缓存")
                }
                Button("清空全部离线文件", role: .destructive) {
                    showClearOfflineConfirm = true
                }
            }
        }
        .navigationTitle("存储与缓存")
        .confirmationDialog("确定清空全部离线文件？", isPresented: $showClearOfflineConfirm, titleVisibility: .visible) {
            Button("确认清空", role: .destructive) {
                OfflineCacheStore.shared.clearAllOfflineFiles()
                SpotlightIndexer.clearAll()
                stats = OfflineCacheStore.shared.computeStats()
                ToastCenter.shared.show("已清空离线文件")
            }
            Button("取消", role: .cancel) {}
        }
    }
}
