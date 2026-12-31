import SwiftUI

enum TaskStarter: String, CaseIterable, Identifiable {
    case coding = "审查代码"
    case debug = "修复并验证"
    case media = "账号复盘"
    case slides = "制作 PPT"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .coding: return "chevron.left.forwardslash.chevron.right"
        case .debug: return "hammer"
        case .media: return "chart.bar"
        case .slides: return "rectangle.on.rectangle.angled"
        }
    }
    var summary: String {
        switch self {
        case .coding: return "按风险列出改动问题"
        case .debug: return "复现、修复、补测试"
        case .media: return "近 7 天表现与选题"
        case .slides: return "可编辑的汇报文稿"
        }
    }
    var color: Color {
        switch self {
        case .coding: return Color(light: 0x257DE0, dark: 0x5AA5F5)
        case .debug: return Theme.orange
        case .media: return Theme.ok
        case .slides: return Theme.violet
        }
    }
    var prompt: String {
        switch self {
        case .coding: return "检查所选项目的 Git 改动，按风险列出具体文件、问题和建议补充的测试。"
        case .debug: return "先读仓库说明和 Git 差异，复现失败项。修复问题并补回归测试，验证后报告改动和剩余风险。保留现有改动，不提交。"
        case .media: return "通过已连接的自媒体 MCP 读取我的账号近 7 天的内容表现，比较互动率并给出下周选题。只读分析，不发布。"
        case .slides: return "根据工作区里的资料制作一份可编辑的汇报 PPT，包含关键结论、数据图表和行动计划。请保存到 exports/brief.pptx，检查成品并返回相对路径。"
        }
    }
}

/// 新对话：从首页文件夹的「＋」推入。执行设备由入口决定，发送第一条消息时才在设备上创建对话。
struct NewSessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let initialProjectName: String?
    let onCreated: (_ viaHostId: String?, _ sessionId: String) -> Void

    @State private var projectId: String?
    @State private var prompt: String
    @State private var agentId = ""
    @State private var modelId = ""
    @State private var effort: String?
    @State private var permission: PermissionMode
    @State private var files = FileDraft()
    @State private var attempt = PromptAttempt()
    @State private var sending = false
    @State private var showModelSheet = false
    @State private var showBranches = false
    @State private var showWikiPicker = false
    @State private var wikiInitialQuery = ""
    @State private var useWorktree = false
    @State private var worktreeBranch = ""
    @State private var workspace: ExecutionWorkspace?
    @State private var loadedKey: [String] = []
    @State private var loadError: String?
    @State private var sendError: String?
    @State private var revision = 0

    init(hostId: String, initialProjectId: String?, initialProjectName: String?, initialPrompt: String,
         onCreated: @escaping (String?, String) -> Void) {
        self.hostId = hostId
        self.initialProjectName = initialProjectName
        self.onCreated = onCreated
        _projectId = State(initialValue: initialProjectId)
        _prompt = State(initialValue: initialPrompt)
        let saved = UserDefaults.standard.string(forKey: "task.\(hostId).permission")
        _permission = State(initialValue: saved.flatMap(PermissionMode.init(rawValue:)) ?? .readonly)
    }

    private var target: ControlTarget? { model.controlTargets.first { $0.hostId == hostId } }
    private var agents: AgentsResponse? {
        target.flatMap { model.agentsResponse(hostId: $0.hostId, viaHostId: $0.viaHostId) }
    }
    private var installed: [AgentInfo] { agents?.agents.filter(\.installed) ?? [] }
    private var agent: AgentInfo? { installed.first { $0.id == agentId } }
    private var selectedModel: AgentModel? {
        agent?.models.first { $0.id == modelId } ?? agent?.models.first { $0.id == agent?.defaultModel } ?? agent?.models.first
    }
    private var key: [String] {
        [target?.id ?? "", target?.usable == true ? "1" : "0", agentId, projectId ?? "", installed.map(\.id).joined(separator: ","),
         String(revision), String(model.projectRevision(for: target))]
    }
    private var current: ExecutionWorkspace? { loadedKey == key ? workspace : nil }
    private var project: ExecutionWorkspace.Project? { current?.projects.first { $0.id == projectId } }
    private var projects: [ExecutionWorkspace.Project] { model.projects[hostId] ?? current?.projects ?? [] }
    private var folderName: String? {
        guard let projectId else { return nil }
        return projects.first { $0.id == projectId }?.name ?? initialProjectName ?? "所选文件夹"
    }
    private var selectedPermission: PermissionMode { target?.mobilePermission(permission) ?? .readonly }

    /// 还在读取时只提示，不算出错。
    private var loading: String? {
        guard target?.usable == true, loadError == nil else { return nil }
        if agents == nil { return "正在读取设备上的智能体…" }
        return !installed.isEmpty && (agentId.isEmpty || (agent != nil && current == nil)) ? "正在读取文件夹…" : nil
    }
    private var issue: String? {
        guard target?.usable == true else { return "设备离线，重新连接后可以发送。" }
        if let loadError { return loadError }
        if loading != nil { return nil }
        if installed.isEmpty { return "请先在这台设备上安装并登录一个智能体。" }
        if agent == nil { return "之前的智能体不可用，请重新选择。" }
        if projectId != nil && (project == nil || project?.exists == false) { return "文件夹已移除或无法访问，请重新选择。" }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        heading
                        status
                        if !installed.isEmpty { agentPicker }
                        if prompt.isEmpty { starters }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 18).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { KeyboardHelper.dismiss() })
                }
                .scrollDismissesKeyboard(.immediately)
                .disabled(sending)
            }
        }
        .background(Theme.desk.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .enableSwipeBack()
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .onDisappear { files.cancel() }
        .sheet(isPresented: $showModelSheet) {
            ModelPickerSheet(agents: installed, selectedAgentId: $agentId, selectedModelId: $modelId, selectedEffort: $effort)
        }
        .sheet(isPresented: $showBranches, onDismiss: { revision += 1 }) {
            if let target, let projectId {
                BranchPicker(target: target, projectId: projectId, projectName: folderName ?? "项目") { _ in }
            }
        }
        .sheet(isPresented: $showWikiPicker) {
            if let target {
                WikiQuickPickerSheet(
                    hostId: target.hostId,
                    viaHostId: target.viaHostId,
                    projectId: projectId,
                    initialQuery: wikiInitialQuery
                ) { refText, _ in
                    insertWikiReference(refText)
                }
            }
        }
        .task(id: key) { await loadWorkspace() }
        // 每次打开都核对一次，电脑上刚装好或卸载的智能体能立即反映。
        .task(id: "\(target?.id ?? "")-\(target?.usable == true)") {
            if let target, target.usable, agents != nil { await model.reloadAgents(target) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            GlassCircleButton(systemName: "chevron.left", size: 42) { dismiss() }
                .accessibilityLabel("返回")
                .accessibilityIdentifier("task.back")
            VStack(spacing: 2) {
                Text("新对话").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.ink)
                HStack(spacing: 5) {
                    Circle().fill(target?.usable == true ? Theme.online : Theme.faint).frame(width: 6, height: 6)
                    Text([target?.name, target?.routeCaption].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink3)
            }
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: 42, height: 42)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("想完成什么？").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Menu {
                    ForEach(projects) { p in
                        Button { projectId = p.id } label: {
                            Label(p.name, systemImage: p.id == projectId ? "checkmark" : "folder")
                        }
                        .disabled(p.exists == false)
                    }
                    Button { projectId = nil } label: {
                        Label("不使用文件夹", systemImage: projectId == nil ? "checkmark" : "bubble.left")
                    }
                } label: {
                    contextChip(folderName ?? "不使用文件夹", icon: projectId == nil ? "bubble.left" : "folder.fill",
                        tint: projectId == nil ? Theme.icon : Color(hex: 0x3DAAF5))
                }
                .accessibilityLabel("文件夹，\(folderName ?? "不使用")")
                .accessibilityHint("更换文件夹")
                .accessibilityIdentifier("task.project")
                if let project, project.isGit == true {
                    Button { showBranches = true } label: { contextChip(project.branch ?? "HEAD", icon: "arrow.triangle.branch", tint: Theme.icon) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("分支，\(project.branch ?? "HEAD")")
                        .accessibilityIdentifier("task.branch")
                }
            }
            if let project, project.isGit == true, target?.hasFullAccess == true {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $useWorktree) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(useWorktree ? Theme.orange : Theme.ink3)
                            Text("在独立 Git Worktree 分支中执行")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                        }
                    }
                    .tint(Theme.orange)
                    if useWorktree {
                        TextField("分支名（可选，留空自动生成 hsocial/...）", text: $worktreeBranch)
                            .font(.system(size: 13.5, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 11)
                            .padding(.vertical, 9)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(useWorktree ? Theme.attentionRing : Theme.lineSubtle, lineWidth: 0.6))
            }
        }
        .padding(.horizontal, 4)
    }

    private func contextChip(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).foregroundStyle(tint)
            Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 13).frame(height: 36)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("常用任务")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(TaskStarter.allCases) { item in
                    Button { Haptics.tap(); prompt = item.prompt } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            IconTile(systemName: item.icon, color: item.color, size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.rawValue).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                                Text(item.summary).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .surfaceCard(radius: 18, padding: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var agentPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("智能体")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: min(4, max(2, installed.count))), spacing: 10) {
                ForEach(installed) { a in
                    let selected = a.id == agentId
                    Button {
                        Haptics.select()
                        if !selected { selectAgent(a) }
                    } label: {
                        VStack(spacing: 6) {
                            AgentMark(agentId: a.id, size: 28)
                            Text(a.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 88)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(selected ? Theme.ink : Theme.line, lineWidth: selected ? 1.5 : 0.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("task.agent.\(a.id)")
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if let text = issue ?? sendError {
            VStack(spacing: 8) {
                Text(text).multilineTextAlignment(.center).foregroundStyle(Theme.ink2)
                if issue != nil && target?.usable == true {
                    Button("刷新") { revision += 1 }.foregroundStyle(Theme.ink)
                }
            }
            .font(.system(size: 13.5))
            .accessibilityIdentifier("task.issue")
        } else if let loading {
            HStack(spacing: 8) {
                SquareSpinner(size: 13, tint: Theme.ink3)
                Text(loading)
            }
            .font(.system(size: 13.5))
            .foregroundStyle(Theme.ink3)
        } else if project != nil, project?.shareExports != true, prompt.contains(TaskStarter.slides.prompt) {
            Text("项目导出暂未共享。要从手机查看文件，请在执行设备的「项目」中开启 exports/ 共享。")
                .font(.footnote).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
        }
    }

    private var composer: some View {
        ComposerView(text: $prompt, target: target, files: files, placeholder: "描述想完成的任务…", sending: sending,
            disabled: issue != nil || loading != nil, agentId: agent?.id ?? "", modelName: selectedModel?.name ?? "选择模型",
            effortLabel: effort ?? selectedModel?.defaultEffort, permissionMode: selectedPermission,
            hostName: target?.name ?? "未连接", hostPlatform: target?.platform ?? "darwin",
            isConnected: target?.usable == true, projectName: folderName, allowedPermissions: target?.allowedPermissions ?? [.readonly],
            onChangePermission: { permission = $0 }, onTapModel: { showModelSheet = true }, onSend: start,
            onOpenWikiPicker: { q in
                wikiInitialQuery = q
                showWikiPicker = true
            })
            .disabled(sending)
    }

    private func insertWikiReference(_ refText: String) {
        if let range = prompt.range(of: #"(?i)(?:^|\s)@wiki(?:\s[^\n]*)?\z"#, options: .regularExpression),
           let at = prompt[range].firstIndex(of: "@") {
            let prefix = String(prompt[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
            prompt = prefix.isEmpty ? refText + "\n" : prefix + "\n\n" + refText + "\n"
        } else {
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? refText + "\n" : prompt + "\n\n" + refText + "\n"
        }
    }

    private func selectAgent(_ a: AgentInfo) {
        agentId = a.id
        modelId = a.defaultModel
        effort = a.models.first { $0.id == modelId }?.defaultEffort
    }

    /// 沿用这个文件夹最近一次对话的智能体，其次是这台设备上次用的，最后是设备默认。
    private func selectInitialAgent(_ t: ControlTarget) {
        let defaults = UserDefaults.standard
        let latest = model.sessions(hostId: t.hostId, viaHostId: t.viaHostId)
            .filter { $0.projectId == projectId }.max { $0.updatedAt < $1.updatedAt }
        let choices: [(agent: String?, model: String?, effort: String?)] = [
            (latest?.agentId, latest?.modelId, latest?.effort),
            (defaults.string(forKey: "task.\(hostId).agent"), defaults.string(forKey: "task.\(hostId).model"),
             defaults.string(forKey: "task.\(hostId).effort")),
        ]
        for choice in choices {
            guard let a = installed.first(where: { $0.id == choice.agent }) else { continue }
            selectAgent(a)
            if let m = a.models.first(where: { $0.id == choice.model }) {
                modelId = m.id
                effort = choice.effort ?? m.defaultEffort
            }
            return
        }
        if let a = installed.first(where: { $0.id == agents?.defaultAgent }) ?? installed.first { selectAgent(a) }
    }

    private func loadWorkspace() async {
        let requested = key
        loadError = nil
        sendError = nil
        guard let t = target, t.usable else { return }
        if revision > 0 && (agents == nil || installed.isEmpty) {
            if let via = t.viaHostId { await model.runtime(via)?.refreshPeerAgents(peerHostId: t.hostId) }
            else { await model.runtime(t.hostId)?.refreshAgents() }
        } else { await model.ensureAgentsLoaded(hostId: t.hostId, viaHostId: t.viaHostId) }
        guard !Task.isCancelled, requested == key else { return }
        guard agents != nil else { loadError = "无法读取智能体列表，请检查设备连接。"; return }
        if agentId.isEmpty {
            selectInitialAgent(t)
            return
        }
        guard agent != nil else { return }
        do {
            let data = try await model.executionWorkspace(target: t, agentId: agentId, projectId: projectId)
            guard !Task.isCancelled, requested == key else { return }
            guard data.agentId == agentId, data.projectId == projectId else { loadError = "文件夹已变更，请刷新。"; return }
            workspace = data
            loadedKey = requested
        } catch {
            guard !Task.isCancelled, requested == key else { return }
            loadError = "无法读取文件夹，请更新执行端或重试。\(error.localizedDescription)"
        }
    }

    private func start() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !files.files.isEmpty, !sending, files.progress == nil, issue == nil, loading == nil,
              let t = target, files.route == nil || files.route == t.id, let agent else { return }
        let chosenModel = selectedModel?.id ?? agent.defaultModel
        let chosenEffort = effort ?? selectedModel?.defaultEffort
        let mode = selectedPermission.rawValue
        var payload: [String: JSONValue] = ["expectedHostId": .string(t.hostId), "text": .string(text),
            "agentId": .string(agent.id), "modelId": .string(chosenModel), "effort": chosenEffort.json,
            "permissionMode": .string(mode), "projectId": projectId.json]
        if !files.files.isEmpty { payload["attachmentIds"] = files.ids }
        let request = attempt.prepare(payload)
        let shouldCreateWorktree = useWorktree && project?.isGit == true && t.hasFullAccess
        let cleanBranch = worktreeBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        sending = true
        sendError = nil
        Task {
            defer { sending = false }
            do {
                var finalRequest = request
                if shouldCreateWorktree {
                    let created = try await model.createSession(
                        hostId: t.hostId,
                        viaHostId: t.viaHostId,
                        params: [
                            "projectId": projectId.json,
                            "agentId": .string(agent.id),
                            "modelId": .string(chosenModel),
                            "effort": chosenEffort.json,
                            "permissionMode": .string(mode),
                            "title": .string(String(text.prefix(42))),
                        ],
                        useWorktree: true,
                        worktreeBranch: cleanBranch.isEmpty ? nil : cleanBranch
                    )
                    finalRequest["sessionId"] = .string(created.id)
                }
                let sid = try await model.sendPrompt(hostId: t.hostId, viaHostId: t.viaHostId, params: finalRequest)
                let key = "task.\(t.hostId)."
                let defaults = UserDefaults.standard
                defaults.set(agent.id, forKey: key + "agent")
                defaults.set(chosenModel, forKey: key + "model")
                defaults.set(chosenEffort, forKey: key + "effort")
                defaults.set(mode, forKey: key + "permission")
                onCreated(t.viaHostId, sid)
            } catch { sendError = error.localizedDescription }
        }
    }
}
