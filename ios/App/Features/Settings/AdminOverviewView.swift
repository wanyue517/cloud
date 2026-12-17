import CloudlaneKit
import SwiftUI

struct AdminOverviewView: View {
    private struct Stats: Decodable {
        let users, spaces, files, bytes: Int64
    }
    @State private var stats: Stats?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if SessionManager.shared.currentUser?.admin == true {
                if let error {
                    VStack(spacing: 18) {
                        Text(error)
                        Button("重新加载") { Task { await load() } }.buttonStyle(MoonPrimaryButton())
                    }.padding()
                } else if let stats {
                    MoonSettingsGroup("云盘用量") {
                        LabeledContent("注册用户", value: stats.users.formatted())
                        Divider()
                        LabeledContent("空间总数", value: stats.spaces.formatted())
                        Divider()
                        LabeledContent("文件总数", value: stats.files.formatted())
                        Divider()
                        LabeledContent("总存储用量", value: ByteCountFormatter.string(fromByteCount: stats.bytes, countStyle: .file))
                    }.padding(16)
                } else { MoonLoading("").padding() }
            } else { Text("暂无访问权限") }
        }
        .background(MoonlightPageBackground())
        .moonHeader("系统概览")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard SessionManager.shared.currentUser?.admin == true else { return }
        error = nil
        do { stats = try await APIClient.shared.get("/v1/admin/stats") }
        catch { self.error = error.localizedDescription }
    }
}
