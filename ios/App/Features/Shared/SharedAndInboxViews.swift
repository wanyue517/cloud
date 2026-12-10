import CloudlaneKit
import SwiftUI

/// 共享中心（与我共享 / 我的分享链接 / 空间邀请）
struct SharedCenterView: View {
    enum Tab: String, CaseIterable {
        case withMe = "与我共享"
        case links = "分享链接"
        case invitations = "收到邀请"
    }

    @State private var tab: Tab = .withMe
    @State private var withMe: [ResourceShareItem] = []
    @State private var links: [ShareLinkItem] = []
    @State private var invitations: [InvitationItem] = []
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("共享", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { t in Text(t.rawValue).tag(t) }
            }
            .pickerStyle(.segmented)
            .padding()

            if loading {
                ProgressView("加载中...").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch tab {
                case .withMe:
                    if withMe.isEmpty {
                        EmptyStateView(icon: "person.2", title: "暂无与我共享", subtitle: "他人向你共享的文件或文件夹会显示在这里")
                    } else {
                        List(withMe) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.nodeName).font(.headline)
                                Text("来自 \(item.ownerName) · 权限 \(item.permission)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .listStyle(.plain)
                    }
                case .links:
                    if links.isEmpty {
                        EmptyStateView(icon: "link", title: "暂无公开分享链接", subtitle: "在任意文件操作菜单中选择「公开分享」即可创建")
                    } else {
                        List(links) { link in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(link.nodeName).font(.headline)
                                    Text("浏览 \(link.viewCount) · 下载 \(link.downloadCount) · \(link.disabledAt != nil ? "已停用" : "生效中")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if link.disabledAt == nil {
                                    Button("停用", role: .destructive) {
                                        Task {
                                            try? await ShareAPI.disableShareLink(id: link.id)
                                            await reload()
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                case .invitations:
                    if invitations.isEmpty {
                        EmptyStateView(icon: "envelope.open", title: "暂无协作邀请", subtitle: "收到共享空间邀请后可在此接受或拒绝")
                    } else {
                        List(invitations) { inv in
                            VStack(alignment: .leading, spacing: 8) {
                                Text("\(inv.inviterName) 邀请你加入「\(inv.spaceName)」")
                                    .font(.subheadline.weight(.medium))
                                if inv.status == "PENDING" {
                                    HStack {
                                        Button("接受") {
                                            Task {
                                                try? await ShareAPI.acceptInvitation(id: inv.id)
                                                await reload()
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        Button("拒绝", role: .destructive) {
                                            Task {
                                                try? await ShareAPI.rejectInvitation(id: inv.id)
                                                await reload()
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                    }
                }
            }
        }
        .navigationTitle("共享中心")
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        async let w = try? ShareAPI.sharedWithMe()
        async let l = try? ShareAPI.myShareLinks()
        async let i = try? ShareAPI.receivedInvitations()
        withMe = await w ?? []
        links = await l ?? []
        invitations = await i ?? []
    }
}

/// 站内消息中心（接入 SSEClient 实时推送）
struct MessagesInboxView: View {
    @State private var messages: [MessageItem] = []
    @State private var loading = true
    private let sse = SSEClient()

    var body: some View {
        Group {
            if loading && messages.isEmpty {
                ProgressView("加载消息中...")
            } else if messages.isEmpty {
                EmptyStateView(icon: "bell", title: "暂无消息", subtitle: "共享邀请、系统通知与传输事件会实时推送到这里")
            } else {
                List(messages) { msg in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            if !msg.read {
                                Circle().fill(.blue).frame(width: 8, height: 8)
                            }
                            Text(msg.title).font(.headline)
                            Spacer()
                            Text(CloudlaneFormatters.formatDate(msg.createdAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(msg.content)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .onTapGesture {
                        guard !msg.read else { return }
                        Task {
                            try? await ShareAPI.markMessageRead(id: msg.id)
                            await reload()
                        }
                    }
                }
                .listStyle(.plain)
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
        .refreshable { await reload() }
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
