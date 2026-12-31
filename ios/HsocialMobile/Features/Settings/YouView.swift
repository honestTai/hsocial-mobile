import SwiftUI
import UIKit

/// 我的（个人中心、设备管理与远程互联配置）：
/// 统一采用分层浅灰底（Theme.desk）+ 纯白/抬升灰圆角卡片 + 统一 30pt 图标徽章行 + 一键测速配置与连接引导。
struct YouView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]
    let onAddComputer: () -> Void

    @AppStorage("device.name") private var deviceName = ""
    @AppStorage("appearance.mode") private var appearanceMode = 0
    @State private var showRenameAlert = false
    @State private var showSetupGuide = false
    @State private var showUpdateSheet = false
    @State private var showFeedbackSheet = false
    @State private var draftName = ""

    private var updater: AppUpdateChecker { AppUpdateChecker.shared }

    private var totalSessions: Int {
        model.runtimes.reduce(0) { $0 + $1.sessions.count }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                identityHeroCard

                computersSection

                connectionSecuritySection

                notificationsSection

                preferencesSection

                aboutSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 36)
        }
        .background(Theme.desk.ignoresSafeArea())
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSetupGuide) {
            SetupGuideSheet(onAddDevice: {
                showSetupGuide = false
                onAddComputer()
            })
        }
        .sheet(isPresented: $showUpdateSheet) {
            if let update = updater.available {
                AppUpdateSheet(updater: updater, info: update) {
                    model.showToast(icon: "doc.on.doc", text: "已复制下载链接")
                }
            }
        }
        .sheet(isPresented: $showFeedbackSheet) {
            FeedbackIssueSheet()
        }
        .alert("修改本机名称", isPresented: $showRenameAlert) {
            TextField("例如：我的 iPhone", text: $draftName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                model.renameThisDevice(draftName)
                model.showToast(icon: "checkmark.circle.fill", text: "已同步本机名称")
            }
        } message: {
            Text("修改后会自动同步显示在所有已连接电脑与 Linux 节点的设备列表中。")
        }
    }

    // MARK: - Identity Hero Card

    private var identityHeroCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Color(hex: 0x3B4552), Color(hex: 0x1A212A)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "iphone")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                }
                .frame(width: 54, height: 54)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(model.onlineCount > 0 ? Theme.online : Theme.faint)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(Theme.card, lineWidth: 2.2))
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(DeviceIdentity.deviceName)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Button {
                            Haptics.tap()
                            draftName = DeviceIdentity.deviceName
                            showRenameAlert = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.ink3)
                                .frame(width: 24, height: 24)
                                .background(Theme.subtle, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("修改本机名称")
                    }

                    HStack(spacing: 5) {
                        Text(DeviceIdentity.osDescription)
                        Text("·")
                        Text("指纹 \(String(model.identity.deviceId.prefix(8)))")
                            .font(.system(size: 12.5, design: .monospaced))
                    }
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink3)
                }

                Spacer(minLength: 0)
            }

            Divider().background(Theme.lineSubtle)

            // 底部三列核心状态条
            HStack(spacing: 0) {
                heroStat(value: "\(model.onlineCount)/\(model.runtimes.count)", label: "在线设备", accent: model.onlineCount > 0 ? Theme.ok : Theme.ink3)
                verticalDivider
                heroStat(value: "\(totalSessions)", label: "远程对话", accent: Theme.ink)
                verticalDivider
                heroStat(value: "\(model.allPendingItems.count)", label: "待你处理", accent: model.allPendingItems.isEmpty ? Theme.ink3 : Theme.attentionText)
            }
        }
        .surfaceCard(radius: 20, padding: 16)
    }

    private func heroStat(value: String, label: String, accent: Color) -> some View {
        VStack(spacing: 2.5) {
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity)
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(Theme.lineSubtle)
            .frame(width: 0.5, height: 24)
    }

    // MARK: - Section 1: My Computers & Linux Nodes

    private var computersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("电脑与连接", count: model.runtimes.count)
                Spacer()
                if !model.runtimes.isEmpty {
                    Button("管理") {
                        Haptics.tap()
                        path.append(.computers)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .padding(.trailing, 4)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(model.runtimes.enumerated()), id: \.element.id) { _, rt in
                    Button {
                        Haptics.tap()
                        path.append(.computers)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Theme.subtle)
                                HostGlyph(platform: rt.host.platform, size: 16)
                                    .foregroundStyle(rt.isConnected ? Theme.ink : Theme.faint)
                            }
                            .frame(width: 38, height: 38)

                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 5) {
                                    Text(rt.host.name)
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    if rt.host.isLinuxNode {
                                        Text("Linux")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.ink2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Theme.subtle, in: Capsule())
                                    }
                                }
                                Text("\(rt.host.platformDisplayName) · \(rt.host.version.isEmpty ? "已配对" : "v\(rt.host.version)")")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            if rt.host.wasRemoved {
                                statusBadge("已撤销", dot: Theme.danger, fg: Theme.dangerText, bg: Theme.dangerTint)
                            } else if rt.isConnected {
                                let prefix = rt.connection.activeTransport?.compactBadgeLabel ?? "在线"
                                let label = rt.connection.latencyMs.map { "\(prefix) · \($0) ms" } ?? prefix
                                statusBadge(label, dot: Theme.online, fg: Theme.successText, bg: Theme.okTint)
                            } else {
                                statusBadge(rt.state.shortLabel, dot: Theme.faint, fg: Theme.ink3, bg: Theme.subtle)
                            }

                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    RowDivider(inset: 64)
                }

                Button {
                    Haptics.tap()
                    onAddComputer()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "qrcode.viewfinder", color: Theme.ink)
                        Text("添加电脑或 Linux 服务器")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        }
    }

    // MARK: - Section 2: Connection, Relay & Guided Setup

    private var connectionSecuritySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("连接与安全")

            VStack(spacing: 0) {
                Button {
                    Haptics.tap()
                    showSetupGuide = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "safari", color: Theme.violet)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("快速上手与连接引导")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.ink)
                            Text("电脑局域网直连、Linux 无头节点与防火墙排查")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                RowDivider(inset: 58)

                HStack(spacing: 12) {
                    SettingsIconBadge(systemName: "lock.shield.fill", color: Theme.ok)
                    Text("加密协议")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text("Noise IK · ChaChaPoly")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                RowDivider(inset: 58)

                HStack(spacing: 12) {
                    SettingsIconBadge(systemName: "checkmark.shield.fill", color: Theme.orange)
                    Text("手机权限")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text("在电脑的设备页调整")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        }
    }

    // MARK: - Section 2.5: Notifications & Dynamic Island (Live Activities)

    private var notificationsSection: some View {
        let nm = NotificationManager.shared
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("通知与灵动岛")

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    SettingsIconBadge(systemName: "bell.badge.fill", color: Theme.orange)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("系统通知权限")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Text("灵动岛 / 锁屏实时活动：\(nm.liveActivitiesEnabled ? "系统已开启" : "请在系统设置开启")")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    if nm.authorizationStatus == .authorized || nm.authorizationStatus == .provisional {
                        statusBadge("已允许", dot: Theme.online, fg: Theme.successText, bg: Theme.okTint)
                    } else if nm.authorizationStatus == .denied {
                        Button("去设置") {
                            nm.openSystemSettings()
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.ink)
                    } else {
                        Button("开启") {
                            Task { _ = await nm.requestAuthorization() }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                RowDivider(inset: 58)

                Toggle(isOn: Binding(get: { nm.approvalAlertsEnabled }, set: { nm.approvalAlertsEnabled = $0 })) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "hand.raised.fill", color: Theme.orange)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("操作审批提醒")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Text("智能体等待确认时发出高优先级时效通知")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                    }
                }
                .tint(Theme.online)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                RowDivider(inset: 58)

                Toggle(isOn: Binding(get: { nm.completionAlertsEnabled }, set: { nm.completionAlertsEnabled = $0 })) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "checkmark.circle.fill", color: Theme.ok)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("任务完成与失败提醒")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Text("App 在后台时提醒任务执行结果")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                    }
                }
                .tint(Theme.online)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                RowDivider(inset: 58)

                Toggle(isOn: Binding(get: { nm.liveActivityEnabled }, set: { nm.liveActivityEnabled = $0 })) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "platter.filled.top.iphone", color: Theme.violet)
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("灵动岛与锁屏实时活动")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Text("实时显示运行中对话、耗时与待审批数量")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                    }
                }
                .tint(Theme.online)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                RowDivider(inset: 58)

                Button {
                    Haptics.tap()
                    let name = model.preferredOnlineRuntime()?.host.name ?? "我的电脑"
                    Task {
                        await nm.sendTestAlertAndLiveActivity(hostName: name)
                        model.showToast(icon: "bell.badge.fill", text: "已发送测试通知与灵动岛预览（约 12 秒）")
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("发送测试通知与灵动岛预览")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        }
        .task { await nm.refreshAuthorizationStatus() }
    }

    // MARK: - Section 3: Appearance & Device Preferences

    private var preferencesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("偏好设置")

            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "circle.lefthalf.filled", color: Theme.violet)
                        Text("外观模式")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                    }

                    HStack(spacing: 6) {
                        appearanceOption(tag: 0, title: "跟随系统", icon: "circle.lefthalf.filled")
                        appearanceOption(tag: 1, title: "浅色", icon: "sun.max")
                        appearanceOption(tag: 2, title: "深色", icon: "moon")
                    }
                    .padding(3)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                RowDivider(inset: 58)

                Button {
                    Haptics.tap()
                    draftName = DeviceIdentity.deviceName
                    showRenameAlert = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "iphone.gen3", color: Theme.ink2)
                        Text("本机名称")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text(DeviceIdentity.deviceName)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        }
    }

    private func appearanceOption(tag: Int, title: String, icon: String) -> some View {
        let active = appearanceMode == tag
        return Button {
            Haptics.select()
            withAnimation(.snappy(duration: 0.18)) { appearanceMode = tag }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Theme.ink : Theme.ink3)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(active ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 4: About

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("关于")

            VStack(spacing: 0) {
                Button {
                    Haptics.tap()
                    UIPasteboard.general.string = model.identity.deviceId
                    model.showToast(icon: "doc.on.doc", text: "已复制设备指纹")
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "key.fill", color: Theme.ink3)
                        Text("设备指纹")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Text(String(model.identity.deviceId.prefix(12)))
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.ink3)
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                RowDivider(inset: 58)

                HStack(spacing: 12) {
                    SettingsIconBadge(systemName: "info.circle", color: Theme.ink3)
                    Text("版本")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.ink)
                    Spacer()
                    Text(updater.currentDisplayVersion)
                        .font(.system(size: 13.5).monospacedDigit())
                        .foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                RowDivider(inset: 58)

                Button {
                    Haptics.tap()
                    if updater.available != nil {
                        showUpdateSheet = true
                    } else {
                        Task {
                            switch await updater.check(force: true) {
                            case .updateAvailable:
                                showUpdateSheet = true
                            case .upToDate:
                                model.showToast(icon: "checkmark.circle.fill", text: "当前已是最新版本（\(updater.currentDisplayVersion)）")
                            case .failed(let msg):
                                model.showToast(icon: "exclamationmark.triangle.fill", text: msg, isError: true)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "arrow.down.circle.fill", color: updater.available != nil ? Theme.ok : Theme.ink2)
                        Text("检查更新")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        if updater.isChecking {
                            SquareSpinner(size: 16)
                        } else if let update = updater.available {
                            statusBadge("新版本 \(update.displayVersion)", dot: Theme.online, fg: Theme.successText, bg: Theme.okTint)
                        } else {
                            Text("已是最新")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.ink3)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(updater.isChecking)
                .accessibilityIdentifier("about.checkUpdate")

                RowDivider(inset: 58)

                Button {
                    Haptics.tap()
                    showFeedbackSheet = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "ant.fill", color: Theme.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("反馈问题 / 提交 Issue")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Text("提交 Bug 或建议到 GitHub 主仓库（附带脱敏环境信息）")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.feedback")

                RowDivider(inset: 58)

                Link(destination: AppExternalLinks.githubRepoURL) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "star.fill", color: Theme.ink)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("开源仓库 · 给 hsocial 点个 Star")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Text("AGPL-3.0 开源免费 · 支持持续迭代与下载桌面端")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        if let stars = model.githubStarCount, stars > 0 {
                            Text("★ \(stars)")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Theme.subtle, in: Capsule())
                        }
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.github")

                RowDivider(inset: 58)

                Link(destination: AppExternalLinks.supportURL) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "lifepreserver", color: Theme.ink2)
                        Text("技术支持与使用文档")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.support")

                RowDivider(inset: 58)

                Link(destination: AppExternalLinks.privacyURL) {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemName: "hand.raised.fill", color: Theme.ink2)
                        Text("隐私政策")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.ink)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.privacy")

                if updater.allowTestFlightChannel {
                    RowDivider(inset: 58)

                    Button {
                        Haptics.tap()
                        updater.openDownload()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemName: "arrow.up.right.square", color: Theme.ink2)
                            Text("前往 TestFlight 下载")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("about.testflight")
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))

            Text("私钥保存在本机钥匙串且不随云端备份；同局域网默认加密直连，远程私有中继仅转发分桶密文。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
                .padding(.horizontal, 8)
                .padding(.top, 2)
        }
    }

    private func sectionTitle(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text("\(count)")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.horizontal, 6)
    }

    private func statusBadge(_ text: String, dot: Color, fg: Color, bg: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(text).font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(bg, in: Capsule())
    }
}

private struct SettingsIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.12))
            Image(systemName: systemName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: 30, height: 30)
    }
}

// MARK: - Reusable Setup Guide Sheet (re-openable anytime from Settings)

struct SetupGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAddDevice: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    guideCard(
                        icon: "laptopcomputer",
                        color: Theme.ink,
                        title: "连接 Windows / Mac 桌面端",
                        steps: [
                            "在电脑端左侧进入「设备互联」，点击「一键开启并生成配对码」",
                            "确认手机与电脑处于同一 Wi-Fi 或 Tailscale 内网",
                            "在 iPhone 扫码并核对双方显示的 6 位确认码即可完成加密配对",
                        ]
                    )

                    guideCard(
                        icon: "server.rack",
                        color: Theme.orange,
                        title: "连接 Linux 7×24 服务器与私有中继",
                        steps: [
                            "在桌面端「设备互联 → Linux 一键配置向导」生成 Docker 或 systemd 配置",
                            "在 Linux VPS 开启内置私有中继，一台服务器兼任工作节点与私有中继",
                            "在 iPhone 扫码或输入 8 位短码添加，会自动优先局域网或最快中继",
                        ]
                    )

                    guideCard(
                        icon: "wrench.and.screwdriver",
                        color: Theme.ok,
                        title: "局域网直连快速排查",
                        steps: [
                            "iOS「设置 → 隐私与安全性 → 本地网络」确保已放行本 App",
                            "Windows 公用 Wi-Fi 需在桌面端「连通性诊断」中放行 TCP 18642 端口",
                            "如开启了系统级虚拟网卡（TUN）或 VPN 代理，请将局域网网段设为直连",
                        ]
                    )

                    Button {
                        Haptics.tap()
                        onAddDevice()
                    } label: {
                        Label("立即添加新设备", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SolidPrimaryButtonStyle(height: 48, radius: 15))

                    Link(destination: AppExternalLinks.githubRepoURL) {
                        Label("前往 GitHub 获取免费开源电脑端", systemImage: "arrow.up.right.square")
                            .font(.system(size: 14, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(QuietButtonStyle(height: 44, radius: 14))
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("连接与配置引导")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private func guideCard(icon: String, color: Color, title: String, steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SettingsIconBadge(systemName: icon, color: color)
                Text(title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(steps.enumerated()), id: \.offset) { idx, text in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1)")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(Theme.primaryLabel)
                            .frame(width: 19, height: 19)
                            .background(Theme.primaryFill, in: Circle())
                        Text(text)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .surfaceCard(radius: 18, padding: 14)
    }
}

// MARK: - Quick Search Sheet

struct QuickSearchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onOpenSession: (String, String?, String) -> Void
    let onOpenBot: (String, String?, String) -> Void
    let onOpenFile: (String, String?, String, String) -> Void
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bots = model.scopedBots.filter {
            q.isEmpty || $0.bot.name.lowercased().contains(q) || $0.bot.handle.lowercased().contains(q) || $0.bot.description.lowercased().contains(q)
        }
        let files = model.scopedFiles.filter {
            q.isEmpty || $0.file.name.lowercased().contains(q) || $0.hostName.lowercased().contains(q)
        }
        let sessions: [(id: String, target: ControlTarget, session: SessionDigest)] = model.scopedControlTargets.flatMap { target in
            model.sessions(hostId: target.hostId, viaHostId: target.viaHostId)
                .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.line.lowercased().contains(q) }
                .map { ("\(target.hostId):\($0.id)", target, $0) }
        }

        NavigationStack {
            List {
                if !bots.isEmpty {
                    Section("个人助理") {
                        ForEach(bots.prefix(8)) { item in
                            Button {
                                Haptics.tap()
                                onOpenBot(item.hostId, item.viaHostId, item.bot.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.bot.iconName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color(hex: item.bot.accentColorHex))
                                        .frame(width: 28, height: 28)
                                        .background(Color(hex: item.bot.accentColorHex).opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(item.bot.name)  @\(item.bot.handle)")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        Text(item.hostName)
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.ink3)
                                    }
                                }
                            }
                        }
                    }
                }
                if !files.isEmpty {
                    Section("文件与报告") {
                        ForEach(files.prefix(12)) { item in
                            Button {
                                Haptics.tap()
                                onOpenFile(item.hostId, item.viaHostId, item.file.relPath, item.file.name)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.file.iconName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.primaryLabel)
                                        .frame(width: 28, height: 28)
                                        .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.file.name)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        Text("\(item.hostName) · \(item.file.kindLabel) · \(item.file.sizeText)")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.ink3)
                                    }
                                }
                            }
                        }
                    }
                }
                if !sessions.isEmpty {
                    Section("对话") {
                        ForEach(sessions.prefix(20), id: \.id) { item in
                            Button {
                                Haptics.tap()
                                onOpenSession(item.target.hostId, item.target.viaHostId, item.session.id)
                            } label: {
                                HStack(spacing: 11) {
                                    AgentDisc(agentId: item.session.agentId, size: 28, waiting: item.session.needsYou, running: item.session.running)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.session.title.isEmpty ? "未命名对话" : item.session.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                        Text(item.target.name + " · " + Format.relative(item.session.updatedAt))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.ink3)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索个人助理、文件报告或对话")
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

// MARK: - Feedback / GitHub Issue Sheet

private struct FeedbackIssueSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var category: IssueFeedbackCategory = .bug
    @State private var title: String = ""
    @State private var detail: String = ""

    private var updater: AppUpdateChecker { AppUpdateChecker.shared }

    private var transportSummary: String {
        let connected = model.runtimes.filter(\.isConnected)
        if connected.isEmpty { return "未连接" }
        if connected.allSatisfy({ $0.connection.activeTransport?.isLan == true }) { return "局域网直连" }
        if connected.contains(where: { $0.connection.activeTransport?.isLan == true }) { return "局域网与中继混合" }
        return "加密中继"
    }

    private var diagnostics: String {
        let device = UIDevice.current
        return AppExternalLinks.diagnosticSummary(
            appVersion: updater.currentDisplayVersion,
            osVersion: "\(device.systemName) \(device.systemVersion)",
            deviceModel: device.model,
            onlineHosts: model.onlineCount,
            totalHosts: model.hosts.count,
            transportSummary: transportSummary
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 类型切换
                    HStack(spacing: 6) {
                        ForEach(IssueFeedbackCategory.allCases) { item in
                            let active = category == item
                            Button {
                                Haptics.select()
                                withAnimation(.snappy(duration: 0.16)) { category = item }
                            } label: {
                                Text(item.label)
                                    .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Theme.ink : Theme.ink3)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 34)
                                    .background(active ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(active ? Theme.line : Color.clear, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("问题标题（选填）")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.leading, 4)
                        TextField("例如：远程桌面横屏点击位置偏移", text: $title)
                            .font(.system(size: 15))
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("详细说明与复现步骤（选填）")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.leading, 4)
                        TextEditor(text: $detail)
                            .font(.system(size: 14.5))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 92)
                            .padding(10)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ok)
                            Text("自动附带的脱敏环境信息")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                        }
                        Text(diagnostics)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("不包含密钥、设备指纹、主机名、IP、中继地址或聊天内容。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard(radius: 16, padding: 14)

                    Button {
                        Haptics.tap()
                        let url = AppExternalLinks.issueReportURL(
                            category: category,
                            title: title,
                            description: detail,
                            diagnostics: diagnostics
                        )
                        openURL(url)
                        dismiss()
                    } label: {
                        Label("前往 GitHub 主仓库提交 Issue", systemImage: "arrow.up.right.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SolidPrimaryButtonStyle(height: 48, radius: 14))

                    HStack(spacing: 10) {
                        Button {
                            Haptics.tap()
                            UIPasteboard.general.string = diagnostics
                            model.showToast(icon: "doc.on.doc", text: "已复制脱敏诊断信息")
                        } label: {
                            Label("复制诊断信息", systemImage: "doc.on.doc")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(QuietButtonStyle(height: 40, radius: 12))

                        Button {
                            Haptics.tap()
                            openURL(AppExternalLinks.githubIssuesURL)
                        } label: {
                            Label("查看已有 Issue", systemImage: "arrow.up.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(QuietButtonStyle(height: 40, radius: 12))
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("反馈问题 / 提交 Issue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
    }
}
