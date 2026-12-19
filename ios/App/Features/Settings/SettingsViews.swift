import CloudlaneKit
import PhotosUI
import SwiftUI
import Photos

struct SettingsHomeView: View {
    @State private var showLogoutConfirm = false

    var body: some View {
        MoonPage {
            MoonSettingsGroup("云盘与备份") {
                NavigationLink { PhotoBackupSettingsView() } label: {
                    Label("相册自动备份", systemImage: "photo.badge.arrow.down")
                }.buttonStyle(MoonRowAction())
                NavigationLink { CacheSettingsView() } label: {
                    Label("存储与缓存清理", systemImage: "internaldrive")
                }.buttonStyle(MoonRowAction())
                NavigationLink { ServerConfigView(pushed: true) } label: {
                    Label("服务器地址配置", systemImage: "server.rack")
                }
                .buttonStyle(MoonRowAction())
            }

            MoonSettingsGroup("账户与安全") {
                NavigationLink { SecuritySettingsView() } label: {
                    Label("安全锁与登录设备", systemImage: "faceid")
                }.buttonStyle(MoonRowAction())
            }

            MoonSettingsGroup("") {
                Button("退出登录", role: .destructive) {
                    showLogoutConfirm = true
                }.buttonStyle(MoonRowAction())
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("设置", back: true)
        .moonPrompt("确定退出当前账号？", isPresented: $showLogoutConfirm) {
            Button("退出登录", role: .destructive) {
                Task { await AuthAPI.logout() }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

// MARK: - 相册备份与云端记录预检

struct PhotoBackupSettingsView: View {
    @State private var showFolderPicker = false
    @State private var chosen: [PhotosPickerItem] = []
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

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                BackupSummaryCard(engine: engine, fallback: cond.reason)
                if !engine.checkItems.isEmpty {
                    NavigationLink {
                        MoonRows {
                            ForEach(engine.checkItems) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.name).font(.body.weight(.medium))
                                    Text(item.reason).font(.subheadline).foregroundStyle(.secondary)
                                }.moonRow()
                            }
                        }.moonHeader("核验明细")
                    } label: {
                        MoonSettingLink(title: "查看核验明细", value: "\(engine.checkItems.count) 项")
                    }.buttonStyle(.plain)
                }
                MoonSettingsGroup("自动备份") {
                    Toggle("开启相册自动备份", isOn: Binding(get: { engine.config.enabled }, set: { value in
                        if value {
                            Task {
                                let permission = await engine.requestPermissionAndLoadAlbums()
                                if permission == .authorized || permission == .limited { engine.config.enabled = true }
                                else { ToastCenter.shared.show("请在系统设置中允许访问照片", isError: true) }
                            }
                        } else { engine.config.enabled = false }
                    })).disabled(engine.config.targetSpaceId.isEmpty || engine.isPreview)
                    if engine.isRunning && engine.batchTotal > 0 {
                        HStack {
                            Text("本批进度")
                            Spacer()
                            Text("\(engine.batchCompleted) / \(engine.batchTotal)").monospacedDigit()
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !engine.lastBackgroundScheduleStatus.isEmpty {
                        Text(engine.lastBackgroundScheduleStatus)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(engine.activeTasks) { task in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(task.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1).truncationMode(.middle)
                                Text(task.phaseText)
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            MoonProgressRing(value: task.progress)
                        }
                        .frame(minHeight: 48)
                        .accessibilityElement(children: .combine)
                    }
                }

                MoonSettingsGroup("备份目标与条件") {
                    Button {
                        showFolderPicker = true
                    } label: {
                        MoonSettingLink(title: "备份目标目录", value: engine.config.targetSpaceId.isEmpty ? "未选择" : engine.config.targetFolderName)
                    }
                    NavigationLink {
                        BackupDuplicatesView(space: engine.config.targetSpaceId, parent: engine.config.targetParentId)
                    } label: {
                        MoonSettingLink(title: "重复文件检测", value: "仅查看")
                    }.buttonStyle(.plain).disabled(engine.config.targetSpaceId.isEmpty)
                    Toggle("仅 Wi-Fi 下备份", isOn: $engine.config.wifiOnly)
                    Toggle("仅充电时备份", isOn: $engine.config.chargingOnly)
                    Toggle("同时备份视频", isOn: $engine.config.includeVideos)
                    Toggle("备份相册地点信息", isOn: $engine.config.includeLocation)
                    Toggle("后台备份完成通知", isOn: Binding(
                        get: { engine.config.notificationsEnabled },
                        set: { enabled in
                            if enabled {
                                Task {
                                    let granted = await engine.requestNotificationPermission()
                                    engine.config.notificationsEnabled = granted
                                    if !granted { ToastCenter.shared.show("请在系统设置中开启通知权限", isError: true) }
                                }
                            } else {
                                engine.config.notificationsEnabled = false
                            }
                        }
                    ))
                }

                MoonSettingsGroup("策略与相册范围") {
                    Button {
                        showPolicySheet = true
                    } label: {
                        MoonSettingLink(title: "备份策略", value: "\(conflictLabel) · \(orderLabel)")
                    }
                    Button {
                        Task {
                            _ = await engine.requestPermissionAndLoadAlbums()
                            showAlbumsSheet = true
                        }
                    } label: {
                        MoonSettingLink(title: "需要备份的相册", value: albumsLabel)
                    }
                    if let last = engine.config.lastRunAt {
                        LabeledContent("上次备份", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                }

                VStack(spacing: 12) {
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
                    .buttonStyle(MoonPrimaryButton())
                    .disabled(engine.config.targetSpaceId.isEmpty)

                    PhotosPicker(selection: $chosen, matching: engine.config.includeVideos ? .any(of: [.images, .videos]) : .images, photoLibrary: .shared()) {
                        Label("选择照片备份", systemImage: "photo.on.rectangle")
                            .frame(minHeight: 44)
                    }
                    .disabled(engine.isRunning || engine.config.targetSpaceId.isEmpty)
                    .onChange(of: chosen) { _, items in
                        guard !items.isEmpty else { return }
                        chosen = []
                        let identifiers = Set(items.compactMap { $0.itemIdentifier })
                        guard identifiers.count == items.count else {
                            ToastCenter.shared.show("无法识别部分原件，请检查相册权限", isError: true)
                            return
                        }
                        Task {
                            _ = await engine.requestPermissionAndLoadAlbums()
                            _ = await engine.runBackupPass(maxBatch: .max, selected: identifiers)
                        }
                    }
                    Button("同步增量记录 · 只读预检") {
                        Task {
                            _ = await engine.requestPermissionAndLoadAlbums()
                            await engine.syncCloudBaselineOnly()
                        }
                    }
                    .font(.subheadline)
                    .disabled(engine.isRunning || engine.config.targetSpaceId.isEmpty)
                    if let date = engine.lastSync {
                        Text("上次同步 " + date.formatted(date: .abbreviated, time: .shortened))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("重置本机记录", role: .destructive) {
                        showResetConfirm = true
                    }
                    .font(.footnote)
                    .disabled(engine.isRunning)
                }.frame(maxWidth: .infinity)
            }.padding(16)
        }
        .background(MoonlightPageBackground())
        .toggleStyle(MoonSwitch())
        .moonHeader("照片备份", back: true)
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(title: "选择备份目录", confirmLabel: "设为备份目录", backupOnly: true) { spaceId, parentId, folderName in
                var target = engine.config
                target.targetSpaceId = spaceId
                target.targetParentId = parentId.isEmpty ? "0" : parentId
                target.targetFolderName = folderName
                target.enabled = false
                target.lastRunAt = nil
                engine.config = target
            }
        }
        .sheet(isPresented: $showPolicySheet) {
            PhotoBackupPolicySheet()
        }
        .sheet(isPresented: $showAlbumsSheet) {
            PhotoBackupAlbumsSheet()
        }
        .moonPrompt("重置本机记录？云端照片和未完成任务将保留。", isPresented: $showResetConfirm) {
            Button("确认重置", role: .destructive) { engine.resetLedger() }
            Button("取消", role: .cancel) {}
        }
        .onAppear {
            engine.bootstrapIfNeeded()
            engine.refreshLedgerCounts()
        }
    }
}

private struct PhotoBackupPolicySheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        NavigationStack {
            MoonPage {
                MoonSettingsGroup("同名文件处理") {
                    MoonChoice(title: "冲突策略", selection: $engine.config.conflictPolicy, choices: [("KEEP_BOTH", "保留两者（推荐）"), ("SKIP", "跳过同名"), ("REPLACE", "替换文件（新增版本）")])
                }
                MoonSettingsGroup("扫描顺序") {
                    MoonChoice(title: "备份顺序", selection: $engine.config.order, choices: [("NEWEST", "最新照片优先（从新到旧）"), ("OLDEST", "最早照片优先（从旧到新）")])
                }
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("备份策略", back: false, trailing: {
                Button("完成") { dismiss() }
            })
        }.moonFitSheet(header: 50)
    }
}

private struct PhotoBackupAlbumsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        NavigationStack {
            MoonRows {
                ForEach(engine.albums) { album in
                    let isAll = album.id == "Camera"
                    let selected = engine.config.selectedAlbumIds.contains(album.id) || (isAll && engine.config.selectedAlbumIds.isEmpty)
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
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }.moonRow()
                    }
                }
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("需要备份的相册", back: false, trailing: {
                Button("完成") { dismiss() }
            })
        }.moonFitSheet(header: 50)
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
        MoonPage {
            MoonSettingsGroup("密码与私密空间") {
                Button("修改登录密码") { showChangeLoginPwd = true }.buttonStyle(MoonRowAction())
                Button(vaultStatus?.configured == true ? "修改私密空间密码" : "设置私密空间密码") {
                    showVaultPwdSheet = true
                }
                .buttonStyle(MoonRowAction())
                if bio.isAvailable {
                    Toggle("使用 \(bio.label) 解锁私密空间", isOn: Binding(
                        get: { biometricVaultEnabled },
                        set: { enabled in
                            if enabled {
                                showEnrollBiometricSheet = true
                            } else {
                                Task {
                                    do {
                                        try await DriveAPI.revokeVaultBiometric()
                                        biometricVaultEnabled = false
                                        ToastCenter.shared.show("已关闭面容解锁私密空间")
                                    } catch {
                                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                                    }
                                }
                            }
                        }
                    ))
                }
            }

            MoonSettingsGroup("应用保护") {
                Toggle("启动时使用 \(bio.label) 解锁", isOn: $session.appStartupLockEnabled)
                    .disabled(!bio.isAvailable)
                Toggle("切入后台时自动隐私模糊", isOn: $session.backgroundBlurEnabled)
                MoonChoice(title: "私密空间空闲自动锁定", selection: $session.vaultIdleMinutes, choices: [(5, "5 分钟"), (15, "15 分钟"), (30, "30 分钟"), (60, "60 分钟")])
            }

            MoonSettingsGroup("已登录设备") {
                if loadingSessions {
                    MoonLoading("")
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
                                .buttonStyle(MoonAction())
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("账户与安全", back: true)
        .sheet(isPresented: $showChangeLoginPwd) { ChangeLoginPasswordSheet() }
        .sheet(isPresented: $showVaultPwdSheet) {
            VaultPasswordManageSheet(configured: vaultStatus?.configured == true) {
                Task { vaultStatus = try? await DriveAPI.vaultPasswordStatus() }
            }
        }
        .moonPrompt("开启面容解锁私密空间", isPresented: $showEnrollBiometricSheet) {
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
        .moonPrompt("确定强制下线该设备？", isPresented: Binding(
            get: { revokingSession != nil },
            set: { if !$0 { revokingSession = nil } }
        )) {
            Button("下线设备", role: .destructive) {
                guard let target = revokingSession else { return }
                revokingSession = nil
                Task {
                    do {
                        try await AccountAPI.revokeSession(id: target.id)
                        sessions.removeAll { $0.id == target.id }
                        ToastCenter.shared.show("已下线设备")
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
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
            MoonPage {
                SecureField("当前登录密码", text: $current)
                SecureField("新登录密码（至少 8 位）", text: $next)
                SecureField("确认新密码", text: $confirm)
                Button {
                    Task { await save() }
                } label: {
                    if saving { MoonLoading("保存中…") } else { Text("保存新密码").fontWeight(.semibold) }
                }
                .buttonStyle(MoonPrimaryButton())
                .disabled(saving || current.isEmpty || next.count < 8 || next != confirm)
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("修改登录密码", back: false, leading: {
                Button("取消") { dismiss() }
            })
        }.moonFitSheet(header: 50)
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
            MoonPage {
                if configured {
                    SecureField("当前私密密码", text: $current)
                }
                SecureField("新私密密码（至少 6 位）", text: $next)
                SecureField("确认新密码", text: $confirm)
                Button {
                    Task { await save() }
                } label: {
                    if saving { MoonLoading("") } else { Text("保存").fontWeight(.semibold) }
                }
                .buttonStyle(MoonPrimaryButton())
                .disabled(saving || (configured && current.isEmpty) || next.count < 6 || next != confirm)
            }
            .toggleStyle(MoonSwitch())
            .moonHeader(configured ? "修改私密密码" : "设置私密密码", back: false, leading: {
                Button("取消") { dismiss() }
            })
        }.moonFitSheet(header: 50)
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
    @AppStorage("cloudlane.cache.limitMB") private var cacheLimitMB = 1024

    var body: some View {
        MoonPage {
            MoonSettingsGroup("本地占用") {
                LabeledContent("离线文件", value: CloudlaneFormatters.formatBytes(stats.offlineBytes))
                LabeledContent("预览临时缓存", value: CloudlaneFormatters.formatBytes(stats.previewBytes))
                LabeledContent("缩略图缓存", value: CloudlaneFormatters.formatBytes(stats.thumbnailBytes))
                LabeledContent("合计", value: CloudlaneFormatters.formatBytes(stats.totalBytes))
            }
            MoonSettingsGroup("缓存上限") {
                MoonChoice(title: "预览与缩略图上限", selection: $cacheLimitMB, choices: [(500, "500 MB"), (1024, "1 GB"), (2048, "2 GB"), (5120, "5 GB"), (0, "不限制")])
            }
            MoonSettingsGroup("") {
                Button("清理预览与缩略图缓存") {
                    OfflineCacheStore.shared.clearPreviewAndThumbCaches()
                    Task { await ThumbnailPipeline.shared.clearMemory() }
                    stats = OfflineCacheStore.shared.computeStats()
                    ToastCenter.shared.show("已清理缓存")
                }.buttonStyle(MoonRowAction())
                Button("清空全部离线文件", role: .destructive) {
                    showClearOfflineConfirm = true
                }.buttonStyle(MoonRowAction())
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("存储与缓存", back: true)
        .task(id: cacheLimitMB) {
            let updated = await Task.detached(priority: .utility) {
                OfflineCacheStore.shared.enforceCacheLimit()
                return OfflineCacheStore.shared.computeStats()
            }.value
            if !Task.isCancelled { stats = updated }
        }
        .moonPrompt("确定清空全部离线文件？", isPresented: $showClearOfflineConfirm) {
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

// MARK: - B2-4：个人资料编辑 / 文件偏好 / 网络与流量设置

struct ProfileEditView: View {
    @State private var displayName = SessionManager.shared.currentUser?.displayName ?? ""
    @State private var avatarUrl = SessionManager.shared.currentUser?.avatarUrl ?? ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var saving = false
    @State private var uploadingAvatar = false

    var body: some View {
        MoonPage {
            MoonSettingsGroup("") {
                HStack(spacing: 16) {
                    avatarPreview
                    VStack(alignment: .leading, spacing: 6) {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Text(uploadingAvatar ? "正在上传头像…" : "更换头像")
                                .font(.subheadline.weight(.medium))
                        }
                        .disabled(uploadingAvatar)
                        if !avatarUrl.isEmpty {
                            Button("清除当前头像", role: .destructive) {
                                avatarUrl = ""
                            }
                            .font(.caption)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            MoonSettingsGroup("昵称") {
                TextField("请输入昵称", text: $displayName)
            }

            MoonSettingsGroup("") {
                Button {
                    Task { await saveProfile() }
                } label: {
                    HStack {
                        Spacer()
                        if saving { MoonLoading("") } else { Text("保存资料").fontWeight(.semibold) }
                        Spacer()
                    }
                }
                .buttonStyle(MoonPrimaryButton())
                .disabled(saving || uploadingAvatar || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("个人资料", back: true)
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await uploadSelectedAvatar(item) }
        }
    }

    @ViewBuilder
    private var avatarPreview: some View {
        if let resolved = ServerConfigStore.shared.resolveAssetURL(avatarUrl) {
            AsyncImage(url: resolved) { phase in
                if let img = phase.image {
                    img.resizable().scaledToFill()
                } else {
                    avatarInitial
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            avatarInitial
        }
    }

    private var avatarInitial: some View {
        Text(String((displayName.isEmpty ? "挽" : displayName).prefix(1)))
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .background(MoonlightTheme.avatarGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func uploadSelectedAvatar(_ item: PhotosPickerItem) async {
        uploadingAvatar = true
        defer { uploadingAvatar = false }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        do {
            let url = try await AccountAPI.uploadAvatar(data: data)
            avatarUrl = url
            ToastCenter.shared.show("头像已上传，点击保存生效")
        } catch {
            ToastCenter.shared.show("头像上传失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func saveProfile() async {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        saving = true
        defer { saving = false }
        do {
            try await AccountAPI.updateMe(displayName: trimmed, avatarUrl: avatarUrl.isEmpty ? nil : avatarUrl)
            if let fresh = try? await AccountAPI.me() {
                SessionManager.shared.currentUser = fresh
            }
            ToastCenter.shared.show("个人资料已更新")
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

struct FilePreferencesView: View {
    @State private var defaultView = UserDefaults.standard.bool(forKey: "cloudlane.files.isGrid") ? "grid" : "list"
    @State private var defaultSort = UserDefaults.standard.string(forKey: "cloudlane.files.sortBy") ?? "updatedAt"
    @State private var maxVersions = 10
    @State private var systemMax = 50
    @State private var loading = true
    @State private var savingPolicy = false
    @State private var policyAvailable = false

    var body: some View {
        MoonPage {
            MoonSettingsGroup("默认浏览方式") {
                MoonChoice(title: "文件视图", selection: $defaultView, choices: [("list", "列表视图"), ("grid", "网格视图")])
                .onChange(of: defaultView) { _, v in
                    UserDefaults.standard.set(v == "grid", forKey: "cloudlane.files.isGrid")
                }

                MoonChoice(title: "默认排序", selection: $defaultSort, choices: [("updatedAt", "按时间"), ("name", "按名称"), ("size", "按大小")])
                .onChange(of: defaultSort) { _, v in
                    UserDefaults.standard.set(v, forKey: "cloudlane.files.sortBy")
                }
            }

            MoonSettingsGroup("历史版本保留上限") {
                if loading {
                    MoonLoading("")
                } else if policyAvailable {
                    MoonVersionLimit(value: $maxVersions, maximum: max(1, systemMax))
                        .disabled(savingPolicy)
                    Button(savingPolicy ? "保存中…" : "保存版本策略") {
                        savingPolicy = true
                        Task {
                            defer { savingPolicy = false }
                            do {
                                let updated = try await AccountAPI.updateVersionPolicy(maxVersions: maxVersions)
                                maxVersions = updated.maxVersions
                                ToastCenter.shared.show("版本保留策略已保存")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, isError: true)
                            }
                        }
                    }.buttonStyle(MoonPrimaryButton()).disabled(savingPolicy)
                } else {
                    Button("加载失败，点击重试") { Task { await loadPolicy() } }
                        .buttonStyle(MoonAction())
                }
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("文件偏好", back: true)
        .task { await loadPolicy() }
    }

    private func loadPolicy() async {
        loading = true
        defer { loading = false }
        if let policy = try? await AccountAPI.versionPolicy() {
            systemMax = max(1, policy.systemMaxVersions)
            maxVersions = min(systemMax, max(1, policy.maxVersions))
            policyAvailable = true
        }
    }
}

struct NetworkSettingsView: View {
    @AppStorage("cloudlane.network.wifiOnlyUpload") private var wifiOnlyUpload = false
    @AppStorage("cloudlane.network.warnCellularVideo") private var warnCellularVideo = true
    @AppStorage("cloudlane.network.dataSaverThumbs") private var dataSaverThumbs = false

    var body: some View {
        let engine = PhotoBackupEngine.shared
        MoonPage {
            MoonSettingsGroup("当前网络状态") {
                LabeledContent("网络连接", value: engine.isOnline ? (engine.isOnWiFi ? "Wi-Fi" : "蜂窝移动网络") : "离线")
            }
            MoonSettingsGroup("流量保护") {
                Toggle("仅 Wi-Fi 环境下自动上传", isOn: $wifiOnlyUpload)
                Toggle("蜂窝网络播放视频前提醒", isOn: $warnCellularVideo)
                Toggle("蜂窝网络使用省流缩略图", isOn: $dataSaverThumbs)
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("网络与流量", back: true)
    }
}

// MARK: - Batch 3：主题与外观（浅/深/跟随系统 + 5 种强调色）

struct AppearanceSettingsView: View {
    private let accents: [(key: String, name: String, hex: UInt)] = [
        ("blue", "海蓝", 0x3B82F6),
        ("violet", "紫罗兰", 0x7C3AED),
        ("green", "森林", 0x10B981),
        ("rose", "玫瑰", 0xE11D48),
        ("orange", "暖橙", 0xF97316)
    ]

    var body: some View {
        @Bindable var theme = ThemeStore.shared
        MoonPage {
            MoonSettingsGroup("颜色模式") {
                MoonlightSegmentedControl(items: [("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")], selection: $theme.colorMode)
            }

            MoonSettingsGroup("主题强调色") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 12) {
                    ForEach(accents, id: \.key) { opt in
                        Button {
                            theme.accentKey = opt.key
                        } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: opt.hex))
                                        .frame(width: 38, height: 38)
                                    if theme.accentKey == opt.key {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                    }
                                }
                                Text(opt.name)
                                    .font(.caption2)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .toggleStyle(MoonSwitch())
        .moonHeader("主题与外观", back: true)
    }
}


private struct BackupSummaryCard: View {
    let engine: PhotoBackupEngine
    let fallback: String
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: engine.isPreview ? "magnifyingglass" : "icloud")
                Text(engine.isPreview ? "只读预检" : "相册备份").font(.headline)
                Spacer()
                if engine.isRunning { MoonLoading("").foregroundStyle(.white) }
            }
            HStack {
                metric("已记录", engine.backedUpCount)
                metric("待备份", engine.pending)
                metric("待核验", engine.unresolved)
                metric("已跳过", engine.skippedCount)
            }
            Text(engine.statusText == "未启动" ? fallback : engine.statusText)
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited {
                Label("仅核验已获授权的照片", systemImage: "lock").font(.footnote)
            }
        }
        .padding(20).foregroundStyle(.white)
        .background(LinearGradient(colors: [MoonlightTheme.primaryDeep, Color(hex: 0x5367BF)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20))
    }
    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(String(value)).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.footnote)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BackupDuplicatesView: View {
    struct Group: Decodable, Sendable {
        struct File: Decodable, Identifiable, Sendable {
            let nodeId, filename: String
            var id: String { nodeId }
        }
        let kind: String
        let files: [File]
    }
    let space: String
    let parent: String
    @State private var groups: [Group]?
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let groups {
                    Text(groups.isEmpty ? "未发现重复文件" : "发现 \(groups.count) 组重复文件")
                        .font(.headline)
                    Text("仅核对当前目录，不会删除文件。实况照片需原图和视频都相同。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(groups.indices, id: \.self) { index in
                        let group = groups[index]
                        let kind = group.kind == "LIVE" ? "实况照片" : (group.kind == "VIDEO" ? "视频" : "照片")
                        MoonSettingsGroup("\(kind) · \(group.files.count) 份") {
                            ForEach(group.files) { file in
                                Text(file.filename).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重新检测") { Task { await load() } }
                } else {
                    MoonLoading("正在核对云端文件")
                }
            }.padding(16)
        }
        .background(MoonlightPageBackground())
        .moonHeader("重复文件检测", back: true)
        .task { await load() }
    }

    private func load() async {
        error = nil
        do {
            let result: [Group] = try await APIClient.shared.get("/v1/media/backup/duplicates",
                options: APIRequestOptions(query: ["spaceId": space, "parentId": parent], timeout: 120))
            groups = result
        } catch { self.error = error.localizedDescription }
    }
}
