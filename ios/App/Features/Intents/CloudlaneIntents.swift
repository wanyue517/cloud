import AppIntents
import CloudlaneKit
import Foundation

/// 快捷指令 & Siri：立即触发相册增量备份
struct RunPhotoBackupIntent: AppIntent {
    static var title: LocalizedStringResource = "立即备份相册到挽月云盘"
    static var description = IntentDescription("扫描系统相册增量照片并后台上传到挽月云盘。")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let ok = await PhotoBackupEngine.shared.runBackupPass(maxBatch: 30)
        return .result(dialog: IntentDialog(stringLiteral: ok ? PhotoBackupEngine.shared.statusText : "备份未完成：\(PhotoBackupEngine.shared.statusText)"))
    }
}

/// 快捷指令 & Siri：搜索挽月云盘文件
struct SearchCloudlaneIntent: AppIntent {
    static var title: LocalizedStringResource = "搜索挽月云盘文件"
    static var description = IntentDescription("按文件名或全文检索挽月云盘中的文件。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "搜索关键词")
    var keyword: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let res = try await DriveAPI.search(query: keyword, page: 1, pageSize: 5)
        if res.items.isEmpty {
            return .result(dialog: "在挽月云盘中未找到与「\(keyword)」相关的文件。")
        }
        let names = res.items.prefix(3).map(\.name).joined(separator: "、")
        return .result(dialog: "共找到 \(res.total) 项，前几项包括：\(names)。")
    }
}

struct CloudlaneShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunPhotoBackupIntent(),
            phrases: [
                "用\(.applicationName)备份相册",
                "使用\(.applicationName)执行相册备份"
            ],
            shortTitle: "相册增量备份",
            systemImageName: "photo.badge.arrow.down"
        )
        AppShortcut(
            intent: SearchCloudlaneIntent(),
            phrases: [
                "在\(.applicationName)中搜索文件"
            ],
            shortTitle: "搜索云盘文件",
            systemImageName: "magnifyingglass"
        )
    }
}
