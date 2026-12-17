import CloudlaneKit
import Observation
import PhotosUI
import SwiftUI

/// 数据源枚举：驱动唯一 FileBrowserView 复用于 7 大场景
enum FileListSource: Hashable {
    case directory(spaceId: String, parentId: String, title: String)
    case favorites
    case recent
    case trash(spaceId: String)
    case privateVault
    case offline
    case search(query: String)

    var title: String {
        switch self {
        case .directory(_, _, let title): return title
        case .favorites: return "我的收藏"
        case .recent: return "继续浏览"
        case .trash: return "回收站"
        case .privateVault: return "私密空间"
        case .offline: return "离线文件"
        case .search: return "全局搜索"
        }
    }

    var isTrash: Bool {
        if case .trash = self { return true }
        return false
    }

    var writableTarget: (spaceId: String, parentId: String)? {
        if case .directory(let spaceId, let parentId, _) = self {
            return (spaceId, parentId)
        }
        return nil
    }
}

enum FileSortOption: String, CaseIterable {
    case updatedAt = "updatedAt"
    case name = "name"
    case size = "size"

    var label: String {
        switch self {
        case .updatedAt: return "按时间"
        case .name: return "按名称"
        case .size: return "按大小"
        }
    }
}

struct CategoryPillItem: Identifiable, Hashable {
    let id: String
    let label: String
    let count: Int
}

@MainActor
@Observable
final class FileBrowserViewModel {
    let source: FileListSource
    var nodes: [DriveNode] = []
    var ancestors: [DriveNode] = []
    var stats: DirectoryStats?
    var activeCategory: String = "ALL"
    var showHidden: Bool = false
    var isLoading = false
    var isLoadingMore = false
    var hasMore = false
    var errorMessage: String?
    var searchText = ""
    var sortBy: FileSortOption = FileSortOption(rawValue: UserDefaults.standard.string(forKey: "cloudlane.files.sortBy") ?? "") ?? .updatedAt {
        didSet { UserDefaults.standard.set(sortBy.rawValue, forKey: "cloudlane.files.sortBy") }
    }
    var sortDesc = UserDefaults.standard.object(forKey: "cloudlane.files.sortDesc") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sortDesc, forKey: "cloudlane.files.sortDesc") }
    }
    var isGrid = UserDefaults.standard.bool(forKey: "cloudlane.files.isGrid") {
        didSet { UserDefaults.standard.set(isGrid, forKey: "cloudlane.files.isGrid") }
    }
    var isSelecting = false
    var selectedIds: Set<String> = []
    private var currentPage = 1

    init(source: FileListSource) {
        self.source = source
        if case .search(let q) = source {
            self.searchText = q
        }
    }

    var categoryPills: [CategoryPillItem] {
        guard let stats else { return [CategoryPillItem(id: "ALL", label: "全部", count: nodes.count)] }
        let total = stats.folders + stats.files
        var pills = [CategoryPillItem(id: "ALL", label: "全部", count: total)]
        let mapping: [(String, String)] = [
            ("IMAGE", "图片"), ("VIDEO", "视频"), ("DOCUMENT", "文档"),
            ("AUDIO", "音频"), ("ARCHIVE", "压缩包")
        ]
        for (key, label) in mapping {
            if let c = stats.categories[key], c > 0 {
                pills.append(CategoryPillItem(id: key, label: label, count: c))
            }
        }
        return pills
    }

    func reload(isRefresh: Bool = false) async {
        currentPage = 1
        if !isRefresh {
            isLoading = true
        }
        errorMessage = nil
        defer { isLoading = false }

        // 先并行/异步刷新分类统计与面包屑，不阻塞主列表下拉刷新完成
        if case .directory(let spaceId, let parentId, _) = source {
            Task {
                if let s = try? await DriveAPI.directoryStats(spaceId: spaceId, parentId: parentId, hidden: self.showHidden) {
                    self.stats = s
                }
                if parentId == "0" {
                    self.ancestors = []
                } else if let anc = try? await DriveAPI.ancestors(spaceId: spaceId, nodeId: parentId) {
                    self.ancestors = anc
                }
            }
        }
        await fetch(page: 1, append: false)
    }

    func loadMoreIfNeeded(currentItem: DriveNode) async {
        guard hasMore, !isLoadingMore, nodes.last?.id == currentItem.id else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        await fetch(page: currentPage + 1, append: true)
    }

    func toggleSelection(_ id: String) {
        if selectedIds.contains(id) { selectedIds.remove(id) } else { selectedIds.insert(id) }
    }

    func toggleSelectAll() {
        if selectedIds.count == nodes.count {
            selectedIds.removeAll()
        } else {
            selectedIds = Set(nodes.map(\.id))
        }
    }

    func exitSelection() {
        isSelecting = false
        selectedIds.removeAll()
    }

    private func fetch(page: Int, append: Bool) async {
        do {
            let fetched: [DriveNode]
            var more = false
            switch source {
            case .directory(let spaceId, let parentId, _):
                let res: NodePage
                if !searchText.isEmpty {
                    res = try await DriveAPI.nodes(
                        spaceId: spaceId, parentId: parentId, page: page, pageSize: 60,
                        sort: sortBy.rawValue, order: sortDesc ? "desc" : "asc",
                        hidden: showHidden, query: searchText
                    )
                } else {
                    res = try await DriveAPI.nodes(
                        spaceId: spaceId, parentId: parentId, category: activeCategory,
                        page: page, pageSize: 60, sort: sortBy.rawValue, order: sortDesc ? "desc" : "asc",
                        hidden: showHidden
                    )
                }
                fetched = res.items
                more = res.hasMore
            case .favorites:
                let res = try await DriveAPI.allFavorites(page: page, pageSize: 60, query: searchText.isEmpty ? nil : searchText)
                fetched = res.items
                more = res.hasMore
                SpotlightIndexer.index(nodes: fetched)
            case .recent:
                let list = try await DriveAPI.recentAccess()
                fetched = list.map { $0.toDriveNode() }
            case .trash(let spaceId):
                let res = try await DriveAPI.nodes(spaceId: spaceId, page: page, pageSize: 60, trashed: true)
                fetched = res.items
                more = res.hasMore
            case .privateVault:
                let overview = try await DriveAPI.privateOverview()
                fetched = overview.items
            case .offline:
                let records = OfflineCacheStore.shared.listOfflineRecords()
                fetched = records.map { $0.toDriveNode() }
                SpotlightIndexer.index(nodes: fetched)
            case .search:
                let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if q.isEmpty {
                    fetched = []
                } else {
                    let res = try await DriveAPI.search(query: q, page: page, pageSize: 40)
                    fetched = res.items.map { $0.toDriveNode() }
                    more = res.hasMore
                }
            }

            currentPage = page
            hasMore = more
            if append {
                let existingIds = Set(nodes.map(\.id))
                nodes.append(contentsOf: fetched.filter { !existingIds.contains($0.id) })
            } else {
                nodes = fetched
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 1:1 复刻旧版月光轻拟态的文件工作台（支持嵌入文件 Tab 完整顶栏 / 二级页自动复用）
struct FileBrowserView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var vm: FileBrowserViewModel
    @State private var actions = NodeActionCoordinator()
    @State private var previewNode: DriveNode?
    @State private var openFolder: DriveNode?
    @State private var showCreateSheet = false
    @State private var showCreateFolder = false
    @State private var newFolderName = ""
    @State private var showFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showBatchPicker = false
    @State private var batchMode = "MOVE"
    @State private var showBatchDeleteConfirm = false
    @State private var showEmptyTrashConfirm = false
    @State private var showUnlockHiddenAlert = false
    @State private var unlockHiddenPassword = ""

    /// 当作为文件 Tab 根视图使用时传入空间列表与切换回调
    var embeddedSpaceTitle: String? = nil
    var onOpenSpaceSwitcher: (() -> Void)? = nil
    var onOpenSearch: (() -> Void)? = nil

    init(
        source: FileListSource,
        embeddedSpaceTitle: String? = nil,
        onOpenSpaceSwitcher: (() -> Void)? = nil,
        onOpenSearch: (() -> Void)? = nil
    ) {
        _vm = State(initialValue: FileBrowserViewModel(source: source))
        self.embeddedSpaceTitle = embeddedSpaceTitle
        self.onOpenSpaceSwitcher = onOpenSpaceSwitcher
        self.onOpenSearch = onOpenSearch
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            MoonlightPageBackground()

            VStack(spacing: 0) {
                if embeddedSpaceTitle == nil && !vm.isSelecting {
                    switch vm.source {
                    case .directory, .favorites, .search:
                        MoonFileSearch(text: $vm.searchText, focusOnOpen: vm.source.isGlobalSearch) {
                            Task { await vm.reload() }
                        }
                    default:
                        EmptyView()
                    }
                }
                if embeddedSpaceTitle != nil {
                    filesRootHeader
                } else if case .directory = vm.source {
                    directoryControlsHeader
                }

                if vm.isLoading && vm.nodes.isEmpty {
                    MoonLoading("加载中…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = vm.errorMessage, vm.nodes.isEmpty {
                    EmptyStateView(icon: "wifi.exclamationmark", title: "加载失败", subtitle: err, actionTitle: "重试") {
                        Task { await vm.reload() }
                    }
                } else if vm.nodes.isEmpty {
                    EmptyStateView(
                        icon: "folder",
                        title: vm.activeCategory == "ALL" ? "当前目录为空" : "该分类下暂无文件",
                        subtitle: emptySubtitle,
                        actionTitle: vm.source.writableTarget != nil && vm.activeCategory == "ALL" ? "上传文件" : nil,
                        action: vm.source.writableTarget != nil ? { showCreateSheet = true } : nil
                    )
                } else if vm.isGrid {
                    gridContent
                } else {
                    listContent
                }

                if vm.isSelecting {
                    batchActionBar
                }
            }

            // 右下角旧版同款蓝色渐变悬浮 + FAB
            if vm.source.writableTarget != nil && !vm.isSelecting {
                Button {
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(MoonlightTheme.fabGradient, in: Circle())
                        .shadow(color: MoonlightTheme.primary.opacity(0.35), radius: 12, y: 6)
                }
                .padding(.trailing, 20)
                .padding(.bottom, 20)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .moonHeader(embeddedSpaceTitle == nil ? (vm.isSelecting ? "已选 \(vm.selectedIds.count) 项" : vm.source.title) : "", back: embeddedSpaceTitle == nil && !vm.isSelecting, leading: {
            if vm.isSelecting { Button("取消") { vm.exitSelection() } }
        }, trailing: {
            if vm.isSelecting {
                Button(vm.selectedIds.count == vm.nodes.count ? "取消全选" : "全选") {
                    vm.toggleSelectAll()
                }
            } else if !vm.nodes.isEmpty {
                if vm.source.isTrash {
                    Button("清空回收站", role: .destructive) { showEmptyTrashConfirm = true }
                } else {
                    Button { vm.isSelecting = true } label: {
                        Image(systemName: "checklist")
                    }.accessibilityLabel("多选")
                }
            }
        })
        .moonPrompt("确定清空回收站？所有项目将无法恢复。", isPresented: $showEmptyTrashConfirm) {
            Button("清空回收站", role: .destructive) {
                if case .trash(let spaceId) = vm.source {
                    Task {
                        do {
                            try await DriveAPI.emptyTrash(spaceId: spaceId)
                            ToastCenter.shared.show("已清空回收站")
                            await vm.reload()
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .moonPrompt("确定将选中的 \(vm.selectedIds.count) 项移入回收站？", isPresented: $showBatchDeleteConfirm) {
            Button("移入回收站", role: .destructive) { Task { await executeBatchDelete() } }
            Button("取消", role: .cancel) {}
        }
        .moonPrompt("解锁隐藏项", isPresented: $showUnlockHiddenAlert) {
            SecureField("请输入私密空间密码", text: $unlockHiddenPassword)
            Button("取消", role: .cancel) { unlockHiddenPassword = "" }
            Button("解锁") {
                let pwd = unlockHiddenPassword
                unlockHiddenPassword = ""
                Task {
                    do {
                        _ = try await DriveAPI.unlockVault(password: pwd, idleMinutes: SessionManager.shared.vaultIdleMinutes)
                        vm.showHidden = true
                        await vm.reload()
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
                }
            }
        }

        .navigationDestination(item: $openFolder) { folder in
            FileBrowserView(source: .directory(spaceId: folder.spaceId, parentId: folder.id, title: folder.name))
        }
        .fullScreenCover(item: $previewNode) { node in
            let mediaSiblings = vm.nodes.filter { !$0.isFolder }
            UnifiedPreviewSheet(node: node, siblings: mediaSiblings, onMutated: { Task { await vm.reload() } })
        }
        .sheet(isPresented: $showCreateSheet) {
            ScrollView { createActionSheet.moonMeasureSheet() }
                .scrollBounceBehavior(.basedOnSize)
                .moonFitSheet()
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBatchPicker) {
            FolderPickerSheet(
                title: batchMode == "MOVE" ? "批量移动到..." : "批量复制到...",
                confirmLabel: batchMode == "MOVE" ? "移到这里" : "复制到这里"
            ) { targetSpaceId, targetParentId, _ in
                Task { await executeBatchTransfer(targetSpaceId: targetSpaceId, targetParentId: targetParentId) }
            }
        }
        .nodeActionSheets(coordinator: actions)
        .moonPrompt("新建文件夹", isPresented: $showCreateFolder) {
            TextField("文件夹名称", text: $newFolderName)
            Button("取消", role: .cancel) { newFolderName = "" }
            Button("创建") { Task { await createFolder() } }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            handleImportedFiles(result)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItems, maxSelectionCount: 20)
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await handleSelectedPhotos(items) }
        }
        .task {
            actions.onMutated = { Task { await vm.reload() } }
            await vm.reload()
        }
    }

    // MARK: - 1:1 复刻文件 Tab 顶部栏（空间切换 / 多选 / 分类胶囊 / 排序隐藏视图条）

    private var filesRootHeader: some View {
        VStack(spacing: 0) {
            if vm.isSelecting {
                HStack {
                    Button("取消") { vm.exitSelection() }
                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                    Spacer()
                    Text("已选 \(vm.selectedIds.count) 项")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(vm.selectedIds.count == vm.nodes.count ? "取消全选" : "全选") {
                        vm.toggleSelectAll()
                    }
                    .foregroundStyle(MoonlightTheme.primary)
                }
                .padding(.horizontal, 20)
                .frame(height: 60)
            } else {
                HStack {
                    Button {
                        onOpenSpaceSwitcher?()
                    } label: {
                        HStack(spacing: 6) {
                            Text(embeddedSpaceTitle ?? "文件")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    HStack(spacing: 4) {
                        if !vm.nodes.isEmpty {
                            Button { vm.isSelecting = true } label: {
                                Image(systemName: "checklist")
                                    .frame(width: 40, height: 40)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                        }
                        if let onOpenSearch {
                            Button(action: onOpenSearch) {
                                Image(systemName: "magnifyingglass")
                                    .frame(width: 40, height: 40)
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 4)
            }

            directoryControlsHeader
        }
    }

    private var directoryControlsHeader: some View {
        VStack(spacing: 4) {
            // 面包屑路径条
            if !vm.ancestors.isEmpty || embeddedSpaceTitle != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Text(embeddedSpaceTitle ?? vm.source.title)
                            .font(.caption.weight(vm.ancestors.isEmpty ? .semibold : .regular))
                            .foregroundStyle(vm.ancestors.isEmpty ? MoonlightTheme.foreground(scheme) : MoonlightTheme.mutedForeground(scheme))
                        ForEach(vm.ancestors) { anc in
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10))
                                .foregroundStyle(MoonlightTheme.mutedForeground(scheme).opacity(0.6))
                            Text(anc.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                        }
                    }
                    .padding(.horizontal, 20)
                    .frame(height: 28)
                }
            }

            // 分类统计胶囊条（1:1 复刻 file-category-strip）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(vm.categoryPills) { pill in
                        let active = vm.activeCategory == pill.id
                        Button {
                            vm.activeCategory = pill.id
                            Task { await vm.reload() }
                        } label: {
                            Text("\(pill.label) \(pill.count)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(active ? MoonlightTheme.primary : MoonlightTheme.mutedForeground(scheme))
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(
                                    active ? MoonlightTheme.primary.opacity(0.1) : MoonlightTheme.insetBg(scheme),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(active ? MoonlightTheme.primary.opacity(0.35) : MoonlightTheme.cardBorder(scheme), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    if let folders = vm.stats?.folders, folders > 0 {
                        Text("文件夹 \(folders)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(MoonlightTheme.cardBorder(scheme), lineWidth: 1)
                            )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }

            // 排序 / 隐藏项 / 视图切换条（1:1 复刻 m-files-toolbar）
            HStack(spacing: 10) {
                MoonMenu {
                    ForEach(FileSortOption.allCases, id: \.self) { option in
                        Button(option.label) {
                            vm.sortBy = option
                            Task { await vm.reload() }
                        }
                    }
                    Button(vm.sortDesc ? "改为升序" : "改为降序") {
                        vm.sortDesc.toggle()
                        Task { await vm.reload() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text("\(vm.sortBy.label)\(vm.sortDesc ? "↓" : "↑")")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                    .padding(.horizontal, 8)
                    .frame(height: 34)
                }

                Button {
                    if vm.showHidden {
                        vm.showHidden = false
                        Task { await vm.reload() }
                    } else {
                        Task {
                            if await TokenCoordinator.shared.hasActiveVaultToken() {
                                vm.showHidden = true
                                await vm.reload()
                            } else if KeychainStore.shared.string(for: .vaultBiometricCredential) != nil {
                                do {
                                    _ = try await DriveAPI.unlockVaultBiometric(idleMinutes: SessionManager.shared.vaultIdleMinutes)
                                    vm.showHidden = true
                                    await vm.reload()
                                } catch {
                                    showUnlockHiddenAlert = true
                                }
                            } else {
                                showUnlockHiddenAlert = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: vm.showHidden ? "eye" : "eye.slash")
                        Text(vm.showHidden ? "含隐藏项" : "隐藏项")
                    }
                    .font(.system(size: 13, weight: vm.showHidden ? .semibold : .regular))
                    .foregroundStyle(vm.showHidden ? MoonlightTheme.primary : MoonlightTheme.mutedForeground(scheme))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(vm.showHidden ? MoonlightTheme.primary.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    vm.isGrid.toggle()
                } label: {
                    Image(systemName: vm.isGrid ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 18))
                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 4)
        }
    }

    // MARK: - 列表视图（76pt 月光圆角 20 卡片）

    private var listContent: some View {
        FileRefreshScroll(refresh: performSafeRefresh) {
            LazyVStack(spacing: 10) {
                ForEach(vm.nodes) { node in
                    let selected = vm.selectedIds.contains(node.id)
                    Button {
                        if vm.isSelecting {
                            vm.toggleSelection(node.id)
                        } else {
                            handleTap(node)
                        }
                    } label: {
                        MoonlightCard(cornerRadius: 20, padding: 14) {
                            HStack(spacing: 12) {
                                if vm.isSelecting {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected ? MoonlightTheme.primary : MoonlightTheme.mutedForeground(scheme))
                                }
                                NodeThumbnailView(node: node, size: 46)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        if node.pinned {
                                            Image(systemName: "pin.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        }
                                        Text(node.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                                            .lineLimit(1)
                                    }
                                    HStack(spacing: 6) {
                                        if !node.isFolder {
                                            Text(CloudlaneFormatters.formatBytes(node.size))
                                        }
                                        Text(CloudlaneFormatters.formatDate(node.updatedAt))
                                        if node.favorite {
                                            Image(systemName: "star.fill").foregroundStyle(.orange)
                                        }
                                    }
                                    .font(.system(size: 13))
                                    .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                }
                                Spacer()
                                if !vm.isSelecting {
                                    MoonMenu { nodeMenu(for: node) } label: {
                                        Image(systemName: "ellipsis")
                                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                            .frame(width: 36, height: 36)
                                    }
                                }
                            }
                            .frame(minHeight: 48)
                        }
                    }
                    .buttonStyle(.plain)
                    .moonHold { nodeMenu(for: node) }
                    .onAppear { Task { await vm.loadMoreIfNeeded(currentItem: node) } }
                }

                if vm.isLoadingMore {
                    MoonLoading("").frame(maxWidth: .infinity).padding()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }

    }

    // MARK: - 网格视图（高占比 3 列正方形大图 + 一行省略文件名）

    private var gridContent: some View {
        let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        return FileRefreshScroll(refresh: performSafeRefresh) {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(vm.nodes) { node in
                    let selected = vm.selectedIds.contains(node.id)
                    Button {
                        if vm.isSelecting { vm.toggleSelection(node.id) } else { handleTap(node) }
                    } label: {
                        VStack(spacing: 5) {
                            ZStack(alignment: .topLeading) {
                                NodeGridSquareThumb(node: node)
                                if vm.isSelecting {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? MoonlightTheme.primary : .white)
                                        .padding(6)
                                }
                            }
                            Text(node.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(MoonlightTheme.foreground(scheme))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                    .buttonStyle(.plain)
                    .moonHold { nodeMenu(for: node) }
                    .onAppear { Task { await vm.loadMoreIfNeeded(currentItem: node) } }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }

    }

    private func performSafeRefresh() async {
        await vm.reload(isRefresh: true)
    }

    // MARK: - 新建/上传底部面板（1:1 复刻 CreateActionSheet）

    private var createActionSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("上传或新建")
                .font(.headline)
                .foregroundStyle(MoonlightTheme.foreground(scheme))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                createActionCard(title: "上传文件", icon: "doc.badge.plus", color: .blue) {
                    showCreateSheet = false
                    showFileImporter = true
                }
                createActionCard(title: "相册与视频", icon: "photo.on.rectangle.angled", color: .green) {
                    showCreateSheet = false
                    showPhotoPicker = true
                }
                createActionCard(title: "新建文件夹", icon: "folder.badge.plus", color: .orange) {
                    showCreateSheet = false
                    showCreateFolder = true
                }
            }

        }
        .padding(20)
    }

    private func createActionCard(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MoonlightCard(cornerRadius: 20, padding: 16) {
                VStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(color)
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - 多选批量操作条

    private var batchActionBar: some View {
        HStack(spacing: 16) {
            Button {
                batchMode = "MOVE"
                showBatchPicker = true
            } label: {
                Label("移动", systemImage: "folder")
            }
            .disabled(vm.selectedIds.isEmpty)

            Button {
                batchMode = "COPY"
                showBatchPicker = true
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
            .disabled(vm.selectedIds.isEmpty)

            Button {
                Task { await executeBatchZip() }
            } label: {
                Label("打包", systemImage: "doc.zipper")
            }
            .disabled(vm.selectedIds.isEmpty)

            Spacer()

            Button(role: .destructive) {
                showBatchDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(vm.selectedIds.isEmpty)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
    }

    private var emptySubtitle: String {
        switch vm.source {
        case .search: return "输入关键词支持文件名与全文检索"
        case .offline: return "在任意文件菜单中选择「离线保存」即可断网访问"
        case .trash: return "回收站空空如也"
        default: return "点击右下角 + 快速新建文件夹或上传文件"
        }
    }

    @ViewBuilder
    private func nodeMenu(for node: DriveNode) -> some View {
        if vm.source.isTrash {
            Button { Task { await actions.restore(node) } } label: { Label("恢复", systemImage: "arrow.uturn.backward") }
            Button(role: .destructive) { actions.confirmingPurgeNode = node } label: { Label("彻底删除", systemImage: "trash") }
        } else {
            if !node.isFolder {
                Button { previewNode = node } label: { Label("预览", systemImage: "eye") }
                Button { actions.downloadOffline(node) } label: { Label("离线保存", systemImage: "arrow.down.circle") }
            }
            Button { actions.sharingNode = node } label: { Label("公开分享", systemImage: "link") }
            if node.isFolder {
                Button { actions.folderShareNode = node } label: { Label("共享给成员", systemImage: "person.badge.plus") }
            }
            Button { Task { await actions.toggleFavorite(node) } } label: { Label(node.favorite ? "取消收藏" : "收藏", systemImage: node.favorite ? "star.slash" : "star") }
            Button { Task { await actions.togglePin(node) } } label: { Label(node.pinned ? "取消置顶" : "置顶到首页", systemImage: "pin") }
            Button { Task { await actions.toggleHidden(node) } } label: { Label(node.hidden ? "取消隐藏" : "设为隐藏", systemImage: node.hidden ? "eye" : "eye.slash") }
            Divider()
            Button { actions.beginRename(node) } label: { Label("重命名", systemImage: "pencil") }
            Button { actions.beginMove(node) } label: { Label("移动到...", systemImage: "folder") }
            Button { actions.beginCopy(node) } label: { Label("复制到...", systemImage: "doc.on.doc") }
            if !node.isFolder {
                Button { actions.replacingNode = node } label: { Label("替换文件", systemImage: "arrow.triangle.2.circlepath") }
                Button { actions.versionsNode = node } label: { Label("历史版本", systemImage: "clock.arrow.circlepath") }
            }
            Button { actions.detailNode = node } label: { Label("详情", systemImage: "info.circle") }
            Divider()
            Button(role: .destructive) { actions.confirmingTrashNode = node } label: { Label("移入回收站", systemImage: "trash") }
        }
    }

    private func handleTap(_ node: DriveNode) {
        if node.isFolder {
            openFolder = node
        } else {
            Task { await DriveAPI.recordAccess(spaceId: node.spaceId, nodeId: node.id) }
            previewNode = node
        }
    }

    private func createFolder() async {
        guard let target = vm.source.writableTarget else { return }
        let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await DriveAPI.createFolder(spaceId: target.spaceId, parentId: target.parentId, name: trimmed)
            ToastCenter.shared.show("文件夹「\(trimmed)」已创建")
            await vm.reload()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func executeBatchTransfer(targetSpaceId: String, targetParentId: String) async {
        guard let target = vm.source.writableTarget else { return }
        do {
            let res = try await DriveAPI.executeBatch(
                spaceId: target.spaceId,
                action: batchMode,
                nodeIds: Array(vm.selectedIds),
                targetSpaceId: targetSpaceId,
                targetParentId: targetParentId
            )
            ToastCenter.shared.show("已完成 \(res.successCount)/\(res.totalCount) 项")
            vm.exitSelection()
            await vm.reload()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func executeBatchDelete() async {
        guard let target = vm.source.writableTarget else { return }
        do {
            let res = try await DriveAPI.executeBatch(spaceId: target.spaceId, action: "DELETE", nodeIds: Array(vm.selectedIds))
            ToastCenter.shared.show("已移入回收站 \(res.successCount) 项")
            vm.exitSelection()
            await vm.reload()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func executeBatchZip() async {
        guard let target = vm.source.writableTarget else { return }
        do {
            let job = try await DriveAPI.createZipBatch(spaceId: target.spaceId, nodeIds: Array(vm.selectedIds))
            let temp = try await DriveAPI.downloadZipBatch(jobId: job.id)
            let dest = OfflineCacheStore.shared.offlineRootURL.appendingPathComponent("打包下载_\(Int(Date().timeIntervalSince1970)).zip")
            try OfflineCacheStore.shared.commitDownloadedFile(tempURL: temp, destinationURL: dest)
            ToastCenter.shared.show("已打包保存到离线文件")
            vm.exitSelection()
        } catch {
            ToastCenter.shared.show("打包下载失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        guard let target = vm.source.writableTarget else { return }
        switch result {
        case .success(let urls):
            for url in urls {
                let accessed = url.startAccessingSecurityScopedResource()
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)_\(url.lastPathComponent)")
                do {
                    try FileManager.default.copyItem(at: url, to: temp)
                    _ = TransferEngine.shared.enqueueUpload(fileURL: temp, spaceId: target.spaceId, parentId: target.parentId, displayName: url.lastPathComponent)
                } catch {
                    ToastCenter.shared.show("读取文件失败：\(error.localizedDescription)", isError: true)
                }
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            ToastCenter.shared.show("已加入 \(urls.count) 个上传任务")
        case .failure(let error):
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    private func handleSelectedPhotos(_ items: [PhotosPickerItem]) async {
        guard let target = vm.source.writableTarget else { return }
        var count = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let name = "IMG_\(Int(Date().timeIntervalSince1970))_\(count).\(ext)"
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                if (try? data.write(to: temp)) != nil {
                    _ = TransferEngine.shared.enqueueUpload(fileURL: temp, spaceId: target.spaceId, parentId: target.parentId, displayName: name)
                    count += 1
                }
            }
        }
        selectedPhotoItems = []
        if count > 0 { ToastCenter.shared.show("已加入 \(count) 个媒体上传任务") }
    }
}

private extension FileListSource {
    var isGlobalSearch: Bool {
        if case .search = self { return true }
        return false
    }
}

private struct MoonFileSearch: View {
    @Binding var text: String
    var focusOnOpen: Bool
    let onSubmit: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索文件、照片和文档", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    focused = false
                    onSubmit()
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    onSubmit()
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .padding(.leading, 14).frame(minHeight: 44)
        .background(MoonlightTheme.cardGradient(scheme), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.vertical, 6)
        .onAppear { if focusOnOpen && text.isEmpty { focused = true } }
    }
}

/// 列表与网格共享刷新指示器。只读取顶部下拉距离，不对滚动视图的位置做动画。
private struct FileRefreshScroll<Content: View>: View {
    let refresh: () async -> Void
    @ViewBuilder var content: () -> Content
    @State private var pull: CGFloat = 0
    @State private var refreshing = false
    @Namespace private var viewport
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            content()
                .background {
                    GeometryReader { proxy in
                        let y = proxy.frame(in: .named(viewport)).minY
                        Color.clear.preference(key: FilePullDistance.self, value: max(0, min(y, 80)))
                    }
                }
        }
        .coordinateSpace(name: viewport)
        .scrollBounceBehavior(.always, axes: .vertical)
        .onPreferenceChange(FilePullDistance.self) { pull = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { gesture in
            guard gesture.translation.height > 0, pull >= 64 else { return }
            startRefresh()
        })
        .overlay(alignment: .top) {
            ZStack {
                Circle().fill(MoonlightTheme.pageBase(scheme))
                if refreshing {
                    MoonLoading("").foregroundStyle(Color.accentColor)
                } else {
                    MoonProgressRing(value: min(pull / 64, 1), size: 18)
                }
            }
            .frame(width: 34, height: 34)
            .padding(.top, 8)
            .opacity(refreshing ? 1 : min(1, max(0, Double(pull - 8) / 30)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transaction { $0.animation = nil }
        }
        .accessibilityAction(named: Text("刷新")) { startRefresh() }
        .task(id: refreshing) {
            guard refreshing else { return }
            defer { refreshing = false }
            await refresh()
        }
    }

    private func startRefresh() {
        guard !refreshing else { return }
        refreshing = true
    }
}

private struct FilePullDistance: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
