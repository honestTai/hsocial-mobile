import SwiftUI

private struct LiveTopologyNodeAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 全局跨设备实时会话拓扑监控（对齐桌面端 `LiveTopologyCanvas.tsx` + `LiveNodeInspectorDrawer.tsx`）：
/// - 跨全部在线设备实时展示运行中 / 待确认 / 异常 / 最近活跃会话，按设备分组呈现
/// - 基于真实 Anchor 坐标绘制本机子智能体委派边（暖橙）与跨设备协作边（蓝）
/// - 点击任意节点打开实时详情抽屉：查看最新消息、直接追问或跳转完整会话
struct LiveTopologyMonitorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model

    let onOpenSession: (_ hostId: String, _ viaHostId: String?, _ sessionId: String) -> Void

    @State private var scope: LiveMonitorScope = .live
    @State private var deviceFilter: String = "all"
    @State private var agentFilter: String = "all"
    @State private var includeScheduled = true
    @State private var selectedNodeKey: String? = nil

    private var snapshot: LiveTopologySnapshot {
        model.liveTopologySnapshot(
            scope: scope,
            deviceFilter: deviceFilter == "all" ? nil : deviceFilter,
            agentFilter: agentFilter == "all" ? nil : agentFilter,
            includeScheduled: includeScheduled
        )
    }

    private var selectedNode: LiveTopologyNode? {
        guard let key = selectedNodeKey else { return nil }
        return snapshot.nodes.first { $0.key == key }
    }

    var body: some View {
        let snap = snapshot
        NavigationStack {
            VStack(spacing: 0) {
                topControls(snap)

                if snap.devices.isEmpty {
                    ContentUnavailableView(
                        "暂无活跃会话",
                        systemImage: "point.3.connected.trianglepath.dotted",
                        description: Text(scope == .live ? "当前没有运行中或待确认的会话，可切换到「最近」查看历史活跃拓扑。" : "已配对设备暂未产生对话记录。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if snap.fallbackToRecent {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink3)
                                    Text("当前无运行中会话，已自动展示最近活跃会话拓扑")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Theme.ink2)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                            }

                            VStack(spacing: 14) {
                                ForEach(snap.devices) { group in
                                    deviceGroupCard(group, edges: snap.edges)
                                }
                            }
                            .padding(.horizontal, 12)
                            .overlayPreferenceValue(LiveTopologyNodeAnchorKey.self) { anchors in
                                GeometryReader { proxy in
                                    topologyEdgesOverlay(proxy: proxy, anchors: anchors, edges: snap.edges, selectedKey: selectedNodeKey)
                                }
                                .allowsHitTesting(false)
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 10)
                        .padding(.bottom, 32)
                    }
                    .refreshable {
                        await model.refreshAll()
                    }
                }
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("全局实时拓扑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        Task { await model.refreshAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14.5, weight: .medium))
                    }
                    .accessibilityLabel("刷新实时拓扑")
                }
            }
            .sheet(isPresented: Binding(get: { selectedNode != nil }, set: { if !$0 { selectedNodeKey = nil } })) {
                if let node = selectedNode {
                    LiveNodeInspectorSheet(node: node) {
                        selectedNodeKey = nil
                        dismiss()
                        onOpenSession(node.hostId, node.viaHostId, node.sessionId)
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
        }
    }

    // MARK: - Top Controls & Filters

    private func topControls(_ snap: LiveTopologySnapshot) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("范围", selection: $scope) {
                    Text("实时 (\(snap.liveTotalBeforeFilters))").tag(LiveMonitorScope.live)
                    Text("最近").tag(LiveMonitorScope.recent)
                }
                .pickerStyle(.segmented)

                Toggle(isOn: $includeScheduled) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 13))
                }
                .toggleStyle(.button)
                .tint(includeScheduled ? Theme.inkFill : Theme.subtle)
                .accessibilityLabel("包含定时会话")
            }
            .padding(.horizontal, 16)

            // 关键状态统计条
            HStack(spacing: 12) {
                statPill(label: "运行中", value: snap.runningCount, tint: Theme.orange, spinning: snap.runningCount > 0)
                statPill(label: "待确认", value: snap.waitingCount, tint: Theme.attentionDot, spinning: false)
                statPill(label: "活跃设备", value: snap.activeDeviceCount, tint: Theme.link, spinning: false)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            // 设备与智能体筛选胶囊
            if snap.availableDevices.count > 1 || snap.availableAgents.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        if snap.availableDevices.count > 1 {
                            filterChip(title: "全部设备", active: deviceFilter == "all") { deviceFilter = "all" }
                            ForEach(snap.availableDevices) { d in
                                filterChip(title: "\(d.hostName) (\(d.count))", active: deviceFilter == d.hostId) {
                                    deviceFilter = deviceFilter == d.hostId ? "all" : d.hostId
                                }
                            }
                        }
                        if snap.availableAgents.count > 1 {
                            if snap.availableDevices.count > 1 {
                                Rectangle().fill(Theme.line).frame(width: 1, height: 16).padding(.horizontal, 2)
                            }
                            filterChip(title: "全部智能体", active: agentFilter == "all") { agentFilter = "all" }
                            ForEach(snap.availableAgents) { a in
                                filterChip(title: "\(a.agentLabel) (\(a.count))", active: agentFilter == a.agentId) {
                                    agentFilter = agentFilter == a.agentId ? "all" : a.agentId
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .padding(.vertical, 10)
        .background(Theme.desk)
    }

    private func statPill(label: String, value: Int, tint: Color, spinning: Bool) -> some View {
        HStack(spacing: 5) {
            if spinning {
                SquareSpinner(size: 14, tint: tint)
            } else {
                Circle().fill(value > 0 ? tint : Theme.faint).frame(width: 6, height: 6)
            }
            Text("\(value)")
                .font(.system(size: 12.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.ink)
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.lineSubtle, lineWidth: 0.5))
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(active ? Theme.inkFill : Theme.card, in: Capsule())
                .overlay(Capsule().stroke(active ? Color.clear : Theme.lineSubtle, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Device Group Card

    private func deviceGroupCard(_ group: LiveTopologyDeviceGroup, edges: [LiveTopologyEdge]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 中性灰设备容器头
            HStack(spacing: 8) {
                HostGlyph(platform: group.platform, size: 13)
                    .foregroundStyle(Theme.ink2)
                Text(group.hostName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(group.transportLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().stroke(Theme.lineSubtle, lineWidth: 0.5))
                if let ms = group.latencyMs, ms > 0 {
                    Text("\(ms)ms")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Theme.faint)
                }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    if group.waitingCount > 0 {
                        Text("\(group.waitingCount) 待确认")
                            .foregroundStyle(Theme.attentionText)
                    }
                    if group.runningCount > 0 {
                        Text("\(group.runningCount) 运行中")
                            .foregroundStyle(Theme.orange)
                    }
                    if group.waitingCount == 0 && group.runningCount == 0 {
                        Text("\(group.nodes.count) 会话")
                            .foregroundStyle(Theme.ink3)
                    }
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.subtle.opacity(0.75))

            Divider().overlay(Theme.lineSubtle)

            VStack(spacing: 8) {
                ForEach(group.nodes) { node in
                    let isChildInSameHost = node.parentKey != nil && group.nodes.contains(where: { $0.key == node.parentKey })
                    nodeCard(node, indented: isChildInSameHost)
                        .anchorPreference(key: LiveTopologyNodeAnchorKey.self, value: .bounds) { [node.key: $0] }
                }
            }
            .padding(10)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func nodeCard(_ node: LiveTopologyNode, indented: Bool) -> some View {
        let isSelected = selectedNodeKey == node.key
        return Button {
            Haptics.tap()
            selectedNodeKey = node.key
        } label: {
            HStack(alignment: .center, spacing: 10) {
                LogoOrbitLoader(
                    size: 30,
                    loading: node.status == .running,
                    tint: node.viaHostId != nil ? Theme.orbitRemote : Theme.orange
                ) {
                    AgentMark(agentId: node.agentId, size: 17)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(node.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        statusBadge(for: node)
                    }
                    HStack(spacing: 6) {
                        Text(node.roleLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(node.contextParent ? Theme.ink3 : Theme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Text(node.modelLabel)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                        if let project = node.projectName, !project.isEmpty {
                            Text("· \(project)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.faint)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        Text(Format.relative(node.updatedAt))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.faint)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .background(
                node.contextParent ? Theme.subtle.opacity(0.45) : Theme.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        isSelected ? Theme.orange : (node.status == .waiting ? Theme.attentionRing : Theme.lineSubtle),
                        lineWidth: isSelected ? 1.3 : 0.6
                    )
            )
            .padding(.leading, indented ? 18 : 0)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusBadge(for node: LiveTopologyNode) -> some View {
        switch node.status {
        case .waiting:
            HStack(spacing: 4) {
                Circle().fill(Theme.attentionDot).frame(width: 5.5, height: 5.5)
                Text(node.waitingCount > 1 ? "\(node.waitingCount) 待确认" : "待确认")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.attentionText)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Theme.attentionTint, in: Capsule())

        case .running:
            Text("运行中")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(node.viaHostId != nil ? Theme.orbitRemote : Theme.orange)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    (node.viaHostId != nil ? Theme.orbitRemote.opacity(0.12) : Theme.attentionTint),
                    in: Capsule()
                )

        case .error:
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9.5))
                Text("异常")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Theme.dangerTint, in: Capsule())

        case .done:
            Text("空闲")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.ink3)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Theme.subtle, in: Capsule())
        }
    }

    // MARK: - Real-Coordinate Edge Overlay

    @ViewBuilder
    private func topologyEdgesOverlay(
        proxy: GeometryProxy,
        anchors: [String: Anchor<CGRect>],
        edges: [LiveTopologyEdge],
        selectedKey: String?
    ) -> some View {
        let hasActiveEdge = edges.contains { $0.status == .running || $0.status == .waiting }
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !hasActiveEdge || reduceMotion)) { ctx in
            let dashPhase = CGFloat(ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.0) * 18.0)
            Canvas { g, _ in
                for edge in edges {
                    guard let fromAnchor = anchors[edge.fromKey], let toAnchor = anchors[edge.toKey] else { continue }
                    let r1 = proxy[fromAnchor]
                    let r2 = proxy[toAnchor]
                    let isHighlighted = selectedKey == nil || edge.fromKey == selectedKey || edge.toKey == selectedKey
                    let baseColor: Color = edge.status == .waiting ? Theme.attentionDot
                        : edge.status == .error ? Theme.danger
                        : edge.kind == .crossDevice ? Theme.link : Theme.orange
                    let color = baseColor.opacity(isHighlighted ? (edge.status == .done ? 0.55 : 0.88) : 0.16)
                    let active = edge.status == .running || edge.status == .waiting

                    var path = Path()
                    if edge.kind == .localDelegate {
                        // 设备内垂直左侧拐角连线
                        let start = CGPoint(x: r1.minX + 10, y: r1.maxY)
                        let end = CGPoint(x: r2.minX, y: r2.midY)
                        path.move(to: start)
                        path.addLine(to: CGPoint(x: start.x, y: end.y - 6))
                        path.addQuadCurve(to: CGPoint(x: start.x + 6, y: end.y), control: CGPoint(x: start.x, y: end.y))
                        path.addLine(to: end)
                    } else {
                        // 跨设备右侧总线绕行连线（避免穿越卡片文字）
                        let railX = max(r1.maxX, r2.maxX) + 8
                        let start = CGPoint(x: r1.maxX, y: r1.midY)
                        let end = CGPoint(x: r2.maxX, y: r2.midY)
                        path.move(to: start)
                        path.addCurve(
                            to: end,
                            control1: CGPoint(x: railX + 10, y: start.y),
                            control2: CGPoint(x: railX + 10, y: end.y)
                        )
                    }

                    let style: StrokeStyle = active
                        ? StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [5, 4], dashPhase: -dashPhase)
                        : StrokeStyle(lineWidth: 1.25, lineCap: .round)
                    g.stroke(path, with: .color(color), style: style)
                }
            }
        }
    }
}

// MARK: - Live Node Inspector Drawer

private struct LiveNodeInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    let node: LiveTopologyNode
    let onOpenFullSession: () -> Void

    @State private var draft = ""
    @State private var sending = false
    @State private var loadingDetail = false

    private var detail: SessionDetail? {
        model.sessionDetail(hostId: node.hostId, viaHostId: node.viaHostId, sessionId: node.sessionId)
    }

    private var recentEntries: [SessionEntry] {
        guard let entries = detail?.entries else { return [] }
        return Array(entries.suffix(6))
    }

    private var canFollowUp: Bool {
        model.targetInfo(hostId: node.hostId, viaHostId: node.viaHostId)?.canConfirmWrites == true && node.online
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            AgentMark(agentId: node.agentId, size: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(node.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                Text("\(node.hostName) · \(node.agentLabel) · \(node.modelLabel)")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.ink3)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))

                        if loadingDetail && recentEntries.isEmpty {
                            HStack(spacing: 8) {
                                SquareSpinner(size: 18)
                                Text("正在同步节点最新动态…").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                        } else if recentEntries.isEmpty {
                            if !node.session.line.isEmpty {
                                Text(node.session.line)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.ink2)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            } else {
                                Text("暂无可展示的最新消息。")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.vertical, 20)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(recentEntries) { entry in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(entryLabel(entry))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Theme.ink3)
                                        Text(entryBody(entry))
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(5)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                                }
                            }
                        }
                    }
                    .padding(16)
                }

                if canFollowUp {
                    Divider().overlay(Theme.lineSubtle)
                    HStack(spacing: 8) {
                        TextField("向该会话发送追问或补充指令…", text: $draft)
                            .font(.system(size: 14.5))
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                            .disabled(sending)

                        Button {
                            Task { await sendFollowUp() }
                        } label: {
                            Group {
                                if sending {
                                    SquareSpinner(size: 16)
                                } else {
                                    Image(systemName: "arrow.up")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(Theme.onInkFill)
                                }
                            }
                            .frame(width: 38, height: 38)
                            .background(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.faint : Theme.inkFill, in: Circle())
                        }
                        .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.desk)
                }
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("节点详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("打开完整对话") { onOpenFullSession() }
                        .fontWeight(.semibold)
                }
            }
            .task {
                loadingDetail = true
                await model.loadSession(hostId: node.hostId, viaHostId: node.viaHostId, sessionId: node.sessionId)
                loadingDetail = false
            }
        }
    }

    private func entryLabel(_ entry: SessionEntry) -> String {
        switch entry.kind {
        case .user: return "你"
        case .assistant: return node.agentLabel
        case .tool: return entry.title ?? "工具调用"
        case .permission: return "权限审批"
        case .error: return "错误"
        default: return "动态"
        }
    }

    private func entryBody(_ entry: SessionEntry) -> String {
        let raw = entry.text ?? entry.command ?? entry.title ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（无文本摘要）" : raw
    }

    private func sendFollowUp() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true
        defer { sending = false }
        do {
            _ = try await model.sendPromptResult(
                hostId: node.hostId,
                viaHostId: node.viaHostId,
                params: [
                    "expectedHostId": .string(node.hostId),
                    "sessionId": .string(node.sessionId),
                    "text": .string(text),
                ]
            )
            draft = ""
            model.showToast(icon: "paperplane.fill", text: "已发送到「\(node.title)」")
            await model.loadSession(hostId: node.hostId, viaHostId: node.viaHostId, sessionId: node.sessionId)
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }
}
