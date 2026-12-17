import CloudlaneKit
import SwiftUI

/// 主应用 4-Tab 外壳（1:1 对齐旧版 MobileTabLayout.vue：首页 / 文件 / 共享 / 我的）
struct MainTabView: View {
    @State private var selectedTab = 0
    @State private var showTransfers = false
    @State private var spaces: [Space] = []
    @State private var activeSpace: Space?
    @State private var unreadMessageCount = 0
    @State private var spaceRequest = UUID()
    @State private var privacyRevision = 0
    @State private var spacesLoaded = false
    @State private var spacesFailed = false

    var body: some View {
        Group {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    HomeDashboardView(
                        unreadCount: unreadMessageCount,
                        onOpenTransfers: { showTransfers = true }
                    )
                }
                .id(privacyRevision)
                .safeAreaInset(edge: .bottom, spacing: 0) { playbackStrip }
                .tabItem { Label("首页", systemImage: "house") }
                .tag(0)

                NavigationStack {
                    FilesTabRootView(spaces: $spaces, activeSpace: $activeSpace, loaded: spacesLoaded, failed: spacesFailed, onReloadSpaces: { await loadSpacesAndProfile() })
                }
                .id(privacyRevision)
                .safeAreaInset(edge: .bottom, spacing: 0) { playbackStrip }
                .tabItem { Label("文件", systemImage: "folder") }
                .tag(1)

                NavigationStack {
                    SharedCenterView()
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { playbackStrip }
                .tabItem { Label("共享", systemImage: "person.2") }
                .tag(2)

                NavigationStack {
                    MeHubView(
                        defaultSpaceId: activeSpace?.id ?? spaces.first?.id ?? "0",
                        unreadCount: unreadMessageCount,
                        onPrivacyChange: { id in
                            spaces.removeAll { $0.id == id }
                            if activeSpace?.id == id { activeSpace = spaces.first }
                            privacyRevision += 1
                            await loadSpacesAndProfile()
                        }
                    )
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { playbackStrip }
                .tabItem { Label("我的", systemImage: "person") }
                .badge(min(99, unreadMessageCount + TransferEngine.shared.activeCount))
                .tag(3)
            }
        }
        .sheet(isPresented: $showTransfers) {
            NavigationStack {
                TransferCenterView(presentedAsSheet: true)
            }
        }
        .task {
            await loadSpacesAndProfile()
        }
    }

    private var playbackStrip: some View {
        VStack(spacing: 6) {
            FloatingAudioMiniBar()
            TransferProgressCapsule { showTransfers = true }
        }
    }

    private func loadSpacesAndProfile() async {
        let request = UUID()
        spaceRequest = request
        async let userTask = try? AccountAPI.me()
        async let spacesTask = try? DriveAPI.spaces()
        async let inboxTask = try? ShareAPI.inboxMessages()
        if let user = await userTask {
            SessionManager.shared.currentUser = user
        }
        let result = await spacesTask
        guard request == spaceRequest else { return }
        spacesLoaded = true
        spacesFailed = result == nil
        if let list = result {
            let visible = list.filter { !$0.isPrivate }
            spaces = visible
            activeSpace = visible.first(where: { $0.id == activeSpace?.id }) ?? visible.first
        }
        if let inbox = await inboxTask {
            unreadMessageCount = inbox.unreadCount
        }
    }
}

// MARK: - Tab 1：1:1 复刻旧版 views/home/index.vue（月光轻拟态首页）

struct HomeDashboardView: View {
    @Environment(\.colorScheme) private var scheme
    let unreadCount: Int
    let onOpenTransfers: () -> Void

    @State private var quickItems: [QuickAccessItem] = []
    @State private var recentItems: [RecentAccessItem] = []
    @State private var previewSiblings: [DriveNode] = []
    @State private var previewNode: DriveNode?
    @State private var openSearch = false
    @State private var openMessages = false
    @State private var openRecent = false

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 6 { return "夜深了" }
        if hour < 12 { return "早安" }
        if hour < 18 { return "午后好" }
        return "晚上好"
    }

    var body: some View {
        let user = SessionManager.shared.currentUser
        ZStack {
            MoonlightPageBackground()
            VStack(spacing: 0) {
                // 固定顶部 BrandBar（Logo + 站点名 | 传输任务 + 消息中心）
                HStack {
                    HStack(spacing: 8) {
                        Image("BrandLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 32, height: 32)
                        Text("挽月云盘")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Button(action: onOpenTransfers) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 18))
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    .frame(width: 40, height: 40)
                                if TransferEngine.shared.activeCount > 0 {
                                    Circle().fill(MoonlightTheme.primary).frame(width: 7, height: 7).offset(x: -7, y: 8)
                                }
                            }
                        }
                        Button { openMessages = true } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "envelope")
                                    .font(.system(size: 18))
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    .frame(width: 40, height: 40)
                                if unreadCount > 0 {
                                    Circle().fill(MoonlightTheme.primary).frame(width: 7, height: 7).offset(x: -7, y: 8)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .frame(height: 56)

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        // 欢迎区 + 搜索框 + Moonlight Hero 卡片
                        VStack(alignment: .leading, spacing: 18) {
                            HStack(alignment: .center) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("你的私人云端")
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(1.6)
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    Text("\(greeting)，\(user?.displayName.isEmpty == false ? user!.displayName : "欢迎回来")")
                                        .font(.system(size: 26, weight: .bold))
                                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(String((user?.displayName.isEmpty == false ? user!.displayName : "挽").prefix(1)))
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 48, height: 48)
                                    .background(MoonlightTheme.avatarGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            }

                            // 搜索入口条（1:1 复刻 m-home-search）
                            Button { openSearch = true } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "magnifyingglass")
                                    Text("搜索文件、照片和文档")
                                    Spacer()
                                }
                                .font(.system(size: 14))
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                .padding(.horizontal, 16)
                                .frame(height: 50)
                                .background(MoonlightTheme.cardGradient(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(MoonlightTheme.cardBorder(scheme), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)

                            // 月光 Hero 卡片（1:1 复刻 m-home-hero + MoonlightCloud 插画 + 云端空间进度）
                            MoonlightCard(cornerRadius: 24, padding: 20) {
                                VStack(alignment: .leading, spacing: 18) {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text("每一份珍贵，\n都安心收好。")
                                                .font(.system(size: 21, weight: .bold))
                                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                .lineSpacing(4)
                                            Text("照片、灵感与日常，在自己的云端井然有序。")
                                                .font(.system(size: 12))
                                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                .lineSpacing(3)
                                            HStack(spacing: 4) {
                                                Image(systemName: "checkmark.shield.fill")
                                                Text("私有存储 · 安全同步")
                                            }
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(MoonlightTheme.primary)
                                        }
                                        Spacer(minLength: 4)
                                        Image("MoonlightCloud")
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 122, height: 122)
                                    }

                                    // 底部云端空间进度条
                                    VStack(spacing: 8) {
                                        HStack {
                                            Text("云端空间")
                                            Spacer()
                                            if let user {
                                                Text("\(CloudlaneFormatters.formatBytes(user.usedBytes)) / \(CloudlaneFormatters.formatBytes(user.quotaBytes))")
                                            } else {
                                                Text("正在读取…")
                                            }
                                        }
                                        .font(.system(size: 11))
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))

                                        let ratio = (user != nil && user!.quotaBytes > 0)
                                            ? min(1.0, Double(user!.usedBytes) / Double(user!.quotaBytes))
                                            : 0.0
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(MoonlightTheme.mutedBg(scheme))
                                                Capsule()
                                                    .fill(MoonlightTheme.quotaBarGradient)
                                                    .frame(width: max(4, geo.size.width * ratio))
                                            }
                                        }
                                        .frame(height: 5)
                                    }
                                }
                            }
                        }

                        // 快捷访问横向卡片（1:1 复刻 quickItems）
                        if !quickItems.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Label("快捷访问", systemImage: "pin.fill")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                                    Spacer()
                                    Text("\(quickItems.count) 项")
                                        .font(.caption)
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 12) {
                                        ForEach(quickItems) { item in
                                            MoonlightCard(cornerRadius: 22, padding: 14) {
                                                ZStack(alignment: .topTrailing) {
                                                    Button {
                                                        previewSiblings = quickItems.map { $0.toDriveNode() }.filter { !$0.isFolder }
                                                        previewNode = item.toDriveNode()
                                                    } label: {
                                                        VStack(alignment: .leading, spacing: 8) {
                                                            NodeThumbnailView(node: item.toDriveNode(), size: 42)
                                                            Text(item.name)
                                                                .font(.system(size: 14, weight: .semibold))
                                                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                                .lineLimit(1)
                                                            Text(item.spaceName)
                                                                .font(.caption)
                                                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                                .lineLimit(1)
                                                        }
                                                        .frame(width: 132, alignment: .leading)
                                                    }
                                                    .buttonStyle(.plain)

                                                    Button {
                                                        Task {
                                                            do {
                                                                try await DriveAPI.setPin(spaceId: item.spaceId, nodeId: item.nodeId, enabled: false)
                                                                quickItems.removeAll { $0.id == item.id }
                                                                ToastCenter.shared.show("已取消快捷访问")
                                                            } catch {
                                                                ToastCenter.shared.show(error.localizedDescription, isError: true)
                                                            }
                                                        }
                                                    } label: {
                                                        Image(systemName: "xmark")
                                                            .font(.caption2)
                                                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                            .padding(6)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // 继续浏览（1:1 复刻 recentItems）
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("继续浏览", systemImage: "clock")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                Spacer()
                                Button { openRecent = true } label: {
                                    HStack(spacing: 2) {
                                        Text("查看全部")
                                        Image(systemName: "chevron.right")
                                    }
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(MoonlightTheme.primary)
                                }
                            }

                            if recentItems.isEmpty {
                                MoonlightCard(cornerRadius: 20, padding: 20) {
                                    Text("最近打开过的文件会显示在这里")
                                        .font(.subheadline)
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                        .frame(maxWidth: .infinity, alignment: .center)
                                }
                            } else {
                                VStack(spacing: 10) {
                                    ForEach(recentItems.prefix(8)) { item in
                                        Button {
                                            previewSiblings = recentItems.prefix(8).map { $0.toDriveNode() }.filter { !$0.isFolder }
                                            previewNode = item.toDriveNode()
                                        } label: {
                                            MoonlightCard(cornerRadius: 20, padding: 14) {
                                                HStack(spacing: 12) {
                                                    NodeThumbnailView(node: item.toDriveNode(), size: 44)
                                                    VStack(alignment: .leading, spacing: 3) {
                                                        Text(item.name)
                                                            .font(.system(size: 15, weight: .semibold))
                                                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                            .lineLimit(1)
                                                        Text("\(item.spaceName) · \(CloudlaneFormatters.formatDate(item.accessedAt))")
                                                            .font(.system(size: 13))
                                                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                    }
                                                    Spacer()
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .refreshable { await load() }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $openSearch) { FileBrowserView(source: .search(query: "")) }
        .navigationDestination(isPresented: $openMessages) { MessagesInboxView() }
        .navigationDestination(isPresented: $openRecent) { FileBrowserView(source: .recent) }
        .fullScreenCover(item: $previewNode) { node in UnifiedPreviewSheet(node: node, siblings: previewSiblings) }
        .task { await load() }
    }

    private func load() async {
        async let r = try? DriveAPI.recentAccess()
        async let q = try? DriveAPI.quickAccess()
        recentItems = await r ?? []
        quickItems = await q ?? []
        SpotlightIndexer.index(nodes: recentItems.map { $0.toDriveNode() })
    }
}

// MARK: - Tab 2：文件根视图（空间切换 Sheet + 完整目录工作台）

struct FilesTabRootView: View {
    @Binding var spaces: [Space]
    @Binding var activeSpace: Space?
    let loaded: Bool
    let failed: Bool
    let onReloadSpaces: () async -> Void

    @State private var showSwitcher = false
    @State private var openSearch = false
    @State private var showCreateSpace = false
    @State private var newSpaceName = ""

    var body: some View {
        Group {
            if let space = activeSpace {
                FileBrowserView(
                    source: .directory(spaceId: space.id, parentId: "0", title: space.name),
                    embeddedSpaceTitle: space.name,
                    onOpenSpaceSwitcher: { showSwitcher = true },
                    onOpenSearch: { openSearch = true }
                )
                .id(space.id)
            } else {
                ZStack {
                    MoonlightPageBackground()
                    if !loaded {
                        MoonLoading("加载空间中…")
                    } else if failed {
                        EmptyStateView(icon: "wifi.exclamationmark", title: "空间加载失败", subtitle: "请检查网络连接", actionTitle: "重试") {
                            Task { await onReloadSpaces() }
                        }
                    } else {
                        EmptyStateView(icon: "folder", title: "暂无普通空间", subtitle: "私密空间请从「我的」进入", actionTitle: "新建个人空间") {
                            showSwitcher = true
                        }
                    }
                }
            }
        }
        .navigationDestination(isPresented: $openSearch) {
            FileBrowserView(source: .search(query: ""))
        }
        .sheet(isPresented: $showSwitcher) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(spaces.filter { !$0.isPrivate }) { space in
                        Button {
                            activeSpace = space
                            showSwitcher = false
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: space.kind == .shared ? "person.2.fill" : "externaldrive.fill")
                                    .foregroundStyle(Color.accentColor)
                                Text(space.name).foregroundStyle(.primary)
                                Spacer()
                                if space.id == activeSpace?.id {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }.moonRow()
                        }
                    }
                    }.padding(16).moonMeasureSheet()
                }.buttonStyle(.plain).scrollBounceBehavior(.basedOnSize)
                .moonHeader("切换空间", back: false, leading: {
                    Button("关闭") { showSwitcher = false }
                }, trailing: {
                    Button { showCreateSpace = true } label: { Image(systemName: "plus") }.accessibilityLabel("新建空间")
                })
            }
            .moonFitSheet(header: 50)
            .task { await onReloadSpaces() }
            .moonPrompt("新建个人空间", isPresented: $showCreateSpace) {
                TextField("空间名称", text: $newSpaceName)
                Button("取消", role: .cancel) { newSpaceName = "" }
                Button("创建") {
                    let name = newSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newSpaceName = ""
                    guard !name.isEmpty else { return }
                    Task {
                        do {
                            _ = try await DriveAPI.createSpace(name: name, kind: .personal)
                            await onReloadSpaces()
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - B1-3：私密空间完整流程（首次设密 / 锁定倒计时 / 登录密码重置 / 423回锁 / 新建私密空间 / 隐藏项操作菜单）

struct PrivateVaultGateView: View {
    let onPrivacyChange: (String) async -> Void
    @State private var pendingSpace: Space?
    @State private var updatingSpace = false
    enum VaultTab: String, CaseIterable {
        case spaces = "私密空间"
        case hidden = "隐藏项目"
    }

    @Environment(\.colorScheme) private var scheme
    @State private var unlocked = false
    @State private var vaultStatus: VaultPasswordStatus?
    @State private var password = ""
    @State private var setupConfirm = ""
    @State private var loading = false
    @State private var activeTab: VaultTab = .spaces
    @State private var overview: PrivateOverview?
    @State private var overviewRequest = UUID()
    @State private var overviewError: String?
    @State private var openSpace: Space?
    @State private var openFolder: DriveNode?
    @State private var previewNode: DriveNode?
    @State private var actions = NodeActionCoordinator()
    @State private var showCreatePrivateSpace = false
    @State private var newPrivateSpaceName = ""
    @State private var showResetSheet = false
    @State private var resetLoginPwd = ""
    @State private var resetNewVaultPwd = ""

    var body: some View {
        if unlocked {
            ZStack {
                MoonlightPageBackground()
                VStack(spacing: 0) {
                    MoonlightSegmentedControl(
                        items: VaultTab.allCases.map { tab in
                            let count = tab == .spaces ? overview?.protectedSpaces.count : overview?.items.count
                            return (tab, count.map { "\(tab.rawValue) (\($0))" } ?? tab.rawValue)
                        },
                        selection: $activeTab
                    )
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)

                    if overview == nil && overviewError == nil {
                        MoonLoading("加载中…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let overviewError, overview == nil {
                        EmptyStateView(icon: "wifi.exclamationmark", title: "加载失败", subtitle: overviewError, actionTitle: "重试") {
                            Task { await loadOverview() }
                        }
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 10) {
                                switch activeTab {
                                case .spaces:
                                    let spaces = overview?.protectedSpaces ?? []
                                    if spaces.isEmpty {
                                        EmptyStateView(icon: "lock.shield", title: "暂无私密空间", subtitle: "可在下方开启已有个人空间的保护，也可以新建", actionTitle: "新建私密空间") {
                                            showCreatePrivateSpace = true
                                        }
                                    } else {
                                        ForEach(spaces) { space in
                                            Button { openSpace = space } label: {
                                                MoonlightCard(cornerRadius: 20, padding: 16) {
                                                    HStack(spacing: 12) {
                                                        Image(systemName: "lock.fill")
                                                            .font(.title3)
                                                            .foregroundStyle(.indigo)
                                                            .frame(width: 44, height: 44)
                                                            .background(Color.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                                                        VStack(alignment: .leading, spacing: 3) {
                                                            Text(space.name)
                                                                .font(.system(size: 15, weight: .semibold))
                                                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                            Text("已开启私密保护")
                                                                .font(.caption)
                                                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                        }
                                                        Spacer()
                                                        Image(systemName: "chevron.right")
                                                            .font(.caption)
                                                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                    }
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                if let overview, !overview.spaces.isEmpty {
                                    MoonSettingsGroup("管理空间保护") {
                                        ForEach(overview.spaces.filter { $0.kind != .shared }) { space in
                                            Toggle(space.name, isOn: Binding(
                                                get: { space.privateEnabled ?? space.isPrivate },
                                                set: { _ in pendingSpace = space }
                                            )).disabled(updatingSpace)
                                        }
                                    }.padding(.top, 8)
                                }
                                case .hidden:
                                    let items = overview?.items ?? []
                                    if items.isEmpty {
                                        EmptyStateView(icon: "eye.slash", title: "暂无隐藏项目", subtitle: "设为隐藏的文件或文件夹会显示在这里")
                                    } else {
                                        ForEach(items) { node in
                                            Button {
                                                if node.isFolder { openFolder = node } else { previewNode = node }
                                            } label: {
                                                MoonlightCard(cornerRadius: 20, padding: 14) {
                                                    HStack(spacing: 12) {
                                                        NodeThumbnailView(node: node, size: 44)
                                                        VStack(alignment: .leading, spacing: 3) {
                                                            Text(node.name)
                                                                .font(.system(size: 15, weight: .semibold))
                                                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                                .lineLimit(1)
                                                            Text("\(node.spaceName ?? "") · \(CloudlaneFormatters.formatDate(node.updatedAt))")
                                                                .font(.caption)
                                                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                        }
                                                        Spacer()
                                                        MoonMenu {
                                                            Button { Task { await actions.toggleHidden(node) } } label: { Label("取消隐藏", systemImage: "eye") }
                                                            Button { actions.beginRename(node) } label: { Label("重命名", systemImage: "pencil") }
                                                            Button { actions.beginMove(node) } label: { Label("移动到...", systemImage: "folder") }
                                                            Button { actions.detailNode = node } label: { Label("详情", systemImage: "info.circle") }
                                                            Divider()
                                                            Button(role: .destructive) { actions.confirmingTrashNode = node } label: { Label("移入回收站", systemImage: "trash") }
                                                        } label: {
                                                            Image(systemName: "ellipsis")
                                                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                                .frame(width: 36, height: 36)
                                                        }
                                                    }
                                                }
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 24)
                        }
                        .refreshable { await loadOverview() }
                    }
                }
            }
            .moonHeader("私密空间", back: true, trailing: {
                Button { showCreatePrivateSpace = true } label: { Image(systemName: "plus") }.accessibilityLabel("新建私密空间")
                Button("锁定") {
                    Task {
                        await DriveAPI.lockVault()
                        overviewRequest = UUID()
                        overview = nil
                        activeTab = .spaces
                        unlocked = false
                    }
                }
            })
            .moonPrompt(protectionQuestion, isPresented: Binding(
                get: { pendingSpace != nil },
                set: { if !$0 { pendingSpace = nil } }
            )) {
                Button("取消", role: .cancel) { pendingSpace = nil }
                Button("确认更改", role: .destructive) {
                    guard let space = pendingSpace, !updatingSpace else { return }
                    pendingSpace = nil
                    updatingSpace = true
                    Task { await changeProtection(space) }
                }
            }
            .navigationDestination(item: $openSpace) { space in
                FileBrowserView(source: .directory(spaceId: space.id, parentId: "0", title: space.name))
            }
            .navigationDestination(item: $openFolder) { folder in
                FileBrowserView(source: .directory(spaceId: folder.spaceId, parentId: folder.id, title: folder.name))
            }
            .fullScreenCover(item: $previewNode) { node in
                UnifiedPreviewSheet(node: node, siblings: (overview?.items ?? []).filter { !$0.isFolder }, onMutated: { Task { await loadOverview() } })
            }
            .nodeActionSheets(coordinator: actions)
            .moonPrompt("新建私密空间", isPresented: $showCreatePrivateSpace) {
                TextField("私密空间名称", text: $newPrivateSpaceName)
                Button("取消", role: .cancel) { newPrivateSpaceName = "" }
                Button("创建") {
                    let name = newPrivateSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                    newPrivateSpaceName = ""
                    guard !name.isEmpty else { return }
                    Task {
                        do {
                            _ = try await DriveAPI.createSpace(name: name, kind: .private)
                            activeTab = .spaces
                            await loadOverview()
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                }
            }

            .task {
                actions.onMutated = { Task { await loadOverview() } }
                await loadOverview()
            }
        } else {
            ZStack {
                MoonlightPageBackground()
                VStack(spacing: 20) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.indigo)

                    if vaultStatus?.configured == false {
                        Text("设置私密空间密码")
                            .font(.title2.bold())
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                        Text("首次使用需设置独立私密密码（至少 6 位）")
                            .font(.caption)
                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                        MoonlightCard(cornerRadius: 24, padding: 20) {
                            VStack(spacing: 14) {
                                SecureField("设置私密密码（至少 6 位）", text: $password)
                                    .padding(.horizontal, 14).frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16))
                                SecureField("再次确认私密密码", text: $setupConfirm)
                                    .padding(.horizontal, 14).frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16))
                                Button {
                                    Task { await setupPassword() }
                                } label: {
                                    HStack {
                                        Spacer()
                                        if loading { MoonLoading("").foregroundStyle(.white) }
                                        else { Text("完成设置并进入").fontWeight(.semibold).foregroundStyle(.white) }
                                        Spacer()
                                    }
                                    .frame(height: 48)
                                    .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 16))
                                }
                                .disabled(loading || password.count < 6 || password != setupConfirm)
                            }
                        }
                        .padding(.horizontal, 20)
                    } else {
                        Text("私密空间已锁定")
                            .font(.title2.bold())
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                        if vaultStatus?.locked == true {
                            Text("密码错误次数过多，请稍后再试或使用登录密码重置")
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else {
                            Text("输入私密密码或使用面容 ID 解锁访问")
                                .font(.caption)
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                        }

                        MoonlightCard(cornerRadius: 24, padding: 20) {
                            VStack(spacing: 14) {
                                SecureField("请输入私密空间密码", text: $password)
                                    .padding(.horizontal, 14).frame(height: 50)
                                    .background(MoonlightTheme.insetBg(scheme), in: RoundedRectangle(cornerRadius: 16))
                                Button {
                                    Task { await unlockWithPassword() }
                                } label: {
                                    HStack {
                                        Spacer()
                                        if loading { MoonLoading("").foregroundStyle(.white) }
                                        else { Text("密码解锁").fontWeight(.semibold).foregroundStyle(.white) }
                                        Spacer()
                                    }
                                    .frame(height: 48)
                                    .background(MoonlightTheme.fabGradient, in: RoundedRectangle(cornerRadius: 16))
                                }
                                .disabled(password.isEmpty || loading || vaultStatus?.locked == true)

                                if BiometricAuth.checkAvailability().isAvailable && KeychainStore.shared.string(for: .vaultBiometricCredential) != nil {
                                    Button {
                                        Task { await unlockWithBiometric() }
                                    } label: {
                                        Label("使用 \(BiometricAuth.checkAvailability().label) 解锁", systemImage: "faceid")
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 44)
                                    }
                                    .buttonStyle(MoonAction())
                                }

                                Button("忘记密码？使用登录密码重置") {
                                    showResetSheet = true
                                }
                                .font(.caption)
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
            .moonHeader("私密空间", back: true)
            .moonPrompt("重置私密空间密码", isPresented: $showResetSheet) {
                SecureField("账号登录密码", text: $resetLoginPwd)
                SecureField("新的私密密码（至少 6 位）", text: $resetNewVaultPwd)
                Button("取消", role: .cancel) { resetLoginPwd = ""; resetNewVaultPwd = "" }
                Button("确认重置") {
                    let loginPwd = resetLoginPwd
                    let newPwd = resetNewVaultPwd
                    resetLoginPwd = ""; resetNewVaultPwd = ""
                    Task {
                        do {
                            vaultStatus = try await DriveAPI.resetVaultPassword(loginPassword: loginPwd, newPassword: newPwd)
                            ToastCenter.shared.show("私密密码已重置，请使用新密码解锁")
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                }
            }
            .task {
                unlocked = await TokenCoordinator.shared.hasActiveVaultToken()
                if !unlocked {
                    vaultStatus = try? await DriveAPI.vaultPasswordStatus()
                }
            }
        }
    }

    private var protectionQuestion: String {
        guard let space = pendingSpace else { return "" }
        if space.privateEnabled ?? space.isPrivate {
            return "关闭「\(space.name)」的私密保护？之后可从文件列表直接访问。已撤销的分享和记录不会恢复。"
        }
        return "将「\(space.name)」设为私密？原文件保留，现有分享将被撤销，收藏、快捷访问和最近记录将被清除。"
    }

    private func changeProtection(_ space: Space) async {
        defer { updatingSpace = false }
        let enabled = !(space.privateEnabled ?? space.isPrivate)
        do {
            try await DriveAPI.setSpacePrivate(space.id, enabled: enabled)
            overviewRequest = UUID()
            overview = nil
            await onPrivacyChange(space.id)
            await loadOverview()
            ToastCenter.shared.show(enabled ? "已开启私密保护" : "已恢复为普通空间")
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
            await loadOverview()
        }
    }

    private func loadOverview() async {
        guard unlocked else { return }
        let request = UUID()
        overviewRequest = request
        overviewError = nil
        do {
            let res = try await DriveAPI.privateOverview()
            guard overviewRequest == request, unlocked, !Task.isCancelled else { return }
            overview = res
        } catch let err as CloudlaneError {
            guard overviewRequest == request, unlocked, !Task.isCancelled else { return }
            overviewError = err.localizedDescription
            if case .privateSpaceLocked = err {
                await TokenCoordinator.shared.clearPrivateTokens()
                overview = nil
                unlocked = false
                ToastCenter.shared.show("私密会话已过期，请重新解锁", isError: true)
            } else {
                ToastCenter.shared.show(err.localizedDescription, isError: true)
            }
        } catch {
            guard overviewRequest == request, unlocked, !Task.isCancelled else { return }
            overviewError = error.localizedDescription
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func setupPassword() async {
        loading = true
        defer { loading = false }
        do {
            vaultStatus = try await DriveAPI.setupVaultPassword(password)
            _ = try await DriveAPI.unlockVault(password: password, idleMinutes: SessionManager.shared.vaultIdleMinutes)
            password = ""
            setupConfirm = ""
            unlocked = true

        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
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
            vaultStatus = try? await DriveAPI.vaultPasswordStatus()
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

// MARK: - Tab 4：1:1 复刻旧版 views/me/index.vue（个人资料卡 + 环形容量卡 + 分组菜单）

struct MeHubView: View {
    @Environment(\.colorScheme) private var scheme
    let defaultSpaceId: String
    let unreadCount: Int
    let onPrivacyChange: (String) async -> Void
    @State private var showLogoutConfirm = false

    var body: some View {
        let user = SessionManager.shared.currentUser
        let quotaPercent: Double = (user != nil && user!.quotaBytes > 0)
            ? min(1.0, Double(user!.usedBytes) / Double(user!.quotaBytes))
            : 0.0

        ZStack {
            MoonlightPageBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        Text("我的")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                        Spacer()
                        NavigationLink { QRScanLoginView() } label: {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 20))
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                .frame(width: 40, height: 40)
                        }
                    }
                    .padding(.top, 12)

                    // 用户资料卡片（点击进入个人资料编辑 + 显示真实头像）
                    NavigationLink { ProfileEditView() } label: {
                        MoonlightCard(cornerRadius: 24, padding: 18) {
                            HStack(spacing: 14) {
                                if let rawAvatar = user?.avatarUrl,
                                   let resolved = ServerConfigStore.shared.resolveAssetURL(rawAvatar) {
                                    AsyncImage(url: resolved) { phase in
                                        if let img = phase.image {
                                            img.resizable().scaledToFill()
                                        } else {
                                            Text(String((user?.displayName.isEmpty == false ? user!.displayName : "挽").prefix(1)))
                                                .font(.system(size: 20, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                                .background(MoonlightTheme.avatarGradient)
                                        }
                                    }
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                } else {
                                    Text(String((user?.displayName.isEmpty == false ? user!.displayName : "挽").prefix(1)))
                                        .font(.system(size: 20, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 56, height: 56)
                                        .background(MoonlightTheme.avatarGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(user?.displayName.isEmpty == false ? user!.displayName : "个人用户")
                                            .font(.system(size: 17, weight: .semibold))
                                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                                        if user?.admin == true {
                                            Text("管理员")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(MoonlightTheme.primary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 2)
                                                .background(MoonlightTheme.primary.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    Text("点击编辑昵称与头像")
                                        .font(.caption)
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    // 云端容量大卡片 + 72x72 环形进度（1:1 复刻 m-quota-card + m-quota-ring）
                    MoonlightCard(cornerRadius: 24, padding: 20) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("我的云端容量")
                                    .font(.caption)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                Text(user != nil ? CloudlaneFormatters.formatBytes(user!.usedBytes) : "—")
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                Text("总容量 \(user != nil ? CloudlaneFormatters.formatBytes(user!.quotaBytes) : "正在读取…")")
                                    .font(.caption)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                            Spacer()
                            ZStack {
                                Circle()
                                    .stroke(MoonlightTheme.mutedBg(scheme), lineWidth: 6)
                                Circle()
                                    .trim(from: 0, to: quotaPercent)
                                    .stroke(MoonlightTheme.primary, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Text("\(Int(quotaPercent * 100))%")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(MoonlightTheme.primary)
                            }
                            .frame(width: 72, height: 72)
                        }
                    }

                    // 文件与工具（1:1 复刻旧版顺序与图标色）
                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件与工具")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                            .padding(.horizontal, 4)
                        MoonlightCard(cornerRadius: 20, padding: 0) {
                            VStack(spacing: 0) {
                                NavigationLink { PhotosTimelineView() } label: {
                                    MoonlightMenuRow(title: "相册", icon: "photo.on.rectangle.angled", iconColor: .purple)
                                }
                                NavigationLink { PhotoBackupSettingsView() } label: {
                                    MoonlightMenuRow(title: "照片备份", icon: "icloud.and.arrow.up", iconColor: .teal)
                                }
                                NavigationLink { TransferCenterView() } label: {
                                    MoonlightMenuRow(
                                        title: "传输任务",
                                        icon: "arrow.up.arrow.down",
                                        iconColor: .blue,
                                        badge: TransferEngine.shared.activeCount > 0 ? "\(TransferEngine.shared.activeCount)" : nil
                                    )
                                }
                                NavigationLink { FileBrowserView(source: .favorites) } label: {
                                    MoonlightMenuRow(title: "我的收藏", icon: "star.fill", iconColor: .orange)
                                }
                                NavigationLink { MessagesInboxView() } label: {
                                    MoonlightMenuRow(
                                        title: "消息中心",
                                        icon: "bell.fill",
                                        iconColor: .indigo,
                                        badge: unreadCount > 0 ? "\(unreadCount)" : nil
                                    )
                                }
                                NavigationLink { PrivateVaultGateView(onPrivacyChange: onPrivacyChange) } label: {
                                    MoonlightMenuRow(title: "私密空间", icon: "lock.fill", iconColor: .indigo)
                                }
                                NavigationLink { FileBrowserView(source: .offline) } label: {
                                    MoonlightMenuRow(title: "离线文件", icon: "arrow.down.circle.fill", iconColor: .teal)
                                }
                                NavigationLink { DocumentScannerToolView() } label: {
                                    MoonlightMenuRow(title: "文档扫描", icon: "doc.viewfinder", iconColor: .orange)
                                }
                                NavigationLink { FileBrowserView(source: .trash(spaceId: defaultSpaceId)) } label: {
                                    MoonlightMenuRow(title: "回收站", icon: "trash", iconColor: .gray, showDivider: false)
                                }
                            }
                        }
                    }

                    // 常用设置
                    VStack(alignment: .leading, spacing: 10) {
                        Text("常用设置")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                            .padding(.horizontal, 4)
                        MoonlightCard(cornerRadius: 20, padding: 0) {
                            VStack(spacing: 0) {
                                NavigationLink { AppearanceSettingsView() } label: {
                                    MoonlightMenuRow(title: "主题与外观", icon: "paintpalette.fill", iconColor: .purple)
                                }
                                NavigationLink { SecuritySettingsView() } label: {
                                    MoonlightMenuRow(title: "账户与安全", icon: "faceid", iconColor: .blue)
                                }
                                NavigationLink { FilePreferencesView() } label: {
                                    MoonlightMenuRow(title: "文件偏好", icon: "slider.horizontal.3", iconColor: .indigo)
                                }
                                NavigationLink { NetworkSettingsView() } label: {
                                    MoonlightMenuRow(title: "网络与流量", icon: "wifi", iconColor: .green)
                                }
                                NavigationLink { CacheSettingsView() } label: {
                                    MoonlightMenuRow(title: "存储与缓存", icon: "internaldrive", iconColor: .cyan)
                                }
                                if user?.admin == true {
                                    NavigationLink { AdminOverviewView() } label: {
                                        MoonlightMenuRow(title: "系统概览", icon: "chart.bar", iconColor: .teal)
                                    }
                                }
                                NavigationLink { ServerConfigView(pushed: true) } label: {
                                    MoonlightMenuRow(title: "服务器配置", icon: "server.rack", iconColor: .purple)
                                }
                                Button { showLogoutConfirm = true } label: {
                                    MoonlightMenuRow(title: "退出登录", icon: "rectangle.portrait.and.arrow.right", iconColor: .red, showDivider: false)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .moonPrompt("确定要退出当前账号吗？", isPresented: $showLogoutConfirm) {
            Button("退出登录", role: .destructive) { Task { await AuthAPI.logout() } }
            Button("取消", role: .cancel) {}
        }
    }
}
