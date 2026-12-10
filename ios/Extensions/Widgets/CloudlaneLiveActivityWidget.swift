import ActivityKit
import CloudlaneKit
import SwiftUI
import WidgetKit

/// 灵动岛 & 锁屏实时传输进度小组件（共享 CloudlaneKit.TransferActivityAttributes）
@main
struct CloudlaneWidgetsBundle: WidgetBundle {
    var body: some Widget {
        TransferLiveActivityWidget()
    }
}

struct TransferLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "icloud.and.arrow.up.fill")
                        .foregroundStyle(.blue)
                    Text(context.state.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(context.state.progress * 100))%")
                        .font(.subheadline.monospacedDigit().bold())
                }
                ProgressView(value: context.state.progress)
                    .tint(.blue)
                HStack {
                    Text(context.state.detail)
                    Spacer()
                    Text("进行中 \(context.state.activeCount) 项")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "icloud.and.arrow.up.fill")
                        .foregroundStyle(.blue)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(Int(context.state.progress * 100))%")
                        .font(.headline.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.title).font(.caption.weight(.semibold)).lineLimit(1)
                        ProgressView(value: context.state.progress).tint(.blue)
                    }
                }
            } compactLeading: {
                Image(systemName: "icloud.and.arrow.up.fill").foregroundStyle(.blue)
            } compactTrailing: {
                Text("\(Int(context.state.progress * 100))%")
                    .font(.caption2.monospacedDigit())
            } minimal: {
                Image(systemName: "icloud.and.arrow.up.fill").foregroundStyle(.blue)
            }
        }
    }
}
