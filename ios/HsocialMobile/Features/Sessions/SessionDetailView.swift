import SwiftUI

/// 会话远程操控屏（支持直连设备 + 1 跳 Hub 跨机穿透设备）：
/// - 对话列表拆分为 Equatable 子视图，隔离草稿输入与 Markdown 列表重绘；
/// - 自动识别助手消息里产出的报告/表格/网页/PDF 文件路径，在气泡下方提供「一键原生预览」胶囊按钮！
struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let initialViaHostId: String?
    private var viaHostId: String? { target == nil ? initialViaHostId : target?.viaHostId }
    let sessionId: String
    @Binding var path: [AppRoute]

    @State private var showBranches = false
    @State private var branch: Branches?
    @State private var showChanges = false
    private var projectId: String? { detail?.projectId ?? digest?.projectId }
    private var projectName: String? { detail?.projectName ?? digest?.projectName }
    private var worktreePath: String? { detail?.worktreePath ?? digest?.worktreePath }
    private var worktreeBranch: String? { detail?.worktreeBranch ?? digest?.worktreeBranch }
    private var isWorktreeRemoved: Bool { localWorktreeRemoved || detail?.worktreeRemoved == true || digest?.worktreeRemoved == true }
    @State private var draft = ""
    @State private var files = FileDraft()
    @State private var sending = false
    @State private var replyInstead = false
    @State private var dockIndex = 0
    @State private var showModelPopover = false
    @State private var showMoreMenu = false
    @State private var showSearchBar = false
    @State private var searchQuery = ""
    @State private var showSessionInfo = false
    @State private var showFilesSheet = false
    @State private var showWorkflowSheet = false
    @State private var showDelegateSheet = false
    @State private var showWikiPicker = false
    @State private var wikiInitialQuery = ""
    @State private var removingWorktree = false
    @State private var showRemoveWorktreeAlert = false
    @State private var removeWorktreeWarning: String? = nil
    @State private var localWorktreeRemoved = false
    @State private var showPlanSteps = false
    @State private var busyReceiptToggle = false
    @State private var attempt = PromptAttempt()
    @State private var askFull = false
    @State private var pickerAgentId = ""
    @State private var pickerModelId = ""
    @State private var pickerEffort: String? = nil
    @State private var scrollToBottomToken = 0
    @State private var subscriptionLease: SessionSubscriptionLease?
    @State private var reportingToParent = false
    @State private var freeSelectText: String?

    private var target: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: initialViaHostId) }
    private var directRuntime: HostRuntime? { viaHostId == nil ? model.runtime(hostId) : model.runtime(viaHostId!) }
    private var isUsable: Bool { model.isTargetUsable(hostId: hostId, viaHostId: viaHostId) }
    private var isConnected: Bool { target?.online == true }
    private var detail: SessionDetail? { model.sessionDetail(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) }
    private var digest: SessionDigest? { model.sessionDigest(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) }
    private var parentSessionId: String? { detail?.parentSessionId ?? digest?.parentSessionId }
    private var delegateRole: String? { detail?.delegateRole ?? digest?.delegateRole }
    private var parentSession: SessionDigest? { model.parentSession(hostId: hostId, viaHostId: viaHostId, parentId: parentSessionId) }
    private var childSessions: [SessionDigest] { model.childSessions(hostId: hostId, viaHostId: viaHostId, parentId: sessionId) }
    private var remoteOrigin: RemoteOriginRef? { detail?.remoteOrigin ?? digest?.remoteOrigin }
    private var remoteOriginRoute: (hostId: String, viaHostId: String?, sessionId: String)? {
        guard let origin = remoteOrigin, let sid = origin.sessionId, !sid.isEmpty else { return nil }
        guard let route = resolvePeerRoute(for: origin.hostId) else { return nil }
        return (route.hostId, route.viaHostId, sid)
    }
    private var activeRunningCollabs: [CollabMeta] {
        guard running else { return [] }
        var list: [CollabMeta] = []
        var seen = Set<String>()
        for c in detail?.collabs ?? [] where c.isRunning {
            if seen.insert(c.id).inserted { list.append(c) }
        }
        if let entries = detail?.entries {
            for e in entries.reversed() {
                if e.kind == .user { break }
                if e.kind == .tool, let c = e.collab, c.isRunning, seen.insert(c.id).inserted {
                    list.append(c)
                }
            }
        }
        return list
    }
    private var leadRunningCollab: CollabMeta? {
        activeRunningCollabs.reversed().first(where: \.isDevice) ?? activeRunningCollabs.last
    }
    private var remoteLinkedSessions: [RemoteLinkedSession] {
        guard let collabs = detail?.collabs, !collabs.isEmpty else { return [] }
        var byKey: [String: RemoteLinkedSession] = [:]
        for c in collabs where c.isDevice && c.isSessionAction && c.action != "stop_session" {
            let snap = resolveCollabSnapshot(c)
            guard let targetHostId = snap.targetHostId, let targetSid = snap.sessionId, targetHostId != hostId else { continue }
            let targetDigest = model.sessionDigest(hostId: targetHostId, viaHostId: snap.targetViaHostId, sessionId: targetSid)
            let item = RemoteLinkedSession(
                hostId: targetHostId,
                viaHostId: snap.targetViaHostId,
                hostName: c.targetHost?.hostName ?? model.targetInfo(hostId: targetHostId, viaHostId: snap.targetViaHostId)?.name ?? targetHostId,
                platform: c.targetHost?.platform,
                headless: c.targetHost?.headless,
                sessionId: targetSid,
                title: snap.title ?? targetDigest?.title ?? c.role ?? targetSid,
                agentId: snap.agentId ?? targetDigest?.agentId ?? "codex",
                role: c.role ?? targetDigest?.delegateRole,
                running: snap.liveRunning,
                waiting: targetDigest?.needsYou == true,
                failed: c.isError || targetDigest?.tone == .failed,
                updatedAt: targetDigest?.updatedAt ?? c.finishedAt ?? c.startedAt
            )
            if let prev = byKey[item.id] {
                if item.running || item.updatedAt >= prev.updatedAt { byKey[item.id] = item }
            } else {
                byKey[item.id] = item
            }
        }
        return byKey.values.sorted { lhs, rhs in
            let lr = lhs.waiting ? 0 : lhs.running ? 1 : lhs.failed ? 2 : 3
            let rr = rhs.waiting ? 0 : rhs.running ? 1 : rhs.failed ? 2 : 3
            if lr != rr { return lr < rr }
            return lhs.updatedAt > rhs.updatedAt
        }
    }
    private var collabSnapshots: [String: ResolvedCollabSnapshot] {
        var map: [String: ResolvedCollabSnapshot] = [:]
        for c in detail?.collabs ?? [] {
            map[c.id] = resolveCollabSnapshot(c)
        }
        for e in detail?.entries ?? [] where e.kind == .tool {
            if let c = e.collab, map[c.id] == nil {
                map[c.id] = resolveCollabSnapshot(c)
            }
        }
        return map
    }
    private var siblingSessions: [SessionDigest] {
        guard let pid = parentSessionId, !pid.isEmpty else { return [] }
        return model.childSessions(hostId: hostId, viaHostId: viaHostId, parentId: pid)
    }
    private var workflowGraph: WorkflowGraphSnapshot? {
        guard let detail else { return nil }
        return model.workflowGraph(hostId: hostId, viaHostId: viaHostId, session: detail, parentRunning: running)
    }
    private var canDelegateSubAgents: Bool {
        isUsable && target?.canConfirmWrites == true && detail != nil
    }
    private var latestAssistantText: String {
        guard let entries = detail?.entries else { return "" }
        for e in entries.reversed() where e.kind == .assistant {
            let trimmed = (e.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }
    private var mobilePermission: PermissionMode {
        target?.mobilePermission(detail?.permissionMode ?? digest?.permissionMode) ?? .readonly
    }
    private var running: Bool { digest?.running == true }
    private var currentAgentInfo: AgentInfo? {
        let agentId = detail?.agentId ?? digest?.agentId
        return model.agentsResponse(hostId: hostId, viaHostId: viaHostId)?.agents.first { $0.id == agentId }
    }
    private var agentSupportsSteer: Bool {
        currentAgentInfo?.capabilities?.steering == "supported"
    }
    private var permissionMatchesSession: Bool {
        guard let sessionPerm = detail?.permissionMode ?? digest?.permissionMode else { return true }
        return mobilePermission == sessionPerm
    }
    private var liveFollowup: Bool {
        agentSupportsSteer && currentAgentInfo?.prefs?.followUp != "queue" && !needsAnswer && permissionMatchesSession
    }
    private var pendingPermissions: [SessionEntry] { detail?.pendingPermissions ?? [] }
    private var pendingQuestions: [SessionEntry] { detail?.pendingQuestions ?? [] }
    private var needsAnswer: Bool { !pendingPermissions.isEmpty || !pendingQuestions.isEmpty }
    @State private var changes: GitReview?
    @State private var dequeuing: Set<String> = []
    private var deviceFiles: [AggregatedFileItem] { model.deviceFiles(hostId: hostId) }
    private var deviceFileCount: Int { model.fileCount(hostId: hostId) }

        var body: some View {
            ZStack {
                VStack(spacing: 0) {
                    topBar

                    if worktreePath != nil {
                        WorktreeBanner(
                            branch: worktreeBranch ?? branch?.branch,
                            removed: isWorktreeRemoved,
                            canRemove: target?.hasFullAccess == true && projectId != nil && !running,
                            busy: removingWorktree
                        ) {
                            removeWorktreeWarning = nil
                            showRemoveWorktreeAlert = true
                        }
                    }

                    if showSearchBar {
                        sessionSearchBar
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    SessionSubagentBar(
                        parentSession: parentSession,
                        delegateRole: delegateRole,
                        childSessions: childSessions,
                        siblingSessions: siblingSessions,
                        currentSessionId: sessionId,
                        remoteOrigin: remoteOrigin,
                        canJumpToRemoteOrigin: remoteOriginRoute != nil,
                        onJumpToRemoteOrigin: remoteOriginRoute.map { route in
                            { openSessionOnHost(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: route.sessionId) }
                        },
                        remoteLinkedSessions: remoteLinkedSessions,
                        onOpenRemoteSession: { targetHostId, targetViaHostId, targetSid in
                            openSessionOnHost(hostId: targetHostId, viaHostId: targetViaHostId, sessionId: targetSid)
                        },
                        workflowNodeCount: workflowGraph?.workers.count ?? 0,
                        onOpenWorkflow: detail != nil ? {
                            KeyboardHelper.dismiss()
                            showWorkflowSheet = true
                        } : nil,
                        canReportToParent: parentSession != nil && !running && isUsable && target?.canConfirmWrites == true && !latestAssistantText.isEmpty,
                        reportingToParent: reportingToParent,
                        onOpenSession: openRelatedSession,
                        onReportToParent: reportBackToParent
                    )

                    if let steps = detail?.planSteps, !steps.isEmpty {
                        planProgressBar(steps)
                    }

                    if let receipt = model.aiScheduleReceipt(hostId: hostId, sessionId: sessionId) {
                        aiScheduleReceiptBanner(receipt)
                    }

                    SessionThreadView(
                        conversationKey: "\(hostId)|\(sessionId)",
                        agentId: detail?.agentId ?? digest?.agentId ?? "codex",
                        isRemote: viaHostId != nil,
                        entries: detail?.entries,
                        artifacts: detail?.artifacts ?? [],
                        collabSnapshots: collabSnapshots,
                        search: searchQuery,
                        files: SessionFileContext(hostId: hostId, viaHostId: viaHostId, projectId: projectId,
                                                  sessionId: sessionId, fullAccess: target?.hasFullAccess == true),
                        running: running,
                        retry: detail?.retry,
                        hasPending: needsAnswer,
                        changes: running || !searchQuery.isEmpty ? nil : changes,
                        loading: model.sessionLoading(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
                            || (isUsable && model.sessionError(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) == nil),
                        errorText: model.sessionError(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId),
                        isConnected: isConnected,
                        scrollToBottomToken: scrollToBottomToken,
                        onRetry: { Task { await model.loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) } },
                        onReview: { showChanges = true },
                        onOpenFile: { file, name in
                            KeyboardHelper.dismiss()
                            path.append(.scopedFile(hostId: hostId, viaHostId: viaHostId, target: file, name: name,
                                                    sessionId: sessionId, worktreePath: worktreePath, projectId: projectId))
                        },
                        onSelectText: { text in
                            freeSelectText = text
                        },
                        onJumpCollab: { collab in
                            jumpToCollab(collab)
                        },
                        onOpenWatchTarget: { watchTarget in
                            if let hid = watchTarget.hostId, !hid.isEmpty, hid != "local", hid != hostId,
                               let route = resolvePeerRoute(for: hid) {
                                openSessionOnHost(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: watchTarget.sessionId)
                            } else {
                                openRelatedSession(watchTarget.sessionId)
                            }
                        }
                    )
                    .equatable()
                }
                .background(Theme.canvas.ignoresSafeArea())

                // 浮动更多菜单的透明点外关闭遮罩
                if showMoreMenu {
                    Color.black.opacity(0.04)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.snappy(duration: 0.18)) {
                                showMoreMenu = false
                            }
                        }
                        .zIndex(20)
                }

                // 右上角浮动下拉菜单
                if showMoreMenu {
                    VStack {
                        HStack {
                            Spacer()
                            moreMenuPopover
                                .padding(.trailing, 14)
                                .padding(.top, 56)
                        }
                        Spacer()
                    }
                    .transition(.scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
                    .zIndex(30)
                }
            }
            .fullAccessConfirmation(isPresented: $askFull) {
                Task { await model.updateSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId, permissionMode: .full) }
            }
            .toolbar(.hidden, for: .navigationBar)
            .enableSwipeBack()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomArea
            }
            .task(id: "\(isUsable)-\(hostId)-\(viaHostId ?? "")-\(sessionId)") {
                guard isUsable else { return }
                let route = viaHostId
                if let old = subscriptionLease {
                    model.releaseSessionSubscription(old)
                    subscriptionLease = nil
                }
                subscriptionLease = model.acquireSessionSubscription(hostId: hostId, viaHostId: route, sessionId: sessionId)
                let hadCache = detail != nil
                if hadCache {
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                }
                guard !Task.isCancelled else { return }
                await model.loadSession(hostId: hostId, viaHostId: route, sessionId: sessionId)
                await model.ensureAgentsLoaded(hostId: hostId, viaHostId: route)
            }
            .onDisappear {
                files.cancel()
                if let lease = subscriptionLease {
                    subscriptionLease = nil
                    // 推迟到返回转场启动后的下一微任务释放订阅，杜绝按返回首帧触发主线程同步缓存整理卡顿
                    Task { @MainActor in
                        model.releaseSessionSubscription(lease)
                    }
                }
            }
            .onChange(of: pendingPermissions.map(\.id) + pendingQuestions.map(\.id)) { _, ids in
                replyInstead = false
                if !ids.isEmpty { KeyboardHelper.dismiss() }
            }
            .task(id: [target?.id, projectId, worktreePath, String(isUsable), String(running), String(model.projectRevision(for: target))]) {
                guard isUsable, let target, let projectId else { branch = nil; changes = nil; return }
                let wt = (worktreePath != nil && !isWorktreeRemoved && target.hasFullAccess) ? worktreePath : nil
                let data = try? await model.gitBranches(target: target, projectId: projectId, summaryOnly: true, worktreePath: wt)
                guard !Task.isCancelled else { return }
                branch = data?.isGit == true ? data : nil
                guard !running, (branch?.shareGit == true && target.canConfirmWrites) || (wt != nil && target.hasFullAccess) else { return changes = nil }
                let review = try? await model.reviewChanges(target: target, projectId: projectId, worktreePath: wt, as: GitReview.self)
                if !Task.isCancelled { changes = review }
            }
            .sheet(isPresented: $showModelPopover) {
                ModelPickerSheet(
                    agents: model.agentsResponse(hostId: hostId, viaHostId: viaHostId)?.agents ?? [],
                    selectedAgentId: $pickerAgentId,
                    selectedModelId: $pickerModelId,
                    selectedEffort: $pickerEffort,
                    allowAgentSwitch: !running && target?.canConfirmWrites == true,
                    switchNote: running ? "任务结束后可以切换智能体" : nil,
                    onApply: {
                        let changed = pickerAgentId != (detail?.agentId ?? digest?.agentId)
                        Task {
                            await model.updateSession(
                                hostId: hostId,
                                viaHostId: viaHostId,
                                sessionId: sessionId,
                                agentId: changed ? pickerAgentId : nil,
                                modelId: pickerModelId,
                                effort: pickerEffort
                            )
                        }
                    }
                )
            }
            .sheet(isPresented: $showChanges) {
                if let target, let projectId {
                    let wt = (worktreePath != nil && !isWorktreeRemoved && target.hasFullAccess) ? worktreePath : nil
                    GitReviewView(target: target, projectId: projectId, shared: branch?.shareGit == true, worktreePath: wt)
                }
            }
            .sheet(isPresented: $showBranches) {
                if let target, let projectId {
                    let wt = (worktreePath != nil && !isWorktreeRemoved && target.hasFullAccess) ? worktreePath : nil
                    BranchPicker(target: target, projectId: projectId, projectName: projectName ?? "项目", worktreePath: wt) { branch = $0 }
                }
            }
            .sheet(isPresented: $showWikiPicker) {
                WikiQuickPickerSheet(
                    hostId: hostId,
                    viaHostId: viaHostId,
                    projectId: projectId,
                    initialQuery: wikiInitialQuery
                ) { refText, _ in
                    insertWikiReference(refText)
                }
            }
            .alert(
                removeWorktreeWarning != nil ? "确认丢弃未跟踪交付物？" : "移除当前会话的 Worktree？",
                isPresented: $showRemoveWorktreeAlert
            ) {
                Button("取消", role: .cancel) { removeWorktreeWarning = nil }
                if removeWorktreeWarning != nil {
                    Button("强制移除并丢弃", role: .destructive) {
                        Task { await performRemoveSessionWorktree(force: true, confirmDeliverablesLoss: true) }
                    }
                } else {
                    Button("确认移除", role: .destructive) {
                        Task { await performRemoveSessionWorktree(force: false, confirmDeliverablesLoss: false) }
                    }
                }
            } message: {
                Text(removeWorktreeWarning ?? "将从执行设备移除该独立 Worktree 目录（主仓库不受影响）。")
            }
            .sheet(isPresented: $showSessionInfo) {
                sessionInfoSheet
            }
            .sheet(isPresented: $showFilesSheet) {
                sessionFilesSheet
            }
            .sheet(isPresented: $showWorkflowSheet) {
                if let detail {
                    WorkflowTopologySheet(
                        hostId: hostId,
                        viaHostId: viaHostId,
                        session: detail,
                        parentRunning: running,
                        canDelegate: canDelegateSubAgents,
                        onDelegate: { showDelegateSheet = true },
                        onOpenFullSession: { targetHostId, targetViaHostId, targetSid in
                            openSessionOnHost(hostId: targetHostId, viaHostId: targetViaHostId, sessionId: targetSid)
                        }
                    )
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                }
            }
            .sheet(isPresented: $showDelegateSheet) {
                SubAgentDelegateSheet(
                    hostId: hostId,
                    viaHostId: viaHostId,
                    parentSessionId: sessionId,
                    parentTitle: detail?.title ?? digest?.title ?? "对话",
                    hasLatestReply: !latestAssistantText.isEmpty,
                    defaultAgentId: detail?.agentId ?? digest?.agentId ?? "",
                    defaultModelId: detail?.modelId ?? digest?.modelId ?? "",
                    defaultEffort: detail?.effort ?? digest?.effort
                ) { result in
                    if !result.created.isEmpty {
                        showWorkflowSheet = true
                    }
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(get: { freeSelectText != nil }, set: { if !$0 { freeSelectText = nil } })) {
                if let text = freeSelectText {
                    SelectableTextSheet(title: "选择文本", text: text)
                }
            }

        }

    private func popBack() {
        KeyboardHelper.dismiss()
        if !path.isEmpty {
            path.removeLast()
        } else {
            dismiss()
        }
    }

    private func openRelatedSession(_ targetSessionId: String) {
        openSessionOnHost(hostId: hostId, viaHostId: viaHostId, sessionId: targetSessionId)
    }

    private func openSessionOnHost(hostId targetHostId: String, viaHostId targetViaHostId: String?, sessionId targetSessionId: String) {
        guard !(targetHostId == hostId && targetSessionId == sessionId) else { return }
        KeyboardHelper.dismiss()
        if path.count >= 2, case .session(let prevHost, _, let prevSid) = path[path.count - 2],
           prevHost == targetHostId, prevSid == targetSessionId {
            path.removeLast()
            return
        }
        path.append(.session(hostId: targetHostId, viaHostId: targetViaHostId, sessionId: targetSessionId))
    }

    private func resolvePeerRoute(for rawHostId: String?) -> (hostId: String, viaHostId: String?)? {
        guard let raw = rawHostId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw == "local" || raw == hostId { return (hostId, viaHostId) }
        // 优先匹配手机直连设备
        if let direct = model.targetInfo(hostId: raw, viaHostId: nil), direct.viaHostId == nil {
            return (direct.hostId, nil)
        }
        // 其次匹配经当前主机 1 跳可达的配对设备
        let hubId = viaHostId ?? hostId
        if let via = model.targetInfo(hostId: raw, viaHostId: hubId) {
            return (via.hostId, via.viaHostId)
        }
        // 兜底匹配任意已知控制目标
        if let any = model.targetInfo(hostId: raw, viaHostId: nil) {
            return (any.hostId, any.viaHostId)
        }
        return nil
    }

    private func resolveCollabSnapshot(_ collab: CollabMeta) -> ResolvedCollabSnapshot {
        let route: (hostId: String, viaHostId: String?)? = collab.isDevice
            ? resolvePeerRoute(for: collab.targetHost?.hostId)
            : (hostId, viaHostId)

        var matchedDigest: SessionDigest?
        if let route {
            let list = model.sessions(hostId: route.hostId, viaHostId: route.viaHostId)
            if let sid = collab.targetSessionId, !sid.isEmpty {
                matchedDigest = list.first { $0.id == sid }
            } else if collab.isDevice && collab.action == "start_session" {
                matchedDigest = list.first { $0.remoteOrigin?.collabId == collab.id }
            }
        }

        let resolvedSid = collab.targetSessionId ?? matchedDigest?.id
        let resolvedTitle = collab.targetTitle ?? matchedDigest?.title
        let resolvedAgent = collab.targetAgentId ?? matchedDigest?.agentId
        let liveRunning = collab.isRunning || matchedDigest?.running == true

        var canJump = false
        var jumpLabel: String? = nil
        if route != nil {
            if collab.isSessionAction, let sid = resolvedSid, !sid.isEmpty {
                canJump = true
                if collab.isDevice {
                    jumpLabel = liveRunning ? "实时观看" : "前往查看"
                } else {
                    jumpLabel = liveRunning ? "实时查看" : "查看子会话"
                }
            } else if collab.action == "schedule" {
                canJump = true
                jumpLabel = "查看定时"
            } else if collab.action == "send_attachment" {
                canJump = true
                jumpLabel = "查看文件"
            }
        }

        return ResolvedCollabSnapshot(
            targetHostId: route?.hostId,
            targetViaHostId: route?.viaHostId,
            sessionId: resolvedSid,
            title: resolvedTitle,
            agentId: resolvedAgent,
            liveRunning: liveRunning,
            canJump: canJump,
            jumpLabel: jumpLabel
        )
    }

    private func jumpToCollab(_ collab: CollabMeta) {
        let snap = resolveCollabSnapshot(collab)
        guard let targetHostId = snap.targetHostId else { return }
        if collab.isSessionAction, let sid = snap.sessionId, !sid.isEmpty {
            openSessionOnHost(hostId: targetHostId, viaHostId: snap.targetViaHostId, sessionId: sid)
        } else if collab.action == "schedule" {
            KeyboardHelper.dismiss()
            path.append(.schedules(hostId: targetHostId))
        } else if collab.action == "send_attachment" {
            KeyboardHelper.dismiss()
            path.append(.files(hostId: targetHostId))
        }
    }

    private func reportBackToParent() {
        guard let parent = parentSession, !reportingToParent else { return }
        let summary = latestAssistantText
        guard !summary.isEmpty else { return }
        reportingToParent = true
        let childTitle = detail?.title ?? digest?.title ?? delegateRole ?? "子智能体"
        let route = viaHostId
        Task {
            let ok = await model.reportToParentSession(
                hostId: hostId,
                viaHostId: route,
                parentSessionId: parent.id,
                childTitle: childTitle,
                summaryText: summary
            )
            reportingToParent = false
            if ok {
                openRelatedSession(parent.id)
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            SessionBackButton(hostId: hostId, sessionId: sessionId) {
                popBack()
            }

            Spacer(minLength: 4)

            Menu {
                if let branch {
                    Button { showChanges = true } label: { Label("查看 Git 改动", systemImage: "doc.text.magnifyingglass") }
                    Button { showBranches = true } label: { Label("切换分支 · \(branch.display)", systemImage: "arrow.triangle.branch") }
                }
                Section("执行权限") {
                    ForEach(target?.allowedPermissions ?? [.readonly]) { mode in
                        Button {
                            if mode == .full && mobilePermission != .full { askFull = true; return }
                            Task { await model.updateSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId, permissionMode: mode) }
                        } label: {
                            if mobilePermission == mode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Label(mode.label, systemImage: mode.icon)
                            }
                        }
                    }
                }
                if !deviceFiles.isEmpty {
                    Section("该设备最近产出报告") {
                        ForEach(deviceFiles.prefix(5)) { item in
                            Button {
                                path.append(.file(hostId: item.hostId, viaHostId: item.viaHostId, target: item.file.relPath, name: item.file.name))
                            } label: {
                                Label(item.file.name, systemImage: item.file.iconName)
                            }
                        }
                    }
                }
                Divider()
                Button(role: .destructive) {
                    Task {
                        if await model.deleteSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) {
                            dismiss()
                        }
                    }
                } label: {
                    Label("删除对话", systemImage: "trash")
                }
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 5) {
                        Text(detail?.title ?? digest?.title ?? "对话")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 17, height: 17)
                            .background(Theme.subtle, in: Circle())
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isUsable ? Theme.online : (isConnected ? Theme.danger : Theme.attentionDot))
                            .frame(width: 6, height: 6)
                        HStack(spacing: 3) {
                            Image(systemName: target?.isLinuxNode == true ? "server.rack" : "desktopcomputer")
                                .font(.system(size: 10))
                            Text(isConnected ? "\(target?.name ?? "设备") · \(target?.routeCaption ?? "")" : "离线")
                                .lineLimit(1)
                        }
                        if let branch {
                            Label(branch.display, systemImage: "arrow.triangle.branch").lineLimit(1)
                        } else if deviceFileCount > 0 {
                            HStack(spacing: 2.5) {
                                Image(systemName: "eye")
                                    .font(.system(size: 10))
                                Text("\(deviceFileCount)")
                                    .monospacedDigit()
                            }
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink3)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if let fraction = detail?.contextFraction { contextRing(fraction) }

            GlassCircleButton(systemName: "ellipsis", size: 42) {
                Haptics.tap()
                KeyboardHelper.dismiss()
                withAnimation(.snappy(duration: 0.18)) {
                    showModelPopover = false
                    showMoreMenu.toggle()
                }
            }
            .accessibilityIdentifier("session.more")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func contextRing(_ fraction: Double) -> some View {
        Menu {
            Section("上下文已用 \(Int((fraction * 100).rounded()))%") {
                Button { compact() } label: { Label("压缩上下文", systemImage: "arrow.down.right.and.arrow.up.left") }
                    .disabled(running || !isUsable || target?.canConfirmWrites != true)
                Button { openModelSheet() } label: { Label("切换模型", systemImage: "sparkles") }
            }
        } label: {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 3)
                Circle().trim(from: 0, to: fraction).stroke(fraction > 0.85 ? Theme.attentionDot : Theme.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                Text("\(Int((fraction * 100).rounded()))").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.ink2)
            }
            .frame(width: 28, height: 28).frame(width: 40, height: 42).contentShape(Rectangle())
        }
        .accessibilityLabel("上下文已用 \(Int((fraction * 100).rounded()))%")
        .accessibilityIdentifier("session.context")
    }

    private func compact() {
        let route = viaHostId
        Task { await model.compactSession(hostId: hostId, viaHostId: route, sessionId: sessionId) }
    }

    // MARK: - Collapsible Plan Steps Progress

    private func planProgressBar(_ steps: [SessionDetail.PlanStep]) -> some View {
        let done = steps.filter { $0.status == "completed" }.count
        let current = steps.first { $0.status == "in_progress" }?.content
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.select()
                withAnimation(.snappy(duration: 0.2)) { showPlanSteps.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: done == steps.count ? "checkmark.circle.fill" : "checklist")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(done == steps.count ? Theme.ok : Theme.ink2)
                    Text("已完成 \(done)/\(steps.count) 步骤")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if let current, !showPlanSteps {
                        Text("· \(current)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: showPlanSteps ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showPlanSteps {
                Divider().overlay(Theme.lineSubtle)
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(steps) { step in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: step.status == "completed" ? "checkmark.circle.fill" : (step.status == "in_progress" ? "circle.inset.filled" : "circle"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(step.status == "completed" ? Theme.ok : (step.status == "in_progress" ? Theme.attentionDot : Theme.faint))
                                    .padding(.top, 2)
                                Text(step.content)
                                    .font(.system(size: 13))
                                    .foregroundStyle(step.status == "completed" ? Theme.ink3 : Theme.ink)
                                    .strikethrough(step.status == "completed")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxHeight: 220)
            }
        }
        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    // MARK: - Live AI-Created Schedule Receipt Card

    private func aiScheduleReceiptBanner(_ receipt: AiScheduleReceipt) -> some View {
        let hostName = target?.name ?? "当前设备"
        let canToggle = target.map { receipt.canMutate(on: $0) } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.attentionDot)
                Text(receipt.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                StatusChip(text: "AI 已创建", tone: .attention)
                Spacer(minLength: 4)
                if busyReceiptToggle {
                    SquareSpinner(size: 16).frame(width: 44)
                } else {
                    Toggle(receipt.name, isOn: Binding(
                        get: { receipt.enabled },
                        set: { on in
                            guard !busyReceiptToggle else { return }
                            Haptics.select()
                            busyReceiptToggle = true
                            Task {
                                defer { busyReceiptToggle = false }
                                do {
                                    _ = try await model.toggleSchedule(hostId: hostId, viaHostId: viaHostId, id: receipt.jobId, enabled: on)
                                } catch {
                                    model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
                                }
                            }
                        }
                    ))
                    .labelsHidden()
                    .tint(Theme.online)
                    .disabled(!canToggle)
                }
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        model.dismissAiScheduleReceipt(hostId: hostId, sessionId: sessionId)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起定时回执")
            }

            HStack(spacing: 8) {
                Text("\(hostName) · \(receipt.scheduleText)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if canToggle {
                    Button("立即试跑") {
                        guard !busyReceiptToggle else { return }
                        busyReceiptToggle = true
                        Task {
                            defer { busyReceiptToggle = false }
                            do {
                                let reply = try await model.triggerSchedule(hostId: hostId, viaHostId: viaHostId, id: receipt.jobId)
                                if reply.launched == true {
                                    model.showToast(icon: "play.fill", text: "已启动「\(receipt.name)」")
                                } else if reply.queued == true {
                                    model.showToast(icon: "clock", text: "「\(receipt.name)」已加入等待队列")
                                } else if reply.skipped == true {
                                    model.showToast(icon: "forward.end", text: "上一轮仍在运行，本次已跳过")
                                } else if let err = reply.error, !err.isEmpty {
                                    model.showToast(icon: "exclamationmark.triangle.fill", text: err, isError: true)
                                }
                            } catch {
                                model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
                            }
                        }
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                    .disabled(busyReceiptToggle)
                }
                Button("查看本机定时 ›") {
                    Haptics.tap()
                    path.append(.schedules(hostId: hostId))
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.link)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    /// 排队中的指令：支持一键实时插队引导、置顶到队首、中断当前并先跑，以及撤回到输入框修改。
    private func queueStrip(_ prompts: [QueuedPrompt]) -> some View {
        let canAct = isUsable && target?.canConfirmWrites == true
        let canRunNow = !running || permissionMatchesSession
        let canSteerNow = running && agentSupportsSteer && !needsAnswer && permissionMatchesSession
        return VStack(spacing: 0) {
            ForEach(Array(prompts.enumerated()), id: \.element.id) { idx, q in
                let busy = dequeuing.contains(q.id)
                HStack(spacing: 6) {
                    Text("#\(idx + 1)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.faint)
                    if q.deliveryUncertain == true {
                        Text("未确认")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.attentionText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Theme.attentionTint, in: Capsule())
                    }
                    Text(q.text).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 4)

                    if canAct && canRunNow {
                        Button {
                            Haptics.select()
                            dequeuing.insert(q.id)
                            let route = viaHostId
                            let action = canSteerNow ? "steer" : "interrupt"
                            Task {
                                _ = await model.queueAction(hostId: hostId, viaHostId: route, sessionId: sessionId, queueId: q.id, action: action)
                                dequeuing.remove(q.id)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.fill").font(.system(size: 10))
                                Text(canSteerNow ? "插队" : (running ? "先跑" : "执行"))
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(Theme.attentionText)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Theme.attentionTint, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .accessibilityIdentifier("queue.jump")

                        if idx > 0 || canSteerNow {
                            Menu {
                                if canSteerNow {
                                    Button {
                                        runQueueMenuAction(queueId: q.id, action: "steer")
                                    } label: {
                                        Label("立即插队引导当前回合", systemImage: "bolt.fill")
                                    }
                                }
                                if idx > 0 {
                                    Button {
                                        runQueueMenuAction(queueId: q.id, action: "front")
                                    } label: {
                                        Label("置顶到队首（不打断当前）", systemImage: "arrow.up.to.line")
                                    }
                                }
                                Button(role: .destructive) {
                                    runQueueMenuAction(queueId: q.id, action: "interrupt")
                                } label: {
                                    Label(running ? "中断当前并立即执行" : "立即执行此指令", systemImage: "stop.circle")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.ink2)
                                    .frame(width: 26, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .disabled(busy)
                        }
                    } else if canAct && idx > 0 {
                        Button {
                            runQueueMenuAction(queueId: q.id, action: "front")
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.to.line").font(.system(size: 10))
                                Text("置顶").font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(Theme.subtle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .accessibilityIdentifier("queue.front")
                    }

                    Button {
                        dequeuing.insert(q.id)
                        let route = viaHostId
                        Task {
                            if await model.dequeuePrompt(hostId: hostId, viaHostId: route, sessionId: sessionId, queueId: q.id), draft.isEmpty { draft = q.text }
                            dequeuing.remove(q.id)
                        }
                    } label: { Text("撤回").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2).frame(minWidth: 36, minHeight: 34).contentShape(Rectangle()) }
                        .buttonStyle(.plain).disabled(busy || !isUsable)
                        .accessibilityIdentifier("queue.remove")
                }
                .foregroundStyle(Theme.ink3).padding(.leading, 12).padding(.trailing, 6)
            }
        }
        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
    }

    private func runQueueMenuAction(queueId: String, action: String) {
        Haptics.select()
        dequeuing.insert(queueId)
        let route = viaHostId
        Task {
            _ = await model.queueAction(hostId: hostId, viaHostId: route, sessionId: sessionId, queueId: queueId, action: action)
            dequeuing.remove(queueId)
        }
    }

    // MARK: - Floating More Menu Popover

    private var moreMenuPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            menuRow(icon: "folder", title: "文件", trailing: deviceFileCount == 0 ? "没有文件" : "\(deviceFileCount)") {
                showMoreMenu = false
                showFilesSheet = true
            }
            menuRow(
                icon: "calendar.badge.clock",
                title: "本机定时任务",
                trailing: model.schedulesSnapshot(hostId: hostId, viaHostId: viaHostId).map { "\($0.counts.enabled) 启用" }
            ) {
                showMoreMenu = false
                path.append(.schedules(hostId: hostId))
            }
            menuRow(
                icon: "chart.line.uptrend.xyaxis",
                title: "请求与审批",
                trailing: pendingPermissions.isEmpty ? nil : "\(pendingPermissions.count)",
                trailingColor: Theme.attentionText
            ) {
                showMoreMenu = false
                if !pendingPermissions.isEmpty {
                    replyInstead = false
                } else {
                    path.append(.inbox)
                }
            }

            Divider().background(Theme.lineSubtle).padding(.horizontal, 14).padding(.vertical, 4)

            if detail != nil {
                let wfCount = workflowGraph?.workers.count ?? 0
                menuRow(
                    icon: "point.3.connected.trianglepath.dotted",
                    title: "实时工作流拓扑",
                    trailing: wfCount > 0 ? "\(wfCount) 节点" : nil
                ) {
                    showMoreMenu = false
                    showWorkflowSheet = true
                }
            }
            if canDelegateSubAgents {
                menuRow(icon: "arrow.triangle.branch", title: "委派子智能体", trailing: nil) {
                    showMoreMenu = false
                    showDelegateSheet = true
                }
            }
            menuRow(icon: "sparkles", title: "模型与思考强度", trailing: nil) {
                showMoreMenu = false
                openModelSheet()
            }
            if detail != nil, !running {
                menuRow(icon: "arrow.down.right.and.arrow.up.left", title: "压缩上下文", trailing: nil) {
                    showMoreMenu = false
                    compact()
                }
            }
            menuRow(icon: "magnifyingglass", title: "在对话中查找", trailing: nil) {
                showMoreMenu = false
                withAnimation(.snappy(duration: 0.18)) {
                    showSearchBar = true
                }
            }
            menuRow(icon: "info.circle", title: "对话信息", trailing: nil) {
                showMoreMenu = false
                showSessionInfo = true
            }

            Divider().background(Theme.lineSubtle).padding(.horizontal, 14).padding(.vertical, 4)

            menuRow(icon: "trash", title: "删除对话", trailing: nil, destructive: true) {
                showMoreMenu = false
                Task {
                    if await model.deleteSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) {
                        dismiss()
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .frame(width: 248)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(Theme.card.opacity(0.92), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.lineControl, lineWidth: 0.8))
    }

    private func menuRow(
        icon: String,
        title: String,
        trailing: String?,
        trailingColor: Color = Theme.ink3,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(destructive ? Theme.danger : Theme.ink2)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundStyle(destructive ? Theme.danger : Theme.ink)
                Spacer(minLength: 8)
                if let trailing, !trailing.isEmpty {
                    Text(trailing)
                        .font(.system(size: 13.5))
                        .foregroundStyle(trailingColor)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sessionSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
            TextField("在当前对话中搜索内容…", text: $searchQuery)
                .font(.system(size: 14.5))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
            }
            Button("取消") {
                withAnimation(.snappy(duration: 0.18)) {
                    searchQuery = ""
                    showSearchBar = false
                }
            }
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Theme.subtle, in: Capsule())
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var sessionFilesSheet: some View {
        NavigationStack {
            List {
                if deviceFiles.isEmpty {
                    ContentUnavailableView("暂无产出文件", systemImage: "doc.text", description: Text("智能体生成的 Markdown / PDF / 表格 / 图表会自动汇总在这里。"))
                } else {
                    ForEach(deviceFiles) { item in
                        Button {
                            showFilesSheet = false
                            path.append(.file(hostId: item.hostId, viaHostId: item.viaHostId, target: item.file.relPath, name: item.file.name))
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.file.iconName)
                                    .foregroundStyle(Theme.ink)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.file.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    Text(item.file.relPath)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.ink3)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
            .navigationTitle("该设备产出文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showFilesSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var sessionInfoSheet: some View {
        NavigationStack {
            List {
                LabeledContent("对话标题", value: detail?.title ?? digest?.title ?? "对话")
                LabeledContent("执行设备", value: target?.name ?? "未知设备")
                LabeledContent("连接方式", value: target?.routeCaption ?? "离线")
                LabeledContent("项目", value: detail?.projectName ?? digest?.projectName ?? "默认工作区")
                LabeledContent("智能体", value: detail?.agentId ?? digest?.agentId ?? "-")
                LabeledContent("模型", value: detail?.modelId ?? digest?.modelId ?? "-")
                LabeledContent("思考强度", value: (detail?.effort ?? digest?.effort).map(effortDisplay) ?? "默认")
                LabeledContent("手机执行权限", value: mobilePermission.label)
                LabeledContent("消息条数", value: "\(detail?.entries.count ?? Int(digest?.entryCount ?? 0))")
                LabeledContent("对话 ID") {
                    Text(sessionId)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
            .navigationTitle("对话信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showSessionInfo = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Bottom Area (Approval Dock OR Composer)

    @ViewBuilder
    private var bottomArea: some View {
        VStack(spacing: 6) {
            if detail?.entries.contains(where: { $0.localOnly == true && $0.kind == .permission && $0.status == "pending" }) == true {
                Label("此操作需要在执行电脑上确认", systemImage: "desktopcomputer").font(.footnote).foregroundStyle(Theme.attentionText)
            }
            if !pendingPermissions.isEmpty && !replyInstead {
                ApprovalDockView(
                    entries: pendingPermissions,
                    index: $dockIndex,
                    disabled: !isUsable,
                    canConfirm: target?.canConfirmWrites == true,
                    agentName: model.agentName(hostId: hostId, viaHostId: viaHostId, agentId: detail?.agentId ?? ""),
                    place: [target?.name, projectName].compactMap { $0 }.joined(separator: " · "),
                    onDecide: { entry, decision in
                        _ = await model.respondPermission(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId, entry: entry, decision: decision)
                    },
                    onReplyInstead: {
                        withAnimation(.snappy(duration: 0.22)) { replyInstead = true }
                    }
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if pendingPermissions.isEmpty, let question = pendingQuestions.first, !replyInstead {
                VStack(alignment: .trailing, spacing: 6) {
                    QuestionCard(entry: question, disabled: !isUsable || target?.canConfirmWrites != true) { answers in
                        await model.answerQuestion(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId, questionId: question.id, answers: answers)
                    }
                    .id(question.id)
                    Button("改为发消息") { withAnimation(.snappy(duration: 0.22)) { replyInstead = true } }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3).frame(minHeight: 32).padding(.trailing, 6)
                }
                .padding(.horizontal, 10)
            } else {
                VStack(spacing: 6) {
                    if let leadCollab = leadRunningCollab {
                        let snap = resolveCollabSnapshot(leadCollab)
                        CollabLiveDock(
                            collab: leadCollab,
                            parallelCount: activeRunningCollabs.count,
                            resolvedTitle: snap.title,
                            resolvedAgentId: snap.agentId,
                            canJump: snap.canJump,
                            jumpLabel: snap.jumpLabel ?? (leadCollab.isDevice ? "实时观看" : "查看子会话"),
                            onJump: { jumpToCollab(leadCollab) }
                        )
                    }
                    if let watch = detail?.watch {
                        SessionWatchBanner(
                            watch: watch,
                            canCancel: isUsable && target?.canConfirmWrites == true,
                            onOpenSession: openRelatedSession,
                            onCancelWatch: {
                                Task { await model.cancelWatch(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) }
                            }
                        )
                    }
                    if let queued = detail?.queuedPrompts, !queued.isEmpty { queueStrip(queued) }
                    if needsAnswer {
                        Button {
                            Haptics.tap()
                            withAnimation(.snappy(duration: 0.22)) { replyInstead = false }
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Theme.attentionDot).frame(width: 7, height: 7)
                                Text(pendingPermissions.isEmpty ? "智能体在等你回答" : "智能体在等你批准")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.attentionText)
                                Spacer()
                                Text("查看")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(Theme.attentionTint, in: Capsule())
                            .overlay(Capsule().stroke(Theme.attentionRing, lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                    }

                    SessionComposerSlot(
                        connection: directRuntime?.connection,
                        draft: $draft,
                        target: target,
                        files: files,
                        placeholder: running ? (liveFollowup ? "追问或补充资料…" : "追加指令（会自动排队）") : "继续对话…",
                        running: running,
                        sending: sending,
                        disabled: !isUsable,
                        agentId: detail?.agentId ?? digest?.agentId ?? "",
                        modelName: model.modelName(
                            hostId: hostId,
                            viaHostId: viaHostId,
                            agentId: detail?.agentId ?? digest?.agentId ?? "",
                            modelId: detail?.modelId ?? digest?.modelId ?? ""
                        ),
                        effortLabel: detail?.effort ?? digest?.effort,
                        permissionMode: mobilePermission,
                        hostName: target?.name ?? "设备",
                        hostPlatform: target?.isLinuxNode == true ? "linux" : target?.platform ?? "darwin",
                        isConnected: isUsable,
                        projectName: projectName,
                        allowedPermissions: target?.allowedPermissions ?? [.readonly],
                        onChangePermission: { mode in
                            Task { await model.updateSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId, permissionMode: mode) }
                        },
                        onTapModel: openModelSheet,
                        onSend: send,
                        onStop: { Task { await model.cancel(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId) } },
                        onDelegateSubAgent: canDelegateSubAgents ? {
                            KeyboardHelper.dismiss()
                            showDelegateSheet = true
                        } : nil,
                        onOpenWikiPicker: isUsable ? { q in
                            wikiInitialQuery = q
                            showWikiPicker = true
                        } : nil
                    )
                }
                .background(
                    LinearGradient(colors: [Theme.canvas.opacity(0), Theme.canvas.opacity(0.95), Theme.canvas], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .bottom)
                )
            }
        }
    }

    private func insertWikiReference(_ refText: String) {
        if let range = draft.range(of: #"(?i)(?:^|\s)@wiki(?:\s[^\n]*)?\z"#, options: .regularExpression),
           let at = draft[range].firstIndex(of: "@") {
            let prefix = String(draft[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
            draft = prefix.isEmpty ? refText + "\n" : prefix + "\n\n" + refText + "\n"
        } else {
            draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? refText + "\n" : draft + "\n\n" + refText + "\n"
        }
    }

    private func performRemoveSessionWorktree(force: Bool, confirmDeliverablesLoss: Bool) async {
        guard let target, let projectId, let wtPath = worktreePath, !removingWorktree else { return }
        removingWorktree = true
        defer { removingWorktree = false }
        let git = GitWorktreeClient(model: model, hostId: target.hostId, viaHostId: target.viaHostId)
        do {
            _ = try await git.removeWorktree(
                projectId: projectId,
                worktreePath: wtPath,
                deleteBranch: false,
                force: force,
                confirmDeliverablesLoss: confirmDeliverablesLoss,
                confirmed: true
            )
            localWorktreeRemoved = true
            removeWorktreeWarning = nil
            model.showToast(icon: "checkmark.circle.fill", text: "已移除 Worktree")
            await model.loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
        } catch {
            let msg = ManageClient.explain(error)
            if !confirmDeliverablesLoss && (msg.contains("confirmDeliverablesLoss") || msg.contains("未提交的改动")) {
                removeWorktreeWarning = msg
                showRemoveWorktreeAlert = true
            } else {
                removeWorktreeWarning = nil
                model.showToast(icon: "exclamationmark.triangle.fill", text: msg, isError: true)
            }
        }
    }

    private func openModelSheet() {
        KeyboardHelper.dismiss()
        pickerAgentId = detail?.agentId ?? digest?.agentId ?? ""
        pickerModelId = detail?.modelId ?? digest?.modelId ?? ""
        pickerEffort = detail?.effort ?? digest?.effort
        showMoreMenu = false
        showModelPopover = true
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !files.files.isEmpty, !sending, files.progress == nil, files.route == nil || files.route == target?.id, isUsable else { return }
        Haptics.tap()
        KeyboardHelper.dismiss()
        scrollToBottomToken &+= 1
        sending = true
        var payload: [String: JSONValue] = ["expectedHostId": .string(hostId), "sessionId": .string(sessionId), "text": .string(text)]
        let sentFiles = files.files
        if !sentFiles.isEmpty { payload["attachmentIds"] = files.ids }
        let request = attempt.prepare(payload)
        Task {
            do {
                let res = try await model.sendPromptResult(hostId: hostId, viaHostId: viaHostId, params: request)
                attempt = PromptAttempt()
                files.files.removeAll { sentFiles.contains($0) }
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
                if res.queued == true {
                    if res.queueReason == "permission_mismatch" {
                        model.showToast(icon: "clock", text: "手机授权低于当前回合，已加入队列")
                    } else if res.queueReason == "pending_approval" {
                        model.showToast(icon: "clock", text: "当前回合等待审批，已加入队列")
                    } else if res.queueReason == "steerer_deferred" {
                        model.showToast(icon: "clock", text: "当前回合暂未接收引导，已排入队列")
                    }
                }
            } catch {
                model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            }
            sending = false
        }
    }
}

// MARK: - Isolated Composer Slot (keeps high-frequency ping latencyMs out of SessionDetailView body)

private struct SessionComposerSlot: View {
    let connection: HostConnection?
    @Binding var draft: String
    let target: ControlTarget?
    @Bindable var files: FileDraft
    let placeholder: String
    let running: Bool
    let sending: Bool
    let disabled: Bool
    let agentId: String
    let modelName: String
    let effortLabel: String?
    let permissionMode: PermissionMode
    let hostName: String
    let hostPlatform: String
    let isConnected: Bool
    let projectName: String?
    let allowedPermissions: [PermissionMode]
    let onChangePermission: (PermissionMode) -> Void
    let onTapModel: () -> Void
    let onSend: () -> Void
    let onStop: () -> Void
    var onDelegateSubAgent: (() -> Void)? = nil
    var onOpenWikiPicker: ((_ initialQuery: String) -> Void)? = nil

    var body: some View {
        ComposerView(
            text: $draft,
            target: target,
            files: files,
            placeholder: placeholder,
            running: running,
            sending: sending,
            disabled: disabled,
            agentId: agentId,
            modelName: modelName,
            effortLabel: effortLabel,
            permissionMode: permissionMode,
            hostName: hostName,
            hostPlatform: hostPlatform,
            isConnected: isConnected,
            projectName: projectName,
            latencyMs: connection?.latencyMs,
            allowedPermissions: allowedPermissions,
            onChangePermission: onChangePermission,
            onTapModel: onTapModel,
            onSend: onSend,
            onStop: onStop,
            onDelegateSubAgent: onDelegateSubAgent,
            onOpenWikiPicker: onOpenWikiPicker
        )
    }
}

// MARK: - Isolated Top-Bar Back Button (decouples global pending count from SessionDetailView body)

private struct SessionBackButton: View {
    @Environment(AppModel.self) private var model
    let hostId: String
    let sessionId: String
    let action: () -> Void

    var body: some View {
        GlassCircleButton(
            systemName: "chevron.left",
            size: 42,
            badgeCount: model.otherPendingCount(excludingSessionId: sessionId, hostId: hostId),
            action: action
        )
        .accessibilityIdentifier("session.back")
    }
}

// MARK: - Isolated Thread List (Equatable + Stable Pagination Window + Anti-Jitter Scroll Coordinator)

struct ResolvedCollabSnapshot: Equatable {
    let targetHostId: String?
    let targetViaHostId: String?
    let sessionId: String?
    let title: String?
    let agentId: String?
    let liveRunning: Bool
    let canJump: Bool
    let jumpLabel: String?
}

private struct SessionThreadView: View, Equatable {
    let conversationKey: String
    let agentId: String
    let isRemote: Bool
    let entries: [SessionEntry]?
    let artifacts: [SessionArtifact]
    let collabSnapshots: [String: ResolvedCollabSnapshot]
    let search: String
    let files: SessionFileContext
    let running: Bool
    let retry: AgentRetry?
    let hasPending: Bool
    let changes: GitReview?
    let loading: Bool
    let errorText: String?
    let isConnected: Bool
    let scrollToBottomToken: Int
    let onRetry: () -> Void
    let onReview: () -> Void
    let onOpenFile: (String, String) -> Void
    let onSelectText: (String) -> Void
    let onJumpCollab: (CollabMeta) -> Void
    let onOpenWatchTarget: (CollabTargetRef) -> Void

    @State private var window = ConversationWindowState(pageSize: SessionTurn.pageSize)
    @State private var searchWindow = ConversationWindowState(pageSize: SessionTurn.pageSize)
    @State private var restoreTopAnchorRequest: (token: Int, itemId: String)?
    @State private var restoreToken = 0

    static func == (lhs: SessionThreadView, rhs: SessionThreadView) -> Bool {
        lhs.conversationKey == rhs.conversationKey
            && lhs.agentId == rhs.agentId
            && lhs.isRemote == rhs.isRemote
            && lhs.entries == rhs.entries
            && lhs.artifacts == rhs.artifacts
            && lhs.collabSnapshots == rhs.collabSnapshots
            && lhs.search == rhs.search
            && lhs.files == rhs.files
            && lhs.changes == rhs.changes
            && lhs.running == rhs.running
            && lhs.retry == rhs.retry
            && lhs.hasPending == rhs.hasPending
            && lhs.loading == rhs.loading
            && lhs.errorText == rhs.errorText
            && lhs.isConnected == rhs.isConnected
            && lhs.scrollToBottomToken == rhs.scrollToBottomToken
    }

    var body: some View {
        let turns = entries.map { SessionTurn.build(from: $0, artifacts: artifacts, search: search) }
        let activeWindow = search.isEmpty ? $window : $searchWindow
        let sliced = turns.map { activeWindow.wrappedValue.slice(for: $0, keepingVisible: $0.first(where: \.hasPending)?.id) }
        let displayed = sliced?.displayed ?? []
        let hiddenCount = sliced?.hiddenCount ?? 0
        let lastBlock = displayed.last?.blocks.last
        let signature = "\(conversationKey)|\(entries?.count ?? -1)|\(entries?.last?.hashValue ?? 0)|\(artifacts.hashValue)|\(running)|\(changes?.changedFiles.count ?? 0)"

        ConversationScrollContainer(
            conversationKey: conversationKey,
            hasContent: entries != nil,
            contentSignature: signature,
            scrollToBottomToken: scrollToBottomToken,
            restoreTopAnchorRequest: restoreTopAnchorRequest,
            horizontalPadding: 18,
            bottomPadding: 12,
            onTapBackground: { KeyboardHelper.dismiss() },
            onRefresh: nil
        ) {
            if let turns {
                if hiddenCount > 0 {
                    Button {
                        Haptics.select()
                        if let preservedId = activeWindow.wrappedValue.expandEarlier(in: turns) {
                            restoreToken &+= 1
                            restoreTopAnchorRequest = (restoreToken, preservedId)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle")
                                .font(.system(size: 13))
                            Text("显示更早的 \(hiddenCount) 轮对话")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 4)
                }

                ForEach(displayed) { turn in
                    SessionTurnView(
                        turn: turn, files: files, collabSnapshots: collabSnapshots,
                        isRunning: running && search.isEmpty && turn.id == displayed.last?.id,
                        onOpenFile: onOpenFile, onSelectText: onSelectText,
                        onJumpCollab: onJumpCollab, onOpenWatchTarget: onOpenWatchTarget
                    )
                    .equatable()
                    .id(turn.id)
                }

                if let changes, !changes.changedFiles.isEmpty { ChangesCard(changes: changes, onReview: onReview) }
                if running && !hasPending && (retry != nil || lastBlock?.showsActivity != true) && search.isEmpty {
                    HStack(spacing: 10) {
                        LogoOrbitLoader(
                            size: 26,
                            loading: true,
                            tint: retry != nil ? Theme.warning : (isRemote ? Theme.orbitRemote : Theme.orange)
                        ) {
                            AgentMark(agentId: agentId, size: 15)
                        }
                        Text(retry?.label ?? "思考中…")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(retry == nil ? Theme.workText : Theme.warning)
                    }
                    .padding(.vertical, 6)
                }
            } else if loading {
                SquareSpinner(size: 46)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 84)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Theme.warning)
                    Text(errorText ?? (isConnected ? "未找到该对话" : "设备未连接，无法加载对话内容"))
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.ink2)
                        .multilineTextAlignment(.center)
                    if isConnected {
                        Button("重试", action: onRetry)
                            .buttonStyle(QuietButtonStyle(height: 34, radius: 10))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 72)
                .padding(.horizontal, 24)
            }
        }
        .onChange(of: conversationKey) { _, _ in
            window.reset()
            searchWindow.reset()
            restoreTopAnchorRequest = nil
        }
        .onChange(of: sliced?.suggestedAnchorId, initial: true) { _, id in
            if let id { activeWindow.wrappedValue.pin(id) }
        }
    }
}

// MARK: - Changed Files

private struct ChangesCard: View {
    let changes: GitReview
    let onReview: () -> Void
    private var counted: [GitReview.File] { changes.changedFiles.filter { $0.additions != nil && $0.deletions != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("\(changes.changedFiles.count)\(changes.limited ? "+" : "") 个文件有改动").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                if !counted.isEmpty { DiffCount(additions: counted.reduce(0) { $0 + ($1.additions ?? 0) }, deletions: counted.reduce(0) { $0 + ($1.deletions ?? 0) }) }
                Spacer()
                Button("审查", action: onReview).buttonStyle(QuietButtonStyle(height: 32, radius: 10)).accessibilityIdentifier("changes.review")
            }
            .padding(.leading, 13).padding(.trailing, 8).frame(minHeight: 46)
            ForEach(changes.changedFiles.prefix(3)) { f in
                Divider().overlay(Theme.lineSubtle)
                HStack {
                    Text(f.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 6)
                    DiffCount(additions: f.additions, deletions: f.deletions)
                }
                .padding(.horizontal, 13).frame(minHeight: 34)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
    }
}

// MARK: - Thread Block Grouping

/// 与桌面端相同，一次用户请求及其步骤、回复和交付文件始终一起分页。
struct SessionTurn: Identifiable, Equatable {
    static let pageSize = 8
    let id: String
    let blocks: [ThreadBlock]
    let hasPending: Bool
    var artifacts: [SessionArtifact] = []

    static func build(from entries: [SessionEntry], artifacts: [SessionArtifact], search: String = "") -> [SessionTurn] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var turns: [SessionTurn] = []
        var starts: [Double] = []
        var start = entries.startIndex
        while start < entries.endIndex {
            let end = entries[(start + 1)...].firstIndex { $0.kind == .user } ?? entries.endIndex
            let slice = entries[start..<end]
            start = end
            let first = entries[slice.startIndex]
            let matched = query.isEmpty ? Array(slice) : slice.filter { entry in
                entry.text?.lowercased().contains(query) == true || entry.title?.lowercased().contains(query) == true
                    || entry.command?.lowercased().contains(query) == true
            }
            let blocks = ThreadBlock.group(matched)
            let pending = matched.contains { ($0.kind == .permission || $0.kind == .question) && $0.status == "pending" }
            guard !blocks.isEmpty || pending else { continue }
            turns.append(SessionTurn(id: first.id, blocks: blocks, hasPending: pending))
            if !artifacts.isEmpty && query.isEmpty {
                let timestamp = first.kind == .user ? Format.date(first.at)?.timeIntervalSince1970 : nil
                starts.append(((timestamp ?? 0) * 1000).rounded())
            }
        }
        // 搜索结果可能缺少轮次，不能把省略轮次的文件错误地挂到命中消息下。
        guard query.isEmpty, !artifacts.isEmpty else { return turns }
        if turns.isEmpty { return [SessionTurn(id: "files", blocks: [], hasPending: false, artifacts: artifacts)] }
        for file in artifacts.reversed() {
            let updated = file.updatedAt ?? file.createdAt ?? 0
            let latest = updated > 0 ? starts.lastIndex { $0 <= updated } ?? 0 : turns.count - 1
            turns[latest].artifacts.append(file)
            // 同一文件跨轮更新，原始请求与最新请求都能打开当前版本。
            if let created = file.createdAt, created > 0, created < starts[latest],
               let original = starts[..<latest].lastIndex(where: { $0 <= created }) {
                turns[original].artifacts.append(file)
            }
        }
        return turns
    }
}

enum ThreadBlock: Identifiable, Equatable {
    case user(SessionEntry)
    case assistant(SessionEntry)
    case error(SessionEntry)
    case work(id: String, entries: [SessionEntry])
    case collab(SessionEntry)
    case answeredPermission(SessionEntry)
    case answeredQuestion(SessionEntry)

    var id: String {
        switch self {
        case .user(let e), .assistant(let e), .error(let e), .collab(let e), .answeredPermission(let e), .answeredQuestion(let e): return e.id
        case .work(let id, _): return "work-\(id)"
        }
    }

    func isStreaming(activeTail: Bool) -> Bool {
        guard case .assistant(let entry) = self else { return false }
        return activeTail && entry.streaming != false
    }

    var showsActivity: Bool {
        switch self {
        case .assistant(let entry): return entry.streaming ?? true
        case .work(_, let entries): return entries.contains { $0.kind == .tool && $0.status == "running" }
        case .collab(let entry): return entry.collab?.isRunning == true || entry.status == "running"
        default: return false
        }
    }

    static func group(_ entries: [SessionEntry]) -> [ThreadBlock] {
        var result: [ThreadBlock] = []
        var workBuf: [SessionEntry] = []

        func flushWork() {
            if let first = workBuf.first {
                result.append(.work(id: first.id, entries: workBuf))
                workBuf = []
            }
        }

        // 后面还有工具或思考的文字属于过程说明，不能跨用户轮次折叠。
        var intermediate = Set<Int>()
        var laterWork = false
        for index in entries.indices.reversed() {
            switch entries[index].kind {
            case .user: laterWork = false
            case .thought, .tool: laterWork = true
            case .assistant where laterWork: intermediate.insert(index)
            default: break
            }
        }
        for (index, e) in entries.enumerated() {
            switch e.kind {
            case .thought:
                workBuf.append(e)
            case .tool:
                if e.collab != nil {
                    flushWork()
                    result.append(.collab(e))
                } else {
                    workBuf.append(e)
                }
            case .user:
                flushWork()
                result.append(.user(e))
            case .assistant:
                guard let text = e.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if intermediate.contains(index) {
                    workBuf.append(e)
                } else {
                    flushWork()
                    result.append(.assistant(e))
                }
            case .error:
                flushWork()
                result.append(.error(e))
            case .question:
                flushWork()
                if e.status != "pending" { result.append(.answeredQuestion(e)) }
            case .unknown:
                break
            case .permission:
                flushWork()
                if e.status != "pending" {
                    result.append(.answeredPermission(e))
                }
            }
        }
        flushWork()
        return result
    }
}

private enum RenderedTurnItem: Identifiable, Equatable {
    case single(ThreadBlock)
    case collabGroup(id: String, entries: [SessionEntry])

    var id: String {
        switch self {
        case .single(let block): return block.id
        case .collabGroup(let id, _): return "cg-\(id)"
        }
    }
}

private struct SessionTurnView: View, Equatable {
    let turn: SessionTurn
    let files: SessionFileContext
    let collabSnapshots: [String: ResolvedCollabSnapshot]
    let isRunning: Bool
    let onOpenFile: (String, String) -> Void
    let onSelectText: (String) -> Void
    let onJumpCollab: (CollabMeta) -> Void
    let onOpenWatchTarget: (CollabTargetRef) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn
            && lhs.files == rhs.files
            && lhs.collabSnapshots == rhs.collabSnapshots
            && lhs.isRunning == rhs.isRunning
    }

    private var renderedItems: [RenderedTurnItem] {
        var out: [RenderedTurnItem] = []
        var richBuf: [SessionEntry] = []
        func flushRich() {
            if let first = richBuf.first {
                out.append(.collabGroup(id: first.id, entries: richBuf))
                richBuf = []
            }
        }
        for block in turn.blocks {
            if case .collab(let entry) = block, entry.collab?.isRichAction == true {
                richBuf.append(entry)
            } else {
                flushRich()
                out.append(.single(block))
            }
        }
        flushRich()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(renderedItems) { item in
                switch item {
                case .collabGroup(_, let entries):
                    CollabRelayGroup(
                        entries: entries,
                        collabSnapshots: collabSnapshots,
                        onJump: onJumpCollab,
                        onOpenWatchTarget: onOpenWatchTarget
                    )
                    .equatable()
                case .single(let block):
                    ThreadBlockView(block: block, files: files, collabSnapshots: collabSnapshots,
                                    isStreaming: block.isStreaming(activeTail: isRunning && block.id == turn.blocks.last?.id),
                                    onOpenFile: onOpenFile, onSelectText: onSelectText,
                                    onJumpCollab: onJumpCollab, onOpenWatchTarget: onOpenWatchTarget)
                        .equatable()
                }
            }
            ForEach(files.links(for: turn, streaming: isRunning)) { link in
                SessionFileButton(link: link, files: files, onOpen: onOpenFile)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ThreadBlockView: View, Equatable {
    let block: ThreadBlock
    let files: SessionFileContext
    let collabSnapshots: [String: ResolvedCollabSnapshot]
    let isStreaming: Bool
    let onOpenFile: (String, String) -> Void
    let onSelectText: (String) -> Void
    let onJumpCollab: (CollabMeta) -> Void
    let onOpenWatchTarget: (CollabTargetRef) -> Void

    static func == (lhs: ThreadBlockView, rhs: ThreadBlockView) -> Bool {
        lhs.block == rhs.block
            && lhs.files == rhs.files
            && lhs.collabSnapshots == rhs.collabSnapshots
            && lhs.isStreaming == rhs.isStreaming
    }

    var body: some View {
        switch block {
        case .user(let entry):
            if entry.auto == "background" || entry.auto == "update" {
                Text(entry.auto == "background" ? "后台任务有新消息，自动继续" : "版本已更新，自动继续之前的任务")
                    .font(.caption)
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity)
            } else {
                let userText = BotPresentationCache.userDisplayText(entry.text ?? "")
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(entry.attachments ?? []) { file in
                        let target = "attachment/\(file.id)"
                        if RemoteFileMeta.attachmentId(for: target) != nil {
                            SessionFileButton(link: ResolvedArtifactLink(id: file.id, target: target, name: file.name, kind: nil),
                                              files: files, onOpen: onOpenFile)
                        } else {
                            Label(file.name, systemImage: "paperclip").font(.caption).lineLimit(1)
                        }
                    }
                    if !userText.isEmpty {
                        UserMessageBubble(text: userText, onSelectText: onSelectText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 44)
            }
        case .assistant(let entry):
            let text = BotPresentationCache.assistantDisplayText(entry.text ?? "", isStreaming: isStreaming)
            VStack(alignment: .leading, spacing: 6) {
                MarkdownText(text: text, isStreaming: isStreaming).equatable()
                if !isStreaming && !text.isEmpty {
                    MessageInlineActions(text: text, onSelectText: onSelectText)
                }
            }
        case .error(let entry):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                Text(entry.text ?? "出错了").font(.system(size: 14)).foregroundStyle(Theme.dangerText)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.dangerBorder, lineWidth: 0.5))
        case .work(_, let entries):
            WorkGroupView(entries: entries)
        case .collab(let entry):
            if let collab = entry.collab {
                if collab.isRichAction {
                    CollabRelayGroup(
                        entries: [entry],
                        collabSnapshots: collabSnapshots,
                        onJump: onJumpCollab,
                        onOpenWatchTarget: onOpenWatchTarget
                    )
                    .equatable()
                } else {
                    CollabProbePill(collab: collab).equatable()
                }
            }
        case .answeredQuestion(let entry):
            AnsweredQuestionView(entry: entry)
        case .answeredPermission(let entry):
            let ok = entry.status == "approved"
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 12))
                    Text(ok ? "已允许" : "已拒绝")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(ok ? Theme.ok : Theme.danger)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(ok ? Theme.okTint : Theme.dangerTint, in: Capsule())

                Text(entry.command ?? "")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
            .padding(.vertical, 2)
        }
    }
}

/// 极简纯白/暗面细描边工作轨：自动识别 Python/TS/Node/Rust/Git/Docker/MCP 语义标 + 微弧 Loading，折叠态始终露出活跃步。
private struct WorkGroupView: View, Equatable {
    let entries: [SessionEntry]
    @State private var expanded = false

    static func == (lhs: WorkGroupView, rhs: WorkGroupView) -> Bool {
        lhs.entries == rhs.entries
    }

    private var tools: [SessionEntry] { entries.filter { $0.kind == .tool } }
    private var runningTools: [SessionEntry] { tools.filter { $0.status == "running" } }
    private var isRunning: Bool { !runningTools.isEmpty }
    private var failedCount: Int { tools.filter { $0.status == "error" || $0.status == "failed" }.count }
    private var totalMs: Double { tools.compactMap(\.durationMs).reduce(0, +) }

    private var duration: String {
        let s = Int(totalMs / 1000)
        return s >= 60 ? "\(s / 60)m \(s % 60)s" : "\(s)s"
    }

    private var summaryText: String {
        if tools.isEmpty { return "已思考 · \(entries.count) 步" }
        let base = totalMs >= 1000 ? "已执行 \(tools.count) 步 · \(duration)" : "已执行 \(tools.count) 步"
        return isRunning ? "正在处理 · \(tools.count) 步" : base
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.select()
                withAnimation(.snappy(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.faint)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: 12)

                    if !tools.isEmpty {
                        HStack(spacing: -5) {
                            ForEach(Array(tools.prefix(3).enumerated()), id: \.offset) { idx, t in
                                let rt = ToolRuntimeKind.detect(title: t.title, command: t.command)
                                ToolRuntimeTile(
                                    runtime: rt,
                                    loading: t.status == "running",
                                    failed: t.status == "error" || t.status == "failed",
                                    size: 20
                                )
                                .equatable()
                                .zIndex(Double(3 - idx))
                            }
                        }
                    }

                    Text(summaryText)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isRunning {
                        HStack(spacing: 5) {
                            SquareSpinner(size: 15)
                            Text("\(runningTools.count) 项执行中")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.ink3)
                        }
                    } else if failedCount > 0 {
                        Text("\(failedCount) 失败")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.danger)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.ok)
                            .frame(width: 15, height: 15)
                            .background(Theme.okTint, in: Circle())
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 折叠态始终露出正在运行的步骤，展开态显示全部步骤
            let shownEntries: [SessionEntry] = expanded ? entries : runningTools
            if !shownEntries.isEmpty {
                ForEach(shownEntries) { e in
                    Divider().overlay(Theme.lineSubtle)
                    if e.kind == .assistant {
                        MarkdownText(text: BotPresentationCache.assistantDisplayText(e.text ?? ""))
                            .equatable()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    } else if e.kind == .thought {
                        Text(e.text ?? "")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    } else if e.kind == .tool {
                        toolStepRow(e)
                    }
                }
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private func toolStepRow(_ e: SessionEntry) -> some View {
        let rt = ToolRuntimeKind.detect(title: e.title, command: e.command)
        let running = e.status == "running"
        let failed = e.status == "error" || e.status == "failed"
        let label = (e.command?.isEmpty == false ? e.command! : (e.title ?? "工具调用"))

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ToolRuntimeTile(runtime: rt, loading: running, failed: failed, size: 22)
                    .equatable()

                Text(rt.verbLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(failed ? Theme.danger : Theme.ink)
                    .fixedSize()

                Text(label)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(failed ? Theme.dangerText : Theme.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Spacer(minLength: 4)

                if running {
                    Text("运行中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.attentionText)
                } else if failed {
                    Text("失败")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.danger)
                } else {
                    if let ms = e.durationMs, ms >= 500 {
                        Text(String(format: "%.1fs", ms / 1000))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.faint)
                    }
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Theme.ok)
                        .frame(width: 14, height: 14)
                        .background(Theme.okTint, in: Circle())
                }
            }

            if expanded {
                if let cmd = e.command, !cmd.isEmpty {
                    ZStack(alignment: .topTrailing) {
                        Text("$ \(cmd)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.ink2)
                            .padding(.leading, 9)
                            .padding(.trailing, 34)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        InlineCopyMiniButton(text: cmd)
                            .padding(4)
                    }
                    .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                }
                if let out = e.output, !out.isEmpty {
                    Text(String(out.prefix(500)))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(failed ? Theme.dangerText : Theme.ink3)
                        .lineLimit(6)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if running {
                SubtleBottomShimmer(color: rt.ringColors.0)
            }
        }
    }
}

// MARK: - One-Tap Approval Dock

private struct ApprovalDockView: View {
    let entries: [SessionEntry]
    @Binding var index: Int
    let disabled: Bool
    let canConfirm: Bool
    let agentName: String
    let place: String
    let onDecide: (SessionEntry, String) async -> Void
    let onReplyInstead: () -> Void
    @State private var busy = false

    private var current: SessionEntry { entries[min(index, entries.count - 1)] }
    private var isDestructive: Bool {
        let lower = (current.command ?? "").lowercased()
        return ["publish", "post", "delete", "remove", "send", "comment", "reply", "dm", "pay"].contains { lower.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: isDestructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .font(.system(size: 14.5))
                    .foregroundStyle(isDestructive ? Theme.danger : Theme.attentionDot)
                Text(current.onceOnly == true ? "请确认本次操作" : "\(agentName) 想执行一项操作")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                if isDestructive {
                    Text("高风险")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Theme.dangerTint, in: Capsule())
                }
                Spacer(minLength: 4)
                Button {
                    Haptics.tap()
                    onReplyInstead()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "keyboard").font(.system(size: 11.5))
                        Text("改为回复").font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Theme.subtle, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ZStack(alignment: .topTrailing) {
                ScrollView {
                    HStack(alignment: .top, spacing: 7) {
                        Text(current.command ?? "")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 38)
                    .padding(.vertical, 10)
                }
                .frame(maxHeight: 150)
                .fixedSize(horizontal: false, vertical: true)
                if let cmd = current.command, !cmd.isEmpty {
                    InlineCopyMiniButton(text: cmd)
                        .padding(6)
                }
            }
            .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))

            if !place.isEmpty { Text("在 \(place) 中执行").font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1) }

            HStack(spacing: 10) {
                Button { submit("reject") } label: { Text("拒绝").frame(maxWidth: .infinity) }
                    .buttonStyle(SecondaryRingButtonStyle(height: 48, radius: 15))
                    .accessibilityIdentifier("permission.reject")
                Button { submit("allow_once") } label: {
                    Group { if busy { SquareSpinner(size: 18) } else { Text("允许本次") } }.frame(maxWidth: .infinity)
                }
                .buttonStyle(InkButtonStyle(height: 48, radius: 15))
                .disabled(!canConfirm)
                .accessibilityIdentifier("permission.allow")
            }
            .disabled(busy || disabled)

            if current.onceOnly != true && canConfirm {
                Button("本对话内同类操作都允许") { submit("allow_always") }
                    .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, minHeight: 34).buttonStyle(.plain).disabled(busy || disabled)
            }

            if entries.count > 1 {
                HStack(spacing: 5) {
                    Spacer()
                    ForEach(0..<entries.count, id: \.self) { i in
                        Capsule()
                            .fill(i == min(index, entries.count - 1) ? Theme.ink : Theme.faint.opacity(0.4))
                            .frame(width: i == min(index, entries.count - 1) ? 14 : 5, height: 5)
                            .onTapGesture { index = i }
                    }
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.attentionDot, lineWidth: 1))
    }

    private func submit(_ decision: String) {
        guard !busy, !disabled else { return }
        busy = true
        Haptics.impact()
        let entry = current
        Task {
            await onDecide(entry, decision)
            busy = false
        }
    }
}
