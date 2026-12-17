import CloudlaneKit
import SwiftUI

/// 唯一目录选择器（移动、复制、分享转存、相册备份目标目录、文档扫描保存目录全部复用）
struct FolderPickerSheet: View {
    let title: String
    let confirmLabel: String
    var backupOnly = false
    let onConfirm: (_ spaceId: String, _ parentId: String, _ folderName: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var spaces: [Space] = []
    @State private var selectedSpace: Space?
    @State private var breadcrumbs: [(id: String, name: String)] = [("0", "根目录")]
    @State private var folders: [DriveNode] = []
    @State private var loading = false
    @State private var generation = 0
    @State private var errorMessage: String?

    private var currentParentId: String { breadcrumbs.last?.id ?? "0" }
    private var currentFolderName: String {
        if breadcrumbs.count <= 1 {
            return selectedSpace?.name ?? "根目录"
        }
        return breadcrumbs.last?.name ?? "目录"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !spaces.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(spaces) { space in
                                Button {
                                    selectedSpace = space
                                    breadcrumbs = [("0", space.name)]
                                    Task { await loadFolders() }
                                } label: {
                                    Text(space.name)
                                        .font(.subheadline.weight(selectedSpace?.id == space.id ? .semibold : .regular))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(
                                            selectedSpace?.id == space.id ? Color.accentColor.opacity(0.16) : Color(.secondarySystemBackground),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    }
                }

                // 面包屑导航
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button(crumb.name) {
                                breadcrumbs = Array(breadcrumbs.prefix(idx + 1))
                                Task { await loadFolders() }
                            }
                            .font(.caption.weight(idx == breadcrumbs.count - 1 ? .semibold : .regular))
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                }

                Divider()

                if loading {
                    MoonLoading("加载目录中...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FileRefreshScroll(refresh: { await loadFolders(silent: true) }) {
                        if let errorMessage {
                            EmptyStateView(icon: "exclamationmark.triangle", title: "加载失败", subtitle: errorMessage, actionTitle: "重试") {
                                Task { await loadFolders() }
                            }
                        } else if folders.isEmpty {
                            EmptyStateView(icon: "folder", title: "当前目录无子文件夹", subtitle: "可直接选择当前位置")
                        } else {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(folders) { folder in
                                    Button {
                                        breadcrumbs.append((folder.id, folder.name))
                                        Task { await loadFolders() }
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: "folder.fill")
                                                .foregroundStyle(.blue)
                                            Text(folder.name)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                        }.moonRow()
                                    }
                                }
                            }.padding(16).buttonStyle(.plain)
                        }
                    }

                }
            }
            .moonHeader(title, back: false, leading: {
                Button("取消") { dismiss() }
            }, trailing: {
                Button(confirmLabel) {
                    guard let spaceId = selectedSpace?.id else { return }
                    onConfirm(spaceId, currentParentId, currentFolderName)
                    dismiss()
                }
                .disabled(selectedSpace == nil || loading || errorMessage != nil)
            })
            .task {
                await bootstrap()
            }
        }
    }

    private func bootstrap() async {
        loading = true
        defer { loading = false }
        do {
            let list = try await DriveAPI.spaces().filter { !$0.isPrivate }
            spaces = backupOnly ? list.filter {
                ["OWNER", "MANAGER", "EDITOR"].contains($0.myRole ?? "")
            } : list
            if spaces.isEmpty { errorMessage = "暂无可用空间" }
            if let first = spaces.first {
                selectedSpace = first
                breadcrumbs = [("0", first.name)]
                await loadFolders()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadFolders(silent: Bool = false) async {
        guard let spaceId = selectedSpace?.id else { await bootstrap(); return }
        generation += 1
        let current = generation, parent = currentParentId
        loading = !silent
        errorMessage = nil
        defer { if generation == current { loading = false } }
        do {
            var pageNo = 1
            var result: [DriveNode] = []
            repeat {
                let page = try await DriveAPI.nodes(spaceId: spaceId, parentId: parent, page: pageNo,
                                                    pageSize: 200, sort: "name", order: "asc")
                guard generation == current, selectedSpace?.id == spaceId, parent == currentParentId else { return }
                result.append(contentsOf: page.items.filter(\.isFolder))
                if !page.hasMore || page.items.isEmpty { break }
                guard page.page == pageNo else { throw CloudlaneError.networkError("目录分页异常") }
                pageNo += 1
            } while !Task.isCancelled
            try Task.checkCancellation()
            folders = result
        } catch {
            if current == generation { errorMessage = error.localizedDescription }
        }
    }
}
