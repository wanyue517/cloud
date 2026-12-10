import CloudlaneKit
import SwiftUI

/// 云端相册时间线（复用 NodeThumbnailView + UnifiedPreviewSheet，零重复逻辑）
struct PhotosTimelineView: View {
    @State private var items: [MediaTimelineItem] = []
    @State private var filter: String = "ALL"
    @State private var loading = false
    @State private var previewNode: DriveNode?

    private var grouped: [(String, [MediaTimelineItem])] {
        let dict = Dictionary(grouping: items, by: \.dateGroup)
        return dict.keys.sorted(by: >).map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        Group {
            if loading && items.isEmpty {
                ProgressView("加载云端相册...")
            } else if items.isEmpty {
                EmptyStateView(icon: "photo.on.rectangle", title: "云端相册为空", subtitle: "开启相册自动备份或上传照片即可按时间线浏览")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                        ForEach(grouped, id: \.0) { groupTitle, groupItems in
                            Section {
                                let cols = [GridItem(.adaptive(minimum: 105), spacing: 4)]
                                LazyVGrid(columns: cols, spacing: 4) {
                                    ForEach(groupItems) { item in
                                        Button {
                                            previewNode = item.toDriveNode()
                                        } label: {
                                            ZStack(alignment: .bottomTrailing) {
                                                NodeThumbnailView(node: item.toDriveNode(), size: 112)
                                                if item.mediaType == "VIDEO", let dur = item.durationSeconds {
                                                    Text(CloudlaneFormatters.formatDuration(dur))
                                                        .font(.caption2.bold())
                                                        .foregroundStyle(.white)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 2)
                                                        .background(.black.opacity(0.6), in: Capsule())
                                                        .padding(4)
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            } header: {
                                Text(groupTitle.isEmpty ? "未知日期" : groupTitle)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .navigationTitle("云端相册")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Picker("筛选", selection: $filter) {
                    Text("全部").tag("ALL")
                    Text("照片").tag("IMAGE")
                    Text("视频").tag("VIDEO")
                }
                .onChange(of: filter) { _, _ in Task { await load() } }
            }
        }
        .sheet(item: $previewNode) { node in
            UnifiedPreviewSheet(node: node)
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        if let res = try? await DriveAPI.mediaTimeline(mediaType: filter, page: 1, pageSize: 120) {
            items = res.items
        }
    }
}
