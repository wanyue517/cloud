import CloudlaneKit
import SwiftUI

/// 主应用 4-Tab 外壳（首页 / 文件 / 共享 / 我的）+ 全局浮条 + 统一 Toast
struct MainTabView: View {
    @State private var selectedTab = 0
    @State private var showTransfers = false
    @State private var spaces: [Space] = []
    @State private var activeSpace: Space?

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    HomeDashboardView(spaces: spaces, onSelectSpace: { space in
                        activeSpace = space
                        selectedTab = 1
                    })
                }
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(0)

                NavigationStack {
                    FilesTabRootView(spaces: $spaces, activeSpace: $activeSpace)
                }
                .tabItem { Label("文件", systemImage: "folder.fill") }
                .tag(1)

                NavigationStack {
                    SharedCenterView()
                }
                .tabItem { Label("共享", systemImage: "person.2.fill") }
                .tag(2)

                NavigationStack {
                    MeHubView()
                }
                .tabItem { Label("我的", systemImage: "person.crop.circle.fill") }
                .tag(3)
            }

            VStack(spacing: 8) {
                FloatingAudioMiniBar()
                TransferProgressCapsule { showTransfers = true }
            }
            .padding(.bottom, 58)
        }
        .sheet(isPresented: $showTransfers) {
            NavigationStack {
                TransferCenterView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { showTransfers = false }
                        }
                    }
            }
        }
        .task {
            await loadSpacesAndProfile()
        }
    }

    private func loadSpacesAndProfile() async {
        async let userTask = try? AccountAPI.me()
        async let spacesTask = try? DriveAPI.spaces()
        if let user = await userTask {
            SessionManager.shared.currentUser = user
        }
        if let list = await spacesTask {
            spaces = list
            if activeSpace == nil {
                activeSpace = list.first(where: { !$0.isPrivate }) ?? list.first
            }
        }
    }
}

// MARK: - 首页工作台

struct HomeDashboardView: View {
    let spaces: [Space]
    let onSelectSpace: (Space) -> Void

    @State private var recent: [RecentAccessItem] = []
    @State private var quickAccess: [QuickAccessItem] = []
    @State private var previewNode: DriveNode?

    var body: some View {
        List {
            // 快捷入口宫格
            Section {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    quickLink(title: "相册", icon: "photo.on.rectangle.angled", color: .green) { PhotosTimelineView() }
                    quickLink(title: "收藏", icon: "star.fill", color: .orange) { FileBrowserView(source: .favorites) }
                    quickLink(title: "离线", icon: "arrow.down.circle.fill", color: .blue) { FileBrowserView(source: .offline) }
                    quickLink(title: "扫文档", icon: "doc.viewfinder", color: .purple) { DocumentScannerToolView() }
                    quickLink(title: "私密", icon: "lock.shield.fill", color: .indigo) { PrivateVaultGateView() }
                    quickLink(title: "搜索", icon: "magnifyingglass", color: .teal) { FileBrowserView(source: .search(query: "")) }
                    quickLink(title: "传输", icon: "arrow.up.arrow.down.circle.fill", color: .cyan) { TransferCenterView() }
                    quickLink(title: "消息", icon: "bell.fill", color: .pink) { MessagesInboxView() }
                }
                .padding(.vertical, 6)
            }

            if !spaces.isEmpty {
                Section("我的空间") {
                    ForEach(spaces) { space in
                        Button {
                            onSelectSpace(space)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: space.isPrivate ? "lock.fill" : (space.kind == .shared ? "person.2.fill" : "externaldrive.fill"))
                                    .foregroundStyle(space.isPrivate ? .indigo : .blue)
                                Text(space.name).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            if !quickAccess.isEmpty {
                Section("置顶与常用") {
                    ForEach(quickAccess.prefix(6)) { item in
                        Button { previewNode = item.toDriveNode() } label: {
                            HStack(spacing: 12) {
                                NodeThumbnailView(node: item.toDriveNode(), size: 40)
                                VStack(alignment: .leading) {
                                    Text(item.name).foregroundStyle(.primary).lineLimit(1)
                                    Text(item.spaceName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !recent.isEmpty {
                Section("最近浏览") {
                    ForEach(recent.prefix(8)) { item in
                        Button { previewNode = item.toDriveNode() } label: {
                            HStack(spacing: 12) {
                                NodeThumbnailView(node: item.toDriveNode(), size: 40)
                                VStack(alignment: .leading) {
                                    Text(item.name).foregroundStyle(.primary).lineLimit(1)
                                    Text("\(item.spaceName) · \(CloudlaneFormatters.formatDate(item.accessedAt))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("挽月云盘")
        .sheet(item: $previewNode) { node in UnifiedPreviewSheet(node: node) }
        .refreshable { await load() }
        .task { await load() }
    }

    private func quickLink<Dest: View>(title: String, icon: String, color: Color, @ViewBuilder destination: () -> Dest) -> some View {
        NavigationLink(destination: destination) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(color)
                    .frame(width: 44, height: 44)
                    .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.primary)
            }
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        async let r = try? DriveAPI.recentAccess()
        async let q = try? DriveAPI.quickAccess()
        recent = await r ?? []
        quickAccess = await q ?? []
        SpotlightIndexer.index(nodes: recent.map { $0.toDriveNode() })
    }
}

// MARK: - 文件标签根视图（复用唯一 FileBrowserView）

struct FilesTabRootView: View {
    @Binding var spaces: [Space]
    @Binding var activeSpace: Space?
    @State private var showTrash = false

    var body: some View {
        Group {
            if let space = activeSpace {
                FileBrowserView(source: .directory(spaceId: space.id, parentId: "0", title: space.name))
                    .id(space.id)
                    .navigationDestination(isPresented: $showTrash) {
                        FileBrowserView(source: .trash(spaceId: space.id))
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                ForEach(spaces) { s in
                                    Button {
                                        activeSpace = s
                                    } label: {
                                        Label(s.name, systemImage: s.id == space.id ? "checkmark" : (s.isPrivate ? "lock" : "folder"))
                                    }
                                }
                                Divider()
                                Button {
                                    showTrash = true
                                } label: {
                                    Label("回收站", systemImage: "trash")
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(space.name).font(.headline)
                                    Image(systemName: "chevron.down").font(.caption2)
                                }
                            }
                        }
                    }
            } else {
                ProgressView("加载空间中...")
            }
        }
    }
}

// MARK: - 私密空间解锁门禁（面容 ID + 密码）

struct PrivateVaultGateView: View {
    @State private var unlocked = false
    @State private var password = ""
    @State private var loading = false

    var body: some View {
        if unlocked {
            FileBrowserView(source: .privateVault)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("立即锁定") {
                            Task {
                                await DriveAPI.lockVault()
                                unlocked = false
                            }
                        }
                    }
                }
        } else {
            VStack(spacing: 20) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.indigo)
                Text("私密空间已锁定")
                    .font(.title2.bold())
                SecureField("请输入私密空间密码", text: $password)
                    .padding()
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 28)

                Button {
                    Task { await unlockWithPassword() }
                } label: {
                    if loading { ProgressView() } else { Text("密码解锁").fontWeight(.semibold) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty || loading)

                if BiometricAuth.checkAvailability().isAvailable {
                    Button {
                        Task { await unlockWithBiometric() }
                    } label: {
                        Label("使用 \(BiometricAuth.checkAvailability().label) 解锁", systemImage: "faceid")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .navigationTitle("私密空间")
            .task {
                unlocked = await TokenCoordinator.shared.hasActiveVaultToken()
            }
        }
    }

    private func unlockWithPassword() async {
        loading = true
        defer { loading = false }
        do {
            _ = try await DriveAPI.unlockVault(password: password, idleMinutes: SessionManager.shared.vaultIdleMinutes)
            password = ""
            unlocked = true
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func unlockWithBiometric() async {
        loading = true
        defer { loading = false }
        do {
            _ = try await DriveAPI.unlockVaultBiometric(idleMinutes: SessionManager.shared.vaultIdleMinutes)
            unlocked = true
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

// MARK: - 我的中心

struct MeHubView: View {
    var body: some View {
        let user = SessionManager.shared.currentUser
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(user?.displayName.isEmpty == false ? user!.displayName : "挽月用户")
                            .font(.headline)
                        if let user, user.quotaBytes > 0 {
                            let ratio = Double(user.usedBytes) / Double(user.quotaBytes)
                            ProgressView(value: min(1, ratio))
                            Text("已用 \(CloudlaneFormatters.formatBytes(user.usedBytes)) / \(CloudlaneFormatters.formatBytes(user.quotaBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section("常用工具") {
                NavigationLink { TransferCenterView() } label: { Label("传输任务中心", systemImage: "arrow.up.arrow.down.circle") }
                NavigationLink { FileBrowserView(source: .offline) } label: { Label("离线文件", systemImage: "arrow.down.circle") }
                NavigationLink { PhotosTimelineView() } label: { Label("云端相册", systemImage: "photo.on.rectangle") }
                NavigationLink { DocumentScannerToolView() } label: { Label("文档扫描转 PDF", systemImage: "doc.viewfinder") }
                NavigationLink { MessagesInboxView() } label: { Label("消息中心", systemImage: "bell") }
            }

            Section {
                NavigationLink { SettingsHomeView() } label: { Label("系统设置", systemImage: "gearshape") }
            }
        }
        .navigationTitle("我的")
    }
}
