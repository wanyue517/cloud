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

    private var grouped: [(String, [MediaTimelineItem])] {
        let dict = Dictionary(grouping: items, by: \.dateGroup)
        return dict.keys.sorted(by: >).map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            if loading && items.isEmpty {
                ProgressView("加载中…")
            } else if items.isEmpty {
                EmptyStateView(icon: "photo.on.rectangle", title: "云端相册为空", subtitle: "开启照片备份或上传照片即可按时间线浏览")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14, pinnedViews: [.sectionHeaders]) {
                        ForEach(grouped, id: \.0) { groupTitle, groupItems in
                            Section {
                                let cols = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]
                                LazyVGrid(columns: cols, spacing: 4) {
                                    ForEach(groupItems) { item in
                                        Button {
                                            previewNode = item.toDriveNode()
                                        } label: {
                                            ZStack(alignment: .bottomTrailing) {
                                                NodeGridSquareThumb(node: item.toDriveNode())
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
                            HStack { Spacer(); ProgressView(); Spacer() }.padding()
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
            }
        }
        .navigationTitle("云端相册")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    sortBy = (sortBy == "TAKEN") ? "UPLOADED" : "TAKEN"
                    UserDefaults.standard.set(sortBy, forKey: "cloudlane.photos.sortBy")
                    Task { await reload() }
                } label: {
                    Text(sortBy == "TAKEN" ? "按拍摄" : "按上传")
                        .font(.caption.weight(.medium))
                }

                Menu {
                    Picker("筛选", selection: $filter) {
                        Text("全部").tag("ALL")
                        Text("照片").tag("IMAGE")
                        Text("视频").tag("VIDEO")
                    }
                    .onChange(of: filter) { _, _ in Task { await reload() } }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }
        .sheet(item: $previewNode) { node in
            UnifiedPreviewSheet(node: node, siblings: items.map { $0.toDriveNode() })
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
}
