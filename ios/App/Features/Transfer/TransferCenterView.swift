import CloudlaneKit
import SwiftUI

/// B2-5：传输任务中心（本机队列 + 云端上传会话记录 + 全部暂停/重试/清理）
struct TransferCenterView: View {
    @Environment(\.dismiss) private var dismiss
    var presentedAsSheet = false
    enum Tab: String, CaseIterable {
        case local = "本机传输"
        case server = "云端记录"
    }

    @State private var tab: Tab = .local
    @State private var serverUploads: [UploadSession] = []
    @State private var loadingServer = false

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            VStack(spacing: 0) {
                MoonlightSegmentedControl(
                    items: Tab.allCases.map { ($0, $0.rawValue) },
                    selection: $tab
                )
                .padding(.horizontal, 20)
                .padding(.vertical, 10)

                if tab == .local {
                    localList
                } else {
                    serverList
                }
            }
        }
        .moonHeader("传输任务", back: !presentedAsSheet, leading: {
            if presentedAsSheet { Button("关闭") { dismiss() } }
        }, trailing: {
            if tab == .local {
                MoonMenu {
                    Button("全部暂停") { TransferEngine.shared.pauseAll() }
                    Button("全部重试") { TransferEngine.shared.retryAllFailedOrPaused() }
                    Divider()
                    Button("清理已完成") { TransferEngine.shared.clearFinished() }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44).accessibilityLabel("传输操作")
                }
            } else {
                Button { Task { await loadServerUploads() } } label: {
                    Image(systemName: "arrow.clockwise").accessibilityLabel("刷新")
                }
            }
        })
        .onChange(of: tab) { _, next in
            if next == .server { Task { await loadServerUploads() } }
        }
    }

    @ViewBuilder
    private var localList: some View {
        let tasks = TransferEngine.shared.tasks
        if tasks.isEmpty {
            EmptyStateView(icon: "arrow.up.arrow.down.circle", title: "暂无传输任务", subtitle: "上传文件、离线下载或照片备份任务会在这里实时展示")
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(tasks) { task in
                        MoonlightCard(cornerRadius: 18, padding: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: task.kind == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                        .foregroundStyle(task.kind == .upload ? .blue : .green)
                                    Text(task.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if [.hashing, .transferring, .finalizing, .paused].contains(task.status) {
                                        MoonProgressRing(value: task.progress, size: 22)
                                    }
                                    HStack(spacing: 0) { controlButtons(for: task) }
                                }
                                HStack {
                                    Text(task.errorMessage ?? task.statusDetail)
                                        .font(.caption)
                                        .foregroundStyle(task.status == .failed ? .red : .secondary)
                                    Spacer()
                                    Text("\(CloudlaneFormatters.formatBytes(task.transferredBytes)) / \(CloudlaneFormatters.formatBytes(task.totalBytes))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
    }

    @ViewBuilder
    private var serverList: some View {
        if loadingServer && serverUploads.isEmpty {
            MoonLoading("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if serverUploads.isEmpty {
            EmptyStateView(icon: "icloud", title: "暂无云端上传记录", subtitle: "服务端未完成或最近完成的上传会话会显示在这里")
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(serverUploads) { session in
                        MoonlightCard(cornerRadius: 18, padding: 14) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(session.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                    Text("状态：\(session.status) · \(CloudlaneFormatters.formatBytes(session.size ?? session.sizeBytes ?? 0))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if session.status != "COMPLETED" {
                                    Button("取消", role: .destructive) {
                                        Task {
                                            do {
                                                try await DriveAPI.cancelUploadSession(uploadId: session.id)
                                                await loadServerUploads()
                                            } catch {
                                                ToastCenter.shared.show(error.localizedDescription, isError: true)
                                            }
                                        }
                                    }
                                    .buttonStyle(MoonAction())
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .refreshable { await loadServerUploads() }
        }
    }

    @ViewBuilder
    private func controlButtons(for task: TransferTaskItem) -> some View {
        switch task.status {
        case .queued, .hashing, .transferring:
            Button { TransferEngine.shared.pause(taskId: task.id) } label: { Image(systemName: "pause.circle").frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("暂停传输")
                .buttonStyle(.borderless)
        case .paused, .failed:
            Button { TransferEngine.shared.resume(taskId: task.id) } label: { Image(systemName: "play.circle").frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("继续传输")
                .buttonStyle(.borderless)
        default:
            EmptyView()
        }
        if task.status != .completed && task.status != .cancelled {
            Button(role: .destructive) { TransferEngine.shared.cancel(taskId: task.id) } label: { Image(systemName: "xmark.circle").frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("取消传输")
                .buttonStyle(.borderless)
        }
    }

    private func loadServerUploads() async {
        loadingServer = true
        defer { loadingServer = false }
        serverUploads = (try? await DriveAPI.listUploads()) ?? []
    }
}
