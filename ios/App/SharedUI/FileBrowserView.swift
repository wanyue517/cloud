import CloudlaneKit
import Observation
import PhotosUI
import SwiftUI

/// 数据源枚举：驱动唯一 FileBrowserView 复用于 8 大场景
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
        case .recent: return "最近浏览"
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

@MainActor
@Observable
final class FileBrowserViewModel {
    let source: FileListSource
    var nodes: [DriveNode] = []
    var isLoading = false
    var isLoadingMore = false
    var hasMore = false
    var errorMessage: String?
    var searchText = ""
    var sortBy: FileSortOption = .updatedAt
    var sortDesc = true
    var isGrid = false
    private var currentPage = 1

    init(source: FileListSource) {
        self.source = source
        if case .search(let q) = source {
            self.searchText = q
        }
    }

    func reload() async {
        currentPage = 1
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        await fetch(page: 1, append: false)
    }

    func loadMoreIfNeeded(currentItem: DriveNode) async {
        guard hasMore, !isLoadingMore, nodes.last?.id == currentItem.id else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        await fetch(page: currentPage + 1, append: true)
    }

    private func fetch(page: Int, append: Bool) async {
        do {
            let fetched: [DriveNode]
            var more = false
            switch source {
            case .directory(let spaceId, let parentId, _):
                let res = try await DriveAPI.nodes(
                    spaceId: spaceId,
                    parentId: parentId,
                    page: page,
                    pageSize: 60,
                    sort: sortBy.rawValue,
                    order: sortDesc ? "desc" : "asc",
                    query: searchText.isEmpty ? nil : searchText
                )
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

/// 唯一文件浏览器视图（列表/网格、分页、排序、搜索、上传、新建文件夹、统一操作菜单、预览路由）
struct FileBrowserView: View {
    @State private var vm: FileBrowserViewModel
    @State private var actions = NodeActionCoordinator()
    @State private var previewNode: DriveNode?
    @State private var openFolder: DriveNode?
    @State private var showCreateFolder = false
    @State private var newFolderName = ""
    @State private var showFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false

    init(source: FileListSource) {
        _vm = State(initialValue: FileBrowserViewModel(source: source))
    }

    var body: some View {
        Group {
            if vm.isLoading && vm.nodes.isEmpty {
                ProgressView("加载中...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = vm.errorMessage, vm.nodes.isEmpty {
                EmptyStateView(icon: "wifi.exclamationmark", title: "加载失败", subtitle: err, actionTitle: "重试") {
                    Task { await vm.reload() }
                }
            } else if vm.nodes.isEmpty {
                EmptyStateView(icon: "folder", title: "暂无文件", subtitle: emptySubtitle)
            } else if vm.isGrid {
                gridContent
            } else {
                listContent
            }
        }
        .navigationTitle(vm.source.title)
        .searchable(text: $vm.searchText, prompt: "搜索文件名或内容")
        .onSubmit(of: .search) { Task { await vm.reload() } }
        .refreshable { await vm.reload() }
        .toolbar { toolbarContent }
        .navigationDestination(item: $openFolder) { folder in
            FileBrowserView(source: .directory(spaceId: folder.spaceId, parentId: folder.id, title: folder.name))
        }
        .sheet(item: $previewNode) { node in
            UnifiedPreviewSheet(node: node, onMutated: { Task { await vm.reload() } })
        }
        .nodeActionSheets(coordinator: actions)
        .alert("新建文件夹", isPresented: $showCreateFolder) {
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

    private var emptySubtitle: String {
        switch vm.source {
        case .search: return "输入关键词支持文件名与全文检索"
        case .offline: return "在任意文件菜单中选择「离线保存」即可断网访问"
        case .trash: return "回收站空空如也"
        default: return "点击右上角 + 上传文件或新建文件夹"
        }
    }

    private var listContent: some View {
        List {
            ForEach(vm.nodes) { node in
                Button { handleTap(node) } label: {
                    HStack(spacing: 12) {
                        NodeThumbnailView(node: node, size: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                if node.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                Text(node.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            HStack(spacing: 6) {
                                if !node.isFolder {
                                    Text(CloudlaneFormatters.formatBytes(node.size))
                                }
                                Text(CloudlaneFormatters.formatDate(node.updatedAt))
                                if node.favorite {
                                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Menu { nodeMenu(for: node) } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(.secondary)
                                .padding(8)
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { nodeMenu(for: node) }
                .swipeActions(edge: .trailing) {
                    if vm.source.isTrash {
                        Button("彻底删除", role: .destructive) { Task { await actions.purge(node) } }
                        Button("恢复") { Task { await actions.restore(node) } }.tint(.green)
                    } else {
                        Button("删除", role: .destructive) { Task { await actions.trash(node) } }
                        Button(node.favorite ? "取消收藏" : "收藏") { Task { await actions.toggleFavorite(node) } }.tint(.orange)
                    }
                }
                .onAppear { Task { await vm.loadMoreIfNeeded(currentItem: node) } }
            }
            if vm.isLoadingMore {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .listStyle(.plain)
    }

    private var gridContent: some View {
        let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]
        return ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(vm.nodes) { node in
                    Button { handleTap(node) } label: {
                        VStack(spacing: 6) {
                            NodeThumbnailView(node: node, size: 78)
                            Text(node.name)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { nodeMenu(for: node) }
                    .onAppear { Task { await vm.loadMoreIfNeeded(currentItem: node) } }
                }
            }
            .padding()
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("排序", selection: $vm.sortBy) {
                    ForEach(FileSortOption.allCases, id: \.self) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .onChange(of: vm.sortBy) { _, _ in Task { await vm.reload() } }
                Button(vm.sortDesc ? "切换升序" : "切换降序") {
                    vm.sortDesc.toggle()
                    Task { await vm.reload() }
                }
                Divider()
                Button {
                    vm.isGrid.toggle()
                } label: {
                    Label(vm.isGrid ? "列表视图" : "网格视图", systemImage: vm.isGrid ? "list.bullet" : "square.grid.2x2")
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
            }

            if vm.source.writableTarget != nil {
                Menu {
                    Button { showFileImporter = true } label: { Label("上传文件", systemImage: "doc.badge.plus") }
                    Button { showPhotoPicker = true } label: { Label("上传照片与视频", systemImage: "photo.on.rectangle.angled") }
                    Divider()
                    Button { showCreateFolder = true } label: { Label("新建文件夹", systemImage: "folder.badge.plus") }
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
    }

    @ViewBuilder
    private func nodeMenu(for node: DriveNode) -> some View {
        if vm.source.isTrash {
            Button { Task { await actions.restore(node) } } label: { Label("恢复", systemImage: "arrow.uturn.backward") }
            Button(role: .destructive) { Task { await actions.purge(node) } } label: { Label("彻底删除", systemImage: "trash") }
        } else {
            if !node.isFolder {
                Button { previewNode = node } label: { Label("预览", systemImage: "eye") }
                Button { actions.downloadOffline(node) } label: { Label("离线保存", systemImage: "arrow.down.circle") }
            }
            Button { actions.sharingNode = node } label: { Label("公开分享", systemImage: "link") }
            Button { Task { await actions.toggleFavorite(node) } } label: { Label(node.favorite ? "取消收藏" : "收藏", systemImage: node.favorite ? "star.slash" : "star") }
            Button { Task { await actions.togglePin(node) } } label: { Label(node.pinned ? "取消置顶" : "置顶", systemImage: "pin") }
            Divider()
            Button { actions.beginRename(node) } label: { Label("重命名", systemImage: "pencil") }
            Button { actions.beginMove(node) } label: { Label("移动到...", systemImage: "folder") }
            Button { actions.beginCopy(node) } label: { Label("复制到...", systemImage: "doc.on.doc") }
            if !node.isFolder {
                Button { actions.versionsNode = node } label: { Label("历史版本", systemImage: "clock.arrow.circlepath") }
            }
            Button { actions.detailNode = node } label: { Label("详情", systemImage: "info.circle") }
            Divider()
            Button(role: .destructive) { Task { await actions.trash(node) } } label: { Label("移入回收站", systemImage: "trash") }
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
