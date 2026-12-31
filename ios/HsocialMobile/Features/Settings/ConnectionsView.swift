import SwiftUI

/// 电脑与连接：当前连接状态卡、已配对电脑列表与添加按钮。
struct ConnectionsView: View {
    @Environment(AppModel.self) private var model
    let onAddComputer: () -> Void

    @AppStorage("connections.host") private var selected = ""
    @State private var userSelectedHost = false
    @State private var removing: KnownHost?
    @State private var measuring = false
    @State private var stats: [String: SystemStats] = [:]

    private var target: ControlTarget? {
        let saved = model.controlTargets.first { $0.hostId == selected }
        if userSelectedHost, let saved { return saved }
        if let saved, saved.online { return saved }
        return model.controlTargets.first(where: \.online)
            ?? saved
            ?? model.controlTargets.first
    }

    private var otherOnlineCount: Int {
        model.controlTargets.filter { $0.online && $0.hostId != target?.hostId }.count
    }

    private var runtime: HostRuntime? {
        target.flatMap { model.runtime($0.viaHostId ?? $0.hostId) }
    }

    private var isReachable: Bool {
        if let target { return target.online }
        return false
    }

    private var hasKnownRelay: Bool {
        if let runtime, !runtime.host.effectiveRelays.isEmpty { return true }
        if !model.officialRelays.filter({ $0.status == "active" && $0.healthStatus != "offline" }).isEmpty { return true }
        return model.hosts.contains { !$0.effectiveRelays.isEmpty }
    }

    private func transportLabel(for transport: ActiveTransport) -> String {
        if let origin = transport.relayOrigin, let info = model.relayLabel(for: origin) {
            return info.isOfficial ? "官方免费 · \(info.name)" : info.name
        }
        return transport.displayLabel
    }

    private var connectedDetailLine: String {
        guard let target else { return "" }
        let route: String
        if target.isProxied {
            route = "经 \(target.viaHostName ?? "电脑") 转发"
        } else if let transport = runtime?.connection.activeTransport {
            route = transportLabel(for: transport)
        } else {
            route = "局域网"
        }
        if let ms = runtime?.connection.latencyMs ?? target.latencyMs {
            return "\(route) · \(ms) ms"
        }
        return route
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                statusCard
                devices
                officialRelaysSection
                Button { Haptics.tap(); onAddComputer() } label: {
                    Label("扫码或输入 8 位短码添加", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(InkButtonStyle(height: 50, radius: 16))
                .accessibilityIdentifier("connections.add")
            }
            .padding(16).padding(.bottom, 20)
        }
        .background(Theme.desk.ignoresSafeArea())
        .navigationTitle("电脑与连接").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await measure() } } label: {
                    if measuring { SquareSpinner(size: 13, tint: Theme.ink2) } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(measuring).accessibilityLabel("重新检测延迟")
            }
        }
        .task { await measure() }
        .task(id: model.controlTargets.map { "\($0.hostId)-\($0.online)" }.joined(separator: ",")) {
            while !Task.isCancelled {
                await loadStats()
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .confirmationDialog(
            "移除「\(removing?.name ?? "")」？",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("移除", role: .destructive) { if let h = removing { model.removeHost(h.hostId) } }
        } message: {
            Text("移除后需要重新扫码或输入短码配对。由它自动互联的设备也会一起移除。")
        }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink).padding(.leading, 4).accessibilityAddTraits(.isHeader)
    }

    // MARK: - status card

    private var statusCard: some View {
        let hasOtherOnline = !isReachable && otherOnlineCount > 0
        let iconName = isReachable ? "checkmark.circle.fill" : (hasOtherOnline ? "desktopcomputer" : "wifi.slash")
        let titleText: String = {
            if isReachable {
                if model.controlTargets.count > 1, let name = target?.name {
                    return "已连接 · \(name)"
                }
                return "已连接"
            }
            if hasOtherOnline, let name = target?.name {
                return "\(name) 离线"
            }
            return "现在不能远程"
        }()
        let subtitleText: String = {
            if isReachable { return connectedDetailLine }
            if hasOtherOnline {
                return "其他 \(otherOnlineCount) 台电脑在线 · 正在自动重试"
            }
            return hasKnownRelay ? "正在自动重试" : "连上同一个 Wi-Fi 就会自动恢复"
        }()

        return HStack(spacing: 14) {
            Image(systemName: iconName)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(isReachable ? Theme.ok : Theme.ink3)
                .frame(width: 44, height: 44)
                .background(isReachable ? Theme.okTint : Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.system(size: 13.5).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(2)
                if isReachable, let s = target.flatMap({ stats[$0.hostId] }), let line = statsLine(s) {
                    Text(line)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(2)
                        .accessibilityIdentifier("connections.stats")
                }
            }

            Spacer(minLength: 4)
        }
        .surfaceCard(radius: 20, padding: 16)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connections.status")
    }

    // MARK: - devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("我的电脑 \(model.controlTargets.count)")
            VStack(spacing: 0) {
                ForEach(Array(model.controlTargets.enumerated()), id: \.element.id) { i, t in
                    if i > 0 { RowDivider(inset: 64) }
                    row(t)
                }
                if model.controlTargets.isEmpty {
                    Text("还没有配对的电脑")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        }
    }

    private func row(_ t: ControlTarget) -> some View {
        let rt = t.isProxied ? nil : model.runtime(t.hostId)
        let isCurrent = t.hostId == target?.hostId
        return HStack(spacing: 0) {
            Button { Haptics.select(); userSelectedHost = true; selected = t.hostId } label: {
                HStack(spacing: 12) {
                    HostGlyph(platform: t.platform, size: 16).foregroundStyle(t.online ? Theme.ink : Theme.faint)
                        .frame(width: 40, height: 40).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(t.name).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                            Circle().fill(t.online ? Theme.online : Theme.faint).frame(width: 6, height: 6)
                            if isCurrent {
                                Text("当前")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Theme.subtle, in: Capsule())
                            }
                        }
                        Text(caption(t, rt))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(rt?.host.wasRemoved == true ? Theme.dangerText : Theme.ink3)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.leading, 12).padding(.vertical, 11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            Menu {
                if let rt {
                    if !rt.isConnected, !rt.host.wasRemoved {
                        Button { rt.connection.reconnectNow() } label: { Label("重新连接", systemImage: "arrow.clockwise") }
                    }
                    if let hub = rt.host.introducedBy {
                        Text("由「\(model.hosts.first { $0.hostId == hub }?.name ?? "电脑")」自动互联，在那台电脑上管理")
                    } else {
                    Button(role: .destructive) { removing = rt.host } label: { Label("移除这台电脑", systemImage: "trash") }
                    }
                } else {
                    Text("由 \(t.viaHostName ?? "电脑") 转发，在那台电脑上管理")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("管理 \(t.name)")
        }
    }

    // MARK: - official free relays

    private var officialRelaysSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                title("官方免费中继")
                Spacer()
                Button {
                    Haptics.tap()
                    Task {
                        await model.refreshOfficialRelays(force: true)
                        await model.probeOfficialRelays()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if model.isRefreshingOfficialRelays {
                            SquareSpinner(size: 11, tint: Theme.ink2)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(model.isRefreshingOfficialRelays ? "测速中…" : "刷新测速")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.ink2)
                }
                .buttonStyle(.plain)
                .disabled(model.isRefreshingOfficialRelays)
            }

            VStack(spacing: 0) {
                if model.officialRelays.isEmpty {
                    Text("自动同步中 · 局域网与自建中继不受影响")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .padding(.horizontal, 14)
                } else {
                    ForEach(Array(model.officialRelays.enumerated()), id: \.element.id) { i, relay in
                        if i > 0 { RowDivider(inset: 16) }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(relay.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                    .layoutPriority(1)
                                Spacer(minLength: 6)
                                if let ms = relay.measuredLatencyMs {
                                    Text("\(ms) ms")
                                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(ms < 80 ? Theme.ok : Theme.ink2)
                                        .fixedSize()
                                } else {
                                    Text(relay.healthStatus == "offline" ? "离线" : "就绪")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(relay.healthStatus == "offline" ? Theme.dangerText : Theme.ink3)
                                        .fixedSize()
                                }
                            }
                            if !relay.region.isEmpty || relay.status == "draining" || !relay.allowRemoteDesktop {
                                HStack(spacing: 6) {
                                    if !relay.region.isEmpty {
                                        Text(relay.region)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Theme.ink3)
                                            .lineLimit(1)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Theme.subtle, in: Capsule())
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    if !relay.allowRemoteDesktop {
                                        Text("不含远程桌面")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Theme.ink3)
                                            .lineLimit(1)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Theme.subtle, in: Capsule())
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    if relay.status == "draining" {
                                        Text("维护中")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(Theme.orange)
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                            Text(relaySubtitle(relay))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink3)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line, lineWidth: 0.5))

            Text("优先局域网直连，跨网优先自建私有中继；官方免费中继支持对话、审批、终端与文件传输（不含远程桌面）。")
                .font(.system(size: 12))
                .foregroundStyle(Theme.faint)
                .padding(.horizontal, 4)
        }
    }

    private func relaySubtitle(_ relay: OfficialRelayInfo) -> String {
        var parts: [String] = []
        if relay.maxBpsPerHost > 0 {
            let mb = Double(relay.maxBpsPerHost) / (1024.0 * 1024.0)
            let formatted = mb.rounded() == mb ? String(Int(mb)) : String(format: "%.1f", mb)
            parts.append("限速 \(formatted) MB/s")
        }
        parts.append(relay.note.isEmpty ? "Noise IK 端到端加密 · 仅盲转密文" : relay.note)
        return parts.joined(separator: " · ")
    }

    private func caption(_ t: ControlTarget, _ rt: HostRuntime?) -> String {
        guard t.online else {
            if rt?.host.wasRemoved == true { return "这台手机已被电脑移除" }
            return rt?.state.shortLabel ?? "离线"
        }
        let routeLabel: String = {
            if t.isProxied { return t.routeCaption }
            if let transport = rt?.connection.activeTransport { return transportLabel(for: transport) }
            return "局域网"
        }()
        var parts = [routeLabel]
        if let ms = rt?.connection.latencyMs ?? t.latencyMs { parts.append("\(ms) ms") }
        parts.append(t.ceiling.shortLabel)
        if let rt, t.canConfirmWrites { parts.append(rt.remoteControl ? "可遥控" : "未允许遥控") }
        if let s = stats[t.hostId] {
            if let cpu = s.cpuPercent { parts.append("CPU \(cpu)%") }
            if let mem = s.memPercent { parts.append("内存 \(mem)%") }
        }
        return parts.joined(separator: " · ")
    }

    /// 一行性能摘要：CPU、内存（已用/总量）和负载。
    private func statsLine(_ s: SystemStats) -> String? {
        var parts: [String] = []
        if let cpu = s.cpuPercent { parts.append("CPU \(cpu)%") }
        if let mem = s.memPercent {
            if let used = s.memUsedMB, let total = s.totalMemMB {
                parts.append("内存 \(text(used)) / \(text(total)) (\(mem)%)")
            } else { parts.append("内存 \(mem)%") }
        }
        if let load = s.loadAvg?.first { parts.append(String(format: "负载 %.2f", load)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func text(_ mb: Int) -> String {
        String(format: mb >= 10240 ? "%.0f GB" : "%.1f GB", Double(mb) / 1024)
    }

    private func loadStats() async {
        for t in model.controlTargets where t.online {
            if let s = try? await model.callTarget(hostId: t.hostId, viaHostId: t.viaHostId, method: "system.stats", as: SystemStats.self, timeout: 5) {
                stats[t.hostId] = s
            }
        }
    }

    private func measure() async {
        guard !measuring else { return }
        measuring = true
        await withTaskGroup(of: Void.self) { g in
            for rt in model.runtimes where rt.isConnected {
                g.addTask { await rt.connection.measureLatency() }
            }
            g.addTask { await model.probeOfficialRelays() }
        }
        measuring = false
    }
}
