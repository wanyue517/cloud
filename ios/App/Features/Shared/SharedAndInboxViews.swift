import CloudlaneKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// B1-4：共享中心（与我共享可点击浏览 / 我共享的可撤销 / 分享链接可查看二维码复制与确认停用）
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

    @State private var openReceivedFolder: ResourceShareItem?
    @State private var previewReceivedFile: DriveNode?
    @State private var revokingShare: ResourceShareItem?
    @State private var disablingLink: ShareLinkItem?
    @State private var inspectingLink: ShareLinkItem?

    var body: some View {
        ZStack {
            MoonlightPageBackground()
            VStack(spacing: 0) {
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
                    MoonLoading("加载中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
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
                                                        do {
                                                            try await ShareAPI.acceptInvitation(id: inv.id)
                                                            ToastCenter.shared.show("已接受共享邀请")
                                                            await reload()
                                                        } catch {
                                                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                                                        }
                                                    }
                                                }
                                                .buttonStyle(MoonAction(prominent: true))
                                                .controlSize(.small)
                                                Button("拒绝", role: .destructive) {
                                                    Task {
                                                        do {
                                                            try await ShareAPI.rejectInvitation(id: inv.id)
                                                            ToastCenter.shared.show("已拒绝邀请")
                                                            await reload()
                                                        } catch {
                                                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                                                        }
                                                    }
                                                }
                                                .buttonStyle(MoonAction())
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
                                    ForEach(received) { item in
                                        Button {
                                            if item.nodeType == "FOLDER" {
                                                openReceivedFolder = item
                                            } else {
                                                previewReceivedFile = DriveNode(
                                                    id: item.nodeId,
                                                    spaceId: item.spaceId,
                                                    name: item.nodeName,
                                                    nodeType: .file,
                                                    spaceName: item.spaceName
                                                )
                                            }
                                        } label: {
                                            shareRowCard(item: item, isSent: false)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            case .sent:
                                if sent.isEmpty {
                                    EmptyStateView(icon: "paperplane", title: "暂无我共享的", subtitle: "你在文件菜单中共享给其他成员的资源会显示在这里")
                                } else {
                                    ForEach(sent) { item in
                                        shareRowCard(item: item, isSent: true)
                                    }
                                }
                            case .links:
                                if links.isEmpty {
                                    EmptyStateView(icon: "link", title: "暂无公开分享链接", subtitle: "在任意文件菜单中选择「公开分享」即可生成链接")
                                } else {
                                    ForEach(links) { link in
                                        Button {
                                            inspectingLink = link
                                        } label: {
                                            MoonlightCard(cornerRadius: 20, padding: 16) {
                                                HStack(spacing: 12) {
                                                    Image(systemName: "link.circle.fill")
                                                        .font(.title2)
                                                        .foregroundStyle(link.disabledAt != nil ? .gray : .blue)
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
                                                            disablingLink = link
                                                        }
                                                        .buttonStyle(MoonAction())
                                                        .controlSize(.small)
                                                    }
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    }
                    .refreshable { await reload() }
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $openReceivedFolder) { item in
            FileBrowserView(source: .directory(spaceId: item.spaceId, parentId: item.nodeId, title: item.nodeName))
        }
        .fullScreenCover(item: $previewReceivedFile) { node in
            UnifiedPreviewSheet(node: node, siblings: received.filter { $0.nodeType != "FOLDER" }.map { item in
                DriveNode(id: item.nodeId, spaceId: item.spaceId, name: item.nodeName,
                          nodeType: .file, spaceName: item.spaceName)
            })
        }
        .sheet(item: $inspectingLink) { link in
            RecoverShareLinkSheet(link: link)
        }
        .moonPrompt("确定撤销对该成员的共享权限？", isPresented: Binding(
            get: { revokingShare != nil },
            set: { if !$0 { revokingShare = nil } }
        )) {
            Button("确认撤销", role: .destructive) {
                guard let target = revokingShare else { return }
                revokingShare = nil
                Task {
                    do {
                        try await ShareAPI.revokeResourceShare(id: target.id)
                        ToastCenter.shared.show("已撤销共享")
                        await reload()
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
                }
            }
            Button("取消", role: .cancel) { revokingShare = nil }
        }
        .moonPrompt("停用后该公开链接将立即失效，确定停用？", isPresented: Binding(
            get: { disablingLink != nil },
            set: { if !$0 { disablingLink = nil } }
        )) {
            Button("停用链接", role: .destructive) {
                guard let target = disablingLink else { return }
                disablingLink = nil
                Task {
                    do {
                        try await ShareAPI.disableShareLink(id: target.id)
                        ToastCenter.shared.show("已停用分享链接")
                        await reload()
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                    }
                }
            }
            Button("取消", role: .cancel) { disablingLink = nil }
        }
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
                if isSent {
                    Button("撤销", role: .destructive) {
                        revokingShare = item
                    }
                    .buttonStyle(MoonAction())
                    .controlSize(.small)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(MoonlightTheme.mutedForeground(scheme))
                }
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
        let (incoming, outgoing, publicLinks, pending) = await (r, s, l, i)
        if let incoming { received = incoming }
        if let outgoing { sent = outgoing }
        if let publicLinks { links = publicLinks }
        if let pending { invitations = pending }
        if !Task.isCancelled && (incoming == nil || outgoing == nil || publicLinks == nil || pending == nil) {
            ToastCenter.shared.show("部分共享内容未能刷新，请下拉重试", isError: true)
        }
    }
}

/// 恢复分享链接与原生二维码弹窗
private struct RecoverShareLinkSheet: View {
    let link: ShareLinkItem
    @Environment(\.dismiss) private var dismiss
    @State private var fullURL = ""
    @State private var loading = true
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if loading {
                        MoonLoading("加载中…")
                    } else if let errorMessage {
                        Text(errorMessage).foregroundStyle(.secondary)
                    } else {
                        if let qr = generateQRCode(from: fullURL) {
                            Image(uiImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 190, height: 190)
                                .padding(12)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                        }
                        Text(fullURL)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                            .padding(.horizontal)
                        HStack(spacing: 12) {
                            Button("复制链接") {
                                UIPasteboard.general.string = fullURL
                                ToastCenter.shared.show("已复制链接")
                            }
                            .buttonStyle(MoonAction(prominent: true))
                            ShareLink(item: fullURL) {
                                Label("系统分享", systemImage: "square.and.arrow.up")
                            }
                            .buttonStyle(MoonAction())
                        }
                    }
                }
                .padding().moonMeasureSheet()
            }.scrollBounceBehavior(.basedOnSize)
            .moonHeader(link.nodeName, back: false, leading: {
                Button("关闭") { dismiss() }
            })
            .task {
                do {
                    let recovered = try await ShareAPI.recoverShareLink(id: link.id)
                    let path = recovered.urlPath.isEmpty ? "/m/s/\(recovered.token)" : recovered.urlPath
                    fullURL = ServerConfigStore.shared.resolveAssetURL(path)?.absoluteString ?? path
                } catch {
                    errorMessage = error.localizedDescription
                }
                loading = false
            }
        }
        .moonFitSheet(header: 50)
    }

    private func generateQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        guard let output = filter.outputImage,
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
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
                MoonLoading("加载中…")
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
                                    do {
                                        try await ShareAPI.markMessageRead(id: msg.id)
                                        await reload()
                                    } catch {
                                        ToastCenter.shared.show(error.localizedDescription, isError: true)
                                    }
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
        .moonHeader("消息中心", back: true, trailing: {
            if messages.contains(where: { !$0.read }) {
                Button("全部已读") {
                    Task {
                        do {
                            try await ShareAPI.markAllMessagesRead()
                            await reload()
                        } catch {
                            ToastCenter.shared.show(error.localizedDescription, isError: true)
                        }
                    }
                }
            }
        })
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
