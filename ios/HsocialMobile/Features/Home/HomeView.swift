import SwiftUI

enum HomeSessionScope: Hashable {
    case normal
    case scheduled
}

#if targetEnvironment(simulator)
struct HomeRenderedBranchKey: PreferenceKey {
    static var defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value.append(contentsOf: nextValue())
    }
}
#endif

/// 首页：设备 → 文件夹 → 对话。所有设备同屏，新任务就是在某个文件夹里新建一条对话。
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    let onReview: () -> Void
    let onSearch: () -> Void
    let onAddComputer: () -> Void
    var externalScope: Binding<HomeSessionScope>? = nil

    @State private var refreshTick = 0
    @State private var showUpdateSheet = false
    @State private var showDemoWorkbench = false
    @State private var showLiveTopology = false
    @State private var sessionScope: HomeSessionScope = .normal

    private var selectedScope: HomeSessionScope {
        externalScope?.wrappedValue ?? sessionScope
    }

    private func setScope(_ next: HomeSessionScope) {
        if let externalScope {
            externalScope.wrappedValue = next
        } else {
            sessionScope = next
        }
    }

    private var updater: AppUpdateChecker { AppUpdateChecker.shared }

    private struct PartitionedTarget: Identifiable {
        let target: ControlTarget
        let normal: [SessionDigest]
        let scheduled: [SessionDigest]
        var id: String { target.id }
    }

    private func buildPartitionedTargets() -> (
        items: [PartitionedTarget],
        normal: Int,
        scheduled: Int,
        runningScheduled: Int,
        waitingScheduled: Int
    ) {
        var items: [PartitionedTarget] = []
        items.reserveCapacity(model.controlTargets.count)
        var normal = 0
        var scheduled = 0
        var runningScheduled = 0
        var waitingScheduled = 0
        for target in model.controlTargets {
            let parts = SessionDigest.partitionBySchedule(model.sessions(hostId: target.hostId, viaHostId: target.viaHostId))
            items.append(PartitionedTarget(target: target, normal: parts.normal, scheduled: parts.scheduled))
            normal += parts.normal.count
            scheduled += parts.scheduled.count
            for s in parts.scheduled {
                if s.needsYou { waitingScheduled += 1 }
                else if s.running { runningScheduled += 1 }
            }
        }
        return (items, normal, scheduled, runningScheduled, waitingScheduled)
    }

    var body: some View {
        let summary = buildPartitionedTargets()
        let activeScope: HomeSessionScope = summary.scheduled == 0 ? .normal : selectedScope
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let update = updater.available, updater.shouldShowBanner {
                    AppUpdateBanner(
                        info: update,
                        mandatory: updater.isMandatory,
                        onOpen: { showUpdateSheet = true },
                        onDismiss: { updater.skipCurrentUpdate() }
                    )
                }
                if let kcErr = model.identity.keychainError {
                    keychainWarningBanner(status: kcErr)
                }
                if model.hosts.isEmpty {
                    pairComputerHeroCard
                } else {
                    HomeNeedsYouStrip(onReview: onReview)
                    if model.runtimes.allSatisfy({ !$0.isConnected && $0.state != .connecting && $0.state != .reconnecting }) {
                        offlineBanner
                    }
                    if summary.scheduled > 0 {
                        scopeSwitchBar(
                            activeScope: activeScope,
                            normalCount: summary.normal,
                            scheduledCount: summary.scheduled,
                            scheduledAttention: summary.waitingScheduled > 0 || summary.runningScheduled > 0
                        )
                    }
                    if activeScope == .scheduled {
                        let scheduledItems = summary.items.filter { !$0.scheduled.isEmpty }
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(scheduledItems) { item in
                                ScheduledDeviceTree(target: item.target, scheduledSessions: item.scheduled, path: $path)
                                    .id("sched-\(item.id)")
                            }
                        }
                        .id("home-scope-scheduled")
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(summary.items) { item in
                                DeviceTree(target: item.target, sessions: item.normal, refreshTick: refreshTick, path: $path)
                                    .id("norm-\(item.id)")
                            }
                        }
                        .id("home-scope-normal")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 34)
        }
        .background(Theme.desk)
        .refreshable {
            refreshTick += 1
            await model.refreshAll()
            await updater.check(force: false)
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .sheet(isPresented: $showUpdateSheet) {
            if let update = updater.available {
                AppUpdateSheet(updater: updater, info: update) {
                    model.showToast(icon: "doc.on.doc", text: "已复制下载链接")
                }
            }
        }
        .sheet(isPresented: $showDemoWorkbench) {
            DemoWorkbenchView(onStartPairing: onAddComputer)
        }
        .sheet(isPresented: $showLiveTopology) {
            LiveTopologyMonitorSheet { hostId, viaHostId, sessionId in
                path.append(.session(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId))
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private var header: some View {
        let topoSummary = model.liveTopologySnapshot(scope: .live)
        let hasLiveActivity = topoSummary.runningCount > 0 || topoSummary.waitingCount > 0
        return HStack(spacing: 10) {
            Text("对话")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !model.hosts.isEmpty {
                Button {
                    Haptics.tap()
                    showLiveTopology = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        LogoOrbitLoader(
                            size: 40,
                            loading: topoSummary.runningCount > 0,
                            tint: Theme.orange,
                            background: Theme.card,
                            borderColor: Theme.lineControl,
                            cornerRadius: 12,
                            lineWidth: 1.8
                        ) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(hasLiveActivity ? Theme.orange : Theme.ink)
                        }
                        if topoSummary.runningCount == 0 && topoSummary.waitingCount > 0 {
                            Circle()
                                .fill(Theme.attentionDot)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Theme.desk, lineWidth: 1.5))
                                .offset(x: 2, y: -2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全局实时拓扑")
                .accessibilityIdentifier("home.liveTopology")
            }
            GlassCircleButton(systemName: "magnifyingglass", size: 40, action: onSearch)
                .accessibilityLabel("搜索")
                .accessibilityIdentifier("home.search")
            GlassCircleButton(systemName: "qrcode.viewfinder", size: 40, action: onAddComputer)
                .accessibilityLabel("添加电脑")
                .accessibilityIdentifier("home.addComputer")
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 56)
        .background(Theme.desk.ignoresSafeArea(edges: .top))
    }

    private func scopeSwitchBar(
        activeScope: HomeSessionScope,
        normalCount: Int,
        scheduledCount: Int,
        scheduledAttention: Bool
    ) -> some View {
        HStack(spacing: 6) {
            scopePill(
                title: "正常对话",
                count: normalCount,
                icon: nil,
                showDot: false,
                selected: activeScope == .normal
            ) {
                Haptics.select()
                setScope(.normal)
            }
            .accessibilityIdentifier("home.scope.normal")

            scopePill(
                title: "定时会话",
                count: scheduledCount,
                icon: "calendar.badge.clock",
                showDot: scheduledAttention,
                selected: activeScope == .scheduled
            ) {
                Haptics.select()
                setScope(.scheduled)
            }
            .accessibilityIdentifier("home.scope.scheduled")

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    private func scopePill(
        title: String,
        count: Int,
        icon: String?,
        showDot: Bool,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if showDot {
                    Circle().fill(Theme.attentionDot).frame(width: 6, height: 6)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? Theme.onInkFill.opacity(0.82) : Theme.ink3)
            }
            .foregroundStyle(selected ? Theme.onInkFill : Theme.ink2)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(selected ? Theme.inkFill : Theme.card, in: Capsule())
            .overlay(Capsule().stroke(selected ? Color.clear : Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Banners

    private func keychainWarningBanner(status: OSStatus) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.warning)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text("钥匙串暂时不可用（错误码 \(status)）")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("已保留原设备密钥未覆盖，请解锁设备后重新打开 App")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.warning.opacity(0.22), lineWidth: 0.5))
    }

    private var offlineBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("设备未连接")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("确认电脑端或 Linux 节点在线，或检查中继与局域网状态")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 4)
            Button("重试") { for rt in model.runtimes { rt.connection.reconnectNow() } }
                .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.warning.opacity(0.22), lineWidth: 0.5))
    }

    // MARK: - Open-Source Pairing Hero Card

    private var pairComputerHeroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.primaryFill)
                            .frame(width: 40, height: 40)
                        Image(systemName: "laptopcomputer.and.iphone")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.primaryLabel)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("配对你的电脑或 Linux 服务器")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("连接后可以在手机上继续编程、审批 AI 任务、查看报告或远程接管桌面。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink2)
                            .lineSpacing(2)
                    }
                }

                VStack(spacing: 8) {
                    Button {
                        Haptics.tap()
                        onAddComputer()
                    } label: {
                        Label("扫码 / 8 位短码配对", systemImage: "qrcode.viewfinder")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SolidPrimaryButtonStyle(height: 42, radius: 12))

                    Button {
                        Haptics.tap()
                        showDemoWorkbench = true
                    } label: {
                        Label("免配对体验交互演示（Interactive Demo）", systemImage: "sparkles")
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(QuietButtonStyle(height: 40, radius: 12))
                    .accessibilityIdentifier("home.tryDemo")
                }
            }
            .surfaceCard(radius: 18, padding: 16)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 32, height: 32)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("还没有安装电脑端？")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("hsocial 完全开源免费（AGPL-3.0），支持 macOS、Windows 与 Linux 无头服务器。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink2)
                            .lineSpacing(2)
                    }
                }

                Link(destination: AppExternalLinks.githubRepoURL) {
                    HStack(spacing: 6) {
                        Text("前往 GitHub 获取免费电脑端")
                            .font(.system(size: 13.5, weight: .semibold))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.openGitHub")
            }
            .surfaceCard(radius: 18, padding: 15)
        }
    }
}

// MARK: - Device → Folder → Conversation

private struct DeviceTree: View {
    @Environment(AppModel.self) private var model
    let target: ControlTarget
    let sessions: [SessionDigest]
    let refreshTick: Int
    @Binding var path: [AppRoute]

    /// 只记录收起的节点，新设备和新文件夹默认展开。
    @AppStorage("home.collapsed") private var collapsedRaw = ""
    @State private var showAll: Set<String> = []
    @State private var expandedParents: Set<String> = []
    @State private var collapsedParents: Set<String> = []
    @State private var expandedChildLists: Set<String> = []
    @State private var loadFailed = false
    @State private var loadedProjectsKey = ""

    private static let preview = 3
    private static let childPreview = 4

    private var projects: [ExecutionWorkspace.Project]? { model.projects[target.hostId] }
    /// 离线且本次启动后没有读到过内容的设备，没有可展开的东西。
    private var expandable: Bool { target.usable || projects != nil || !sessions.isEmpty }

    private func key(_ folder: ConversationFolder? = nil) -> String {
        folder.map { "\(target.hostId)/\($0.id)" } ?? target.hostId
    }
    private func toggle(_ key: String) {
        Haptics.select()
        withAnimation(.snappy(duration: 0.2)) {
            var keys = collapsedRaw.split(separator: "\n").map(String.init)
            if let i = keys.firstIndex(of: key) { keys.remove(at: i) } else { keys.append(key) }
            collapsedRaw = keys.joined(separator: "\n")
        }
    }

    var body: some View {
        let collapsedSet = Set(collapsedRaw.split(separator: "\n").map(String.init))
        let deviceKey = key()
        let open = expandable && !collapsedSet.contains(deviceKey)
        let folders: [ConversationFolder] = open ? ConversationFolder.group(projects: projects, sessions: sessions) : []
        let collapsedWaiting = open ? 0 : sessions.filter(\.needsYou).count
        let collapsedRunning = open ? 0 : sessions.filter { $0.running && !$0.needsYou }.count

        let projectTaskKey = "\(target.id)|\(target.usable)|\(refreshTick)|\(model.projectRevision(for: target))"
        VStack(spacing: 0) {
            deviceHeader(waitingCount: collapsedWaiting, runningCount: collapsedRunning, open: open)
            if open {
                ForEach(folders) { folder in
                    line
                    folderSection(folder, collapsedSet: collapsedSet)
                }
                if projects == nil { line; projectsStatus }
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        .opacity(target.online ? 1 : 0.55)
        #if targetEnvironment(simulator)
        .preference(key: HomeRenderedBranchKey.self, value: ["device:\(target.hostId)"] + sessions.map { "normal-session:\($0.id)" })
        #endif
        .task(id: projectTaskKey) {
            guard target.usable else { return }
            // 返回首页时若文件夹列表已为当前版本加载过，跳过重复 RPC 请求，避免返回动画帧掉帧
            if loadedProjectsKey == projectTaskKey && projects != nil { return }
            loadFailed = false
            do {
                try await model.loadProjects(target)
                loadedProjectsKey = projectTaskKey
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private var line: some View { Rectangle().fill(Theme.lineSubtle).frame(height: 0.5) }

    private func deviceHeader(waitingCount: Int, runningCount: Int, open: Bool) -> some View {
        Button { toggle(key()) } label: {
            HStack(spacing: 11) {
                HostGlyph(platform: target.platform, size: 15)
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 34, height: 34)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(target.online ? Theme.online : Theme.faint).frame(width: 6, height: 6)
                        Text(routeText).lineLimit(1)
                    }
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 6)
                if !open { ActivityLabel(waiting: waitingCount, running: runningCount) }
                if expandable { DisclosureChevron(open: open) }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!expandable)
        .accessibilityValue(expandable ? (open ? "已展开" : "已收起") : "离线")
        .accessibilityIdentifier("home.device.\(target.hostId)")
    }

    private var routeText: String {
        var parts = [target.routeCaption]
        if target.online {
            if let ms = target.latencyMs { parts.append("\(ms) ms") }
            if let counts = model.scheduleCounts(hostId: target.hostId), counts.enabled > 0 {
                parts.append("\(counts.enabled) 定时")
            }
            if !target.canConfirmWrites { parts.append("只读") }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func folderSection(_ folder: ConversationFolder, collapsedSet: Set<String>) -> some View {
        let id = key(folder)
        let open = !folder.sessions.isEmpty && !collapsedSet.contains(id)
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { toggle(id) } label: {
                    HStack(spacing: 9) {
                        DisclosureChevron(open: open).opacity(folder.sessions.isEmpty ? 0 : 1)
                        Image(systemName: folder.projectId == nil ? "bubble.left.and.bubble.right" : "folder.fill")
                            .font(.system(size: folder.projectId == nil ? 13 : 16))
                            .foregroundStyle(folder.projectId == nil ? Theme.faint : Color(hex: 0x3DAAF5))
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name)
                                .font(.system(size: 15, weight: folder.projectId == nil ? .medium : .semibold))
                                .foregroundStyle(folder.projectId == nil ? Theme.ink2 : Theme.ink)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                if let branch = folder.branch {
                                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9.5))
                                    Text(branch).lineLimit(1).truncationMode(.middle)
                                    Text("·")
                                }
                                Text(folder.available
                                     ? (folder.sessions.isEmpty ? "还没有对话" : "\(folder.sessions.count) 个对话")
                                     : "文件夹不可用")
                                    .layoutPriority(1)
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                        }
                        Spacer(minLength: 4)
                        if !open { ActivityLabel(waiting: folder.waitingCount, running: folder.runningCount) }
                    }
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(folder.sessions.isEmpty)
                .accessibilityIdentifier("home.folder.\(folder.id)")

                Button {
                    Haptics.tap()
                    path.append(.newSession(hostId: target.hostId, projectId: folder.projectId,
                                            projectName: folder.projectId == nil ? nil : folder.name, prompt: ""))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(target.usable && folder.available ? Theme.ink : Theme.faint)
                        .frame(width: 32, height: 32)
                        .background(Theme.subtle, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!target.usable || !folder.available)
                .accessibilityLabel("在\(folder.name)里新建对话")
                .accessibilityIdentifier("home.new.\(folder.id)")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)

            if open {
                let tree = folder.sessionTree
                let visibleRoots = showAll.contains(id) ? tree : Array(tree.prefix(Self.preview))
                LazyVStack(spacing: 0) {
                    ForEach(visibleRoots) { node in
                        sessionTreeRows(node: node, depth: 0)
                    }
                    if tree.count > Self.preview {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                if showAll.contains(id) { showAll.remove(id) } else { showAll.insert(id) }
                            }
                        } label: {
                            Text(showAll.contains(id) ? "只看最近 \(Self.preview) 个" : "查看全部 \(tree.count) 个对话")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.ink3)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 18)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 6) }
                .padding(.leading, 40)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }
        }
    }

    private func isParentExpanded(_ node: SessionTreeNode) -> Bool {
        guard node.hasChildren else { return false }
        if collapsedParents.contains(node.id) { return false }
        if expandedParents.contains(node.id) { return true }
        // 有运行中或待审批子智能体时自动展开，否则默认折叠保持首页清爽
        return node.anyDescendantRunning || node.anyDescendantNeedsYou
    }

    private func toggleParent(_ node: SessionTreeNode) {
        Haptics.select()
        let currentlyOpen = isParentExpanded(node)
        withAnimation(.snappy(duration: 0.2)) {
            if currentlyOpen {
                expandedParents.remove(node.id)
                collapsedParents.insert(node.id)
            } else {
                collapsedParents.remove(node.id)
                expandedParents.insert(node.id)
            }
        }
    }

    private func sessionTreeRows(node: SessionTreeNode, depth: Int) -> AnyView {
        let childrenOpen = isParentExpanded(node)
        return AnyView(
            VStack(spacing: 0) {
                HomeConversationRow(
                    session: node.session,
                    depth: depth,
                    isRemote: target.viaHostId != nil,
                    descendantCount: node.descendantCount,
                    anyDescendantRunning: node.anyDescendantRunning,
                    anyDescendantNeedsYou: node.anyDescendantNeedsYou,
                    childrenExpanded: childrenOpen,
                    onOpen: {
                        Haptics.tap()
                        path.append(.session(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: node.session.id))
                    },
                    onToggleChildren: node.hasChildren ? { toggleParent(node) } : nil,
                    onDelete: {
                        Task { await model.deleteSession(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: node.session.id) }
                    }
                )
                .equatable()

                if childrenOpen {
                    let showAllChildren = expandedChildLists.contains(node.id)
                    let orderedChildren = node.children.sorted { lhs, rhs in
                        let la = lhs.session.needsYou || lhs.anyDescendantNeedsYou ? 0 : (lhs.session.running || lhs.anyDescendantRunning ? 1 : 2)
                        let ra = rhs.session.needsYou || rhs.anyDescendantNeedsYou ? 0 : (rhs.session.running || rhs.anyDescendantRunning ? 1 : 2)
                        if la != ra { return la < ra }
                        return lhs.session.updatedAt > rhs.session.updatedAt
                    }
                    let visibleChildren = showAllChildren ? orderedChildren : Array(orderedChildren.prefix(Self.childPreview))
                    let hiddenCount = max(0, orderedChildren.count - visibleChildren.count)
                    ForEach(visibleChildren) { child in
                        sessionTreeRows(node: child, depth: min(depth + 1, 3))
                    }
                    if hiddenCount > 0 || (showAllChildren && orderedChildren.count > Self.childPreview) {
                        Button {
                            Haptics.select()
                            withAnimation(.snappy(duration: 0.2)) {
                                if showAllChildren { expandedChildLists.remove(node.id) } else { expandedChildLists.insert(node.id) }
                            }
                        } label: {
                            Text(hiddenCount > 0 ? "展开其余 \(hiddenCount) 个子智能体" : "仅看前 \(Self.childPreview) 个子智能体")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink3)
                                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                                .padding(.leading, CGFloat(min(depth + 1, 3)) * 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        )
    }

    private var projectsStatus: some View {
        HStack(spacing: 8) {
            if loadFailed {
                Text("无法读取文件夹").foregroundStyle(Theme.ink2)
                Spacer()
                Button("重试") {
                    loadFailed = false
                    Task {
                        do { try await model.loadProjects(target) } catch { loadFailed = true }
                    }
                }
                .foregroundStyle(Theme.ink)
            } else if target.usable {
                SquareSpinner(size: 16)
                Text("正在读取文件夹…").foregroundStyle(Theme.ink3)
                Spacer()
            } else {
                Text("重新连接后显示文件夹").foregroundStyle(Theme.ink3)
                Spacer()
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }
}

// MARK: - Device → Scheduled Task → Runs

private struct ScheduledDeviceTree: View {
    @Environment(AppModel.self) private var model
    let target: ControlTarget
    let scheduledSessions: [SessionDigest]
    @Binding var path: [AppRoute]

    @State private var collapsedKeys: Set<String> = []
    @State private var showAll: Set<String> = []
    @State private var expandedParents: Set<String> = []
    @State private var collapsedParents: Set<String> = []
    @State private var expandedChildLists: Set<String> = []

    private static let preview = 3
    private static let childPreview = 4

    private func toggle(_ key: String) {
        Haptics.select()
        withAnimation(.snappy(duration: 0.2)) {
            if collapsedKeys.contains(key) { collapsedKeys.remove(key) } else { collapsedKeys.insert(key) }
        }
    }

    var body: some View {
        let groups = ScheduledSessionGroup.group(scheduledSessions)
        let deviceOpen = !collapsedKeys.contains(target.hostId)
        let waitingCount = scheduledSessions.filter(\.needsYou).count
        let runningCount = scheduledSessions.filter { $0.running && !$0.needsYou }.count

        VStack(spacing: 0) {
            Button { toggle(target.hostId) } label: {
                HStack(spacing: 11) {
                    HostGlyph(platform: target.platform, size: 15)
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 34, height: 34)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text(target.online
                             ? "\(groups.count) 个定时任务 · \(scheduledSessions.count) 次会话"
                             : "\(target.routeCaption) · \(groups.count) 个定时任务 · \(scheduledSessions.count) 次会话")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if !deviceOpen { ActivityLabel(waiting: waitingCount, running: runningCount) }
                    DisclosureChevron(open: deviceOpen)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.scheduledDevice.\(target.hostId)")

            if deviceOpen {
                ForEach(groups) { grp in
                    Rectangle().fill(Theme.lineSubtle).frame(height: 0.5)
                    scheduleGroupSection(grp)
                }
            }
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        .opacity(target.online ? 1 : 0.55)
        #if targetEnvironment(simulator)
        .preference(
            key: HomeRenderedBranchKey.self,
            value: ["scheduled:\(target.hostId)"]
                + groups.map { "scheduled-group:\($0.title)" }
                + scheduledSessions.map { "scheduled-session:\($0.id)" }
        )
        #endif
    }

    @ViewBuilder
    private func scheduleGroupSection(_ grp: ScheduledSessionGroup) -> some View {
        let gk = "\(target.hostId)/sched/\(grp.id)"
        let open = !collapsedKeys.contains(gk)
        VStack(spacing: 0) {
            Button { toggle(gk) } label: {
                HStack(spacing: 9) {
                    DisclosureChevron(open: open)
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(grp.runningCount > 0 || grp.waitingCount > 0 ? Theme.attentionDot : Theme.ink2)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(grp.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text("\(grp.sessions.count) 次执行 · 最近 \(Format.relative(grp.latestUpdatedAt))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if !open { ActivityLabel(waiting: grp.waitingCount, running: grp.runningCount) }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                let tree = grp.sessionTree
                let visibleRoots = showAll.contains(gk) ? tree : Array(tree.prefix(Self.preview))
                VStack(spacing: 0) {
                    ForEach(visibleRoots) { node in
                        scheduledTreeRows(node: node, depth: 0)
                    }
                    if tree.count > Self.preview {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                if showAll.contains(gk) { showAll.remove(gk) } else { showAll.insert(gk) }
                            }
                        } label: {
                            Text(showAll.contains(gk) ? "只看最近 \(Self.preview) 次" : "查看全部 \(tree.count) 次执行")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.ink3)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 18)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 6) }
                .padding(.leading, 40)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }
        }
    }

    private func isParentExpanded(_ node: SessionTreeNode) -> Bool {
        guard node.hasChildren else { return false }
        if collapsedParents.contains(node.id) { return false }
        if expandedParents.contains(node.id) { return true }
        return node.anyDescendantRunning || node.anyDescendantNeedsYou
    }

    private func toggleParent(_ node: SessionTreeNode) {
        Haptics.select()
        let currentlyOpen = isParentExpanded(node)
        withAnimation(.snappy(duration: 0.2)) {
            if currentlyOpen {
                expandedParents.remove(node.id)
                collapsedParents.insert(node.id)
            } else {
                collapsedParents.remove(node.id)
                expandedParents.insert(node.id)
            }
        }
    }

    private func scheduledTreeRows(node: SessionTreeNode, depth: Int) -> AnyView {
        let childrenOpen = isParentExpanded(node)
        return AnyView(
            VStack(spacing: 0) {
                HomeConversationRow(
                    session: node.session,
                    depth: depth,
                    isRemote: target.viaHostId != nil,
                    descendantCount: node.descendantCount,
                    anyDescendantRunning: node.anyDescendantRunning,
                    anyDescendantNeedsYou: node.anyDescendantNeedsYou,
                    childrenExpanded: childrenOpen,
                    onOpen: {
                        Haptics.tap()
                        path.append(.session(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: node.session.id))
                    },
                    onToggleChildren: node.hasChildren ? { toggleParent(node) } : nil,
                    onDelete: {
                        Task { await model.deleteSession(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: node.session.id) }
                    }
                )
                .equatable()

                if childrenOpen {
                    let showAllChildren = expandedChildLists.contains(node.id)
                    let orderedChildren = node.children.sorted { lhs, rhs in
                        let la = lhs.session.needsYou || lhs.anyDescendantNeedsYou ? 0 : (lhs.session.running || lhs.anyDescendantRunning ? 1 : 2)
                        let ra = rhs.session.needsYou || rhs.anyDescendantNeedsYou ? 0 : (rhs.session.running || rhs.anyDescendantRunning ? 1 : 2)
                        if la != ra { return la < ra }
                        return lhs.session.updatedAt > rhs.session.updatedAt
                    }
                    let visibleChildren = showAllChildren ? orderedChildren : Array(orderedChildren.prefix(Self.childPreview))
                    let hiddenCount = max(0, orderedChildren.count - visibleChildren.count)
                    ForEach(visibleChildren) { child in
                        scheduledTreeRows(node: child, depth: min(depth + 1, 3))
                    }
                    if hiddenCount > 0 || (showAllChildren && orderedChildren.count > Self.childPreview) {
                        Button {
                            Haptics.select()
                            withAnimation(.snappy(duration: 0.2)) {
                                if showAllChildren { expandedChildLists.remove(node.id) } else { expandedChildLists.insert(node.id) }
                            }
                        } label: {
                            Text(hiddenCount > 0 ? "展开其余 \(hiddenCount) 个子智能体" : "仅看前 \(Self.childPreview) 个子智能体")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink3)
                                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                                .padding(.leading, CGFloat(min(depth + 1, 3)) * 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        )
    }
}

private struct HomeNeedsYouStrip: View {
    @Environment(AppModel.self) private var model
    let onReview: () -> Void

    var body: some View {
        let count = model.allPendingItems.count
        if count > 0 {
            Button {
                Haptics.tap()
                onReview()
            } label: {
                HStack(spacing: 9) {
                    Circle().fill(Theme.attentionDot).frame(width: 7, height: 7)
                    Text("\(count) 项需要你处理")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Theme.attentionText)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Theme.attentionTint, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home.needsYou")
        }
    }
}

private struct HomeConversationRow: View, Equatable {
    let session: SessionDigest
    var depth: Int = 0
    var isRemote: Bool = false
    var descendantCount: Int = 0
    var anyDescendantRunning: Bool = false
    var anyDescendantNeedsYou: Bool = false
    var childrenExpanded: Bool = false
    let onOpen: () -> Void
    var onToggleChildren: (() -> Void)? = nil
    let onDelete: () -> Void

    static func == (lhs: HomeConversationRow, rhs: HomeConversationRow) -> Bool {
        lhs.session == rhs.session
            && lhs.depth == rhs.depth
            && lhs.isRemote == rhs.isRemote
            && lhs.descendantCount == rhs.descendantCount
            && lhs.anyDescendantRunning == rhs.anyDescendantRunning
            && lhs.anyDescendantNeedsYou == rhs.anyDescendantNeedsYou
            && lhs.childrenExpanded == rhs.childrenExpanded
    }

    var body: some View {
        let tileSize: CGFloat = depth > 0 ? 22 : 26
        HStack(spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    if depth > 0 {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                            .frame(width: 12)
                    }
                    LogoOrbitLoader(
                        size: tileSize,
                        loading: session.running && !session.needsYou,
                        tint: isRemote ? Theme.orbitRemote : Theme.orange
                    ) {
                        AgentMark(agentId: session.agentId, size: depth > 0 ? 13 : 15)
                    }
                    Text(session.title.isEmpty ? "未命名对话" : session.title)
                        .font(.system(size: depth > 0 ? 13.5 : 15))
                        .foregroundStyle(depth > 0 ? Theme.ink2 : Theme.ink)
                        .lineLimit(1)
                    if let role = session.delegateRole, !role.isEmpty {
                        Text(role)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.primaryLabel)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else if session.isScheduled {
                        Text("定时")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Spacer(minLength: 4)
                    Group {
                        if session.needsYou {
                            Text(session.pending.isEmpty ? "等你回答" : "等你批准").foregroundStyle(Theme.attentionText)
                        } else if session.running {
                            Group {
                                if let p = session.planProgress {
                                    Text("\(p.done)/\(p.total) 步骤")
                                } else {
                                    Text("运行中")
                                }
                            }
                            .foregroundStyle(isRemote ? Theme.orbitRemote : Theme.attentionText)
                        } else if session.tone == .failed {
                            Text("失败").foregroundStyle(Theme.dangerText)
                        } else {
                            Text(Format.relative(session.updatedAt)).foregroundStyle(Theme.ink3)
                        }
                    }
                    .font(.system(size: depth > 0 ? 11.5 : 12).monospacedDigit())
                    .fixedSize()
                }
                .frame(minHeight: depth > 0 ? 38 : 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if descendantCount > 0, let onToggleChildren {
                Button(action: onToggleChildren) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("\(descendantCount)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(anyDescendantRunning || anyDescendantNeedsYou ? Theme.attentionText : Theme.ink2)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        anyDescendantRunning || anyDescendantNeedsYou
                            ? Theme.attentionTint
                            : (childrenExpanded ? Theme.primaryFill : Theme.subtle),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(childrenExpanded ? "收起 \(descendantCount) 个子智能体" : "展开 \(descendantCount) 个子智能体")
            }
        }
        .padding(.leading, depth > 0 ? 10 : 0)
        .overlay(alignment: .leading) {
            if depth > 0 {
                Capsule()
                    .fill(Theme.line)
                    .frame(width: 1.2)
                    .padding(.vertical, 4)
            }
        }
        .padding(.leading, CGFloat(max(0, depth - 1)) * 14 + (depth > 0 ? 6 : 0))
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                Label("删除对话", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("home.session.\(session.id)")
    }
}

private struct DisclosureChevron: View {
    let open: Bool
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.faint)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 12)
    }
}

/// 收起时仍然能看到里面有没有等你处理或正在运行的对话。
private struct ActivityLabel: View {
    let waiting: Int
    let running: Int
    var body: some View {
        if waiting > 0 || running > 0 {
            HStack(alignment: .center, spacing: 5) {
                if waiting > 0 {
                    Circle().fill(Theme.attentionDot).frame(width: 6, height: 6)
                    Text("\(waiting) 待处理").lineLimit(1)
                } else {
                    SquareSpinner(size: 15)
                    Text("\(running) 运行中").lineLimit(1)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.attentionText)
            .fixedSize(horizontal: true, vertical: true)
            .layoutPriority(1)
        }
    }
}

// MARK: - Borderless Session Row

struct SessionRowButton: View {
    let session: SessionDigest
    let agentName: String
    let modelName: String
    let showHostPill: Bool
    let hostName: String
    let hostPlatform: String
    let action: () -> Void

    private var waiting: Bool { session.needsYou }
    private var failed: Bool { session.tone == .failed }

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                AgentDisc(
                    agentId: session.agentId,
                    size: 30,
                    waiting: waiting,
                    running: session.running,
                    failed: failed,
                    cutoutColor: Theme.desk
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(session.title.isEmpty ? "未命名对话" : session.title)
                            .font(.system(size: 16, weight: waiting ? .semibold : .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if waiting {
                            Circle().fill(Theme.ink).frame(width: 7, height: 7)
                        }
                        Text(Format.relative(session.updatedAt))
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(Theme.ink3)
                    }

                    HStack(spacing: 6) {
                        secondLine
                        Spacer(minLength: 4)
                        if showHostPill {
                            ComputerPill(name: hostName, platform: hostPlatform)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
    }

    @ViewBuilder
    private var secondLine: some View {
        if waiting {
            let countPrefix = session.pending.isEmpty ? "等你回答" : session.pending.count > 1 ? "\(session.pending.count) 项待审批" : "待审批"
            Text(session.pending.isEmpty ? countPrefix : "\(countPrefix) · \(session.line)")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.attentionText)
                .lineLimit(1)
        } else if session.running {
            Text("运行中 · \(session.line.isEmpty ? modelName : session.line)")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
        } else if failed {
            Text(session.line.isEmpty ? "执行失败" : session.line)
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.dangerText)
                .lineLimit(1)
        } else {
            Text("\(agentName) · \(modelName)")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
        }
    }
}

private struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.subtle.opacity(0.75) : Color.clear)
    }
}
