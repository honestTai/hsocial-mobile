import SwiftUI

/// 个人助理主对话界面：
/// - 顶部显示助理名称、所在服务器与在线状态，点标题或右上角菜单可切换助理/查看模板；
/// - 极简输入栏（＋ / 「想让我做什么？」 / 底座 / 发送）；
/// - 聊天流内联支持邮件草稿发送确认（发送/修改/不发）、Google 登录提示卡与通用草稿审批；
/// - 右上角 `•••` 菜单保留原有项目，并支持在有定时任务时管理 `bot.routines`。
struct BotDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let initialViaHostId: String?
    let botId: String
    @Binding var path: [AppRoute]
    var isRootTab: Bool = false

    enum InspectorSheet: String, Identifiable, CaseIterable {
        case tasks = "任务台账"
        case config = "人设护栏"
        case memory = "长期记忆"
        case drafts = "草稿审批"
        case routines = "定时任务"
        var id: String { rawValue }
    }

    private static let defaultSuggestions = [
        "看今天的邮件，告诉我哪些要回",
        "查三家云服务器的价格，做成表格",
        "把这份会议记录整理成待办",
    ]

    @State private var promptDraft = ""
    @State private var files = FileDraft()
    @State private var sending = false
    @State private var resettingChat = false
    @State private var activeMainSessionId: String?
    @FocusState private var composerFocused: Bool
    @State private var scrollToBottomToken = 0
    @State private var subscriptionLease: SessionSubscriptionLease?

    @State private var activeSheet: InspectorSheet?
    @State private var showAssistantsList = false
    @State private var showHandoffSheet = false
    @State private var showBaseSheet = false
    @State private var handoffTargetHandle = ""
    @State private var handoffPrompt = ""
    @State private var handoffBusy = false

    // 编辑配置态
    @State private var editName = ""
    @State private var editDescription = ""
    @State private var editRoleMarkdown = ""
    @State private var editPermission: PermissionMode = .confirmWrites
    @State private var editMaxHour = 30
    @State private var editMaxDay = 150
    @State private var savingConfig = false
    @State private var loadedBotUpdatedAt = ""

    // 记忆
    @State private var newMemoryText = ""
    @State private var newMemoryCategory = "style"

    // 草稿内联修改、进度与错误态
    @State private var editingDraftId: String?
    @State private var draftEdits: [String: String] = [:]
    @State private var draftErrors: [String: String] = [:]
    @State private var busyDraftId: String?

    // 定时任务操作态
    @State private var busyRoutineIds: Set<String> = []

    private var owner: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: initialViaHostId) }
    private var viaHostId: String? { owner == nil ? initialViaHostId : owner?.viaHostId }
    private var hosted: HostedBotItem? { model.botItem(hostId: hostId, viaHostId: viaHostId, botId: botId) }
    private var bot: BotSummary? { hosted?.bot }
    private var isUsable: Bool { owner?.usable == true && owner?.canConfirmWrites == true }

    private var headerStatus: (color: Color, label: String) {
        guard let owner, owner.online else { return (Theme.faint, "离线") }
        return (Theme.online, "一直在线 · \(owner.name)")
    }

    private var effectiveMainSessionId: String? {
        activeMainSessionId ?? bot?.mainSessionId
    }

    private var mainDetail: SessionDetail? {
        guard let sid = effectiveMainSessionId, !sid.isEmpty else { return nil }
        return model.sessionDetail(hostId: hostId, viaHostId: viaHostId, sessionId: sid)
    }

    private var isMainRunning: Bool {
        if let sid = effectiveMainSessionId,
           let digest = model.sessionDigest(hostId: hostId, viaHostId: viaHostId, sessionId: sid) {
            return digest.running
        }
        return bot?.mainRunning == true
    }

    private var botPendingDrafts: [HostedDraftItem] {
        model.allPendingDrafts.filter { $0.hostId == hostId && $0.draft.botId == botId }
    }

    private var siblingBots: [HostedBotItem] {
        model.allBots.filter { $0.hostId == hostId && $0.viaHostId == viaHostId && $0.bot.id != botId && $0.bot.enabled }
    }

    private var hasGoogleNeed: Bool {
        (bot?.needs ?? []).contains { $0.kind == "google" }
    }

    private var serverAgents: [AgentInfo] { model.agentsResponse(hostId: hostId, viaHostId: viaHostId)?.installed ?? [] }

    private var needsAccount: Bool {
        guard let bot, owner?.usable == true else { return false }
        return model.botsSnapshot(hostId: hostId, viaHostId: viaHostId)?.baseNeedsAccount(bot, agents: serverAgents) == true
    }

    private func baseLabel(_ bot: BotSummary) -> String {
        if bot.baseIsAuto { return "自动" }
        return model.modelName(hostId: hostId, viaHostId: viaHostId, agentId: bot.agentId, modelId: bot.modelId)
    }

    private var botRoutines: [BotRoutine] {
        bot?.routines ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            if let bot, let hosted {
                if bot.circuitBreaker.tripped {
                    circuitBreakerBanner(bot)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }

                if let notice = bot.lastNotice {
                    noticeBanner(notice, bot: bot)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }

                chatStream(bot: bot, hosted: hosted)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Theme.faint)
                    Text("未找到该助理")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.desk.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .enableSwipeBack()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let bot {
                composerBar(bot: bot)
            }
        }
        .task(id: owner?.usable == true ? owner?.id : nil) {
            await model.ensureAgentsLoaded(hostId: hostId, viaHostId: viaHostId)
        }
        .task(id: "\(isUsable)-\(hostId)-\(viaHostId ?? "")-\(effectiveMainSessionId ?? "")") {
            if let old = subscriptionLease {
                model.releaseSessionSubscription(old)
                subscriptionLease = nil
            }
            guard isUsable, let sid = effectiveMainSessionId, !sid.isEmpty else { return }
            let route = viaHostId
            subscriptionLease = model.acquireSessionSubscription(hostId: hostId, viaHostId: route, sessionId: sid)
            await model.loadSession(hostId: hostId, viaHostId: route, sessionId: sid)
        }
        .onAppear {
            model.rememberOpenedBot(hostId: hostId, botId: botId)
            syncEditFieldsIfNeeded()
            if let sid = bot?.mainSessionId, !sid.isEmpty {
                activeMainSessionId = sid
            }
        }
        .onDisappear {
            if let lease = subscriptionLease {
                subscriptionLease = nil
                Task { @MainActor in
                    model.releaseSessionSubscription(lease)
                }
            }
        }
        .onChange(of: bot?.mainSessionId) { _, newSid in
            if let newSid, !newSid.isEmpty, newSid != activeMainSessionId {
                activeMainSessionId = newSid
            }
        }
        .onChange(of: bot?.updatedAt) { _, _ in syncEditFieldsIfNeeded() }
        .sheet(item: $activeSheet) { sheet in
            if let bot, let hosted {
                inspectorSheetView(sheet, bot: bot, hosted: hosted)
            }
        }
        .sheet(isPresented: $showAssistantsList) {
            AssistantsListSheet(
                onSelectBot: { nextHostId, nextViaHostId, nextBotId in
                    showAssistantsList = false
                    switchAssistant(hostId: nextHostId, viaHostId: nextViaHostId, botId: nextBotId)
                },
                onOpenInbox: {
                    showAssistantsList = false
                    path.append(.inbox)
                }
            )
        }
        .sheet(isPresented: $showHandoffSheet) {
            handoffSheet
        }
        .sheet(isPresented: $showBaseSheet) {
            if let bot { baseSheet(bot) }
        }
    }

    private func baseSheet(_ bot: BotSummary) -> some View {
        AssistantBaseSheet(
            hostId: hostId, viaHostId: viaHostId, serverName: owner?.name ?? "服务器", bot: bot,
            agents: serverAgents, snapshot: model.botsSnapshot(hostId: hostId, viaHostId: viaHostId), editable: isUsable
        )
    }

    private func switchAssistant(hostId nextHostId: String, viaHostId nextViaHostId: String?, botId nextBotId: String) {
        model.rememberOpenedBot(hostId: nextHostId, botId: nextBotId)
        guard !isRootTab else { return }
        if nextHostId == hostId && nextBotId == botId { return }
        path.append(.bot(hostId: nextHostId, viaHostId: nextViaHostId, botId: nextBotId))
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            if !isRootTab {
                GlassCircleButton(systemName: "chevron.left", size: 40) {
                    if !path.isEmpty { path.removeLast() } else { dismiss() }
                }
            } else {
                Color.clear.frame(width: 40, height: 40)
            }

            Spacer(minLength: 4)

            if let bot {
                Menu {
                    if model.allBots.count > 1 {
                        ForEach(model.allBots) { item in
                            Button {
                                switchAssistant(hostId: item.hostId, viaHostId: item.viaHostId, botId: item.bot.id)
                            } label: {
                                if item.hostId == hostId && item.bot.id == bot.id {
                                    Label(item.bot.name, systemImage: "checkmark")
                                } else {
                                    Text(item.bot.name)
                                }
                            }
                        }
                        Divider()
                    }
                    Button {
                        path.append(.schedules(hostId: hostId))
                    } label: {
                        Label("管理服务器定时任务", systemImage: "calendar.badge.clock")
                    }
                    Button {
                        showAssistantsList = true
                    } label: {
                        Label("全部助理与模板", systemImage: "square.grid.2x2")
                    }
                } label: {
                    VStack(spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(bot.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Theme.ink3)
                        }
                        HStack(spacing: 5) {
                            Circle()
                                .fill(headerStatus.color)
                                .frame(width: 6, height: 6)
                            Text(headerStatus.label)
                                .lineLimit(1)
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bot.header.title")
            }

            Spacer(minLength: 4)

            if let bot {
                Menu {
                    Button {
                        activeSheet = .tasks
                    } label: {
                        Label("任务台账\(bot.workLedger.isEmpty ? "" : " (\(bot.workLedger.count))")", systemImage: "list.bullet.rectangle")
                    }
                    Button {
                        activeSheet = .drafts
                    } label: {
                        Label("草稿审批\(botPendingDrafts.isEmpty ? "" : " (\(botPendingDrafts.count))")", systemImage: "checkmark.seal")
                    }
                    if !botRoutines.isEmpty {
                        Button {
                            activeSheet = .routines
                        } label: {
                            Label("定时任务 (\(botRoutines.count))", systemImage: "clock.arrow.2.circlepath")
                        }
                    }
                    Button {
                        activeSheet = .memory
                    } label: {
                        Label("长期记忆 (\(bot.memory.count))", systemImage: "brain")
                    }
                    Button {
                        showBaseSheet = true
                    } label: {
                        Label("底座：\(baseLabel(bot))", systemImage: "cpu")
                    }
                    .disabled(serverAgents.isEmpty)
                    Button {
                        activeSheet = .config
                    } label: {
                        Label("人设与护栏", systemImage: "slider.horizontal.3")
                    }
                    Divider()
                    Button {
                        path.append(.schedules(hostId: hostId))
                    } label: {
                        Label("管理服务器定时任务", systemImage: "calendar.badge.clock")
                    }
                    Button {
                        showAssistantsList = true
                    } label: {
                        Label("全部助理与模板", systemImage: "square.grid.2x2")
                    }
                    Button {
                        startFreshChat(bot: bot)
                    } label: {
                        Label("开启新对话（保留记忆）", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(resettingChat || isMainRunning || !isUsable)
                    if !siblingBots.isEmpty {
                        Button {
                            handoffTargetHandle = siblingBots.first?.bot.handle ?? ""
                            showHandoffSheet = true
                        } label: {
                            Label("委派工单给其他分身", systemImage: "arrow.triangle.branch")
                        }
                    }
                    Button {
                        Task { await model.toggleBot(hostId: hostId, viaHostId: viaHostId, botId: bot.id, enabled: !bot.enabled) }
                    } label: {
                        Label(bot.enabled ? "暂停助理" : "启用助理", systemImage: bot.enabled ? "pause.circle" : "play.circle")
                    }
                    if bot.circuitBreaker.tripped {
                        Button {
                            Task { await model.resetBotBreaker(hostId: hostId, viaHostId: viaHostId, botId: bot.id) }
                        } label: {
                            Label("解除风控熔断", systemImage: "checkmark.shield")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        Task {
                            if await model.deleteBot(hostId: hostId, viaHostId: viaHostId, botId: bot.id), !isRootTab {
                                dismiss()
                            }
                        }
                    } label: {
                        Label("移除助理", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .glassCapsule(interactive: true)
                        .overlay(alignment: .topTrailing) {
                            if !botPendingDrafts.isEmpty {
                                Circle()
                                    .fill(Theme.attentionDot)
                                    .frame(width: 8, height: 8)
                                    .offset(x: -2, y: 2)
                            }
                        }
                }
                .accessibilityIdentifier("bot.header.menu")
            } else {
                Color.clear.frame(width: 40, height: 40)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func circuitBreakerBanner(_ bot: BotSummary) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 1) {
                Text("已触发风控熔断")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.dangerText)
                Text(bot.circuitBreaker.reason ?? "检测到平台风控信号，已自动暂停")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("解除") {
                Task { await model.resetBotBreaker(hostId: hostId, viaHostId: viaHostId, botId: bot.id) }
            }
            .buttonStyle(QuietButtonStyle(height: 28, radius: 9))
        }
        .padding(11)
        .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.dangerBorder, lineWidth: 0.6))
    }

    private func noticeBanner(_ notice: BotNotice, bot: BotSummary) -> some View {
        HStack(spacing: 9) {
            Image(systemName: notice.kind == "error" ? "exclamationmark.circle.fill" : "sparkles")
                .font(.system(size: 13.5))
                .foregroundStyle(notice.kind == "error" ? Theme.danger : Theme.primaryLabel)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(notice.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let sid = notice.sessionId, !sid.isEmpty {
                Button("查看") {
                    let route = model.resolveLedgerRoute(botHostId: hostId, botViaHostId: viaHostId, targetHostId: notice.targetHostId ?? "local")
                    path.append(.session(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid))
                }
                .buttonStyle(QuietButtonStyle(height: 26, radius: 8))
            }
            Button {
                Task { await model.clearBotNotice(hostId: hostId, viaHostId: viaHostId, botId: bot.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    // MARK: - Chat Stream (Isolated Equatable Subview + Anti-Jitter Scroll Coordinator)

    private func chatStream(bot: BotSummary, hosted: HostedBotItem) -> some View {
        let rawEntries = mainDetail?.entries ?? []
        let rows = BotChatRowModel.build(from: rawEntries, isMainRunning: isMainRunning)
        let runningToolTitle = rawEntries.last(where: { $0.kind == .tool && $0.status == "running" })?.title
        let projectId = mainDetail?.projectId
        let convKey = "\(hostId)|\(botId)|\(effectiveMainSessionId ?? "")"

        return BotChatTimelineView(
            conversationKey: convKey,
            rows: rows,
            isMainRunning: isMainRunning,
            runningToolTitle: runningToolTitle,
            scrollToBottomToken: scrollToBottomToken,
            canConfirmWrites: owner?.canConfirmWrites == true,
            effectiveMainSessionId: effectiveMainSessionId,
            onTapBackground: {
                composerFocused = false
                KeyboardHelper.dismiss()
            },
            onRefresh: {
                await model.refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
                if let sid = effectiveMainSessionId {
                    await model.loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sid)
                }
            },
            onOpenFile: { target, name in
                path.append(.file(
                    hostId: hosted.hostId,
                    viaHostId: hosted.viaHostId,
                    target: RemoteFileMeta.target(for: target, projectId: projectId),
                    name: name
                ))
            },
            onRespondPermission: { sid, entry, decision in
                Task { _ = await model.respondPermission(hostId: hostId, viaHostId: viaHostId, sessionId: sid, entry: entry, decision: decision) }
            },
            emptyStage: {
                welcomeStage(bot: bot)
                    .padding(.top, botPendingDrafts.isEmpty && !hasGoogleNeed && !needsAccount ? 36 : 12)
            },
            footerCards: {
                if needsAccount {
                    accountCard(bot: bot)
                }
                if hasGoogleNeed {
                    googleSignInCard
                }
                ForEach(botPendingDrafts) { item in
                    inlineDraftCard(item)
                }
            }
        )
    }

    private func welcomeStage(bot: BotSummary) -> some View {
        let accent = Color(hex: bot.accentColorHex)
        return VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(accent)
                Image(systemName: bot.iconName)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 60, height: 60)

            VStack(spacing: 6) {
                Text("嗨，我是\(bot.name)")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("想到什么直接说。邮件、日程、查资料、写代码、做文档，都可以。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
            }

            VStack(spacing: 8) {
                ForEach(Self.defaultSuggestions, id: \.self) { suggestion in
                    Button {
                        Haptics.tap()
                        sendText(suggestion, bot: bot)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Text(suggestion)
                                .font(.system(size: 13.5))
                                .foregroundStyle(Theme.ink)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .disabled(sending || !isUsable || !bot.enabled || bot.circuitBreaker.tripped)
                }
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private func accountCard(bot: BotSummary) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "key.fill", color: Theme.primaryLabel, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(bot.baseIsAuto ? "还差一步：给底座配一个账号" : "服务器上的 \(model.agentName(hostId: hostId, viaHostId: viaHostId, agentId: bot.agentId)) 还没有账号")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("在电脑的「助理」页点「去设置」，填一个 API Key 就能用")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 0)
        }
        .surfaceCard(radius: 16, padding: 14)
        .accessibilityIdentifier("bot.accountCard")
    }

    private var googleSignInCard: some View {
        HStack(alignment: .top, spacing: 12) {
            IconTile(systemName: "envelope.fill", color: Theme.primaryLabel, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text("Gmail 和日历")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("登录一次，以后都能用")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink2)
                HStack(spacing: 5) {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 11.5))
                    Text("请在电脑上点登录")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Theme.ink3)
                .padding(.top, 2)
            }
            Spacer(minLength: 4)
        }
        .surfaceCard(radius: 16, padding: 14)
        .accessibilityIdentifier("bot.googleSignInCard")
    }

    @ViewBuilder
    private func inlineDraftCard(_ item: HostedDraftItem) -> some View {
        if item.draft.isEmail {
            emailDraftCard(item)
        } else {
            genericDraftCard(item)
        }
    }

    private func emailDraftCard(_ item: HostedDraftItem) -> some View {
        let isEditing = editingDraftId == item.id
        let isBusy = busyDraftId == item.id
        let displayedBody = draftEdits[item.id] ?? item.draft.content
        let recipients = item.draft.email?.to?.filter { !$0.isEmpty } ?? []
        let ccList = item.draft.email?.cc?.filter { !$0.isEmpty } ?? []

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "envelope.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.primaryLabel)
                Text(item.draft.title.isEmpty ? "发送邮件" : item.draft.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Spacer(minLength: 4)
            }

            if !recipients.isEmpty || !ccList.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    if !recipients.isEmpty {
                        Text("收件人：\(recipients.joined(separator: "、"))")
                    }
                    if !ccList.isEmpty {
                        Text("抄送：\(ccList.joined(separator: "、"))")
                    }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink3)
                .lineLimit(2)
            }

            if isEditing {
                TextEditor(text: Binding(
                    get: { draftEdits[item.id] ?? item.draft.content },
                    set: { draftEdits[item.id] = $0 }
                ))
                .font(.system(size: 14))
                .frame(minHeight: 110)
                .padding(6)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(displayedBody)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let errorText = draftErrors[item.id] {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                    Text(errorText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.dangerText)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    resolveDraft(item, decision: "approve")
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.mini).tint(Theme.onInkFill)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("发送").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(InkButtonStyle(height: 36, radius: 11))
                .disabled(isBusy)

                Button {
                    if isEditing {
                        editingDraftId = nil
                    } else {
                        if draftEdits[item.id] == nil {
                            draftEdits[item.id] = item.draft.content
                        }
                        editingDraftId = item.id
                    }
                } label: {
                    Text(isEditing ? "完成" : "修改").frame(maxWidth: .infinity)
                }
                .buttonStyle(QuietButtonStyle(height: 36, radius: 11))
                .disabled(isBusy)

                Button {
                    resolveDraft(item, decision: "reject")
                } label: {
                    Text("不发").frame(maxWidth: .infinity)
                }
                .buttonStyle(QuietButtonStyle(height: 36, radius: 11))
                .disabled(isBusy)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.9))
        .accessibilityIdentifier("bot.emailDraftCard")
    }

    private func genericDraftCard(_ item: HostedDraftItem) -> some View {
        let isEditing = editingDraftId == item.id
        let isBusy = busyDraftId == item.id
        let displayedBody = draftEdits[item.id] ?? item.draft.content

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("待审批草稿")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.attentionText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Theme.attentionTint, in: Capsule())
                Text(item.draft.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer()
                Button(isEditing ? "完成" : "微调") {
                    if isEditing {
                        editingDraftId = nil
                    } else {
                        if draftEdits[item.id] == nil {
                            draftEdits[item.id] = item.draft.content
                        }
                        editingDraftId = item.id
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.primaryLabel)
                .disabled(isBusy)
            }

            if isEditing {
                TextEditor(text: Binding(
                    get: { draftEdits[item.id] ?? item.draft.content },
                    set: { draftEdits[item.id] = $0 }
                ))
                .font(.system(size: 13.5))
                .frame(minHeight: 110)
                .padding(6)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(displayedBody)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.ink2)
            }

            if let errorText = draftErrors[item.id] {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                    Text(errorText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.dangerText)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    resolveDraft(item, decision: "reject")
                } label: {
                    Text("驳回").frame(maxWidth: .infinity)
                }
                .buttonStyle(QuietButtonStyle(height: 33, radius: 10))
                .disabled(isBusy)
                Button {
                    resolveDraft(item, decision: "approve")
                } label: {
                    if isBusy {
                        ProgressView().controlSize(.mini).tint(Theme.primaryLabel)
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("批准通过").frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 33, radius: 10))
                .disabled(isBusy)
            }
        }
        .padding(13)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.9))
    }

    // MARK: - Simplified Bottom Composer (＋ / 想让我做什么？ / 底座 / 发送)

    private func composerBar(bot: BotSummary) -> some View {
        let canSend = !(promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.files.isEmpty)
            && files.progress == nil && isUsable && bot.enabled && !bot.circuitBreaker.tripped

        return VStack(spacing: 0) {
            VStack(spacing: 6) {
                if let target = owner {
                    FileDraftStatus(draft: files, target: target)
                        .padding(.horizontal, 14)
                        .sheet(isPresented: $files.inbox) {
                            DeviceInboxView(target: target) { files.add($0, on: target) }
                        }
                }

                HStack(alignment: .bottom, spacing: 8) {
                    if let target = owner {
                        Menu {
                            Button { files.filePicker = true } label: { Label("添加文件", systemImage: "doc") }
                                .disabled(!target.canConfirmWrites)
                            Button { files.photoPicker = true } label: { Label("从相册选择", systemImage: "photo") }
                                .disabled(!target.canConfirmWrites)
                            Button { files.inbox = true } label: { Label("从设备收件箱选择", systemImage: "tray") }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.ink2)
                                .frame(width: 34, height: 34)
                                .background(Theme.subtle, in: Circle())
                        }
                        .disabled(!isUsable || !target.usable || sending || files.files.count >= 6 || files.progress != nil)
                        .accessibilityLabel("添加附件")
                    }

                    TextField("想让我做什么？", text: $promptDraft, axis: .vertical)
                        .lineLimit(1...5)
                        .font(.system(size: 15.5))
                        .foregroundStyle(Theme.ink)
                        .focused($composerFocused)
                        .padding(.vertical, 7)
                        .accessibilityIdentifier("bot.composer")

                    if composerFocused {
                        Button {
                            Haptics.select()
                            composerFocused = false
                            KeyboardHelper.dismiss()
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 32, height: 34)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("收起键盘")
                    }

                    Button {
                        Haptics.tap()
                        composerFocused = false
                        KeyboardHelper.dismiss()
                        showBaseSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            if bot.baseIsAuto {
                                Image(systemName: "cpu").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink2)
                            } else {
                                AgentMark(agentId: bot.agentId, size: 14)
                            }
                            Text(baseLabel(bot))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                                .frame(maxWidth: 92)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(serverAgents.isEmpty)
                    .accessibilityLabel("底座：\(baseLabel(bot))")
                    .accessibilityIdentifier("bot.baseButton")

                    if isMainRunning, let sid = effectiveMainSessionId {
                        Button {
                            composerFocused = false
                            KeyboardHelper.dismiss()
                            Task { await model.cancel(hostId: hostId, viaHostId: viaHostId, sessionId: sid) }
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Theme.ink, in: Circle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            sendText(promptDraft, bot: bot)
                        } label: {
                            if sending {
                                ProgressView().controlSize(.mini).tint(.white)
                                    .frame(width: 34, height: 34)
                                    .background(Theme.orange, in: Circle())
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .background(canSend ? Theme.orange : Theme.faint, in: Circle())
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(sending || !canSend)
                        .accessibilityLabel("发送")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(Theme.composerCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .onChange(of: owner?.id) { _, _ in files.reset() }
        .onDisappear { files.cancel() }
        .background(
            LinearGradient(colors: [Theme.desk.opacity(0), Theme.desk.opacity(0.96), Theme.desk], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    // MARK: - Inspector Sheets (Tasks / Config / Memory / Drafts / Routines)

    private func inspectorSheetView(_ sheet: InspectorSheet, bot: BotSummary, hosted: HostedBotItem) -> some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    switch sheet {
                    case .tasks:
                        tasksSheetContent(bot: bot, hosted: hosted)
                    case .config:
                        configSheetContent(bot: bot)
                    case .memory:
                        memorySheetContent(bot: bot)
                    case .drafts:
                        draftsSheetContent
                    case .routines:
                        routinesSheetContent(bot: bot)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk)
            .navigationTitle(sheet.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { activeSheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func tasksSheetContent(bot: BotSummary, hosted: HostedBotItem) -> some View {
        if bot.workLedger.isEmpty {
            Text("暂无后台 / 跨机 / 定时任务记录")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else {
            ForEach(bot.workLedger) { job in
                let route = model.resolveLedgerRoute(botHostId: hosted.hostId, botViaHostId: hosted.viaHostId, targetHostId: job.targetHostId)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(job.statusLabel)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(statusForeground(job.status))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(statusBackground(job.status), in: Capsule())
                        Text(job.targetHostName)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                        Spacer()
                        Text(Format.relative(job.updatedAt))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                    Text(job.prompt)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if !job.summary.isEmpty {
                        Text(job.summary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink2)
                    }
                    if let sid = job.sessionId, !sid.isEmpty {
                        Button("打开执行对话") {
                            activeSheet = nil
                            path.append(.session(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid))
                        }
                        .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                    }
                    if let artifacts = job.artifacts, !artifacts.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(artifacts, id: \.self) { rel in
                                    Button((rel as NSString).lastPathComponent) {
                                        activeSheet = nil
                                        path.append(.file(hostId: route.hostId, viaHostId: route.viaHostId, target: rel, name: (rel as NSString).lastPathComponent))
                                    }
                                    .buttonStyle(PrimaryTintButtonStyle(height: 28, radius: 9))
                                }
                            }
                        }
                    }
                }
                .surfaceCard(radius: 15, padding: 12)
            }
        }
    }

    private func configSheetContent(bot: BotSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("名称", text: $editName).textFieldStyle(.roundedBorder)
                TextField("简介", text: $editDescription).textFieldStyle(.roundedBorder)
                Picker("权限上限", selection: $editPermission) {
                    Text("只读分析").tag(PermissionMode.readonly)
                    Text("写入确认").tag(PermissionMode.confirmWrites)
                    if owner?.hasFullAccess == true || editPermission == .full { Text("完全访问").tag(PermissionMode.full) }
                }
                Stepper("每小时上限：\(editMaxHour) 次", value: $editMaxHour, in: 1...200)
                Stepper("每日上限：\(editMaxDay) 次", value: $editMaxDay, in: 1...1000, step: 5)
            }
            .surfaceCard(radius: 15, padding: 13)

            VStack(alignment: .leading, spacing: 6) {
                Text("角色指令 (ROLE.md)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                TextEditor(text: $editRoleMarkdown)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(minHeight: 160)
                    .padding(6)
                    .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .surfaceCard(radius: 15, padding: 13)

            Button(savingConfig ? "保存中…" : "保存人设与护栏") { saveConfig(bot: bot) }
                .buttonStyle(PrimaryTintButtonStyle(height: 42, radius: 12))
                .frame(maxWidth: .infinity)
                .disabled(savingConfig || !isUsable)
        }
    }

    private func memorySheetContent(bot: BotSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("聊天中直接说“记住…”也会自动沉淀到这里。")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink3)
            Picker("分类", selection: $newMemoryCategory) {
                Text("风格").tag("style")
                Text("规则").tag("rule")
                Text("线索").tag("lead")
                Text("事实").tag("fact")
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                TextField("添加长期记忆…", text: $newMemoryText)
                    .textFieldStyle(.roundedBorder)
                Button("写入") {
                    let txt = newMemoryText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !txt.isEmpty else { return }
                    newMemoryText = ""
                    Task { await model.addBotMemory(hostId: hostId, viaHostId: viaHostId, botId: bot.id, text: txt, category: newMemoryCategory) }
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 36, radius: 10))
                .disabled(newMemoryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !isUsable)
            }
            ForEach(bot.memory) { m in
                HStack(alignment: .top, spacing: 8) {
                    Text(m.categoryLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.primaryLabel)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.primaryFill, in: Capsule())
                    Text(m.text)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Button {
                        Task { await model.deleteBotMemory(hostId: hostId, viaHostId: viaHostId, botId: bot.id, memoryId: m.id) }
                    } label: {
                        Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                    }
                    .buttonStyle(.plain)
                }
                .surfaceCard(radius: 13, padding: 11)
            }
        }
    }

    @ViewBuilder
    private func routinesSheetContent(bot: BotSummary) -> some View {
        let routines = bot.routines ?? []
        if routines.isEmpty {
            Text("暂无定时任务")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else {
            ForEach(routines) { routine in
                let isBusy = busyRoutineIds.contains(routine.id)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(routine.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text(routine.scheduleText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { routine.enabled },
                        set: { nextEnabled in
                            busyRoutineIds.insert(routine.id)
                            Task {
                                await model.toggleBotRoutine(hostId: hostId, viaHostId: viaHostId, botId: bot.id, routineId: routine.id, enabled: nextEnabled)
                                busyRoutineIds.remove(routine.id)
                            }
                        }
                    ))
                    .labelsHidden()
                    .tint(Theme.online)
                    .disabled(isBusy || !isUsable)

                    Button {
                        busyRoutineIds.insert(routine.id)
                        Task {
                            await model.deleteBotRoutine(hostId: hostId, viaHostId: viaHostId, botId: bot.id, routineId: routine.id)
                            busyRoutineIds.remove(routine.id)
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || !isUsable)
                    .accessibilityLabel("删除定时任务 \(routine.title)")
                }
                .surfaceCard(radius: 13, padding: 12)
            }
        }
    }

    @ViewBuilder
    private var draftsSheetContent: some View {
        if botPendingDrafts.isEmpty {
            Text("当前没有待审批草稿")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
        } else {
            ForEach(botPendingDrafts) { item in
                inlineDraftCard(item)
            }
        }
    }

    private var handoffSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    CardSection(title: "委派给") {
                        ForEach(Array(siblingBots.enumerated()), id: \.element.id) { i, item in
                            let on = item.bot.handle == handoffTargetHandle
                            if i > 0 { RowDivider(inset: 64) }
                            Button { Haptics.select(); handoffTargetHandle = item.bot.handle } label: {
                                CardRow(title: item.bot.name, detail: "@\(item.bot.handle)") {
                                    IconTile(systemName: item.bot.iconName, color: Color(hex: item.bot.accentColorHex))
                                } trail: {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(on ? Theme.ink : Theme.faint)
                                }
                            }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    CardSection(title: "任务内容") {
                        TextEditor(text: $handoffPrompt).font(.system(size: 15)).scrollContentBackground(.hidden).frame(minHeight: 130).padding(10)
                    }
                }.padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("委派工单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { showHandoffSheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(handoffBusy ? "发送中…" : "确认") {
                        let txt = handoffPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !handoffTargetHandle.isEmpty, !txt.isEmpty else { return }
                        handoffBusy = true
                        Task {
                            do {
                                _ = try await model.handoffBot(hostId: hostId, viaHostId: viaHostId, fromBotId: botId, toBotHandle: handoffTargetHandle, prompt: txt)
                                showHandoffSheet = false
                                handoffPrompt = ""
                            } catch {
                                model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
                            }
                            handoffBusy = false
                        }
                    }
                    .disabled(handoffBusy || handoffTargetHandle.isEmpty || handoffPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Actions & Helpers

    private func sendText(_ raw: String, bot: BotSummary) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !files.files.isEmpty,
              files.route == nil || files.route == owner?.id,
              files.progress == nil,
              !sending,
              isUsable,
              bot.enabled,
              !bot.circuitBreaker.tripped else { return }
        let viaHostId = self.viaHostId
        composerFocused = false
        KeyboardHelper.dismiss()
        scrollToBottomToken &+= 1
        sending = true
        Haptics.impact()
        Task {
            do {
                let res = try await model.sendBotChat(
                    hostId: hostId,
                    viaHostId: viaHostId,
                    botId: bot.id,
                    text: text,
                    attachmentIds: files.files.map(\.id),
                    targetHostId: "local",
                    background: false
                )
                files.reset()
                if promptDraft == raw { promptDraft = "" }
                if res.mode == "main_chat", let sid = res.sessionId, !sid.isEmpty {
                    activeMainSessionId = sid
                    await model.loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sid)
                } else if res.queued != true, let sid = res.sessionId, !sid.isEmpty {
                    let route = model.resolveLedgerRoute(botHostId: hostId, botViaHostId: viaHostId, targetHostId: res.targetHostId ?? "local")
                    path.append(.session(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid))
                }
            } catch {
                model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            }
            sending = false
        }
    }

    private func startFreshChat(bot: BotSummary) {
        resettingChat = true
        Task {
            do {
                let sid = try await model.resetBotMainChat(hostId: hostId, viaHostId: viaHostId, botId: bot.id)
                activeMainSessionId = sid
                await model.loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sid)
            } catch {
                model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            }
            resettingChat = false
        }
    }

    private func resolveDraft(_ item: HostedDraftItem, decision: String) {
        busyDraftId = item.id
        draftErrors[item.id] = nil
        let edited = draftEdits[item.id]
        Task {
            let err = await model.resolveBotDraftError(
                hostId: item.hostId,
                viaHostId: item.viaHostId,
                draftId: item.draft.id,
                decision: decision,
                editedContent: edited,
                isEmail: item.draft.isEmail
            )
            if let err {
                draftErrors[item.id] = err
            } else {
                draftErrors[item.id] = nil
                draftEdits[item.id] = nil
                if editingDraftId == item.id { editingDraftId = nil }
            }
            busyDraftId = nil
        }
    }

    private func syncEditFieldsIfNeeded() {
        guard let bot, bot.updatedAt != loadedBotUpdatedAt else { return }
        loadedBotUpdatedAt = bot.updatedAt
        editName = bot.name
        editDescription = bot.description
        editRoleMarkdown = bot.roleMarkdown
        editPermission = PermissionMode(rawValue: bot.permissionCeiling) ?? .confirmWrites
        editMaxHour = bot.rateLimits.maxActionsPerHour
        editMaxDay = bot.rateLimits.maxActionsPerDay
    }

    private func saveConfig(bot: BotSummary) {
        savingConfig = true
        let params: [String: JSONValue] = [
            "id": .string(bot.id),
            "handle": .string(bot.handle),
            "name": .string(editName.trimmingCharacters(in: .whitespacesAndNewlines)),
            "description": .string(editDescription.trimmingCharacters(in: .whitespacesAndNewlines)),
            "roleMarkdown": .string(editRoleMarkdown),
            "permissionCeiling": .string(editPermission.rawValue),
            "rateLimits": .object([
                "maxActionsPerHour": .number(Double(editMaxHour)),
                "maxActionsPerDay": .number(Double(editMaxDay)),
                "cooldownSec": .number(Double(bot.rateLimits.cooldownSec)),
            ]),
        ]
        Task {
            _ = await model.saveBot(hostId: hostId, viaHostId: viaHostId, params: params)
            savingConfig = false
        }
    }

    private func statusForeground(_ status: String) -> Color {
        switch status {
        case "running": return Theme.attentionText
        case "queued": return Theme.warning
        case "waiting_approval": return Theme.attentionText
        case "failed": return Theme.danger
        default: return Theme.ok
        }
    }

    private func statusBackground(_ status: String) -> Color {
        switch status {
        case "running": return Theme.attentionTint
        case "queued": return Theme.warningTint
        case "waiting_approval": return Theme.attentionTint
        case "failed": return Theme.dangerTint
        default: return Theme.okTint
        }
    }
}

// MARK: - Base (agent + model the assistant runs on)

/// 助理的底座：自动，或指定服务器上的一个智能体和模型。点一下就保存。
struct AssistantBaseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let viaHostId: String?
    let serverName: String
    let bot: BotSummary
    let agents: [AgentInfo]
    let snapshot: BotsSnapshot?
    let editable: Bool

    @State private var auto = true
    @State private var agentId = ""
    @State private var modelId = ""
    @State private var effort: String?
    @State private var saving: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CardSection {
                        row(title: "自动", note: "用服务器上有账号、有额度的那个", active: auto) {
                            Image(systemName: "cpu").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.ink2)
                        } action: {
                            auto = true
                            save()
                        }
                        .accessibilityIdentifier("base.auto")
                        ForEach(agents) { agent in
                            RowDivider(inset: 52)
                            row(title: agent.name, note: snapshot?.signedOut(agent.id) == true ? "还没有账号，在电脑上配置" : nil,
                                active: !auto && agent.id == agentId) {
                                AgentMark(agentId: agent.id, size: 18)
                            } action: {
                                if auto || agentId != agent.id {
                                    agentId = agent.id
                                    modelId = agent.defaultModel
                                    effort = agent.model(agent.defaultModel)?.defaultEffort
                                }
                                auto = false
                                save()
                            }
                            .accessibilityIdentifier("base.\(agent.id)")
                        }
                    }
                    if !auto, agents.contains(where: { $0.id == agentId }) {
                        ModelPickerPopover(
                            agents: agents, selectedAgentId: $agentId, selectedModelId: $modelId, selectedEffort: $effort,
                            onApply: save, onDismiss: { dismiss() }
                        )
                        .id(agentId)
                    }
                }
                .padding(16)
                .disabled(!editable)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("底座")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear(perform: reset)
    }

    private func row(title: String, note: String?, active: Bool, @ViewBuilder icon: () -> some View, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            action()
        } label: {
            HStack(spacing: 12) {
                icon().frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15.5, weight: active ? .semibold : .regular)).foregroundStyle(Theme.ink)
                    if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.ink3) }
                }
                Spacer(minLength: 6)
                if active { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.ink) }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func reset() {
        auto = bot.baseIsAuto
        agentId = bot.agentId
        modelId = bot.modelId
        effort = bot.effort
    }

    /// 逐个保存，后点的一定最后生效。
    private func save() {
        var params: [String: JSONValue] = ["id": .string(bot.id), "agentAuto": .bool(auto)]
        if !auto {
            params["agentId"] = .string(agentId)
            params["modelId"] = .string(modelId)
            params["effort"] = effort.map(JSONValue.string) ?? .null
        }
        let previous = saving
        saving = Task {
            await previous?.value
            if await model.saveBot(hostId: hostId, viaHostId: viaHostId, params: params, toast: "底座已更新") == nil { reset() }
        }
    }
}
