import CloudlaneKit
import SwiftUI

/// 云端相册时间线（B1-5：无限分页 + 按拍摄/上传时间切换 + 实况角标 + 满宽大图）
struct PhotosTimelineView: View {
    @State private var items: [MediaTimelineItem] = []
    @State private var filter: String = "ALL"
    @State private var sortBy: String = UserDefaults.standard.string(forKey: "cloudlane.photos.sortBy") ?? "TAKEN"
    @State private var page = 1
    @State private var total = 0
    @State private var hasMore = false
    @State private var loading = false
    @State private var loadingMore = false
    @State private var previewNode: DriveNode?
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    @State private var showBatchDeleteConfirm = false

    private var grouped: [(String, [MediaTimelineItem])] {
        let dict = Dictionary(grouping: items, by: \.dateGroup)
        return dict.keys.sorted(by: >).map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            if loading && items.isEmpty {
                MoonLoading("加载中…")
            } else if items.isEmpty {
                EmptyStateView(icon: "photo.on.rectangle", title: "云端相册为空", subtitle: "开启照片备份或上传照片即可按时间线浏览")
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                            ForEach(grouped, id: \.0) { groupTitle, groupItems in
                                Section {
                                    let cols = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]
                                    LazyVGrid(columns: cols, spacing: 4) {
                                        ForEach(groupItems) { item in
                                            let selected = selectedIds.contains(item.id)
                                            Button {
                                                if isSelecting {
                                                    if selected { selectedIds.remove(item.id) } else { selectedIds.insert(item.id) }
                                                } else {
                                                    previewNode = item.toDriveNode()
                                                }
                                            } label: {
                                                ZStack(alignment: .bottomTrailing) {
                                                    NodeGridSquareThumb(node: item.toDriveNode())
                                                    if isSelecting {
                                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                                            .font(.title3)
                                                            .foregroundStyle(selected ? MoonlightTheme.primary : .white)
                                                            .shadow(radius: 2)
                                                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                                            .padding(6)
                                                    }
                                                    if item.mediaType == "VIDEO", let dur = item.durationSeconds {
                                                        Text(CloudlaneFormatters.formatDuration(dur))
                                                            .font(.caption2.bold())
                                                            .foregroundStyle(.white)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 2)
                                                            .background(.black.opacity(0.6), in: Capsule())
                                                            .padding(5)
                                                    }
                                                }
                                            }
                                            .buttonStyle(.plain)
                                            .onAppear {
                                                if item.id == items.last?.id {
                                                    Task { await loadMore() }
                                                }
                                            }
                                        }
                                    }
                                } header: {
                                    HStack {
                                        Text(groupTitle.isEmpty ? "未知日期" : groupTitle)
                                            .font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text("\(groupItems.count) 项")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial)
                                }
                            }

                            if loadingMore {
                                HStack { Spacer(); MoonLoading(""); Spacer() }.padding()
                            } else if !hasMore && total > 0 {
                                Text("共 \(total) 项")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 24)
                    }
                    .refreshable { await reload() }

                    if isSelecting {
                        HStack {
                            Button(selectedIds.count == items.count ? "取消全选" : "全选") {
                                if selectedIds.count == items.count { selectedIds.removeAll() }
                                else { selectedIds = Set(items.map(\.id)) }
                            }
                            Spacer()
                            Button(role: .destructive) {
                                showBatchDeleteConfirm = true
                            } label: {
                                Label("删除 (\(selectedIds.count))", systemImage: "trash")
                            }
                            .disabled(selectedIds.isEmpty)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial)
                    }
                }
            }
        }
        .moonHeader(isSelecting ? "已选 \(selectedIds.count) 项" : "云端相册", back: true, trailing: {
            if !items.isEmpty {
                Button(isSelecting ? "完成" : "选择") {
                    isSelecting.toggle()
                    if !isSelecting { selectedIds.removeAll() }
                }
            }
            if !isSelecting {
                MoonMenu {
                    Button(sortBy == "TAKEN" ? "改按上传时间排序" : "改按拍摄时间排序") {
                        sortBy = sortBy == "TAKEN" ? "UPLOADED" : "TAKEN"
                        UserDefaults.standard.set(sortBy, forKey: "cloudlane.photos.sortBy")
                        Task { await reload() }
                    }
                    ForEach(["ALL", "IMAGE", "VIDEO"], id: \.self) { kind in
                        Button {
                            filter = kind
                            Task { await reload() }
                        } label: {
                            HStack {
                                Text(kind == "ALL" ? "全部" : (kind == "IMAGE" ? "照片" : "视频"))
                                if filter == kind { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").frame(width: 44)
                        .accessibilityLabel("排序与筛选")
                }
            }
        })
        .moonPrompt("确定将选中的 \(selectedIds.count) 项移入回收站？", isPresented: $showBatchDeleteConfirm) {
            Button("移入回收站", role: .destructive) { Task { await deleteSelected() } }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $previewNode) { node in
            UnifiedPreviewSheet(node: node, siblings: grouped.flatMap { $0.1 }.map { $0.toDriveNode() })
        }
        .task { await reload() }
    }

    private func reload() async {
        page = 1
        loading = true
        defer { loading = false }
        if let res = try? await DriveAPI.mediaTimeline(mediaType: filter, sortBy: sortBy, page: 1, pageSize: 60) {
            items = res.items
            total = res.total
            hasMore = res.hasMore
        }
    }

    private func loadMore() async {
        guard hasMore, !loadingMore else { return }
        loadingMore = true
        defer { loadingMore = false }
        let next = page + 1
        if let res = try? await DriveAPI.mediaTimeline(mediaType: filter, sortBy: sortBy, page: next, pageSize: 60) {
            let existing = Set(items.map(\.id))
            items.append(contentsOf: res.items.filter { !existing.contains($0.id) })
            page = next
            total = res.total
            hasMore = res.hasMore
        }
    }

    private func deleteSelected() async {
        let groupedBySpace = Dictionary(grouping: items.filter { selectedIds.contains($0.id) }, by: \.spaceId)
        let requested = selectedIds.count
        var moved = 0
        for (spaceId, spaceItems) in groupedBySpace {
            do {
                let result = try await DriveAPI.executeBatch(spaceId: spaceId, action: "DELETE", nodeIds: spaceItems.map(\.id))
                moved += result.successCount
            } catch {
                continue
            }
        }
        guard moved > 0 else {
            ToastCenter.shared.show("移入回收站失败，请重试", isError: true)
            return
        }
        ToastCenter.shared.show("已移入回收站 \(moved)/\(requested) 项", isError: moved != requested)
        selectedIds.removeAll()
        isSelecting = false
        await reload()
    }
}
