import SwiftUI

/// 免配对交互式演示工作台（本地只读沙箱）：
/// 让尚未安装桌面端的新用户（及 App Store 审核人员）无需配置电脑即可直接体验多设备 AI 对话、权限审批、定时任务、个人助理与 Git 变更预览，
/// 并自然引导前往开源仓库（GitHub）获取免费的 Mac / Windows / Linux 桌面端。
struct DemoWorkbenchView: View {
    @Environment(\.dismiss) private var dismiss
    let onStartPairing: () -> Void

    enum DemoDevice: String, CaseIterable, Identifiable {
        case mac = "MacBook Pro"
        case linux = "Linux 云节点"

        var id: String { rawValue }
        var icon: String { self == .mac ? "laptopcomputer" : "server.rack" }
        var transportLabel: String { self == .mac ? "局域网直连 · 2 ms" : "自建中继 · 28 ms" }
        var branchLabel: String { self == .mac ? "feat/release-v1" : "main" }
        var projectLabel: String { self == .mac ? "hsocial-app" : "ops-monitor" }
    }

    enum DemoTab: String, CaseIterable, Identifiable {
        case sessions = "对话与审批"
        case schedules = "助理与定时"
        case overview = "连接与开源"
        var id: String { rawValue }
    }

    enum ApprovalOutcome {
        case pending
        case approved
        case rejected
    }

    struct DemoMessage: Identifiable {
        let id = UUID()
        let isUser: Bool
        let title: String
        let body: String
        let tag: String?
    }

    @State private var selectedDevice: DemoDevice = .mac
    @State private var selectedTab: DemoTab = .sessions
    @State private var approvalOutcome: ApprovalOutcome = .pending
    @State private var showDiff = false
    @State private var showArtifactPreview = false
    @State private var draftSent = false
    @State private var cronBriefEnabled = true
    @State private var cronHealthEnabled = true
    @State private var composerText = ""
    @State private var extraMessages: [DemoMessage] = []

    private let quickPrompts = [
        "总结本次改动的测试覆盖率",
        "列出还没合并的 Git 文件",
        "生成一页发版摘要",
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    demoBanner
                    devicePicker
                    tabPicker

                    switch selectedTab {
                    case .sessions:
                        sessionSection
                    case .schedules:
                        scheduleAndAssistantSection
                    case .overview:
                        overviewAndGitHubSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("体验演示工作台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("去配对") {
                        dismiss()
                        onStartPairing()
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showArtifactPreview) {
                DemoArtifactSheet()
            }
        }
    }

    // MARK: - Top Banner & Pickers

    private var demoBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.attentionText)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("本地交互演示模式（Interactive Demo）")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("以下为内置沙箱数据，无需配对即可体验审批、会话、助理与文件预览。连接你自己的电脑请前往 GitHub 安装免费开源桌面端。")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .background(Theme.attentionTint, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.attentionRing, lineWidth: 0.6))
    }

    private var devicePicker: some View {
        HStack(spacing: 8) {
            ForEach(DemoDevice.allCases) { device in
                let active = selectedDevice == device
                Button {
                    Haptics.select()
                    withAnimation(.snappy(duration: 0.2)) { selectedDevice = device }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: device.icon)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(active ? Theme.primaryLabel : Theme.ink2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(device.rawValue)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                Circle().fill(Theme.online).frame(width: 5.5, height: 5.5)
                                Text(device.transportLabel)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(active ? Theme.card : Theme.subtle, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(active ? Theme.ink.opacity(0.28) : Theme.lineSubtle, lineWidth: active ? 1 : 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var tabPicker: some View {
        Picker("演示视图", selection: $selectedTab) {
            ForEach(DemoTab.allCases) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .onChange(of: selectedTab) { Haptics.select() }
    }

    // MARK: - Tab 1: Sessions & Interactive Approval

    private var sessionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink2)
                    Text(selectedDevice.projectLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text(selectedDevice.branchLabel)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.subtle, in: Capsule())
                    Spacer()
                    Text("写入确认")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.successText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Theme.okTint, in: Capsule())
                }

                Divider()

                demoBubble(
                    isUser: true,
                    title: "你",
                    body: selectedDevice == .mac
                        ? "排查连接重试偶发失败的问题，跑完单测后把改动整理成发版说明。"
                        : "巡检昨晚 03:00 的定时任务日志，汇总异常项并准备周报摘要。",
                    tag: nil
                )

                demoBubble(
                    isUser: false,
                    title: "AI 智能体",
                    body: selectedDevice == .mac
                        ? "已定位问题：切网瞬间旧连接未取消重试定时器。我已修复重连状态机并补充 3 条回归测试，准备执行全量测试并导出发版说明。"
                        : "已完成日志巡检：98.4% 定时任务正常执行，发现 1 次上游接口超时并在第 2 次自动重试成功。已生成巡检报告草稿。",
                    tag: "已完成代码分析 · 2 处文件变更"
                )

                Button {
                    Haptics.tap()
                    withAnimation(.snappy(duration: 0.2)) { showDiff.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 13))
                        Text(showDiff ? "收起 Git 改动预览" : "查看示例 Git 改动（+18 / -6）")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Image(systemName: showDiff ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                if showDiff {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("src/reconnect/scheduler.ts")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.ink2)
                            .padding(.bottom, 2)
                        Text("- this.timer = setTimeout(retry, delay)")
                            .foregroundStyle(Theme.dangerText)
                        Text("+ this.cancelPendingRetry()")
                            .foregroundStyle(Theme.successText)
                        Text("+ this.timer = setTimeout(retry, backoff(attempt))")
                            .foregroundStyle(Theme.successText)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)
                    .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                approvalCard

                ForEach(extraMessages) { msg in
                    demoBubble(isUser: msg.isUser, title: msg.title, body: msg.body, tag: msg.tag)
                }

                if approvalOutcome == .approved {
                    Button {
                        Haptics.tap()
                        showArtifactPreview = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "doc.richtext.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.primaryLabel)
                                .frame(width: 30, height: 30)
                                .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("exports/release-checklist.md")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                Text("点击预览生成的发版报告产物")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.ink3)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(11)
                        .background(Theme.okTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .surfaceCard(radius: 18, padding: 15)

            // Quick interactive follow-up composer
            VStack(alignment: .leading, spacing: 9) {
                Text("试试在演示会话中发一句指令")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                    .padding(.leading, 2)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(quickPrompts, id: \.self) { prompt in
                            Button {
                                sendDemoPrompt(prompt)
                            } label: {
                                Text(prompt)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.ink)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(Theme.card, in: Capsule())
                                    .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("输入任意示例追问…", text: $composerText)
                        .font(.system(size: 14))
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                        .onSubmit { sendDemoPrompt(composerText) }

                    Button {
                        sendDemoPrompt(composerText)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.onInkFill)
                            .frame(width: 40, height: 40)
                            .background(Theme.inkFill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var approvalCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(approvalOutcome == .pending ? Theme.attentionDot : approvalOutcome == .approved ? Theme.ok : Theme.danger)
                    .frame(width: 7, height: 7)
                Text(
                    approvalOutcome == .pending
                        ? "等待你的单次审批"
                        : approvalOutcome == .approved
                            ? "已允许执行（106/106 测试通过）"
                            : "已拒绝本次命令"
                )
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
            }

            Text("命令：`npm test && node scripts/release-notes.mjs`")
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            if approvalOutcome == .pending {
                HStack(spacing: 9) {
                    Button {
                        Haptics.success()
                        withAnimation(.snappy(duration: 0.2)) { approvalOutcome = .approved }
                    } label: {
                        Text("允许本次")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SolidPrimaryButtonStyle(height: 38, radius: 10))
                    .accessibilityIdentifier("demo.approve")

                    Button {
                        Haptics.warning()
                        withAnimation(.snappy(duration: 0.2)) { approvalOutcome = .rejected }
                    } label: {
                        Text("拒绝")
                            .font(.system(size: 13.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(QuietButtonStyle(height: 38, radius: 10))
                }
            } else {
                Button("重置审批示例") {
                    Haptics.select()
                    withAnimation(.snappy(duration: 0.2)) { approvalOutcome = .pending }
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.link)
            }
        }
        .padding(12)
        .background(
            approvalOutcome == .pending ? Theme.attentionTint : Theme.subtle,
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(approvalOutcome == .pending ? Theme.attentionRing : Theme.lineSubtle, lineWidth: 0.6)
        )
    }

    private func demoBubble(isUser: Bool, title: String, body: String, tag: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isUser ? Theme.ink3 : Theme.ink)
                if let tag {
                    Text(tag)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.subtle, in: Capsule())
                }
            }
            Text(body)
                .font(.system(size: 14))
                .foregroundStyle(Theme.prose)
                .lineSpacing(3)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isUser ? Theme.subtle : Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
    }

    private func sendDemoPrompt(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Haptics.tap()
        composerText = ""
        withAnimation(.snappy(duration: 0.2)) {
            extraMessages.append(DemoMessage(isUser: true, title: "你", body: trimmed, tag: nil))
            extraMessages.append(
                DemoMessage(
                    isUser: false,
                    title: "AI 智能体（演示）",
                    body: "收到「\(trimmed)」。这是本地演示沙箱回复：配对你的 Mac、Windows 或 Linux 设备后，这里会实时调用你电脑上的 Codex / Claude Code / Gemini 等智能体并返回真实结果。",
                    tag: "沙箱回复"
                )
            )
        }
    }

    // MARK: - Tab 2: Schedules & Assistant

    private var scheduleAndAssistantSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.violet)
                    Text("7×24 云端个人助理（示例）")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                Text("每日 09:00 自动汇总 GitHub Issues 与服务器健康状态，敏感邮件与外部发送动作默认等待你在手机上确认。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2.5)

                VStack(alignment: .leading, spacing: 8) {
                    Text("待确认周报邮件草稿")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("主题：v1.0.0 发版准备就绪 · 106 项单测通过\n收件人：team@example.com")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink2)
                        .lineSpacing(2)

                    if draftSent {
                        Label("已模拟确认发送（仅本地演示，未发真实邮件）", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.successText)
                    } else {
                        Button {
                            Haptics.success()
                            withAnimation(.snappy(duration: 0.2)) { draftSent = true }
                        } label: {
                            Text("模拟确认发送")
                                .font(.system(size: 13.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SolidPrimaryButtonStyle(height: 38, radius: 10))
                    }
                }
                .padding(12)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .surfaceCard(radius: 18, padding: 15)

            VStack(alignment: .leading, spacing: 10) {
                Text("跨设备定时任务（示例）")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)

                Toggle(isOn: $cronBriefEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("每日早间研发简报")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("Cron 0 9 * * 1-5 · Linux 云节点")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.ink3)
                    }
                }
                .tint(Theme.ok)

                Divider()

                Toggle(isOn: $cronHealthEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("服务健康巡检（零 Token 检测，异常再唤醒 AI）")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("每 30 分钟 · MacBook Pro")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                    }
                }
                .tint(Theme.ok)
            }
            .surfaceCard(radius: 18, padding: 15)
        }
    }

    // MARK: - Tab 3: Overview & GitHub CTA

    private var overviewAndGitHubSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("端到端安全架构")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)

                securityRow(icon: "lock.shield.fill", title: "Noise IK 端到端加密", detail: "私钥仅存本机钥匙串，不上传云端；同局域网默认直连。")
                securityRow(icon: "hand.raised.fill", title: "三级设备授权", detail: "由电脑端逐台授予「只读 / 写入确认 / 完全访问」，手机不可自行提权。")
                securityRow(icon: "terminal.fill", title: "完全开源免费（AGPL-3.0）", detail: "无云端账号体系、无商业内购，可在 GitHub 审查源码并一键安装桌面端。")
            }
            .surfaceCard(radius: 18, padding: 15)

            VStack(alignment: .leading, spacing: 10) {
                Text("连接你自己的电脑")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("在 Mac、Windows 或 Linux 服务器安装免费的开源 hsocial 桌面端，打开「设备互联」扫码即可配对。")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2.5)

                Link(destination: AppExternalLinks.githubRepoURL) {
                    Label("前往 GitHub 获取开源电脑端", systemImage: "arrow.up.right.square")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidPrimaryButtonStyle(height: 44, radius: 12))

                Button {
                    dismiss()
                    onStartPairing()
                } label: {
                    Label("我已安装电脑端，立即扫码配对", systemImage: "qrcode.viewfinder")
                        .font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(QuietButtonStyle(height: 42, radius: 12))
            }
            .surfaceCard(radius: 18, padding: 15)
        }
    }

    private func securityRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.ink2)
                .frame(width: 28, height: 28)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink2)
                    .lineSpacing(2)
            }
        }
    }
}

private struct DemoArtifactSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("# 发版验证报告（示例产物）")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Theme.ink)
                    Text("生成路径：`exports/release-checklist.md` · 本地演示预览")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.ink3)
                    Divider()
                    Text("""
                    - 单元测试：106 / 106 全部通过
                    - 端到端加密：Noise IK 握手与会话重连回归通过
                    - 权限边界：单次审批不提权、私钥仅存本地 Keychain
                    - 下一步：在 Mac / Windows / Linux 安装开源桌面端即可处理真实项目产物（支持 Markdown、PDF、Word、Excel、PPTX 预览）
                    """)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.prose)
                    .lineSpacing(5)
                }
                .padding(18)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("产物预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
