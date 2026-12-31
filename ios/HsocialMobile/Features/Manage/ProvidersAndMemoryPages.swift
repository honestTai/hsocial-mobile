import SwiftUI

// MARK: - Model Providers & Official Account Login

struct ProvidersPage: View {
    let client: ManageClient
    private struct DataBundle {
        var providers: ManagedProviders
        var quotas: UsageQuotas?
        var logins: [String: AgentLoginStatus]
    }
    @State private var data: DataBundle?
    @State private var selectedAgent = "claude-code"
    @State private var showConnectSheet = false
    @State private var showCcSwitchSheet = false
    @State private var editingItem: ManagedProviders.Item?
    @State private var loginAgentId: String?
    @State private var removingItem: ManagedProviders.Item?

    private static let agentTabs: [(String, String)] = [
        ("claude-code", "Claude"),
        ("codex", "Codex"),
        ("antigravity", "Antigravity"),
        ("kimi", "Kimi"),
        ("gemini", "Gemini"),
        ("qwen", "Qwen"),
        ("opencode", "OpenCode"),
    ]

    private func load() async throws -> DataBundle {
        async let providers: ManagedProviders = client.call("providers.list")
        async let quotas: UsageQuotas? = try? client.call("usage.quotas", timeout: 25)
        // P1-14: agentLogin.status 需要 full 授权，低权限下避免发起 4 个注定被拒的请求
        let logins: [String: AgentLoginStatus]
        if client.canEdit {
            let loginIds = ["claude-code", "codex", "kimi", "antigravity"]
            logins = await withTaskGroup(of: (String, AgentLoginStatus?).self) { group in
                for aid in loginIds {
                    group.addTask {
                        let st: AgentLoginStatus? = try? await client.call("agentLogin.status", ["agentId": .string(aid)], timeout: 15)
                        return (aid, st)
                    }
                }
                var map: [String: AgentLoginStatus] = [:]
                for await (aid, st) in group {
                    if let st { map[aid] = st }
                }
                return map
            }
        } else {
            logins = [:]
        }
        return try await DataBundle(providers: providers, quotas: quotas, logins: logins)
    }

    var body: some View {
        Loaded(value: $data, load: load) { bundle in
            let slot = bundle.providers.agents[selectedAgent]
            let login = bundle.logins[selectedAgent]
            let quotaProvider = bundle.quotas?.providers.first { $0.agentId == selectedAgent }

            FilterTabs(selection: $selectedAgent, items: Self.agentTabs)
            EditNotice(client: client)

            officialAccountCard(slot: slot, login: login, quota: quotaProvider)

            if let slot {
                if let err = slot.error, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attentionDot)
                        Text(err).font(.system(size: 13)).foregroundStyle(Theme.attentionText)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.attentionTint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                providersListCard(slot: slot)
            } else {
                CardSection(title: "API 供应商") {
                    EmptyRow(icon: "checkmark.seal", text: "该智能体使用官方账号登录，无需配置第三方中转。")
                }
            }

            if bundle.providers.ccSwitch == true {
                CardSection(title: "从本机迁移", note: "只读预览 CC Switch 配置，勾选后再导入，不修改原配置。") {
                    ActionRow(title: "从 CC Switch 预览并导入", icon: "square.and.arrow.down") {
                        showCcSwitchSheet = true
                    }
                    .disabled(!client.canEdit || client.busy != nil)
                }
            }
        }
        .sheet(isPresented: $showConnectSheet, onDismiss: { Task { if let next = try? await load() { data = next } } }) {
            ConnectProviderSheet(client: client, agentId: selectedAgent)
        }
        .sheet(item: $editingItem, onDismiss: { Task { if let next = try? await load() { data = next } } }) { item in
            EditProviderSheet(client: client, agentId: selectedAgent, item: item)
        }
        .sheet(isPresented: $showCcSwitchSheet, onDismiss: { Task { if let next = try? await load() { data = next } } }) {
            CcSwitchImportSheet(client: client)
        }
        .sheet(item: Binding(
            get: { loginAgentId.map { IdentifiableString(id: $0) } },
            set: { loginAgentId = $0?.id }
        ), onDismiss: { Task { if let next = try? await load() { data = next } } }) { box in
            AgentOfficialLoginSheet(client: client, agentId: box.id)
        }
        .confirmRemoval("删除供应商「\(removingItem?.name ?? "")」？", item: $removingItem, action: "删除", message: "仅移除保存的卡片与密钥，不会影响官方账号。") { item in
            await client.run("rm-\(item.id)", done: "已删除") {
                try await client.send("providers.remove", ["agentId": .string(selectedAgent), "id": .string(item.id)])
                data = try await load()
            }
        }
    }

    private func officialAccountCard(slot: ManagedProviders.AgentSlot?, login: AgentLoginStatus?, quota: UsageQuotas.Provider?) -> some View {
        let isUsingOfficial = slot == nil || slot?.current == "official"
        let signedIn = login?.signedIn == true
        let supported = login?.supported == true
        let windows = quota?.windows?.filter { $0.usedPercent != nil } ?? []

        return CardSection(title: "官方账号与额度") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AgentMark(agentId: selectedAgent, size: 24)
                        .frame(width: 42, height: 42)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(login?.account?.isEmpty == false ? (login?.account ?? "官方账号") : (signedIn ? "官方账号已登录" : "未检测到官方登录"))
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if isUsingOfficial {
                                StatusChip(text: "当前使用", tone: .good)
                            }
                        }
                        Text(signedIn ? "凭证仅保存在 \(client.target?.name ?? "电脑") 本地" : (supported ? "点击右侧可直接通过官方流程登录" : "请使用下方 API 供应商"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 4)
                    if supported {
                        Button(signedIn ? "切号" : "登录") {
                            Haptics.tap()
                            loginAgentId = selectedAgent
                        }
                        .buttonStyle(PillButtonStyle(solid: !signedIn))
                        .disabled(!client.canEdit || client.busy != nil)
                    }
                }

                if !windows.isEmpty {
                    Divider().overlay(Theme.lineSubtle)
                    ForEach(windows) { w in
                        let used = min(max(w.usedPercent ?? 0, 0), 100)
                        let remain = max(0, 100 - used)
                        VStack(spacing: 5) {
                            HStack {
                                Text(w.label).foregroundStyle(Theme.ink2)
                                Spacer()
                                Text("剩余 \(Int(remain.rounded()))%").foregroundStyle(remain <= 15 ? Theme.attentionText : Theme.ink).monospacedDigit()
                            }
                            .font(.system(size: 12.5))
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

                if slot != nil && !isUsingOfficial {
                    HStack {
                        Spacer()
                        BusyButton(client: client, key: "use-official", title: "切回官方账号") {
                            await client.run("use-official", done: "已切回官方账号") {
                                try await client.send("providers.use", ["agentId": .string(selectedAgent), "id": .string("official")])
                                data = try await load()
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func providersListCard(slot: ManagedProviders.AgentSlot) -> some View {
        CardSection(title: "API 中转与供应商", note: "密钥仅以加密通道发送并保存于电脑端 0600 文件，手机仅展示尾号。") {
            if let unsaved = slot.unsaved, !unsaved.isEmpty {
                CardRow(title: unsaved, detail: [slot.unsavedBase, slot.unsavedTail.flatMap { $0.isEmpty ? nil : "•••\($0)" }].compactMap { $0 }.joined(separator: " · "), chip: StatusChip(text: "外部配置", tone: .attention)) {
                    IconTile(systemName: "doc.badge.gearshape", color: Theme.attentionDot, size: 38)
                } trail: {
                    BusyButton(client: client, key: "adopt", title: "保存卡片") {
                        await client.run("adopt", done: "已收编为供应商卡片") {
                            try await client.send("providers.adopt", ["agentId": .string(selectedAgent)])
                            data = try await load()
                        }
                    }
                }
                RowDivider()
            }

            if slot.items.isEmpty {
                EmptyRow(icon: "network", text: "还没有添加第三方中转站")
            } else {
                ForEach(Array(slot.items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { RowDivider(inset: 14) }
                    let active = slot.current == item.id
                    let subtitle = [
                        item.base?.replacingOccurrences(of: "https://", with: ""),
                        item.keyTail.flatMap { $0.isEmpty ? nil : "•••\($0)" },
                        item.modelSummary,
                    ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                                    if active { StatusChip(text: "当前使用", tone: .good) }
                                }
                                if !subtitle.isEmpty {
                                    Text(subtitle).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink3).lineLimit(2)
                                }
                                if let note = item.note, !note.isEmpty {
                                    Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 6)
                            if !active {
                                BusyButton(client: client, key: "use-\(item.id)", title: "切换", solid: true) {
                                    await client.run("use-\(item.id)", done: "已切换至 \(item.name)") {
                                        try await client.send("providers.use", ["agentId": .string(selectedAgent), "id": .string(item.id)])
                                        data = try await load()
                                    }
                                }
                            }
                        }

                        // Multi-model quick switcher chips (v0.8.1)
                        let modelChips = (item.modelList ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        if modelChips.count > 1 && selectedAgent != "claude-code" {
                            let activeModel = item.models?.string ?? modelChips.first
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(modelChips, id: \.self) { m in
                                        let isPicked = m == activeModel
                                        Button {
                                            guard !isPicked else { return }
                                            Haptics.select()
                                            Task { await switchProviderModel(item, modelId: m, modelList: modelChips) }
                                        } label: {
                                            Text(m)
                                                .font(.system(size: 11.5, weight: isPicked ? .semibold : .medium, design: .monospaced))
                                                .foregroundStyle(isPicked ? Theme.onInkFill : Theme.ink2)
                                                .padding(.horizontal, 9)
                                                .frame(height: 25)
                                                .background(isPicked ? Theme.inkFill : Theme.subtle, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!client.canEdit || client.busy != nil)
                                    }
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                Task { await testProvider(item) }
                            } label: {
                                if client.busy == "test-\(item.id)" {
                                    SquareSpinner(size: 12, tint: Theme.ink3).frame(width: 44)
                                } else {
                                    Text("测速")
                                }
                            }
                            .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                            .disabled(!client.canEdit || client.busy != nil)

                            if client.canEdit {
                                Button("配置与同步") {
                                    Haptics.tap()
                                    editingItem = item
                                }
                                .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                                .disabled(client.busy != nil)

                                Button("删除") { removingItem = item }
                                    .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                                    .disabled(client.busy != nil)
                            }
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }

            RowDivider(inset: 14)
            ActionRow(title: "连接新中转站", icon: "plus") { showConnectSheet = true }
                .disabled(!client.canEdit || client.busy != nil)
        }
    }

    private func switchProviderModel(_ item: ManagedProviders.Item, modelId: String, modelList: [String]) async {
        await client.run("model-\(item.id)-\(modelId)", done: "已切换模型 \(modelId)") {
            var payload: [String: JSONValue] = [
                "id": .string(item.id),
                "name": .string(item.name),
                "models": .string(modelId),
                "modelList": .from(modelList),
            ]
            if let base = item.base { payload["base"] = .string(base) }
            if let note = item.note { payload["note"] = .string(note) }
            if let proto = item.protocolName { payload["protocol"] = .string(proto) }
            if let keyField = item.keyField { payload["keyField"] = .string(keyField) }
            _ = try await client.applyProvider(agentId: selectedAgent, provider: payload)
            data = try await load()
        }
    }

    private func testProvider(_ item: ManagedProviders.Item) async {
        await client.run("test-\(item.id)") {
            let r: ProviderTestResult = try await client.call("providers.test", [
                "agentId": .string(selectedAgent),
                "provider": .object(["id": .string(item.id)]),
            ], timeout: 25)
            let ms = r.ms.map { "\($0) ms" } ?? ""
            let msg: String
            let err: Bool
            switch r.status {
            case "ok":
                msg = "\(item.name) 连通正常 · \(ms) · \(r.models?.count ?? 0) 个模型"
                err = false
            case "auth":
                msg = "\(item.name) 拒绝了该 Key（鉴权失败）"
                err = true
            case "reachable":
                msg = "\(item.name) 地址可达 \(ms)，但未返回模型列表（HTTP \(r.code ?? 0)）"
                err = true
            default:
                msg = "\(item.name) 暂时不可达 \(ms)"
                err = true
            }
            client.model.showToast(icon: err ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", text: msg, isError: err)
        }
    }
}

private struct IdentifiableString: Identifiable { let id: String }

// MARK: - Connect Provider Sheet

private struct ConnectProviderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    let agentId: String

    @State private var name = ""
    @State private var base = ""
    @State private var key = ""
    @State private var modelName = ""

    private var canSubmit: Bool {
        !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && client.busy == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("接口地址").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("https://api.example.com/v1", text: $base)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("API Key").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        SecureField("sk-...", text: $key)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("名称（可选）").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                        TextField("自动根据域名命名", text: $name).inputField()
                    }
                    if agentId != "claude-code" {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("默认模型（可选，留空自动探测）").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                            TextField("例如：gpt-5.4 / kimi-k2.5", text: $modelName)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                        }
                    }
                    Label("连接后会自动探测可用路径与模型并切换生效，密钥仅保存在 \(client.target?.name ?? "电脑") 上。", systemImage: "lock.shield")
                        .font(.system(size: 13)).foregroundStyle(Theme.ink3)
                }
                .surfaceCard(radius: 20, padding: 16)
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("连接中转站").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "connect" { SquareSpinner(size: 15, tint: Theme.ink2) } else {
                        Button("连接并启用") { Task { await connect() } }.disabled(!canSubmit)
                    }
                }
            }
        }
    }

    private func connect() async {
        var provider: [String: JSONValue] = [
            "base": .string(base.trimmingCharacters(in: .whitespacesAndNewlines)),
            "key": .string(key.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty { provider["name"] = .string(cleanName) }
        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanModel.isEmpty && agentId != "claude-code" { provider["models"] = .string(cleanModel) }
        if await client.run("connect", done: "已连接并切换生效", {
            try await client.send("providers.connect", ["agentId": .string(agentId), "provider": .object(provider)], timeout: 45)
        }) {
            dismiss()
        }
    }
}

// MARK: - CC Switch Selective Import Sheet

private struct CcSwitchImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    @State private var items: [CcSwitchPreviewResponse.Item]?
    @State private var selected: Set<String> = []
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let items {
                        if items.isEmpty {
                            EmptyRow(icon: "tray", text: "没有在 CC Switch 中发现可导入的配置")
                        } else {
                            CardSection(title: "选择要导入的配置") {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 { RowDivider(inset: 56) }
                                    let on = selected.contains(item.id)
                                    Button {
                                        guard item.compatible && !item.imported else { return }
                                        Haptics.select()
                                        if on { selected.remove(item.id) } else { selected.insert(item.id) }
                                    } label: {
                                        CardRow(
                                            title: item.name,
                                            detail: [item.agentId, item.base, item.keyTail.flatMap { $0.isEmpty ? nil : "•••\($0)" }].compactMap { $0 }.joined(separator: " · "),
                                            chip: item.imported ? StatusChip(text: "已导入", tone: .good) : (!item.compatible ? StatusChip(text: "暂不兼容") : nil)
                                        ) {
                                            Image(systemName: item.imported ? "checkmark.circle.fill" : (on ? "checkmark.circle.fill" : "circle"))
                                                .font(.system(size: 20))
                                                .foregroundStyle(item.imported ? Theme.ok : (on ? Theme.ink : Theme.faint))
                                        } trail: { EmptyView() }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!item.compatible || item.imported)
                                }
                            }
                        }
                    } else if let errorText {
                        Text(errorText).font(.system(size: 14)).foregroundStyle(Theme.attentionText).padding(20)
                    } else {
                        SquareSpinner(size: 18, tint: Theme.ink3).frame(maxWidth: .infinity).padding(.vertical, 60)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("从 CC Switch 导入").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "import-cc" { SquareSpinner(size: 15, tint: Theme.ink2) } else {
                        Button("导入 (\(selected.count))") {
                            Task {
                                if await client.run("import-cc", done: "已导入选中配置", {
                                    try await client.send("providers.importCcSwitch", ["ids": .array(selected.sorted().map { .string($0) })])
                                }) { dismiss() }
                            }
                        }
                        .disabled(selected.isEmpty || client.busy != nil)
                    }
                }
            }
            .task {
                do {
                    let res: CcSwitchPreviewResponse = try await client.call("providers.previewCcSwitch")
                    items = res.items
                    selected = Set(res.items.filter { $0.compatible && !$0.imported }.map(\.id))
                } catch {
                    errorText = ManageClient.explain(error)
                }
            }
        }
    }
}

// MARK: - Official Agent Login Sheet

private struct AgentOfficialLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    let client: ManageClient
    let agentId: String

    @State private var status: AgentLoginStatus?
    @State private var pasteCode = ""
    @State private var errorText: String?
    @State private var started = false
    @State private var consecutiveFailures = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let current = status {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                AgentMark(agentId: agentId, size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("官方账号登录").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                                    Text(current.state == "done" ? "登录成功，已自动同步到设备" : "在浏览器完成授权，凭证只保存在执行设备本地")
                                        .font(.system(size: 13)).foregroundStyle(Theme.ink2)
                                }
                            }
                            if let code = current.code, !code.isEmpty {
                                HStack {
                                    Text(code).font(.system(size: 20, weight: .bold, design: .monospaced)).foregroundStyle(Theme.ink)
                                    Spacer()
                                    Button("复制验证码") {
                                        UIPasteboard.general.setItems(
                                            [[UIPasteboard.typeAutomatic: code]],
                                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                                        )
                                        client.model.showToast(icon: "doc.on.doc", text: "已复制验证码（2 分钟后自动清除）")
                                    }
                                    .buttonStyle(PillButtonStyle())
                                }
                                .padding(12)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            if let raw = current.url, let url = URL(string: raw) {
                                Button {
                                    openURL(url)
                                } label: {
                                    Label("打开官方授权页面", systemImage: "safari").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(SolidPrimaryButtonStyle())
                            }
                            if current.paste == true && current.state == "waiting" {
                                TextField("粘贴授权后返回的一次性登录码", text: $pasteCode)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled().inputField()
                                Button {
                                    Task {
                                        await client.run("login-submit", done: "已提交登录码") {
                                            self.status = try await client.call("agentLogin.submit", ["agentId": .string(agentId), "code": .string(pasteCode)])
                                        }
                                    }
                                } label: {
                                    Text("提交登录码").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(PrimaryTintButtonStyle())
                                .disabled(pasteCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || client.busy != nil)
                            }
                            if let err = current.error, !err.isEmpty {
                                Text(err).font(.system(size: 13)).foregroundStyle(Theme.dangerText)
                            }
                        }
                        .surfaceCard(radius: 20, padding: 16)
                    } else if let errorText {
                        VStack(spacing: 12) {
                            Text(errorText).font(.system(size: 14)).foregroundStyle(Theme.attentionText).multilineTextAlignment(.center)
                            Button("重试") {
                                self.errorText = nil
                                self.started = false
                                self.consecutiveFailures = 0
                            }
                            .buttonStyle(PillButtonStyle(solid: true))
                        }
                        .frame(maxWidth: .infinity).padding(16)
                    } else {
                        VStack(spacing: 12) {
                            SquareSpinner(size: 20, tint: Theme.ink3)
                            Text("正在启动官方登录流程…").font(.system(size: 14)).foregroundStyle(Theme.ink3)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 52)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("官方登录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: "\(started)-\(scenePhase == .active)") {
                guard scenePhase == .active else { return }
                if !started {
                    started = true
                    do {
                        status = try await client.call("agentLogin.start", ["agentId": .string(agentId)], timeout: 30)
                    } catch {
                        guard !Task.isCancelled else { return }
                        errorText = ManageClient.explain(error)
                        return
                    }
                }
                while !Task.isCancelled && scenePhase == .active && status?.state == "waiting" {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, scenePhase == .active else { break }
                    do {
                        let next: AgentLoginStatus = try await client.call("agentLogin.status", ["agentId": .string(agentId)], timeout: 12)
                        consecutiveFailures = 0
                        status = next
                        if next.state == "done" {
                            Haptics.success()
                            client.model.showToast(icon: "checkmark.circle.fill", text: "官方账号登录成功")
                            break
                        }
                    } catch {
                        consecutiveFailures += 1
                        if consecutiveFailures >= 5 {
                            errorText = "无法查询登录状态：\(ManageClient.explain(error))"
                            status = nil
                            break
                        }
                    }
                }
            }
            .onDisappear {
                // 无论是点击关闭还是手势下滑关闭，仍在等待中时统一取消远端登录进程
                if status?.state == "waiting" {
                    let c = client
                    let aid = agentId
                    Task { try? await c.send("agentLogin.cancel", ["agentId": .string(aid)]) }
                }
            }
        }
    }
}

// MARK: - Device Shared Memory Page

struct MemoryPage: View {
    let client: ManageClient
    @State private var data: ManagedMemory?
    @State private var editing: ManagedMemory.Item?
    @State private var showAdd = false
    @State private var draftText = ""
    @State private var removing: ManagedMemory.Item?

    private func load() async throws -> ManagedMemory { try await client.call("memory.list") }

    var body: some View {
        Loaded(value: $data, load: load) { mem in
            Overview(items: [("\(mem.items.count)", "共享记忆", .neutral), (mem.enabled ? "已开启" : "已停用", "注入状态", .neutral)])
            EditNotice(client: client)

            CardSection(note: "这台设备上的所有智能体都会共用这些偏好与约定；密码、Cookie 与密钥会被自动拒绝。") {
                CardRow(title: "启用共享记忆", detail: "新对话自动注入以下记忆条目") {
                    IconTile(systemName: "brain.head.profile", color: Theme.violet, size: 38)
                } trail: {
                    RemoteToggle(client: client, key: "mem-enable", isOn: mem.enabled, label: "启用共享记忆") { on in
                        await client.run("mem-enable", done: on ? "已启用共享记忆" : "已停用共享记忆") {
                            data = try await client.call("memory.enable", ["enabled": .bool(on)])
                        }
                    }
                }
            }

            CardSection(title: "已记住的内容") {
                if mem.items.isEmpty {
                    EmptyRow(icon: "brain.head.profile", text: "还没有共享记忆。你可以在这里添加，或在对话里说「记住这件事」。")
                } else {
                    ForEach(Array(mem.items.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { RowDivider(inset: 14) }
                        HStack(alignment: .top, spacing: 10) {
                            Button {
                                guard client.canEdit else { return }
                                editing = item
                                draftText = item.text
                                showAdd = true
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(item.text)
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(Theme.ink)
                                        .multilineTextAlignment(.leading)
                                    HStack(spacing: 6) {
                                        StatusChip(text: item.projectId == nil ? "全局生效" : "项目专属")
                                        if let at = item.at {
                                            Text(ScheduleDateFormat.timestamp(at))
                                                .font(.system(size: 11.5).monospacedDigit())
                                                .foregroundStyle(Theme.ink3)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if client.canEdit {
                                Button { removing = item } label: {
                                    Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(Theme.ink3)
                                        .frame(width: 36, height: 36).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(client.busy != nil)
                                .accessibilityLabel("删除记忆")
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    editing = nil
                    draftText = ""
                    showAdd = true
                } label: { Image(systemName: "plus") }
                .disabled(!client.canEdit || client.busy != nil)
                .accessibilityLabel("新增记忆")
            }
        }
        .sheet(isPresented: $showAdd) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("写下希望这台设备所有智能体记住的偏好或约定…", text: $draftText, axis: .vertical)
                        .lineLimit(4...10)
                        .inputField()
                    Text("\(draftText.count)/400 · 请勿填写密钥、密码或 Cookie")
                        .font(.system(size: 12))
                        .foregroundStyle(draftText.count > 400 ? Theme.danger : Theme.ink3)
                    Spacer()
                }
                .padding(16)
                .background(Theme.desk.ignoresSafeArea())
                .navigationTitle(editing == nil ? "新增共享记忆" : "编辑记忆")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            Task {
                                var params: [String: JSONValue] = ["text": .string(draftText)]
                                if let editing { params["id"] = .string(editing.id) }
                                if await client.run("mem-save", done: "已保存记忆", {
                                    data = try await client.call("memory.save", params)
                                }) { showAdd = false }
                            }
                        }
                        .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draftText.count > 400 || client.busy != nil)
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .confirmRemoval("删除这条共享记忆？", item: $removing, action: "删除", message: "删除后不会再自动注入新对话。") { item in
            await client.run("mem-rm", done: "已删除") {
                data = try await client.call("memory.remove", ["id": .string(item.id)])
            }
        }
    }
}

// MARK: - Edit Provider & Multi-Model / Cross-Agent Sync Sheet

private struct EditProviderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    let agentId: String
    let item: ManagedProviders.Item

    @State private var name = ""
    @State private var base = ""
    @State private var key = ""
    @State private var note = ""
    @State private var singleModel = ""
    @State private var modelList: [String] = []
    @State private var newModelInput = ""
    @State private var sonnet = ""
    @State private var opus = ""
    @State private var haiku = ""
    @State private var syncTargets: Set<String> = []
    @State private var syncActivate = true

    private static let syncableAgents: [(id: String, name: String)] = [
        ("claude-code", "Claude Code"),
        ("codex", "Codex"),
        ("kimi", "Kimi Code"),
        ("gemini", "Gemini CLI"),
        ("qwen", "Qwen Code"),
        ("opencode", "OpenCode"),
    ]

    private var otherAgents: [(id: String, name: String)] {
        Self.syncableAgents.filter { $0.id != agentId }
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && client.busy == nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    CardSection(title: "基本连接") {
                        VStack(alignment: .leading, spacing: 14) {
                            field("名称", text: $name, placeholder: "供应商名称")
                            field("接口地址", text: $base, placeholder: "https://api.example.com/v1", isURL: true)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("API Key（留空保持原密钥）").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
                                    Spacer()
                                    if let tail = item.keyTail, !tail.isEmpty {
                                        Text("当前 •••\(tail)").font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink3)
                                    }
                                }
                                SecureField("输入新密钥覆盖，或留空沿用", text: $key)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .inputField()
                            }
                            field("备注（可选）", text: $note, placeholder: "用途或套餐说明")
                        }
                        .padding(14)
                    }

                    if agentId == "claude-code" {
                        CardSection(title: "Claude 模型映射") {
                            VStack(alignment: .leading, spacing: 12) {
                                field("Sonnet 默认模型", text: $sonnet, placeholder: "claude-sonnet-...", mono: true)
                                field("Opus 模型", text: $opus, placeholder: "claude-opus-...", mono: true)
                                field("Haiku 模型", text: $haiku, placeholder: "claude-haiku-...", mono: true)
                            }
                            .padding(14)
                        }
                    } else {
                        CardSection(title: "多模型配置 (\(modelList.count))", note: "点按模型芯片可设为该供应商的默认模型，支持随时一键切换。") {
                            VStack(alignment: .leading, spacing: 12) {
                                if !modelList.isEmpty {
                                    FlowWrapChips(items: modelList, activeItem: singleModel) { picked in
                                        Haptics.select()
                                        singleModel = picked
                                    } onRemove: { removed in
                                        Haptics.tap()
                                        modelList.removeAll { $0 == removed }
                                        if singleModel == removed { singleModel = modelList.first ?? "" }
                                    }
                                }

                                HStack(spacing: 8) {
                                    TextField("添加模型 ID（例如 gpt-5.4 / gemini-2.5-pro）", text: $newModelInput)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .inputField()
                                    Button("添加") {
                                        let m = newModelInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !m.isEmpty else { return }
                                        Haptics.tap()
                                        if !modelList.contains(m) { modelList.append(m) }
                                        if singleModel.isEmpty { singleModel = m }
                                        newModelInput = ""
                                    }
                                    .buttonStyle(PillButtonStyle(solid: true))
                                    .disabled(newModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(14)
                        }
                    }

                    CardSection(title: "同步到其他智能体（可选）", note: "将当前中转配置一键复用到本机其他 AI 智能体，自动适配路径格式。") {
                        VStack(spacing: 0) {
                            ForEach(Array(otherAgents.enumerated()), id: \.element.id) { idx, ag in
                                if idx > 0 { RowDivider(inset: 52) }
                                let picked = syncTargets.contains(ag.id)
                                Button {
                                    Haptics.select()
                                    if picked { syncTargets.remove(ag.id) } else { syncTargets.insert(ag.id) }
                                } label: {
                                    CardRow(title: ag.name) {
                                        AgentMark(agentId: ag.id, size: 20)
                                            .frame(width: 32, height: 32)
                                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    } trail: {
                                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(picked ? Theme.ink : Theme.faint)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            if !syncTargets.isEmpty {
                                RowDivider(inset: 14)
                                Toggle("同步后立即在目标智能体启用", isOn: $syncActivate)
                                    .font(.system(size: 14))
                                    .tint(Theme.online)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 46)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("配置供应商")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "edit-provider" {
                        SquareSpinner(size: 15, tint: Theme.ink2)
                    } else {
                        Button("保存并启用") { Task { await save(apply: true) } }
                            .fontWeight(.semibold)
                            .disabled(!canSubmit)
                    }
                }
            }
        }
        .onAppear {
            name = item.name
            base = item.base ?? ""
            note = item.note ?? ""
            if agentId == "claude-code", let obj = item.models?.object {
                sonnet = obj["sonnet"]?.string ?? ""
                opus = obj["opus"]?.string ?? ""
                haiku = obj["haiku"]?.string ?? ""
            } else {
                singleModel = item.models?.string ?? ""
                var list = (item.modelList ?? []).filter { !$0.isEmpty }
                if !singleModel.isEmpty && !list.contains(singleModel) { list.insert(singleModel, at: 0) }
                modelList = list
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, placeholder: String, isURL: Bool = false, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink)
            TextField(placeholder, text: text)
                .keyboardType(isURL ? .URL : .default)
                .textInputAutocapitalization(isURL || mono ? .never : .sentences)
                .autocorrectionDisabled(isURL || mono)
                .font(mono ? .system(size: 14, design: .monospaced) : .system(size: 15))
                .inputField()
        }
    }

    private func save(apply: Bool) async {
        var payload: [String: JSONValue] = [
            "id": .string(item.id),
            "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
            "base": .string(base.trimmingCharacters(in: .whitespacesAndNewlines)),
            "note": .string(note.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty { payload["key"] = .string(cleanKey) }
        if let proto = item.protocolName { payload["protocol"] = .string(proto) }
        if let kf = item.keyField { payload["keyField"] = .string(kf) }
        if agentId == "claude-code" {
            payload["models"] = .object([
                "sonnet": .string(sonnet.trimmingCharacters(in: .whitespacesAndNewlines)),
                "opus": .string(opus.trimmingCharacters(in: .whitespacesAndNewlines)),
                "haiku": .string(haiku.trimmingCharacters(in: .whitespacesAndNewlines)),
            ])
        } else {
            let finalModel = singleModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (modelList.first ?? "")
                : singleModel.trimmingCharacters(in: .whitespacesAndNewlines)
            var finalList = modelList
            if !finalModel.isEmpty && !finalList.contains(finalModel) { finalList.insert(finalModel, at: 0) }
            payload["models"] = .string(finalModel)
            payload["modelList"] = .from(finalList)
        }
        let targets = Array(syncTargets)
        let ok = await client.run("edit-provider", done: targets.isEmpty ? "已保存并应用供应商" : "已保存并同步至 \(targets.count) 个智能体") {
            let res = apply
                ? try await client.applyProvider(agentId: agentId, provider: payload)
                : try await client.saveProvider(agentId: agentId, provider: payload)
            if !targets.isEmpty {
                let savedId = res.savedId ?? item.id
                _ = try await client.syncProviderToAgents(agentId: agentId, id: savedId, targetAgentIds: targets, activate: syncActivate)
            }
        }
        if ok { dismiss() }
    }
}

private struct FlowWrapChips: View {
    let items: [String]
    let activeItem: String
    let onSelect: (String) -> Void
    let onRemove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { m in
                    let active = m == activeItem
                    HStack(spacing: 5) {
                        Button {
                            onSelect(m)
                        } label: {
                            HStack(spacing: 4) {
                                if active { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                                Text(m).font(.system(size: 12, weight: active ? .semibold : .medium, design: .monospaced))
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            onRemove(m)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .opacity(0.65)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(active ? Theme.onInkFill : Theme.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(active ? Theme.inkFill : Theme.subtle, in: Capsule())
                }
            }
        }
    }
}

// MARK: - Google 13-Service Suite Page (Workspace MCP + Forms/Meet/Classroom/YouTube REST)

struct GooglePage: View {
    let client: ManageClient
    @State private var data: ManagedGoogleEnvelope?
    @State private var confirmSignOut = false
    @State private var oauthURL: URL?
    @State private var activeReceiver: OAuthLoopbackServer?
    @State private var oauthBusy = false

    private static let groups: [(id: String, title: String, subtitle: String)] = [
        ("workspace", "核心办公套件", "Gmail、日历、云端硬盘、文档、表格、幻灯片、任务、联系人与 Chat"),
        ("workspace_extra", "扩展协作", "Google Forms、Meet 与 Classroom"),
        ("media", "媒体与内容", "YouTube 数据与频道管理"),
    ]

    private func load() async throws -> ManagedGoogleEnvelope { try await client.call("google.status") }

    private func enabledSet(for g: ManagedGoogle) -> Set<String> {
        if let ids = g.enabledServiceIds { return Set(ids) }
        return Set(g.services.filter { $0.enabled == true || $0.granted }.map(\.id))
    }

    private func groupedServices(for g: ManagedGoogle) -> [(id: String, title: String, subtitle: String, services: [ManagedGoogle.Service])] {
        var used = Set<String>()
        var result: [(String, String, String, [ManagedGoogle.Service])] = []
        for grp in Self.groups {
            let list = g.services.filter { ($0.group ?? "workspace") == grp.id }
            if !list.isEmpty {
                list.forEach { used.insert($0.id) }
                result.append((grp.id, grp.title, grp.subtitle, list))
            }
        }
        let leftover = g.services.filter { !used.contains($0.id) }
        if !leftover.isEmpty {
            result.append(("other", "其他 Google 服务", "", leftover))
        }
        return result
    }

    var body: some View {
        Loaded(value: $data, load: load) { env in
            let g = env.google
            let enabledIds = enabledSet(for: g)
            let pendingGrantIds = g.services.filter { enabledIds.contains($0.id) && !$0.granted }.map(\.id)
            let ungrantedCount = g.services.filter { !$0.granted }.count

            CardSection(note: "通过手机浏览器为「\(client.target?.name ?? "电脑")」代办 Google OAuth 2.1 授权，令牌仅加密保存在目标主机，绝不经由中转服务器。") {
                VStack(alignment: .leading, spacing: 12) {
                    CardRow(
                        title: g.connected ? (g.email ?? "Google 账号已连接") : (g.expired == true ? "Google 授权已过期" : "尚未连接 Google 账号"),
                        detail: g.connected
                            ? "已授权 \(g.services.filter(\.granted).count)/\(g.services.count) 项服务，可在下方按需开关"
                            : (g.available ? "点击下方按钮即可在手机浏览器完成 OAuth 授权" : "当前主机版本未配置 Google OAuth 客户端"),
                        chip: StatusChip(text: g.connected ? "已连接" : (g.expired == true ? "已过期" : "未连接"), tone: g.connected ? .good : (g.expired == true ? .attention : .neutral))
                    ) {
                        IconTile(systemName: "envelope.badge.shield.half.filled", color: Color(light: 0x1A73E8, dark: 0x669DF6), size: 42)
                    } trail: { EmptyView() }

                    if g.available && client.target?.canConfirmWrites == true {
                        HStack(spacing: 8) {
                            if !g.connected {
                                Button {
                                    Task { await startOAuth(serviceIds: enabledIds.isEmpty ? nil : Array(enabledIds)) }
                                } label: {
                                    HStack(spacing: 6) {
                                        if oauthBusy { SquareSpinner(size: 11, tint: Theme.onInkFill) }
                                        else { Image(systemName: "arrow.up.right.square").font(.system(size: 12.5)) }
                                        Text("连接 Google 账号")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(InkButtonStyle())
                                .disabled(oauthBusy || client.busy != nil)
                            } else if !pendingGrantIds.isEmpty {
                                Button {
                                    Task { await startOAuth(serviceIds: Array(enabledIds)) }
                                } label: {
                                    HStack(spacing: 6) {
                                        if oauthBusy { SquareSpinner(size: 11, tint: Theme.onInkFill) }
                                        else { Image(systemName: "checkmark.shield").font(.system(size: 12.5)) }
                                        Text("授权新增的 \(pendingGrantIds.count) 项服务")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(InkButtonStyle())
                                .disabled(oauthBusy || client.busy != nil)
                            } else if ungrantedCount > 0 {
                                Button {
                                    Task { await startOAuth(serviceIds: g.services.map(\.id)) }
                                } label: {
                                    HStack(spacing: 6) {
                                        if oauthBusy { SquareSpinner(size: 11, tint: Theme.ink2) }
                                        else { Image(systemName: "plus.circle").font(.system(size: 12.5)) }
                                        Text("一键授权全部 \(g.services.count) 项服务")
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(SecondaryRingButtonStyle())
                                .disabled(oauthBusy || client.busy != nil)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                    }

                    if g.connected && client.canEdit {
                        RowDivider(inset: 14)
                        ActionRow(title: "断开 Google 连接", icon: "rectangle.portrait.and.arrow.right", danger: true) {
                            confirmSignOut = true
                        }
                    }
                }
            }

            ForEach(groupedServices(for: g), id: \.id) { section in
                CardSection(title: "\(section.title) (\(section.services.filter(\.granted).count)/\(section.services.count))", note: section.subtitle.isEmpty ? nil : section.subtitle) {
                    ForEach(Array(section.services.enumerated()), id: \.element.id) { idx, svc in
                        if idx > 0 { RowDivider(inset: 58) }
                        let isOn = enabledIds.contains(svc.id)
                        let kindTag = svc.kind?.uppercased()
                        let chipText: String = {
                            if svc.granted { return isOn ? "已授权 · 已启用" : "已授权 · 已关闭" }
                            return isOn ? "待增量授权" : "未启用"
                        }()
                        CardRow(
                            title: svc.name,
                            detail: [kindTag, svc.description].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                            chip: StatusChip(text: chipText, tone: svc.granted && isOn ? .good : (isOn && !svc.granted ? .attention : .neutral))
                        ) {
                            IconTile(
                                systemName: svc.granted ? "checkmark.circle.fill" : (isOn ? "clock.badge.exclamationmark" : "circle.dashed"),
                                color: svc.granted ? Theme.ok : (isOn ? Theme.attentionDot : Theme.ink3),
                                size: 34
                            )
                        } trail: {
                            if client.canEdit {
                                RemoteToggle(client: client, key: "g-\(svc.id)", isOn: isOn, label: svc.name) { nextOn in
                                    var next = enabledIds
                                    if nextOn { next.insert(svc.id) } else { next.remove(svc.id) }
                                    await client.run("g-\(svc.id)") {
                                        data = try await client.setGoogleServices(Array(next).sorted())
                                    }
                                }
                            } else {
                                StatusChip(text: svc.granted ? "已授权" : "未授权", tone: svc.granted ? .good : .neutral)
                            }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { oauthURL != nil }, set: { if !$0 { cancelActiveOAuth() } })) {
            if let url = oauthURL {
                SafariOAuthSheet(url: url) {
                    cancelActiveOAuth()
                }
                .ignoresSafeArea()
            }
        }
        .confirmationDialog("断开 Google 连接？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) {
                Task {
                    await client.run("google-out", done: "已断开 Google 授权") {
                        data = try await client.call("google.signOut")
                    }
                }
            }
        } message: {
            Text("断开后这台设备上的智能体与助理将不再访问你的 Google 办公套件与媒体服务。")
        }
        .onDisappear {
            cancelActiveOAuth()
        }
    }

    private func cancelActiveOAuth() {
        activeReceiver?.cancel()
        activeReceiver = nil
        oauthURL = nil
        oauthBusy = false
    }

    private func startOAuth(serviceIds: [String]?) async {
        guard !oauthBusy else { return }
        oauthBusy = true
        let receiver = OAuthLoopbackServer()
        activeReceiver = receiver
        do {
            let redirectUri = try await receiver.start(path: "/")
            let url = try await client.beginGoogleOAuth(redirectUri: redirectUri, serviceIds: serviceIds)
            try receiver.bindAuthorizationURL(url)
            oauthURL = url
            let payload = try await receiver.waitForCallback()
            oauthURL = nil
            activeReceiver = nil
            if let err = payload.error {
                throw RemoteError(code: err, message: payload.errorDescription ?? "Google 授权已取消或失败")
            }
            guard let state = payload.state else {
                throw RemoteError(code: "invalid_oauth", message: "未收到有效授权回调")
            }
            data = try await client.finishGoogleOAuth(state: state, code: payload.code)
            Haptics.success()
            client.model.showToast(icon: "checkmark.circle.fill", text: "Google 授权已完成")
        } catch {
            oauthURL = nil
            activeReceiver?.cancel()
            activeReceiver = nil
            if !(error is CancellationError) {
                client.model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
            }
        }
        oauthBusy = false
    }
}
