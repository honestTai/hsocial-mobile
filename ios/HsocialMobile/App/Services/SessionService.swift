import Foundation

@MainActor struct SessionService {
    let rpc: TargetRPC

    func createSession(params: [String: JSONValue] = [:], useWorktree: Bool? = nil,
                       worktreeBranch: String? = nil) async throws -> SessionDetail {
        var args = params
        if let useWorktree { args["useWorktree"] = .bool(useWorktree) }
        if let worktreeBranch { args["worktreeBranch"] = .string(worktreeBranch) }
        let response: SessionResponse = try await rpc.call("acp.createSession", args)
        guard let session = response.session, !session.id.isEmpty else {
            throw RemoteError(code: "invalid_session", message: "设备未返回新会话")
        }
        return session
    }
}

extension AppModel {
    // MARK: - Sessions (Direct & 1-Hop Mesh Proxied)

    func loadSession(hostId: String, viaHostId: String? = nil, sessionId: String) async {
        if let viaHostId {
            await runtime(viaHostId)?.loadPeerSession(peerHostId: hostId, sessionId: sessionId)
        } else {
            await runtime(hostId)?.loadSession(sessionId)
        }
    }

    /// 查找父会话摘要（用于子智能体顶部导航条与一键返回）。
    func parentSession(hostId: String, viaHostId: String?, parentId: String?) -> SessionDigest? {
        guard let parentId, !parentId.isEmpty else { return nil }
        return sessions(hostId: hostId, viaHostId: viaHostId).first { $0.id == parentId }
    }

    /// 查找某个会话直接派生的全部子智能体会话（运行中/待处理优先，其次按更新时间倒序）。
    func childSessions(hostId: String, viaHostId: String?, parentId: String) -> [SessionDigest] {
        sessions(hostId: hostId, viaHostId: viaHostId)
            .filter { $0.parentSessionId == parentId }
            .sorted { lhs, rhs in
                let lRank = lhs.needsYou ? 0 : lhs.running ? 1 : 2
                let rRank = rhs.needsYou ? 0 : rhs.running ? 1 : 2
                if lRank != rRank { return lRank < rRank }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    /// 取消当前会话对子智能体的自动等待（与桌面端 `acp.cancelWatch` 一致）。
    func cancelWatch(hostId: String, viaHostId: String? = nil, sessionId: String) async {
        do {
            _ = try await callTargetRaw(
                hostId: hostId,
                viaHostId: viaHostId,
                method: "acp.cancelWatch",
                params: ["expectedHostId": .string(hostId), "sessionId": .string(sessionId)],
                timeout: 15
            )
            await loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    /// 将子智能体的最终结论一键汇入父会话继续推进。
    @discardableResult
    func reportToParentSession(hostId: String, viaHostId: String? = nil, parentSessionId: String, childTitle: String, summaryText: String) async -> Bool {
        let trimmed = summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let payload: [String: JSONValue] = [
            "expectedHostId": .string(hostId),
            "sessionId": .string(parentSessionId),
            "text": .string("【子 Agent 汇报 · \(childTitle)】\n\(String(trimmed.prefix(4000)))"),
        ]
        do {
            _ = try await sendPrompt(hostId: hostId, viaHostId: viaHostId, params: payload)
            Haptics.success()
            showToast(icon: "paperplane.fill", text: "已汇入父会话继续")
            return true
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return false
        }
    }

    func subscribeSession(hostId: String, viaHostId: String? = nil, sessionId: String?) async {
        if let viaHostId {
            await runtime(viaHostId)?.subscribePeer(peerHostId: hostId, sessionId: sessionId)
        } else {
            await runtime(hostId)?.subscribe(sessionId)
        }
    }

    func unsubscribeSession(hostId: String, viaHostId: String? = nil, sessionId: String) async {
        if let viaHostId {
            guard let hub = runtime(viaHostId), hub.subscribedPeerKey == "\(hostId):\(sessionId)" else { return }
            await hub.subscribePeer(peerHostId: hostId, sessionId: nil)
        } else {
            await runtime(hostId)?.unsubscribe(ifCurrent: sessionId)
        }
    }

    func ensureAgentsLoaded(hostId: String, viaHostId: String? = nil) async {
        if let viaHostId {
            guard let hub = runtime(viaHostId), hub.isUsable else { return }
            if hub.peerAgents[hostId] == nil {
                await hub.refreshPeerAgents(peerHostId: hostId)
            }
        } else if let rt = runtime(hostId), rt.isUsable, rt.agents == nil {
            await rt.refreshAgents()
        }
    }

    func storeAgents(_ response: AgentsResponse, for target: ControlTarget) {
        if let via = target.viaHostId { runtime(via)?.peerAgents[target.hostId] = response }
        else { runtime(target.hostId)?.agents = response }
    }

    /// 重新读取设备上的智能体。旧版电脑端不会主动通知变化。
    func reloadAgents(_ target: ControlTarget) async {
        if let via = target.viaHostId { await runtime(via)?.refreshPeerAgents(peerHostId: target.hostId) }
        else { await runtime(target.hostId)?.refreshAgents() }
    }

    @discardableResult
    func respondPermission(_ item: NeedsYouItem, decision: String) async -> Bool {
        guard !item.isQuestion, item.permission.accepts(decision) else { return false }
        if decision != "reject" && targetInfo(hostId: item.hostId, viaHostId: item.viaHostId)?.canConfirmWrites != true {
            showToast(icon: "lock", text: "该设备当前只有读取权限，无法批准操作", isError: true)
            return false
        }
        do {
            let res = try await callTarget(
                hostId: item.hostId,
                viaHostId: item.viaHostId,
                method: "acp.permission",
                params: [
                    "permissionId": .string(item.permission.id),
                    "sessionId": .string(item.sessionId),
                    "expectedHostId": .string(item.hostId),
                    "decision": .string(decision),
                ],
                as: OkResponse.self
            )
            guard res.ok else {
                showToast(icon: "exclamationmark.triangle.fill", text: "该审批请求已被处理或已过期", isError: true)
                await refreshSessionsForTarget(hostId: item.hostId, viaHostId: item.viaHostId, reloadSessionId: item.sessionId)
                return false
            }
            let answered = AnsweredItem(
                id: item.id, hostId: item.hostId, viaHostId: item.viaHostId, hostName: item.hostName,
                sessionId: item.sessionId, sessionTitle: item.sessionTitle, agentId: item.agentId,
                command: item.commandHeadline, decision: decision, answeredAt: Date()
            )
            answeredItems.insert(answered, at: 0)
            if answeredItems.count > 100 { answeredItems.removeLast(answeredItems.count - 100) }
            Haptics.success()
            showToast(icon: decision == "reject" ? "xmark.circle.fill" : "checkmark.circle.fill", text: answered.outcomeLabel)
            await refreshSessionsForTarget(hostId: item.hostId, viaHostId: item.viaHostId, reloadSessionId: item.sessionId)
            return true
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            await refreshSessionsForTarget(hostId: item.hostId, viaHostId: item.viaHostId, reloadSessionId: item.sessionId)
            return false
        }
    }

    @discardableResult
    func respondPermission(hostId: String, viaHostId: String? = nil, sessionId: String, entry: SessionEntry, decision: String) async -> Bool {
        guard entry.localOnly != true, entry.kind == .permission, entry.status == "pending" else { return false }
        let info = targetInfo(hostId: hostId, viaHostId: viaHostId)
        let title = sessionDetail(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)?.title
            ?? sessionDigest(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)?.title
            ?? "对话"
        let agentId = sessionDetail(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)?.agentId
            ?? sessionDigest(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)?.agentId
            ?? "codex"
        let item = NeedsYouItem(
            hostId: hostId,
            viaHostId: viaHostId,
            viaHostName: info?.viaHostName,
            hostName: info?.name ?? "电脑",
            hostPlatform: info?.platform ?? "darwin",
            sessionId: sessionId,
            sessionTitle: title,
            agentId: agentId,
            permission: PendingPermission(id: entry.id, command: entry.command ?? "", at: entry.at, destructive: nil, onceOnly: entry.onceOnly)
        )
        return await respondPermission(item, decision: decision)
    }

    func refreshSessionsForTarget(hostId: String, viaHostId: String?, reloadSessionId: String? = nil) async {
        if let viaHostId, let hub = runtime(viaHostId) {
            await hub.refreshPeerSessions(peerHostId: hostId)
            if let sid = reloadSessionId, hub.peerDetails[hostId]?[sid] != nil {
                await hub.loadPeerSession(peerHostId: hostId, sessionId: sid)
            }
        } else if let rt = runtime(hostId) {
            await rt.refreshSessions()
            if let sid = reloadSessionId, rt.details[sid] != nil {
                await rt.loadSession(sid)
            }
        }
    }

    func executionWorkspace(target: ControlTarget, agentId: String, projectId: String?) async throws -> ExecutionWorkspace {
        try await callTarget(hostId: target.hostId, viaHostId: target.viaHostId, method: "acp.workspace",
            params: ["expectedHostId": .string(target.hostId), "agentId": .string(agentId), "projectId": projectId.json],
            as: ExecutionWorkspace.self, timeout: 15)
    }

    func transfers(_ target: ControlTarget) -> TransferClient {
        TransferClient(hostId: target.hostId) { [self] method, params in
            guard isTargetUsable(hostId: target.hostId, viaHostId: target.viaHostId) else {
                throw RemoteError(code: "offline", message: "设备离线，请重连后重试")
            }
            return try await callTargetRaw(hostId: target.hostId, viaHostId: target.viaHostId, method: method, params: params, timeout: 25)
        }
    }

    func gitBranches(target: ControlTarget, projectId: String, summaryOnly: Bool = false,
                     worktreePath: String? = nil) async throws -> Branches {
        var args: [String: JSONValue] = ["expectedHostId": .string(target.hostId), "projectId": .string(projectId),
                                        "summaryOnly": .bool(summaryOnly)]
        args["worktreePath"] = worktreePath.map(JSONValue.string)
        return try await callTarget(hostId: target.hostId, viaHostId: target.viaHostId, method: "projects.gitBranches",
                                    params: args, as: Branches.self, timeout: 15)
    }

    func reviewChanges<T: Decodable>(target: ControlTarget, projectId: String, path: String? = nil,
                                      staged: Bool = false, worktreePath: String? = nil, as: T.Type) async throws -> T {
        try await gitReview(target: target, projectId: projectId, path: path, staged: staged, worktreePath: worktreePath, as: T.self)
    }

    func gitReview<T: Decodable>(target: ControlTarget, projectId: String, path: String? = nil,
                                  staged: Bool = false, worktreePath: String? = nil, as: T.Type) async throws -> T {
        guard target.usable, target.canConfirmWrites else { throw RemoteError(code: "restricted", message: "设备离线或缺少权限") }
        var args: [String: JSONValue] = ["expectedHostId": .string(target.hostId), "projectId": .string(projectId)]
        if let path { args["relPath"] = .string(path); args["staged"] = .bool(staged) }
        // mobile-link strips worktreePath from gitReview. Never show the main checkout for a scoped review.
        if let worktreePath {
            guard target.hasFullAccess, !worktreePath.isEmpty else {
                throw RemoteError(code: "restricted", message: "请确认工作树路径和完全访问权限")
            }
            args["worktreePath"] = .string(worktreePath)
            let method = path == nil ? "projects.gitStatus" : "projects.gitDiff"
            let result = try await callTargetRaw(hostId: target.hostId, viaHostId: target.viaHostId, method: method,
                                                 params: args, timeout: 15)
            if path == nil, var status = result.object {
                status["limited"] = status["truncated"] ?? false
                return try JSONValue.object(status).decode(T.self)
            }
            return try result.decode(T.self)
        }
        return try await callTarget(hostId: target.hostId, viaHostId: target.viaHostId, method: "projects.gitReview",
                                    params: args, as: T.self, timeout: 15)
    }

    func gitSwitch(target: ControlTarget, state: Branches, kind: String, name: String,
                   worktreePath: String? = nil) async throws -> Branches {
        guard target.canConfirmWrites, target.usable else { throw RemoteError(code: "restricted", message: "设备离线或缺少写入权限") }
        var args: [String: JSONValue] = ["expectedHostId": .string(target.hostId), "projectId": .string(state.projectId),
            "kind": .string(kind), "name": .string(name), "expectedBranch": state.branch.json,
            "expectedHead": state.head.json, "confirmed": true]
        args["worktreePath"] = worktreePath.map(JSONValue.string)
        return try await callTarget(hostId: target.hostId, viaHostId: target.viaHostId, method: "projects.gitSwitch",
                                    params: args, as: Branches.self, timeout: 30)
    }

    /// Starting and continuing use one acknowledged request on the same destination.
    func sendPromptResult(hostId: String, viaHostId: String?, params: [String: JSONValue]) async throws -> PromptResponse {
        guard params["expectedHostId"]?.string == hostId, isTargetUsable(hostId: hostId, viaHostId: viaHostId) else {
            throw RemoteError(code: "offline", message: "所选设备已离线，请重连后再试")
        }
        let response = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "acp.prompt",
            params: params, as: PromptResponse.self)
        let sid = response.sessionId
        guard !sid.isEmpty, params["sessionId"]?.string.map({ $0 == sid }) ?? true else {
            throw RemoteError(code: "invalid_session", message: "执行设备返回的对话不匹配")
        }
        // The detail view subscribes and loads on entry. Never guess the running state
        // from the acknowledgement: a short turn may have finished before it arrived.
        return response
    }

    func sendPrompt(hostId: String, viaHostId: String?, params: [String: JSONValue]) async throws -> String {
        try await sendPromptResult(hostId: hostId, viaHostId: viaHostId, params: params).sessionId
    }

    func cancel(hostId: String, viaHostId: String? = nil, sessionId: String) async {
        _ = try? await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "acp.cancel", params: ["sessionId": .string(sessionId)])
    }

    func updateSession(
        hostId: String,
        viaHostId: String? = nil,
        sessionId: String,
        permissionMode: PermissionMode? = nil,
        agentId: String? = nil,
        modelId: String? = nil,
        effort: String?? = nil
    ) async {
        var params: [String: JSONValue] = ["sessionId": .string(sessionId)]
        if let permissionMode { params["permissionMode"] = .string(permissionMode.rawValue) }
        if let agentId { params["agentId"] = .string(agentId) }
        if let modelId { params["modelId"] = .string(modelId) }
        if let effort { params["effort"] = effort.json }
        guard let rt = runtime(viaHostId ?? hostId) else { return }
        let peer = viaHostId == nil ? nil : hostId
        let ticket = rt.store.readBarrier(peer)
        do {
            let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "acp.updateSession", params: params, as: SessionResponse.self)
            rt.applySessionResponse(res, peer: peer, id: sessionId, since: ticket)
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    func deleteSession(hostId: String, viaHostId: String? = nil, sessionId: String) async -> Bool {
        do {
            let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "acp.deleteSession", params: ["sessionId": .string(sessionId)], as: OkResponse.self)
            guard res.ok else {
                showToast(icon: "exclamationmark.triangle.fill", text: "删除对话失败（对话不存在或已被移除）", isError: true)
                await refreshSessionsForTarget(hostId: hostId, viaHostId: viaHostId)
                return false
            }
            runtime(viaHostId ?? hostId)?.deleteLocal(peer: viaHostId == nil ? nil : hostId, id: sessionId)
            showToast(icon: "trash", text: "已删除对话")
            return true
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return false
        }
    }
}

// MARK: - Session workflow and delegation

struct DelegateSubAgentsResult {
    var created: [SessionDetail] = []
    var failedCount = 0
    var firstError: String?
    /// If a prompt was not acknowledged, an active or unverifiable session must be retained.
    var unconfirmedSessionIds: [String] = []
}

extension AppModel {
    func collaborationDeviceId(for target: ControlTarget) -> String? {
        runtime(target.hostId).map { NoiseHandshake.deviceId(for: $0.host.hostStatic) }
            ?? target.viaHostId.flatMap { runtime($0)?.meshPeers.first { $0.hostId == target.hostId }?.deviceId }
    }

    func workflowGraph(hostId: String, viaHostId: String? = nil, session: SessionDetail,
                       parentRunning: Bool? = nil) -> WorkflowGraphSnapshot {
        // A literal desktop-only “local” placeholder cannot grant control of a host on iOS.
        var ctx = CollabHostContext(executionHostId: hostId, localHost: WorkflowHost(hostId: "local", online: false))
        for target in controlTargets {
            var transport = target.transportLabel
            if let ms = target.latencyMs, ms > 0 { transport += " \(ms)ms" }
            let deviceId = collaborationDeviceId(for: target)
            ctx.remotePeers.append(WorkflowHost(hostId: target.hostId, deviceId: deviceId, name: target.name, platform: target.platform,
                headless: target.headless, transportLabel: transport, online: target.usable, grant: target.ceiling))
            ctx.peerSessionsByHost[target.hostId] = sessions(hostId: target.hostId, viaHostId: target.viaHostId)
        }
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let summaries = sessions(hostId: hostId, viaHostId: route)
        ctx.peerSessionsByHost[hostId] = summaries
        return WorkflowGraphBuilder.buildSessionWorkflowGraph(session: session,
            childSessions: summaries.filter { $0.parentSessionId == session.id }, hostCtx: ctx,
            parentRunning: parentRunning ?? summaries.first(where: { $0.id == session.id })?.running ?? false)
    }

    @discardableResult
    func delegateSubAgents(hostId: String, viaHostId: String? = nil, parentSessionId: String,
                           copies: Int = 1, agentId: String? = nil, modelId: String? = nil, effort: String? = nil,
                           delegateRole: String? = nil, prompt: String, includeLastContext: Bool = false) async throws -> DelegateSubAgentsResult {
        guard let target = targetInfo(hostId: hostId, viaHostId: viaHostId), target.usable else {
            throw RemoteError(code: "offline", message: "执行设备离线")
        }
        let route = viaHostId ?? target.viaHostId
        let request = SubAgentDelegation(hostId: hostId, parentSessionId: parentSessionId, copies: copies,
            agentId: agentId, modelId: modelId, effort: effort, delegateRole: delegateRole, prompt: prompt, includeLastContext: includeLastContext)
        let result = try await request.run(ceiling: { [self] in
            guard let current = targetInfo(hostId: hostId, viaHostId: route), current.viaHostId == route, current.usable else { return nil }
            return current.ceiling
        }, call: { [self] method, params in
            try await callTargetRaw(hostId: hostId, viaHostId: route, method: method, params: params)
        })
        await refreshSessionsForTarget(hostId: hostId, viaHostId: route)
        return result
    }
}

struct SubAgentDelegation {
    let hostId, parentSessionId: String
    let copies: Int
    let agentId, modelId, effort, delegateRole: String?
    let prompt: String
    let includeLastContext: Bool

    @MainActor
    func run(ceiling: () -> PermissionMode?, call: (String, [String: JSONValue]) async throws -> JSONValue) async throws -> DelegateSubAgentsResult {
        let task = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, !parentSessionId.isEmpty else { throw RemoteError(code: "USAGE", message: "请选择父会话并填写任务") }
        let count = min(3, max(1, copies))
        let role = delegateRole?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = role.isEmpty ? String(task.prefix(38)) : "\(role) · \(task.prefix(26))"
        let invalid = RemoteError(code: "invalid_session", message: "执行设备返回的会话与委派请求不匹配")
        let offline = RemoteError(code: "offline", message: "执行设备离线或连接路径已改变")
        func sessionArgs(_ id: String) -> [String: JSONValue] {
            ["expectedHostId": .string(hostId), "sessionId": .string(id)]
        }
        var result = DelegateSubAgentsResult()
        for index in 1...count {
            var createdChild: SessionDetail?
            do {
                try Task.checkCancellation()
                // Re-read the parent's grant and context before each copy. Never use a
                // cached full grant after another client has restricted the session.
                let response = try await call("acp.getSession", sessionArgs(parentSessionId)).decode(SessionResponse.self)
                guard let parent = response.session, parent.id == parentSessionId else { throw invalid }
                guard let grant = ceiling() else { throw offline }
                let mode = (parent.permissionMode ?? .readonly).capped(at: grant)
                let agent = agentId ?? parent.agentId
                let model = modelId ?? (agent == parent.agentId ? parent.modelId : nil)
                let suffix = count > 1 ? " #\(index)" : ""
                let childRole = role.isEmpty ? (count > 1 ? "副本\(suffix)" : nil) : role + suffix
                var text = task
                if includeLastContext, let latest = parent.entries.reversed().first(where: {
                    $0.kind == .assistant && $0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                })?.text?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    text += "\n\n---\n【来自上游会话「\(parent.title)」的最新结论参考】\n\(latest.prefix(3200))"
                }
                let args: [String: JSONValue] = [
                    "expectedHostId": .string(hostId), "parentSessionId": .string(parent.id), "origin": "delegate",
                    "title": .string(title + suffix), "delegateRole": childRole.json, "projectId": parent.projectId.json,
                    "mcpServerIds": .from(parent.mcpServerIds), "agentId": .string(agent), "modelId": model.json,
                    "effort": effort == "auto" ? .null : effort.json, "permissionMode": .string(mode.rawValue),
                ]
                let created = try await call("acp.createSession", args)
                guard let child = try created.decode(SessionResponse.self).session,
                      !child.id.isEmpty, child.id != parent.id, !result.created.contains(where: { $0.id == child.id }),
                      child.projectId == parent.projectId, child.agentId == agent, child.entries.isEmpty,
                      child.parentSessionId == nil || child.parentSessionId == parent.id else { throw invalid }
                let id = child.id
                createdChild = child
                guard child.parentSessionId == parent.id else {
                    // The v0.8.1 daemon drops delegate fields. Do not prompt an unrelated root.
                    throw RemoteError(code: "missing_parent", message: "执行设备未保留父会话关联，无法委派")
                }
                guard (child.permissionMode?.rank ?? 0) <= mode.rank else { throw invalid }
                try Task.checkCancellation()
                guard let currentGrant = ceiling() else { throw offline }
                var input = sessionArgs(id)
                input["text"] = .string(text)
                input["permissionMode"] = .string(mode.capped(at: currentGrant).capped(at: child.permissionMode ?? .readonly).rawValue)
                input["clientRequestId"] = .string(UUID().uuidString)
                let ack = try await call("acp.prompt", input)
                guard ack["sessionId"]?.string == id, ack["ok"]?.bool != false, ack["started"]?.bool != false,
                      ack["running"]?.bool != false, ack["cancelled"]?.bool != true else {
                    throw RemoteError(code: "not_started", message: "子会话未能启动或已取消")
                }
                result.created.append(child)
            } catch {
                if let createdChild {
                    let id = createdChild.id
                    let args = sessionArgs(id)
                    // A timeout can hide a successful dispatch. Delete only our verified,
                    // empty, idle child and never delete a queued or running task.
                    let check = try? await call("acp.getSession", args).decode(SessionResponse.self)
                    let empty = check?.session.map { child in
                        child.id == id && child.createdAt == createdChild.createdAt && child.title == createdChild.title &&
                            child.projectId == createdChild.projectId && child.parentSessionId == createdChild.parentSessionId &&
                            child.pinned != true && child.archived != true && child.entries.isEmpty && child.queuedPrompts?.isEmpty != false && child.retry == nil
                    } ?? false
                    var removed = false
                    if empty, check?.running == false {
                        removed = (try? await call("acp.deleteSession", args)["ok"]?.bool) == true
                    }
                    if !removed { result.unconfirmedSessionIds.append(id) }
                }
                result.firstError = result.firstError ?? ManageClient.explain(error)
                if Task.isCancelled || error.remoteCode == "missing_parent" { break }
            }
        }
        result.failedCount = count - result.created.count
        return result
    }
}
