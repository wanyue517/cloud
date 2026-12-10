import CloudlaneKit
import SwiftUI

/// 统一传输任务中心（上传/下载全部由 TransferEngine 驱动）
struct TransferCenterView: View {
    @State private var filter: TransferKind? = nil

    private var filteredTasks: [TransferTaskItem] {
        let all = TransferEngine.shared.tasks
        guard let filter else { return all }
        return all.filter { $0.kind == filter }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("类型", selection: $filter) {
                Text("全部").tag(TransferKind?.none)
                Text("上传").tag(TransferKind?.some(.upload))
                Text("下载").tag(TransferKind?.some(.download))
            }
            .pickerStyle(.segmented)
            .padding()

            if filteredTasks.isEmpty {
                EmptyStateView(icon: "arrow.up.arrow.down.circle", title: "暂无传输任务", subtitle: "上传文件、离线下载或相册备份任务会在这里实时展示")
            } else {
                List(filteredTasks) { task in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: task.kind == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                                .foregroundStyle(task.kind == .upload ? .blue : .green)
                            Text(task.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            controlButtons(for: task)
                        }
                        if [.hashing, .transferring, .finalizing, .paused].contains(task.status) {
                            ProgressView(value: task.progress)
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
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("传输中心")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清理已完成") {
                    TransferEngine.shared.clearFinished()
                }
            }
        }
    }

    @ViewBuilder
    private func controlButtons(for task: TransferTaskItem) -> some View {
        switch task.status {
        case .queued, .hashing, .transferring:
            Button { TransferEngine.shared.pause(taskId: task.id) } label: {
                Image(systemName: "pause.circle")
            }
            .buttonStyle(.borderless)
        case .paused, .failed:
            Button { TransferEngine.shared.resume(taskId: task.id) } label: {
                Image(systemName: "play.circle")
            }
            .buttonStyle(.borderless)
        default:
            EmptyView()
        }
        if task.status != .completed && task.status != .cancelled {
            Button(role: .destructive) { TransferEngine.shared.cancel(taskId: task.id) } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
        }
    }
}
