import XCTest
@testable import hsocial

final class WorkflowGraphAndV081Tests: XCTestCase {
    private typealias Builder = WorkflowGraphBuilder
    private let date = "2026-12-30T12:00:00.000Z"
    private let mac = CollabHostRef(hostId: "mac", hostName: "Mac")
    private let remote = CollabHostRef(hostId: "device-b", hostName: "Linux")

    private func detail(_ id: String = "root", parent: String? = nil) -> SessionDetail {
        SessionDetail(id: id, title: id, agentId: "codex", modelId: "m", effort: nil, permissionMode: .full,
                      projectId: "project", projectName: nil, createdAt: date, updatedAt: date, entries: [],
                      retry: nil, queuedPrompts: nil, mcpServerIds: ["tool"], parentSessionId: parent)
    }

    private func digest(_ id: String, parent: String? = "root", running: Bool = false) -> SessionDigest {
        SessionDigest(id: id, title: id, agentId: "codex", modelId: "m", effort: nil, permissionMode: .full,
                      projectId: "project", projectName: nil, createdAt: date, updatedAt: date, entryCount: 0,
                      running: running, tone: .idle, line: "", toolCount: 0, pending: [], parentSessionId: parent)
    }

    private func event(_ id: String, _ target: String?, action: String = "start_session", status: String = "done",
                       device: Bool = false) -> CollabMeta {
        CollabMeta(id: id, scope: device ? "device" : "agent", action: action, direction: "outbound", status: status,
                   sourceHost: mac, targetHost: device ? remote : nil, targetSessionId: target, startedAt: date)
    }

    private func context(_ local: [SessionDigest] = [], _ peers: [SessionDigest] = []) -> CollabHostContext {
        CollabHostContext(localHost: WorkflowHost(hostId: "mac", name: "Mac", grant: .full),
            remotePeers: [WorkflowHost(hostId: "b", deviceId: "device-b", name: "Linux", grant: .confirmWrites)],
            localSessions: local, peerSessionsByHost: ["b": peers])
    }

    func testMixedAncestorCycleAndSameIdOnDifferentHosts() {
        var session = detail(parent: "parent")
        var parent = digest("parent", parent: nil)
        parent.remoteOrigin = RemoteOriginRef(hostId: "device-b", hostName: "Linux", sessionId: "grand")
        let grand = digest("grand", parent: "great")
        var great = digest("great", parent: nil)
        great.remoteOrigin = RemoteOriginRef(hostId: "mac", hostName: "Mac", sessionId: "parent")
        let ctx = context([parent], [grand, great])
        XCTAssertEqual(Builder.collectAncestorSessionKeys(session: session, hostCtx: ctx), ["local:parent", "b:grand", "b:great"])
        session.collabs = [event("a", "parent"), event("b", "grand", device: true), event("c", "great", device: true),
                           event("self", "root"), event("unrelated", "outside", action: "get_session"), event("d", "grand")]
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: [digest("sibling", parent: "parent")], hostCtx: ctx)
        XCTAssertEqual(graph.workers.map(\.key), ["local:grand"])
        XCTAssertFalse(graph.workers[0].owned)
        XCTAssertFalse(graph.workers[0].canArchive)
        XCTAssertTrue(graph.workers[0].canFollowUp)
        XCTAssertTrue(graph.hasMultiAgent)
        XCTAssertFalse(graph.hasMultiDevice)
    }

    func testUnacceptedSendAndRejectedDispatchDoNotClaimNodes() {
        var session = detail()
        var pending = event("send", "other", action: "send_message", status: "running")
        pending.dispatchAccepted = false
        var denied = event("denied", "other2", action: "send_message", status: "error")
        session.collabs = [pending, denied, event("start", "foreign", status: "error"), event("stop", "unrelated", action: "stop_session")]
        let empty = Builder.buildSessionWorkflowGraph(session: session, childSessions: [], hostCtx: context())
        XCTAssertTrue(empty.workers.isEmpty)
        XCTAssertNil(empty.join)
        XCTAssertNil(Builder.pickDefaultWorkflowNodeKey(empty.workers))
        pending.dispatchAccepted = true
        denied.targetStatus = "idle"
        XCTAssertTrue(Builder.isAcceptedDispatchEvent(pending))
        XCTAssertTrue(Builder.isAcceptedDispatchEvent(denied))
        session.collabs = [pending, denied]
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: [], hostCtx: context())
        XCTAssertEqual(graph.workers.map(\.status), [.running, .error])
        XCTAssertEqual(graph.errorCount, 1)
    }

    func testNativeTelemetryNeverClaimsASession() throws {
        var session = detail()
        var native = event("n", "foreign", status: "running")
        XCTAssertNil(try JSONValue.from(native).decode(CollabMeta.self).native)
        native.native = true
        native.targetStatus = "running"
        native.dispatchAccepted = true
        native.toolEntryId = "tool"
        native.targetModelId = "provider/gemini-4-neon"
        native.targetEffort = "xhigh"
        session.collabs = [try JSONValue.from(native).decode(CollabMeta.self)]
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: [], hostCtx: context())
        let node = try XCTUnwrap(graph.workers.first)
        XCTAssertEqual(node.key, "native:n")
        XCTAssertEqual(node.modelLabel, "Gemini Neon · XHigh")
        XCTAssertEqual(node.toolEntryId, "tool")
        XCTAssertTrue(node.native)
        XCTAssertEqual(node.visualStatus, .running)
        XCTAssertNil(node.sessionId)
        XCTAssertFalse(node.canFollowUp || node.canStop || node.canArchive || node.owned)
        XCTAssertNotNil(node.readOnlyReason)
    }

    func testLifecycleFreshestCompletionAndAtomicEffort() throws {
        var session = detail()
        var start = event("a", "child")
        start.role = "review"
        start.targetModelId = "previous"
        start.targetEffort = "high"
        start.targetStatus = "running"
        var follow = event("b", "child", action: "send_message")
        follow.finishedAt = "2026-12-30T12:00:01.000Z"
        follow.targetStatus = "running"
        var stop = event("c", "child", action: "stop_session")
        stop.finishedAt = "2026-12-30T12:00:04Z"
        stop.targetStatus = "idle"
        var latePoll = event("d", "child", action: "get_session")
        latePoll.finishedAt = "2026-12-30T12:00:02Z"
        latePoll.targetStatus = "running"
        session.collabs = [start, follow, stop, latePoll]
        var child = digest("child", running: true)
        child.modelId = "claude-opus-4-6"
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: [child], hostCtx: context([child]))
        XCTAssertEqual(graph.workers.count, 1)
        let worker = try XCTUnwrap(graph.workers.first)
        XCTAssertEqual(worker.status, .done)
        XCTAssertTrue(worker.owned && worker.canFollowUp && worker.canStop && worker.canArchive)
        XCTAssertEqual(worker.turnCount, 2)
        XCTAssertEqual(worker.durationMs, 4000)
        XCTAssertEqual(worker.role, "review")
        XCTAssertNil(worker.effort)
        XCTAssertEqual(worker.modelLabel, "Claude Opus 4.6")
        child.updatedAt = "2026-12-30T12:00:05Z"
        XCTAssertEqual(Builder.buildSessionWorkflowGraph(session: session, childSessions: [child], hostCtx: context([child])).runningCount, 1)
        child.archived = true
        child.running = false
        XCTAssertTrue(Builder.buildSessionWorkflowGraph(session: session, childSessions: [child], hostCtx: context([child])).workers.isEmpty)
    }

    func testRemoteOriginLiveLookupRotationGrantsAndOffline() throws {
        var session = detail()
        var child = digest("remote", parent: nil, running: true)
        child.remoteOrigin = RemoteOriginRef(hostId: "local", hostName: "Mac", sessionId: "root", collabId: "dispatch")
        var foreign = digest("foreign", parent: nil)
        foreign.remoteOrigin = RemoteOriginRef(hostId: "other", hostName: "Other", sessionId: "root", collabId: "dispatch")
        var ctx = context([], [foreign, child])
        session.collabs = [event("dispatch", nil, status: "running", device: true)]
        func graph() -> WorkflowGraphSnapshot { Builder.buildSessionWorkflowGraph(session: session, childSessions: [], hostCtx: ctx) }
        XCTAssertEqual(graph().workers.map(\.key), ["b:remote"])
        XCTAssertTrue(graph().workers.first?.canArchive == true)
        XCTAssertTrue(graph().hasMultiDevice)
        session.collabs = []
        ctx.remotePeers[0].grant = .readonly
        let readOnly = try XCTUnwrap(graph().workers.first)
        XCTAssertTrue(readOnly.owned)
        XCTAssertFalse(readOnly.canFollowUp || readOnly.canStop || readOnly.canArchive)
        XCTAssertNotNil(readOnly.readOnlyReason)
        ctx.remotePeers[0].online = false
        XCTAssertEqual(graph().offlineCount, 1)
        XCTAssertEqual(graph().join?.status, .offline)
        ctx.remotePeers[0].online = true
        ctx.remotePeers[0].revoked = true
        XCTAssertEqual(graph().workers.first?.visualStatus, .offline)
    }

    func testPendingAndPartitionRankFoldAndSelection() throws {
        var session = detail()
        session.collabs = [event("p", nil, status: "running"), event("q", nil, status: "running")]
        var waiting = digest("wait", running: true)
        waiting.questionCount = 1
        var failed = digest("failed")
        failed.failed = true
        var peer = digest("device", parent: nil)
        peer.remoteOrigin = RemoteOriginRef(hostId: "mac", hostName: "Mac", sessionId: "root")
        let children = [digest("done1"), digest("done2"), failed, digest("active", running: true), waiting]
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: children, hostCtx: context(children, [peer]))
        let workers = graph.workers
        XCTAssertEqual(workers.count, 8)
        XCTAssertEqual(graph.waitingCount, 1)
        XCTAssertEqual(graph.join?.status, .running)
        XCTAssertEqual(Builder.pickDefaultWorkflowNodeKey(workers), "local:wait")
        XCTAssertEqual(Builder.pickDefaultWorkflowNodeKey(workers, currentKey: "b:device"), "b:device")
        let partition = Builder.partitionWorkflowWorkers(workers, collapseDone: true, selectedKey: "local:done2")
        XCTAssertEqual(partition.counts["queued"], 2)
        XCTAssertEqual(partition.counts["done"], 3)
        XCTAssertEqual(partition.deviceCount, 1)
        XCTAssertEqual(partition.localCount, 7)
        XCTAssertEqual(partition.visible.map(\.visualStatus), [.waiting, .running, .error, .queued, .queued, .done])
        XCTAssertEqual(partition.foldedDone.map(\.key), ["b:device", "local:done1"])
        XCTAssertEqual(Builder.partitionWorkflowWorkers(workers, query: " LINuX ", collapseDone: true).visible.map(\.key), ["b:device"])
        XCTAssertEqual(Builder.partitionWorkflowWorkers(workers, statusFilter: "done", scopeFilter: "local", collapseDone: true).visible.count, 2)
        let done = (0..<6).map { digest("done\($0)") }
        let allDone = Builder.buildSessionWorkflowGraph(session: detail(), childSessions: done, hostCtx: context(done)).workers
        XCTAssertEqual(Builder.partitionWorkflowWorkers(allDone, collapseDone: true).visible.count, 2)
        let small = Array(workers.prefix(4))
        XCTAssertEqual(Builder.partitionWorkflowWorkers(small, collapseDone: true).visible, small)
    }

    @MainActor
    func testDelegateLimitsContextAndPartialFailureCleanup() async throws {
        var parent = detail()
        parent.entries = try JSONDecoder().decode([SessionEntry].self, from: Data(#"[{"id":"1","kind":"assistant","at":"a","text":"first"},{"id":"2","kind":"assistant","at":"b","text":"latest"}]"#.utf8))
        let request = SubAgentDelegation(hostId: "mac", parentSessionId: parent.id, copies: 5, agentId: "codex",
            modelId: "other", effort: "persistent", delegateRole: "review", prompt: " check ", includeLastContext: true)
        var creates = 0, prompts = 0, deleted: [String] = []
        let result = try await request.run(ceiling: { .confirmWrites }) { method, args in
            XCTAssertEqual(args["expectedHostId"], "mac")
            let id = args["sessionId"]?.string ?? ""
            switch method {
            case "acp.getSession":
                let session = id == parent.id ? parent : self.detail(id, parent: parent.id)
                return .object(["session": .from(session), "running": .bool(id == "child3")])
            case "acp.createSession":
                creates += 1
                XCTAssertEqual(args["parentSessionId"], "root")
                XCTAssertEqual(args["permissionMode"], "confirm_writes")
                XCTAssertEqual(args["projectId"], "project")
                XCTAssertEqual(args["mcpServerIds"], .array(["tool"]))
                XCTAssertEqual(args["origin"], "delegate")
                XCTAssertEqual(args["delegateRole"], .string("review #\(creates)"))
                XCTAssertEqual(args["modelId"], "other")
                XCTAssertEqual(args["effort"], "persistent")
                var child = self.detail("child\(creates)", parent: parent.id)
                child.permissionMode = .confirmWrites
                return .object(["session": .from(child)])
            case "acp.prompt":
                prompts += 1
                XCTAssertEqual(args["permissionMode"], "confirm_writes")
                XCTAssertEqual(args["text"], "check\n\n---\n【来自上游会话「root」的最新结论参考】\nlatest")
                if prompts > 1 { throw RemoteError(code: "offline", message: "offline") }
                return .object(["sessionId": .string(id)])
            case "acp.deleteSession": deleted.append(id); return .object(["ok": true])
            default: XCTFail("Unexpected method"); return .null
            }
        }
        XCTAssertEqual(creates, 3)
        XCTAssertEqual(prompts, 3)
        XCTAssertEqual(deleted, ["child2"])
        XCTAssertEqual(result.created.map(\.id), ["child1"])
        XCTAssertEqual(result.failedCount, 2)
        XCTAssertEqual(result.unconfirmedSessionIds, ["child3"])
    }

    @MainActor
    func testDelegateCannotElevateParentGrantOrCarryUnrequestedContext() async throws {
        let request = SubAgentDelegation(hostId: "mac", parentSessionId: "root", copies: 0, agentId: nil,
            modelId: nil, effort: "auto", delegateRole: nil, prompt: "work", includeLastContext: false)
        var parent = detail(), child = detail("child", parent: "root")
        parent.permissionMode = .readonly
        child.permissionMode = .readonly
        var calls: [String] = []
        let result = try await request.run(ceiling: { .full }) { method, params in
            calls.append(method)
            if method == "acp.getSession" { return .object(["session": .from(parent)]) }
            XCTAssertEqual(params["permissionMode"], "readonly")
            if method == "acp.createSession" {
                XCTAssertEqual(params["effort"], .null)
                return .object(["session": .from(child)])
            }
            XCTAssertEqual(params["text"], "work")
            return .object(["sessionId": "child"])
        }
        XCTAssertEqual(calls, ["acp.getSession", "acp.createSession", "acp.prompt"])
        XCTAssertEqual(result.created.count, 1)
    }

    @MainActor
    func testCancelledAckDoesNotRemovePinnedChild() async throws {
        let request = SubAgentDelegation(hostId: "mac", parentSessionId: "root", copies: 1, agentId: nil,
            modelId: nil, effort: nil, delegateRole: nil, prompt: "work", includeLastContext: false)
        var child = detail("child", parent: "root")
        let result = try await request.run(ceiling: { .full }) { method, args in
            switch method {
            case "acp.getSession":
                if args["sessionId"] == "root" { return .object(["session": .from(self.detail())]) }
                child.pinned = true
                return .object(["session": .from(child), "running": false])
            case "acp.createSession": return .object(["session": .from(child)])
            case "acp.prompt": return .object(["ok": true, "sessionId": "child", "running": false, "cancelled": true])
            default: XCTFail("Pinned session should be retained"); return .null
            }
        }
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(result.unconfirmedSessionIds, ["child"])
        XCTAssertTrue(result.created.isEmpty)
    }

    @MainActor
    func testAppGraphUsesDeviceAliasesAndKeepsArchivedState() throws {
        let model = AppModel(savedHosts: [CoreFixture.host("hub")])
        let runtime = try XCTUnwrap(model.runtime("hub"))
        var child = detail("child", parent: "root")
        child.archived = true
        let digest = runtime.makeDigest(from: child, running: false)
        XCTAssertTrue(digest.archived == true)
        var parent = detail()
        var selfReference = event("self", "root", device: true)
        selfReference.targetHost = CollabHostRef(hostId: NoiseHandshake.deviceId(for: runtime.host.hostStatic), hostName: "Mac")
        parent.collabs = [selfReference]
        XCTAssertTrue(model.workflowGraph(hostId: "hub", session: parent).workers.isEmpty)
    }

    func testNextDayProbeDoesNotExtendCompletedTurn() throws {
        var session = detail()
        var start = event("a", "child")
        start.targetStatus = "idle"
        start.finishedAt = "2026-12-30T12:00:01Z"
        let poll = CollabMeta(id: "poll", scope: "agent", action: "get_session", direction: "outbound", status: "done",
            sourceHost: mac, targetSessionId: "child", startedAt: "2026-12-31T12:00:00Z", finishedAt: "2026-12-31T12:00:10Z")
        session.collabs = [start, poll]
        let graph = Builder.buildSessionWorkflowGraph(session: session, childSessions: [], hostCtx: context())
        XCTAssertEqual(graph.workers.first?.durationMs, 1000)
        XCTAssertEqual(graph.workers.first?.turnCount, 1)
    }

    @MainActor
    func testDaemonWithoutParentSupportCleansUpAndStopsBatch() async throws {
        let request = SubAgentDelegation(hostId: "daemon", parentSessionId: "root", copies: 3, agentId: nil,
            modelId: nil, effort: nil, delegateRole: nil, prompt: "work", includeLastContext: false)
        let unlinked = detail("unlinked")
        var methods: [String] = []
        let result = try await request.run(ceiling: { .full }) { method, args in
            methods.append(method)
            if method == "acp.deleteSession" {
                XCTAssertEqual(args["sessionId"], "unlinked")
                return .object(["ok": true])
            }
            let session = args["sessionId"] == "root" ? self.detail() : unlinked
            return .object(["session": .from(session), "running": false])
        }
        XCTAssertEqual(methods, ["acp.getSession", "acp.createSession", "acp.getSession", "acp.deleteSession"])
        XCTAssertEqual(result.failedCount, 3)
        XCTAssertTrue(result.unconfirmedSessionIds.isEmpty)
    }

    private func makeWorker(key: String, scope: String = "local", hostId: String = "local", hostName: String = "Mac",
                            platform: String? = "darwin", headless: Bool? = false, transportLabel: String? = "本机",
                            status: WorkflowNodeStatus = .done, sessionId: String? = "sid", online: Bool = true,
                            native: Bool = false) -> WorkflowNode {
        WorkflowNode(
            key: key, kind: "worker", scope: scope, hostId: hostId, hostName: hostName,
            platform: platform, headless: headless, transportLabel: transportLabel,
            sessionId: sessionId, agentId: "codex", modelId: "m", effort: nil,
            title: key, role: key, status: status, startedAt: date, durationMs: nil, turnCount: 1,
            online: online, owned: true, native: native, toolEntryId: nil, readOnlyReason: nil
        )
    }

    func testGroupWorkflowWorkersByHostUrgencyOrderingAndConvergence() throws {
        let workers: [WorkflowNode] = [
            makeWorker(key: "off:1", scope: "device", hostId: "off", hostName: "Offline Box", platform: "linux", headless: true, transportLabel: "离线", status: .offline, online: false),
            makeWorker(key: "doneA:1", scope: "device", hostId: "done-a", hostName: "Done Alpha", platform: "win32", transportLabel: "LAN", status: .done),
            makeWorker(key: "doneB:1", scope: "device", hostId: "done-b", hostName: "Done Beta", platform: "linux", headless: true, transportLabel: "Relay", status: .done),
            makeWorker(key: "mixed:done", scope: "device", hostId: "mixed", hostName: "Mixed Node", platform: "linux", headless: true, transportLabel: "LAN", status: .done),
            makeWorker(key: "mixed:off", scope: "device", hostId: "mixed", hostName: "Mixed Node", platform: "linux", headless: true, transportLabel: "离线", status: .offline, online: false),
            makeWorker(key: "queued:1", scope: "device", hostId: "q", hostName: "Queued Host", status: .running, sessionId: nil),
            makeWorker(key: "err:1", scope: "device", hostId: "err", hostName: "Error Host", status: .error),
            makeWorker(key: "run:done", scope: "local", hostId: "mac", hostName: "MacBook Pro", status: .done),
            makeWorker(key: "run:active", scope: "local", hostId: "mac", hostName: "MacBook Pro", status: .running),
            makeWorker(key: "wait:done", scope: "device", hostId: "win", hostName: "Windows Lab", platform: "win32", transportLabel: "LAN 8ms", status: .done),
            makeWorker(key: "wait:1", scope: "device", hostId: "win", hostName: "Windows Lab", platform: "win32", transportLabel: "LAN 8ms", status: .waiting),
        ]

        let groups = Builder.groupWorkflowWorkersByHost(workers)
        // Expected urgency order: waiting > running > error > queued > done (preserving original order: done-a, done-b, mixed) > offline
        XCTAssertEqual(groups.map(\.id), [
            "device:win",
            "local:mac",
            "device:err",
            "device:q",
            "device:done-a",
            "device:done-b",
            "device:mixed",
            "device:off",
        ])

        let win = try XCTUnwrap(groups.first { $0.id == "device:win" })
        XCTAssertEqual(win.aggregateStatus, .waiting)
        XCTAssertEqual(win.waitingCount, 1)
        XCTAssertEqual(win.doneCount, 1)
        XCTAssertFalse(win.converged)
        XCTAssertEqual(win.workers.map(\.key), ["wait:1", "wait:done"])
        XCTAssertEqual(win.transportLabel, "LAN 8ms")

        let macGroup = try XCTUnwrap(groups.first { $0.id == "local:mac" })
        XCTAssertEqual(macGroup.aggregateStatus, .running)
        XCTAssertEqual(macGroup.runningCount, 1)
        XCTAssertEqual(macGroup.doneCount, 1)
        XCTAssertFalse(macGroup.converged)
        XCTAssertEqual(macGroup.workers.map(\.key), ["run:active", "run:done"])

        let doneA = try XCTUnwrap(groups.first { $0.id == "device:done-a" })
        XCTAssertEqual(doneA.aggregateStatus, .done)
        XCTAssertTrue(doneA.converged)

        // Mixed done + offline has aggregateStatus == .done (done outranks offline),
        // yet converged MUST be false because not every worker is done.
        let mixed = try XCTUnwrap(groups.first { $0.id == "device:mixed" })
        XCTAssertEqual(mixed.aggregateStatus, .done)
        XCTAssertEqual(mixed.doneCount, 1)
        XCTAssertEqual(mixed.offlineCount, 1)
        XCTAssertFalse(mixed.converged)
        XCTAssertEqual(mixed.transportLabel, "LAN")
    }

    func testPartitionHostGroupWorkersPerHostCollapseSelectionAndExpansion() throws {
        // <= 4 workers never fold even when collapseDone is true
        let small = (1...4).map { makeWorker(key: "local:d\($0)", status: .done) }
        let smallPartitions = Builder.partitionHostGroupWorkers(small, collapseDone: true, selectedKey: nil, expandedHostIds: [])
        XCTAssertEqual(smallPartitions.count, 1)
        XCTAssertEqual(smallPartitions[0].visible.count, 4)
        XCTAssertTrue(smallPartitions[0].foldedDone.isEmpty)

        // Single host with 6 done workers retains selected done node + at least 2 cards total
        let singleHostDone = (1...6).map { makeWorker(key: "local:d\($0)", status: .done) }
        let singleCollapsed = Builder.partitionHostGroupWorkers(singleHostDone, collapseDone: true, selectedKey: "local:d5", expandedHostIds: [])
        XCTAssertEqual(singleCollapsed.count, 1)
        XCTAssertEqual(singleCollapsed[0].visible.count, 2)
        XCTAssertTrue(singleCollapsed[0].visible.contains { $0.key == "local:d5" })
        XCTAssertEqual(singleCollapsed[0].foldedDone.count, 4)
        XCTAssertFalse(singleCollapsed[0].foldedDone.contains { $0.key == "local:d5" })

        // Multi-host: Host A (active + done) and Host B (all done) collapse independently;
        // Host B keeps 2 done cards so the device group never disappears.
        let multiHost: [WorkflowNode] = [
            makeWorker(key: "local:w1", scope: "local", hostId: "mac", hostName: "Mac", status: .waiting),
            makeWorker(key: "local:r1", scope: "local", hostId: "mac", hostName: "Mac", status: .running),
            makeWorker(key: "local:d1", scope: "local", hostId: "mac", hostName: "Mac", status: .done),
            makeWorker(key: "local:d2", scope: "local", hostId: "mac", hostName: "Mac", status: .done),
            makeWorker(key: "local:d3", scope: "local", hostId: "mac", hostName: "Mac", status: .done),
            makeWorker(key: "b:d1", scope: "device", hostId: "b", hostName: "Linux", status: .done),
            makeWorker(key: "b:d2", scope: "device", hostId: "b", hostName: "Linux", status: .done),
            makeWorker(key: "b:d3", scope: "device", hostId: "b", hostName: "Linux", status: .done),
            makeWorker(key: "b:d4", scope: "device", hostId: "b", hostName: "Linux", status: .done),
        ]

        let collapsed = Builder.partitionHostGroupWorkers(multiHost, collapseDone: true, selectedKey: "local:d3", expandedHostIds: [])
        XCTAssertEqual(collapsed.map(\.group.id), ["local:mac", "device:b"])
        XCTAssertEqual(collapsed[0].visible.map(\.key), ["local:w1", "local:r1", "local:d3"])
        XCTAssertEqual(collapsed[0].foldedDone.map(\.key), ["local:d1", "local:d2"])
        XCTAssertEqual(collapsed[1].visible.map(\.key), ["b:d1", "b:d2"])
        XCTAssertEqual(collapsed[1].foldedDone.map(\.key), ["b:d3", "b:d4"])

        // Expanding only device:b leaves local:mac folded
        let expandedB = Builder.partitionHostGroupWorkers(multiHost, collapseDone: true, selectedKey: "local:d3", expandedHostIds: ["device:b"])
        XCTAssertEqual(expandedB[0].visible.count, 3)
        XCTAssertEqual(expandedB[0].foldedDone.count, 2)
        XCTAssertEqual(expandedB[1].visible.count, 4)
        XCTAssertTrue(expandedB[1].foldedDone.isEmpty)
    }

    func testShouldUseDirectTopology() {
        XCTAssertFalse(Builder.shouldUseDirectTopology(groups: [], workers: []))

        let oneLocal = [makeWorker(key: "local:1")]
        XCTAssertTrue(Builder.shouldUseDirectTopology(groups: Builder.groupWorkflowWorkersByHost(oneLocal), workers: oneLocal))

        let fourLocal = (1...4).map { makeWorker(key: "local:\($0)") }
        XCTAssertTrue(Builder.shouldUseDirectTopology(groups: Builder.groupWorkflowWorkersByHost(fourLocal), workers: fourLocal))

        let fiveLocal = (1...5).map { makeWorker(key: "local:\($0)") }
        XCTAssertFalse(Builder.shouldUseDirectTopology(groups: Builder.groupWorkflowWorkersByHost(fiveLocal), workers: fiveLocal))

        let twoHostsTwoWorkers = [
            makeWorker(key: "local:1", scope: "local", hostId: "mac", hostName: "Mac"),
            makeWorker(key: "dev:1", scope: "device", hostId: "b", hostName: "Linux"),
        ]
        XCTAssertFalse(Builder.shouldUseDirectTopology(groups: Builder.groupWorkflowWorkersByHost(twoHostsTwoWorkers), workers: twoHostsTwoWorkers))
    }
}
