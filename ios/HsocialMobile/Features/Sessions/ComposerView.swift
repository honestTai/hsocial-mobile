import SwiftUI
import UIKit

/// 统一收起当前窗口的软件键盘，兼容 SwiftUI FocusState 与 UIKit FirstResponder。
enum KeyboardHelper {
    @MainActor static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// 浮动输入栏：圆角白卡（`+` 快捷指令 / 权限状态盾标 / 模型+思考强度胶囊 / 34pt 发送停止圆钮）+ 底部单行状态条。
struct ComposerView: View {
    @Binding var text: String
    let target: ControlTarget?
    @Bindable var files: FileDraft
    var placeholder: String = "继续对话…"
    var running: Bool = false
    var sending: Bool = false
    var disabled: Bool = false
    var agentId: String
    var modelName: String
    var effortLabel: String?
    var permissionMode: PermissionMode
    var hostName: String
    var hostPlatform: String
    var isConnected: Bool
    var projectName: String? = nil
    var showFooter: Bool = true
    var latencyMs: Int? = nil
    var suggestionHint: String? = nil
    /// 电脑授予这台手机的权限范围，菜单只列出能选的。
    var allowedPermissions: [PermissionMode] = [.readonly, .confirmWrites]
    private var canConfirmWrites: Bool { allowedPermissions.contains(.confirmWrites) }

    var onChangePermission: (PermissionMode) -> Void
    var onTapModel: () -> Void
    var onSend: () -> Void
    var onStop: (() -> Void)? = nil
    var onQuickAction: ((String) -> Void)? = nil
    var onDelegateSubAgent: (() -> Void)? = nil
    var onOpenWikiPicker: ((_ initialQuery: String) -> Void)? = nil

    @FocusState private var focused: Bool
    @State private var askFull = false

    private var hasText: Bool { !files.files.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 6) {
            // 浮动输入主卡（极淡边框 + 柔阴影 + 紧凑底行操作栏）
            VStack(spacing: 6) {
                if let target {
                    FileDraftStatus(draft: files, target: target)
                        .padding(.horizontal, 14)
                        .sheet(isPresented: $files.inbox) {
                            DeviceInboxView(target: target) { files.add($0, on: target) }
                        }
                }
                if permissionMode == .readonly && (text.contains(TaskStarter.slides.prompt) || text.contains(TaskStarter.debug.prompt)) {
                    HStack {
                        Text(canConfirmWrites ? (text.contains(TaskStarter.slides.prompt) ? "保存 PPT 需要写入权限。" : "修改代码需要写入权限。") : "这台设备只允许读取。请在执行设备上授权写入。")
                        if canConfirmWrites {
                            Button("切换为写入确认") { onChangePermission(.confirmWrites) }
                                .buttonStyle(.borderless)
                                .disabled(sending || running)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                }
                if let wikiQuery = WikiQuickTrigger.detect(in: text), let onOpenWikiPicker, isConnected {
                    HStack(spacing: 8) {
                        Button {
                            Haptics.tap()
                            focused = false
                            KeyboardHelper.dismiss()
                            onOpenWikiPicker(wikiQuery)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "books.vertical.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Theme.orange)
                                Text(wikiQuery.isEmpty ? "从知识库 Wiki 引用词条…" : "在 Wiki 搜索「\(wikiQuery)」…")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.faint)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                ZStack(alignment: .topLeading) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.ink)
                        .focused($focused)
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 2)
                        .accessibilityIdentifier("session.composer")

                    if !hasText, let hint = suggestionHint, !hint.isEmpty {
                        HStack(spacing: 6) {
                            Spacer()
                            Button {
                                Haptics.tap()
                                text = hint
                                focused = true
                            } label: {
                                Text("→|")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.trailing, 12)
                        .padding(.top, 10)
                    }
                }

                HStack(spacing: 6) {
                    // + 快捷模板 / 插入上下文
                    Menu {
                        if target != nil {
                            Section {
                                Button { files.filePicker = true } label: { Label("添加文件", systemImage: "doc") }
                                    .disabled(!canConfirmWrites)
                                Button { files.photoPicker = true } label: { Label("从相册选择", systemImage: "photo") }
                                    .disabled(!canConfirmWrites)
                                Button { files.inbox = true } label: { Label("从设备收件箱选择", systemImage: "tray") }
                            }.disabled(!isConnected || files.progress != nil || files.files.count >= 6)
                        }
                        if let onOpenWikiPicker, isConnected {
                            Section {
                                Button {
                                    Haptics.tap()
                                    focused = false
                                    KeyboardHelper.dismiss()
                                    onOpenWikiPicker("")
                                } label: {
                                    Label("引用 Wiki 词条 (@wiki)", systemImage: "books.vertical")
                                }
                            }
                        }
                        if let onDelegateSubAgent {
                            Section {
                                Button {
                                    Haptics.tap()
                                    onDelegateSubAgent()
                                } label: {
                                    Label("委派子智能体并行执行…", systemImage: "arrow.triangle.branch")
                                }
                            }
                        }
                        Button {
                            let tpl = "总结当前进展并给出下一步建议"
                            if let onQuickAction { onQuickAction(tpl) } else { text += (text.isEmpty ? "" : "\n") + tpl }
                        } label: {
                            Label("总结当前进展", systemImage: "text.alignleft")
                        }
                        ForEach(TaskStarter.allCases) { item in
                            Button {
                                if let onQuickAction { onQuickAction(item.prompt) } else { text += (text.isEmpty ? "" : "\n") + item.prompt }
                            } label: {
                                Label(item.rawValue, systemImage: item.icon)
                            }
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)

                    .accessibilityLabel("添加文件或插入指令")

                    // 权限切换图标（左下角警示三角/锁图标）
                    Menu {
                        ForEach(allowedPermissions) { mode in
                            Button {
                                if mode == .full && permissionMode != .full { askFull = true } else { onChangePermission(mode) }
                            } label: {
                                if permissionMode == mode {
                                    Label(mode.label, systemImage: "checkmark")
                                } else {
                                    Label(mode.label, systemImage: mode.icon)
                                }
                            }
                        }
                        if !allowedPermissions.contains(.full) {
                            Text("更高权限需在电脑的设备页为这台手机开启")
                        }
                    } label: {
                        Image(systemName: permissionMode.icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(permissionMode == .full ? Theme.attentionText : permissionMode == .confirmWrites ? Theme.ink2 : Theme.ink3)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换执行权限：\(permissionMode.label)")

                    if focused {
                        Button {
                            Haptics.select()
                            focused = false
                            KeyboardHelper.dismiss()
                        } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("收起键盘")
                        .accessibilityIdentifier("session.hideKeyboard")
                    }

                    Spacer(minLength: 2)

                    // 模型 & 思考强度胶囊（图标 + 模型名 + 强度 + ⌄）
                    Button {
                        Haptics.tap()
                        focused = false
                        KeyboardHelper.dismiss()
                        onTapModel()
                    } label: {
                        HStack(spacing: 5) {
                            AgentMark(agentId: agentId, size: 15)
                            Text(modelName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if let effortLabel, !effortLabel.isEmpty {
                                Text(effortDisplay(effortLabel))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.ink3)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("session.modelButton")

                    // 运行中且有草稿时，旁边额外放停止圆钮
                    if running, hasText, let onStop {
                        Button {
                            focused = false
                            KeyboardHelper.dismiss()
                            onStop()
                        } label: {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(Theme.onInkFill)
                                .frame(width: 10, height: 10)
                                .frame(width: 32, height: 32)
                                .background(Theme.inkFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    actionButton
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .background(Theme.composerCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(focused ? Theme.attentionRing : Theme.line, lineWidth: focused ? 0.9 : 0.6)
            )
            .shadow(color: Color.black.opacity(0.05), radius: 8, y: 2)

            // 底部单行状态条（设备 icon + 主机名 + 权限/项目 + 延迟/在线状态）
            if showFooter && !focused {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        HostGlyph(platform: hostPlatform, size: 11.5)
                            .foregroundStyle(Theme.ink2)
                        Text(hostName)
                            .lineLimit(1)
                    }
                    if let projectName {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.ink)
                        Text(projectName).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(isConnected ? Theme.online : Theme.faint)
                            .frame(width: 7, height: 7)
                        if let latencyMs, isConnected {
                            Text("\(latencyMs) ms")
                                .monospacedDigit()
                        } else {
                            Text(isConnected ? "已连接" : "离线")
                        }
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink3)
                .padding(.horizontal, 14)
                .frame(height: 24)
                .padding(.bottom, 4)
            }
        }
        .background(Theme.composerTray, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        .onChange(of: target?.id) { _, _ in files.reset() }
        .fullAccessConfirmation(isPresented: $askFull) { onChangePermission(.full) }
    }

    @ViewBuilder
    private var actionButton: some View {
        if running && !hasText, let onStop {
            Button {
                focused = false
                KeyboardHelper.dismiss()
                onStop()
            } label: {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Theme.onInkFill)
                    .frame(width: 11, height: 11)
                    .frame(width: 34, height: 34)
                    .background(Theme.inkFill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("session.stop")
        } else {
            Button {
                focused = false
                KeyboardHelper.dismiss()
                onSend()
            } label: {
                Group {
                    if sending {
                        SquareSpinner(size: 14, tint: Theme.ink3)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(hasText && !disabled ? .white : Theme.faint)
                    }
                }
                .frame(width: 34, height: 34)
                .background(hasText && !disabled && !sending ? Theme.orange : Theme.subtle, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!hasText || sending || disabled || files.progress != nil)
            .accessibilityLabel("发送")
            .accessibilityIdentifier("session.send")
        }
    }
}

/// 展示执行端返回的模型、思考强度和已接入的 Agent 能力。
struct ModelPickerPopover: View {
    let agents: [AgentInfo]
    @Binding var selectedAgentId: String
    @Binding var selectedModelId: String
    @Binding var selectedEffort: String?
    var allowAgentSwitch: Bool = false
    /// 不能切换时说明原因，例如任务还在运行。
    var switchNote: String? = nil
    /// 浮层高度有限，内容放不下时改为滚动。
    var scrolls: Bool = false
    /// 在独立 Sheet 中展示时可隐藏底部重复的「完成」栏（由导航栏提供）。
    var showFooterBar: Bool = true
    var onApply: () -> Void
    var onDismiss: () -> Void

    @State private var showAllModels = false
    @State private var showAgentList = false

    private var installed: [AgentInfo] { agents.filter(\.installed) }
    private var currentAgent: AgentInfo? { installed.first { $0.id == selectedAgentId } }
    private var agentName: String { agents.first { $0.id == selectedAgentId }?.name ?? (selectedAgentId.isEmpty ? "智能体" : selectedAgentId) }
    private var allModels: [AgentModel] { currentAgent?.models ?? [] }
    private var displayedModels: [AgentModel] {
        if showAllModels || allModels.count <= 4 { return allModels }
        var top = Array(allModels.prefix(4))
        if let cur = currentModel, !top.contains(where: { $0.id == cur.id }) {
            top[3] = cur
        }
        return top
    }
    private var hiddenCount: Int { max(0, allModels.count - displayedModels.count) }
    /// 只认真正选中的模型，读不到时不拿第一个顶替。
    private var currentModel: AgentModel? {
        selectedModelId.isEmpty ? currentAgent?.model(nil) : allModels.first { $0.id == selectedModelId }
    }
    private var efforts: [EffortOption] {
        if let opts = currentModel?.effortOptions, !opts.isEmpty { return opts }
        return (currentModel?.efforts ?? []).map { EffortOption(id: $0, label: effortDisplay($0), description: nil) }
    }

    var body: some View {
        Group {
            if scrolls { ViewThatFits(in: .vertical) { content; ScrollView { content } } } else { content }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(Theme.card.opacity(0.86), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .shadow(color: Color.black.opacity(0.14), radius: 26, y: 10)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showAgentList || (currentAgent == nil && allowAgentSwitch) {
                agentSwitchView
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(currentAgent?.name ?? "这台电脑上没有安装「\(agentName)」").font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                    if let capabilities = currentAgent?.capabilities, !capabilities.summary.isEmpty {
                        Text(capabilities.summary).font(.caption).foregroundStyle(Theme.ink3)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)

                ForEach(displayedModels) { m in
                    let active = m.id == currentModel?.id
                    Button {
                        Haptics.select()
                        selectedModelId = m.id
                        selectedEffort = m.defaultEffort
                        onApply()
                    } label: {
                        HStack(spacing: 8) {
                            AgentMark(agentId: currentAgent?.id ?? selectedAgentId, size: 17)
                            Text(m.name)
                                .font(.system(size: 15, weight: active ? .semibold : .regular))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if active {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Theme.ink)
                            }
                            Spacer(minLength: 6)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if hiddenCount > 0 {
                    Button {
                        Haptics.tap()
                        withAnimation(.snappy(duration: 0.2)) { showAllModels = true }
                    } label: {
                        HStack {
                            Text("更多模型")
                                .font(.system(size: 14.5))
                                .foregroundStyle(Theme.ink2)
                            Spacer()
                            Text("\(hiddenCount)")
                                .font(.system(size: 13.5).monospacedDigit())
                                .foregroundStyle(Theme.ink3)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !efforts.isEmpty {
                    Divider().background(Theme.lineSubtle).padding(.horizontal, 16).padding(.vertical, 6)

                    EffortSlider(
                        options: efforts,
                        selection: $selectedEffort,
                        defaultEffort: currentModel?.defaultEffort,
                        compact: true,
                        onCommit: onApply
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                if let switchNote, installed.count > 1 {
                    Text(switchNote).font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 16).padding(.vertical, 8)
                }

                if allowAgentSwitch && installed.count > 1 {
                    Divider().background(Theme.lineSubtle).padding(.horizontal, 16).padding(.vertical, 4)

                    Button {
                        Haptics.tap()
                        withAnimation(.snappy(duration: 0.2)) { showAgentList = true }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.ink2)
                            Text("换智能体…")
                                .font(.system(size: 14.5))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if showFooterBar {
                    Divider().background(Theme.lineSubtle)

                    HStack {
                        Text(currentModel?.name ?? (selectedModelId.isEmpty ? "默认模型" : selectedModelId))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                        Spacer()
                        Button("完成") {
                            Haptics.tap()
                            onDismiss()
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                }
            }
        }
    }

    private var agentSwitchView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    if currentAgent == nil { onDismiss() } else { withAnimation(.snappy(duration: 0.18)) { showAgentList = false } }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text(currentAgent == nil ? "关闭" : "返回模型")
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Theme.ink)
                }
                .buttonStyle(.plain)
                Spacer()
                Text("选择智能体")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Color.clear.frame(width: 60, height: 1)
            }
            .padding(.horizontal, 16)
            .frame(height: 44)

            Divider().background(Theme.lineSubtle)

            if currentAgent == nil {
                Text(installed.isEmpty ? "这台电脑上还没有可用的智能体。" : "「\(agentName)」在这台电脑上不可用，请选择其他智能体。")
                    .font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 16).padding(.top, 10)
            }

            ForEach(installed) { agent in
                Button {
                    Haptics.select()
                    selectedAgentId = agent.id
                    selectedModelId = agent.defaultModel
                    selectedEffort = agent.models.first { $0.id == agent.defaultModel }?.defaultEffort
                    onApply()
                    withAnimation(.snappy(duration: 0.18)) { showAgentList = false }
                } label: {
                    HStack(spacing: 10) {
                        AgentMark(agentId: agent.id, size: 18)
                        Text(agent.name)
                            .font(.system(size: 15, weight: agent.id == currentAgent?.id ? .semibold : .regular))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        if agent.id == currentAgent?.id {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Theme.ink)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 8)
    }


}

/// 统一的底部弹出模型与思考强度选择 Sheet（新建会话页与进行中会话页共用，避免键盘或安全区导致浮层错位）。
struct ModelPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let agents: [AgentInfo]
    @Binding var selectedAgentId: String
    @Binding var selectedModelId: String
    @Binding var selectedEffort: String?
    var allowAgentSwitch: Bool = true
    var switchNote: String? = nil
    var onApply: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                ModelPickerPopover(
                    agents: agents,
                    selectedAgentId: $selectedAgentId,
                    selectedModelId: $selectedModelId,
                    selectedEffort: $selectedEffort,
                    allowAgentSwitch: allowAgentSwitch,
                    switchNote: switchNote,
                    showFooterBar: false,
                    onApply: { onApply?() },
                    onDismiss: { dismiss() }
                )
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("模型与思考强度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

extension View {
    /// 完全访问不再逐条确认，开启前先说明后果。
    func fullAccessConfirmation(isPresented: Binding<Bool>, onConfirm: @escaping () -> Void) -> some View {
        confirmationDialog("在这个对话中使用完全访问？", isPresented: isPresented, titleVisibility: .visible) {
            Button("使用完全访问", role: .destructive, action: onConfirm)
        } message: { Text("智能体会直接修改文件和运行命令，不再逐条询问。") }
    }
}
