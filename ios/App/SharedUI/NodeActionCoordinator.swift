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
    var folderShareNode: DriveNode?
    var replacingNode: DriveNode?
    var versionsNode: DriveNode?
    var detailNode: DriveNode?
    var confirmingTrashNode: DriveNode?
    var confirmingPurgeNode: DriveNode?

    var onMutated: (() -> Void)?

    func beginRename(_ node: DriveNode) {
        renamingNode = node
        renameText = node.name
    }

    func commitRename(_ node: DriveNode) async {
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

    func toggleHidden(_ node: DriveNode) async {
        do {
            try await DriveAPI.setHidden(spaceId: node.spaceId, nodeId: node.id, enabled: !node.hidden)
            ToastCenter.shared.show(node.hidden ? "已取消隐藏" : "已设为隐藏")
            onMutated?()
        } catch {
            ToastCenter.shared.show(error.localizedDescription, isError: true)
        }
    }

    func replaceFile(_ node: DriveNode, with url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            _ = try await DriveAPI.replaceFile(node, fileData: data, filename: url.lastPathComponent)
            ToastCenter.shared.show("文件已替换并保留历史版本")
            onMutated?()
        } catch {
            ToastCenter.shared.show("替换失败：\(error.localizedDescription)", isError: true)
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
            .moonPrompt("重命名", isPresented: Binding(
                get: { coordinator.renamingNode != nil },
                set: { if !$0 { coordinator.renamingNode = nil } }
            )) {
                TextField("新名称", text: $coordinator.renameText)
                Button("取消", role: .cancel) { coordinator.renamingNode = nil }
                Button("确定") { if let node = coordinator.renamingNode { Task { await coordinator.commitRename(node) } } }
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
            .sheet(item: $coordinator.folderShareNode) { node in
                FolderShareMemberSheet(node: node)
            }
            .sheet(item: $coordinator.versionsNode) { node in
                FileVersionsSheet(node: node, onRestored: { coordinator.onMutated?() })
            }
            .sheet(item: $coordinator.detailNode) { node in
                NodeDetailSheet(node: node)
            }
            .fileImporter(
                isPresented: Binding(
                    get: { coordinator.replacingNode != nil },
                    set: { if !$0 { coordinator.replacingNode = nil } }
                ),
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                guard let target = coordinator.replacingNode else { return }
                coordinator.replacingNode = nil
                if case .success(let urls) = result, let url = urls.first {
                    Task { await coordinator.replaceFile(target, with: url) }
                }
            }
            .moonPrompt("确定移入回收站？", isPresented: Binding(
                get: { coordinator.confirmingTrashNode != nil },
                set: { if !$0 { coordinator.confirmingTrashNode = nil } }
            )) {
                Button("移入回收站", role: .destructive) {
                    if let node = coordinator.confirmingTrashNode {
                        coordinator.confirmingTrashNode = nil
                        Task { await coordinator.trash(node) }
                    }
                }
                Button("取消", role: .cancel) { coordinator.confirmingTrashNode = nil }
            }
            .moonPrompt("彻底删除后无法恢复，确定删除？", isPresented: Binding(
                get: { coordinator.confirmingPurgeNode != nil },
                set: { if !$0 { coordinator.confirmingPurgeNode = nil } }
            )) {
                Button("彻底删除", role: .destructive) {
                    if let node = coordinator.confirmingPurgeNode {
                        coordinator.confirmingPurgeNode = nil
                        Task { await coordinator.purge(node) }
                    }
                }
                Button("取消", role: .cancel) { coordinator.confirmingPurgeNode = nil }
            }
    }
}

struct FolderShareMemberSheet: View {
    let node: DriveNode
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var permission = "VIEWER"
    @State private var loading = false

    var body: some View {
        NavigationStack {
            MoonPage {
                MoonSettingsGroup("共享文件夹 · \(node.name)") {
                    TextField("对方邮箱或用户名", text: $target)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    MoonChoice(title: "权限", selection: $permission, choices: [("VIEWER", "仅查看"), ("EDITOR", "可编辑")])
                }
                Button {
                    Task {
                        loading = true
                        defer { loading = false }
                        do {
                            _ = try await ShareAPI.shareFolder(spaceId: node.spaceId, nodeId: node.id, target: target.trimmingCharacters(in: .whitespacesAndNewlines), permission: permission)
                            ToastCenter.shared.show("已发送共享")
                            dismiss()
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                } label: {
                    if loading { MoonLoading("") } else { Text("确认共享").fontWeight(.semibold) }
                }.buttonStyle(MoonPrimaryButton())
                .disabled(loading || target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("共享给成员", back: false)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium])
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
            MoonPage {
                if let created {
                    MoonSettingsGroup("分享链接已创建") {
                        let fullURL = ServerConfigStore.shared.resolveAssetURL(created.urlPath)?.absoluteString ?? created.urlPath
                        Text(fullURL)
                            .font(.footnote)
                            .textSelection(.enabled)
                        Button("复制链接") {
                            UIPasteboard.general.string = fullURL
                            ToastCenter.shared.show("链接已复制到剪贴板")
                        }.buttonStyle(MoonAction())
                        ShareLink(item: fullURL) {
                            Label("系统分享给好友", systemImage: "square.and.arrow.up")
                        }.buttonStyle(MoonAction())
                    }
                } else {
                    MoonSettingsGroup("分享设置 · \(node.name)") {
                        TextField("提取码（留空为公开访问）", text: $password)
                        MoonChoice(title: "有效期", selection: $expireDays, choices: [(1, "1 天"), (7, "7 天"), (30, "30 天"), (0, "永久有效")])
                        Toggle("允许下载", isOn: $allowDownload)
                    }
                    MoonSettingsGroup("") {
                        Button {
                            Task { await create() }
                        } label: {
                            HStack {
                                Spacer()
                                if loading { MoonLoading("") } else { Text("生成分享链接").fontWeight(.semibold) }
                                Spacer()
                            }
                        }.buttonStyle(MoonPrimaryButton())
                        .disabled(loading)
                    }
                }
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("创建公开分享", back: false)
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
                    MoonLoading("加载历史版本...")
                } else if versions.isEmpty {
                    EmptyStateView(icon: "clock.arrow.circlepath", title: "暂无历史版本", subtitle: "修改或替换文件后会自动保留历史版本")
                } else {
                    MoonRows {
                        ForEach(versions) { v in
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
                                    .buttonStyle(MoonAction())
                                    .controlSize(.small)
                                }
                            }.moonRow()
                        }
                    }
                }
            }
            .toggleStyle(MoonSwitch())
            .moonHeader("历史版本", back: false)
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
            MoonPage {
                MoonSettingsGroup("") {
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
                MoonSettingsGroup("元数据") {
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
            .toggleStyle(MoonSwitch())
            .moonHeader("文件详情", back: false)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}
