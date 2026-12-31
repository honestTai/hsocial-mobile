import Foundation

enum LiveMonitorScope: String, CaseIterable, Sendable { case live, recent }
enum LiveTopologyStatus: String, Sendable {
    case waiting, running, error, done
    fileprivate var priority: Int {
        switch self { case .waiting: return 0; case .running: return 1; case .error: return 2; case .done: return 3 }
    }
}

struct LiveTopologyNode: Identifiable, Equatable, Sendable {
    var id: String { key }
    let key, hostId: String
    let viaHostId: String?
    let hostName, platform, transportLabel: String
    let online: Bool
    let sessionId: String
    let session: SessionDigest
    let agentId, agentLabel, modelLabel, title, roleLabel: String
    let projectName: String?
    let status: LiveTopologyStatus
    let running: Bool
    let waitingCount: Int
    let isScheduled, isSubAgent: Bool
    var parentKey: String?
    let updatedAt: String
    var contextParent = false
}

struct LiveTopologyEdge: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case localDelegate = "local_delegate", crossDevice = "cross_device" }
    let id, fromKey, toKey: String
    let kind: Kind
    let status: LiveTopologyStatus
    let label: String?
}

struct LiveTopologyDeviceGroup: Identifiable, Equatable, Sendable {
    var id: String { hostId }
    let hostId: String
    let viaHostId: String?
    let hostName, platform, transportLabel: String
    let online: Bool
    let latencyMs: Int?
    let nodes: [LiveTopologyNode]
    let runningCount, waitingCount, errorCount, doneCount: Int
    let hasLocalHierarchy: Bool
}

struct LiveTopologySnapshot: Equatable, Sendable {
    struct Device: Identifiable, Equatable, Sendable {
        var id: String { hostId }
        let hostId, hostName, platform: String
        var count = 0
    }
    struct Agent: Identifiable, Equatable, Sendable {
        var id: String { agentId }
        let agentId, agentLabel: String
        var count = 0
    }
    let devices: [LiveTopologyDeviceGroup]
    let nodes: [LiveTopologyNode]
    let edges: [LiveTopologyEdge]
    let runningCount, waitingCount, activeDeviceCount: Int
    let availableDevices: [Device]
    let availableAgents: [Agent]
    let fallbackToRecent: Bool
    let liveTotalBeforeFilters: Int
}

enum LiveTopologyEngine {
    private static func node(_ session: SessionDigest, on host: ControlTarget, agent: String?, scheduled: Bool) -> LiveTopologyNode {
        let waiting = max(session.pendingCount ?? 0, session.openQuestions, session.pending.count, session.tone == .waiting ? 1 : 0)
        let running = session.running || session.tone == .running
        let failed = session.failed == true || session.tone == .failed
        let remote = session.remoteOrigin != nil || session.sourceHostId != nil
        let child = session.isSubagent || remote || session.origin == "delegate"
        let role = scheduled ? "定时任务" : remote ? "跨设备协作" : child ? "子智能体" : "主会话"
        let name = agent ?? CollabMeta.shortAgentName(session.agentId)
        return .init(key: "\(host.hostId):\(session.id)", hostId: host.hostId, viaHostId: host.viaHostId,
                     hostName: host.name, platform: host.platform, transportLabel: host.transportLabel,
                     online: host.online, sessionId: session.id, session: session, agentId: session.agentId,
                     agentLabel: name, modelLabel: WorkflowGraphBuilder.modelLabel(session.modelId, session.effort) ?? "默认",
                     title: session.title.isEmpty ? name : session.title, roleLabel: session.delegateRole ?? role,
                     projectName: session.projectName, status: waiting > 0 ? .waiting : running ? .running : failed ? .error : .done,
                     running: running, waitingCount: waiting, isScheduled: scheduled, isSubAgent: child, updatedAt: session.updatedAt)
    }

    private static func parents(_ node: LiveTopologyNode, aliases: [String: String]) -> [String] {
        let s = node.session
        var keys = [String]()
        if let id = s.parentSessionId {
            let host = s.sourceHostId ?? node.hostId
            keys.append("\(aliases[host] ?? host):\(id)")
        }
        if let host = s.remoteOrigin?.hostId ?? s.sourceHostId, let id = s.remoteOrigin?.sessionId ?? s.sourceSessionId {
            keys.append("\(aliases[host] ?? host):\(id)")
        }
        return keys.filter { $0 != node.key }
    }

    private static func link(_ visible: inout [String: LiveTopologyNode], aliases: [String: String]) -> [LiveTopologyEdge] {
        var edges = [LiveTopologyEdge]()
        var ids = Set<String>()
        func append(_ from: LiveTopologyNode, _ to: LiveTopologyNode, _ label: String?) {
            let id = "\(from.key)->\(to.key)"
            guard from.key != to.key, ids.insert(id).inserted else { return }
            edges.append(.init(id: id, fromKey: from.key, toKey: to.key,
                               kind: from.hostId == to.hostId ? .localDelegate : .crossDevice,
                               status: to.status, label: label))
        }
        let keys = visible.keys.sorted()
        for key in keys {
            guard let child = visible[key] else { continue }
            for parentKey in parents(child, aliases: aliases) {
                guard let parent = visible[parentKey] else { continue }
                if visible[key]?.parentKey == nil { visible[key]?.parentKey = parentKey }
                append(parent, child, child.session.delegateRole)
            }
        }
        // Link follow-ups only after ownership is known, so they cannot invert a parent edge.
        for key in keys {
            guard let from = visible[key] else { continue }
            let collab = from.session.activeCollab
            guard let id = collab?.targetSessionId ?? from.session.targetSessionId,
                  let host = collab?.targetHostId ?? from.session.targetHostId ?? (collab?.scope == "device" ? nil : from.hostId),
                  let to = visible["\(aliases[host] ?? host):\(id)"], !ids.contains("\(to.key)->\(key)") else { continue }
            append(from, to, collab?.role)
        }
        return edges
    }

    /// Key inputs by ControlTarget.id (hub->destination), or by hostId for an already merged catalog.
    static func build(targets: [ControlTarget], sessionsByTarget: [String: [SessionDigest]],
                      agentsByTarget: [String: [AgentInfo]] = [:], scope: LiveMonitorScope = .live,
                      deviceFilter: String? = nil, agentFilter: String? = nil,
                      includeScheduled: Bool = true, hostAliases: [String: String] = [:]) -> LiveTopologySnapshot {
        let routes = ControlTarget.preferredRoutes(targets.filter(\.online))
        let physicalIDs = Set(routes.map(\.hostId))
        let aliases = hostAliases.filter { !physicalIDs.contains($0.key) && physicalIDs.contains($0.value) }
        var pool = [String: LiveTopologyNode]()
        var dates = [String: Date]()
        for route in routes {
            let sessions = sessionsByTarget[route.id] ?? sessionsByTarget[route.hostId] ?? []
            let agents = agentsByTarget[route.id] ?? agentsByTarget[route.hostId] ?? []
            let names = Dictionary(agents.map { ($0.id, $0.name) }, uniquingKeysWith: { _, new in new })
            let scheduled = Set(SessionDigest.partitionBySchedule(sessions).scheduled.map(\.id))
            for s in sessions where s.archived != true && s.origin != "bot" {
                let title = s.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isScheduled = scheduled.contains(s.id)
                guard !title.hasPrefix("[个人 Agent 身份]"), !title.hasPrefix("[数字员工身份]"),
                      includeScheduled || !isScheduled else { continue }
                let n = node(s, on: route, agent: names[s.agentId], scheduled: isScheduled)
                let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: s.updatedAt.contains(".")).parse(s.updatedAt)
                if let old = pool[n.key], (dates[n.key] ?? .distantPast, old.updatedAt) > (date ?? .distantPast, s.updatedAt) { continue }
                pool[n.key] = n
                dates[n.key] = date
            }
        }
        func recent(_ a: LiveTopologyNode, _ b: LiveTopologyNode) -> Bool {
            let lhs = dates[a.key] ?? .distantPast, rhs = dates[b.key] ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            if lhs == .distantPast && a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.key < b.key
        }
        func priority(_ a: LiveTopologyNode, _ b: LiveTopologyNode) -> Bool {
            a.status == b.status ? recent(a, b) : a.status.priority < b.status.priority
        }
        var selected = pool.filter { $0.value.running || $0.value.waitingCount > 0 }
        let liveCount = selected.count
        let fallback = scope == .live && liveCount == 0
        let liveOnly = scope == .live && !fallback
        if !liveOnly {
            let inactive = pool.values.filter { selected[$0.key] == nil }
            for item in inactive.sorted(by: recent).prefix(8) { selected[item.key] = item }
        }
        var frontier = Array(selected.values)
        for _ in 0..<(liveOnly ? 4 : 1) {
            let keys = frontier.flatMap { parents($0, aliases: aliases) }
            frontier.removeAll(keepingCapacity: true)
            for key in keys where selected[key] == nil {
                guard var parent = pool[key] else { continue }
                parent.contextParent = true
                selected[key] = parent
                frontier.append(parent)
            }
            if frontier.isEmpty { break }
        }
        var hosts = [String: LiveTopologySnapshot.Device]()
        var agents = [String: LiveTopologySnapshot.Agent]()
        var visible = [String: LiveTopologyNode]()
        for n in selected.values.sorted(by: priority) {
            hosts[n.hostId, default: .init(hostId: n.hostId, hostName: n.hostName, platform: n.platform)].count += 1
            agents[n.agentId, default: .init(agentId: n.agentId, agentLabel: n.agentLabel)].count += 1
            if let deviceFilter, deviceFilter != "all", deviceFilter != n.hostId { continue }
            if let agentFilter, agentFilter != "all", agentFilter != n.agentId { continue }
            visible[n.key] = n
        }
        let edges = link(&visible, aliases: aliases)
        let byHost = Dictionary(grouping: visible.values, by: \.hostId)
        let devices = routes.compactMap { route -> LiveTopologyDeviceGroup? in
            guard let nodes = byHost[route.hostId]?.sorted(by: priority) else { return nil }
            let local = nodes.contains { node in node.parentKey.flatMap { visible[$0]?.hostId } == route.hostId }
            return .init(hostId: route.hostId, viaHostId: route.viaHostId, hostName: route.name, platform: route.platform,
                         transportLabel: route.transportLabel, online: route.online, latencyMs: route.latencyMs, nodes: nodes,
                         runningCount: nodes.filter { $0.status == .running }.count, waitingCount: nodes.filter { $0.status == .waiting }.count,
                         errorCount: nodes.filter { $0.status == .error }.count, doneCount: nodes.filter { $0.status == .done }.count,
                         hasLocalHierarchy: local)
        }.sorted { priority($0.nodes[0], $1.nodes[0]) }
        return .init(devices: devices, nodes: devices.flatMap(\.nodes), edges: edges,
                     runningCount: devices.reduce(0) { $0 + $1.runningCount }, waitingCount: devices.reduce(0) { $0 + $1.waitingCount },
                     activeDeviceCount: devices.filter { $0.runningCount + $0.waitingCount > 0 }.count,
                     availableDevices: hosts.values.sorted { $0.id < $1.id }, availableAgents: agents.values.sorted { $0.id < $1.id },
                     fallbackToRecent: fallback, liveTotalBeforeFilters: liveCount)
    }
}

@MainActor extension AppModel {
    func liveTopologySnapshot(scope: LiveMonitorScope = .live, deviceFilter: String? = nil, agentFilter: String? = nil,
                              includeScheduled: Bool = true) -> LiveTopologySnapshot {
        let targets = controlTargets
        var sessionsByTarget = [String: [SessionDigest]](), agents = [String: [AgentInfo]]()
        var aliases = [String: String]()
        for t in targets {
            if let deviceId = collaborationDeviceId(for: t) { aliases[deviceId] = t.hostId }
            sessionsByTarget[t.id] = sessions(hostId: t.hostId, viaHostId: t.viaHostId)
            agents[t.id] = agentsResponse(hostId: t.hostId, viaHostId: t.viaHostId)?.agents
        }
        return LiveTopologyEngine.build(targets: targets, sessionsByTarget: sessionsByTarget, agentsByTarget: agents,
                                        scope: scope, deviceFilter: deviceFilter, agentFilter: agentFilter,
                                        includeScheduled: includeScheduled, hostAliases: aliases)
    }
}
