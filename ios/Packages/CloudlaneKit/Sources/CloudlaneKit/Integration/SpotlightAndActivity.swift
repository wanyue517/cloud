import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Spotlight Global Search Indexer

/// 系统 Spotlight 全局搜索索引器（将离线/收藏/最近文件写入 iOS 桌面下拉搜索）
public enum SpotlightIndexer {
    public static let domainIdentifier = "com.wanyue.cloudlane.nodes"

    public static func index(nodes: [DriveNode]) {
        let items = nodes.prefix(200).map { node -> CSSearchableItem in
            let attrs = CSSearchableItemAttributeSet(contentType: UTType(filenameExtension: node.fileExtension) ?? .data)
            attrs.title = node.name
            attrs.contentDescription = "\(node.spaceName ?? "挽月云盘") · \(CloudlaneFormatters.formatBytes(node.size))"
            attrs.keywords = [node.name, node.fileExtension, node.spaceName ?? "挽月云盘"]
            return CSSearchableItem(
                uniqueIdentifier: "cloudlane://node/\(node.spaceId)/\(node.id)",
                domainIdentifier: domainIdentifier,
                attributeSet: attrs
            )
        }
        CSSearchableIndex.default().indexSearchableItems(items)
    }

    public static func clearAll() {
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier])
    }
}

// MARK: - Live Activity (Dynamic Island & Lock Screen)

#if canImport(ActivityKit)
@available(iOS 16.2, *)
public struct TransferActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var title: String
        public var activeCount: Int
        public var progress: Double
        public var detail: String

        public init(title: String, activeCount: Int, progress: Double, detail: String) {
            self.title = title
            self.activeCount = activeCount
            self.progress = progress
            self.detail = detail
        }
    }

    public var sessionTag: String

    public init(sessionTag: String = "cloudlane-transfer") {
        self.sessionTag = sessionTag
    }
}
#endif

/// 灵动岛与锁屏实时活动管理器（未启用 Widget Extension 时静默降级，不报错）
@MainActor
public final class TransferLiveActivityManager {
    public static let shared = TransferLiveActivityManager()
    private init() {}

    public func update(title: String, activeCount: Int, progress: Double, detail: String) {
        #if canImport(ActivityKit) && CLOUDLANE_EXTENSIONS_ENABLED
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = TransferActivityAttributes.ContentState(
            title: title,
            activeCount: activeCount,
            progress: progress,
            detail: detail
        )
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
        if let existing = Activity<TransferActivityAttributes>.activities.first {
            Task { await existing.update(content) }
        } else {
            _ = try? Activity.request(attributes: TransferActivityAttributes(), content: content, pushType: nil)
        }
        #endif
    }

    public func endAll() {
        #if canImport(ActivityKit) && CLOUDLANE_EXTENSIONS_ENABLED
        for activity in Activity<TransferActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        #endif
    }
}
