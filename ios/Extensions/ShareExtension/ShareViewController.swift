import CloudlaneKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 全局分享扩展（微信/Safari/相册一键保存到挽月云盘，复用 CloudlaneKit.TransferEngine）
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let root = ShareExtensionRootView(extensionContext: extensionContext) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ShareExtensionRootView: View {
    let extensionContext: NSExtensionContext?
    let onClose: () -> Void

    @State private var spaces: [Space] = []
    @State private var selectedSpaceId: String = ""
    @State private var status = "准备就绪"
    @State private var uploading = false

    var body: some View {
        NavigationStack {
            Form {
                Section("目标空间") {
                    if spaces.isEmpty {
                        Text("加载空间中或请先在主 App 登录").foregroundStyle(.secondary)
                    } else {
                        Picker("保存到", selection: $selectedSpaceId) {
                            ForEach(spaces) { s in Text(s.name).tag(s.id) }
                        }
                    }
                }
                Section("状态") {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        Task { await uploadAttachments() }
                    } label: {
                        HStack {
                            Spacer()
                            if uploading { ProgressView() } else { Text("保存到挽月云盘").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(uploading || selectedSpaceId.isEmpty)
                }
            }
            .navigationTitle("存到挽月云盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onClose) }
            }
            .task {
                if let list = try? await DriveAPI.spaces() {
                    spaces = list
                    selectedSpaceId = list.first?.id ?? ""
                }
            }
        }
    }

    private func uploadAttachments() async {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        uploading = true
        defer { uploading = false }

        var count = 0
        for item in items {
            for provider in item.attachments ?? [] {
                if let url = await loadFileURL(from: provider) {
                    status = "正在上传 \(url.lastPathComponent)..."
                    _ = try? await TransferEngine.shared.uploadAndAwait(
                        fileURL: url,
                        spaceId: selectedSpaceId,
                        parentId: "0",
                        displayName: url.lastPathComponent
                    )
                    count += 1
                }
            }
        }
        status = count > 0 ? "已成功上传 \(count) 个文件" : "未检测到可上传文件"
        if count > 0 {
            try? await Task.sleep(nanoseconds: 600_000_000)
            onClose()
        }
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)_\(url.lastPathComponent)")
                try? FileManager.default.copyItem(at: url, to: copy)
                continuation.resume(returning: copy)
            }
        }
    }
}
