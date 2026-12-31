import SwiftUI

enum RootTab: Hashable {
    case chats
    case remote
    case bots
    case me
}

/// 应用主壳：
/// - 外层唯一 NavigationStack，进入对话 / 新对话 / 个人助理 / 定时任务 / 文件预览后自然覆盖底栏且保留原生右滑返回；
/// - 底部 4 个 Tab：对话（设备 → 文件夹 → 对话）· 设备（遥控 + 本机定时 + 工作台管理）· 助理 · 我。
struct MainShellView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [AppRoute] = []
    @State private var tab: RootTab = .chats
    @State private var showSearch = false
    @State private var showRequestSheet = false
    @State private var showPairing = false

    private var updater: AppUpdateChecker { AppUpdateChecker.shared }

    var body: some View {
        NavigationStack(path: $path) {
            shellTabs
                .navigationDestination(for: AppRoute.self) { route in
                    switch route {
                    case .session(let hostId, let viaHostId, let sessionId):
                        SessionDetailView(hostId: hostId, initialViaHostId: viaHostId, sessionId: sessionId, path: $path)
                    case .bot(let hostId, let viaHostId, let botId):
                        BotDetailView(hostId: hostId, initialViaHostId: viaHostId, botId: botId, path: $path)
                    case .file(let hostId, let viaHostId, let target, let name):
                        FilePreviewView(hostId: hostId, viaHostId: viaHostId, target: target, displayName: name)
                    case .scopedFile(let hostId, let viaHostId, let target, let name, let sessionId, let worktreePath, let projectId):
                        FilePreviewView(hostId: hostId, viaHostId: viaHostId, target: target, displayName: name,
                                        sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
                    case .inbox:
                        InboxView(path: $path)
                    case .newSession(let hostId, let projectId, let projectName, let prompt):
                        NewSessionView(hostId: hostId, initialProjectId: projectId, initialProjectName: projectName,
                                       initialPrompt: prompt) { viaHostId, sessionId in
                            // 发送途中可能已经返回，只替换仍在栈顶的新对话页。
                            guard path.last == route else { return }
                            path[path.count - 1] = .session(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
                        }
                    case .computers:
                        ConnectionsView(onAddComputer: { showPairing = true })
                    case .manage(let hostId, let page):
                        ManageView(hostId: hostId, page: page, path: $path)
                    case .pluginApp(let hostId, let pluginId, let title):
                        PluginAppHostView(hostId: hostId, pluginId: pluginId, initialTitle: title, path: $path)
                    case .schedules(let hostId):
                        DeviceSchedulesView(hostId: hostId, path: $path)
                    case .files(let hostId):
                        ReportsFilesView(path: $path, initialHostId: hostId)
                            .navigationTitle("文件").navigationBarTitleDisplayMode(.inline)
                    case .remoteScreen(let hostId):
                        RemoteScreenView(hostId: hostId)
                    case .remoteTerminal(let hostId, let terminalId):
                        RemoteTerminalView(hostId: hostId, initialId: terminalId)
                    case .remoteBrowser(let hostId, let browserId):
                        RemoteBrowserView(hostId: hostId, initialId: browserId)
                    }
                }
        }
        .sheet(isPresented: $showSearch) {
            QuickSearchSheet(
                onOpenSession: { hostId, viaHostId, sid in
                    showSearch = false
                    path.append(.session(hostId: hostId, viaHostId: viaHostId, sessionId: sid))
                },
                onOpenBot: { hostId, viaHostId, botId in
                    showSearch = false
                    path.append(.bot(hostId: hostId, viaHostId: viaHostId, botId: botId))
                },
                onOpenFile: { hostId, viaHostId, target, name in
                    showSearch = false
                    path.append(.file(hostId: hostId, viaHostId: viaHostId, target: target, name: name))
                }
            )
        }
        .sheet(isPresented: $showRequestSheet) {
            RequestSheet(onJumpToSession: { hostId, viaHostId, sid in
                showRequestSheet = false
                path.append(.session(hostId: hostId, viaHostId: viaHostId, sessionId: sid))
            })
        }
        .fullScreenCover(isPresented: $showPairing) {
            PairingFlowView(initial: nil)
        }
        .sheet(isPresented: Binding(get: { updater.isMandatory && updater.available != nil }, set: { _ in })) {
            if let update = updater.available {
                AppUpdateSheet(updater: updater, info: update) {
                    model.showToast(icon: "doc.on.doc", text: "已复制下载链接")
                }
            }
        }
        .onAppear {
            NotificationManager.shared.onOpenTarget = { target in
                switch target {
                case .session(let hostId, let sessionId):
                    let via = model.targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
                    path.append(.session(hostId: hostId, viaHostId: via, sessionId: sessionId))
                case .schedules(let hostId):
                    path.append(.schedules(hostId: hostId))
                case .inbox:
                    path.append(.inbox)
                }
            }
        }
    }

    @ViewBuilder
    private var shellTabs: some View {
        let pendingItems = model.allPendingItems
        let pendingDraftCount = model.allPendingDrafts.count
        let scheduleBadge = model.totalScheduleAttentionCount + model.totalPendingInboxCount
        let updateBadge: Text? = updater.shouldShowBanner ? Text("新") : nil

        if #available(iOS 26.1, *) {
            TabView(selection: $tab) {
                Tab("对话", systemImage: "bubble.left.and.bubble.right", value: RootTab.chats) { chats }
                Tab("设备", systemImage: "laptopcomputer.and.iphone", value: RootTab.remote) { remote }
                    .badge(scheduleBadge)
                Tab("助理", systemImage: "sparkles", value: RootTab.bots) { bots }
                    .badge(pendingDraftCount)
                Tab("我", systemImage: "person.crop.circle", value: RootTab.me) { me }
                    .badge(updateBadge)
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            // 首页顶部已有待处理提醒，这里只在其他 Tab 显示。
            .tabViewBottomAccessory(isEnabled: tab != .chats && !pendingItems.isEmpty) {
                NeedsYouAccessoryView(items: pendingItems) { showRequestSheet = true }
            }
            .tint(Theme.ink)
            .onChange(of: tab) { Haptics.select() }
        } else {
            TabView(selection: $tab) {
                chats
                    .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right") }
                    .tag(RootTab.chats)
                legacyAccessory(remote, pendingItems: pendingItems)
                    .tabItem { Label("设备", systemImage: "laptopcomputer.and.iphone") }
                    .badge(scheduleBadge)
                    .tag(RootTab.remote)
                legacyAccessory(bots, pendingItems: pendingItems)
                    .tabItem { Label("助理", systemImage: "sparkles") }
                    .badge(pendingDraftCount)
                    .tag(RootTab.bots)
                legacyAccessory(me, pendingItems: pendingItems)
                    .tabItem { Label("我", systemImage: "person.crop.circle") }
                    .badge(updateBadge)
                    .tag(RootTab.me)
            }
            .tint(Theme.ink)
            .onChange(of: tab) { Haptics.select() }
        }
    }

    private var chats: some View {
        HomeView(
            path: $path,
            onReview: { showRequestSheet = true },
            onSearch: { showSearch = true },
            onAddComputer: { showPairing = true }
        )
        .toolbar(.hidden, for: .navigationBar)
    }

    private var remote: some View {
        RemoteHubView(path: $path, onAddComputer: { showPairing = true }).toolbar(.hidden, for: .navigationBar)
    }

    private var bots: some View {
        BotsView(path: $path, onOpenInbox: { path.append(.inbox) }, onAddComputer: { showPairing = true })
            .toolbar(.hidden, for: .navigationBar)
    }

    private var me: some View {
        YouView(path: $path, onAddComputer: { showPairing = true })
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("我")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, 20)
                    .background(Theme.desk.ignoresSafeArea(edges: .top))
                    .accessibilityAddTraits(.isHeader)
            }
    }

    private func legacyAccessory<Content: View>(_ content: Content, pendingItems: [NeedsYouItem]) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if !pendingItems.isEmpty {
                NeedsYouBar(items: pendingItems) { showRequestSheet = true }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
    }
}

// MARK: - Native iOS 26.1+ Tab Bar Bottom Accessory ("待你处理" 条)

@available(iOS 26.1, *)
private struct NeedsYouAccessoryView: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let items: [NeedsYouItem]
    let onTap: () -> Void

    private var inline: Bool { placement == .inline }

    private var distinctAgents: [String] {
        var seen: [String] = []
        for i in items where !seen.contains(i.agentId) {
            seen.append(i.agentId)
            if seen.count == 3 { break }
        }
        return seen
    }

    var body: some View {
        Button {
            Haptics.tap()
            onTap()
        } label: {
            HStack(spacing: inline ? 8 : 10) {
                HStack(spacing: inline ? -8 : -10) {
                    ForEach(Array(distinctAgents.enumerated()), id: \.offset) { idx, aid in
                        AgentDisc(agentId: aid, size: inline ? 24 : 28, waiting: true, cutoutColor: Theme.raised)
                            .zIndex(Double(3 - idx))
                    }
                }
                VStack(alignment: .leading, spacing: inline ? 0 : 1.5) {
                    Text(items.count == 1 ? items[0].sessionTitle : "\(items.count) 项待你处理")
                        .font(.system(size: inline ? 13.5 : 14.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if !inline {
                        if items.count == 1, let only = items.first {
                            HStack(spacing: 4) {
                                Image(systemName: only.isDestructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(only.isDestructive ? Theme.danger : Theme.attentionDot)
                                Text(only.commandHeadline)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.ink2)
                                    .lineLimit(1)
                            }
                        } else {
                            Text(items.prefix(3).map(\.sessionTitle).joined(separator: " · "))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.attentionText)
            }
            .padding(.horizontal, inline ? 12 : 14)
            .padding(.vertical, inline ? 4 : 6)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("needsyou.bar")
    }
}

// MARK: - Fallback Floating "待你处理" Bar (iOS 17–26.0)

struct NeedsYouBar: View {
    let items: [NeedsYouItem]
    let onTap: () -> Void

    private var distinctAgents: [String] {
        var seen: [String] = []
        for i in items where !seen.contains(i.agentId) {
            seen.append(i.agentId)
            if seen.count == 3 { break }
        }
        return seen
    }

    var body: some View {
        Button {
            Haptics.tap()
            onTap()
        } label: {
            HStack(spacing: 11) {
                HStack(spacing: -10) {
                    ForEach(Array(distinctAgents.enumerated()), id: \.offset) { idx, aid in
                        AgentDisc(agentId: aid, size: 30, waiting: true, cutoutColor: Theme.raised)
                            .zIndex(Double(3 - idx))
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(items.count == 1 ? items[0].sessionTitle : "\(items.count) 项待你处理")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if items.count == 1, let only = items.first {
                        Text(only.commandHeadline)
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(1)
                    } else {
                        Text(items.prefix(3).map(\.sessionTitle).joined(separator: " · "))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.attentionText)
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: 560)
            .glassRounded(30, interactive: true, border: Theme.attentionRing, borderWidth: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("needsyou.bar")
    }
}
