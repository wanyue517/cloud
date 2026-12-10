import CloudlaneKit
import SwiftUI

/// 1:1 复刻旧版 views/shared/index.vue（月光卡片 + 3段分段控制器 + 待处理邀请 + 链接管理）
struct SharedCenterView: View {
    enum Tab: String, CaseIterable {
        case received = "与我共享"
        case sent = "我共享的"
        case links = "分享链接"
    }

    @Environment(\.colorScheme) private var scheme
    @State private var tab: Tab = .received
    @State private var received: [ResourceShareItem] = []
    @State private var sent: [ResourceShareItem] = []
    @State private var links: [ShareLinkItem] = []
    @State private var invitations: [InvitationItem] = []
    @State private var loading = false

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            VStack(spacing: 0) {
                // 顶部大标题 + 分段切换
                VStack(alignment: .leading, spacing: 14) {
                    Text("共享")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                    MoonlightSegmentedControl(
                        items: Tab.allCases.map { ($0, $0.rawValue) },
                        selection: $tab
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 12)

                if loading && received.isEmpty && sent.isEmpty && links.isEmpty {
                    ProgressView("加载共享中心...").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            // 待处理协作邀请卡片（置顶显示）
                            let pending = invitations.filter { $0.status == "PENDING" || $0.status.isEmpty }
                            if !pending.isEmpty {
                                ForEach(pending) { inv in
                                    MoonlightCard(cornerRadius: 20, padding: 16) {
                                        VStack(alignment: .leading, spacing: 10) {
                                            HStack(spacing: 8) {
                                                Image(systemName: "envelope.badge.fill").foregroundStyle(.blue)
                                                Text("\(inv.inviterName) 邀请你加入「\(inv.spaceName)」")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(MoonlightTheme.foreground(scheme))
                                            }
                                            HStack(spacing: 10) {
                                                Button("接受邀请") {
                                                    Task {
                                                        try? await ShareAPI.acceptInvitation(id: inv.id)
                                                        ToastCenter.shared.show("已接受共享邀请")
                                                        await reload()
                                                    }
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .controlSize(.small)
                                                Button("拒绝", role: .destructive) {
                                                    Task {
                                                        try? await ShareAPI.rejectInvitation(id: inv.id)
                                                        ToastCenter.shared.show("已拒绝邀请")
                                                        await reload()
                                                    }
                                                }
                                                .buttonStyle(.bordered)
                                                .controlSize(.small)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }

                            switch tab {
                            case .received:
                                if received.isEmpty {
                                    EmptyStateView(icon: "person.2", title: "暂无与我共享", subtitle: "他人向你共享的文件或文件夹会显示在这里")
                                } else {
                                    ForEach(received) { item in shareRowCard(item: item, isSent: false) }
                                }
                            case .sent:
                                if sent.isEmpty {
                                    EmptyStateView(icon: "paperplane", title: "暂无我共享的", subtitle: "你在文件菜单中共享给其他成员的资源会显示在这里")
                                } else {
                                    ForEach(sent) { item in shareRowCard(item: item, isSent: true) }
                                }
                            case .links:
                                if links.isEmpty {
                                    EmptyStateView(icon: "link", title: "暂无公开分享链接", subtitle: "在任意文件菜单中选择「公开分享」即可生成链接")
                                } else {
                                    ForEach(links) { link in
                                        MoonlightCard(cornerRadius: 20, padding: 16) {
                                            HStack(spacing: 12) {
                                                Image(systemName: "link.circle.fill")
                                                    .font(.title2)
                                                    .foregroundStyle(.blue)
                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text(link.nodeName)
                                                        .font(.system(size: 15, weight: .semibold))
                                                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                                                        .lineLimit(1)
                                                    Text("浏览 \(link.viewCount) · 下载 \(link.downloadCount) · \(link.disabledAt != nil ? "已停用" : "生效中")")
                                                        .font(.caption)
                                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                                }
                                                Spacer()
                                                if link.disabledAt == nil {
                                                    Button("停用", role: .destructive) {
                                                        Task {
                                                            try? await ShareAPI.disableShareLink(id: link.id)
                                                            ToastCenter.shared.show("已停用分享链接")
                                                            await reload()
                                                        }
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.small)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 96)
                    }
                    .refreshable { await reload() }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task { await reload() }
    }

    private func shareRowCard(item: ResourceShareItem, isSent: Bool) -> some View {
        MoonlightCard(cornerRadius: 20, padding: 16) {
            HStack(spacing: 12) {
                Image(item.nodeType == "FOLDER" ? "FolderFilled" : "MoonlightCloud")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.nodeName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(MoonlightTheme.foreground(scheme))
                        .lineLimit(1)
                    Text(isSent ? "共享给 \(item.targetName) · \(item.permission)" : "来自 \(item.ownerName) · \(item.permission)")
                        .font(.caption)
                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                }
                Spacer()
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        async let r = try? ShareAPI.sharedWithMe()
        async let s = try? ShareAPI.sharedByMe()
        async let l = try? ShareAPI.myShareLinks()
        async let i = try? ShareAPI.receivedInvitations()
        received = await r ?? []
        sent = await s ?? []
        links = await l ?? []
        invitations = await i ?? []
    }
}

/// 站内消息中心（月光卡片 + SSE 实时推送）
struct MessagesInboxView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var messages: [MessageItem] = []
    @State private var loading = true
    private let sse = SSEClient()

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            if loading && messages.isEmpty {
                ProgressView("加载消息中...")
            } else if messages.isEmpty {
                EmptyStateView(icon: "bell", title: "暂无消息", subtitle: "共享邀请、系统通知与传输事件会实时推送到这里")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(messages) { msg in
                            MoonlightCard(cornerRadius: 20, padding: 16) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        if !msg.read {
                                            Circle().fill(.blue).frame(width: 8, height: 8)
                                        }
                                        Text(msg.title)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(MoonlightTheme.foreground(scheme))
                                        Spacer()
                                        Text(CloudlaneFormatters.formatDate(msg.createdAt))
                                            .font(.caption2)
                                            .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                    }
                                    Text(msg.content)
                                        .font(.subheadline)
                                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                                }
                            }
                            .onTapGesture {
                                guard !msg.read else { return }
                                Task {
                                    try? await ShareAPI.markMessageRead(id: msg.id)
                                    await reload()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .refreshable { await reload() }
            }
        }
        .navigationTitle("消息中心")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("全部已读") {
                    Task {
                        try? await ShareAPI.markAllMessagesRead()
                        await reload()
                    }
                }
            }
        }
        .task {
            await reload()
            await sse.subscribe(path: "/v1/notifications/stream") { _ in
                await reload()
            }
        }
        .onDisappear {
            Task { await sse.stop() }
        }
    }

    @MainActor
    private func reload() async {
        if let inbox = try? await ShareAPI.inboxMessages() {
            messages = inbox.items
        }
        loading = false
    }
}
