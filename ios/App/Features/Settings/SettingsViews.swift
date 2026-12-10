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

struct PhotoBackupSettingsView: View {
    @State private var showFolderPicker = false

    var body: some View {
        @Bindable var engine = PhotoBackupEngine.shared
        Form {
            Section {
                Toggle("开启后台自动备份", isOn: $engine.config.enabled)
                Button {
                    showFolderPicker = true
                } label: {
                    LabeledContent("备份目标目录", value: engine.config.targetSpaceId.isEmpty ? "未选择" : engine.config.targetFolderName)
                }
                Toggle("仅 Wi-Fi 环境备份", isOn: $engine.config.wifiOnly)
                Toggle("仅充电时后台备份", isOn: $engine.config.chargingOnly)
                Toggle("同时备份视频", isOn: $engine.config.includeVideos)
                Toggle("跳过云端已有同名文件（防重保护）", isOn: $engine.config.skipIfExistsInCloud)
                Toggle("最新照片优先", isOn: $engine.config.newestFirst)
            } header: {
                Text("备份策略（兼容旧版账本 + 云端基线防重）")
            }

            Section("当前状态") {
                LabeledContent("状态", value: engine.statusText)
                LabeledContent("已备份指纹数", value: "\(engine.backedUpCount) 项")
                Button("校准云端基线（仅入账不上传）") {
                    Task {
                        _ = await engine.requestPermissionAndLoadAlbums()
                        await engine.syncCloudBaselineOnly()
                    }
                }
                .disabled(engine.isRunning)
                Button(engine.isRunning ? "停止当前备份" : "立即执行一次增量备份") {
                    if engine.isRunning {
                        engine.stopBackup()
                    } else {
                        Task {
                            _ = await engine.requestPermissionAndLoadAlbums()
                            engine.startManualBackup()
                        }
                    }
                }
                Button("重置本地备份记录", role: .destructive) {
                    engine.resetLedger()
                }
            }
        }
        .navigationTitle("相册自动备份")
        .sheet(isPresented: $showFolderPicker) {
            FolderPickerSheet(title: "选择备份目录", confirmLabel: "设为备份目录") { spaceId, parentId, folderName in
                engine.config.targetSpaceId = spaceId
                engine.config.targetParentId = parentId
                engine.config.targetFolderName = folderName
            }
        }
    }
}

struct SecuritySettingsView: View {
    @State private var sessions: [DeviceSessionItem] = []
    @State private var loadingSessions = true
    private let bio = BiometricAuth.checkAvailability()

    var body: some View {
        @Bindable var session = SessionManager.shared
        Form {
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
                                Text("\(item.clientType) · \(item.ipAddress)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !item.current {
                                Button("下线", role: .destructive) {
                                    Task {
                                        try? await AccountAPI.revokeSession(id: item.id)
                                        sessions.removeAll { $0.id == item.id }
                                    }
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
        .task {
            sessions = (try? await AccountAPI.listSessions()) ?? []
            loadingSessions = false
        }
    }
}

struct CacheSettingsView: View {
    @State private var stats = OfflineCacheStore.shared.computeStats()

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
                    ToastCenter.shared.show("已清理预览与缩略图缓存")
                }
                Button("清空全部离线文件", role: .destructive) {
                    OfflineCacheStore.shared.clearAllOfflineFiles()
                    SpotlightIndexer.clearAll()
                    stats = OfflineCacheStore.shared.computeStats()
                    ToastCenter.shared.show("已清空离线文件")
                }
            }
        }
        .navigationTitle("存储与缓存")
    }
}
