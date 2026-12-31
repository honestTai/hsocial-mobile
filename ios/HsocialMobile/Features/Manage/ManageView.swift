import Charts
import SwiftUI

/// 在手机上管理某一台电脑的工作台。
struct ManageView: View {
    @Environment(AppModel.self) private var model
    let hostId: String
    let page: ManagePage
    @Binding var path: [AppRoute]
    @State private var client: ManageClient?

    private var target: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: nil) }

    var body: some View {
        Group {
            if let target, let client {
                if !target.usable {
                    ContentUnavailableView("\(target.name) 离线", systemImage: "wifi.slash", description: Text("重新连接后可以继续。"))
                } else if target.ceiling.rank < page.needs.rank {
                    ContentUnavailableView("需要「\(page.needs.label)」权限", systemImage: "lock",
                                           description: Text("请在 \(target.isProxied ? "\(target.viaHostName ?? "转发电脑") 和 \(target.name)" : target.name) 的设备页调整这台手机的权限。"))
                } else {
                    content(client).id("\(target.id)-\(target.ceiling.rawValue)")
                }
            } else {
                ContentUnavailableView("找不到这台电脑", systemImage: "desktopcomputer")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.desk.ignoresSafeArea())
        .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
        .onAppear { if client == nil { client = ManageClient(model: model, hostId: hostId) } }
    }

    @ViewBuilder private func content(_ c: ManageClient) -> some View {
        switch page {
        case .providers: ProvidersPage(client: c)
        case .agents: AgentsPage(client: c)
        case .memory: MemoryPage(client: c)
        case .wiki: WikiHubView(client: c)
        case .usage: UsagePage(client: c)
        case .tools: ToolsPage(client: c, path: $path)
        case .market: MarketPage(client: c, path: $path)
        case .accounts: AccountsPage(client: c, path: $path)
        case .google: GooglePage(client: c)
        case .projects: ProjectsPage(client: c, path: $path)
        case .folder(let id, let name, let dir): FolderPage(client: c, projectId: id, name: name, dir: dir, path: $path)
        case .settings: SettingsPage(client: c)
        }
    }
}

// MARK: - Shared pieces

/// 读取、下拉刷新和出错重试的公共外壳。
struct Loaded<Value, Content: View>: View {
    @Binding var value: Value?
    let load: () async throws -> Value
    let content: Content?
    @State private var issue: String?

    /// 内容在页面自己的 body 里求值，页面的 @State 变化才会触发刷新。
    init(value: Binding<Value?>, load: @escaping () async throws -> Value, @ViewBuilder content: (Value) -> Content) {
        _value = value
        self.load = load
        self.content = value.wrappedValue.map(content)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let content { content }
                else if let issue {
                    VStack(spacing: 14) {
                        IconTile(systemName: "exclamationmark.triangle", color: Theme.attentionDot, size: 52)
                        Text(issue).font(.system(size: 15)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                        Button("重试") { Task { await reload() } }.buttonStyle(PillButtonStyle(solid: true))
                    }.frame(maxWidth: .infinity).padding(.vertical, 70)
                } else {
                    ForEach([96, 210, 150], id: \.self) { h in
                        RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card).frame(height: CGFloat(h))
                    }
                    .overlay(SquareSpinner(size: 18, tint: Theme.ink3))
                    .accessibilityLabel("正在读取")
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
        }
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func reload() async {
        issue = nil
        do {
            let next = try await load()
            if !Task.isCancelled { value = next }
        } catch {
            if !Task.isCancelled, value == nil { issue = ManageClient.explain(error) }
        }
    }
}

struct EditNotice: View {
    let client: ManageClient
    var body: some View {
        if !client.canEdit {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 13)).padding(.top, 2)
                Text("目前只能查看。要修改，请在电脑的设备页把这台手机设为「完全访问」。").font(.system(size: 13.5))
            }
            .foregroundStyle(Theme.ink2).padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// 页首概览：几个关键数字。
struct Overview: View {
    let items: [(value: String, label: String, tone: StatusChip.Tone)]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if i > 0 { Rectangle().fill(Theme.lineSubtle).frame(width: 0.5, height: 34) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(item.tone == .attention ? Theme.attentionText : Theme.ink)
                    Text(item.label).font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                }
                .padding(.leading, i == 0 ? 4 : 18).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .surfaceCard(radius: 20, padding: 16)
    }
}

struct EmptyRow: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(Theme.faint)
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 26).padding(.horizontal, 20)
    }
}

struct RemoteToggle: View {
    let client: ManageClient
    let key: String
    let isOn: Bool
    let label: String
    let change: (Bool) async -> Void
    var body: some View {
        ZStack {
            if client.busy == key { SquareSpinner(size: 13, tint: Theme.ink3) } else {
                Toggle(label, isOn: Binding(get: { isOn }, set: { v in Haptics.select(); Task { await change(v) } }))
                    .labelsHidden().tint(Theme.online).disabled(!client.canEdit || client.busy != nil)
            }
        }.frame(minWidth: 62, minHeight: 32)
    }
}

struct BusyButton: View {
    let client: ManageClient
    let key: String
    let title: String
    var solid = false
    let action: () async -> Void
    var body: some View {
        if client.busy == key { SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 58, height: 44) } else {
            Button(title) { Haptics.tap(); Task { await action() } }.buttonStyle(PillButtonStyle(solid: solid))
                .disabled(!client.canEdit || client.busy != nil)
        }
    }
}

/// 卡片里整行可点的操作。
struct ActionRow: View {
    let title: String
    let icon: String
    var busy = false
    var danger = false
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 24)
                Text(title).font(.system(size: 15, weight: .medium))
                Spacer()
                if busy { SquareSpinner(size: 13, tint: Theme.ink3) }
            }
            .foregroundStyle(danger ? Theme.danger : Theme.ink).padding(.horizontal, 14).frame(minHeight: 50).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

extension View {
    func confirmRemoval<T>(_ title: String, item: Binding<T?>, action: String, message: String, perform: @escaping (T) async -> Void) -> some View {
        confirmationDialog(title, isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: item.wrappedValue) { v in
            Button(action, role: .destructive) { Task { await perform(v) } }
        } message: { _ in Text(message) }
    }
}

// MARK: - MCP Control Center & Skills (v2 with automatic legacy host fallback)

private struct ToolsPage: View {
    let client: ManageClient
    @Binding var path: [AppRoute]

    private struct Bundle {
        var v2: McpV2Snapshot?
        var runtime: McpV2RuntimeSnapshot?
        var legacy: ManagedTools
        var projects: [ManagedProjects.Project]
    }

    @State private var data: Bundle?
    @State private var includeHidden = false
    @State private var tab = 0 // 0=我的MCP 1=Agent分配 2=快捷接入 3=技能 4=内置
    @State private var ownerFilter = "all"
    @State private var authFilter = "all" // all | oauth | instant | api_key
    @State private var categoryFilter = "all"
    @State private var selectedAgentId = ""
    @State private var query = ""
    @State private var editingV2: McpV2InstanceView?
    @State private var syncingV2: McpV2InstanceView?
    @State private var editingLegacy: ManagedPlugin?
    @State private var adding = false
    @State private var reading: ManagedTools.Skill?
    @State private var keyTemplate: McpV2Template?
    @State private var keyDrafts: [String: String] = [:]
    @State private var relinkPending: McpV2Migration.PendingRow?
    @State private var remoteOAuthURL: URL?
    @State private var remoteOAuthReceiver: OAuthLoopbackServer?

    private var installedAgents: [AgentInfo] {
        client.target.flatMap { client.model.agentsResponse(hostId: $0.hostId, viaHostId: $0.viaHostId)?.installed } ?? []
    }

    private func load(forceRefresh: Bool = false) async throws -> Bundle {
        async let legacyTask: ManagedTools = client.call(forceRefresh && client.target?.canConfirmWrites == true ? "plugins.refresh" : "plugins.list")
        let v2Method = forceRefresh ? "mcp.refresh" : "mcp.list"
        let v2Snap: McpV2Snapshot? = try? await client.call(v2Method, ["includeHidden": .bool(includeHidden)], timeout: 45)
        let rtSnap: McpV2RuntimeSnapshot? = v2Snap != nil
            ? (try? await client.call("mcp.runtime", [:], timeout: 35))
            : nil
        let projs: [ManagedProjects.Project] = client.canEdit
            ? ((try? await client.call("projects.list", as: ManagedProjects.self))?.projects ?? [])
            : []
        let legacy = try await legacyTask
        return Bundle(v2: v2Snap, runtime: rtSnap, legacy: legacy, projects: projs)
    }

    private func reload(_ force: Bool = false) async {
        if let next = try? await load(forceRefresh: force) { data = next }
    }

    private func changeLegacy(_ key: String, _ method: String, _ params: [String: JSONValue], done: String? = nil) async {
        await client.run(key, done: done) {
            try await client.send(method, params)
            data = try await load()
        }
    }

    private func callV2Write(_ key: String, _ method: String, _ params: [String: JSONValue], done: String? = nil) async {
        var args = params
        args["clientRequestId"] = .string(ManageClient.newClientRequestId())
        await client.run(key, done: done) {
            do {
                try await client.send(method, args, timeout: 65)
                data = try await load()
            } catch {
                if error.remoteCode == "REVISION_CONFLICT" {
                    data = try await load(forceRefresh: true)
                    throw RemoteError(code: "REVISION_CONFLICT", message: "配置已在电脑端更新，已自动刷新，请重试")
                }
                throw error
            }
        }
    }

    private func legacyChip(_ p: ManagedPlugin) -> StatusChip {
        if !p.isOn { return StatusChip(text: "已关闭") }
        if !p.missingKeys.isEmpty { return StatusChip(text: "待填写 \(p.missingKeys.count) 项密钥", tone: .attention, icon: "key.fill") }
        guard let c = p.lastCheck else { return StatusChip(text: "未检查") }
        return c.ok ? StatusChip(text: "已连接 · \(c.tools?.count ?? 0) 个工具", tone: .good) : StatusChip(text: "连接失败", tone: .attention)
    }

    private func agentDisplayName(_ id: String) -> String {
        if let found = installedAgents.first(where: { $0.id == id }) { return found.name }
        switch id {
        case "claude-code": return "Claude Code"
        case "codex": return "Codex"
        case "kimi": return "Kimi Code"
        case "antigravity": return "Antigravity"
        case "gemini": return "Gemini CLI"
        case "cursor": return "Cursor"
        case "opencode": return "OpenCode"
        case "qwen": return "Qwen Code"
        default: return id
        }
    }

    var body: some View {
        Loaded(value: $data, load: { try await load(forceRefresh: false) }) { bundle in
            if let snap = bundle.v2 {
                v2Body(snap, bundle)
            } else {
                legacyBody(bundle.legacy)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if client.canEdit {
                    Button { Haptics.tap(); adding = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("接入 MCP")
                }
                Button {
                    Task {
                        await client.run("mcp-refresh", done: "已刷新本机 MCP 配置") {
                            data = try await load(forceRefresh: true)
                        }
                    }
                } label: {
                    if client.busy == "mcp-refresh" { SquareSpinner(size: 15, tint: Theme.ink2) } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(client.busy != nil)
                .accessibilityLabel("刷新 MCP")
            }
        }
        .sheet(item: $editingV2, onDismiss: { Task { await reload() } }) { item in
            McpV2Sheet(
                client: client,
                item: item,
                agentCapabilities: data?.v2?.agentCapabilities ?? [],
                projects: data?.projects ?? [],
                path: $path,
                onRequestSync: { targetItem in
                    editingV2 = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { syncingV2 = targetItem }
                }
            )
        }
        .sheet(item: $syncingV2) { item in
            McpSyncSheet(client: client, item: item) { targetHostId, targetInstId in
                await runRemoteOAuthForPeer(targetHostId: targetHostId, targetInstanceId: targetInstId)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: Binding(get: { remoteOAuthURL != nil }, set: { if !$0 { remoteOAuthReceiver?.cancel(); remoteOAuthReceiver = nil; remoteOAuthURL = nil } })) {
            if let url = remoteOAuthURL {
                SafariOAuthSheet(url: url) {
                    remoteOAuthReceiver?.cancel()
                    remoteOAuthReceiver = nil
                    remoteOAuthURL = nil
                }
                .ignoresSafeArea()
            }
        }
        .sheet(item: $editingLegacy, onDismiss: { Task { await reload() } }) { McpSheet(client: client, plugin: $0) }
        .sheet(isPresented: $adding, onDismiss: { Task { await reload() } }) {
            if data?.v2 != nil {
                AddMcpV2Sheet(client: client, onManageExisting: { inst in
                    adding = false
                    tab = 0
                    editingV2 = inst
                })
            } else {
                AddMcpSheet(client: client)
            }
        }
        .sheet(item: $reading) { SkillSheet(client: client, skill: $0) }
        .sheet(item: $keyTemplate) { tpl in templateKeySheet(tpl) }
        .sheet(item: $relinkPending) { row in relinkMigrationSheet(row) }
        .onChange(of: includeHidden) { _, _ in Task { await reload() } }
    }

    @ViewBuilder private func v2Body(_ snap: McpV2Snapshot, _ bundle: Bundle) -> some View {
        let sharedCount = snap.items.filter { $0.owner == "agent" && $0.policy.shareWithOtherAgents && $0.isEnabled }.count
        let attentionCount = snap.items.filter(\.needsAttention).count
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredItems = snap.items.filter { item in
            if ownerFilter != "all" && item.owner != ownerFilter { return false }
            if q.isEmpty { return true }
            return item.name.localizedCaseInsensitiveContains(q)
                || item.description.localizedCaseInsensitiveContains(q)
                || item.publisher.localizedCaseInsensitiveContains(q)
                || (item.sourceAgentsSummary?.localizedCaseInsensitiveContains(q) == true)
        }

        Overview(items: [
            ("\(snap.summary.total)", "已发现 MCP", .neutral),
            ("\(sharedCount)", "跨 Agent 共享", .neutral),
            ("\(attentionCount)", "需处理", attentionCount > 0 ? .attention : .neutral),
        ])
        if let rt = bundle.runtime {
            CardSection(title: "运行态概览") {
                Overview(items: [
                    ("\(rt.hub.connected)/\(rt.hub.upstreams)", "Hub 已连接", .neutral),
                    ("\(rt.hub.activeProcesses)", "活动进程", .neutral),
                    (rt.watcherActive == true ? "\(rt.watchedDirs ?? 0) 目录" : "未监听", "外部配置监听", .neutral),
                ])
                .padding(.vertical, 4)
            }
        }
        EditNotice(client: client)

        if !snap.migration.pending.isEmpty {
            migrationSection(snap)
        }
        if !snap.sourceErrors.isEmpty {
            sourceErrorsSection(snap.sourceErrors)
        }

        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
            TextField("搜索 MCP、来源 Agent 或技能", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint) }.accessibilityLabel("清除")
            }
        }
        .font(.system(size: 15)).padding(.horizontal, 14).frame(height: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.line, lineWidth: 0.5))

        FilterTabs(selection: $tab, items: [
            (0, "我的 MCP"),
            (1, "Agent 分配"),
            (2, "快捷接入"),
            (3, "技能"),
            (4, "内置"),
        ])

        switch tab {
        case 0:
            v2InventorySection(snap, filteredItems)
        case 1:
            v2AgentMatrixSection(snap, filteredItems)
        case 2:
            v2QuickConnectSection(snap, q)
        case 3:
            skillsSection(bundle.legacy.skills, q)
        default:
            builtinSection(bundle.legacy.plugins)
        }
    }

    @ViewBuilder private func migrationSection(_ snap: McpV2Snapshot) -> some View {
        let itemMap = Dictionary(uniqueKeysWithValues: snap.items.map { ($0.id, $0) })
        CardSection(title: "旧版 MCP 迁移待确认 (\(snap.migration.pending.count))", note: "新版不再静默复制外部配置。请确认这些历史项是继续跨 Agent 共享，还是仅保留原 Agent 自用。") {
            ForEach(Array(snap.migration.pending.prefix(6).enumerated()), id: \.element.id) { idx, row in
                if idx > 0 { RowDivider(inset: 14) }
                let target = row.instanceId.flatMap { itemMap[$0] }
                let stateText = row.migrationState == "matched" ? "匹配现有原生配置" : row.migrationState == "drifted" ? "原配置已变化" : "原配置已删除"
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(target?.name ?? row.legacyId).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        Spacer()
                        StatusChip(text: stateText, tone: row.migrationState == "matched" ? .good : .attention)
                    }
                    HStack(spacing: 8) {
                        if row.instanceId != nil && row.migrationState == "matched" {
                            BusyButton(client: client, key: "mig-share-\(row.legacyId)", title: "继续共享", solid: true) {
                                await callV2Write("mig-share-\(row.legacyId)", "mcp.confirmMigration", [
                                    "legacyId": .string(row.legacyId),
                                    "decision": .string("share"),
                                ], done: "已继续共享")
                            }
                            BusyButton(client: client, key: "mig-nat-\(row.legacyId)", title: "仅原生") {
                                await callV2Write("mig-nat-\(row.legacyId)", "mcp.confirmMigration", [
                                    "legacyId": .string(row.legacyId),
                                    "decision": .string("keep_native"),
                                ], done: "已设为仅原生")
                            }
                        } else if !snap.items.filter({ $0.owner == "agent" }).isEmpty {
                            Button("重新关联") { Haptics.tap(); relinkPending = row }
                                .buttonStyle(PillButtonStyle())
                                .disabled(!client.canEdit || client.busy != nil)
                        }
                        BusyButton(client: client, key: "mig-dis-\(row.legacyId)", title: "忽略") {
                            await callV2Write("mig-dis-\(row.legacyId)", "mcp.confirmMigration", [
                                "legacyId": .string(row.legacyId),
                                "decision": .string("dismiss"),
                            ], done: "已忽略")
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder private func sourceErrorsSection(_ errs: [McpV2SourceError]) -> some View {
        CardSection(title: "外部配置文件解析异常 (\(errs.count))", note: "读取失败不会误判为未安装，请在电脑上检查这些文件格式或权限。") {
            ForEach(Array(errs.enumerated()), id: \.element.id) { idx, e in
                if idx > 0 { RowDivider(inset: 14) }
                CardRow(title: e.label, detail: e.agentId.map(agentDisplayName), chip: StatusChip(text: e.status == "unreadable" ? "无法读取" : "格式错误", tone: .attention)) {
                    IconTile(systemName: "exclamationmark.triangle.fill", color: Theme.attentionDot, size: 34)
                } trail: { EmptyView() }
            }
        }
    }

    @ViewBuilder private func v2InventorySection(_ snap: McpV2Snapshot, _ items: [McpV2InstanceView]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([
                    ("all", "全部"),
                    ("agent", "Agent 原生"),
                    ("hsocial", "hsocial 自建"),
                    ("workspace_app", "工作台应用"),
                    ("builtin", "内置连接器"),
                ], id: \.0) { id, label in
                    let active = ownerFilter == id
                    Button(label) { Haptics.select(); ownerFilter = id }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(active ? Theme.ink : Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(active ? Color.clear : Theme.line, lineWidth: 0.5))
                }
                if snap.summary.hidden > 0 {
                    Button(includeHidden ? "收起已隐藏" : "已隐藏 \(snap.summary.hidden)") {
                        Haptics.select()
                        includeHidden.toggle()
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(includeHidden ? Theme.ink : Theme.ink3)
                    .padding(.horizontal, 12).frame(height: 32)
                    .background(Theme.subtle, in: Capsule())
                }
            }
        }

        CardSection {
            if items.isEmpty {
                EmptyRow(icon: "puzzlepiece.extension", text: snap.items.isEmpty ? "电脑上暂未发现 MCP 配置。可切换到「快捷接入」或点右上角 + 添加。" : "没有符合当前筛选条件的 MCP")
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 { RowDivider(inset: 64) }
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Button { editingV2 = item } label: {
                            let detailParts = [
                                item.ownerLabel,
                                item.sourceAgentsSummary,
                                item.usageSummary,
                            ].compactMap { $0 }.joined(separator: " · ")
                            CardRow(title: item.name, detail: detailParts, chip: item.healthChip) {
                                BrandTile(id: item.catalogId ?? item.id, name: item.name)
                            } trail: { EmptyView() }
                        }
                        .buttonStyle(.plain)
                        .opacity(item.policy.hidden ? 0.6 : 1)

                        RemoteToggle(client: client, key: "tog-\(item.id)", isOn: item.isEnabled, label: item.name) { on in
                            await callV2Write("tog-\(item.id)", "mcp.setEnabled", [
                                "instanceId": .string(item.id),
                                "enabled": .bool(on),
                                "expectedRevision": .number(Double(item.policy.revision)),
                            ])
                        }
                        .disabled(!item.actions.canToggle)
                        .padding(.trailing, 10)
                    }
                    if (item.owner == "agent" && item.actions.canShare && item.isEnabled && client.canEdit)
                        || (item.transport != "builtin" && client.model.controlTargets.contains { $0.hostId != client.hostId && $0.usable }) {
                        HStack(spacing: 8) {
                            Spacer()
                            if item.transport != "builtin",
                               client.model.controlTargets.contains(where: { $0.hostId != client.hostId && $0.usable }) {
                                Button {
                                    Haptics.tap()
                                    syncingV2 = item
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 11))
                                        Text("同步")
                                    }
                                }
                                .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                            }
                            if item.owner == "agent" && item.actions.canShare && item.isEnabled && client.canEdit {
                                BusyButton(
                                    client: client,
                                    key: "share-\(item.id)",
                                    title: item.policy.shareWithOtherAgents ? "已跨 Agent 共享" : "共享给其他 Agent",
                                    solid: !item.policy.shareWithOtherAgents
                                ) {
                                    let nextShare = !item.policy.shareWithOtherAgents
                                    await callV2Write("share-\(item.id)", "mcp.setShare", [
                                        "instanceId": .string(item.id),
                                        "shareWithOtherAgents": .bool(nextShare),
                                        "expectedRevision": .number(Double(item.policy.revision)),
                                    ], done: nextShare ? "已共享给其他 Agent" : "已停止共享，保持原 Agent 自用")
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                    }
                }
            }
            if client.canEdit {
                RowDivider()
                ActionRow(title: "接入自定义 MCP（先查重不重装）", icon: "plus") { adding = true }
            }
        }
    }

    @ViewBuilder private func v2AgentMatrixSection(_ snap: McpV2Snapshot, _ items: [McpV2InstanceView]) -> some View {
        let caps = snap.agentCapabilities
        let agentList: [String] = {
            let installedIds = installedAgents.map(\.id)
            if !installedIds.isEmpty { return installedIds }
            return caps.map(\.agentId)
        }()
        let activeAgent = agentList.contains(selectedAgentId) ? selectedAgentId : (agentList.first ?? "")
        let activeCap = caps.first { $0.agentId == activeAgent }

        if agentList.isEmpty {
            CardSection { EmptyRow(icon: "cpu", text: "暂未检测到已安装的智能体") }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(agentList, id: \.self) { aid in
                        let on = aid == activeAgent
                        Button {
                            Haptics.select()
                            selectedAgentId = aid
                        } label: {
                            HStack(spacing: 6) {
                                AgentMark(agentId: aid, size: 15)
                                Text(agentDisplayName(aid)).font(.system(size: 13.5, weight: .medium))
                            }
                            .foregroundStyle(on ? Theme.onInkFill : Theme.ink)
                            .padding(.horizontal, 12).frame(height: 36)
                            .background(on ? Theme.ink : Theme.card, in: Capsule())
                            .overlay(Capsule().stroke(on ? Color.clear : Theme.line, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if activeCap?.supportsSessionMcp == false {
                CardSection {
                    EmptyRow(icon: "nosign", text: "\(agentDisplayName(activeAgent)) 不支持会话级 MCP 注入，无法从 hsocial 分配工具。")
                }
            } else {
                CardSection(title: "\(agentDisplayName(activeAgent)) 可用 MCP (\(items.count))", note: "点按单行可调整运行模式、项目范围与工具权限。") {
                    if items.isEmpty { EmptyRow(icon: "puzzlepiece.extension", text: "暂无 MCP 服务") }
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { RowDivider(inset: 64) }
                        let binding = item.bindings.first { $0.agentId == activeAgent }
                        let badge = binding?.cellBadge(owner: item.owner) ?? ("—", .neutral)
                        CardRow(
                            title: item.name,
                            detail: binding?.reasonLabel ?? item.usageSummary,
                            chip: StatusChip(text: badge.text, tone: badge.tone)
                        ) {
                            BrandTile(id: item.catalogId ?? item.id, name: item.name)
                        } trail: {
                            if binding?.mode == "unshared" && item.owner == "agent" && client.canEdit {
                                BusyButton(client: client, key: "mat-\(item.id)-\(activeAgent)", title: "共享", solid: true) {
                                    let nextScope: McpV2Scope = item.policy.agents.mode == "none"
                                        ? McpV2Scope(mode: "include", ids: [activeAgent])
                                        : item.policy.agents
                                    await callV2Write("mat-\(item.id)-\(activeAgent)", "mcp.updatePolicy", [
                                        "instanceId": .string(item.id),
                                        "expectedRevision": .number(Double(item.policy.revision)),
                                        "patch": .object([
                                            "shareWithOtherAgents": .bool(true),
                                            "agents": nextScope.jsonValue,
                                        ]),
                                    ], done: "已共享给 \(agentDisplayName(activeAgent))")
                                }
                            } else {
                                Button { editingV2 = item } label: { Chevron() }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func runRemoteOAuthForPeer(targetHostId: String, targetInstanceId: String) async {
        let targetClient = ManageClient(model: client.model, hostId: targetHostId)
        let receiver = OAuthLoopbackServer()
        remoteOAuthReceiver = receiver
        do {
            let inst: McpV2InstanceView = try await targetClient.call("mcp.get", ["instanceId": .string(targetInstanceId)])
            let redirectUri = try await receiver.start(path: "/oauth/callback")
            let started = try await targetClient.beginMcpOAuth(
                instanceId: targetInstanceId,
                expectedRevision: inst.policy.revision,
                redirectUri: redirectUri
            )
            if started.status == "authorized" || started.status == "no_auth_required" {
                receiver.cancel()
                remoteOAuthReceiver = nil
                client.model.showToast(icon: "checkmark.circle.fill", text: "目标设备无需额外授权")
                return
            }
            guard let url = started.url, let flowId = started.flowId else {
                throw RemoteError(code: "invalid_oauth", message: "未获得有效授权地址")
            }
            try receiver.bindAuthorizationURL(url)
            remoteOAuthURL = url
            let payload = try await receiver.waitForCallback()
            remoteOAuthURL = nil
            remoteOAuthReceiver = nil
            if let err = payload.error {
                throw RemoteError(code: err, message: payload.errorDescription ?? "授权已取消")
            }
            guard let state = payload.state else {
                throw RemoteError(code: "invalid_oauth", message: "回调缺少 state")
            }
            _ = try await targetClient.finishMcpOAuth(
                instanceId: targetInstanceId,
                expectedRevision: inst.policy.revision,
                flowId: flowId,
                state: state,
                code: payload.code
            )
            Haptics.success()
            client.model.showToast(icon: "checkmark.circle.fill", text: "已为「\(targetClient.target?.name ?? targetHostId)」完成 OAuth 授权")
        } catch {
            remoteOAuthURL = nil
            remoteOAuthReceiver?.cancel()
            remoteOAuthReceiver = nil
            if !(error is CancellationError) {
                client.model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
            }
        }
    }

    @ViewBuilder private func v2QuickConnectSection(_ snap: McpV2Snapshot, _ q: String) -> some View {
        let sortedCategories = (snap.categories ?? []).sorted { $0.order < $1.order }
        let queryMatched = snap.catalog.filter { tpl in
            q.isEmpty
                || tpl.name.localizedCaseInsensitiveContains(q)
                || (tpl.enName?.localizedCaseInsensitiveContains(q) == true)
                || (tpl.description?.localizedCaseInsensitiveContains(q) == true)
                || (tpl.author?.localizedCaseInsensitiveContains(q) == true)
                || (tpl.category?.localizedCaseInsensitiveContains(q) == true)
        }
        let trustedAll = queryMatched.filter(\.trusted)
        let communityAll = queryMatched.filter { !$0.trusted }

        let authFilteredTrusted = authFilter == "all" ? trustedAll : trustedAll.filter { $0.authGroup == authFilter }
        let finalTrusted = categoryFilter == "all"
            ? authFilteredTrusted
            : authFilteredTrusted.filter { ($0.category ?? "other") == categoryFilter }

        let finalCommunity = communityAll.filter { tpl in
            (authFilter == "all" || tpl.authGroup == authFilter)
                && (categoryFilter == "all" || (tpl.category ?? "other") == categoryFilter)
        }

        let oauthCount = trustedAll.filter { $0.authGroup == "oauth" }.count
        let instantCount = trustedAll.filter { $0.authGroup == "instant" }.count
        let keyCount = trustedAll.filter { $0.authGroup == "api_key" }.count

        // Auth-mode filter pills
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([
                    ("all", "全部 (\(trustedAll.count))"),
                    ("oauth", "OAuth 授权 (\(oauthCount))"),
                    ("instant", "即装即用 (\(instantCount))"),
                    ("api_key", "需 API Key (\(keyCount))"),
                ], id: \.0) { id, label in
                    let on = authFilter == id
                    Button(label) { Haptics.select(); authFilter = id }
                        .font(.system(size: 13, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Theme.onInkFill : Theme.ink2)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(on ? Theme.inkFill : Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(on ? Color.clear : Theme.line, lineWidth: 0.5))
                }
            }
        }

        // Category filter pills (46-entry categorized catalog)
        if !sortedCategories.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    let allCatOn = categoryFilter == "all"
                    Button("全部分类") { Haptics.select(); categoryFilter = "all" }
                        .font(.system(size: 12, weight: allCatOn ? .semibold : .medium))
                        .foregroundStyle(allCatOn ? Theme.ink : Theme.ink3)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(allCatOn ? Theme.primaryFill : Theme.subtle, in: Capsule())

                    ForEach(sortedCategories) { cat in
                        let cnt = authFilteredTrusted.filter { ($0.category ?? "other") == cat.id }.count
                        if cnt > 0 {
                            let on = categoryFilter == cat.id
                            Button("\(cat.name) \(cnt)") { Haptics.select(); categoryFilter = on ? "all" : cat.id }
                                .font(.system(size: 12, weight: on ? .semibold : .medium))
                                .foregroundStyle(on ? Theme.onInkFill : Theme.ink2)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(on ? Theme.inkFill : Theme.subtle, in: Capsule())
                        }
                    }
                }
            }
        }

        // Google 13-Service Spotlight Card
        if (authFilter == "all" || authFilter == "oauth") && (categoryFilter == "all" || categoryFilter == "workspace") {
            CardSection {
                Button {
                    Haptics.tap()
                    path.append(.manage(hostId: client.hostId, page: .google))
                } label: {
                    CardRow(
                        title: "Google 13 项办公与媒体套件",
                        detail: "Gmail、日历、云盘、文档、Forms、Meet、Classroom、YouTube 一键增量 OAuth 授权",
                        chip: StatusChip(text: "OAuth 2.1 · 官方套件", tone: .good)
                    ) {
                        IconTile(systemName: "envelope.badge.shield.half.filled", color: Color(light: 0x1A73E8, dark: 0x669DF6), size: 46)
                    } trail: { Chevron() }
                }
                .buttonStyle(.plain)
            }
        }

        CardSection(title: "官方与精选目录 (\(finalTrusted.count))", note: "本机已装过的服务会直接跳去管理或共享，绝不重复安装。") {
            if finalTrusted.isEmpty { EmptyRow(icon: "magnifyingglass", text: "没有匹配的官方 MCP 模板") }
            ForEach(Array(finalTrusted.enumerated()), id: \.element.id) { idx, tpl in
                if idx > 0 { RowDivider(inset: 74) }
                templateCatalogRow(tpl, snap: snap)
            }
        }

        if !finalCommunity.isEmpty {
            CardSection(title: "社区目录 (\(finalCommunity.count))", note: "社区 MCP 需确认来源可信，建议在电脑端核查配置后安装。") {
                ForEach(Array(finalCommunity.enumerated()), id: \.element.id) { idx, tpl in
                    if idx > 0 { RowDivider(inset: 74) }
                    templateCatalogRow(tpl, snap: snap)
                }
            }
        }
    }

    @ViewBuilder private func templateCatalogRow(_ tpl: McpV2Template, snap: McpV2Snapshot) -> some View {
        let existing = tpl.matchingInstances(in: snap.items)
        let primary = existing.first
        let chip: StatusChip? = {
            if let primary {
                return StatusChip(text: primary.sourceAgentsSummary.map { "\($0) 已有" } ?? "本机已有", tone: .good, icon: "checkmark")
            }
            if tpl.authGroup == "oauth" {
                return StatusChip(text: tpl.requiresCustomClient == true ? "OAuth（需自建 Client）" : "OAuth 2.1", tone: .neutral, icon: "globe")
            }
            if !tpl.requiredEnvKeys.isEmpty || tpl.authGroup == "api_key" {
                return StatusChip(text: "需要密钥", icon: "key.fill")
            }
            return StatusChip(text: "即装即用")
        }()

        CardRow(
            title: tpl.name,
            detail: tpl.description,
            chip: chip
        ) {
            BrandTile(id: tpl.id, name: tpl.name, size: 46)
        } trail: {
            if let primary {
                Button("管理") { Haptics.tap(); editingV2 = primary }
                    .buttonStyle(QuietButtonStyle(height: 32, radius: 9))
            } else if tpl.trusted {
                BusyButton(
                    client: client,
                    key: "tpl-\(tpl.id)",
                    title: tpl.authGroup == "oauth" ? "接入授权" : (!tpl.requiredEnvKeys.isEmpty ? "填 Key" : "接入"),
                    solid: tpl.authGroup == "oauth"
                ) {
                    if !tpl.requiredEnvKeys.isEmpty {
                        keyDrafts = Dictionary(uniqueKeysWithValues: tpl.requiredEnvKeys.map { ($0, "") })
                        keyTemplate = tpl
                    } else {
                        await callV2Write("tpl-\(tpl.id)", "mcp.add", [
                            "catalogId": .string(tpl.id),
                            "confirm": .bool(true),
                        ], done: tpl.authGroup == "oauth" ? "已接入 \(tpl.name)，请在详情页完成 OAuth 授权" : "已接入 \(tpl.name)")
                        if tpl.authGroup == "oauth",
                           let added = data?.v2?.items.first(where: { $0.catalogId == tpl.id || $0.definitionId == tpl.id }) {
                            editingV2 = added
                        }
                    }
                }
            } else {
                StatusChip(text: "仅本机")
            }
        }
    }

    @ViewBuilder private func skillsSection(_ skills: [ManagedTools.Skill], _ q: String) -> some View {
        let filtered = skills.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || ($0.description?.localizedCaseInsensitiveContains(q) == true) }
        CardSection {
            if filtered.isEmpty { EmptyRow(icon: "book.closed", text: "电脑上还没有技能") }
            ForEach(Array(filtered.enumerated()), id: \.element.id) { i, s in
                if i > 0 { RowDivider() }
                HStack(spacing: 0) {
                    Button { reading = s } label: {
                        CardRow(title: s.name, detail: s.description, chip: s.sourceLabel.map { StatusChip(text: $0) }) {
                            IconTile(systemName: "book.closed.fill", color: Theme.violet, size: 40)
                        } trail: { EmptyView() }
                    }.buttonStyle(.plain).disabled(client.target?.canConfirmWrites != true)
                    RemoteToggle(client: client, key: s.id, isOn: s.enabled == true, label: s.name) {
                        await changeLegacy(s.id, "skills.toggle", ["id": .string(s.id), "enabled": .bool($0)])
                    }.padding(.trailing, 10)
                }
            }
        }
    }

    @ViewBuilder private func builtinSection(_ plugins: [ManagedPlugin]) -> some View {
        CardSection {
            if plugins.isEmpty { EmptyRow(icon: "wrench.and.screwdriver", text: "暂无内置工具") }
            ForEach(Array(plugins.enumerated()), id: \.element.id) { i, p in
                if i > 0 { RowDivider() }
                CardRow(title: p.name, detail: p.description) {
                    IconTile(systemName: "wrench.and.screwdriver.fill", color: Color(light: 0x0F8F78, dark: 0x35BDA3), size: 40)
                } trail: {
                    RemoteToggle(client: client, key: p.id, isOn: p.enabled == true, label: p.name) {
                        await changeLegacy(p.id, "plugins.toggle", ["id": .string(p.id), "enabled": .bool($0)])
                    }
                }
            }
        }
    }

    @ViewBuilder private func legacyBody(_ t: ManagedTools) -> some View {
        let attention = t.customPlugins.filter(\.needsAttention).count
        Overview(items: [
            ("\(t.customPlugins.filter(\.isOn).count)", "已启用 MCP", .neutral),
            ("\(t.skills.filter { $0.enabled == true }.count)", "可用技能", .neutral),
            ("\(attention)", "需要处理", attention > 0 ? .attention : .neutral),
        ])
        EditNotice(client: client)
        FilterTabs(selection: $tab, items: [(0, "MCP"), (3, "技能"), (4, "内置")])
        switch tab {
        case 3: skillsSection(t.skills, "")
        case 4: builtinSection(t.plugins)
        default:
            CardSection(note: "当前电脑端尚未升级至 MCP v2，已自动兼容旧协议。") {
                if t.customPlugins.isEmpty { EmptyRow(icon: "puzzlepiece.extension", text: "还没有 MCP。") }
                ForEach(t.customPlugins) { p in
                    HStack(spacing: 0) {
                        Button { editingLegacy = p } label: {
                            CardRow(title: p.name, detail: p.description, chip: legacyChip(p)) { BrandTile(id: p.id, name: p.name) } trail: { EmptyView() }
                        }.buttonStyle(.plain)
                        RemoteToggle(client: client, key: p.id, isOn: p.enabled == true, label: p.name) {
                            await changeLegacy(p.id, "plugins.toggle", ["id": .string(p.id), "enabled": .bool($0)])
                        }.padding(.trailing, 10)
                    }
                    RowDivider()
                }
                ActionRow(title: "添加 MCP", icon: "plus") { adding = true }.disabled(!client.canEdit)
            }
        }
    }

    private func templateKeySheet(_ tpl: McpV2Template) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("密钥仅保存在目标电脑 0600 私有文件中，支持 ${ENV_VAR} 引用，添加时不会自动执行外部命令。")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    ForEach(tpl.requiredEnvKeys, id: \.self) { k in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(k).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink)
                            SecureField("粘贴密钥或 ${ENV_VAR}", text: Binding(get: { keyDrafts[k] ?? "" }, set: { keyDrafts[k] = $0 }))
                                .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                        }
                    }
                }.surfaceCard(radius: 20, padding: 16).padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("接入 \(tpl.name)").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { keyTemplate = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存并接入") {
                        Task {
                            let filled = keyDrafts.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
                                .mapValues { JSONValue.string($0.trimmingCharacters(in: .whitespaces)) }
                            var params: [String: JSONValue] = ["catalogId": .string(tpl.id), "confirm": .bool(true)]
                            if !filled.isEmpty { params["env"] = .object(filled) }
                            await callV2Write("tpl-\(tpl.id)", "mcp.add", params, done: "已接入 \(tpl.name)")
                            keyTemplate = nil
                        }
                    }.disabled(client.busy != nil)
                }
            }
        }
    }

    private func relinkMigrationSheet(_ row: McpV2Migration.PendingRow) -> some View {
        let candidates = (data?.v2?.items ?? []).filter { $0.owner == "agent" }
        return NavigationStack {
            ScrollView {
                CardSection(title: "选择要关联的本机原生 MCP", note: "关联后历史会话与定时任务中的旧 ID (\(row.legacyId)) 将无缝映射到新实例。") {
                    if candidates.isEmpty { EmptyRow(icon: "puzzlepiece.extension", text: "当前没有可关联的外部 Agent MCP") }
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { idx, inst in
                        if idx > 0 { RowDivider(inset: 14) }
                        CardRow(title: inst.name, detail: inst.sourceAgentsSummary ?? inst.ownerLabel) {
                            BrandTile(id: inst.catalogId ?? inst.id, name: inst.name)
                        } trail: {
                            BusyButton(client: client, key: "relink-\(inst.id)", title: "关联", solid: true) {
                                await callV2Write("relink-\(inst.id)", "mcp.confirmMigration", [
                                    "legacyId": .string(row.legacyId),
                                    "decision": .string("relink"),
                                    "instanceId": .string(inst.id),
                                ], done: "已重新关联到 \(inst.name)")
                                relinkPending = nil
                            }
                        }
                    }
                }.padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("重新关联旧项").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { relinkPending = nil } } }
        }
    }
}

private struct McpV2Sheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let client: ManageClient
    @State var item: McpV2InstanceView
    let agentCapabilities: [McpV2AgentCapability]
    let projects: [ManagedProjects.Project]
    @Binding var path: [AppRoute]
    var onRequestSync: ((McpV2InstanceView) -> Void)? = nil

    @State private var secretDrafts: [String: String] = [:]
    @State private var newKey = ""
    @State private var newValue = ""
    @State private var toolQuery = ""
    @State private var removing: McpV2InstanceView?
    @State private var oauthURL: URL?
    @State private var oauthReceiver: OAuthLoopbackServer?
    @State private var oauthFlowId: String?
    @State private var oauthBusy = false
    @State private var showCustomOAuth = false
    @State private var customClientId = ""
    @State private var customClientSecret = ""

    private var installedAgents: [AgentInfo] {
        client.target.flatMap { client.model.agentsResponse(hostId: $0.hostId, viaHostId: $0.viaHostId)?.installed } ?? []
    }

    private var visibleAgents: [(id: String, name: String)] {
        let installed = installedAgents.map { ($0.id, $0.name) }
        var seen = Set(installed.map(\.0))
        var out = installed
        for b in item.bindings where !seen.contains(b.agentId) {
            seen.insert(b.agentId)
            out.append((b.agentId, b.agentId))
        }
        return out
    }

    private var editableKeys: [String] {
        Array(Set(item.credentials.envKeys + item.credentials.missingKeys)).sorted()
    }

    private func mutate(_ key: String, _ method: String, _ params: [String: JSONValue], done: String? = nil) async -> Bool {
        var args = params
        args["instanceId"] = .string(item.id)
        args["expectedRevision"] = .number(Double(item.policy.revision))
        args["clientRequestId"] = .string(ManageClient.newClientRequestId())
        return await client.run(key, done: done) {
            let next: McpV2InstanceView = try await client.call(method, args, timeout: 45)
            item = next
        }
    }

    private func check() async {
        await client.run("check") {
            let _: McpV2Health = try await client.call("mcp.check", [
                "instanceId": .string(item.id),
                "clientRequestId": .string(ManageClient.newClientRequestId()),
            ], timeout: 65)
            item = try await client.call("mcp.get", ["instanceId": .string(item.id)])
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Header Card
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            BrandTile(id: item.catalogId ?? item.id, name: item.name, size: 54)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.name).font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.ink)
                                HStack(spacing: 6) {
                                    StatusChip(text: item.ownerLabel)
                                    item.healthChip
                                }
                            }
                        }
                        if !item.description.isEmpty {
                            Text(item.description).font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                        }
                        if let err = item.health.error, !err.isEmpty {
                            Text(err).font(.system(size: 13)).foregroundStyle(Theme.attentionText)
                        }
                        if item.actions.canCheck {
                            HStack(spacing: 8) {
                                Button { Task { await check() } } label: {
                                    HStack(spacing: 8) {
                                        if client.busy == "check" { SquareSpinner(size: 13, tint: Theme.ink3) }
                                        Text("手动检查连接与工具")
                                    }.frame(maxWidth: .infinity)
                                }
                                .buttonStyle(SecondaryRingButtonStyle())
                                .disabled(client.busy != nil || client.target?.canConfirmWrites != true)

                                if item.transport != "builtin", let onRequestSync,
                                   client.model.controlTargets.contains(where: { $0.hostId != client.hostId && $0.usable }) {
                                    Button {
                                        Haptics.tap()
                                        onRequestSync(item)
                                    } label: {
                                        Label("跨机同步", systemImage: "laptopcomputer.and.iphone")
                                    }
                                    .buttonStyle(SecondaryRingButtonStyle())
                                }
                            }
                        }

                        if let docs = item.docsUrl, let docsURL = URL(string: docs), docsURL.scheme == "https" {
                            Button {
                                Haptics.tap()
                                openURL(docsURL)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "book").font(.system(size: 12))
                                    Text("查看官方接入文档")
                                    Image(systemName: "arrow.up.right").font(.system(size: 10.5))
                                }
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.link)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard(radius: 20, padding: 16)

                    // Native MCP OAuth 2.1 Card (v0.8.1)
                    if item.actions.canOAuth || item.authMode == "oauth" || item.oauth?.supported == true {
                        oauthSection
                    }

                    // Mode & Sharing
                    CardSection(title: "运行模式与共享") {
                        CardRow(title: "在 hsocial 中启用", detail: item.owner == "agent" ? "仅控制由 hsocial 启动的会话，不修改原 Agent 配置" : nil) { EmptyView() } trail: {
                            RemoteToggle(client: client, key: "en", isOn: item.isEnabled, label: "启用") { on in
                                _ = await mutate("en", "mcp.setEnabled", ["enabled": .bool(on)])
                            }
                        }
                        if item.owner == "agent" {
                            RowDivider(inset: 14)
                            CardRow(title: "共享给其他 Agent", detail: "只读引用原配置，经 McpHub 共享给其余 Agent（不重装）") { EmptyView() } trail: {
                                RemoteToggle(client: client, key: "sh", isOn: item.policy.shareWithOtherAgents, label: "共享") { on in
                                    _ = await mutate("sh", "mcp.setShare", ["shareWithOtherAgents": .bool(on)], done: on ? "已开启共享" : "已停止共享")
                                }
                                .disabled(!item.isEnabled || !item.actions.canShare)
                            }
                            RowDivider(inset: 14)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("原 Agent 模式").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
                                Picker("模式", selection: Binding(
                                    get: { item.policy.mode },
                                    set: { m in Task { _ = await mutate("mode", "mcp.updatePolicy", ["patch": .object(["mode": .string(m)])], done: "已更新模式") } }
                                )) {
                                    Text("跟随原生").tag("follow_native")
                                    Text("hsocial 托管").tag("managed")
                                    Text("禁用").tag("disabled")
                                }
                                .pickerStyle(.segmented)
                                .disabled(!client.canEdit || client.busy != nil)
                            }.padding(14)
                        }
                    }

                    // Sources
                    if !item.sources.isEmpty {
                        let presentSources = item.sources.filter { $0.status == "present" }
                        CardSection(title: "配置来源 (\(item.sources.count))") {
                            ForEach(Array(item.sources.enumerated()), id: \.element.id) { idx, src in
                                if idx > 0 { RowDivider(inset: 14) }
                                let isPrimary = item.policy.preferredSourceId == src.id || (item.policy.preferredSourceId == nil && presentSources.first?.id == src.id)
                                CardRow(
                                    title: src.agentName ?? src.agentId ?? src.label,
                                    detail: "\(src.label) · \(src.nativeName)",
                                    chip: StatusChip(text: src.status == "present" ? "原生启用" : "原生关闭", tone: src.status == "present" ? .good : .neutral)
                                ) {
                                    if let aid = src.agentId { AgentMark(agentId: aid, size: 22) } else { IconTile(systemName: "doc.text", color: Theme.ink2, size: 32) }
                                } trail: {
                                    if presentSources.count > 1 && src.status == "present" && item.owner == "agent" && !isPrimary && client.canEdit {
                                        BusyButton(client: client, key: "src-\(src.id)", title: "设为主源") {
                                            _ = await mutate("src-\(src.id)", "mcp.updatePolicy", ["patch": .object(["preferredSourceId": .string(src.id)])], done: "已切换主来源")
                                        }
                                    } else if isPrimary {
                                        StatusChip(text: "主来源", tone: .good)
                                    }
                                }
                            }
                        }
                    }

                    // Agent Scope (Explicit all / include / none)
                    if !visibleAgents.isEmpty {
                        let allAgentIds = visibleAgents.map(\.id)
                        let capMap = Dictionary(uniqueKeysWithValues: agentCapabilities.map { ($0.agentId, $0) })
                        let bindMap = Dictionary(uniqueKeysWithValues: item.bindings.map { ($0.agentId, $0) })
                        CardSection(title: "生效智能体范围", note: "取消最后一个智能体会变为「禁止全部」，绝不会自动放开全部。") {
                            HStack(spacing: 8) {
                                ForEach([("all", "全部"), ("none", "禁止全部")], id: \.0) { mode, title in
                                    let on = item.policy.agents.mode == mode
                                    Button(title) {
                                        let next = mode == "all" ? McpV2Scope.all : McpV2Scope.none
                                        Task { _ = await mutate("ag-mode", "mcp.updatePolicy", ["patch": .object(["agents": next.jsonValue])], done: "已更新范围") }
                                    }
                                    .buttonStyle(PillButtonStyle(solid: on))
                                    .disabled(!client.canEdit || client.busy != nil)
                                }
                                Spacer()
                                Text(item.policy.agents.summary(kind: "agent")).font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                            }.padding(14)

                            ForEach(visibleAgents, id: \.id) { ag in
                                RowDivider(inset: 58)
                                let b = bindMap[ag.id]
                                let unsupported = capMap[ag.id]?.supportsSessionMcp == false || b?.mode == "unsupported"
                                let included = item.policy.agents.includes(ag.id) && !unsupported
                                let badge = b?.cellBadge(owner: item.owner)
                                Button {
                                    let next = item.policy.agents.toggling(ag.id, allIds: allAgentIds)
                                    Task { _ = await mutate("ag-\(ag.id)", "mcp.updatePolicy", ["patch": .object(["agents": next.jsonValue])]) }
                                } label: {
                                    CardRow(title: ag.name, detail: b?.reasonLabel, chip: badge.map { StatusChip(text: $0.text, tone: $0.tone) }) {
                                        AgentMark(agentId: ag.id, size: 22).frame(width: 34, height: 34).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    } trail: {
                                        Image(systemName: included ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(unsupported ? Theme.faint : included ? Theme.ink : Theme.faint)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(!client.canEdit || client.busy != nil || unsupported)
                            }
                        }
                    }

                    // Project Scope (Explicit all / include / none)
                    if !projects.isEmpty {
                        let allProjIds = projects.map(\.id)
                        CardSection(title: "生效项目范围") {
                            HStack(spacing: 8) {
                                ForEach([("all", "全部项目"), ("none", "禁止全部")], id: \.0) { mode, title in
                                    let on = item.policy.projects.mode == mode
                                    Button(title) {
                                        let next = mode == "all" ? McpV2Scope.all : McpV2Scope.none
                                        Task { _ = await mutate("pr-mode", "mcp.updatePolicy", ["patch": .object(["projects": next.jsonValue])], done: "已更新项目范围") }
                                    }
                                    .buttonStyle(PillButtonStyle(solid: on))
                                    .disabled(!client.canEdit || client.busy != nil)
                                }
                                Spacer()
                                Text(item.policy.projects.summary(kind: "project")).font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                            }.padding(14)

                            ForEach(projects) { pr in
                                RowDivider(inset: 14)
                                let selected = item.policy.projects.includes(pr.id)
                                Button {
                                    let next = item.policy.projects.toggling(pr.id, allIds: allProjIds)
                                    Task { _ = await mutate("pr-\(pr.id)", "mcp.updatePolicy", ["patch": .object(["projects": next.jsonValue])]) }
                                } label: {
                                    CardRow(title: pr.name) { IconTile(systemName: "folder.fill", color: Color(light: 0x2B8FD9, dark: 0x55B4F7), size: 32) } trail: {
                                        Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 20)).foregroundStyle(selected ? Theme.ink : Theme.faint)
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(!client.canEdit || client.busy != nil)
                            }
                        }
                    }

                    // Isolation
                    if item.transport != "builtin" {
                        CardSection(title: "上游隔离策略") {
                            Picker("隔离", selection: Binding(
                                get: { item.policy.isolation },
                                set: { iso in Task { _ = await mutate("iso", "mcp.updatePolicy", ["patch": .object(["isolation": .string(iso)])], done: "已更新隔离策略") } }
                            )) {
                                Text("会话隔离").tag("session")
                                Text("项目隔离").tag("project")
                                Text("跨会话复用").tag("shared")
                            }
                            .pickerStyle(.segmented)
                            .disabled(!client.canEdit || client.busy != nil)
                            .padding(14)
                        }
                    }

                    // Credentials (hsocial-owned only; honest notice for external)
                    if item.actions.canEditCredentials || !editableKeys.isEmpty {
                        CardSection(
                            title: "密钥与环境变量",
                            note: item.actions.canEditCredentials
                                ? "仅保存在电脑 0600 文件，手机不回读明文。"
                                : "由原 Agent 配置文件维护，hsocial 不复制外部密钥。"
                        ) {
                            if item.actions.canEditCredentials {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(editableKeys, id: \.self) { k in
                                        let missing = item.credentials.missingKeys.contains(k)
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Text(k).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink)
                                                Spacer()
                                                StatusChip(text: missing ? "待填写" : "已保存", tone: missing ? .attention : .good)
                                            }
                                            HStack(spacing: 8) {
                                                SecureField(missing ? "输入密钥或 ${ENV_VAR}" : "输入新值覆盖", text: Binding(get: { secretDrafts[k] ?? "" }, set: { secretDrafts[k] = $0 }))
                                                    .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                                                BusyButton(client: client, key: "sec-\(k)", title: "保存", solid: true) {
                                                    let val = (secretDrafts[k] ?? "").trimmingCharacters(in: .whitespaces)
                                                    if !val.isEmpty, await mutate("sec-\(k)", "mcp.setSecret", ["key": .string(k), "value": .string(val), "target": .string("env")], done: "已保存 \(k)") {
                                                        secretDrafts[k] = ""
                                                    }
                                                }
                                                .disabled((secretDrafts[k] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                                            }
                                        }
                                    }
                                    Divider()
                                    HStack(spacing: 8) {
                                        TextField("KEY", text: $newKey).textInputAutocapitalization(.never).autocorrectionDisabled().inputField().frame(width: 110)
                                        SecureField("值或 ${ENV_VAR}", text: $newValue).textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                                        BusyButton(client: client, key: "sec-new", title: "新增") {
                                            let k = newKey.trimmingCharacters(in: .whitespaces)
                                            let v = newValue.trimmingCharacters(in: .whitespaces)
                                            if !k.isEmpty && !v.isEmpty, await mutate("sec-new", "mcp.setSecret", ["key": .string(k), "value": .string(v), "target": .string("env")], done: "已保存 \(k)") {
                                                newKey = ""; newValue = ""
                                            }
                                        }
                                        .disabled(newKey.trimmingCharacters(in: .whitespaces).isEmpty || newValue.trimmingCharacters(in: .whitespaces).isEmpty)
                                    }
                                }.padding(14)
                            }
                        }
                    }

                    // Tools (disabledTools)
                    if !item.health.tools.isEmpty {
                        let disabledSet = Set(item.policy.disabledTools)
                        let hasHub = item.bindings.contains { $0.mode == "managed" }
                        let tq = toolQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                        let shownTools = tq.isEmpty
                            ? item.health.tools
                            : item.health.tools.filter { $0.name.localizedCaseInsensitiveContains(tq) || ($0.description?.localizedCaseInsensitiveContains(tq) == true) }
                        CardSection(
                            title: "工具权限 (\(item.health.tools.count - disabledSet.count)/\(item.health.tools.count))",
                            note: hasHub ? nil : "当前由 Agent 原生直连，切换为 hsocial 托管或共享给其他 Agent 时工具禁用才生效。"
                        ) {
                            if item.health.tools.count > 6 {
                                HStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                                    TextField("筛选工具名…", text: $toolQuery)
                                        .font(.system(size: 14))
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                RowDivider(inset: 14)
                            }
                            ForEach(Array(shownTools.enumerated()), id: \.offset) { idx, tool in
                                if idx > 0 { RowDivider(inset: 14) }
                                let on = !disabledSet.contains(tool.name)
                                CardRow(title: tool.name, detail: tool.description) { EmptyView() } trail: {
                                    RemoteToggle(client: client, key: "tl-\(tool.name)", isOn: on, label: tool.name) { nextOn in
                                        var next = disabledSet
                                        if nextOn { next.remove(tool.name) } else { next.insert(tool.name) }
                                        _ = await mutate("tl-\(tool.name)", "mcp.updatePolicy", ["patch": .object(["disabledTools": .array(next.sorted().map { .string($0) })])])
                                    }
                                }
                            }
                        }
                    }

                    // Owner-aware lifecycle actions (no destructive trash on external Agent MCPs!)
                    CardSection {
                        if item.actions.canManageApp, let pid = item.pluginId {
                            ActionRow(title: "打开所属工作台应用", icon: "square.grid.2x2") {
                                dismiss()
                                path.append(.pluginApp(hostId: client.hostId, pluginId: pid, title: item.name))
                            }
                        }
                        if item.actions.canForget {
                            if item.policy.hidden {
                                ActionRow(title: "在列表中恢复显示", icon: "eye") {
                                    Task { _ = await mutate("unhide", "mcp.unhide", [:], done: "已恢复显示") }
                                }.disabled(!client.canEdit || client.busy != nil)
                            } else {
                                ActionRow(title: "从 hsocial 列表隐藏（不删原配置）", icon: "eye.slash") {
                                    Task {
                                        if await mutate("forget", "mcp.forget", [:], done: "已隐藏") { dismiss() }
                                    }
                                }.disabled(!client.canEdit || client.busy != nil)
                            }
                        }
                        if item.actions.canRemove {
                            ActionRow(title: "删除 hsocial 自建配置", icon: "trash", danger: true) {
                                removing = item
                            }.disabled(!client.canEdit || client.busy != nil)
                        }
                    }
                }.padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmRemoval("删除自建「\(item.name)」？", item: $removing, action: "删除", message: "将删除 hsocial 托管的该配置及已保存的密钥。") { target in
                if await client.run("remove", done: "已删除", {
                    try await client.send("mcp.remove", [
                        "instanceId": .string(target.id),
                        "expectedRevision": .number(Double(target.policy.revision)),
                        "clientRequestId": .string(ManageClient.newClientRequestId()),
                    ])
                }) { dismiss() }
            }
            .sheet(isPresented: Binding(get: { oauthURL != nil }, set: { if !$0 { cancelLocalOAuth() } })) {
                if let url = oauthURL {
                    SafariOAuthSheet(url: url) {
                        cancelLocalOAuth()
                    }
                    .ignoresSafeArea()
                }
            }
            .onDisappear {
                cancelLocalOAuth()
            }
        }
    }

    @ViewBuilder
    private var oauthSection: some View {
        let state = item.oauth?.state ?? "none"
        let headline: String = {
            switch state {
            case "connected": return "已通过 OAuth 2.1 授权"
            case "signing_in": return "正在等待浏览器完成授权…"
            case "refreshing": return "正在刷新 OAuth 令牌…"
            case "expired": return "OAuth 授权已过期"
            default: return "OAuth 2.1 账号授权"
            }
        }()

        CardSection(
            title: "OAuth 2.1 授权",
            note: "在手机浏览器中登录官方账号，令牌仅加密保存在「\(client.target?.name ?? "电脑")」的 0600 私有目录，已勾选的智能体均可共享调用。"
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    IconTile(
                        systemName: state == "connected" ? "checkmark.shield.fill" : "globe",
                        color: state == "connected" ? Theme.ok : Theme.link,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        if let exp = item.oauth?.expiresAt, !exp.isEmpty, state == "connected" {
                            Text("令牌有效 · 自动续期").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                        }
                    }
                    Spacer()
                }

                if client.canEdit {
                    if state == "connected" {
                        HStack(spacing: 8) {
                            Button {
                                Task { await startMcpOAuth(force: true) }
                            } label: {
                                HStack(spacing: 5) {
                                    if oauthBusy { SquareSpinner(size: 11, tint: Theme.ink2) }
                                    Text("重新授权")
                                }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SecondaryRingButtonStyle())
                            .disabled(oauthBusy || client.busy != nil)

                            Button {
                                Task {
                                    await client.run("oauth-out", done: "已断开 OAuth 授权") {
                                        _ = try await client.signOutMcpOAuth(instanceId: item.id, expectedRevision: item.policy.revision)
                                        item = try await client.call("mcp.get", ["instanceId": .string(item.id)])
                                    }
                                }
                            } label: {
                                Text("断开授权").foregroundStyle(Theme.danger).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SecondaryRingButtonStyle())
                            .disabled(oauthBusy || client.busy != nil)
                        }
                    } else if state == "signing_in" {
                        Button("取消等待授权") {
                            Task {
                                let fid = oauthFlowId ?? item.oauth?.flowId ?? ""
                                cancelLocalOAuth()
                                if !fid.isEmpty {
                                    _ = try? await client.cancelMcpOAuth(instanceId: item.id, flowId: fid)
                                    if let next: McpV2InstanceView = try? await client.call("mcp.get", ["instanceId": .string(item.id)]) {
                                        item = next
                                    }
                                }
                            }
                        }
                        .buttonStyle(SecondaryRingButtonStyle())
                    } else {
                        Button {
                            Task { await startMcpOAuth(force: false) }
                        } label: {
                            HStack(spacing: 6) {
                                if oauthBusy { SquareSpinner(size: 11, tint: Theme.onInkFill) }
                                else { Image(systemName: "arrow.up.right.square").font(.system(size: 12.5)) }
                                Text("代办浏览器 OAuth 授权")
                            }.frame(maxWidth: .infinity)
                        }
                        .buttonStyle(InkButtonStyle())
                        .disabled(oauthBusy || client.busy != nil)

                        DisclosureGroup("自定义 OAuth Client（可选）", isExpanded: $showCustomOAuth) {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Client ID", text: $customClientId)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .inputField()
                                SecureField("Client Secret（可选）", text: $customClientSecret)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .inputField()
                            }
                            .padding(.top, 8)
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                    }
                }
            }
            .padding(14)
        }
    }

    private func cancelLocalOAuth() {
        oauthReceiver?.cancel()
        oauthReceiver = nil
        oauthURL = nil
        oauthBusy = false
    }

    private func startMcpOAuth(force: Bool) async {
        guard !oauthBusy else { return }
        oauthBusy = true
        let receiver = OAuthLoopbackServer()
        oauthReceiver = receiver
        do {
            let redirectUri = try await receiver.start(path: "/oauth/callback")
            let cid = customClientId.trimmingCharacters(in: .whitespacesAndNewlines)
            let csec = customClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            let started = try await client.beginMcpOAuth(
                instanceId: item.id,
                expectedRevision: item.policy.revision,
                redirectUri: redirectUri,
                clientId: cid.isEmpty ? nil : cid,
                clientSecret: csec.isEmpty ? nil : csec,
                force: force
            )
            if started.status == "authorized" || started.status == "no_auth_required" {
                receiver.cancel()
                oauthReceiver = nil
                item = try await client.call("mcp.get", ["instanceId": .string(item.id)])
                client.model.showToast(icon: "checkmark.circle.fill", text: "OAuth 已就绪")
                oauthBusy = false
                return
            }
            guard let url = started.url, let flowId = started.flowId else {
                throw RemoteError(code: "invalid_oauth", message: "未获得有效授权地址")
            }
            oauthFlowId = flowId
            try receiver.bindAuthorizationURL(url)
            oauthURL = url
            let payload = try await receiver.waitForCallback()
            oauthURL = nil
            oauthReceiver = nil
            if let err = payload.error {
                throw RemoteError(code: err, message: payload.errorDescription ?? "授权已取消")
            }
            guard let state = payload.state else {
                throw RemoteError(code: "invalid_oauth", message: "回调缺少 state")
            }
            _ = try await client.finishMcpOAuth(
                instanceId: item.id,
                expectedRevision: item.policy.revision,
                flowId: flowId,
                state: state,
                code: payload.code
            )
            item = try await client.call("mcp.get", ["instanceId": .string(item.id)])
            Haptics.success()
            client.model.showToast(icon: "checkmark.circle.fill", text: "\(item.name) OAuth 授权成功")
        } catch {
            oauthURL = nil
            oauthReceiver?.cancel()
            oauthReceiver = nil
            if !(error is CancellationError) {
                client.model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
            }
        }
        oauthBusy = false
    }
}

private struct AddMcpV2Sheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    let onManageExisting: (McpV2InstanceView) -> Void
    @State private var name = ""
    @State private var config = ""
    @State private var preview: McpV2Preview?
    @State private var previewError: String?

    private func runPreview() async {
        previewError = nil
        await client.run("preview") {
            var params: [String: JSONValue] = ["rawInput": .string(config.trimmingCharacters(in: .whitespacesAndNewlines))]
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanName.isEmpty { params["name"] = .string(cleanName) }
            do {
                preview = try await client.call("mcp.previewAdd", params, as: McpV2Preview.self)
            } catch {
                preview = nil
                previewError = ManageClient.explain(error)
                throw error
            }
        }
    }

    private func commitAdd(forceNew: Bool) async {
        var params: [String: JSONValue] = [
            "rawInput": .string(config.trimmingCharacters(in: .whitespacesAndNewlines)),
            "confirm": .bool(true),
            "clientRequestId": .string(ManageClient.newClientRequestId()),
        ]
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty { params["name"] = .string(cleanName) }
        if forceNew { params["forceNew"] = .bool(true) }
        if await client.run("add", done: "已接入 MCP", { try await client.send("mcp.add", params) }) {
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("配置").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("网址、npx 命令、claude/codex mcp add 或 JSON", text: $config, axis: .vertical).lineLimit(4...10)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                            .onChange(of: config) { _, _ in preview = nil }
                        HStack(spacing: 10) {
                            Button { if let t = UIPasteboard.general.string { config = t } } label: { Label("粘贴", systemImage: "doc.on.clipboard") }
                                .buttonStyle(PillButtonStyle())
                            BusyButton(client: client, key: "preview", title: "解析并查重", solid: true) { await runPreview() }
                                .disabled(config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("名称（可选）").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("自动推导", text: $name).inputField()
                    }
                    if let previewError {
                        Text(previewError).font(.system(size: 13)).foregroundStyle(Theme.attentionText)
                    }
                    if let p = preview {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(p.parsed.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                                Spacer()
                                StatusChip(text: p.parsed.transport.uppercased())
                            }
                            if p.matchKind != "none", let existing = p.existingInstances.first {
                                Text(p.matchKind == "exact" ? "电脑上已存在完全相同的 MCP，无需重复安装：" : "电脑上已有同类 MCP 实例：")
                                    .font(.system(size: 13)).foregroundStyle(Theme.attentionText)
                                Button("直接去管理「\(existing.name)」") {
                                    onManageExisting(existing)
                                }.buttonStyle(InkButtonStyle())
                            }
                        }
                        .padding(12)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    Label("仅解析并查重，确认接入时也不会自动执行外部命令。命令将在 \(client.target?.name ?? "电脑") 上运行。", systemImage: "exclamationmark.shield")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                }.surfaceCard(radius: 20, padding: 16).padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("接入 MCP").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "add" { SquareSpinner(size: 15, tint: Theme.ink2) } else {
                        Button(preview?.matchKind == "exact" ? "仍建副本" : "确认接入") {
                            Task { await commitAdd(forceNew: preview?.matchKind != "none") }
                        }.disabled(config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || client.busy != nil)
                    }
                }
            }
        }
    }
}

struct McpSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    @State var plugin: ManagedPlugin
    @State private var env: [String: String] = [:]
    @State private var removing: ManagedPlugin?

    private var installed: [AgentInfo] {
        client.target.flatMap { client.model.agentsResponse(hostId: $0.hostId, viaHostId: $0.viaHostId)?.installed } ?? []
    }
    private var keys: [String] { Array(Set((plugin.envKeys ?? []) + (plugin.missingEnvKeys ?? []))).sorted() }

    private struct Reply: Decodable { let plugin: ManagedPlugin? }
    private func update(_ key: String, _ patch: [String: JSONValue], done: String) async -> Bool {
        await client.run(key, done: done) {
            let r: Reply = try await client.call("mcp.update", patch.merging(["id": .string(plugin.id)]) { a, _ in a })
            if let p = r.plugin { plugin = p }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                BrandTile(id: plugin.id, name: plugin.name, size: 56)
                VStack(alignment: .leading, spacing: 5) {
                    Text(plugin.name).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.ink)
                    if let c = plugin.lastCheck { StatusChip(text: c.ok ? "连接正常" : "连接失败", tone: c.ok ? .good : .attention) } else { StatusChip(text: "未检查") }
                }
            }
            if let d = plugin.description, !d.isEmpty { Text(d).font(.system(size: 14)).foregroundStyle(Theme.ink2) }
            if let e = plugin.lastCheck?.error, plugin.lastCheck?.ok == false { Text(e).font(.system(size: 13)).foregroundStyle(Theme.attentionText) }
            Button { Task { await check() } } label: {
                HStack(spacing: 8) { if client.busy == "check" { SquareSpinner(size: 13, tint: Theme.ink2) }; Text("检查连接") }.frame(maxWidth: .infinity)
            }.buttonStyle(SecondaryRingButtonStyle()).disabled(client.busy != nil || client.target?.canConfirmWrites != true)
        }.frame(maxWidth: .infinity, alignment: .leading).surfaceCard(radius: 20, padding: 16)
    }

    private func check() async {
        await client.run("check") {
            try await client.send("mcp.check", ["id": .string(plugin.id)], timeout: 65)
            let t: ManagedTools = try await client.call("plugins.list")
            if let p = t.customPlugins.first(where: { $0.id == plugin.id }) { plugin = p }
        }
    }

    private var secrets: some View {
        CardSection(title: "密钥", note: "保存在电脑上，手机不会读回已有的值。") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(keys, id: \.self) { k in
                    let missing = plugin.missingKeys.contains(k)
                    VStack(alignment: .leading, spacing: 7) {
                        HStack { Text(k).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink); Spacer(); StatusChip(text: missing ? "未填写" : "已设置", tone: missing ? .attention : .good) }
                        SecureField(missing ? "粘贴密钥" : "输入新值以替换", text: Binding(get: { env[k] ?? "" }, set: { env[k] = $0 }))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                    }
                }
                HStack {
                    Spacer()
                    BusyButton(client: client, key: "env", title: "保存密钥", solid: true) {
                        let filled = env.filter { !$0.value.isEmpty }.mapValues { JSONValue.string($0) }
                        if await update("env", ["env": .object(filled)], done: "密钥已保存到电脑") { env = [:] }
                    }.disabled(env.values.allSatisfy(\.isEmpty))
                }
            }.padding(14)
        }
    }

    private var access: some View {
        CardSection(title: "可使用的智能体") {
            ForEach(Array(installed.enumerated()), id: \.element.id) { i, a in
                if i > 0 { RowDivider(inset: 62) }
                let on = plugin.agents?.contains(a.id) ?? true
                Button { toggleAgent(a.id, on) } label: {
                    CardRow(title: a.name) {
                        AgentMark(agentId: a.id, size: 22).frame(width: 36, height: 36).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    } trail: {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(on ? Theme.ink : Theme.faint)
                    }
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                .disabled(!client.canEdit || client.busy != nil || (on && (plugin.agents?.count ?? installed.count) <= 1))
            }
        }
    }

    private func toggleAgent(_ id: String, _ on: Bool) {
        var next = Set(plugin.agents ?? installed.map(\.id))
        if on { next.remove(id) } else { next.insert(id) }
        // 全选即不限制，以后新装的智能体也能用。
        let all = installed.allSatisfy { next.contains($0.id) }
        Task { _ = await update("agents", ["agents": all ? .null : .array(next.sorted().map { .string($0) })], done: "已更新") }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    if !keys.isEmpty { secrets }
                    if !installed.isEmpty { access }
                    if let list = plugin.lastCheck?.tools, !list.isEmpty {
                        CardSection(title: "工具 \(list.count)") {
                            ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                                if i > 0 { RowDivider(inset: 14) }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(t.name).font(.system(size: 13.5, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink)
                                    if let d = t.description, !d.isEmpty { Text(d).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineLimit(3) }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                            }
                        }
                    }
                    CardSection { ActionRow(title: "移除", icon: "trash", danger: true) { removing = plugin } }.disabled(!client.canEdit || client.busy != nil)
                }.padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle(plugin.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmRemoval("移除「\(plugin.name)」？", item: $removing, action: "移除", message: "电脑上的智能体将不能再使用它，已保存的密钥也会删除。") { p in
                if await client.run("remove", done: "已移除", { try await client.send("mcp.remove", ["id": .string(p.id)]) }) { dismiss() }
            }
        }
    }
}

struct AddMcpSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    @State private var name = ""
    @State private var config = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("配置").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("网址、npx 命令或 JSON 配置", text: $config, axis: .vertical).lineLimit(5...12)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                        Button { if let t = UIPasteboard.general.string { config = t } } label: { Label("从剪贴板粘贴", systemImage: "doc.on.clipboard") }
                            .buttonStyle(PillButtonStyle())
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("名称（可选）").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("自动识别", text: $name).inputField()
                    }
                    Label("命令会在 \(client.target?.name ?? "电脑") 上运行，请只添加可信来源。", systemImage: "exclamationmark.shield")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                }.surfaceCard(radius: 20, padding: 16).padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("添加 MCP").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "add" { SquareSpinner(size: 15, tint: Theme.ink2) } else {
                        Button("添加") {
                            Task {
                                if await client.run("add", done: "已添加", {
                                    try await client.send("mcp.add", ["rawInput": .string(config), "name": .string(name)])
                                }) { dismiss() }
                            }
                        }.disabled(config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || client.busy != nil)
                    }
                }
            }
        }
    }
}

private struct SkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    let skill: ManagedTools.Skill
    @State private var text: String?
    private struct Reply: Decodable { let content: String? }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let text { Text(text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
                else { SquareSpinner(size: 18, tint: Theme.ink3).padding(40) }
            }
            .navigationTitle(skill.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task {
                do { text = try await client.call("skills.read", ["id": .string(skill.id)], as: Reply.self).content ?? "" }
                catch { text = ManageClient.explain(error) }
            }
        }
    }
}

// MARK: - Marketplace

private struct MarketPage: View {
    let client: ManageClient
    @Binding var path: [AppRoute]
    private struct Data { var market: ManagedMarket; var installedApps: [WorkspaceAppDescriptor] }
    @State private var data: Data?
    @State private var query = ""
    @State private var removing: ManagedMarket.Item?
    @State private var tab = 0

    @ViewBuilder private func workspaceAppControl(_ p: ManagedMarket.Item, descriptor: WorkspaceAppDescriptor?) -> some View {
        let isEnabled = descriptor?.enabled ?? (p.enabled == true)
        let canOpen = (descriptor?.enabled == true && descriptor?.hasUI == true) || (p.installed == true && isEnabled && p.hasUI)
        if client.busy == p.id { SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 58) }
        else if p.installed == true || descriptor != nil {
            HStack(spacing: 6) {
                if canOpen {
                    Button("打开") {
                        Haptics.tap()
                        path.append(.pluginApp(hostId: client.hostId, pluginId: p.id, title: descriptor?.displayName ?? p.name))
                    }
                    .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                }
                if p.updateAvailable == true {
                    BusyButton(client: client, key: p.id, title: "更新", solid: true) {
                        await change(p.id, "marketplace.update", ["id": .string(p.id)], done: "已更新 \(p.name)", timeout: 185)
                    }
                }
                Menu {
                    Button(isEnabled ? "停用" : "启用") {
                        Task {
                            await change(p.id, "workspaceApps.setEnabled", ["pluginId": .string(p.id), "enabled": .bool(!isEnabled)], done: isEnabled ? "已停用 \(p.name)" : "已启用 \(p.name)")
                        }
                    }
                    Button("卸载", role: .destructive) { removing = p }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }.disabled(!client.canEdit || client.busy != nil)
            }
        } else if p.hasRemotePackage == true {
            BusyButton(client: client, key: p.id, title: "安装", solid: true) {
                await change(p.id, "marketplace.install", ["id": .string(p.id)], done: "已安装 \(p.name)", timeout: 185)
            }
        }
    }

    @ViewBuilder private func platformControl(_ p: ManagedMarket.Item) -> some View {
        if p.builtin == true { StatusChip(text: "内置") }
        else if client.busy == p.id { SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 58) }
        else if p.installed == true {
            HStack(spacing: 6) {
                if p.updateAvailable == true {
                    BusyButton(client: client, key: p.id, title: "更新", solid: true) {
                        await change(p.id, "marketplace.update", ["id": .string(p.id)], done: "已更新 \(p.name)", timeout: 185)
                    }
                }
                Menu {
                    Button(p.enabled == true ? "停用" : "启用") {
                        Task { await change(p.id, "marketplace.togglePlatform", ["id": .string(p.id), "enabled": .bool(p.enabled != true)], done: "已更新") }
                    }
                    Button("卸载", role: .destructive) { removing = p }
                } label: {
                    if p.updateAvailable == true {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    } else {
                        HStack(spacing: 4) { Text(p.enabled == true ? "已启用" : "已停用"); Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)) }
                            .font(.system(size: 13.5, weight: .medium)).foregroundStyle(p.enabled == true ? Theme.successText : Theme.ink3).frame(minHeight: 44)
                    }
                }.disabled(!client.canEdit || client.busy != nil)
            }
        } else if p.hasRemotePackage == true {
            BusyButton(client: client, key: p.id, title: "安装", solid: true) {
                await change(p.id, "marketplace.install", ["id": .string(p.id)], done: "已安装 \(p.name)", timeout: 185)
            }
        }
    }

    private func updateAll(_ items: [ManagedMarket.Item]) async {
        await client.run("update-all", done: "已更新全部可用插件") {
            for item in items {
                try await client.send("marketplace.update", ["id": .string(item.id)], timeout: 185)
            }
            data = try await load()
        }
    }

    private func load() async throws -> Data {
        async let market: ManagedMarket = client.call("marketplace.status")
        let apps = (try? await client.call("workspaceApps.list", as: WorkspaceAppsListResponse.self))?.apps ?? []
        return try await Data(market: market, installedApps: apps)
    }
    private func matches(_ parts: String?...) -> Bool {
        query.isEmpty || parts.contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }
    private func change(_ key: String, _ method: String, _ params: [String: JSONValue], done: String, timeout: Double = 35) async {
        await client.run(key, done: done) {
            try await client.send(method, params, timeout: timeout)
            data = try await load()
        }
    }

    var body: some View {
        Loaded(value: $data, load: load) { d in
            let descriptorById = Dictionary(uniqueKeysWithValues: d.installedApps.map { ($0.id, $0) })
            let workspaceApps = d.market.allWorkspaceApps.filter { matches($0.name, $0.description, $0.id) }
            let platforms = d.market.platforms.filter { matches($0.name, $0.description, $0.id) }
            let updatable = (d.market.platforms + d.market.allWorkspaceApps).filter { $0.updateAvailable == true && $0.installed == true }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink3)
                TextField("搜索自营应用或平台插件", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint) }.accessibilityLabel("清除") }
            }
            .font(.system(size: 16)).padding(.horizontal, 14).frame(height: 48)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
            FilterTabs(selection: $tab, items: [(0, "全部"), (1, "工作台"), (2, "平台")])
            CardSection {
                Button {
                    Haptics.tap()
                    path.append(.manage(hostId: client.hostId, page: .tools))
                } label: {
                    CardRow(title: "管理本机与第三方 MCP", detail: "已装过的 MCP 无需重装，前往「MCP 与技能」统一共享与控权") {
                        IconTile(systemName: "wrench.and.screwdriver.fill", color: Theme.violet, size: 38)
                    } trail: { Chevron() }
                }
                .buttonStyle(.plain)
            }
            EditNotice(client: client)
            if d.market.autoUpdatePlugins != nil || !updatable.isEmpty {
                CardSection {
                    if let autoUp = d.market.autoUpdatePlugins {
                        CardRow(title: "自动更新官方插件", detail: "启动及每 6 小时静默升级，失败自动回滚") {
                            IconTile(systemName: "arrow.triangle.2.circlepath", color: Theme.ok, size: 36)
                        } trail: {
                            RemoteToggle(client: client, key: "auto-up", isOn: autoUp, label: "自动更新官方插件") { on in
                                await change("auto-up", "marketplace.setAutoUpdate", ["enabled": .bool(on)], done: on ? "已开启自动更新" : "已关闭自动更新")
                            }
                        }
                    }
                    if !updatable.isEmpty {
                        if d.market.autoUpdatePlugins != nil { RowDivider(inset: 14) }
                        CardRow(title: "发现 \(updatable.count) 个插件更新", detail: updatable.map(\.name).joined(separator: "、")) {
                            IconTile(systemName: "arrow.up.circle.fill", color: Theme.attentionDot, size: 36)
                        } trail: {
                            BusyButton(client: client, key: "update-all", title: "全部更新", solid: true) { await updateAll(updatable) }
                        }
                    }
                }
            }
            if d.market.registryStatus != "connected" {
                Label("市场暂时连接不上，只显示已有内容", systemImage: "wifi.exclamationmark").font(.system(size: 13.5)).foregroundStyle(Theme.attentionText)
            }
            if workspaceApps.isEmpty && platforms.isEmpty { EmptyRow(icon: "magnifyingglass", text: query.isEmpty ? "暂无市场内容" : "没有找到「\(query)」") }
            if (tab == 0 || tab == 1), !workspaceApps.isEmpty {
                CardSection(title: "工作台插件", note: "安装后可直接在手机与桌面端打开") {
                    ForEach(Array(workspaceApps.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { RowDivider(inset: 74) }
                        let desc = descriptorById[p.id]
                        let verChip: StatusChip? = {
                            if p.updateAvailable == true, let old = p.installedVersion, let next = p.availableVersion {
                                return StatusChip(text: "v\(old) → v\(next)", tone: .attention, icon: "arrow.up")
                            }
                            if let ver = p.installedVersion ?? p.version, !ver.isEmpty {
                                return StatusChip(text: "v\(ver)")
                            }
                            return nil
                        }()
                        CardRow(title: p.name, detail: p.description, chip: verChip) {
                            RemoteMarketIconView(url: p.safeIconURL, size: 48) {
                                IconTile(systemName: WorkspaceAppHostProtocol.sfSymbol(for: desc?.sidebar?.icon), color: Theme.orange, size: 48)
                            }
                        } trail: {
                            workspaceAppControl(p, descriptor: desc)
                        }
                    }
                }
            }
            if (tab == 0 || tab == 2), !platforms.isEmpty {
                CardSection(title: "平台", note: d.market.registryName.map { "来自 \($0)" }) {
                    ForEach(Array(platforms.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { RowDivider(inset: 74) }
                        let verChip: StatusChip? = {
                            if p.updateAvailable == true, let old = p.installedVersion, let next = p.availableVersion {
                                return StatusChip(text: "v\(old) → v\(next)", tone: .attention, icon: "arrow.up")
                            }
                            if let origin = p.origin, !origin.isEmpty {
                                return StatusChip(text: origin == "hsocial" ? "官方" : origin == "community" ? "社区" : "自定义")
                            }
                            return nil
                        }()
                        CardRow(title: p.name, detail: p.description, chip: verChip) {
                            RemoteMarketIconView(url: p.safeIconURL, size: 48) {
                                BrandTile(id: p.id, name: p.name, size: 48)
                            }
                        } trail: { platformControl(p) }
                    }
                }
            }
        }
        .toolbar {
            Button {
                Task { await client.run("refresh") { data?.market = try await client.call("marketplace.refresh") } }
            } label: { if client.busy == "refresh" { SquareSpinner(size: 15, tint: Theme.ink2) } else { Image(systemName: "arrow.clockwise") } }
            .disabled(client.busy != nil || client.target?.canConfirmWrites != true).accessibilityLabel("刷新市场")
        }
        .confirmRemoval("卸载「\(removing?.name ?? "")」？", item: $removing, action: "卸载", message: "卸载后，电脑上的智能体不能再使用这个平台。") { p in
            await change(p.id, "marketplace.uninstall", ["id": .string(p.id)], done: "已卸载")
        }
    }
}

// MARK: - Accounts

private struct AccountsPage: View {
    let client: ManageClient
    @Binding var path: [AppRoute]
    @State private var data: ManagedAccounts?
    @State private var pending: LoginWindow?
    @State private var removing: ManagedAccounts.Account?
    @State private var renaming: ManagedAccounts.Account?
    @State private var label = ""
    private struct Capture: Decodable { let status: String?; let message: String? }
    private struct Status: Decodable { let loggedIn: Bool; let name: String? }

    private var headless: Bool { client.target?.headless == true || client.target?.isLinuxNode == true }
    private func load() async throws -> ManagedAccounts { try await client.call("auth.overview") }
    private func key(_ a: ManagedAccounts.Account) -> [String: JSONValue] { ["platform": .string(a.platform), "account": .string(a.account)] }
    private func change(_ a: ManagedAccounts.Account, _ method: String, _ extra: [String: JSONValue] = [:], done: String) async {
        await client.run(a.id, done: done) {
            try await client.send(method, key(a).merging(extra) { _, b in b })
            data = try await load()
        }
    }
    private func setPending(_ w: LoginWindow?) { pending = w; ManageClient.loginWindows[client.hostId] = w }

    var body: some View {
        Loaded(value: $data, load: load) { d in
            let all = d.platforms.flatMap(\.accounts)
            let bad = all.filter { $0.status != "healthy" }.count
            Overview(items: [("\(all.count)", "已登录账号", .neutral), ("\(all.count - bad)", "状态正常", .neutral), ("\(bad)", "需要处理", bad > 0 ? .attention : .neutral)])
            EditNotice(client: client)
            if let pending { loginSection(pending, d) }
            ForEach(d.platforms.filter { !$0.accounts.isEmpty }) { p in
                CardSection {
                    HStack(spacing: 12) {
                        BrandTile(id: p.platformId, name: p.name)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                            Text("\(p.accounts.count) 个账号").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        connectMenu(p, title: "添加")
                    }.padding(14)
                    ForEach(p.accounts) { a in RowDivider(inset: 14); row(a, p) }
                }
            }
            let empty = d.platforms.filter(\.accounts.isEmpty)
            if !empty.isEmpty {
                CardSection(title: "可连接的平台", note: headless ? "这台设备没有桌面，请在有桌面的电脑上登录。" : nil) {
                    ForEach(Array(empty.enumerated()), id: \.element.id) { i, p in
                        if i > 0 { RowDivider() }
                        CardRow(title: p.name, detail: p.supportsChromeCapture == true ? "还没有登录" : "请在电脑上登录") { BrandTile(id: p.platformId, name: p.name) } trail: { connectMenu(p, title: "连接") }
                    }
                }
            }
        }
        .onAppear { pending = ManageClient.loginWindows[client.hostId] }
        .confirmRemoval("退出「\(removing?.display ?? "")」？", item: $removing, action: "退出登录", message: "会删除电脑上保存的登录信息，之后需要重新登录。") {
            await change($0, "auth.logout", done: "已退出")
        }
        .alert("备注名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { a in
            TextField("例如：品牌主号", text: $label)
            Button("取消", role: .cancel) {}
            Button("保存") { Task { await change(a, "auth.updateMeta", ["label": .string(label)].merging(a.endpoint.map { ["endpoint": .string($0)] } ?? [:]) { x, _ in x }, done: "已保存") } }
        }
    }

    @ViewBuilder private func connectMenu(_ p: ManagedAccounts.Platform, title: String) -> some View {
        if !headless, p.supportsChromeCapture == true {
            if client.busy == "capture-\(p.platformId)" || client.busy == "login-\(p.platformId)" { SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 58, height: 44) } else {
                Menu {
                    Button { Task { await capture(p.platformId, nil) } } label: { Label("从电脑的 Chrome 同步登录", systemImage: "arrow.triangle.2.circlepath") }
                    Button {
                        Task { await client.run("login-\(p.platformId)") { setPending(try await client.call("browser.launchSubAccount", ["platform": .string(p.platformId)], timeout: 65)) } }
                    } label: { Label("在电脑上打开登录窗口", systemImage: "macwindow") }
                } label: {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink).padding(.horizontal, 15).frame(height: 32)
                        .background(Theme.subtle, in: Capsule()).frame(minHeight: 44)
                }
                .disabled(!client.canEdit || client.busy != nil || pending != nil).accessibilityLabel("\(title) \(p.name) 账号")
            }
        }
    }

    private func row(_ a: ManagedAccounts.Account, _ p: ManagedAccounts.Platform) -> some View {
        HStack(spacing: 12) {
            Text(String(a.display.prefix(1)).uppercased()).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(Theme.ink2)
                .frame(width: 40, height: 40).background(Theme.subtle, in: Circle())
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(a.status == "healthy" ? Theme.online : Theme.attentionDot).frame(width: 11, height: 11).overlay(Circle().stroke(Theme.card, lineWidth: 2))
                }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(a.display).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                    if a.current == true { StatusChip(text: "当前") }
                }
                Text(a.status == "healthy" ? a.statusText : [a.statusText, a.recommendations?.first].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12.5)).foregroundStyle(a.status == "healthy" ? Theme.ink3 : Theme.attentionText).lineLimit(2)
            }
            Spacer(minLength: 4)
            if client.busy == a.id { SquareSpinner(size: 14, tint: Theme.ink3) } else {
                Menu {
                    Button {
                        path.append(.newSession(hostId: client.hostId, projectId: nil, projectName: nil, prompt: "使用我的 \(p.name) 账号「\(a.account)」："))
                    } label: { Label("用它开始对话", systemImage: "bubble.left") }
                    Button {
                        Task {
                            await client.run(a.id) {
                                let s: Status = try await client.call("auth.status", key(a), timeout: 65)
                                client.model.showToast(icon: s.loggedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                                       text: s.loggedIn ? "登录正常\(s.name.map { " · \($0)" } ?? "")" : "登录已失效，请重新登录", isError: !s.loggedIn)
                            }
                        }
                    } label: { Label("检查登录", systemImage: "checkmark.shield") }
                    if client.canEdit {
                        if a.current != true { Button { Task { await change(a, "auth.use", done: "已切换到 \(a.display)") } } label: { Label("设为当前账号", systemImage: "star") } }
                        Button { label = a.label ?? ""; renaming = a } label: { Label("修改备注", systemImage: "pencil") }
                        Button(role: .destructive) { removing = a } label: { Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right") }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 36).contentShape(Rectangle()) }
                .disabled(client.busy != nil).accessibilityLabel("管理 \(a.display)")
            }
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 10)
    }

    private func loginSection(_ w: LoginWindow, _ d: ManagedAccounts) -> some View {
        let name = d.platforms.first { $0.platformId == w.platform }?.name ?? w.platform
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BrandTile(id: w.platform, name: name)
                VStack(alignment: .leading, spacing: 3) {
                    Text("正在登录 \(name)").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text("窗口已在 \(client.target?.name ?? "电脑") 上打开，登录后回来保存。").font(.system(size: 13)).foregroundStyle(Theme.ink2)
                }
            }
            Button { Task { await capture(w.platform, w) } } label: {
                HStack { if client.busy == "capture-\(w.platform)" { SquareSpinner(size: 14, tint: Theme.onInkFill) }; Text("我已登录，保存账号") }.frame(maxWidth: .infinity)
            }.buttonStyle(InkButtonStyle())
            HStack(spacing: 10) {
                Button { path.append(.remoteScreen(hostId: client.hostId)) } label: { Text("遥控登录窗口").frame(maxWidth: .infinity) }
                Button {
                    Task {
                        // 窗口可能已在电脑上关掉，手机这边都要能退出这一步。
                        try? await client.send("browser.close", ["sessionId": .string(w.sessionId)])
                        setPending(nil)
                    }
                } label: { Text("取消").frame(maxWidth: .infinity) }
            }.buttonStyle(SecondaryRingButtonStyle())
        }
        .padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.attentionRing, lineWidth: 1))
        .disabled(client.busy != nil)
    }

    private func capture(_ platform: String, _ window: LoginWindow?) async {
        await client.run("capture-\(platform)") {
            var params: [String: JSONValue] = ["platform": .string(platform)]
            if let window { params["sessionId"] = .string(window.sessionId) }
            let r: Capture = try await client.call("browser.captureOneClick", params, timeout: 185)
            guard r.status == "saved" else {
                throw RemoteError(code: "login", message: r.message ?? (window == nil ? "电脑的 Chrome 里没有登录这个平台" : "还没有检测到登录，请完成后再试"))
            }
            if let window {
                try? await client.send("browser.close", ["sessionId": .string(window.sessionId)])
                setPending(nil)
            }
            client.model.showToast(icon: "checkmark.circle.fill", text: "账号已保存到电脑")
            data = try await load()
        }
    }
}

// MARK: - Agents

private struct AgentsPage: View {
    let client: ManageClient
    @State private var data: AgentsResponse?

    private func mark(_ id: String) -> some View {
        AgentMark(agentId: id, size: 28).frame(width: 48, height: 48).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func load() async throws -> AgentsResponse {
        let r: AgentsResponse = try await client.call("acp.agents", timeout: 45)
        if let t = client.target { client.model.storeAgents(r, for: t) }
        return r
    }
    private func change(_ key: String, _ method: String, _ params: [String: JSONValue], done: String) async {
        await client.run(key, done: done) {
            try await client.send(method, params, timeout: 185)
            data = try await load()
        }
    }

    var body: some View {
        Loaded(value: $data, load: load) { d in
            let updates = d.installed.filter { $0.updateAvailable == true }
            Overview(items: [("\(d.installed.count)", "已安装", .neutral), ("\(updates.count)", "可更新", updates.isEmpty ? .neutral : .attention), ("\(d.installed.reduce(0) { $0 + $1.models.count })", "可用模型", .neutral)])
            EditNotice(client: client)
            CardSection(title: "已安装") {
                if d.installed.isEmpty { EmptyRow(icon: "cpu", text: "还没有安装智能体，可以从下方选择。") }
                ForEach(Array(d.installed.enumerated()), id: \.element.id) { i, a in
                    if i > 0 { RowDivider(inset: 74) }
                    CardRow(title: a.name, detail: a.capabilities?.summary, chip: StatusChip(text: [a.id == d.defaultAgent ? "默认" : nil, a.installedVersion ?? "已就绪"].compactMap { $0 }.joined(separator: " · "))) { mark(a.id) } trail: {
                        if a.updateAvailable == true, a.supportsAutoUpdate == true {
                            BusyButton(client: client, key: a.id, title: "更新", solid: true) { await change(a.id, "acp.updateAgent", ["agentId": .string(a.id)], done: "\(a.name) 已更新") }
                        }
                    }
                }
            }
            let missing = d.agents.filter { !$0.installed }
            if !missing.isEmpty {
                CardSection(title: "可安装", note: "安装后需要在电脑上登录一次。") {
                    ForEach(Array(missing.enumerated()), id: \.element.id) { i, a in
                        if i > 0 { RowDivider(inset: 74) }
                        CardRow(title: a.name, detail: a.supportsAutoInstall == true ? a.vendor : "需要在电脑上手动安装") { mark(a.id) } trail: {
                            if a.supportsAutoInstall == true {
                                BusyButton(client: client, key: a.id, title: "安装") { await change(a.id, "acp.installAgent", ["agentId": .string(a.id)], done: "\(a.name) 已安装，首次使用需在电脑上登录") }
                            }
                        }
                    }
                }
            }
            CardSection(title: "更新") {
                if let s = d.agentSettings {
                    CardRow(title: "自动更新", detail: "发现新版本后由电脑自动安装") { IconTile(systemName: "arrow.triangle.2.circlepath", color: Theme.ok, size: 40) } trail: {
                        RemoteToggle(client: client, key: "auto", isOn: s.autoUpdateEnabled, label: "自动更新") {
                            await change("auto", "acp.updateAgentSettings", ["autoUpdateEnabled": .bool($0)], done: "已更新")
                        }
                    }
                    RowDivider(inset: 14)
                }
                ActionRow(title: "检查更新", icon: "arrow.clockwise", busy: client.busy == "check") { Task { await change("check", "acp.checkAgentUpdates", [:], done: "检查完成") } }
                    .disabled(client.busy != nil || client.target?.canConfirmWrites != true)
            }
        }
        .toolbar {
            if let id = client.busy, data?.agents.contains(where: { $0.id == id }) == true {
                Button("停止") { Task { try? await client.send("acp.cancelAgentJob", ["agentId": .string(id)]) } }
            }
        }
    }
}

// MARK: - Projects & source

private struct ProjectsPage: View {
    let client: ManageClient
    @Binding var path: [AppRoute]
    @State private var data: ManagedProjects?
    @State private var adding = false
    @State private var newPath = ""
    @State private var removing: ManagedProjects.Project?

    private func load() async throws -> ManagedProjects { try await client.call("projects.list") }
    private func change(_ key: String, _ method: String, _ params: [String: JSONValue], done: String) async {
        await client.run(key, done: done) {
            try await client.send(method, params)
            data = try await load()
            if let t = client.target { try? await client.model.loadProjects(t) }
        }
    }

    var body: some View {
        Loaded(value: $data, load: load) { d in
            if d.projects.isEmpty { EmptyRow(icon: "folder.badge.plus", text: "还没有项目。点右上角添加电脑上的文件夹。") }
            ForEach(d.projects) { p in
                CardSection {
                    HStack(spacing: 0) {
                        Button { path.append(.manage(hostId: client.hostId, page: .folder(projectId: p.id, name: p.name, dir: ""))) } label: {
                            CardRow(title: p.name, detail: p.path, chip: p.exists == false ? StatusChip(text: "无法访问", tone: .attention) : p.isGit == true ? StatusChip(text: p.branch ?? "HEAD", icon: "arrow.triangle.branch") : nil) {
                                IconTile(systemName: "folder.fill", color: Color(light: 0x2B8FD9, dark: 0x55B4F7), size: 48)
                            } trail: { if p.exists != false { Chevron() } }
                        }.buttonStyle(.plain).disabled(p.exists == false)
                        Menu { Button("从列表移除", role: .destructive) { removing = p } } label: {
                            Image(systemName: "ellipsis").foregroundStyle(Theme.ink3).frame(width: 44, height: 48).contentShape(Rectangle())
                        }.disabled(client.busy != nil).accessibilityLabel("管理 \(p.name)")
                    }
                    if p.isGit == true { RowDivider(inset: 14); share("共享 Git 改动", "写入确认权限的设备也能复核差异", p, p.shareGit, "projects.shareGit") }
                    RowDivider(inset: 14)
                    share("共享交付文件", "其他设备可以查看 exports/", p, p.shareExports, "projects.shareExports")
                }
            }
        }
        .toolbar { Button { newPath = ""; adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("添加项目") }
        .alert("添加项目", isPresented: $adding) {
            TextField("电脑上的文件夹路径", text: $newPath).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("添加") { Task { await change("add", "projects.add", ["path": .string(newPath)], done: "已添加") } }
        } message: { Text("填写 \(client.target?.name ?? "电脑") 上的完整路径。") }
        .confirmRemoval("移除「\(removing?.name ?? "")」？", item: $removing, action: "移除", message: "只从列表移除，不会删除电脑上的文件。") {
            await change($0.id, "projects.remove", ["id": .string($0.id)], done: "已移除")
        }
    }

    private func share(_ title: String, _ detail: String, _ p: ManagedProjects.Project, _ on: Bool?, _ method: String) -> some View {
        CardRow(title: title, detail: detail) { EmptyView() } trail: {
            RemoteToggle(client: client, key: method + p.id, isOn: on == true, label: title) {
                await change(method + p.id, method, ["id": .string(p.id), "enabled": .bool($0)], done: "已更新")
            }
        }
    }
}

private struct FolderPage: View {
    let client: ManageClient
    let projectId: String
    let name: String
    let dir: String
    @Binding var path: [AppRoute]
    @State private var data: ProjectFolder?

    var body: some View {
        Loaded(value: $data, load: { try await client.call("projects.files", ["projectId": .string(projectId), "relDir": .string(dir)]) }) { d in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    Image(systemName: "folder.fill").foregroundStyle(Color(hex: 0x3DAAF5))
                    Text(name)
                    ForEach(Array(dir.split(separator: "/").enumerated()), id: \.offset) { _, part in Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.faint); Text(part) }
                }.font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2).padding(.horizontal, 4)
            }.accessibilityElement(children: .combine)
            CardSection(note: d.entries.count >= 300 ? "只显示前 300 项。" : nil) {
                if d.entries.isEmpty { EmptyRow(icon: "folder", text: "空文件夹") }
                LazyVStack(spacing: 0) {
                    ForEach(d.entries) { e in
                        Button {
                            path.append(e.isDir ? .manage(hostId: client.hostId, page: .folder(projectId: projectId, name: name, dir: e.relPath))
                                        : .file(hostId: client.hostId, viaHostId: client.target?.viaHostId, target: "project-files/\(projectId)/\(e.relPath)", name: e.name))
                        } label: {
                            CardRow(title: e.name, detail: e.isDir ? nil : e.size.map { Int64($0).formatted(.byteCount(style: .file)) }) {
                                let look = Self.look(e)
                                IconTile(systemName: look.0, color: look.1, size: 36)
                            } trail: { if e.isDir { Chevron() } }
                        }.buttonStyle(.plain)
                        if e.id != d.entries.last?.id { RowDivider(inset: 62) }
                    }
                }
            }
        }
    }

    private static func look(_ e: ProjectFolder.Entry) -> (String, Color) {
        if e.isDir { return ("folder.fill", Color(light: 0x2B8FD9, dark: 0x55B4F7)) }
        switch (e.name as NSString).pathExtension.lowercased() {
        case "swift", "ts", "tsx", "js", "mjs", "jsx", "py", "rs", "go", "java", "kt", "c", "cpp", "h", "rb", "sh", "css", "html": return ("chevron.left.forwardslash.chevron.right", Theme.violet)
        case "png", "jpg", "jpeg", "webp", "gif", "svg", "heic": return ("photo", Color(light: 0x0F8F78, dark: 0x35BDA3))
        case "json", "yaml", "yml", "toml", "xml", "lock": return ("curlybraces", Color(light: 0xC27A00, dark: 0xE0A63A))
        case "pdf", "docx", "pptx", "xlsx", "csv": return ("doc.richtext", Theme.attentionDot)
        default: return ("doc.text", Theme.ink2)
        }
    }
}

// MARK: - Usage

private struct UsagePage: View {
    let client: ManageClient
    private struct Bundle {
        var usage: ManagedUsage
        var quotas: UsageQuotas?
        var sessions: UsageSessionsResponse?
        var sessionsRange: String
    }
    @State private var data: Bundle?
    @State private var range = "7d"
    @State private var picked: Int?
    @State private var loadingMoreSessions = false
    @State private var sessionsGeneration = 0

    private func tokens(_ n: Double?) -> String { (n ?? 0).formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }

    private func load() async throws -> Bundle {
        let reqRange = range
        async let summary: ManagedUsage = client.call("usage.summary", timeout: 65)
        async let quotas: UsageQuotas? = try? client.call("usage.quotas", timeout: 25)
        async let sessions: UsageSessionsResponse? = try? client.call("usage.sessions", [
            "range": .string(reqRange), "page": .number(1), "pageSize": .number(15),
        ], timeout: 30)
        sessionsGeneration &+= 1
        return try await Bundle(usage: summary, quotas: quotas, sessions: sessions, sessionsRange: reqRange)
    }

    var body: some View {
        Loaded(value: $data, load: load) { b in
            if let providers = b.quotas?.providers.filter({ $0.windows?.contains { $0.usedPercent != nil } == true }), !providers.isEmpty {
                quotaSummarySection(providers)
            }
            FilterTabs(selection: $range, items: [("1d", "今天"), ("7d", "7 天"), ("30d", "30 天")])
            if let r = b.usage.ranges[range] { report(r) } else { EmptyRow(icon: "chart.bar", text: "这段时间没有用量") }
            if b.sessionsRange == range, let ledger = b.sessions, !ledger.items.isEmpty {
                sessionsLedgerSection(ledger)
            }
        }
        .task(id: range) {
            picked = nil
            guard data != nil, data?.sessionsRange != range else { return }
            let reqRange = range
            sessionsGeneration &+= 1
            let gen = sessionsGeneration
            loadingMoreSessions = false
            if let res: UsageSessionsResponse = try? await client.call("usage.sessions", [
                "range": .string(reqRange), "page": .number(1), "pageSize": .number(15),
            ], timeout: 30), !Task.isCancelled, range == reqRange, sessionsGeneration == gen {
                data?.sessions = res
                data?.sessionsRange = reqRange
            }
        }
    }

    private func quotaSummarySection(_ providers: [UsageQuotas.Provider]) -> some View {
        CardSection(title: "官方额度余量") {
            ForEach(Array(providers.enumerated()), id: \.element.id) { idx, p in
                if idx > 0 { RowDivider(inset: 14) }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(p.windows?.filter { $0.usedPercent != nil } ?? []) { w in
                        let used = min(max(w.usedPercent ?? 0, 0), 100)
                        let remain = max(0, 100 - used)
                        VStack(spacing: 5) {
                            HStack {
                                AgentMark(agentId: p.agentId, size: 15)
                                Text("\(p.name) · \(w.label)").foregroundStyle(Theme.ink)
                                Spacer()
                                Text("剩余 \(Int(remain.rounded()))%").foregroundStyle(remain <= 15 ? Theme.attentionText : Theme.ink2).monospacedDigit()
                            }
                            .font(.system(size: 13))
                            GeometryReader { g in
                                Capsule().fill(Theme.subtle).overlay(alignment: .leading) {
                                    Capsule().fill(remain <= 15 ? Theme.attentionDot : Theme.ok)
                                        .frame(width: max(4, g.size.width * remain / 100))
                                }
                            }
                            .frame(height: 5)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private func sessionsLedgerSection(_ ledger: UsageSessionsResponse) -> some View {
        CardSection(title: "会话账单明细 (\(ledger.total))") {
            ForEach(Array(ledger.items.enumerated()), id: \.element.id) { idx, s in
                if idx > 0 { RowDivider(inset: 52) }
                HStack(spacing: 11) {
                    AgentMark(agentId: s.agentId, size: 18)
                        .frame(width: 32, height: 32)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(s.project?.isEmpty == false ? (s.project ?? s.sessionKey) : (s.model ?? s.sessionKey))
                            .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        HStack(spacing: 6) {
                            if let m = s.model, !m.isEmpty { Text(m).lineLimit(1) }
                            if let hit = s.cacheHitRate, hit > 0 {
                                Text("缓存 \(Int(min(100, hit).rounded()))%")
                            }
                        }
                        .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 6)
                    Text(tokens(s.totalTokens))
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            if ledger.page < ledger.totalPages {
                RowDivider(inset: 14)
                ActionRow(title: "加载更多会话账单", icon: "arrow.down.circle", busy: loadingMoreSessions) {
                    Task { await loadMoreSessions() }
                }
                .disabled(loadingMoreSessions)
            }
        }
    }

    private func loadMoreSessions() async {
        guard !loadingMoreSessions, let cur = data?.sessions, data?.sessionsRange == range, cur.page < cur.totalPages else { return }
        let reqRange = range
        let gen = sessionsGeneration
        let nextPage = cur.page + 1
        loadingMoreSessions = true
        defer { loadingMoreSessions = false }
        if let more: UsageSessionsResponse = try? await client.call("usage.sessions", [
            "range": .string(reqRange), "page": .number(Double(nextPage)), "pageSize": .number(15),
        ], timeout: 30), !Task.isCancelled, range == reqRange, sessionsGeneration == gen {
            let existing = data?.sessions?.items ?? cur.items
            var seen = Set(existing.map(\.id))
            let merged = existing + more.items.filter { seen.insert($0.id).inserted }
            data?.sessions = UsageSessionsResponse(
                items: merged,
                total: more.total,
                page: more.page,
                pageSize: more.pageSize,
                totalPages: more.totalPages
            )
        }
    }

    private struct Segment: Identifiable { let index: Int; let agent: String; let value: Double; var id: String { "\(index)-\(agent)" } }

    @ViewBuilder private func report(_ r: ManagedUsage.Range) -> some View {
        let series = r.series ?? []
        let agents = (r.byAgent ?? []).filter { ($0.totalTokens ?? 0) > 0 }.sorted { ($0.totalTokens ?? 0) > ($1.totalTokens ?? 0) }
        let point = picked.flatMap { series.indices.contains($0) ? series[$0] : nil }
        let total = r.bucket.totalTokens ?? 0, before = r.previousBucket?.totalTokens ?? 0
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(point.map { $0.label ?? $0.key } ?? "总 Token").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink3)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(tokens(point.map { $0.totalTokens ?? 0 } ?? total)).font(.system(size: 42, weight: .semibold, design: .rounded)).foregroundStyle(Theme.ink).contentTransition(.numericText())
                    if point == nil, before > 0 {
                        let change = (total - before) / before
                        StatusChip(text: "较上期 \(abs(change).formatted(.percent.precision(.fractionLength(0))))", icon: change >= 0 ? "arrow.up" : "arrow.down")
                    }
                }
            }
            if !series.isEmpty { chart(series) }
            if agents.count > 1 {
                HStack(spacing: 14) {
                    ForEach(agents.prefix(4)) { a in
                        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2.5).fill(AgentMark.chartColor(a.agentId)).frame(width: 9, height: 9); Text(name(a.agentId)).lineLimit(1) }
                    }
                }.font(.system(size: 12)).foregroundStyle(Theme.ink2)
            }
        }.surfaceCard(radius: 20, padding: 18)
        let cacheRead = r.bucket.cacheReadTokens ?? 0
        let cacheWrite = r.bucket.cacheWriteTokens ?? 0
        let inputTotal = (r.bucket.inputTokens ?? 0) + cacheRead + cacheWrite
        let cacheRate = inputTotal > 0 ? cacheRead / inputTotal : 0
        Overview(items: [
            (tokens(r.bucket.inputTokens), "输入", .neutral),
            (tokens(r.bucket.outputTokens), "输出", .neutral),
            (cacheRead > 0 ? cacheRate.formatted(.percent.precision(.fractionLength(0))) : tokens(r.bucket.requests), cacheRead > 0 ? "缓存命中" : "请求", .neutral),
        ])
        if !agents.isEmpty {
            CardSection(title: "智能体") {
                ForEach(Array(agents.enumerated()), id: \.element.id) { i, a in
                    if i > 0 { RowDivider(inset: 62) }
                    let share = total > 0 ? min(1, (a.totalTokens ?? 0) / total) : 0
                    HStack(spacing: 12) {
                        AgentMark(agentId: a.agentId, size: 22).frame(width: 36, height: 36).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        VStack(spacing: 8) {
                            HStack {
                                Text(name(a.agentId)).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                                Spacer()
                                Text(tokens(a.totalTokens)).foregroundStyle(Theme.ink)
                                Text(share.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(Theme.ink3).frame(width: 40, alignment: .trailing)
                            }.font(.system(size: 13.5)).monospacedDigit()
                            GeometryReader { g in
                                Capsule().fill(Theme.subtle).overlay(alignment: .leading) { Capsule().fill(AgentMark.chartColor(a.agentId)).frame(width: max(4, g.size.width * share)) }
                            }.frame(height: 5)
                        }
                    }.padding(14).accessibilityElement(children: .combine)
                }
            }
        }
        if let models = r.byModel?.filter({ ($0.totalTokens ?? 0) > 0 }), !models.isEmpty {
            CardSection(title: "模型") {
                ForEach(Array(models.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { RowDivider(inset: 46) }
                    HStack(spacing: 12) {
                        AgentMark(agentId: m.agentId, size: 18)
                        Text(m.model).font(.system(size: 14.5)).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer()
                        Text(tokens(m.totalTokens)).font(.system(size: 13.5)).monospacedDigit().foregroundStyle(Theme.ink2)
                    }.padding(.horizontal, 14).frame(minHeight: 46)
                }
            }
        }
    }

    private func name(_ id: String) -> String { client.model.agentName(hostId: client.hostId, viaHostId: client.target?.viaHostId, agentId: id) }

    private func chart(_ series: [ManagedUsage.Point]) -> some View {
        let segments = series.enumerated().flatMap { i, p -> [Segment] in
            let by = p.byAgent ?? [:]
            let known = AgentMark.chartOrder.compactMap { a in by[a].flatMap { $0 > 0 ? Segment(index: i, agent: a, value: $0) : nil } }
            let rest = (p.totalTokens ?? 0) - known.reduce(0) { $0 + $1.value }
            return known + (rest > 0.5 ? [Segment(index: i, agent: "other", value: rest)] : [])
        }
        return Chart(segments) { s in
            BarMark(x: .value("时间", s.index), y: .value("Token", s.value), width: .fixed(series.count > 12 ? 6 : 18))
                .foregroundStyle(AgentMark.chartColor(s.agent)).cornerRadius(3)
                .opacity(picked == nil || picked == s.index ? 1 : 0.3)
        }
        .chartXScale(domain: -0.5...(Double(series.count) - 0.5))
        .chartXSelection(value: $picked)
        .chartXAxis {
            AxisMarks(values: Array(stride(from: 0, to: series.count, by: max(1, series.count / 6)))) { v in
                AxisValueLabel(anchor: .top, horizontalSpacing: 0) { if let i = v.as(Int.self), series.indices.contains(i) { Text(series[i].label ?? series[i].key).font(.system(size: 10.5)).foregroundStyle(Theme.ink3).fixedSize() } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.lineSubtle)
                AxisValueLabel { if let n = v.as(Double.self) { Text(tokens(n)).font(.system(size: 10.5)).foregroundStyle(Theme.ink3) } }
            }
        }
        .frame(height: 190)
        .accessibilityLabel("Token 用量趋势")
    }
}

// MARK: - Settings

private struct SettingsPage: View {
    let client: ManageClient
    private struct Data { var config: [(key: String, value: String)]; var market: ManagedMarket; var instructions: String? }
    private struct Instructions: Decodable { let instructions: String? }
    @State private var data: Data?
    @State private var checks: [DoctorReport.Check]?
    @State private var instructions = ""
    @State private var registry = ""
    @State private var key = ""
    @State private var value = ""
    @State private var unsetting: String?

    static func flatten(_ v: JSONValue, _ prefix: String = "") -> [(key: String, value: String)] {
        guard let o = v.object else { return prefix.isEmpty ? [] : [(prefix, v.string ?? "")] }
        return o.keys.sorted().flatMap { flatten(o[$0]!, prefix.isEmpty ? $0 : "\(prefix).\($0)") }
    }
    private func load() async throws -> Data {
        let config = Self.flatten(try await client.call("config.list", as: JSONValue.self))
        let market: ManagedMarket = try await client.call("marketplace.status")
        var text: String?
        if client.canEdit { text = try await client.call("workspace.instructions", as: Instructions.self).instructions ?? "" }
        // 刷新不覆盖还没保存的修改。
        if data == nil || instructions == data?.instructions { instructions = text ?? "" }
        if data == nil || registry == (data?.market.customRegistryUrl ?? "") { registry = market.customRegistryUrl ?? "" }
        return Data(config: config, market: market, instructions: text)
    }

    var body: some View {
        Loaded(value: $data, load: load) { d in
            EditNotice(client: client)
            if d.instructions != nil {
                CardSection(title: "个人指令", note: "这台电脑上的所有智能体都会遵循。") {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("例如：回答使用简体中文，改代码前先说明方案。", text: $instructions, axis: .vertical).lineLimit(5...14).inputField()
                        HStack {
                            Text("\(instructions.count)/6000").font(.system(size: 12)).monospacedDigit().foregroundStyle(instructions.count > 6000 ? Theme.danger : Theme.ink3)
                            Spacer()
                            BusyButton(client: client, key: "instructions", title: "保存", solid: true) {
                                await client.run("instructions", done: "已保存") {
                                    try await client.send("workspace.instructions", ["action": "save", "instructions": .string(instructions)])
                                    data?.instructions = instructions
                                }
                            }.disabled(instructions == d.instructions || instructions.count > 6000)
                        }
                    }.padding(14)
                }
            }
            CardSection(title: "网络代理与配置", note: "代理的账号和密码会被隐藏。") {
                if d.config.isEmpty && !client.canEdit { EmptyRow(icon: "slider.horizontal.3", text: "没有自定义配置") }
                ForEach(d.config, id: \.key) { c in
                    CardRow(title: c.key, detail: c.value) { EmptyView() } trail: {
                        if client.canEdit {
                            Button { unsetting = c.key } label: { Image(systemName: "minus.circle").foregroundStyle(Theme.ink3).frame(width: 44, height: 44) }
                                .buttonStyle(.plain).disabled(client.busy != nil).accessibilityLabel("删除 \(c.key)")
                        }
                    }
                    RowDivider(inset: 14)
                }
                if client.canEdit {
                    VStack(spacing: 10) {
                        TextField("配置项，例如 proxy 或 x.proxy", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                        TextField("值", text: $value).textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                        HStack {
                            Spacer()
                            BusyButton(client: client, key: "config", title: "添加配置", solid: true) {
                                if await client.run("config", done: "已保存", {
                                    try await client.send("config.set", ["key": .string(key.trimmingCharacters(in: .whitespaces)), "value": .string(value.trimmingCharacters(in: .whitespaces))])
                                    data = try await load()
                                }) { key = ""; value = "" }
                            }.disabled(key.isEmpty || value.isEmpty)
                        }
                    }.padding(14)
                }
            }
            CardSection(title: "市场来源", note: "插件会在电脑上运行，请只使用可信来源。") {
                HStack(spacing: 10) {
                    TextField("留空使用官方市场", text: $registry).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().inputField().disabled(!client.canEdit)
                    BusyButton(client: client, key: "registry", title: "保存", solid: true) {
                        await client.run("registry", done: "已保存") { data?.market = try await client.call("marketplace.setRegistry", ["url": .string(registry)]) }
                    }.disabled(registry == (d.market.customRegistryUrl ?? ""))
                }.padding(14)
            }
            CardSection(title: "环境检查") {
                ForEach(checks ?? []) { c in
                    CardRow(title: c.name, detail: c.message) { IconTile(systemName: c.ok ? "checkmark" : "exclamationmark", color: c.ok ? Theme.ok : Theme.attentionDot, size: 34) } trail: { EmptyView() }
                    RowDivider(inset: 14)
                }
                ActionRow(title: checks == nil ? "开始检查" : "重新检查", icon: "stethoscope", busy: client.busy == "doctor") {
                    Task { await client.run("doctor") { checks = try await client.call("doctor.run", as: DoctorReport.self, timeout: 65).checks } }
                }.disabled(client.busy != nil)
            }
        }
        .confirmRemoval("删除配置「\(unsetting ?? "")」？", item: $unsetting, action: "删除", message: "删除后恢复默认值。") { k in
            await client.run("unset", done: "已删除") {
                try await client.send("config.unset", ["key": .string(k)])
                data = try await load()
            }
        }
    }
}
