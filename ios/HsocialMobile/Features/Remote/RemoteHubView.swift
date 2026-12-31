import ReplayKit
import SwiftUI

/// 设备全能工作台：选一台电脑或云服务器，统一掌控它的远程桌面、工具、本机定时任务与全部工作台管理。
struct RemoteHubView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Binding var path: [AppRoute]
    let onAddComputer: () -> Void

    @AppStorage("remote.host") private var savedHost = ""
    @State private var status: RemoteStatus?
    @State private var statusHost: String?
    @State private var issue: RemoteError?
    @State private var issueHost: String?
    @State private var quotas: UsageQuotas?
    @State private var quotasHost: String?
    @State private var systemStats: SystemStats?
    @State private var statsHost: String?
    @State private var marketUpdates: Int = 0
    @State private var marketHost: String?
    @State private var workspaceApps: [WorkspaceAppDescriptor] = []
    @State private var workspaceAppsHost: String?
    @State private var tick = 0
    @State private var busyAgent: String?
    @State private var busyScheduleId: String?
    @State private var showNewSchedule = false
    @State private var inbox: ControlTarget?
    @State private var git: ControlTarget?

    private var target: ControlTarget? {
        model.controlTargets.first { $0.hostId == savedHost }
            ?? model.controlTargets.first(where: \.usable) ?? model.controlTargets.first
    }
    /// 只展示属于当前电脑的状态，切换设备时不会闪出上一台的内容。
    private var current: RemoteStatus? { statusHost == target?.hostId ? status : nil }
    private var currentIssue: RemoteError? { issueHost == target?.hostId ? issue : nil }
    private var currentQuotas: UsageQuotas? { quotasHost == target?.hostId ? quotas : nil }
    private var currentStats: SystemStats? { statsHost == target?.hostId ? systemStats : nil }
    private var currentMarketUpdates: Int { marketHost == target?.hostId ? marketUpdates : 0 }
    private var currentWorkspaceApps: [WorkspaceAppDescriptor] {
        guard workspaceAppsHost == target?.hostId else { return [] }
        return workspaceApps
            .filter { $0.enabled && $0.hasUI }
            .sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.id < $1.id }
    }
    private var allowed: Bool { current?.allowed == true }
    private var switchState: Bool { target.flatMap { model.runtime($0.viaHostId ?? $0.hostId) }?.remoteControl ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let target {
                    if target.usable, let stats = currentStats { telemetryStrip(target, stats) }
                    if !target.usable {
                        card { offline(target) }
                    } else if let current, !current.allowed {
                        card { denied(current, target) }
                    } else if let currentIssue, current == nil {
                        card { failed(currentIssue, target) }
                    } else if target.headless {
                        cloudTerminalHero(target)
                    } else {
                        screenCard(target)
                    }
                    if model.runtime(target.hostId)?.connection.welcome?.screenShare == true, target.usable { shareCard(target) }
                    routeCard(target)
                    tiles(target)
                    schedulesSection(target)
                    if !currentWorkspaceApps.isEmpty { workspaceAppsSection(target) }
                    manageList(target)
                    if let agents = current?.agents, !agents.isEmpty, target.usable { agentList(agents, target) }
                    if let providers = currentQuotas?.providers.filter({ $0.windows?.contains { $0.usedPercent != nil } == true }), !providers.isEmpty {
                        quotaList(providers)
                    }
                } else {
                    card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("还没有设备").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                            Text("配对电脑或云服务器后，可以在这里直接操作屏幕、终端、浏览器、本机定时与全部工作台配置。").font(.system(size: 14)).foregroundStyle(Theme.ink2)
                            Button("扫码添加", action: onAddComputer).buttonStyle(InkButtonStyle())
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 34)
        }
        .background(Theme.desk)
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .refreshable {
            await load()
            await loadQuotas()
            await loadTelemetry()
            if let target {
                await model.refreshSchedulesForTarget(hostId: target.hostId, viaHostId: target.viaHostId)
                await loadWorkspaceApps(target)
            }
        }
        .task(id: [target?.id ?? "", String(target?.usable == true), String(switchState), String(tick), String(scenePhase == .active)]) {
            guard scenePhase == .active, target?.usable == true else { return }
            while !Task.isCancelled {
                await load()
                guard !Task.isCancelled else { break }
                await loadTelemetry()
                try? await Task.sleep(for: .seconds(current?.allowed == false ? 10 : 5))
            }
        }
        .task(id: "\(target?.id ?? "")-\(target?.usable == true)-\(target?.grant ?? "")") {
            if let target, target.usable {
                if model.projects[target.hostId] == nil { try? await model.loadProjects(target) }
                async let q: Void = loadQuotas()
                async let s: Void = model.refreshSchedulesForTarget(hostId: target.hostId, viaHostId: target.viaHostId)
                async let m: Void = loadMarketBadge(target)
                async let w: Void = loadWorkspaceApps(target)
                _ = await (q, s, m, w)
            }
        }
        .sheet(item: $inbox) { DeviceInboxView(target: $0) }
        .sheet(item: $git) { GitProjectsView(target: $0) }
        .sheet(isPresented: $showNewSchedule) {
            if let target {
                ScheduleEditorSheet(target: target, existing: nil)
            }
        }
    }

    // MARK: - header

    private var header: some View {
        HStack(spacing: 10) {
            Text("设备").font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            if let target {
                Menu {
                    ForEach(model.controlTargets) { t in
                        Button { savedHost = t.hostId } label: {
                            Label("\(t.name) · \(t.routeCaption)", systemImage: t.hostId == target.hostId ? "checkmark" : "desktopcomputer")
                        }
                    }
                    Divider()
                    Button { path.append(.computers) } label: { Label("电脑与连接", systemImage: "point.3.connected.trianglepath.dotted") }
                } label: {
                    HStack(spacing: 6) {
                        HostGlyph(platform: target.platform, size: 13)
                        Text(target.name).font(.system(size: 14.5, weight: .medium)).lineLimit(1)
                        Circle().fill(target.online ? Theme.online : Theme.faint).frame(width: 7, height: 7)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink3)
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 38).frame(maxWidth: 210)
                    .fixedSize(horizontal: true, vertical: false)
                    .glassCapsule()
                }
                .accessibilityIdentifier("remote.device")
            }
        }
        .padding(.leading, 20).padding(.trailing, 16).frame(height: 56)
        .background(Theme.desk.ignoresSafeArea(edges: .top))
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading).surfaceCard(radius: 18, padding: 16)
    }

    private func offline(_ target: ControlTarget) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(target.name) 离线").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(target.isProxied ? "转发它的电脑或这台电脑没有在线。" : model.runtime(target.hostId)?.connection.detailStatusLabel ?? "正在等待连接")
                    .font(.system(size: 13)).foregroundStyle(Theme.ink3)
            }
            Spacer()
            Button("重连") { model.runtime(target.viaHostId ?? target.hostId)?.connection.reconnectNow() }.buttonStyle(QuietButtonStyle(height: 36, radius: 10))
        }
    }

    private func failed(_ issue: RemoteError, _ target: ControlTarget) -> some View {
        let old = ["unsupported", "restricted", "METHOD_NOT_FOUND"].contains(issue.code)
        return VStack(alignment: .leading, spacing: 8) {
            Text(old ? "需要更新电脑端" : "暂时读不到电脑状态").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(old ? "\(target.name) 上的 hsocial 版本还不支持手机遥控，更新并重新打开后即可使用。" : issue.message)
                .font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
            Button("重试") { tick += 1 }.buttonStyle(QuietButtonStyle(height: 36, radius: 10))
        }
    }

    private func denied(_ s: RemoteStatus, _ target: ControlTarget) -> some View {
        let host = s.hop == "hub" ? (target.viaHostName ?? target.name) : target.name
        let peer = s.hop != "hub" && target.isProxied ? "转发它的 \(target.viaHostName ?? "电脑")" : "这台手机"
        let headless = target.headless || target.isLinuxNode
        return VStack(alignment: .leading, spacing: 10) {
            Label("还没有允许遥控", systemImage: "lock").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
            if s.reason == "readonly" {
                Text("\(host) 只给了\(peer)读取权限。请在电脑的设备页把权限改为「写入确认」，再打开「允许遥控」。")
            } else if s.reason == "unsupported" {
                Text("\(host) 这个版本不支持遥控，请更新后重试。")
            } else {
                Text("出于安全考虑，只能在电脑上打开：")
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 在 \(host) 上打开 hsocial 的设备页")
                    Text("2. 找到\(peer)，勾选「允许遥控」并确认")
                    if headless {
                        Text("没有桌面时运行 daemon.mjs set-remote <设备编号> on").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.ink3)
                    }
                }
            }
            Text("打开后这里会自动更新。随时可以在电脑上关闭，立即生效。").foregroundStyle(Theme.ink3)
        }
        .font(.system(size: 14)).foregroundStyle(Theme.ink2)
        .accessibilityIdentifier("remote.denied")
    }

    // MARK: - telemetry & headless hero

    private func telemetryStrip(_ target: ControlTarget, _ s: SystemStats) -> some View {
        let ms = target.isProxied ? target.latencyMs : (model.runtime(target.hostId)?.connection.latencyMs ?? target.latencyMs)
        let memText: String = {
            if let used = s.memUsedMB, let total = s.totalMemMB {
                return String(format: "%.1f/%.0fG", Double(used) / 1024, Double(total) / 1024)
            }
            return s.memPercent.map { "\($0)%" } ?? "--"
        }()
        return HStack(spacing: 0) {
            telemetryCell(label: target.routeCaption, value: ms.map { "\($0) ms" } ?? "在线")
            Rectangle().fill(Theme.lineSubtle).frame(width: 0.5, height: 22)
            telemetryCell(label: "CPU", value: s.cpuPercent.map { "\($0)%" } ?? "--")
            Rectangle().fill(Theme.lineSubtle).frame(width: 0.5, height: 22)
            telemetryCell(label: "内存", value: memText)
        }
        .surfaceCard(radius: 14, padding: 10)
    }

    private func telemetryCell(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.ink3).lineLimit(1)
            Text(value).font(.system(size: 12.5, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.ink).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func cloudTerminalHero(_ target: ControlTarget) -> some View {
        let ready = allowed && target.usable
        let note = ready ? "24/7 无头 Linux 节点 · 打开持久化终端" : "打开「允许遥控」后即可直接接入终端"
        return Button { path.append(.remoteTerminal(hostId: target.hostId, terminalId: nil)) } label: {
            HStack(spacing: 14) {
                Image(systemName: "terminal").font(.system(size: 28, weight: .light)).frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("云端终端").font(.system(size: 18, weight: .semibold))
                    Text(note).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                if ready { Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.7)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 104)
            .background(Color(hex: 0x141416), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(!ready)
    }

    private func isDesktopBlockedByFreeRelay(_ target: ControlTarget) -> Bool {
        current?.desktop?.blockedByFreeRelay == true || model.isRemoteDesktopBlockedByFreeRelay(hostId: target.hostId)
    }

    // MARK: - screen

    private func screenCard(_ target: ControlTarget) -> some View {
        let ready = current?.desktop?.supported == true
        let blockedByFreeRelay = isDesktopBlockedByFreeRelay(target)
        let note: String = {
            if current == nil { return "正在读取电脑状态…" }
            if !ready {
                return current?.desktop == nil ? "请先更新电脑端 hsocial" : target.headless ? "服务器没有桌面，请用下面的终端" : "这台电脑的版本还不支持，请更新 hsocial"
            }
            if blockedByFreeRelay {
                return "当前经官方免费中继连接，仅支持对话、审批、终端与文件；请切回局域网或配置自建私有中继"
            }
            return "看到并操作整个桌面"
        }()
        return Button {
            if blockedByFreeRelay {
                Haptics.tap()
                model.showToast(icon: "network.slash", text: current?.desktop?.blockedReason ?? freeRelayDesktopDisabledMessage)
                path.append(.computers)
            } else {
                path.append(.remoteScreen(hostId: target.hostId))
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: blockedByFreeRelay ? "display.trianglebadge.exclamationmark" : "display")
                    .font(.system(size: 30, weight: .light))
                    .frame(width: 52)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("远程桌面").font(.system(size: 18, weight: .semibold))
                        if ready && blockedByFreeRelay {
                            Text("免费中继暂不支持")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(note).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                if ready { Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.7)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 16).frame(maxWidth: .infinity, minHeight: 116)
            .background(Color(hex: 0x141416), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(!allowed || !ready)
        .accessibilityLabel("远程桌面，\(note)")
        .accessibilityIdentifier("remote.screen")
    }

    /// 反过来：在这台电脑上看手机。iOS 只允许由人在手机上开始，而且电脑只能看，不能点。
    private func shareCard(_ target: ControlTarget) -> some View {
        BroadcastCard(accessibilityLabel: "投屏到 \(target.name)") {
            guard let host = model.runtime(target.hostId)?.connection.host else {
                model.showToast(icon: "wifi.slash", text: "电脑当前未直连，暂时无法投屏", isError: true)
                return false
            }
            let status = ScreenShareTicket(key: model.identity.staticKey.rawRepresentation, host: host).saveWithStatus()
            guard status == errSecSuccess else {
                model.showToast(icon: "exclamationmark.triangle.fill", text: "无法准备投屏（错误码 \(status)），请解锁手机后重试", isError: true)
                return false
            }
            return true
        } onUnavailable: {
            model.showToast(icon: "exclamationmark.triangle.fill", text: "系统投屏面板暂不可用，请重试", isError: true)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right").font(.system(size: 19, weight: .medium)).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("投屏到 \(target.name)").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text("电脑上会显示这台手机的屏幕，只能看").font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .foregroundStyle(Theme.ink)
            .surfaceCard(radius: 18, padding: 14)
        }
        .accessibilityIdentifier("remote.share")
    }

    private func routeCard(_ target: ControlTarget) -> some View {
        Button { path.append(.computers) } label: {
            RouteDiagram(target: target, runtime: model.runtime(target.viaHostId ?? target.hostId))
                .surfaceCard(radius: 18, padding: 14)
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开电脑与连接")
    }

    // MARK: - tiles

    private func tiles(_ target: ControlTarget) -> some View {
        let terminals = current?.terminals ?? [], browsers = current?.browsers ?? []
        let usedTerminals = terminals.filter { $0.agent && !$0.held && $0.exitCode == nil }.count
        let gitCount = model.projects[target.hostId]?.filter { $0.isGit == true }.count ?? 0
        let files = model.fileCount(hostId: target.hostId)
        let ready = allowed && target.usable
        let blockedByFreeRelay = isDesktopBlockedByFreeRelay(target)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
            tile("屏幕", "macwindow", !ready ? "未开启" : blockedByFreeRelay ? "免费中继不可用" : current?.computer?.active == nil ? "选择窗口" : "1 个共享窗口",
                 dot: !blockedByFreeRelay && (current?.computer?.active.map { $0.shared && !$0.held } ?? false),
                 on: ready && current?.computer?.supported == true) {
                if blockedByFreeRelay {
                    model.showToast(icon: "network.slash", text: current?.desktop?.blockedReason ?? freeRelayDesktopDisabledMessage)
                    path.append(.computers)
                } else {
                    path.append(.remoteScreen(hostId: target.hostId))
                }
            }
            tile("终端", "terminal", !ready ? "未开启" : terminals.isEmpty ? "新建" : usedTerminals > 0 ? "\(terminals.count) 个 · \(usedTerminals) 占用" : "\(terminals.count) 个",
                 dot: usedTerminals > 0, on: ready) { path.append(.remoteTerminal(hostId: target.hostId, terminalId: nil)) }
            tile("浏览器", "globe", !ready ? "未开启" : browsers.isEmpty ? "打开网页" : "\(browsers.reduce(0) { $0 + max(1, $1.tabCount ?? 1) }) 个标签页",
                 dot: browsers.contains { $0.sessionId != nil && !$0.held }, on: ready) { path.append(.remoteBrowser(hostId: target.hostId, browserId: nil)) }
            tile("文件", "folder", files == 0 ? "报告与导出物" : "\(files) 个文件", on: true) {
                path.append(.files(hostId: target.hostId))
            }
            tile("Git", "arrow.triangle.branch", gitCount == 0 ? "没有仓库" : "\(gitCount) 个仓库", on: target.usable && gitCount > 0) { git = target }
            let pendingInbox = model.pendingInboxCount(for: target.hostId)
            tile("互传", "arrow.up.arrow.down", pendingInbox > 0 ? "\(pendingInbox) 个待保存" : "收发文件", dot: pendingInbox > 0, on: target.usable) { inbox = target }
        }
        .surfaceCard(radius: 20, padding: 8)
    }

    private func tile(_ title: String, _ icon: String, _ detail: String, dot: Bool = false, on: Bool, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(Theme.ink)
                    .frame(width: 48, height: 48).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(alignment: .topTrailing) { if dot { Circle().fill(Theme.attentionDot).frame(width: 10, height: 10).overlay(Circle().stroke(Theme.card, lineWidth: 2)).offset(x: 2, y: -2) } }
                VStack(spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10).contentShape(Rectangle())
            .opacity(on ? 1 : 0.4)
        }
        .buttonStyle(.plain).disabled(!on)
        .accessibilityIdentifier("remote.tile.\(title)")
    }

    // MARK: - per-device schedules

    private func schedulesSection(_ target: ControlTarget) -> some View {
        let snap = model.schedulesSnapshot(for: target)
        let jobs = snap?.jobs ?? []
        let enabledCount = snap?.counts.enabled ?? 0
        let attentionCount = snap?.counts.attention ?? 0
        return CardSection(title: "本机定时任务") {
            if !target.usable {
                Text("重新连接后查看这台设备的定时任务")
                    .font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            } else if snap == nil {
                Button {
                    Haptics.tap()
                    path.append(.schedules(hostId: target.hostId))
                } label: {
                    CardRow(title: "查看 \(target.name) 的定时任务", detail: "支持本机与云端定时可视化配置及对话创建同步") {
                        IconTile(systemName: "calendar.badge.clock", color: Theme.ink2, size: 38)
                    } trail: { Chevron() }
                }
                .buttonStyle(.plain)
            } else if jobs.isEmpty {
                Button {
                    Haptics.tap()
                    if target.canConfirmWrites { showNewSchedule = true } else { path.append(.schedules(hostId: target.hostId)) }
                } label: {
                    CardRow(title: "为 \(target.name) 创建定时任务", detail: target.headless ? "24/7 云端定时执行，支持智能体、助理与零 Token 探活" : "支持每日巡检、自动汇报与对话直接创建同步") {
                        IconTile(systemName: "calendar.badge.clock", color: Theme.attentionDot, size: 38)
                    } trail: { Chevron() }
                }
                .buttonStyle(.plain)
            } else {
                ForEach(Array(jobs.prefix(3).enumerated()), id: \.element.id) { i, job in
                    if i > 0 { RowDivider(inset: 14) }
                    let canToggle = job.canMutate(on: target)
                    HStack(spacing: 10) {
                        Button {
                            Haptics.tap()
                            path.append(.schedules(hostId: target.hostId))
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Text(job.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                                    if job.isAiCreated { StatusChip(text: "AI 创建", tone: .attention) }
                                    else if job.isCircuitTripped { StatusChip(text: "已熔断", tone: .attention) }
                                    else if job.isZeroTokenShell { StatusChip(text: "零 Token") }
                                }
                                Text("\(job.scheduleText ?? "定时") · 下次 \(ScheduleDateFormat.nextLabel(job.state?.nextRunAt))")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if busyScheduleId == job.id {
                            SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 50)
                        } else {
                            Toggle(job.name, isOn: Binding(
                                get: { job.enabled },
                                set: { on in
                                    Haptics.select()
                                    Task { await quickToggleSchedule(target, job, enabled: on) }
                                }
                            ))
                            .labelsHidden()
                            .tint(Theme.online)
                            .disabled(!canToggle || busyScheduleId != nil)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
                if target.canConfirmWrites {
                    RowDivider(inset: 14)
                    Button {
                        Haptics.tap()
                        showNewSchedule = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
                            Text("新建定时任务").font(.system(size: 14, weight: .medium))
                        }
                        .foregroundStyle(Theme.link)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } trailing: {
            Button {
                Haptics.tap()
                path.append(.schedules(hostId: target.hostId))
            } label: {
                HStack(spacing: 4) {
                    if attentionCount > 0 {
                        Text("\(attentionCount) 关注").foregroundStyle(Theme.attentionText)
                    } else if !jobs.isEmpty {
                        Text("\(enabledCount) 启用").foregroundStyle(Theme.ink3)
                    } else {
                        Text("全部").foregroundStyle(Theme.ink3)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .disabled(!target.usable)
        }
        .padding(.top, 4)
        .opacity(target.usable ? 1 : 0.45)
    }

    private func workspaceAppsSection(_ target: ControlTarget) -> some View {
        let apps = currentWorkspaceApps
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("工作台插件")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    Haptics.tap()
                    path.append(.manage(hostId: target.hostId, page: .market))
                } label: {
                    HStack(spacing: 3) {
                        Text("管理")
                        Image(systemName: "chevron.right").font(.system(size: 10.5, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                }
                .buttonStyle(.plain)
                .disabled(!target.usable)
            }
            VStack(spacing: 0) {
                ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                    if idx > 0 { Divider().overlay(Theme.lineSubtle).padding(.leading, 60) }
                    Button {
                        Haptics.tap()
                        path.append(.pluginApp(hostId: target.hostId, pluginId: app.id, title: app.displayName))
                    } label: {
                        HStack(spacing: 12) {
                            IconTile(systemName: WorkspaceAppHostProtocol.sfSymbol(for: app.sidebar?.icon), color: Theme.orange, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(app.displayName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    Text("v\(app.version)")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(Theme.ink3)
                                }
                                if let desc = app.description, !desc.isEmpty {
                                    Text(desc)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Theme.ink3)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.faint)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!target.usable)
                }
            }
            .surfaceCard(radius: 18, padding: 0)
        }
        .padding(.top, 6)
        .opacity(target.usable ? 1 : 0.45)
    }

    private func manageList(_ target: ControlTarget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("管理工作台").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                ForEach(ManagePage.hub, id: \.self) { manageTile($0, target) }
            }
        }
        .padding(.top, 8).opacity(target.usable ? 1 : 0.45)
    }

    private func manageTile(_ page: ManagePage, _ target: ControlTarget) -> some View {
        let locked = target.ceiling.rank < page.needs.rank
        return Button { Haptics.tap(); path.append(.manage(hostId: target.hostId, page: page)) } label: {
            HStack(spacing: 11) {
                IconTile(systemName: page.icon, color: page.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(locked ? "需要\(page.needs.label)" : page.summary).font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                }.lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if locked {
                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.faint)
                } else if page == .market, currentMarketUpdates > 0 {
                    Text("↑\(currentMarketUpdates)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.attentionDot, in: Capsule())
                }
            }
            .surfaceCard(radius: 18, padding: 12)
        }
        .buttonStyle(.plain).disabled(!target.usable)
        .accessibilityIdentifier("manage.\(page.icon)")
    }

    // MARK: - agents & quotas

    private func agentList(_ agents: [RemoteStatus.Agent], _ target: ControlTarget) -> some View {
        section("智能体正在使用") {
            ForEach(Array(agents.enumerated()), id: \.element.key) { i, a in
                if i > 0 { Divider().overlay(Theme.lineSubtle).padding(.leading, 46) }
                HStack(spacing: 10) {
                    AgentDisc(agentId: a.agentId ?? "", size: 30, running: !a.taken)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(["terminal": "终端", "browser": "浏览器", "computer": "窗口"][a.tool] ?? a.tool).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Theme.ink)
                        Text(a.taken ? "你已接管 · \(a.sessionTitle ?? "")" : a.sessionTitle ?? "").font(.system(size: 12)).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("观看") { open(a, target) }.buttonStyle(QuietButtonStyle(height: 32, radius: 10))
                    if a.tool != "terminal" || a.id != nil {
                        Button(a.taken ? "交还" : "接管") { hold(a, target) }.buttonStyle(QuietButtonStyle(height: 32, radius: 10)).disabled(busyAgent != nil)
                    }
                }
                .padding(.vertical, 9)
            }
        }
    }

    private func quotaList(_ providers: [UsageQuotas.Provider]) -> some View {
        section("额度") {
            ForEach(providers) { p in
                ForEach(p.windows?.filter { $0.usedPercent != nil } ?? []) { w in
                    let used = min(max(w.usedPercent ?? 0, 0), 100)
                    VStack(spacing: 6) {
                        HStack {
                            Text("\(p.name) · \(w.label)").foregroundStyle(Theme.ink)
                            Spacer()
                            Text("已用 \(Int(used.rounded()))%").foregroundStyle(used >= 90 ? Theme.attentionText : Theme.ink3).monospacedDigit()
                        }
                        .font(.system(size: 13))
                        GeometryReader { g in
                            Capsule().fill(Theme.subtle)
                                .overlay(alignment: .leading) { Capsule().fill(used >= 90 ? Theme.attentionDot : Theme.ink).frame(width: g.size.width * used / 100) }
                        }.frame(height: 4)
                    }
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink3).padding(.leading, 4)
            VStack(spacing: 0) { content() }.padding(.horizontal, 14).padding(.vertical, 5)
                .frame(maxWidth: .infinity).surfaceCard(radius: 16, padding: 0)
        }
    }

    // MARK: - data

    private func open(_ a: RemoteStatus.Agent, _ target: ControlTarget) {
        switch a.tool {
        case "terminal": path.append(.remoteTerminal(hostId: target.hostId, terminalId: a.id))
        case "browser": path.append(.remoteBrowser(hostId: target.hostId, browserId: a.id))
        default: path.append(.remoteScreen(hostId: target.hostId))
        }
    }

    private func hold(_ a: RemoteStatus.Agent, _ target: ControlTarget) {
        busyAgent = a.key
        Haptics.tap()
        Task {
            do {
                try await RemoteClient(model: model, hostId: target.hostId).send("remote.\(a.tool)", a.taken ? "release" : "take", a.id.map { ["id": .string($0)] } ?? [:])
                if !a.taken { open(a, target) }
            } catch { model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true) }
            busyAgent = nil
            tick += 1
        }
    }

    private func load() async {
        guard let target, target.usable else { return }
        let id = target.hostId
        let client = RemoteClient(model: model, hostId: id)
        do {
            let next = try await client.status()
            guard !Task.isCancelled, self.target?.hostId == id else { return }
            status = next
            statusHost = id
            issue = nil
            issueHost = nil
        } catch {
            guard !Task.isCancelled, self.target?.hostId == id else { return }
            if statusHost != id || error.endsRemote { status = nil }
            issue = error as? RemoteError ?? RemoteError(code: "failed", message: error.localizedDescription)
            issueHost = id
        }
    }

    private func loadQuotas() async {
        guard let target, target.usable else { return }
        let id = target.hostId
        guard let next = try? await model.quotas(target), !Task.isCancelled, self.target?.hostId == id else { return }
        quotas = next
        quotasHost = id
    }

    private func loadTelemetry() async {
        guard let target, target.usable else { return }
        let id = target.hostId
        if let next = try? await model.callTarget(hostId: id, viaHostId: target.viaHostId, method: "system.stats", params: ["expectedHostId": .string(id)], as: SystemStats.self, timeout: 6),
           !Task.isCancelled, self.target?.hostId == id {
            systemStats = next
            statsHost = id
        }
    }

    private func loadMarketBadge(_ target: ControlTarget) async {
        guard target.usable else { return }
        let id = target.hostId
        if let snap = try? await model.callTarget(hostId: id, viaHostId: target.viaHostId, method: "marketplace.status", params: ["expectedHostId": .string(id)], as: ManagedMarket.self, timeout: 12),
           !Task.isCancelled, self.target?.hostId == id {
            let fallbackCount = snap.platforms.filter { $0.updateAvailable == true }.count + snap.allWorkspaceApps.filter { $0.updateAvailable == true }.count
            marketUpdates = snap.updatablePluginCount ?? fallbackCount
            marketHost = id
        }
    }

    private func loadWorkspaceApps(_ target: ControlTarget) async {
        guard target.usable else { return }
        let id = target.hostId
        if let res = try? await model.callTarget(hostId: id, viaHostId: target.viaHostId, method: "workspaceApps.list", params: ["expectedHostId": .string(id)], as: WorkspaceAppsListResponse.self, timeout: 10),
           !Task.isCancelled, self.target?.hostId == id {
            workspaceApps = res.apps
            workspaceAppsHost = id
        }
    }

    private func quickToggleSchedule(_ target: ControlTarget, _ job: ScheduleJob, enabled: Bool) async {
        busyScheduleId = job.id
        defer { busyScheduleId = nil }
        do {
            _ = try await model.toggleSchedule(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id, enabled: enabled)
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}

/// 负责把 RPSystemBroadcastPickerView 挂在活动窗口树里，并通过原生按钮同步触发系统的投屏确认面板。
/// 直接把 RPSystemBroadcastPickerView 做成低透明度 overlay 放在 SwiftUI ScrollView 中时，
/// iOS 26+ 的 HostingScrollView 会吞掉点击，导致点卡片无响应。
@MainActor
final class BroadcastPickerController {
    weak var picker: RPSystemBroadcastPickerView?

    static func findButton(in root: UIView) -> UIButton? {
        if let button = root as? UIButton { return button }
        for sub in root.subviews {
            if let hit = findButton(in: sub) { return hit }
        }
        return nil
    }

    @discardableResult
    func present() -> Bool {
        guard let picker, let button = Self.findButton(in: picker) else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }
}

private struct BroadcastCard<Label: View>: View {
    let accessibilityLabel: String
    let prepare: () -> Bool
    let onUnavailable: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var controller = BroadcastPickerController()

    var body: some View {
        Button {
            Haptics.tap()
            guard prepare() else { return }
            if !controller.present() {
                onUnavailable()
            }
        } label: {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            BroadcastPickerHost(controller: controller)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct BroadcastPickerHost: UIViewRepresentable {
    let controller: BroadcastPickerController

    private var extensionBundleId: String {
        (Bundle.main.bundleIdentifier ?? "app.hsocial.mobile") + ".broadcast"
    }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.preferredExtension = extensionBundleId
        view.showsMicrophoneButton = false
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        controller.picker = view
        return view
    }

    func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {
        view.preferredExtension = extensionBundleId
        view.showsMicrophoneButton = false
        controller.picker = view
    }
}

/// 墨黑主按钮。
struct InkButtonStyle: ButtonStyle {
    var height: CGFloat = 46
    var radius: CGFloat = 14
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 44 ? 15.5 : 14, weight: .semibold))
            .foregroundStyle(Theme.onInkFill)
            .padding(.horizontal, 18).frame(minHeight: height)
            .background(Theme.inkFill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
    }
}

/// 手机 → 电脑的线路图：正在用的线路为绿色，备用线路为灰色虚线。
struct RouteDiagram: View {
    let target: ControlTarget
    let runtime: HostRuntime?

    private var lan: Bool { runtime?.connection.activeTransport?.isLan == true && runtime?.isConnected == true }
    private var relay: Bool { runtime?.isConnected == true && !lan }
    private var ms: String { runtime?.connection.latencyMs.map { " · \($0) ms" } ?? "" }
    private var hasRelay: Bool { runtime?.host.effectiveRelays.isEmpty == false }

    var body: some View {
        HStack(spacing: 10) {
            node("iphone", "这台 iPhone")
            VStack(spacing: 8) {
                lane("wifi", lan ? "局域网直连\(ms)" : "局域网 · 未连通", on: lan)
                lane("cloud", !hasRelay ? "中继 · 未配置" : relay ? "\(runtime?.connection.activeTransport?.displayLabel ?? "加密中继")\(ms)" : "中继 · 待命", on: relay)
                if target.isProxied { Text("再由 \(target.viaHostName ?? "电脑") 转发").font(.system(size: 11)).foregroundStyle(Theme.ink3) }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 5) {
                HostGlyph(platform: target.platform, size: 20).frame(height: 26)
                Text(target.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(target.online ? Theme.ink : Theme.faint).frame(width: 78)
        }
        .accessibilityElement(children: .combine)
    }

    private func node(_ icon: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium)).frame(height: 26)
            Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }.foregroundStyle(Theme.ink).frame(width: 72)
    }

    private func lane(_ icon: String, _ text: String, on: Bool) -> some View {
        VStack(spacing: 4) {
            Label(text, systemImage: icon).font(.system(size: 11.5, weight: .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? Theme.successText : Theme.ink3)
            Line().stroke(on ? Theme.online : Theme.faint.opacity(0.5), style: StrokeStyle(lineWidth: on ? 2 : 1, dash: on ? [] : [3, 4])).frame(height: 2)
        }
    }

    private struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}

/// 选择一个仓库查看改动。
private struct GitProjectsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ControlTarget
    @State private var states: [String: Branches] = [:]
    @State private var picked: Branches?

    var body: some View {
        NavigationStack {
            List(model.projects[target.hostId]?.filter { $0.isGit == true } ?? []) { p in
                Button { picked = states[p.id] } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.name).foregroundStyle(Theme.ink)
                            Label(states[p.id]?.display ?? p.branch ?? "HEAD", systemImage: "arrow.triangle.branch").font(.caption).foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        if let s = states[p.id] {
                            if s.shareGit != true { Text("未共享差异").font(.caption).foregroundStyle(Theme.ink3) }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.faint)
                        } else { SquareSpinner(size: 13, tint: Theme.ink3) }
                    }.contentShape(Rectangle())
                }
                .disabled(states[p.id] == nil)
                .task {
                    if let s = try? await model.gitBranches(target: target, projectId: p.id, summaryOnly: true) { states[p.id] = s }
                }
            }
            .navigationTitle("Git · \(target.name)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(item: $picked) { GitReviewView(target: target, projectId: $0.projectId, shared: $0.shareGit == true) }
        }
    }
}

extension Branches: Identifiable { var id: String { projectId } }
