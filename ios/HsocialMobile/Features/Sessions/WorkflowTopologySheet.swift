import SwiftUI

/// 实时多智能体 & 跨设备工作流拓扑抽屉（与桌面端及 Android 端 1:1 对齐）：
/// - 轻量直连模式（单设备且 ≤ 4 节点）：省去设备外框，真实端口坐标 1:1 贝塞尔连线；
/// - 两级设备分组拓扑（多设备或 ≥ 5 节点）：窄屏采用左派发总线 + 右汇聚总线零穿越布局，宽屏横向按权重分列 1:1 贝塞尔连线；
/// - 设备容器内部真实执行总线：连续主干 + 活跃流段 + 圆角拐角分支精准接入端口圆点，折叠已完成按设备独立展开；
/// - 下半区：所选节点的实时运行态检查器（自动订阅子会话、查看最新输出、停止/进入完整会话与直接追问）。
struct WorkflowTopologySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let hostId: String
    let viaHostId: String?
    let session: SessionDetail
    let parentRunning: Bool
    var canDelegate: Bool = false
    var onDelegate: (() -> Void)? = nil
    var onOpenFullSession: (_ hostId: String, _ viaHostId: String?, _ sessionId: String) -> Void

    @State private var selectedNodeKey: String?
    @State private var viewMode: String = "graph" // "graph" | "list"
    @State private var statusFilter: String = "all"
    @State private var scopeFilter: String = "all"
    @State private var searchQuery: String = ""
    @State private var collapseDone: Bool = true
    @State private var expandedHostIds: Set<String> = []
    @State private var followUpDraft: String = ""
    @State private var sendingFollowUp: Bool = false
    @State private var inspectorLease: SessionSubscriptionLease?
    @State private var inspectorLoadedKey: String = ""

    private var graph: WorkflowGraphSnapshot {
        model.workflowGraph(hostId: hostId, viaHostId: viaHostId, session: session, parentRunning: parentRunning)
    }

    private var isLargeFanOut: Bool { graph.workers.count >= 5 }
    private var effectiveViewMode: String { isLargeFanOut ? viewMode : "graph" }

    private var effectiveSelectedKey: String? {
        WorkflowGraphBuilder.pickDefaultWorkflowNodeKey(graph.workers, currentKey: selectedNodeKey)
    }

    private var selectedNode: WorkflowNode? {
        guard let key = effectiveSelectedKey else { return graph.workers.first }
        return graph.workers.first { $0.key == key } ?? graph.workers.first
    }

    private var partition: WorkflowPartitionResult {
        WorkflowGraphBuilder.partitionWorkflowWorkers(
            graph.workers,
            statusFilter: isLargeFanOut ? statusFilter : "all",
            scopeFilter: isLargeFanOut ? scopeFilter : "all",
            query: isLargeFanOut ? searchQuery : "",
            collapseDone: false,
            selectedKey: effectiveSelectedKey
        )
    }

    private var filteredWorkers: [WorkflowNode] { partition.filtered }

    private var canUseCollapseControl: Bool {
        isLargeFanOut
            && effectiveViewMode == "graph"
            && statusFilter != "done"
            && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var effectiveCollapseDone: Bool {
        canUseCollapseControl && collapseDone
    }

    private var hostPartitions: [WorkflowHostGroupPartition] {
        WorkflowGraphBuilder.partitionHostGroupWorkers(
            filteredWorkers,
            collapseDone: effectiveCollapseDone,
            selectedKey: effectiveSelectedKey,
            expandedHostIds: expandedHostIds
        )
    }

    private var hostGroups: [WorkflowHostGroup] {
        hostPartitions.map(\.group)
    }

    private var useDirectTopology: Bool {
        WorkflowGraphBuilder.shouldUseDirectTopology(groups: hostGroups, workers: filteredWorkers)
    }

    private var totalFoldedCount: Int {
        hostPartitions.reduce(0) { $0 + $1.foldedDone.count }
    }

    private var hasCollapsibleDone: Bool {
        guard canUseCollapseControl else { return false }
        return WorkflowGraphBuilder.partitionHostGroupWorkers(
            filteredWorkers,
            collapseDone: true,
            selectedKey: effectiveSelectedKey,
            expandedHostIds: []
        ).contains { !$0.foldedDone.isEmpty }
    }

    private var selectedHostGroupId: String? {
        guard let key = effectiveSelectedKey else { return nil }
        return hostPartitions.first { p in
            p.group.workers.contains { $0.key == key }
        }?.group.id
    }

    private func resolveRoute(for node: WorkflowNode) -> (hostId: String, viaHostId: String?) {
        if node.hostId == hostId || node.hostId == "local" {
            return (hostId, viaHostId)
        }
        if let direct = model.targetInfo(hostId: node.hostId, viaHostId: nil) {
            return (direct.hostId, direct.viaHostId)
        }
        let hub = viaHostId ?? hostId
        if let via = model.targetInfo(hostId: node.hostId, viaHostId: hub) {
            return (via.hostId, via.viaHostId)
        }
        return (node.hostId, viaHostId)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { screenGeo in
                let canvasCardWidth = max(280, screenGeo.size.width - 32)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summaryBar

                        if isLargeFanOut {
                            largeFanOutControls
                        }

                        if graph.workers.isEmpty {
                            emptyTopologyCard
                        } else if filteredWorkers.isEmpty {
                            emptyFilterCard
                        } else if effectiveViewMode == "list" {
                            compactListSection
                        } else {
                            WorkflowTopologyCanvasSection(
                                graph: graph,
                                hostPartitions: hostPartitions,
                                useDirectTopology: useDirectTopology,
                                canvasWidth: canvasCardWidth,
                                selectedNodeKey: effectiveSelectedKey,
                                selectedHostGroupId: selectedHostGroupId,
                                effectiveCollapseDone: effectiveCollapseDone,
                                expandedHostIds: expandedHostIds,
                                onSelectNode: { key in
                                    Haptics.select()
                                    selectedNodeKey = key
                                },
                                onExpandHost: { groupId in
                                    Haptics.select()
                                    withAnimation(.snappy(duration: 0.22)) {
                                        _ = expandedHostIds.insert(groupId)
                                    }
                                },
                                onCollapseHost: { groupId in
                                    Haptics.select()
                                    withAnimation(.snappy(duration: 0.22)) {
                                        _ = expandedHostIds.remove(groupId)
                                    }
                                }
                            )
                        }

                        if let node = selectedNode {
                            nodeInspectorSection(node)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
                .background(Theme.desk.ignoresSafeArea())
            }
            .navigationTitle("实时工作流拓扑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if canDelegate, let onDelegate {
                        Button {
                            Haptics.tap()
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onDelegate() }
                        } label: {
                            Label("委派", systemImage: "plus")
                                .font(.system(size: 14, weight: .semibold))
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            if selectedNodeKey == nil {
                selectedNodeKey = WorkflowGraphBuilder.pickDefaultWorkflowNodeKey(graph.workers, currentKey: nil)
            }
        }
        .task(id: selectedNode?.key ?? "") {
            await syncInspectorSubscription(for: selectedNode)
        }
        .onDisappear {
            if let lease = inspectorLease {
                inspectorLease = nil
                model.releaseSessionSubscription(lease)
            }
        }
    }

    // MARK: - Summary Header

    private var summaryBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(graph.waitingCount > 0 ? Theme.attentionDot : graph.runningCount > 0 ? Theme.link : Theme.ink2)
                Text(summaryText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))

            if graph.hasMultiDevice {
                StatusChip(text: "跨设备协同", tone: .neutral, icon: "laptopcomputer.and.iphone")
            }

            Spacer(minLength: 4)

            if isLargeFanOut {
                HStack(spacing: 2) {
                    modeButton(id: "graph", title: "拓扑", icon: "point.3.connected.trianglepath.dotted")
                    modeButton(id: "list", title: "列表", icon: "list.bullet")
                }
                .padding(2)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
        }
    }

    private var summaryText: String {
        if graph.waitingCount > 0 {
            return "\(graph.waitingCount) 待确认 · \(graph.workers.count) 节点"
        }
        if graph.runningCount > 0 {
            return "\(graph.runningCount)/\(graph.workers.count) 运行中"
        }
        return "\(graph.workers.count) 个协作节点"
    }

    private func modeButton(id: String, title: String, icon: String) -> some View {
        let active = effectiveViewMode == id
        return Button {
            Haptics.select()
            viewMode = id
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(active ? Theme.ink : Theme.ink3)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(active ? Theme.card : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Large Fan-out Filters (5+ nodes)

    private var largeFanOutControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                    TextField("搜索角色、设备、智能体或标题", text: $searchQuery)
                        .font(.system(size: 14))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))

                if hasCollapsibleDone {
                    Button {
                        Haptics.select()
                        withAnimation(.snappy(duration: 0.22)) {
                            if totalFoldedCount > 0 {
                                collapseDone = false
                                expandedHostIds.removeAll()
                            } else {
                                collapseDone = true
                                expandedHostIds.removeAll()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: totalFoldedCount > 0 ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                                .font(.system(size: 11, weight: .semibold))
                            Text(totalFoldedCount > 0 ? "全部展开" : "折叠已完成")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterChip(active: statusFilter == "all", title: "全部 \(graph.workers.count)") { statusFilter = "all" }
                    ForEach([
                        ("waiting", "待确认"),
                        ("running", "运行中"),
                        ("error", "异常"),
                        ("queued", "排队中"),
                        ("done", "已完成"),
                        ("offline", "离线"),
                    ], id: \.0) { id, label in
                        let c = partition.counts[id] ?? 0
                        if c > 0 {
                            filterChip(active: statusFilter == id, title: "\(label) \(c)") {
                                statusFilter = statusFilter == id ? "all" : id
                            }
                        }
                    }
                    if partition.localCount > 0 && partition.deviceCount > 0 {
                        Divider().frame(height: 16).padding(.horizontal, 2)
                        filterChip(active: scopeFilter == "local", title: "本机 \(partition.localCount)") {
                            scopeFilter = scopeFilter == "local" ? "all" : "local"
                        }
                        filterChip(active: scopeFilter == "device", title: "跨设备 \(partition.deviceCount)") {
                            scopeFilter = scopeFilter == "device" ? "all" : "device"
                        }
                    }
                }
            }
        }
    }

    private func filterChip(active: Bool, title: String, action: @escaping () -> Void) -> some View {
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
                .overlay(Capsule().stroke(active ? Color.clear : Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Empty States

    private var emptyTopologyCard: some View {
        VStack(spacing: 12) {
            IconTile(systemName: "arrow.triangle.branch", color: Theme.ink2, size: 46)
            Text("当前对话还没有并发协作节点")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("点击左上角「委派」可并行派生多个子智能体，不打断主对话线程。")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
            if canDelegate, let onDelegate {
                Button("委派子智能体") {
                    Haptics.tap()
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { onDelegate() }
                }
                .buttonStyle(PillButtonStyle(solid: true))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 18)
        .surfaceCard(radius: 18, padding: 0)
    }

    private var emptyFilterCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.ink3)
            Text("没有符合当前筛选条件的协作节点")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Button("重置筛选") {
                Haptics.select()
                statusFilter = "all"
                scopeFilter = "all"
                searchQuery = ""
            }
            .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 16)
        .surfaceCard(radius: 16, padding: 0)
    }

    // MARK: - Compact List Mode (5+ nodes)

    private var compactListSection: some View {
        CardSection(title: "协作节点 (\(partition.filtered.count))") {
            if partition.filtered.isEmpty {
                EmptyRow(icon: "magnifyingglass", text: "没有符合筛选条件的节点")
            }
            ForEach(Array(partition.filtered.enumerated()), id: \.element.id) { idx, node in
                if idx > 0 { RowDivider(inset: 52) }
                let selected = node.key == selectedNode?.key
                Button {
                    Haptics.select()
                    selectedNodeKey = node.key
                } label: {
                    HStack(spacing: 10) {
                        AgentMark(agentId: node.agentId, size: 18)
                            .frame(width: 30, height: 30)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(node.role?.isEmpty == false ? node.role! : node.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Text([node.hostName, node.agentLabel, node.modelLabel, node.transportLabel].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.ink3)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        WorkflowStatusBadgeView(status: node.visualStatus, scope: node.scope, startedAt: node.startedAt)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(selected ? Theme.primaryFill : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Selected Node Inspector

    @ViewBuilder
    private func nodeInspectorSection(_ node: WorkflowNode) -> some View {
        let route = resolveRoute(for: node)
        let workerDetail: SessionDetail? = node.sessionId.flatMap {
            model.sessionDetail(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: $0)
        }
        let workerDigest: SessionDigest? = node.sessionId.flatMap {
            model.sessionDigest(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: $0)
        }
        let recentEntries = Array((workerDetail?.entries ?? []).suffix(6))

        CardSection(title: "节点详情") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    AgentMark(agentId: node.agentId, size: 22)
                        .frame(width: 38, height: 38)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(node.role?.isEmpty == false ? node.role! : node.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            if node.native {
                                StatusChip(text: "内置子代理")
                            }
                            Spacer(minLength: 4)
                            WorkflowStatusBadgeView(status: node.visualStatus, scope: node.scope, startedAt: node.startedAt)
                        }
                        Text([node.hostName, node.transportLabel, node.agentLabel, node.modelLabel].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(2)
                    }
                }

                HStack(spacing: 8) {
                    if let sid = node.sessionId, !node.native {
                        Button {
                            Haptics.tap()
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                                onOpenFullSession(route.hostId, route.viaHostId, sid)
                            }
                        } label: {
                            Label("进入完整会话", systemImage: "arrow.up.right.square")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(QuietButtonStyle(height: 32, radius: 9))
                    }

                    if node.canStop, node.visualStatus == .running, let sid = node.sessionId {
                        Button {
                            Haptics.impact()
                            Task { await model.cancel(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid) }
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.danger)
                        }
                        .buttonStyle(QuietButtonStyle(height: 32, radius: 9))
                    }

                    Spacer()
                }

                Divider().overlay(Theme.lineSubtle)

                if node.native {
                    Text(node.readOnlyReason ?? "由代理内置子代理执行（仅观测状态）。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink3)
                } else if recentEntries.isEmpty {
                    if let preview = workerDigest?.line, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(5)
                    } else if node.sessionId == nil {
                        HStack(spacing: 8) {
                            SquareSpinner(size: 13, tint: Theme.ink3)
                            Text("正在建立子会话…").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                        }
                    } else {
                        HStack(spacing: 8) {
                            SquareSpinner(size: 13, tint: Theme.ink3)
                            Text("正在同步节点实时日志…").font(.system(size: 13)).foregroundStyle(Theme.ink3)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(recentEntries) { entry in
                            inspectorEntryRow(entry)
                        }
                    }
                }

                if node.canFollowUp, let sid = node.sessionId {
                    Divider().overlay(Theme.lineSubtle)
                    HStack(spacing: 8) {
                        TextField("直接向该节点追问或补充指令…", text: $followUpDraft)
                            .font(.system(size: 14))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .disabled(sendingFollowUp)
                        Button {
                            Task { await sendFollowUp(node: node, route: route, sessionId: sid) }
                        } label: {
                            if sendingFollowUp {
                                SquareSpinner(size: 13, tint: Theme.onInkFill)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(Theme.onInkFill)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.faint : Theme.inkFill, in: Circle())
                        .disabled(followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sendingFollowUp)
                    }
                } else if let reason = node.readOnlyReason, !node.native {
                    HStack(spacing: 6) {
                        Image(systemName: "lock").font(.system(size: 11.5)).foregroundStyle(Theme.ink3)
                        Text(reason).font(.system(size: 12.5)).foregroundStyle(Theme.ink3)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func inspectorEntryRow(_ entry: SessionEntry) -> some View {
        switch entry.kind {
        case .user:
            HStack(alignment: .top, spacing: 6) {
                Text("指令").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 5).padding(.vertical, 2).background(Theme.subtle, in: RoundedRectangle(cornerRadius: 4))
                Text(entry.text ?? "").font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(3)
            }
        case .assistant:
            Text(entry.text ?? "")
                .font(.system(size: 13))
                .foregroundStyle(Theme.prose)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Theme.subtle.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .tool:
            HStack(spacing: 6) {
                Image(systemName: entry.status == "running" ? "gearshape.2" : (entry.status == "error" ? "exclamationmark.triangle" : "checkmark.circle"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(entry.status == "error" ? Theme.danger : entry.status == "running" ? Theme.link : Theme.ok)
                Text(entry.title ?? entry.command ?? "执行工具")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
        case .permission:
            HStack(spacing: 6) {
                Circle().fill(Theme.attentionDot).frame(width: 6, height: 6)
                Text("待审批：\(entry.title ?? entry.command ?? "高危操作")")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Theme.attentionText)
                    .lineLimit(2)
            }
        case .error:
            Text(entry.text ?? "执行出错")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.danger)
                .lineLimit(3)
        default:
            EmptyView()
        }
    }

    private func syncInspectorSubscription(for node: WorkflowNode?) async {
        if let old = inspectorLease {
            inspectorLease = nil
            model.releaseSessionSubscription(old)
        }
        guard let node, !node.native, let sid = node.sessionId, !sid.isEmpty, node.online else { return }
        let route = resolveRoute(for: node)
        inspectorLease = model.acquireSessionSubscription(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid)
        let loadKey = "\(route.hostId)|\(sid)"
        if inspectorLoadedKey != loadKey {
            inspectorLoadedKey = loadKey
            await model.loadSession(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sid)
        }
    }

    private func sendFollowUp(node: WorkflowNode, route: (hostId: String, viaHostId: String?), sessionId: String) async {
        let text = followUpDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sendingFollowUp else { return }
        sendingFollowUp = true
        defer { sendingFollowUp = false }
        do {
            let params: [String: JSONValue] = [
                "expectedHostId": .string(route.hostId),
                "sessionId": .string(sessionId),
                "text": .string(text),
                "clientRequestId": .string(ManageClient.newClientRequestId()),
            ]
            _ = try await model.sendPrompt(hostId: route.hostId, viaHostId: route.viaHostId, params: params)
            followUpDraft = ""
            Haptics.success()
            model.showToast(icon: "paperplane.fill", text: "已向「\(node.role ?? node.title)」发送追问")
            await model.loadSession(hostId: route.hostId, viaHostId: route.viaHostId, sessionId: sessionId)
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}

// MARK: - Anchor Keys & Edge Visual Style

private struct OuterTopologyAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct HostBusAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct WorkflowEdgeStyle {
    let color: Color
    let dash: [CGFloat]
    let animatedFlow: Bool
    let breathing: Bool

    static let waitingAmber = Color(light: 0xD97706, dark: 0xF59E0B)
    static let pendingNeutral = Color(light: 0x8E8E93, lightAlpha: 0.65, dark: 0x8E8E93, darkAlpha: 0.58)
    static let highlightedPending = Color(light: 0x5C5C60, lightAlpha: 0.85, dark: 0xAEAEB2, darkAlpha: 0.88)

    static func dispatch(status: WorkflowVisualStatus, scope: String) -> WorkflowEdgeStyle {
        switch status {
        case .running:
            return WorkflowEdgeStyle(
                color: scope == "local" ? Theme.orange : Theme.link,
                dash: [5, 4],
                animatedFlow: true,
                breathing: false
            )
        case .waiting:
            return WorkflowEdgeStyle(
                color: waitingAmber,
                dash: [4, 4],
                animatedFlow: false,
                breathing: true
            )
        case .done:
            return WorkflowEdgeStyle(
                color: Theme.ok,
                dash: [],
                animatedFlow: false,
                breathing: false
            )
        case .error:
            return WorkflowEdgeStyle(
                color: Theme.danger.opacity(0.82),
                dash: [],
                animatedFlow: false,
                breathing: false
            )
        case .queued, .offline:
            return WorkflowEdgeStyle(
                color: pendingNeutral,
                dash: [3.5, 3.5],
                animatedFlow: false,
                breathing: false
            )
        }
    }

    static func convergence(converged: Bool, highlighted: Bool = false) -> WorkflowEdgeStyle {
        if converged {
            return WorkflowEdgeStyle(
                color: Theme.ok,
                dash: [],
                animatedFlow: false,
                breathing: false
            )
        }
        return WorkflowEdgeStyle(
            color: highlighted ? highlightedPending : pendingNeutral,
            dash: [4, 4],
            animatedFlow: false,
            breathing: false
        )
    }

    func stroke(in ctx: inout GraphicsContext, path: Path, lineWidth: CGFloat, opacity: Double, dashPhase: CGFloat, waitingPulse: Double) {
        let effectiveAlpha = breathing ? opacity * waitingPulse : opacity
        let strokeStyle = StrokeStyle(
            lineWidth: lineWidth,
            lineCap: .round,
            lineJoin: .round,
            dash: dash,
            dashPhase: animatedFlow ? dashPhase : 0
        )
        ctx.stroke(path, with: .color(color.opacity(effectiveAlpha)), style: strokeStyle)
    }
}

private enum WorkflowGeometry {
    static let portDiameter: CGFloat = 6.5
    static let busCornerRadius: CGFloat = 7.5

    static func verticalBezier(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        let dy = abs(end.y - start.y)
        let pull = max(14, dy * 0.52)
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: start.y + (end.y >= start.y ? pull : -pull)),
            control2: CGPoint(x: end.x, y: end.y - (end.y >= start.y ? pull : -pull))
        )
        return path
    }

    /// 从垂直总线 (trunkX, portY - r) 以圆角拐入水平分支直到 (portX, portY)
    static func busBranchPath(trunkX: CGFloat, portX: CGFloat, portY: CGFloat, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let dx = portX - trunkX
        let r = min(radius, abs(dx), max(0, portY))
        guard r > 0.5 else {
            path.move(to: CGPoint(x: trunkX, y: portY))
            path.addLine(to: CGPoint(x: portX, y: portY))
            return path
        }
        let dir: CGFloat = dx >= 0 ? 1 : -1
        path.move(to: CGPoint(x: trunkX, y: portY - r))
        path.addQuadCurve(
            to: CGPoint(x: trunkX + dir * r, y: portY),
            control: CGPoint(x: trunkX, y: portY)
        )
        path.addLine(to: CGPoint(x: portX, y: portY))
        return path
    }

    /// 从水平端口 (portX, portY) 拐弯向下汇入垂直右侧总线 (busX, portY + r)
    static func convergeStubPath(portX: CGFloat, portY: CGFloat, busX: CGFloat, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let dx = busX - portX
        let r = min(radius, abs(dx))
        path.move(to: CGPoint(x: portX, y: portY))
        guard r > 0.5 else {
            path.addLine(to: CGPoint(x: busX, y: portY))
            return path
        }
        let dir: CGFloat = dx >= 0 ? 1 : -1
        path.addLine(to: CGPoint(x: busX - dir * r, y: portY))
        path.addQuadCurve(
            to: CGPoint(x: busX, y: portY + r),
            control: CGPoint(x: busX, y: portY)
        )
        return path
    }

    /// 窄屏左侧派发路径：主控底部 → 顶部横道 → 左总线 → 目标设备头左侧入端口
    static func leftDispatchPath(rootBottom: CGPoint, topChannelY: CGFloat, leftBusX: CGFloat, targetPort: CGPoint, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let rTop = min(radius, abs(topChannelY - rootBottom.y), abs(rootBottom.x - leftBusX) * 0.5)
        let rBus = min(radius, abs(rootBottom.x - leftBusX) * 0.5, max(0, targetPort.y - topChannelY) * 0.5)
        let rEnd = min(radius, abs(targetPort.x - leftBusX), max(0, targetPort.y - topChannelY) * 0.5)

        path.move(to: rootBottom)
        path.addLine(to: CGPoint(x: rootBottom.x, y: topChannelY - rTop))
        if rTop > 0.5 {
            path.addQuadCurve(to: CGPoint(x: rootBottom.x - rTop, y: topChannelY), control: CGPoint(x: rootBottom.x, y: topChannelY))
        }
        path.addLine(to: CGPoint(x: leftBusX + rBus, y: topChannelY))
        if rBus > 0.5 {
            path.addQuadCurve(to: CGPoint(x: leftBusX, y: topChannelY + rBus), control: CGPoint(x: leftBusX, y: topChannelY))
        }
        path.addLine(to: CGPoint(x: leftBusX, y: targetPort.y - rEnd))
        if rEnd > 0.5 {
            path.addQuadCurve(to: CGPoint(x: leftBusX + rEnd, y: targetPort.y), control: CGPoint(x: leftBusX, y: targetPort.y))
        }
        path.addLine(to: targetPort)
        return path
    }

    /// 窄屏左侧派发主干顶部拐入段：主控底部 → 顶部横道 → (leftBusX, firstY - r)
    static func leftDispatchFeedPath(rootBottom: CGPoint, topChannelY: CGFloat, leftBusX: CGFloat, endY: CGFloat, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let rTop = min(radius, abs(topChannelY - rootBottom.y), abs(rootBottom.x - leftBusX) * 0.5)
        let rBus = min(radius, abs(rootBottom.x - leftBusX) * 0.5, max(0, endY - topChannelY))
        path.move(to: rootBottom)
        path.addLine(to: CGPoint(x: rootBottom.x, y: topChannelY - rTop))
        if rTop > 0.5 {
            path.addQuadCurve(to: CGPoint(x: rootBottom.x - rTop, y: topChannelY), control: CGPoint(x: rootBottom.x, y: topChannelY))
        }
        path.addLine(to: CGPoint(x: leftBusX + rBus, y: topChannelY))
        if rBus > 0.5 {
            path.addQuadCurve(to: CGPoint(x: leftBusX, y: topChannelY + rBus), control: CGPoint(x: leftBusX, y: topChannelY))
        }
        if endY > topChannelY + rBus {
            path.addLine(to: CGPoint(x: leftBusX, y: endY))
        }
        return path
    }

    /// 窄屏右侧汇聚尾部拐入段：(rightBusX, startY) → 底部横道 → 汇聚顶部端口
    static func rightConvergeTailPath(rightBusX: CGFloat, startY: CGFloat, bottomChannelY: CGFloat, joinTop: CGPoint, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let rBus = min(radius, max(0, bottomChannelY - startY), abs(rightBusX - joinTop.x) * 0.5)
        let rJoin = min(radius, abs(rightBusX - joinTop.x) * 0.5, abs(joinTop.y - bottomChannelY))
        path.move(to: CGPoint(x: rightBusX, y: startY))
        path.addLine(to: CGPoint(x: rightBusX, y: bottomChannelY - rBus))
        if rBus > 0.5 {
            path.addQuadCurve(to: CGPoint(x: rightBusX - rBus, y: bottomChannelY), control: CGPoint(x: rightBusX, y: bottomChannelY))
        }
        path.addLine(to: CGPoint(x: joinTop.x + rJoin, y: bottomChannelY))
        if rJoin > 0.5 {
            path.addQuadCurve(to: CGPoint(x: joinTop.x, y: bottomChannelY + rJoin), control: CGPoint(x: joinTop.x, y: bottomChannelY))
        }
        path.addLine(to: joinTop)
        return path
    }

    /// 窄屏右侧完整汇聚路径：设备头右侧出端口 → 右总线 → 底部横道 → 汇聚顶部端口
    static func rightConvergeFullPath(sourcePort: CGPoint, rightBusX: CGFloat, bottomChannelY: CGFloat, joinTop: CGPoint, radius: CGFloat = busCornerRadius) -> Path {
        var path = Path()
        let rStart = min(radius, abs(rightBusX - sourcePort.x), max(0, bottomChannelY - sourcePort.y) * 0.5)
        let rBus = min(radius, max(0, bottomChannelY - sourcePort.y) * 0.5, abs(rightBusX - joinTop.x) * 0.5)
        let rJoin = min(radius, abs(rightBusX - joinTop.x) * 0.5, abs(joinTop.y - bottomChannelY))

        path.move(to: sourcePort)
        path.addLine(to: CGPoint(x: rightBusX - rStart, y: sourcePort.y))
        if rStart > 0.5 {
            path.addQuadCurve(to: CGPoint(x: rightBusX, y: sourcePort.y + rStart), control: CGPoint(x: rightBusX, y: sourcePort.y))
        }
        path.addLine(to: CGPoint(x: rightBusX, y: bottomChannelY - rBus))
        if rBus > 0.5 {
            path.addQuadCurve(to: CGPoint(x: rightBusX - rBus, y: bottomChannelY), control: CGPoint(x: rightBusX, y: bottomChannelY))
        }
        path.addLine(to: CGPoint(x: joinTop.x + rJoin, y: bottomChannelY))
        if rJoin > 0.5 {
            path.addQuadCurve(to: CGPoint(x: joinTop.x, y: bottomChannelY + rJoin), control: CGPoint(x: joinTop.x, y: bottomChannelY))
        }
        path.addLine(to: joinTop)
        return path
    }

    static func drawPortDot(in ctx: inout GraphicsContext, at point: CGPoint, color: Color, emphasized: Bool = false) {
        let d: CGFloat = emphasized ? 7.0 : portDiameter
        let rect = CGRect(x: point.x - d * 0.5, y: point.y - d * 0.5, width: d, height: d)
        let circle = Path(ellipseIn: rect)
        ctx.fill(circle, with: .color(Theme.card))
        ctx.stroke(circle, with: .color(color), lineWidth: emphasized ? 1.7 : 1.3)
    }

    static func hostSymbolName(platform: String?, headless: Bool?) -> String {
        let key = (platform ?? "").lowercased()
        if headless == true || key == "linux" { return "server.rack" }
        if key == "win32" || key == "windows" { return "pc" }
        if key == "darwin" || key == "macos" || key == "mac" { return "laptopcomputer" }
        return "desktopcomputer"
    }

    static func highestUrgencyGroup(in groups: [WorkflowHostGroup]) -> WorkflowHostGroup? {
        let ranks: [WorkflowVisualStatus: Int] = [.waiting: 0, .running: 1, .error: 2, .queued: 3, .done: 4, .offline: 5]
        return groups.min { lhs, rhs in
            (ranks[lhs.aggregateStatus] ?? 9) < (ranks[rhs.aggregateStatus] ?? 9)
        }
    }

    static func computeHostColumnWidths(partitions: [WorkflowHostGroupPartition], availableWidth: CGFloat, spacing: CGFloat) -> (widths: [CGFloat], totalWidth: CGFloat, needsScroll: Bool) {
        guard !partitions.isEmpty else { return ([], availableWidth, false) }
        if partitions.count == 1 {
            let w = min(availableWidth, 680)
            return ([w], availableWidth, false)
        }
        let minColW: CGFloat = 216
        let totalSpacing = spacing * CGFloat(partitions.count - 1)
        let weights = partitions.map { p in
            CGFloat(max(1, min(4, p.visible.count + (p.foldedDone.isEmpty ? 0 : 1))))
        }
        let weightSum = max(1, weights.reduce(0, +))
        let usable = availableWidth - totalSpacing

        if usable >= minColW * CGFloat(partitions.count) {
            let surplus = usable - minColW * CGFloat(partitions.count)
            let widths = weights.map { w in minColW + surplus * (w / weightSum) }
            return (widths, availableWidth, false)
        } else {
            let widths = weights.map { w in minColW + (w - 1) * 28 }
            let sum = widths.reduce(0, +) + totalSpacing
            return (widths, max(availableWidth, sum), sum > availableWidth + 1)
        }
    }
}

// MARK: - Two-Level Topology Canvas Section

private struct WorkflowTopologyCanvasSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let graph: WorkflowGraphSnapshot
    let hostPartitions: [WorkflowHostGroupPartition]
    let useDirectTopology: Bool
    let canvasWidth: CGFloat
    let selectedNodeKey: String?
    let selectedHostGroupId: String?
    let effectiveCollapseDone: Bool
    let expandedHostIds: Set<String>
    let onSelectNode: (String) -> Void
    let onExpandHost: (String) -> Void
    let onCollapseHost: (String) -> Void

    private var isWideLayout: Bool { canvasWidth >= 640 }
    private var stageInnerWidth: CGFloat { max(256, canvasWidth - 24) }

    private var hasAnimatedOuterEdges: Bool {
        if useDirectTopology {
            return (hostPartitions.first?.visible ?? []).contains {
                $0.visualStatus == .running || $0.visualStatus == .waiting
            }
        }
        return hostPartitions.contains {
            $0.group.aggregateStatus == .running || $0.group.aggregateStatus == .waiting
        }
    }

    private var allGroupsConverged: Bool {
        !hostPartitions.isEmpty && hostPartitions.allSatisfy(\.group.converged)
    }

    var body: some View {
        Group {
            if useDirectTopology {
                directTopologyView
            } else if isWideLayout {
                wideGroupedTopologyView
            } else {
                narrowGroupedTopologyView
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            ZStack {
                Theme.subtle.opacity(0.45)
                DotGridPattern().opacity(0.28)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.6))
    }

    // MARK: Mode 1 — Direct Mode (1 host, <= 4 workers)

    private var directTopologyView: some View {
        let workers = hostPartitions.first?.visible ?? []
        let spacing: CGFloat = 10
        let minCardW: CGFloat = workers.count <= 2 ? 120 : 146
        let requiredW = CGFloat(workers.count) * minCardW + CGFloat(max(0, workers.count - 1)) * spacing
        let contentW = max(stageInnerWidth, requiredW)
        let needsHScroll = contentW > stageInnerWidth + 1

        let stage = VStack(spacing: 0) {
            WorkflowRootCard(root: graph.root)
                .frame(maxWidth: min(320, stageInnerWidth))
                .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["root": $0] }

            Spacer().frame(height: 30)

            if workers.count == 1, let only = workers.first {
                WorkflowWorkerCard(
                    node: only,
                    selected: only.key == selectedNodeKey,
                    insideHostGroup: false,
                    onSelect: { onSelectNode(only.key) }
                )
                .frame(maxWidth: min(260, stageInnerWidth))
                .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["node:\(only.key)": $0] }
            } else {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(workers) { node in
                        WorkflowWorkerCard(
                            node: node,
                            selected: node.key == selectedNodeKey,
                            insideHostGroup: false,
                            onSelect: { onSelectNode(node.key) }
                        )
                        .frame(maxWidth: .infinity)
                        .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["node:\(node.key)": $0] }
                    }
                }
            }

            if let join = graph.join {
                Spacer().frame(height: 30)
                WorkflowJoinCard(join: join, allConverged: allGroupsConverged)
                    .frame(maxWidth: min(340, stageInnerWidth))
                    .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["join": $0] }
            }
        }
        .frame(width: contentW)
        .backgroundPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                directConnectorLayer(workers: workers, anchors: anchors, proxy: proxy)
            }
        }
        .overlayPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                directPortDotLayer(workers: workers, anchors: anchors, proxy: proxy)
            }
            .allowsHitTesting(false)
        }

        return Group {
            if needsHScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    stage
                }
                .defaultScrollAnchor(.center)
            } else {
                stage
            }
        }
    }

    @ViewBuilder
    private func directConnectorLayer(workers: [WorkflowNode], anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        if hasAnimatedOuterEdges && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let dashPhase = -CGFloat((t * 18.0).truncatingRemainder(dividingBy: 9.0))
                let pulse = 0.52 + 0.48 * (0.5 - 0.5 * cos(t * 2.0 * .pi / 1.8))
                directConnectorCanvas(workers: workers, anchors: anchors, proxy: proxy, dashPhase: dashPhase, waitingPulse: pulse)
            }
        } else {
            directConnectorCanvas(workers: workers, anchors: anchors, proxy: proxy, dashPhase: 0, waitingPulse: 1.0)
        }
    }

    private func directConnectorCanvas(workers: [WorkflowNode], anchors: [String: Anchor<CGRect>], proxy: GeometryProxy, dashPhase: CGFloat, waitingPulse: Double) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let hasVisibleSelection = workers.contains { $0.key == selectedNodeKey }

        return Canvas { ctx, _ in
            guard let rootRect else { return }
            let rootBottom = CGPoint(x: rootRect.midX, y: rootRect.maxY)
            let joinTop = joinRect.map { CGPoint(x: $0.midX, y: $0.minY) }

            let ordered = workers.sorted { lhs, rhs in
                (lhs.key == selectedNodeKey ? 1 : 0) < (rhs.key == selectedNodeKey ? 1 : 0)
            }

            for node in ordered {
                guard let anchor = anchors["node:\(node.key)"] else { continue }
                let rect = proxy[anchor]
                let isSelected = node.key == selectedNodeKey
                let opacity = hasVisibleSelection ? (isSelected ? 1.0 : 0.42) : 0.92
                let width: CGFloat = isSelected ? 2.1 : 1.45

                let topPath = WorkflowGeometry.verticalBezier(from: rootBottom, to: CGPoint(x: rect.midX, y: rect.minY))
                WorkflowEdgeStyle.dispatch(status: node.visualStatus, scope: node.scope)
                    .stroke(in: &ctx, path: topPath, lineWidth: width, opacity: opacity, dashPhase: dashPhase, waitingPulse: waitingPulse)

                if let joinTop {
                    let bottomPath = WorkflowGeometry.verticalBezier(from: CGPoint(x: rect.midX, y: rect.maxY), to: joinTop)
                    WorkflowEdgeStyle.convergence(converged: node.visualStatus == .done, highlighted: isSelected)
                        .stroke(in: &ctx, path: bottomPath, lineWidth: width, opacity: opacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                }
            }
        }
    }

    private func directPortDotLayer(workers: [WorkflowNode], anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let selectedWorker = workers.first { $0.key == selectedNodeKey }

        return Canvas { ctx, _ in
            if let rootRect {
                let lead = selectedWorker ?? workers.first
                let color = lead.map { WorkflowEdgeStyle.dispatch(status: $0.visualStatus, scope: $0.scope).color } ?? Theme.lineControl
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rootRect.midX, y: rootRect.maxY), color: color, emphasized: selectedWorker != nil)
            }

            for node in workers {
                guard let anchor = anchors["node:\(node.key)"] else { continue }
                let rect = proxy[anchor]
                let isSelected = node.key == selectedNodeKey
                let dispatchColor = WorkflowEdgeStyle.dispatch(status: node.visualStatus, scope: node.scope).color
                let convergeColor = WorkflowEdgeStyle.convergence(converged: node.visualStatus == .done, highlighted: isSelected).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.midX, y: rect.minY), color: dispatchColor, emphasized: isSelected)
                if joinRect != nil {
                    WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.midX, y: rect.maxY), color: convergeColor, emphasized: isSelected)
                }
            }

            if let joinRect {
                let joinColor = WorkflowEdgeStyle.convergence(converged: allGroupsConverged, highlighted: selectedWorker != nil).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: joinRect.midX, y: joinRect.minY), color: joinColor, emphasized: selectedWorker != nil)
            }
        }
    }

    // MARK: Mode 2 — Grouped Portrait Mode (< 640pt: Left Dispatch Bus + Right Converge Bus)

    private var narrowGroupedTopologyView: some View {
        let gutter: CGFloat = 20
        let hostContainerWidth = max(216, stageInnerWidth - gutter * 2)

        return VStack(spacing: 0) {
            WorkflowRootCard(root: graph.root)
                .padding(.horizontal, gutter)
                .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["root": $0] }

            Spacer().frame(height: 24)

            VStack(spacing: 14) {
                ForEach(hostPartitions) { partition in
                    WorkflowHostGroupCard(
                        partition: partition,
                        containerWidth: hostContainerWidth,
                        selectedNodeKey: selectedNodeKey,
                        isSelectedHost: partition.group.id == selectedHostGroupId,
                        effectiveCollapseDone: effectiveCollapseDone,
                        isExpanded: expandedHostIds.contains(partition.group.id),
                        onSelectNode: onSelectNode,
                        onExpandHost: { onExpandHost(partition.group.id) },
                        onCollapseHost: { onCollapseHost(partition.group.id) }
                    )
                    .transformAnchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { value, anchor in
                        value["host:\(partition.group.id)"] = anchor
                    }
                }
            }
            .padding(.horizontal, gutter)

            if let join = graph.join {
                Spacer().frame(height: 24)
                WorkflowJoinCard(join: join, allConverged: allGroupsConverged)
                    .padding(.horizontal, gutter)
                    .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["join": $0] }
            }
        }
        .frame(maxWidth: .infinity)
        .backgroundPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                narrowBusConnectorLayer(anchors: anchors, proxy: proxy)
            }
        }
        .overlayPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                narrowPortDotLayer(anchors: anchors, proxy: proxy)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func narrowBusConnectorLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        if hasAnimatedOuterEdges && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let dashPhase = -CGFloat((t * 18.0).truncatingRemainder(dividingBy: 9.0))
                let pulse = 0.52 + 0.48 * (0.5 - 0.5 * cos(t * 2.0 * .pi / 1.8))
                narrowBusConnectorCanvas(anchors: anchors, proxy: proxy, dashPhase: dashPhase, waitingPulse: pulse)
            }
        } else {
            narrowBusConnectorCanvas(anchors: anchors, proxy: proxy, dashPhase: 0, waitingPulse: 1.0)
        }
    }

    private func narrowBusConnectorCanvas(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy, dashPhase: CGFloat, waitingPulse: Double) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let resolvedHosts: [(partition: WorkflowHostGroupPartition, headerRect: CGRect, cardRect: CGRect)] = hostPartitions.compactMap { p in
            guard let hAnchor = anchors["hostHeader:\(p.group.id)"],
                  let cAnchor = anchors["host:\(p.group.id)"] else { return nil }
            return (p, proxy[hAnchor], proxy[cAnchor])
        }
        let selectedIdx = resolvedHosts.firstIndex { $0.partition.group.id == selectedHostGroupId }
        let hasSelection = selectedIdx != nil
        let baseOpacity = hasSelection ? 0.42 : 0.92

        return Canvas { ctx, size in
            guard let rootRect, !resolvedHosts.isEmpty else { return }
            let rootBottom = CGPoint(x: rootRect.midX, y: rootRect.maxY)
            let minHostLeft = resolvedHosts.map(\.cardRect.minX).min() ?? 20
            let maxHostRight = resolvedHosts.map(\.cardRect.maxX).max() ?? (size.width - 20)
            let leftBusX = max(5, minHostLeft * 0.5)
            let rightBusX = min(size.width - 5, maxHostRight + (size.width - maxHostRight) * 0.5)

            let firstHostTop = resolvedHosts.map(\.cardRect.minY).min() ?? (rootRect.maxY + 24)
            let topChannelY = (rootRect.maxY + firstHostTop) * 0.5
            let r = WorkflowGeometry.busCornerRadius

            // 1) Left Dispatch Bus — non-overlapping trunk segments + per-host branches
            let allGroups = resolvedHosts.map(\.partition.group)
            if selectedIdx == nil, let lead = WorkflowGeometry.highestUrgencyGroup(in: allGroups) {
                let firstY = resolvedHosts[0].headerRect.midY
                let feed = WorkflowGeometry.leftDispatchFeedPath(
                    rootBottom: rootBottom,
                    topChannelY: topChannelY,
                    leftBusX: leftBusX,
                    endY: max(topChannelY, firstY - r)
                )
                WorkflowEdgeStyle.dispatch(status: lead.aggregateStatus, scope: lead.scope)
                    .stroke(in: &ctx, path: feed, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
            }

            for i in 0..<resolvedHosts.count {
                let item = resolvedHosts[i]
                let portY = item.headerRect.midY
                let portX = item.headerRect.minX

                if i + 1 < resolvedHosts.count {
                    let coveredBySelection = selectedIdx.map { i < $0 } ?? false
                    if !coveredBySelection {
                        let nextY = resolvedHosts[i + 1].headerRect.midY
                        let remainingGroups = resolvedHosts[(i + 1)...].map(\.partition.group)
                        if let subLead = WorkflowGeometry.highestUrgencyGroup(in: remainingGroups) {
                            var seg = Path()
                            seg.move(to: CGPoint(x: leftBusX, y: max(topChannelY, portY - r)))
                            seg.addLine(to: CGPoint(x: leftBusX, y: max(topChannelY, nextY - r)))
                            WorkflowEdgeStyle.dispatch(status: subLead.aggregateStatus, scope: subLead.scope)
                                .stroke(in: &ctx, path: seg, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                        }
                    }
                }

                if i != selectedIdx {
                    let branch = WorkflowGeometry.busBranchPath(trunkX: leftBusX, portX: portX, portY: portY)
                    WorkflowEdgeStyle.dispatch(status: item.partition.group.aggregateStatus, scope: item.partition.group.scope)
                        .stroke(in: &ctx, path: branch, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                }
            }

            // 2) Right Converge Bus — real convergence semantics (neutral dashed until ALL nodes in host are done)
            if let joinRect {
                let joinTop = CGPoint(x: joinRect.midX, y: joinRect.minY)
                let lastHostBottom = resolvedHosts.map(\.cardRect.maxY).max() ?? (joinRect.minY - 24)
                let bottomChannelY = (lastHostBottom + joinRect.minY) * 0.5

                for i in 0..<resolvedHosts.count {
                    let item = resolvedHosts[i]
                    let portY = item.headerRect.midY
                    let portX = item.headerRect.maxX

                    if i != selectedIdx {
                        let stub = WorkflowGeometry.convergeStubPath(portX: portX, portY: portY, busX: rightBusX)
                        WorkflowEdgeStyle.convergence(converged: item.partition.group.converged)
                            .stroke(in: &ctx, path: stub, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                    }

                    let coveredBySelection = selectedIdx.map { i >= $0 } ?? false
                    if !coveredBySelection {
                        let convergedSoFar = resolvedHosts[0...i].allSatisfy(\.partition.group.converged)
                        if i + 1 < resolvedHosts.count {
                            let nextY = resolvedHosts[i + 1].headerRect.midY
                            var seg = Path()
                            seg.move(to: CGPoint(x: rightBusX, y: portY + r))
                            seg.addLine(to: CGPoint(x: rightBusX, y: nextY + r))
                            WorkflowEdgeStyle.convergence(converged: convergedSoFar)
                                .stroke(in: &ctx, path: seg, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                        } else {
                            let tail = WorkflowGeometry.rightConvergeTailPath(
                                rightBusX: rightBusX,
                                startY: portY + r,
                                bottomChannelY: bottomChannelY,
                                joinTop: joinTop
                            )
                            WorkflowEdgeStyle.convergence(converged: convergedSoFar)
                                .stroke(in: &ctx, path: tail, lineWidth: 1.5, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                        }
                    }
                }
            }

            // 3) End-to-end highlight for selected host (Root -> Left Bus -> Host -> Right Bus -> Join)
            if let idx = selectedIdx {
                let target = resolvedHosts[idx]
                let leftPort = CGPoint(x: target.headerRect.minX, y: target.headerRect.midY)
                let hiDispatch = WorkflowGeometry.leftDispatchPath(
                    rootBottom: rootBottom,
                    topChannelY: topChannelY,
                    leftBusX: leftBusX,
                    targetPort: leftPort
                )
                WorkflowEdgeStyle.dispatch(status: target.partition.group.aggregateStatus, scope: target.partition.group.scope)
                    .stroke(in: &ctx, path: hiDispatch, lineWidth: 2.2, opacity: 1.0, dashPhase: dashPhase, waitingPulse: waitingPulse)

                if let joinRect {
                    let joinTop = CGPoint(x: joinRect.midX, y: joinRect.minY)
                    let lastHostBottom = resolvedHosts.map(\.cardRect.maxY).max() ?? (joinRect.minY - 24)
                    let bottomChannelY = (lastHostBottom + joinRect.minY) * 0.5
                    let rightPort = CGPoint(x: target.headerRect.maxX, y: target.headerRect.midY)
                    let hiConverge = WorkflowGeometry.rightConvergeFullPath(
                        sourcePort: rightPort,
                        rightBusX: rightBusX,
                        bottomChannelY: bottomChannelY,
                        joinTop: joinTop
                    )
                    WorkflowEdgeStyle.convergence(converged: target.partition.group.converged, highlighted: true)
                        .stroke(in: &ctx, path: hiConverge, lineWidth: 2.2, opacity: 1.0, dashPhase: dashPhase, waitingPulse: waitingPulse)
                }
            }
        }
    }

    private func narrowPortDotLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let selectedGroup = hostPartitions.first { $0.group.id == selectedHostGroupId }?.group

        return Canvas { ctx, _ in
            if let rootRect {
                let lead = selectedGroup ?? WorkflowGeometry.highestUrgencyGroup(in: hostPartitions.map(\.group))
                let color = lead.map { WorkflowEdgeStyle.dispatch(status: $0.aggregateStatus, scope: $0.scope).color } ?? Theme.lineControl
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rootRect.midX, y: rootRect.maxY), color: color, emphasized: selectedGroup != nil)
            }

            for partition in hostPartitions {
                guard let hAnchor = anchors["hostHeader:\(partition.group.id)"] else { continue }
                let rect = proxy[hAnchor]
                let isSelected = partition.group.id == selectedHostGroupId
                let inColor = WorkflowEdgeStyle.dispatch(status: partition.group.aggregateStatus, scope: partition.group.scope).color
                let outColor = WorkflowEdgeStyle.convergence(converged: partition.group.converged, highlighted: isSelected).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.minX, y: rect.midY), color: inColor, emphasized: isSelected)
                if joinRect != nil {
                    WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.maxX, y: rect.midY), color: outColor, emphasized: isSelected)
                }
            }

            if let joinRect {
                let joinConverged = selectedGroup?.converged ?? allGroupsConverged
                let color = WorkflowEdgeStyle.convergence(converged: joinConverged, highlighted: selectedGroup != nil).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: joinRect.midX, y: joinRect.minY), color: color, emphasized: selectedGroup != nil)
            }
        }
    }

    // MARK: Mode 3 — Grouped Wide Mode (>= 640pt: Horizontal Weighted Columns + 1:1 Top/Bottom Beziers)

    private var wideGroupedTopologyView: some View {
        let spacing: CGFloat = 12
        let layout = WorkflowGeometry.computeHostColumnWidths(
            partitions: hostPartitions,
            availableWidth: stageInnerWidth,
            spacing: spacing
        )

        let stage = VStack(spacing: 0) {
            WorkflowRootCard(root: graph.root)
                .frame(maxWidth: 340)
                .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["root": $0] }

            Spacer().frame(height: 34)

            HStack(alignment: .top, spacing: spacing) {
                ForEach(Array(hostPartitions.enumerated()), id: \.element.id) { idx, partition in
                    let colWidth = idx < layout.widths.count ? layout.widths[idx] : 240
                    WorkflowHostGroupCard(
                        partition: partition,
                        containerWidth: colWidth,
                        selectedNodeKey: selectedNodeKey,
                        isSelectedHost: partition.group.id == selectedHostGroupId,
                        effectiveCollapseDone: effectiveCollapseDone,
                        isExpanded: expandedHostIds.contains(partition.group.id),
                        onSelectNode: onSelectNode,
                        onExpandHost: { onExpandHost(partition.group.id) },
                        onCollapseHost: { onCollapseHost(partition.group.id) }
                    )
                    .frame(width: colWidth)
                    .transformAnchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { value, anchor in
                        value["host:\(partition.group.id)"] = anchor
                    }
                }
            }

            if let join = graph.join {
                Spacer().frame(height: 34)
                WorkflowJoinCard(join: join, allConverged: allGroupsConverged)
                    .frame(maxWidth: 360)
                    .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["join": $0] }
            }
        }
        .frame(width: layout.totalWidth)
        .backgroundPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                wideBezierConnectorLayer(anchors: anchors, proxy: proxy)
            }
        }
        .overlayPreferenceValue(OuterTopologyAnchorKey.self) { anchors in
            GeometryReader { proxy in
                widePortDotLayer(anchors: anchors, proxy: proxy)
            }
            .allowsHitTesting(false)
        }

        return Group {
            if layout.needsScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    stage
                }
                .defaultScrollAnchor(.center)
            } else {
                stage
            }
        }
    }

    @ViewBuilder
    private func wideBezierConnectorLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        if hasAnimatedOuterEdges && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let dashPhase = -CGFloat((t * 18.0).truncatingRemainder(dividingBy: 9.0))
                let pulse = 0.52 + 0.48 * (0.5 - 0.5 * cos(t * 2.0 * .pi / 1.8))
                wideBezierConnectorCanvas(anchors: anchors, proxy: proxy, dashPhase: dashPhase, waitingPulse: pulse)
            }
        } else {
            wideBezierConnectorCanvas(anchors: anchors, proxy: proxy, dashPhase: 0, waitingPulse: 1.0)
        }
    }

    private func wideBezierConnectorCanvas(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy, dashPhase: CGFloat, waitingPulse: Double) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let hasSelection = selectedHostGroupId != nil && hostPartitions.contains { $0.group.id == selectedHostGroupId }

        return Canvas { ctx, _ in
            guard let rootRect else { return }
            let rootBottom = CGPoint(x: rootRect.midX, y: rootRect.maxY)
            let joinTop = joinRect.map { CGPoint(x: $0.midX, y: $0.minY) }

            let ordered = hostPartitions.sorted { lhs, rhs in
                (lhs.group.id == selectedHostGroupId ? 1 : 0) < (rhs.group.id == selectedHostGroupId ? 1 : 0)
            }

            for partition in ordered {
                guard let anchor = anchors["host:\(partition.group.id)"] else { continue }
                let rect = proxy[anchor]
                let isSelected = partition.group.id == selectedHostGroupId
                let opacity = hasSelection ? (isSelected ? 1.0 : 0.42) : 0.92
                let width: CGFloat = isSelected ? 2.2 : 1.5

                let topCurve = WorkflowGeometry.verticalBezier(from: rootBottom, to: CGPoint(x: rect.midX, y: rect.minY))
                WorkflowEdgeStyle.dispatch(status: partition.group.aggregateStatus, scope: partition.group.scope)
                    .stroke(in: &ctx, path: topCurve, lineWidth: width, opacity: opacity, dashPhase: dashPhase, waitingPulse: waitingPulse)

                if let joinTop {
                    let bottomCurve = WorkflowGeometry.verticalBezier(from: CGPoint(x: rect.midX, y: rect.maxY), to: joinTop)
                    WorkflowEdgeStyle.convergence(converged: partition.group.converged, highlighted: isSelected)
                        .stroke(in: &ctx, path: bottomCurve, lineWidth: width, opacity: opacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
                }
            }
        }
    }

    private func widePortDotLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        let rootRect = anchors["root"].map { proxy[$0] }
        let joinRect = anchors["join"].map { proxy[$0] }
        let selectedGroup = hostPartitions.first { $0.group.id == selectedHostGroupId }?.group

        return Canvas { ctx, _ in
            if let rootRect {
                let lead = selectedGroup ?? WorkflowGeometry.highestUrgencyGroup(in: hostPartitions.map(\.group))
                let color = lead.map { WorkflowEdgeStyle.dispatch(status: $0.aggregateStatus, scope: $0.scope).color } ?? Theme.lineControl
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rootRect.midX, y: rootRect.maxY), color: color, emphasized: selectedGroup != nil)
            }

            for partition in hostPartitions {
                guard let anchor = anchors["host:\(partition.group.id)"] else { continue }
                let rect = proxy[anchor]
                let isSelected = partition.group.id == selectedHostGroupId
                let inColor = WorkflowEdgeStyle.dispatch(status: partition.group.aggregateStatus, scope: partition.group.scope).color
                let outColor = WorkflowEdgeStyle.convergence(converged: partition.group.converged, highlighted: isSelected).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.midX, y: rect.minY), color: inColor, emphasized: isSelected)
                if joinRect != nil {
                    WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: rect.midX, y: rect.maxY), color: outColor, emphasized: isSelected)
                }
            }

            if let joinRect {
                let joinConverged = selectedGroup?.converged ?? allGroupsConverged
                let color = WorkflowEdgeStyle.convergence(converged: joinConverged, highlighted: selectedGroup != nil).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: joinRect.midX, y: joinRect.minY), color: color, emphasized: selectedGroup != nil)
            }
        }
    }
}

// MARK: - Device Container with Internal Execution Bus

private struct WorkflowHostGroupCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let partition: WorkflowHostGroupPartition
    let containerWidth: CGFloat
    let selectedNodeKey: String?
    let isSelectedHost: Bool
    let effectiveCollapseDone: Bool
    let isExpanded: Bool
    let onSelectNode: (String) -> Void
    let onExpandHost: () -> Void
    let onCollapseHost: () -> Void

    private var group: WorkflowHostGroup { partition.group }
    private var useDualColumnBus: Bool { containerWidth >= 440 && partition.visible.count >= 5 }

    private var hasAnimatedInnerEdges: Bool {
        partition.visible.contains { $0.visualStatus == .running || $0.visualStatus == .waiting }
    }

    private var collapseAgainCount: Int {
        guard effectiveCollapseDone, isExpanded else { return 0 }
        var kept = 0
        var doneCandidates = 0
        for node in group.workers {
            if node.visualStatus == .done && node.key != selectedNodeKey {
                doneCandidates += 1
            } else {
                kept += 1
            }
        }
        let pullBack = max(0, 2 - kept)
        return max(0, doneCandidates - pullBack)
    }

    private var transportBadgeText: String? {
        if let label = group.transportLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        return group.scope == "local" ? "本机" : nil
    }

    private var statusSummaryText: String {
        var parts: [String] = []
        if group.waitingCount > 0 { parts.append("\(group.waitingCount) 待确认") }
        if group.runningCount > 0 { parts.append("\(group.runningCount) 运行中") }
        if group.errorCount > 0 { parts.append("\(group.errorCount) 异常") }
        if group.queuedCount > 0 { parts.append("\(group.queuedCount) 排队") }
        if group.doneCount > 0 { parts.append("\(group.doneCount) 完成") }
        if group.offlineCount > 0 { parts.append("\(group.offlineCount) 离线") }
        return parts.joined(separator: " · ")
    }

    private var statusSummaryColor: Color {
        if group.waitingCount > 0 { return Theme.attentionText }
        if group.runningCount > 0 { return group.scope == "local" ? Theme.attentionText : Theme.link }
        if group.errorCount > 0 { return Theme.danger }
        if group.converged { return Theme.successText }
        return Theme.ink3
    }

    private var pairedRows: [(id: String, left: WorkflowNode, right: WorkflowNode?)] {
        let items = partition.visible
        var rows: [(String, WorkflowNode, WorkflowNode?)] = []
        var idx = 0
        while idx < items.count {
            let left = items[idx]
            let right = idx + 1 < items.count ? items[idx + 1] : nil
            rows.append((left.key, left, right))
            idx += 2
        }
        return rows
    }

    var body: some View {
        VStack(spacing: 0) {
            hostHeaderBar
                .anchorPreference(key: OuterTopologyAnchorKey.self, value: .bounds) { ["hostHeader:\(group.id)": $0] }

            Rectangle()
                .fill(Theme.lineSubtle)
                .frame(height: 0.5)

            hostBusBody
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isSelectedHost ? Theme.link.opacity(0.65) : Theme.line, lineWidth: isSelectedHost ? 1.0 : 0.5)
        )
    }

    private var hostHeaderBar: some View {
        HStack(spacing: 6) {
            Image(systemName: WorkflowGeometry.hostSymbolName(platform: group.platform, headless: group.headless))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.ink2)

            Text(group.hostName.isEmpty ? group.hostId : group.hostName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .layoutPriority(1)

            if let transport = transportBadgeText {
                Text(transport)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Theme.card, in: Capsule())
                    .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 4)

            if !statusSummaryText.isEmpty {
                Text(statusSummaryText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(statusSummaryColor)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(Theme.subtle.opacity(0.75))
    }

    private var hostBusBody: some View {
        Group {
            if useDualColumnBus {
                VStack(alignment: .center, spacing: 8) {
                    ForEach(pairedRows, id: \.id) { row in
                        HStack(alignment: .center, spacing: 28) {
                            WorkflowWorkerCard(
                                node: row.left,
                                selected: row.left.key == selectedNodeKey,
                                insideHostGroup: true,
                                onSelect: { onSelectNode(row.left.key) }
                            )
                            .frame(maxWidth: .infinity)
                            .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["card:\(row.left.key)": $0] }

                            if let right = row.right {
                                WorkflowWorkerCard(
                                    node: right,
                                    selected: right.key == selectedNodeKey,
                                    insideHostGroup: true,
                                    onSelect: { onSelectNode(right.key) }
                                )
                                .frame(maxWidth: .infinity)
                                .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["card:\(right.key)": $0] }
                            } else {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                            }
                        }
                    }

                    if !partition.foldedDone.isEmpty {
                        foldCapsuleButton(foldedCount: partition.foldedDone.count, expanding: true)
                            .padding(.top, 4)
                            .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["fold": $0] }
                    } else if collapseAgainCount > 0 {
                        foldCapsuleButton(foldedCount: collapseAgainCount, expanding: false)
                            .padding(.top, 4)
                            .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["fold": $0] }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 10)
                .padding(.horizontal, 10)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(partition.visible) { node in
                        WorkflowWorkerCard(
                            node: node,
                            selected: node.key == selectedNodeKey,
                            insideHostGroup: true,
                            onSelect: { onSelectNode(node.key) }
                        )
                        .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["card:\(node.key)": $0] }
                    }

                    if !partition.foldedDone.isEmpty {
                        foldCapsuleButton(foldedCount: partition.foldedDone.count, expanding: true)
                            .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["fold": $0] }
                    } else if collapseAgainCount > 0 {
                        foldCapsuleButton(foldedCount: collapseAgainCount, expanding: false)
                            .anchorPreference(key: HostBusAnchorKey.self, value: .bounds) { ["fold": $0] }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 10)
                .padding(.leading, 26)
                .padding(.trailing, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: useDualColumnBus ? .center : .leading)
        .backgroundPreferenceValue(HostBusAnchorKey.self) { anchors in
            GeometryReader { proxy in
                innerBusLayer(anchors: anchors, proxy: proxy)
            }
        }
        .overlayPreferenceValue(HostBusAnchorKey.self) { anchors in
            GeometryReader { proxy in
                innerPortDotsLayer(anchors: anchors, proxy: proxy)
            }
            .allowsHitTesting(false)
        }
    }

    private func foldCapsuleButton(foldedCount: Int, expanding: Bool) -> some View {
        Button {
            if expanding { onExpandHost() } else { onCollapseHost() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: expanding ? "checkmark.circle" : "rectangle.compress.vertical")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(expanding ? Theme.ok : Theme.ink3)
                Text(expanding ? "已折叠 \(foldedCount) 个已完成节点 · 展开全部" : "收起 \(foldedCount) 个已完成节点")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.subtle.opacity(0.85), in: Capsule())
            .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func innerBusLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        if hasAnimatedInnerEdges && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let dashPhase = -CGFloat((t * 18.0).truncatingRemainder(dividingBy: 9.0))
                let pulse = 0.52 + 0.48 * (0.5 - 0.5 * cos(t * 2.0 * .pi / 1.8))
                innerBusCanvas(anchors: anchors, proxy: proxy, dashPhase: dashPhase, waitingPulse: pulse)
            }
        } else {
            innerBusCanvas(anchors: anchors, proxy: proxy, dashPhase: 0, waitingPulse: 1.0)
        }
    }

    private func innerBusCanvas(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy, dashPhase: CGFloat, waitingPulse: Double) -> some View {
        let resolvedCards: [(node: WorkflowNode, rect: CGRect)] = partition.visible.compactMap { node in
            guard let anchor = anchors["card:\(node.key)"] else { return nil }
            return (node, proxy[anchor])
        }
        let foldRect = anchors["fold"].map { proxy[$0] }
        let selectedCard = resolvedCards.first { $0.node.key == selectedNodeKey }
        let hasLocalSelection = selectedCard != nil
        let baseOpacity = hasLocalSelection ? 0.52 : 0.92
        let r = WorkflowGeometry.busCornerRadius

        return Canvas { ctx, size in
            guard !resolvedCards.isEmpty else { return }
            let trunkX: CGFloat = useDualColumnBus ? size.width * 0.5 : 12.0

            // Compute lowest branch Y for the base vertical bus
            var lowestY = resolvedCards.map(\.rect.midY).max() ?? 0
            if let foldRect, !useDualColumnBus {
                lowestY = max(lowestY, foldRect.midY)
            }
            let baseTrunkEndY: CGFloat
            if let foldRect, useDualColumnBus {
                baseTrunkEndY = foldRect.minY
            } else {
                baseTrunkEndY = max(0, lowestY - r)
            }

            // 1) Active & base continuous vertical trunk (non-overlapping so dashes never muddy)
            let activeCards = resolvedCards.filter { $0.node.visualStatus == .running || $0.node.visualStatus == .waiting }
            let activeEndY: CGFloat = activeCards.map(\.rect.midY).max().map { max(0, $0 - r) } ?? 0
            let selectedEndY: CGFloat = selectedCard.map { max(0, $0.rect.midY - r) } ?? 0

            let neutralStartY = max(activeEndY, selectedEndY)
            if baseTrunkEndY > neutralStartY + 0.5 {
                var trunk = Path()
                trunk.move(to: CGPoint(x: trunkX, y: neutralStartY))
                trunk.addLine(to: CGPoint(x: trunkX, y: baseTrunkEndY))
                let trunkColor = group.converged ? Theme.ok.opacity(0.62) : Theme.lineControl
                ctx.stroke(trunk, with: .color(trunkColor.opacity(baseOpacity)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }

            // 2) Active trunk segment (from top or below selected trunk down to lowest running/waiting branch)
            if activeEndY > selectedEndY + 0.5 {
                let activeStatus: WorkflowVisualStatus = activeCards.contains { $0.node.visualStatus == .waiting } ? .waiting : .running
                var activeTrunk = Path()
                activeTrunk.move(to: CGPoint(x: trunkX, y: selectedEndY))
                activeTrunk.addLine(to: CGPoint(x: trunkX, y: activeEndY))
                WorkflowEdgeStyle.dispatch(status: activeStatus, scope: group.scope)
                    .stroke(in: &ctx, path: activeTrunk, lineWidth: 1.65, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
            }

            // 3) Individual rounded-corner branches into each card port
            for item in resolvedCards where item.node.key != selectedNodeKey {
                let portX = item.rect.midX >= trunkX ? item.rect.minX : item.rect.maxX
                let branch = WorkflowGeometry.busBranchPath(trunkX: trunkX, portX: portX, portY: item.rect.midY)
                WorkflowEdgeStyle.dispatch(status: item.node.visualStatus, scope: item.node.scope)
                    .stroke(in: &ctx, path: branch, lineWidth: 1.45, opacity: baseOpacity, dashPhase: dashPhase, waitingPulse: waitingPulse)
            }

            // 4) Fold capsule branch attached directly to bus tail
            if let foldRect {
                if useDualColumnBus {
                    let lastCardY = resolvedCards.map(\.rect.midY).max() ?? 0
                    var drop = Path()
                    drop.move(to: CGPoint(x: trunkX, y: max(0, lastCardY - r)))
                    drop.addLine(to: CGPoint(x: trunkX, y: foldRect.minY))
                    ctx.stroke(drop, with: .color(Theme.ok.opacity(0.72 * baseOpacity)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                } else {
                    let foldBranch = WorkflowGeometry.busBranchPath(trunkX: trunkX, portX: foldRect.minX, portY: foldRect.midY)
                    ctx.stroke(foldBranch, with: .color(Theme.ok.opacity(0.75 * baseOpacity)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
                }
            }

            // 5) Selected node trunk + branch highlight on top
            if let selected = selectedCard {
                let portX = selected.rect.midX >= trunkX ? selected.rect.minX : selected.rect.maxX
                let portY = selected.rect.midY
                let effectiveR = min(r, abs(portX - trunkX), max(0, portY))
                let dir: CGFloat = portX >= trunkX ? 1 : -1

                var hiPath = Path()
                hiPath.move(to: CGPoint(x: trunkX, y: 0))
                if effectiveR > 0.5 {
                    hiPath.addLine(to: CGPoint(x: trunkX, y: max(0, portY - effectiveR)))
                    hiPath.addQuadCurve(to: CGPoint(x: trunkX + dir * effectiveR, y: portY), control: CGPoint(x: trunkX, y: portY))
                } else {
                    hiPath.addLine(to: CGPoint(x: trunkX, y: portY))
                }
                hiPath.addLine(to: CGPoint(x: portX, y: portY))

                WorkflowEdgeStyle.dispatch(status: selected.node.visualStatus, scope: selected.node.scope)
                    .stroke(in: &ctx, path: hiPath, lineWidth: 2.2, opacity: 1.0, dashPhase: dashPhase, waitingPulse: waitingPulse)
            }
        }
    }

    private func innerPortDotsLayer(anchors: [String: Anchor<CGRect>], proxy: GeometryProxy) -> some View {
        let resolvedCards: [(node: WorkflowNode, rect: CGRect)] = partition.visible.compactMap { node in
            guard let anchor = anchors["card:\(node.key)"] else { return nil }
            return (node, proxy[anchor])
        }
        let foldRect = anchors["fold"].map { proxy[$0] }

        return Canvas { ctx, size in
            let trunkX: CGFloat = useDualColumnBus ? size.width * 0.5 : 12.0
            for item in resolvedCards {
                let portX = item.rect.midX >= trunkX ? item.rect.minX : item.rect.maxX
                let isSelected = item.node.key == selectedNodeKey
                let color = WorkflowEdgeStyle.dispatch(status: item.node.visualStatus, scope: item.node.scope).color
                WorkflowGeometry.drawPortDot(in: &ctx, at: CGPoint(x: portX, y: item.rect.midY), color: color, emphasized: isSelected)
            }
            if let foldRect {
                let foldPort = useDualColumnBus
                    ? CGPoint(x: foldRect.midX, y: foldRect.minY)
                    : CGPoint(x: foldRect.minX, y: foldRect.midY)
                WorkflowGeometry.drawPortDot(in: &ctx, at: foldPort, color: Theme.ok, emphasized: false)
            }
        }
    }
}

// MARK: - Root, Join & Worker Cards (Minimalist Neutral Workbench Style)

private struct WorkflowRootCard: View {
    let root: WorkflowNode

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(agentId: root.agentId, size: 18)
                .frame(width: 32, height: 32)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(root.title.isEmpty ? "主会话" : root.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    WorkflowStatusBadgeView(status: root.visualStatus, scope: root.scope, startedAt: root.startedAt)
                }
                Text([root.hostName, root.agentLabel, root.modelLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
    }
}

private struct WorkflowJoinCard: View {
    let join: WorkflowJoinNode
    let allConverged: Bool

    private var iconName: String {
        allConverged ? "checkmark.circle.fill" : "arrow.triangle.merge"
    }

    private var iconColor: Color {
        if allConverged { return Theme.ok }
        switch join.status {
        case .waiting: return WorkflowEdgeStyle.waitingAmber
        case .running: return Theme.link
        case .error: return Theme.danger
        default: return Theme.ink2
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(iconColor)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(join.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(join.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(allConverged ? Theme.ok.opacity(0.45) : Theme.line, lineWidth: 0.5)
        )
    }
}

private struct WorkflowWorkerCard: View {
    let node: WorkflowNode
    let selected: Bool
    let insideHostGroup: Bool
    let onSelect: () -> Void

    private var primaryLabel: String {
        if let role = node.role?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
            return role
        }
        let title = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return title
        }
        return node.agentLabel
    }

    private var subtitle: String {
        var parts: [String] = []
        if primaryLabel != node.agentLabel {
            parts.append(node.agentLabel)
        }
        if let model = node.modelLabel, !model.isEmpty {
            parts.append(model)
        }
        // 设备容器内不再重复设备名与传输方式；仅在直连无外框模式下为跨设备节点补充简短设备名
        if !insideHostGroup && node.scope == "device" && !node.hostName.isEmpty && primaryLabel != node.hostName {
            parts.append(node.hostName)
        }
        if let ms = node.durationMs, ms >= 1000, node.visualStatus == .done || node.visualStatus == .error {
            parts.append("\(Int((ms / 1000).rounded()))s")
        }
        return parts.joined(separator: " · ")
    }

    private var borderColor: Color {
        if selected { return Theme.link }
        switch node.visualStatus {
        case .waiting: return Theme.attentionRing
        case .error: return Theme.dangerBorder
        default: return Theme.line
        }
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 5.5) {
                HStack(alignment: .top, spacing: 6) {
                    AgentMark(agentId: node.agentId, size: 13.5)
                        .padding(.top, 1.5)
                    Text(primaryLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(node.visualStatus == .error ? Theme.danger : Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                }

                HStack(spacing: 5) {
                    WorkflowStatusBadgeView(status: node.visualStatus, scope: node.scope, startedAt: node.startedAt)
                    if node.native {
                        Text("内置")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Spacer(minLength: 0)
                }

                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(borderColor, lineWidth: selected ? 1.5 : 0.5)
            )
            .opacity(node.visualStatus == .offline ? 0.72 : 1)
        }
        .buttonStyle(.plain)
    }
}

struct WorkflowStatusBadgeView: View {
    let status: WorkflowVisualStatus
    let scope: String
    var startedAt: String? = nil

    var body: some View {
        switch status {
        case .waiting:
            HStack(spacing: 4) {
                Circle().fill(Theme.attentionDot).frame(width: 5.5, height: 5.5)
                Text("待确认")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.attentionText)
            .padding(.horizontal, 6.5)
            .frame(height: 18)
            .background(Theme.attentionTint, in: Capsule())

        case .running:
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let sec = elapsedSeconds(at: ctx.date)
                HStack(spacing: 4) {
                    SquareSpinner(size: 10, tint: scope == "local" ? Theme.orange : Theme.link, cornerRadius: 2.8, lineWidth: 1.5)
                    Text(sec > 0 ? "运行中 \(sec)s" : "运行中").monospacedDigit()
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(scope == "local" ? Theme.attentionText : Theme.link)
                .padding(.horizontal, 6.5)
                .frame(height: 18)
                .background((scope == "local" ? Theme.attentionTint : Theme.link.opacity(0.12)), in: Capsule())
            }

        case .error:
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 9.5))
                Text("异常")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 6.5)
            .frame(height: 18)
            .background(Theme.dangerTint, in: Capsule())

        case .queued:
            Text("排队中")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 6.5)
                .frame(height: 18)
                .background(Theme.subtle, in: Capsule())

        case .offline:
            HStack(spacing: 3) {
                Image(systemName: "wifi.slash").font(.system(size: 9))
                Text("离线")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.ink3)
            .padding(.horizontal, 6.5)
            .frame(height: 18)
            .background(Theme.subtle, in: Capsule())

        case .done:
            HStack(spacing: 3) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                Text("已完成")
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.successText)
            .padding(.horizontal, 6.5)
            .frame(height: 18)
            .background(Theme.okTint, in: Capsule())
        }
    }

    private func elapsedSeconds(at now: Date) -> Int {
        guard let date = Format.date(startedAt) else { return 0 }
        return max(0, Int(now.timeIntervalSince(date)))
    }
}

private struct DotGridPattern: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 16
            var y: CGFloat = 8
            while y < size.height {
                var x: CGFloat = 8
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)), with: .color(.secondary.opacity(0.45)))
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}
