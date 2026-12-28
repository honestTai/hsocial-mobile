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

                        HStack(spacing: 8) {
                            Button {
                                Task { await testProvider(item) }
                            } label: {
                                if client.busy == "test-\(item.id)" {
                                    ProgressView().controlSize(.mini).frame(width: 44)
                                } else {
                                    Text("测速")
                                }
                            }
                            .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                            .disabled(!client.canEdit || client.busy != nil)

                            if client.canEdit {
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
                    if client.busy == "connect" { ProgressView() } else {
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
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("从 CC Switch 导入").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if client.busy == "import-cc" { ProgressView() } else {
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
                            ProgressView()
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

// MARK: - Google Workspace MCP Page

struct GooglePage: View {
    let client: ManageClient
    @State private var data: ManagedGoogleEnvelope?
    @State private var confirmSignOut = false

    private func load() async throws -> ManagedGoogleEnvelope { try await client.call("google.status") }

    var body: some View {
        Loaded(value: $data, load: load) { env in
            let g = env.google
            CardSection(note: "一次 Google 授权即可为这台设备的智能体与个人助理开启官方 Workspace MCP，邮件发送前仍须由你确认。") {
                CardRow(
                    title: g.connected ? (g.email ?? "Google 账号已连接") : (g.expired == true ? "Google 授权已过期" : "尚未连接 Google 账号"),
                    detail: g.connected ? "已就绪，可用于邮件、日历与云盘工具" : (g.available ? "请在电脑端设置中点击「连接 Google」完成浏览器 OAuth 授权" : "当前版本未配置 Google OAuth 客户端"),
                    chip: StatusChip(text: g.connected ? "已连接" : (g.expired == true ? "已过期" : "未连接"), tone: g.connected ? .good : (g.expired == true ? .attention : .neutral))
                ) {
                    IconTile(systemName: "envelope.badge.shield.half.filled", color: Color(light: 0x1A73E8, dark: 0x669DF6), size: 42)
                } trail: { EmptyView() }

                if g.connected && client.canEdit {
                    RowDivider(inset: 14)
                    ActionRow(title: "断开 Google 连接", icon: "rectangle.portrait.and.arrow.right", danger: true) {
                        confirmSignOut = true
                    }
                }
            }

            CardSection(title: "官方 MCP 服务 (\(g.services.filter(\.granted).count)/\(g.services.count))") {
                ForEach(Array(g.services.enumerated()), id: \.element.id) { idx, svc in
                    if idx > 0 { RowDivider(inset: 14) }
                    CardRow(title: svc.name, detail: svc.description) {
                        IconTile(systemName: svc.granted ? "checkmark.circle.fill" : "circle.dashed",
                                 color: svc.granted ? Theme.ok : Theme.ink3, size: 34)
                    } trail: {
                        StatusChip(text: svc.granted ? "已授权" : "未授权", tone: svc.granted ? .good : .neutral)
                    }
                }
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
            Text("断开后这台设备上的智能体与助理将不再访问你的 Gmail、日历和云端硬盘。")
        }
    }
}
