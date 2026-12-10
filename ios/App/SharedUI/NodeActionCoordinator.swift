import CloudlaneKit
import Observation
import SwiftUI

/// 唯一节点操作协调器（重命名、移动/复制、删除+10秒撤销、收藏、置顶、分享链接、历史版本、离线保存、详情）
/// 所有文件列表与预览页共用，杜绝重复操作弹窗代码
@MainActor
@Observable
final class NodeActionCoordinator {
    var renamingNode: DriveNode?
    var renameText: String = ""

    var transferNode: DriveNode?
    var transferMode: String = "MOVE"

    var sharingNode: DriveNode?
    var versionsNode: DriveNode?
    var detailNode: DriveNode?

    var onMutated: (() -> Void)?

    func beginRename(_ node: DriveNode) {
        renamingNode = node
        renameText = node.name
    }

    func commitRename() async {
        guard let node = renamingNode else { return }
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != node.name else {
            renamingNode = nil
            return
        }
        do {
            _ = try await DriveAPI.renameNode(node, newName: trimmed)
            let receipt = try? await DriveAPI.issueUndo(
                spaceId: node.spaceId,
                actionType: "RENAME",
                summary: "重命名为「\(trimmed)」",
                nodeId: node.id,
                oldName: node.name
            )
            renamingNode = nil
            ToastCenter.shared.show("已重命名", undoTokenId: receipt?.tokenId)
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func beginMove(_ node: DriveNode) {
        transferMode = "MOVE"
        transferNode = node
    }

    func beginCopy(_ node: DriveNode) {
        transferMode = "COPY"
        transferNode = node
    }

    func commitTransfer(targetSpaceId: String, targetParentId: String) async {
        guard let node = transferNode else { return }
        let mode = transferMode
        transferNode = nil
        do {
            _ = try await DriveAPI.transferNode(node, targetSpaceId: targetSpaceId, targetParentId: targetParentId, mode: mode)
            var undoId: String?
            if mode == "MOVE" {
                let receipt = try? await DriveAPI.issueUndo(
                    spaceId: node.spaceId,
                    actionType: "MOVE",
                    summary: "已移动「\(node.name)」",
                    nodeId: node.id,
                    oldParentId: node.parentId
                )
                undoId = receipt?.tokenId
            }
            ToastCenter.shared.show(mode == "MOVE" ? "移动成功" : "复制成功", undoTokenId: undoId)
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func trash(_ node: DriveNode) async {
        do {
            try await DriveAPI.trashNode(node)
            let receipt = try? await DriveAPI.issueUndo(
                spaceId: node.spaceId,
                actionType: "TRASH",
                summary: "已移入回收站「\(node.name)」",
                nodeId: node.id
            )
            ToastCenter.shared.show("已移入回收站", undoTokenId: receipt?.tokenId)
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func restore(_ node: DriveNode) async {
        do {
            try await DriveAPI.restoreNode(node)
            ToastCenter.shared.show("已恢复「\(node.name)」")
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func purge(_ node: DriveNode) async {
        do {
            try await DriveAPI.purgeTrashNode(spaceId: node.spaceId, nodeId: node.id)
            ToastCenter.shared.show("已彻底删除")
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func toggleFavorite(_ node: DriveNode) async {
        do {
            try await DriveAPI.setFavorite(spaceId: node.spaceId, nodeId: node.id, enabled: !node.favorite)
            ToastCenter.shared.show(node.favorite ? "已取消收藏" : "已加入收藏")
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func togglePin(_ node: DriveNode) async {
        do {
            try await DriveAPI.setPin(spaceId: node.spaceId, nodeId: node.id, enabled: !node.pinned)
            ToastCenter.shared.show(node.pinned ? "已取消置顶" : "已置顶")
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func downloadOffline(_ node: DriveNode) {
        guard !node.isFolder else { return }
        _ = TransferEngine.shared.enqueueDownload(node: node, versionId: node.currentVersionId, saveOffline: true)
        SpotlightIndexer.index(nodes: [node])
        ToastCenter.shared.show("已加入离线下载队列")
    }
}

/// 挂载到任意页面即可获得全套节点弹窗（重命名/移动复制/公开分享/版本历史/详情）
struct NodeActionSheetsModifier: ViewModifier {
    @Bindable var coordinator: NodeActionCoordinator

    func body(content: Content) -> some View {
        content
            .alert("重命名", isPresented: Binding(
                get: { coordinator.renamingNode != nil },
                set: { if !$0 { coordinator.renamingNode = nil } }
            )) {
                TextField("新名称", text: $coordinator.renameText)
                Button("取消", role: .cancel) { coordinator.renamingNode = nil }
                Button("确定") { Task { await coordinator.commitRename() } }
            }
            .sheet(item: $coordinator.transferNode) { _ in
                FolderPickerSheet(
                    title: coordinator.transferMode == "MOVE" ? "移动到..." : "复制到...",
                    confirmLabel: coordinator.transferMode == "MOVE" ? "移到这里" : "复制到这里"
                ) { spaceId, parentId, _ in
                    Task { await coordinator.commitTransfer(targetSpaceId: spaceId, targetParentId: parentId) }
                }
            }
            .sheet(item: $coordinator.sharingNode) { node in
                CreateShareLinkSheet(node: node)
            }
            .sheet(item: $coordinator.versionsNode) { node in
                FileVersionsSheet(node: node, onRestored: { coordinator.onMutated?() })
            }
            .sheet(item: $coordinator.detailNode) { node in
                NodeDetailSheet(node: node)
            }
    }
}

extension View {
    func nodeActionSheets(coordinator: NodeActionCoordinator) -> some View {
        modifier(NodeActionSheetsModifier(coordinator: coordinator))
    }
}

// MARK: - Supporting Reusable Sheets

struct CreateShareLinkSheet: View {
    let node: DriveNode
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var expireDays = 7
    @State private var allowDownload = true
    @State private var created: CreatedShareLink?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            Form {
                if let created {
                    Section("分享链接已创建") {
                        let fullURL = ServerConfigStore.shared.resolveAssetURL(created.urlPath)?.absoluteString ?? created.urlPath
                        Text(fullURL)
                            .font(.footnote)
                            .textSelection(.enabled)
                        Button("复制链接") {
                            UIPasteboard.general.string = fullURL
                            ToastCenter.shared.show("链接已复制到剪贴板")
                        }
                        ShareLink(item: fullURL) {
                            Label("系统分享给好友", systemImage: "square.and.arrow.up")
                        }
                    }
                } else {
                    Section("分享设置 · \(node.name)") {
                        TextField("提取码（留空为公开访问）", text: $password)
                        Picker("有效期", selection: $expireDays) {
                            Text("1 天").tag(1)
                            Text("7 天").tag(7)
                            Text("30 天").tag(30)
                            Text("永久有效").tag(0)
                        }
                        Toggle("允许下载", isOn: $allowDownload)
                    }
                    Section {
                        Button {
                            Task { await create() }
                        } label: {
                            HStack {
                                Spacer()
                                if loading { ProgressView() } else { Text("生成分享链接").fontWeight(.semibold) }
                                Spacer()
                            }
                        }
                        .disabled(loading)
                    }
                }
            }
            .navigationTitle("创建公开分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }

    private func create() async {
        loading = true
        defer { loading = false }
        do {
            created = try await ShareAPI.createShareLink(
                spaceId: node.spaceId,
                nodeId: node.id,
                password: password.isEmpty ? nil : password,
                expireDays: expireDays == 0 ? nil : expireDays,
                allowDownload: allowDownload
            )
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }
}

struct FileVersionsSheet: View {
    let node: DriveNode
    let onRestored: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [FileVersion] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("加载历史版本...")
                } else if versions.isEmpty {
                    EmptyStateView(icon: "clock.arrow.circlepath", title: "暂无历史版本", subtitle: "修改或替换文件后会自动保留历史版本")
                } else {
                    List(versions) { v in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("版本 v\(v.versionNo)")
                                        .font(.headline)
                                    if v.current == true {
                                        Text("当前")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(.blue.opacity(0.15), in: Capsule())
                                            .foregroundStyle(.blue)
                                    }
                                }
                                Text("\(CloudlaneFormatters.formatBytes(v.size)) · \(CloudlaneFormatters.formatDate(v.createdAt))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if v.current != true {
                                Button("恢复") {
                                    Task {
                                        do {
                                            try await DriveAPI.restoreVersion(spaceId: node.spaceId, nodeId: node.id, versionId: v.id, revision: node.revision)
                                            ToastCenter.shared.show("已恢复至 v\(v.versionNo)")
                                            onRestored()
                                            dismiss()
                                        } catch {
                                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task {
                versions = (try? await DriveAPI.versions(spaceId: node.spaceId, nodeId: node.id)) ?? []
                loading = false
            }
        }
    }
}

struct NodeDetailSheet: View {
    let node: DriveNode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        NodeThumbnailView(node: node, size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(node.name).font(.headline)
                            Text(node.isFolder ? "文件夹" : CloudlaneFormatters.formatBytes(node.size))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("元数据") {
                    LabeledContent("类型", value: node.isFolder ? "文件夹" : node.mimeType)
                    LabeledContent("更新时间", value: CloudlaneFormatters.formatDate(node.updatedAt))
                    LabeledContent("修订版本", value: "r\(node.revision)")
                    if let spaceName = node.spaceName {
                        LabeledContent("所属空间", value: spaceName)
                    }
                    LabeledContent("收藏", value: node.favorite ? "是" : "否")
                    LabeledContent("置顶", value: node.pinned ? "是" : "否")
                }
            }
            .navigationTitle("文件详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}
