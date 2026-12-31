import SwiftUI

/// 「助理」Tab 主入口。助理只住在云服务器上：
/// - 有助理时直接进入主助理对话（上次打开 → 在线服务器上的第一个 → 第一个）；
/// - 服务器上还没有助理时，自动用 `assistant` 模板创建并进入对话；
/// - 没有服务器时，说明在电脑上添加；未配对任何设备时引导配对。
struct BotsView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    let onOpenInbox: () -> Void
    var onAddComputer: () -> Void = {}

    @State private var autoCreating = false
    @State private var autoCreateFailed = false
    @State private var showAssistantList = false

    private var mainBot: HostedBotItem? { model.mainAssistant }

    var body: some View {
        Group {
            if let main = mainBot {
                BotDetailView(
                    hostId: main.hostId,
                    initialViaHostId: main.viaHostId,
                    botId: main.bot.id,
                    path: $path,
                    isRootTab: true
                )
                .id("\(main.hostId):\(main.bot.id)")
            } else {
                emptyRootView
            }
        }
        .task(id: autoCreateTriggerKey) {
            await autoCreateDefaultIfNeeded()
        }
        .sheet(isPresented: $showAssistantList) {
            AssistantsListSheet(
                onSelectBot: { hostId, _, botId in
                    model.rememberOpenedBot(hostId: hostId, botId: botId)
                    showAssistantList = false
                },
                onOpenInbox: {
                    showAssistantList = false
                    onOpenInbox()
                }
            )
        }
    }

    private var autoCreateTriggerKey: String {
        let count = model.allBots.count
        let loaded = model.allOnlineHostsLoadedBots
        let host = model.preferredAutoCreateBotHost?.hostId ?? ""
        return "\(count)-\(loaded)-\(host)"
    }

    private func autoCreateDefaultIfNeeded() async {
        guard model.allBots.isEmpty,
              !autoCreating,
              !autoCreateFailed,
              model.allOnlineHostsLoadedBots,
              let host = model.preferredAutoCreateBotHost else {
            return
        }
        autoCreating = true
        let created = await model.createBotFromTemplate(hostId: host.hostId, viaHostId: host.viaHostId, templateId: "assistant")
        autoCreating = false
        if let created {
            model.rememberOpenedBot(hostId: host.hostId, botId: created.id)
        } else {
            autoCreateFailed = true
        }
    }

    private var emptyRootView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("助理")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    if !model.assistantServers.isEmpty {
                        Button {
                            Haptics.tap()
                            showAssistantList = true
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 40, height: 40)
                                .glassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("全部助理与模板")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                if model.hosts.isEmpty {
                    Button {
                        Haptics.tap()
                        onAddComputer()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.primaryLabel)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("先配对电脑或云服务器")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                Text("助理住在云服务器上，扫码连上就能用")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.ink3)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .surfaceCard(radius: 14, padding: 12)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                } else if model.anyConnected && model.assistantServers.isEmpty {
                    noServerCard
                        .padding(.horizontal, 16)
                } else if autoCreating || (model.assistantServers.contains(where: \.usable) && !model.allOnlineHostsLoadedBots) {
                    HStack(spacing: 10) {
                        SquareSpinner(size: 14, tint: Theme.ink3)
                        Text(autoCreating ? "正在准备你的助理…" : "正在加载助理…")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 64)
                } else if !model.assistantServers.contains(where: \.usable) {
                    offlineHintCard
                        .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 12) {
                        Text(model.preferredAutoCreateBotHost == nil ? "这台手机对服务器只有查看权限，创建助理需要写入确认权限" : "未能自动创建默认助理")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink2)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 10) {
                            if model.preferredAutoCreateBotHost != nil {
                                Button("重试") {
                                    autoCreateFailed = false
                                    Task { await autoCreateDefaultIfNeeded() }
                                }
                                .buttonStyle(PrimaryTintButtonStyle(height: 38, radius: 12))
                            }
                            Button("浏览模板") {
                                showAssistantList = true
                            }
                            .buttonStyle(QuietButtonStyle(height: 38, radius: 12))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .surfaceCard(radius: 18, padding: 18)
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 36)
        }
        .background(Theme.desk.ignoresSafeArea())
        .refreshable {
            autoCreateFailed = false
            await model.refreshAll()
        }
    }

    private var noServerCard: some View {
        VStack(spacing: 10) {
            IconTile(systemName: "cloud.fill", color: Theme.primaryLabel, size: 48)
            Text("助理住在云服务器上")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("在电脑上打开「助理」，点「添加服务器」。装好后这里会自动出现。")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .surfaceCard(radius: 18, padding: 20)
        .accessibilityIdentifier("bots.noServer")
    }

    private var offlineHintCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("现在连不上服务器")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("连上以后就能继续和助理对话。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
            }
            Spacer(minLength: 4)
            Button("重连") { model.reconnectAll() }
                .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Theme.warningTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.warning.opacity(0.22), lineWidth: 0.5))
    }
}

// MARK: - Assistants & Templates Sheet (reachable from Title Menu / ••• Menu)

struct AssistantsListSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onSelectBot: (String, String?, String) -> Void
    var onOpenInbox: (() -> Void)? = nil

    @State private var busyTemplateId: String?
    @State private var busyDraftId: String?
    @State private var showCreateSheet = false
    @State private var selectedTargetHostId: String = ""

    private var bots: [HostedBotItem] { model.allBots }
    private var pendingDrafts: [HostedDraftItem] { model.allPendingDrafts }

    private var creationHosts: [ControlTarget] {
        model.assistantServers.filter { $0.usable && $0.canConfirmWrites }
    }
    private var defaultHostForCreation: ControlTarget? {
        if !selectedTargetHostId.isEmpty {
            return creationHosts.first { $0.hostId == selectedTargetHostId }
        }
        return creationHosts.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !pendingDrafts.isEmpty {
                        pendingDraftsSection
                    }

                    if !bots.isEmpty {
                        activeBotsSection
                    }

                    if !model.botTemplates.isEmpty {
                        templatesSection
                    }
                }
                .padding(.vertical, 16)
                .padding(.bottom, 24)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("全部助理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        showCreateSheet = true
                    } label: {
                        Label("新建", systemImage: "plus")
                    }
                    .disabled(defaultHostForCreation == nil)
                }
            }
            .refreshable { await model.refreshAll() }
            .sheet(isPresented: $showCreateSheet) {
                CreateCustomBotSheet(initialTarget: defaultHostForCreation) { hostId, viaHostId, botId in
                    showCreateSheet = false
                    onSelectBot(hostId, viaHostId, botId)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var pendingDraftsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(Theme.attentionDot).frame(width: 7, height: 7)
                Text("待审批草稿")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(pendingDrafts.count)")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.attentionText)
                Spacer()
                if let onOpenInbox {
                    Button("全部") { onOpenInbox() }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(pendingDrafts) { item in
                        draftApprovalCard(item)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func draftApprovalCard(_ item: HostedDraftItem) -> some View {
        let isBusy = busyDraftId == item.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(item.draft.botName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.primaryLabel)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Theme.primaryFill, in: Capsule())
                Text("· \(item.draft.actionLabel)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                Spacer(minLength: 4)
                Text(Format.relative(item.draft.createdAt))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
            }

            Text(item.draft.title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)

            Text(item.draft.content)
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink2)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button {
                    resolveDraft(item, decision: "approve")
                } label: {
                    if isBusy {
                        SquareSpinner(size: 12, tint: Theme.primaryLabel)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label(item.draft.isEmail ? "发送" : "批准", systemImage: item.draft.isEmail ? "paperplane" : "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 32, radius: 10))
                .disabled(isBusy)

                Button {
                    resolveDraft(item, decision: "reject")
                } label: {
                    Text(item.draft.isEmail ? "不发" : "驳回")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(QuietButtonStyle(height: 32, radius: 10))
                .disabled(isBusy)
            }
        }
        .padding(14)
        .frame(width: 286, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.9))
    }

    private var activeBotsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("我的助理")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(bots.count)")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.faint)
                Spacer()
            }
            .padding(.horizontal, 20)

            VStack(spacing: 10) {
                ForEach(bots) { item in
                    botCard(item)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func botCard(_ item: HostedBotItem) -> some View {
        let bot = item.bot
        let accent = Color(hex: bot.accentColorHex)
        let running = (bot.runningCount ?? 0) > 0
        let tripped = bot.circuitBreaker.tripped
        let isCurrent = model.mainAssistant?.id == item.id

        return Button {
            Haptics.tap()
            onSelectBot(item.hostId, item.viaHostId, bot.id)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(accent.opacity(bot.enabled ? 0.14 : 0.06))
                        Image(systemName: bot.iconName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(bot.enabled ? accent : Theme.faint)
                    }
                    .frame(width: 42, height: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(bot.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if isCurrent {
                                Text("当前")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Theme.subtle, in: Capsule())
                            }
                            Spacer(minLength: 4)
                            if !bot.enabled {
                                Text("已暂停")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.subtle, in: Capsule())
                            } else if tripped {
                                Text("风控熔断")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.danger)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.dangerTint, in: Capsule())
                            } else if running {
                                Text("执行中")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Theme.attentionText)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.attentionTint, in: Capsule())
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Theme.faint)
                            }
                        }

                        Text(bot.description.isEmpty ? "自定义个人助理" : bot.description)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 7) {
                    HStack(spacing: 4) {
                        HostGlyph(platform: item.hostPlatform, size: 10)
                        Text(item.hostName).lineLimit(1)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.subtle, in: Capsule())

                    Spacer(minLength: 4)

                    Text("今日 \(bot.stats.todayRuns)/\(bot.rateLimits.maxActionsPerDay)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.ink3)
                }
            }
            .surfaceCard(radius: 20, padding: 15)
            .opacity(bot.enabled ? 1 : 0.72)
        }
        .buttonStyle(.plain)
    }

    private var templatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(bots.isEmpty ? "从模板创建" : "更多模板")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if creationHosts.count > 1 {
                    Menu {
                        ForEach(creationHosts) { target in
                            Button {
                                selectedTargetHostId = target.hostId
                            } label: {
                                if target.hostId == defaultHostForCreation?.hostId {
                                    Label(target.name, systemImage: "checkmark")
                                } else {
                                    Text(target.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(defaultHostForCreation?.name ?? "服务器离线，请重选")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink2)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.ink3)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.subtle, in: Capsule())
                    }
                }
            }
            .padding(.horizontal, 20)

            CardSection {
                ForEach(Array(model.botTemplates.enumerated()), id: \.element.id) { i, tpl in
                    if i > 0 { RowDivider(inset: 72) }
                    templateRow(tpl)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func templateRow(_ tpl: BotTemplate) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(systemName: tpl.iconName, color: Color(hex: tpl.accentColorHex), size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(tpl.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(tpl.description).font(.system(size: 13)).foregroundStyle(Theme.ink3).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button { hireTemplate(tpl) } label: {
                if busyTemplateId == tpl.id { SquareSpinner(size: 13, tint: Theme.ink3) } else { Text("创建") }
            }
            .buttonStyle(PillButtonStyle())
            .disabled(busyTemplateId != nil || defaultHostForCreation == nil)
            .accessibilityLabel("创建\(tpl.name)")
        }
        .padding(14)
    }

    private func hireTemplate(_ tpl: BotTemplate) {
        guard let host = defaultHostForCreation else {
            model.showToast(icon: "wifi.slash", text: "服务器现在连不上", isError: true)
            return
        }
        busyTemplateId = tpl.id
        Haptics.impact()
        Task {
            if let bot = await model.createBotFromTemplate(hostId: host.hostId, viaHostId: host.viaHostId, templateId: tpl.id) {
                onSelectBot(host.hostId, host.viaHostId, bot.id)
            }
            busyTemplateId = nil
        }
    }

    private func resolveDraft(_ item: HostedDraftItem, decision: String) {
        busyDraftId = item.id
        Haptics.impact()
        Task {
            _ = await model.resolveBotDraft(hostId: item.hostId, viaHostId: item.viaHostId, draftId: item.draft.id, decision: decision, isEmail: item.draft.isEmail)
            busyDraftId = nil
        }
    }
}

// MARK: - Create Custom Bot Sheet

struct CreateCustomBotSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialTarget: ControlTarget?
    let onCreated: (String, String?, String) -> Void

    @State private var hostId: String = ""
    @State private var name: String = ""
    @State private var handle: String = ""
    @State private var description: String = ""
    @State private var permissionCeiling: PermissionMode = .confirmWrites
    @State private var roleMarkdown: String = "# 角色职责\n- 根据任务编写和测试代码、通过已授权的 MCP 分析自媒体账号，或制作 PPT 和文档。\n- 对外发布或修改账号前先向我确认。将交付文件放在工作目录的 exports/ 中，回复文件路径。"
    @State private var saving = false

    private var usableTargets: [ControlTarget] { model.assistantServers.filter { $0.usable && $0.canConfirmWrites } }
    private var selectedHost: ControlTarget? {
        usableTargets.first { $0.hostId == hostId }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    CardSection(title: "基本信息") {
                        VStack(spacing: 10) {
                            TextField("名称，如 内容编辑", text: $name).inputField()
                            TextField("代号，如 xhs-writer", text: $handle).textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                            TextField("一句话职责说明", text: $description).inputField()
                        }.padding(14)
                    }
                    CardSection(title: "运行", note: "对话和记忆保存在服务器上。") {
                        if usableTargets.count > 1 || selectedHost == nil {
                            pickerRow("服务器") {
                                Picker("服务器", selection: $hostId) {
                                    if selectedHost == nil { Text("请重新选择").tag(hostId) }
                                    ForEach(usableTargets) { t in Text(t.name).tag(t.hostId) }
                                }
                            }
                            RowDivider(inset: 14)
                        }
                        pickerRow("权限上限") {
                            Picker("权限上限", selection: $permissionCeiling) {
                                Text("只读分析").tag(PermissionMode.readonly)
                                Text("写入需审批").tag(PermissionMode.confirmWrites)
                                if selectedHost?.hasFullAccess == true || permissionCeiling == .full { Text("完全访问").tag(PermissionMode.full) }
                            }
                        }
                    }
                    CardSection(title: "角色指令") {
                        TextEditor(text: $roleMarkdown).font(.system(size: 14.5)).scrollContentBackground(.hidden).frame(minHeight: 180).padding(10)
                    }
                }.padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("新建个人助理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "创建中…" : "创建") { create() }
                        .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedHost == nil)
                }
            }
            .onAppear {
                if hostId.isEmpty { hostId = initialTarget?.hostId ?? usableTargets.first?.hostId ?? "" }
            }
        }
    }

    private func pickerRow(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack {
            Text(title).font(.system(size: 15.5)).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            picker().labelsHidden().tint(Theme.ink2)
        }
        .padding(.leading, 14).padding(.trailing, 4).frame(minHeight: 52)
    }

    private func create() {
        guard let host = selectedHost else { return }
        saving = true
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredAgent = model.agentsResponse(hostId: host.hostId, viaHostId: host.viaHostId)?.defaultAgent ?? "codex"
        let params: [String: JSONValue] = [
            "name": .string(cleanName),
            "handle": .string(cleanHandle.isEmpty ? cleanName : cleanHandle),
            "description": .string(description.trimmingCharacters(in: .whitespacesAndNewlines)),
            "roleMarkdown": .string(roleMarkdown),
            "permissionCeiling": .string(permissionCeiling.rawValue),
            "agentId": .string(preferredAgent),
        ]
        Task {
            if let bot = await model.saveBot(hostId: host.hostId, viaHostId: host.viaHostId, params: params) {
                onCreated(host.hostId, host.viaHostId, bot.id)
            }
            saving = false
        }
    }
}
