import SwiftUI

/// 子智能体并行委派抽屉（对齐桌面端 SubAgentDelegateComposer.tsx）：
/// - 支持选择目标智能体、模型、可拖拽思考强度滑块、并行副本数（×1/×2/×3）、角色徽章与是否附带当前最新回复上下文。
struct SubAgentDelegateSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let hostId: String
    let viaHostId: String?
    let parentSessionId: String
    let parentTitle: String
    let hasLatestReply: Bool
    let defaultAgentId: String
    let defaultModelId: String
    let defaultEffort: String?
    var onDelegated: ((DelegateSubAgentsResult) -> Void)? = nil

    @State private var agentId: String = ""
    @State private var modelId: String = ""
    @State private var effort: String? = nil
    @State private var copies: Int = 1
    @State private var role: String = ""
    @State private var prompt: String = ""
    @State private var includeLastContext: Bool = true
    @State private var submitting: Bool = false
    @State private var errorText: String? = nil

    private var installedAgents: [AgentInfo] {
        model.agentsResponse(hostId: hostId, viaHostId: viaHostId)?.installed ?? []
    }

    private var selectedAgent: AgentInfo? {
        installedAgents.first { $0.id == agentId } ?? installedAgents.first
    }

    private var availableModels: [AgentModel] {
        selectedAgent?.models ?? []
    }

    private var selectedModel: AgentModel? {
        availableModels.first { $0.id == modelId } ?? selectedAgent?.model(nil) ?? availableModels.first
    }

    private var effortOptions: [EffortOption] {
        if let opts = selectedModel?.effortOptions, !opts.isEmpty { return opts }
        return (selectedModel?.efforts ?? []).map { EffortOption(id: $0, label: effortDisplay($0), description: effortDescription($0)) }
    }

    private var canSubmit: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !submitting && selectedAgent != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Header Info Banner
                    HStack(spacing: 10) {
                        IconTile(systemName: "arrow.triangle.branch", color: Theme.orange, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("派生独立子会话并行执行")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("不打断「\(parentTitle.isEmpty ? "当前对话" : parentTitle)」，权限不超过父会话与设备授权上限。")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                                .lineLimit(2)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))

                    if let errorText {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                            Text(errorText).font(.system(size: 13)).foregroundStyle(Theme.dangerText)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // Agent + Model + Effort
                    CardSection(title: "执行引擎与模型") {
                        VStack(alignment: .leading, spacing: 14) {
                            if !installedAgents.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(installedAgents) { ag in
                                            let on = ag.id == selectedAgent?.id
                                            Button {
                                                Haptics.select()
                                                agentId = ag.id
                                                modelId = ag.defaultModel
                                                effort = ag.model(ag.defaultModel)?.defaultEffort
                                            } label: {
                                                HStack(spacing: 6) {
                                                    AgentMark(agentId: ag.id, size: 15)
                                                    Text(ag.name)
                                                        .font(.system(size: 13.5, weight: on ? .semibold : .medium))
                                                }
                                                .foregroundStyle(on ? Theme.onInkFill : Theme.ink)
                                                .padding(.horizontal, 12)
                                                .frame(height: 34)
                                                .background(on ? Theme.inkFill : Theme.subtle, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }

                            if !availableModels.isEmpty {
                                HStack {
                                    Text("模型").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink2)
                                    Spacer()
                                    Menu {
                                        ForEach(availableModels) { m in
                                            Button {
                                                Haptics.select()
                                                modelId = m.id
                                                effort = m.defaultEffort
                                            } label: {
                                                if m.id == selectedModel?.id {
                                                    Label(m.name, systemImage: "checkmark")
                                                } else {
                                                    Text(m.name)
                                                }
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Text(selectedModel?.name ?? "默认模型")
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(Theme.ink)
                                                .lineLimit(1)
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(Theme.ink3)
                                        }
                                        .padding(.horizontal, 11)
                                        .frame(height: 32)
                                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    }
                                }
                            }

                            if !effortOptions.isEmpty {
                                Divider().overlay(Theme.lineSubtle)
                                EffortSlider(
                                    options: effortOptions,
                                    selection: $effort,
                                    defaultEffort: selectedModel?.defaultEffort,
                                    compact: true
                                )
                            }
                        }
                        .padding(14)
                    }

                    // Task Instructions & Parallel Copies
                    CardSection(title: "任务配置") {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("并行副本数").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                                Spacer()
                                HStack(spacing: 4) {
                                    ForEach([1, 2, 3], id: \.self) { n in
                                        let active = copies == n
                                        Button("×\(n)") {
                                            Haptics.select()
                                            copies = n
                                        }
                                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                                        .frame(width: 40, height: 28)
                                        .background(active ? Theme.inkFill : Theme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            Divider().overlay(Theme.lineSubtle)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("角色标签（可选）").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                                TextField("例如：代码审查 / UI 实现 / 回归测试", text: $role)
                                    .inputField()
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("委派任务指令").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
                                TextField("描述要交给子智能体并行完成的具体工作…", text: $prompt, axis: .vertical)
                                    .lineLimit(4...8)
                                    .inputField()
                            }

                            if hasLatestReply {
                                Divider().overlay(Theme.lineSubtle)
                                Toggle(isOn: $includeLastContext) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("附带父会话最新回复上下文")
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(Theme.ink)
                                        Text("最多附带最近 3200 字符，便于子智能体无缝接力。")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.ink3)
                                    }
                                }
                                .tint(Theme.online)
                            }
                        }
                        .padding(14)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("委派子智能体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(submitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if submitting {
                        SquareSpinner(size: 14, tint: Theme.ink3)
                    } else {
                        Button(copies > 1 ? "并行启动 ×\(copies)" : "启动子智能体") {
                            Task { await submit() }
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                    }
                }
            }
        }
        .onAppear {
            if agentId.isEmpty {
                agentId = installedAgents.contains(where: { $0.id == defaultAgentId })
                    ? defaultAgentId
                    : (installedAgents.first?.id ?? defaultAgentId)
            }
            if modelId.isEmpty {
                modelId = defaultModelId.isEmpty ? (selectedAgent?.defaultModel ?? "") : defaultModelId
            }
            if effort == nil {
                effort = defaultEffort ?? selectedModel?.defaultEffort
            }
            if !hasLatestReply { includeLastContext = false }
        }
    }

    private func submit() async {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty, let ag = selectedAgent else { return }
        submitting = true
        errorText = nil
        defer { submitting = false }
        do {
            let cleanRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
            let result = try await model.delegateSubAgents(
                hostId: hostId,
                viaHostId: viaHostId,
                parentSessionId: parentSessionId,
                copies: copies,
                agentId: ag.id,
                modelId: selectedModel?.id ?? ag.defaultModel,
                effort: effort,
                delegateRole: cleanRole.isEmpty ? nil : cleanRole,
                prompt: cleanPrompt,
                includeLastContext: hasLatestReply && includeLastContext
            )
            Haptics.success()
            if result.failedCount > 0, let firstErr = result.firstError {
                model.showToast(
                    icon: "exclamationmark.triangle.fill",
                    text: "已启动 \(result.created.count) 个，\(result.failedCount) 个失败：\(firstErr)",
                    isError: result.created.isEmpty
                )
            } else {
                model.showToast(icon: "checkmark.circle.fill", text: "已委派 \(result.created.count) 个子智能体并行执行")
            }
            onDelegated?(result)
            dismiss()
        } catch {
            errorText = ManageClient.explain(error)
        }
    }
}
