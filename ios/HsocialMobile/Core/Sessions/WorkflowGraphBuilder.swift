import Foundation

// Equivalent to desktop's CollabHostContext. On iOS every real host (including
// the orchestrator) keeps its physical id and the grant of its preferred route.
struct WorkflowHost {
    let hostId: String
    var deviceId: String? = nil
    var name: String = ""
    var platform: String? = nil
    var headless: Bool? = nil
    var transportLabel: String? = nil
    var online = true
    var grant: PermissionMode = .readonly
    var revoked = false
}

struct CollabHostContext {
    var executionHostId = "local"
    var localHost: WorkflowHost? = nil
    var remotePeers: [WorkflowHost] = []
    var localSessions: [SessionDigest] = []
    var localRunningIds: Set<String>? = nil
    var peerSessionsByHost: [String: [SessionDigest]] = [:]
    var peerRunningIdsByHost: [String: Set<String>] = [:]

    fileprivate func resolve(_ raw: String?) -> String? {
        guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        if id == "local" || id == localHost?.hostId { return "local" }
        return remotePeers.first { !$0.revoked && ($0.hostId == id || $0.deviceId == id) }?.hostId
    }

    fileprivate func host(_ id: String, fallback: CollabHostRef? = nil) -> WorkflowHost {
        var host = id == "local" ? localHost ?? WorkflowHost(hostId: "local", name: "本机", transportLabel: "本机", grant: .full)
            : remotePeers.first { !$0.revoked && ($0.hostId == id || $0.deviceId == id) } ?? WorkflowHost(hostId: id, online: false)
        if host.name.isEmpty { host.name = fallback?.hostName ?? id }
        host.platform = host.platform ?? fallback?.platform
        host.headless = host.headless ?? fallback?.headless
        host.transportLabel = host.online ? host.transportLabel ?? (id == "local" ? "本机" : "远端") : "离线"
        return host
    }

    fileprivate func sessions(_ id: String) -> [SessionDigest] {
        id == "local" ? localSessions : peerSessionsByHost[id] ?? []
    }

    fileprivate func running(_ host: String, _ id: String?, _ summary: SessionDigest?) -> Bool {
        guard let id else { return false }
        let live = host == "local" ? localRunningIds : peerRunningIdsByHost[host]
        return live?.contains(id) ?? summary?.running ?? false
    }
}

enum WorkflowNodeStatus: String { case idle, running, waiting, done, error, offline }
enum WorkflowVisualStatus: String, CaseIterable { case waiting, running, error, queued, done, offline }

struct WorkflowNode: Identifiable, Hashable {
    var id: String { key }
    let key: String
    let kind: String
    let scope: String
    let hostId: String
    let hostName: String
    let platform: String?
    let headless: Bool?
    let transportLabel: String?
    let sessionId: String?
    let agentId: String
    var agentLabel: String { CollabMeta.shortAgentName(agentId) }
    var modelId: String?
    var effort: String?
    var modelLabel: String? { WorkflowGraphBuilder.modelLabel(modelId, effort) }
    var title: String
    var role: String?
    var status: WorkflowNodeStatus
    var startedAt: String?
    var durationMs: Double?
    var turnCount: Int?
    let online: Bool
    var owned: Bool
    let native: Bool
    let toolEntryId: String?
    let readOnlyReason: String?
    var canFollowUp: Bool { kind == "worker" && readOnlyReason == nil }
    var canStop: Bool { canFollowUp }
    var canArchive: Bool { canFollowUp && owned }
    var visualStatus: WorkflowVisualStatus {
        guard online else { return .offline }
        switch status {
        case .idle: return .queued
        case .running: return sessionId != nil || native ? .running : .queued
        case .waiting: return .waiting
        case .done: return .done
        case .error: return .error
        case .offline: return .offline
        }
    }
}

struct WorkflowJoinNode: Hashable {
    let label: String
    let summary: String
    let status: WorkflowNodeStatus
}

struct WorkflowGraphSnapshot: Hashable {
    let root: WorkflowNode
    let workers: [WorkflowNode]
    let join: WorkflowJoinNode?
    let runningCount, waitingCount, errorCount, doneCount, offlineCount: Int
    var hasMultiDevice: Bool { workers.contains { $0.scope == "device" } }
    var hasMultiAgent: Bool { !workers.isEmpty }
}

struct WorkflowPartitionResult {
    let counts: [String: Int]
    let localCount, deviceCount: Int
    let filtered, visible, foldedDone: [WorkflowNode]
}

struct WorkflowHostGroup: Identifiable, Hashable {
    let id: String
    let hostId: String
    let hostName: String
    let platform: String?
    let headless: Bool?
    let transportLabel: String?
    let scope: String
    let workers: [WorkflowNode]
    let runningCount: Int
    let waitingCount: Int
    let errorCount: Int
    let queuedCount: Int
    let doneCount: Int
    let offlineCount: Int
    let aggregateStatus: WorkflowVisualStatus
    let converged: Bool
}

struct WorkflowHostGroupPartition: Identifiable, Hashable {
    var id: String { group.id }
    let group: WorkflowHostGroup
    let visible: [WorkflowNode]
    let foldedDone: [WorkflowNode]
}

enum WorkflowGraphBuilder {
    static func collectAncestorSessionKeys(session: SessionDetail, hostCtx: CollabHostContext) -> Set<String> {
        var keys = Set<String>(), queue: [(String, String)] = []
        func enqueue(_ host: String?, _ id: String?) {
            guard let host, let id, !id.isEmpty, keys.insert("\(host):\(id)").inserted else { return }
            queue.append((host, id))
        }
        func parents(_ host: String, _ parent: String?, _ origin: RemoteOriginRef?) {
            enqueue(host, parent)
            enqueue(hostCtx.resolve(origin?.hostId), origin?.sessionId)
        }
        parents(hostCtx.executionHostId, session.parentSessionId, session.remoteOrigin)
        var index = 0
        while index < queue.count && index < 32 {
            let (host, id) = queue[index]
            index += 1
            if let s = hostCtx.sessions(host).first(where: { $0.id == id }) {
                parents(host, s.parentSessionId, s.remoteOrigin)
            }
        }
        return keys
    }

    private static func isDispatch(_ event: CollabMeta) -> Bool {
        event.action == "start_session" || event.action == "send_message"
    }

    static func isAcceptedDispatchEvent(_ event: CollabMeta) -> Bool {
        guard isDispatch(event) else { return false }
        if event.dispatchAccepted == true { return true }
        if event.status == "error" { return event.targetStatus?.isEmpty == false }
        return event.action != "send_message" || event.status == "done"
    }

    static func isOwnedChildSession(parentSession: SessionDetail, targetHostId: String, targetSessionId: String?,
                                    summary: SessionDigest?, hostCtx: CollabHostContext) -> Bool {
        guard let summary, !summary.id.isEmpty, summary.id == targetSessionId else { return false }
        if targetHostId == hostCtx.executionHostId { return summary.parentSessionId == parentSession.id }
        return summary.remoteOrigin?.sessionId == parentSession.id && hostCtx.resolve(summary.remoteOrigin?.hostId) == hostCtx.executionHostId
    }

    fileprivate static func modelLabel(_ modelId: String?, _ effort: String?) -> String? {
        guard var base = modelId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !["", "default", "inherit"].contains(base.lowercased()) else { return nil }
        if !base.hasSuffix("/"), let short = base.split(separator: "/").last { base = String(short) }
        var level = effort?.lowercased() ?? ""
        if let suffix = base.range(of: #"(?i)\((low|medium|high|xhigh|max|default)\)$"#, options: .regularExpression) {
            if level.isEmpty { level = base[suffix].dropFirst().dropLast().lowercased() }
            base = base[..<suffix.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        let names = ["gemini-4-neon": "Gemini Neon", "gemini-4-hydrogen": "Gemini Hydrogen", "gemini-4-carbon": "Gemini Carbon",
                     "gemini-helium": "Gemini Helium", "gemini-4-helium": "Gemini Helium",
                     "gemini-pro-orchestrator-neon": "Orchestrator Neon", "gemini-pro-orchestrator": "Orchestrator Carbon"]
        let lower = base.lowercased()
        if let name = names[lower] { base = name }
        else if lower.range(of: #"^claude-(opus|sonnet|haiku)-\d+(-\d+)?$"#, options: .regularExpression) != nil {
            let parts = lower.split(separator: "-")
            base = "Claude \(parts[1].capitalized) \(parts.dropFirst(2).joined(separator: "."))"
        } else if ["opus", "sonnet", "haiku"].contains(lower) { base = "Claude \(lower.capitalized)" }
        else if base.count > 26 { base = String(base.prefix(25)) + "…" }
        let tag = ["low": "Low", "medium": "Med", "high": "High", "xhigh": "XHigh", "max": "Max"][level]
        return base + (tag.map { " · \($0)" } ?? "")
    }

    private static func stamp(_ value: String?) -> Double? {
        guard let value, let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value) else { return nil }
        return (date.timeIntervalSince1970 * 1000).rounded()
    }

    private static func target(_ event: CollabMeta, _ ctx: CollabHostContext) -> (host: String, id: String?) {
        guard event.isDevice else {
            return (ctx.executionHostId, event.targetSessionId?.isEmpty == false ? event.targetSessionId : nil)
        }
        let host = ctx.resolve(event.targetHost?.hostId) ?? event.targetHost?.hostId ?? ctx.executionHostId
        if let id = event.targetSessionId, !id.isEmpty { return (host, id) }
        guard event.action == "start_session", ctx.resolve(event.targetHost?.hostId) != nil else { return (host, nil) }
        let source = ctx.resolve(event.sourceHost.hostId)
        let match = ctx.sessions(host).first { s in
            guard let origin = s.remoteOrigin, origin.collabId == event.id else { return false }
            return origin.hostId.isEmpty || event.sourceHost.hostId.isEmpty || origin.hostId == event.sourceHost.hostId ||
                (source != nil && ctx.resolve(origin.hostId) == source)
        }
        return (host, match?.id)
    }

    // Only count the most recent turn. Independent polls do not extend a completed run,
    // and overlapping network requests contribute the union of their time intervals.
    private static func timing(_ events: [CollabMeta], primary: CollabMeta) -> (String, Double?) {
        let dispatch = events.lastIndex(where: isDispatch)
        let cycle = events[(dispatch ?? 0)...]
        var start = cycle.first?.startedAt ?? primary.startedAt
        var earliest = stamp(start), finish: Double?, previous: String?
        var intervals: [(Double, Double)] = []
        var duration: Double?, broke = false
        func continues(_ time: Double?) -> Bool {
            guard let time, let finish, time > finish else { return true }
            return previous != "idle" && time - finish <= (previous == "running" ? 1_800_000 : 60_000)
        }
        for event in cycle {
            let begin = stamp(event.startedAt), end = stamp(event.finishedAt)
            if dispatch != nil && !isDispatch(event) && !continues(begin) { broke = true; break }
            if let begin, begin < (earliest ?? .infinity) { earliest = begin; start = event.startedAt }
            if let end { finish = max(finish ?? end, end) }
            if let begin, let end, end >= begin { intervals.append((begin, end)) }
            else if let ms = event.durationMs { duration = (duration ?? 0) + ms }
            previous = event.targetStatus ?? previous
        }
        if primary.isRunning {
            if !isDispatch(primary) && (dispatch == nil || broke || !continues(stamp(primary.startedAt))) { start = primary.startedAt }
            return (start, primary.durationMs)
        }
        var through = -Double.infinity
        for (begin, end) in intervals.sorted(by: { $0.0 < $1.0 }) {
            duration = (duration ?? 0) + max(0, end - max(through, begin))
            through = max(end, through)
        }
        if dispatch == nil { return (start, primary.durationMs ?? duration) }
        if let earliest, let finish, finish >= earliest { duration = max(finish - earliest, duration ?? 0) }
        return (start, duration ?? primary.durationMs)
    }

    private struct Lifecycle {
        let key: String
        let event: CollabMeta
        let start: String
        let duration: Double?
        let turns: Int
    }

    private static func timeline(_ events: [CollabMeta], _ ctx: CollabHostContext) -> [Lifecycle] {
        var order: [String] = [], buckets: [String: [CollabMeta]] = [:]
        for event in events where event.isSessionAction {
            let key: String
            if event.native == true { key = "\(event.scope):local:native:\(event.id)" }
            else {
                let (host, id) = target(event, ctx)
                let destination = event.isDevice ? host : "local"
                let suffix = id.map { "session:\($0)" } ?? "pending:\(event.id)"
                key = "\(event.scope):\(destination):\(suffix)"
            }
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(event)
        }
        return order.compactMap { key in
            guard let group = buckets[key], var primary = group.first else { return nil }
            var latest = -Double.infinity
            for event in group {
                let date = stamp(event.finishedAt ?? event.startedAt) ?? -.infinity
                if event.isRunning || (!primary.isRunning && date >= latest) { primary = event; latest = date }
            }
            let (start, duration) = timing(group, primary: primary)
            if primary.targetModelId == nil { primary.targetEffort = nil }
            for event in group.reversed() {
                primary.role = primary.role ?? event.role
                primary.targetTitle = primary.targetTitle ?? event.targetTitle
                primary.targetAgentId = primary.targetAgentId ?? event.targetAgentId
                primary.targetModelId = primary.targetModelId ?? event.targetModelId
                if primary.targetModelId != nil && primary.targetModelId == event.targetModelId {
                    primary.targetEffort = primary.targetEffort ?? event.targetEffort
                }
                primary.targetSessionId = primary.targetSessionId ?? event.targetSessionId
                primary.targetHost = primary.targetHost ?? event.targetHost
            }
            return Lifecycle(key: key, event: primary, start: start, duration: duration, turns: group.filter(isAcceptedDispatchEvent).count)
        }
    }

    static func buildSessionWorkflowGraph(session: SessionDetail, childSessions: [SessionDigest],
                                          hostCtx ctx: CollabHostContext, parentRunning: Bool = false) -> WorkflowGraphSnapshot {
        let hostId = ctx.executionHostId, rootHost = ctx.host(hostId)
        let selfKey = "\(hostId):\(session.id)"
        let excluded = collectAncestorSessionKeys(session: session, hostCtx: ctx).union([selfKey])
        var workers: [WorkflowNode] = [], indices: [String: Int] = [:]
        var stamps: [String: Double] = [:], fresherIdle = Set<String>()

        func upsert(_ value: WorkflowNode, authoritative: Bool = false) {
            guard let index = indices[value.key] else {
                indices[value.key] = workers.count
                workers.append(value)
                return
            }
            var node = value
            let old = workers[index]
            let priority: [WorkflowNodeStatus] = [.offline, .idle, .done, .error, .running, .waiting]
            if !authoritative && (priority.firstIndex(of: old.status) ?? 0) > (priority.firstIndex(of: node.status) ?? 0) {
                node.status = old.status
            }
            node.role = node.role ?? old.role
            if node.title.isEmpty { node.title = old.title }
            if node.modelId?.isEmpty != false { node.modelId = old.modelId; node.effort = old.effort }
            node.owned = node.owned || old.owned
            node.startedAt = old.startedAt ?? node.startedAt
            node.durationMs = node.durationMs ?? old.durationMs
            if let oldTurns = old.turnCount { node.turnCount = max(node.turnCount ?? 0, oldTurns) }
            workers[index] = node
        }

        func worker(key: String, host: String, meta: WorkflowHost, id: String?, summary: SessionDigest?,
                    lifecycle: Lifecycle? = nil, owned: Bool, running: Bool, started: String) -> WorkflowNode {
            let event = lifecycle?.event, native = event?.native == true
            let agent = event?.targetAgentId ?? summary?.agentId ?? (native ? session.agentId : "codex")
            let hasModel = summary?.modelId.isEmpty == false
            let model = hasModel ? summary?.modelId : event?.targetModelId
            let effort = hasModel ? summary?.effort : (native && model == nil ? nil : event?.targetEffort)
            let waiting = summary?.needsYou == true || (summary?.pendingCount ?? 0) > 0
            let failed = event?.isError == true || (summary?.failed ?? (summary?.tone == .failed))
            let status: WorkflowNodeStatus = !meta.online ? .offline : waiting ? .waiting : running ? .running : failed ? .error : .done
            let reason: String?
            if native { reason = "由代理内置子代理执行（仅观测状态）。如需实时查看过程、中断与追问，可点击「委派」改由工作台统一托管。" }
            else if id == nil { reason = "子会话正在建立中…" }
            else if !meta.online { reason = "该设备当前离线，重连后即可直接追问。" }
            else if meta.grant == .readonly { reason = "该设备授权为只读模式，暂不可直接追问。" }
            else { reason = nil }
            let turns = lifecycle?.turns ?? 0
            let title = event?.targetTitle ?? summary?.title ?? event?.role ?? (native ? "内置子代理" : CollabMeta.shortAgentName(agent))
            return WorkflowNode(key: key, kind: "worker", scope: host == hostId ? "local" : "device", hostId: host,
                hostName: meta.name, platform: meta.platform, headless: meta.headless, transportLabel: meta.transportLabel,
                sessionId: id, agentId: agent, modelId: model, effort: effort, title: title, role: event?.role ?? summary?.delegateRole,
                status: status, startedAt: started, durationMs: lifecycle?.duration, turnCount: native ? 1 : turns > 0 ? turns : nil,
                online: meta.online, owned: owned, native: native, toolEntryId: native ? event?.toolEntryId : nil, readOnlyReason: reason)
        }

        for item in timeline(session.collabs ?? [], ctx) {
            let event = item.event
            if event.native == true {
                upsert(worker(key: "native:\(event.id)", host: hostId, meta: rootHost, id: nil, summary: nil, lifecycle: item,
                              owned: false, running: event.isRunning || event.targetStatus == "running", started: item.start))
                continue
            }
            let (host, id) = target(event, ctx)
            let key = id.map { "\(host):\($0)" } ?? "pending:\(item.key)"
            guard !excluded.contains(key) else { continue }
            let summary = ctx.sessions(host).first { $0.id == id }
            let live = ctx.running(host, id, summary)
            guard summary?.archived != true || live else { continue }
            let owned = isOwnedChildSession(parentSession: session, targetHostId: host, targetSessionId: id, summary: summary, hostCtx: ctx)
            guard item.turns > 0 || owned else { continue }
            let meta = ctx.host(host, fallback: event.targetHost)
            let date = stamp(event.finishedAt ?? item.start)
            let fresh = stamp(summary?.updatedAt).map { (date ?? -.infinity) >= $0 } ?? true
            let idle = !event.isRunning && event.targetStatus == "idle"
            let running = event.isRunning || (fresh && event.targetStatus == "running") || (live && !(idle && fresh))
            if let date { stamps[key] = max(stamps[key] ?? date, date) }
            if idle { fresherIdle.insert(key) } else if running && meta.online { fresherIdle.remove(key) }
            let start = item.turns > 0 || event.isRunning ? item.start : summary?.createdAt ?? item.start
            upsert(worker(key: key, host: host, meta: meta, id: id, summary: summary, lifecycle: item,
                          owned: owned, running: running, started: start))
        }

        // Recover children after timeline rotation. A matching id alone never establishes ownership.
        func appendChildren(_ children: [SessionDigest], host: String) {
            let meta = ctx.host(host), local = host == hostId
            for child in children.sorted(by: { $0.createdAt < $1.createdAt }) where child.archived != true {
                let key = "\(host):\(child.id)"
                guard !excluded.contains(key), local || indices[key] == nil,
                      isOwnedChildSession(parentSession: session, targetHostId: host, targetSessionId: child.id,
                                          summary: child, hostCtx: ctx) else { continue }
                let old = indices[key].map { workers[$0] }
                let last = stamps[key] ?? stamp(old?.startedAt)
                let fresh = last.map { $0 >= (stamp(child.updatedAt) ?? -.infinity) } ?? false
                let running = !(fresh && fresherIdle.contains(key)) &&
                    (ctx.running(host, child.id, child) || (fresh && old?.status == .running))
                upsert(worker(key: key, host: host, meta: meta, id: child.id, summary: child, owned: true,
                              running: running, started: child.createdAt), authoritative: local)
            }
        }
        if hostId != "local" { appendChildren(ctx.localSessions, host: "local") }
        var visited = Set<String>()
        for host in ctx.remotePeers.map(\.hostId) + ctx.peerSessionsByHost.keys.sorted() where host != hostId && visited.insert(host).inserted {
            appendChildren(ctx.sessions(host), host: host)
        }
        appendChildren(childSessions, host: hostId)

        let root = WorkflowNode(key: selfKey, kind: "orchestrator", scope: "local", hostId: hostId,
            hostName: rootHost.name, platform: rootHost.platform, headless: rootHost.headless, transportLabel: rootHost.transportLabel,
            sessionId: session.id, agentId: session.agentId, modelId: session.modelId, effort: session.effort, title: session.title,
            role: "主控编排", status: parentRunning ? .running : .done, startedAt: session.createdAt, online: rootHost.online,
            owned: false, native: false, toolEntryId: nil, readOnlyReason: nil)
        let running = workers.filter { $0.status == .running }.count
        let waiting = workers.filter { $0.status == .waiting }.count
        let failed = workers.filter { $0.status == .error }.count
        let offline = workers.filter { !$0.online || $0.status == .offline }.count
        let done = workers.filter { $0.online && $0.status == .done }.count
        let summary: String
        if running > 0 { summary = "等待 \(running) 个运行中节点收敛" }
        else if waiting > 0 { summary = "\(waiting) 个节点等待你确认" }
        else if offline > 0 && done + failed == 0 { summary = "\(offline) 个节点当前离线，状态待同步" }
        else if offline > 0 { summary = "已完成 \(done) 路 · \(offline) 路离线待同步" }
        else { summary = "已聚合 \(workers.count) 路节点结论到主会话" }
        let joinStatus: WorkflowNodeStatus = running > 0 || parentRunning ? .running : waiting > 0 ? .waiting :
            failed > 0 && done == 0 ? .error : offline > 0 ? .offline : .done
        let join = workers.isEmpty ? nil : WorkflowJoinNode(label: "汇总收敛 & 交付输出", summary: summary, status: joinStatus)
        return WorkflowGraphSnapshot(root: root, workers: workers, join: join, runningCount: running,
            waitingCount: waiting, errorCount: failed, doneCount: done, offlineCount: offline)
    }

    static func pickDefaultWorkflowNodeKey(_ workers: [WorkflowNode], currentKey: String? = nil) -> String? {
        if let currentKey, workers.contains(where: { $0.key == currentKey }) { return currentKey }
        return workers.first { $0.status == .waiting }?.key ?? workers.first { $0.status == .running }?.key ??
            workers.last { $0.sessionId != nil }?.key ?? workers.last?.key
    }

    static func partitionWorkflowWorkers(_ workers: [WorkflowNode], statusFilter: String = "all", scopeFilter: String = "all",
                                         query: String = "", collapseDone: Bool = false, selectedKey: String? = nil) -> WorkflowPartitionResult {
        let ranks = Dictionary(uniqueKeysWithValues: WorkflowVisualStatus.allCases.enumerated().map { ($1, $0) })
        var counts = Dictionary(uniqueKeysWithValues: WorkflowVisualStatus.allCases.map { ($0.rawValue, 0) })
        counts["all"] = workers.count
        var local = 0
        for worker in workers {
            counts[worker.visualStatus.rawValue, default: 0] += 1
            if worker.scope == "local" { local += 1 }
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var filtered = workers.filter { node in
            guard statusFilter == "all" || statusFilter == node.visualStatus.rawValue,
                  scopeFilter == "all" || scopeFilter == node.scope else { return false }
            if q.isEmpty { return true }
            return [node.hostName, node.agentLabel, node.title, node.role, node.modelId, node.modelLabel].contains {
                $0?.lowercased().contains(q) == true
            }
        }
        if workers.count > 4 {
            filtered.sort { ranks[$0.visualStatus, default: 0] < ranks[$1.visualStatus, default: 0] }
        }
        var visible = filtered, folded: [WorkflowNode] = []
        if collapseDone && workers.count > 4 && statusFilter != "done" && q.isEmpty {
            visible.removeAll { node in
                guard node.visualStatus == .done && node.key != selectedKey else { return false }
                folded.append(node)
                return true
            }
            while visible.count < 2 && !folded.isEmpty { visible.append(folded.removeFirst()) }
        }
        return WorkflowPartitionResult(counts: counts, localCount: local, deviceCount: workers.count - local,
                                       filtered: filtered, visible: visible, foldedDone: folded)
    }

    private static let visualStatusRank: [WorkflowVisualStatus: Int] = Dictionary(
        uniqueKeysWithValues: WorkflowVisualStatus.allCases.enumerated().map { ($1, $0) }
    )

    static func groupWorkflowWorkersByHost(_ workers: [WorkflowNode]) -> [WorkflowHostGroup] {
        var order: [String] = []
        var buckets: [String: [WorkflowNode]] = [:]
        for worker in workers {
            let scopeKey = worker.scope == "local" ? "local" : "device"
            let groupId = "\(scopeKey):\(worker.hostId)"
            if buckets[groupId] == nil { order.append(groupId) }
            buckets[groupId, default: []].append(worker)
        }

        let indexedGroups: [(index: Int, group: WorkflowHostGroup)] = order.enumerated().compactMap { index, groupId in
            guard let rawWorkers = buckets[groupId], let first = rawWorkers.first else { return nil }
            let sortedWorkers = rawWorkers.enumerated().sorted { lhs, rhs in
                let lr = visualStatusRank[lhs.element.visualStatus] ?? 0
                let rr = visualStatusRank[rhs.element.visualStatus] ?? 0
                return lr != rr ? lr < rr : lhs.offset < rhs.offset
            }.map(\.element)

            var waiting = 0, running = 0, error = 0, queued = 0, done = 0, offline = 0
            for worker in sortedWorkers {
                switch worker.visualStatus {
                case .waiting: waiting += 1
                case .running: running += 1
                case .error: error += 1
                case .queued: queued += 1
                case .done: done += 1
                case .offline: offline += 1
                }
            }

            let aggregate: WorkflowVisualStatus = waiting > 0 ? .waiting
                : running > 0 ? .running
                : error > 0 ? .error
                : queued > 0 ? .queued
                : done > 0 ? .done
                : .offline
            let hostName = sortedWorkers.first(where: { !$0.hostName.isEmpty })?.hostName ?? first.hostName
            let platform = sortedWorkers.compactMap(\.platform).first
            let headless = sortedWorkers.compactMap(\.headless).first
            let transport = sortedWorkers.first(where: { $0.online && $0.transportLabel?.isEmpty == false })?.transportLabel
                ?? sortedWorkers.compactMap(\.transportLabel).first(where: { !$0.isEmpty })
            let scopeKey = first.scope == "local" ? "local" : "device"
            let group = WorkflowHostGroup(
                id: groupId,
                hostId: first.hostId,
                hostName: hostName,
                platform: platform,
                headless: headless,
                transportLabel: transport,
                scope: scopeKey,
                workers: sortedWorkers,
                runningCount: running,
                waitingCount: waiting,
                errorCount: error,
                queuedCount: queued,
                doneCount: done,
                offlineCount: offline,
                aggregateStatus: aggregate,
                converged: !sortedWorkers.isEmpty && done == sortedWorkers.count
            )
            return (index, group)
        }

        return indexedGroups.sorted { lhs, rhs in
            let lr = visualStatusRank[lhs.group.aggregateStatus] ?? 0
            let rr = visualStatusRank[rhs.group.aggregateStatus] ?? 0
            return lr != rr ? lr < rr : lhs.index < rhs.index
        }.map(\.group)
    }

    static func partitionHostGroupWorkers(_ workers: [WorkflowNode], collapseDone: Bool = false,
                                          selectedKey: String? = nil,
                                          expandedHostIds: Set<String> = []) -> [WorkflowHostGroupPartition] {
        let groups = groupWorkflowWorkersByHost(workers)
        let shouldFold = collapseDone && workers.count > 4
        return groups.map { group in
            guard shouldFold && !expandedHostIds.contains(group.id) else {
                return WorkflowHostGroupPartition(group: group, visible: group.workers, foldedDone: [])
            }
            var visible = group.workers
            var folded: [WorkflowNode] = []
            visible.removeAll { node in
                guard node.visualStatus == .done && node.key != selectedKey else { return false }
                folded.append(node)
                return true
            }
            while visible.count < 2 && !folded.isEmpty {
                visible.append(folded.removeFirst())
            }
            return WorkflowHostGroupPartition(group: group, visible: visible, foldedDone: folded)
        }
    }

    static func shouldUseDirectTopology(groups: [WorkflowHostGroup], workers: [WorkflowNode]) -> Bool {
        groups.count == 1 && !workers.isEmpty && workers.count <= 4
    }
}
