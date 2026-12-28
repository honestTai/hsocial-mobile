import Foundation

/// Push acceptance advances immediately, even when publication waits for the
/// end of a streaming window. A late RPC cannot win that window.
@MainActor final class SessionStore {
    struct Key: Hashable { let peer: String?; let id: String }
    struct Buffered {
        let detail: SessionDetail
        let seq: Int?
        let ticket: SessionEventReducer.Ticket
        let publish: (Buffered) -> Void
    }
    var reducers: [String?: SessionEventReducer] = [:]
    private var buffered: [Key: Buffered] = [:]
    private var flushes: [Key: Task<Void, Never>] = [:]

    func readBarrier(_ peer: String?) -> SessionEventReducer.Ticket {
        if reducers[peer] == nil { reducers[peer] = SessionEventReducer() }
        return reducers[peer]!.ticket
    }

    func cancel(_ key: Key) {
        flushes.removeValue(forKey: key)?.cancel()
        buffered[key] = nil
    }

    func reset(peer: String? = nil) {
        if let peer { reducers[peer] = nil } else { reducers.removeAll() }
        for key in Array(buffered.keys) where peer == nil || key.peer == peer { cancel(key) }
    }

    func flush(_ key: Key) {
        flushes.removeValue(forKey: key)?.cancel()
        if let latest = buffered.removeValue(forKey: key) { latest.publish(latest) }
    }

    /// Publish accepted bodies before rotating the read barrier on a new connection.
    func cancelPendingFlushes(peer: String? = nil) {
        for key in Array(buffered.keys) where peer == nil || key.peer == peer { flush(key) }
        for route in Array(reducers.keys) where peer == nil || route == peer { reducers[route]?.invalidateReads() }
    }

    func cursor(peer: String?, sessionId: String? = nil) -> (epoch: String, seq: Int)? {
        reducers[peer]?.cursor(for: sessionId)
    }

    func discardInactive(direct: String?, peerKey: String?) {
        for key in Array(buffered.keys) {
            let active = key.peer.map { "\($0):\(key.id)" == peerKey } ?? (key.id == direct)
            if !active { flush(key) }
        }
    }

    func buffer(_ detail: SessionDetail, seq: Int?, key: Key, publish: @escaping (Buffered) -> Void) {
        buffered[key] = Buffered(detail: detail, seq: seq, ticket: readBarrier(key.peer), publish: publish)
        guard flushes[key] == nil else { return }
        flushes[key] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            self?.flush(key)
        }
    }

    static func isTextGrowth(_ next: SessionDetail, after previous: SessionDetail?) -> Bool {
        guard let previous, let entry = next.entries.last, let old = previous.entries.last,
              entry.kind == .assistant || entry.kind == .thought,
              entry.kind == old.kind, entry.id == old.id, entry.status == old.status,
              next.entries.count == previous.entries.count,
              next.retry == previous.retry, next.plan == previous.plan,
              next.queuedPrompts == previous.queuedPrompts, next.artifacts == previous.artifacts,
              next.watch == previous.watch,
              next.title == previous.title, next.modelId == previous.modelId,
              next.agentId == previous.agentId, next.permissionMode == previous.permissionMode,
              let text = entry.text, let prefix = old.text, !prefix.isEmpty,
              text.utf8.count > prefix.utf8.count, text.utf8.starts(with: prefix.utf8) else { return false }
        // A permission or tool earlier in the transcript can change independently.
        return next.entries.dropLast().elementsEqual(previous.entries.dropLast())
    }
}

extension HostRuntime {
    func detailKey(_ peer: String?, _ sid: String) -> SessionDetailCache.Key {
        .init(hub: id, peer: peer, id: sid)
    }

    func pinDetails() {
        detailCache.pin(hub: id, direct: subscribedSessionId, peerKey: subscribedPeerKey)
    }

    func list(_ peer: String?) -> [SessionDigest] {
        if let peer { return peerSessions[peer] ?? [] }
        return sessions
    }

    func mergeSessions(_ response: MobileSessionsResponse, peer: String?, since start: SessionEventReducer.Ticket) {
        let old = list(peer)
        guard let next = store.reducers[peer]?.merge(response, since: start, existing: old), next != old else { return }
        if let peer { peerSessions[peer] = next } else { sessions = next }
        let live = Set(next.map(\.id))
        for row in old where !live.contains(row.id) { clearDetail(peer: peer, id: row.id) }
        let running = Set(old.lazy.filter(\.running).map(\.id))
        if next.contains(where: { !$0.running && running.contains($0.id) }) { finishedTurn(peer) }
        onSessionsSynced?()
    }

    func applySessionResponse(_ response: SessionResponse, peer: String?, id: String, since request: SessionEventReducer.Ticket) {
        guard let detail = response.session, detail.id == id,
              store.reducers[peer]?.acceptRPC(request, id: id) == true else { return }
        let previous = list(peer).first { $0.id == id }
        if let previous, detail.updatedAt < previous.updatedAt { return }
        store.cancel(.init(peer: peer, id: id))
        publish(detail, running: response.running ?? previous?.running ?? false, peer: peer, seq: nil)
    }

    /// 应用 `mobile.resume` 返回的增量事件、可选降级快照以及权威审批对账结果。
    /// 返回是否仍需调用方回退到完整快照拉取。
    @discardableResult
    func applyResumeResponse(
        _ response: MobileResumeResponse,
        peer: String?,
        sessionId: String?,
        since ticket: SessionEventReducer.Ticket
    ) -> Bool {
        guard let through = response.coveredThrough, let reducer = store.reducers[peer],
              reducer.acceptsPage(ticket, epoch: response.epoch, through: through, latest: response.latestSeq, id: sessionId),
              peer.map(hasPeer) ?? true else { return true }
        if response.deleted == true {
            guard let sid = sessionId, !response.hasMore else { return true }
            deleteLocal(peer: peer, id: sid, epoch: response.epoch, seq: through)
            return false
        }
        if response.requiresSnapshot {
            guard !response.hasMore, let sid = sessionId, let snapshot = response.session, snapshot.id == sid,
                  snapshot.updatedAt >= (detailCache.get(detailKey(peer, sid))?.updatedAt ?? "") else { return true }
            store.cancel(.init(peer: peer, id: sid))
            let running = response.running ?? list(peer).first(where: { $0.id == sid })?.running ?? false
            publish(snapshot, running: running, peer: peer, seq: through)
        } else {
            // Validate the entire page before publishing any of it. Unknown channels are never deletions.
            var previous = reducer.cursor(for: sessionId)?.seq ?? 0
            var pushes: [SessionPush] = []
            for event in response.events {
                guard let push = legacyPush(event, peer: peer), push.epoch == response.epoch,
                      let seq = push.seq, seq > previous, seq <= through else { return true }
                switch push.projection {
                case .detail(let detail, _): guard sessionId == detail.id else { return true }
                case .digest, .deleted: guard sessionId == nil else { return true }
                }
                pushes.append(push)
                previous = seq
            }
            for push in pushes { handlePush(push) }
            if let sid = sessionId, !pushes.isEmpty, store.cursor(peer: peer, sessionId: sid)?.seq != previous { return true }
        }
        if let sid = sessionId { store.flush(.init(peer: peer, id: sid)) }
        store.reducers[peer]?.alignCursor(epoch: response.epoch, seq: through, id: sessionId)
        guard !response.hasMore, let sid = sessionId else { return false }
        guard through == response.latestSeq, (response.approvalsSeq ?? through) == through, let cached = detailCache.get(detailKey(peer, sid)) else { return true }
        guard let permissions = response.pendingPermissions, let questions = response.pendingQuestions else { return false }
        let permIds = Set(permissions.map(\.id))
        let questionIds = Set(questions.map(\.id))
        let reconciled = SessionEventReducer.reconcileApprovals(in: cached, pendingPermissionIds: permIds,
                                                               pendingQuestionIds: questionIds)
        if reconciled != cached {
            let running = response.running ?? list(peer).first(where: { $0.id == sid })?.running ?? false
            publish(reconciled, running: running, peer: peer, seq: through)
        }
        let pending = reconciled.entries.filter { $0.status == "pending" }
        return !permIds.isSubset(of: pending.filter { $0.kind == .permission }.map(\.id)) ||
               !questionIds.isSubset(of: pending.filter { $0.kind == .question }.map(\.id))
    }

    func handlePush(_ push: SessionPush) {
        let peer = push.peer
        if let peer, !hasPeer(peer) { return }
        switch push.projection {
        case .deleted(let sid):
            deleteLocal(peer: peer, id: sid, epoch: push.epoch, seq: push.seq)
        case .digest(let digest):
            guard store.reducers[peer, default: .init()].accept(.digest, id: digest.id, epoch: push.epoch, seq: push.seq) else { return }
            if !digest.running || digest.needsYou || digest.tone == .failed {
                store.flush(.init(peer: peer, id: digest.id))
            }
            upsert(digest, peer: peer)
        case .detail(let detail, let running):
            let key = SessionStore.Key(peer: peer, id: detail.id)
            guard store.reducers[peer, default: .init()].accept(.detail, id: detail.id, epoch: push.epoch, seq: push.seq) else { return }
            if running, list(peer).first(where: { $0.id == detail.id })?.running == true,
               SessionStore.isTextGrowth(detail, after: detailCache.get(detailKey(peer, detail.id))) {
                store.buffer(detail, seq: push.seq, key: key) { [weak self] latest in
                    guard let self, self.store.reducers[peer]?.sameGeneration(latest.ticket) == true else { return }
                    self.publish(latest.detail, running: true, peer: peer, seq: latest.seq, bufferedAt: latest.ticket)
                }
            } else {
                store.cancel(key)
                publish(detail, running: running, peer: peer, seq: push.seq)
            }
        }
    }

    private func publish(_ detail: SessionDetail, running: Bool, peer: String?, seq: Int?,
                         bufferedAt: SessionEventReducer.Ticket? = nil) {
        detailCache.put(detail, for: detailKey(peer, detail.id))
        if let peer {
            let key = "\(peer):\(detail.id)"
            if peerSessionErrors[key] != nil { peerSessionErrors[key] = nil }
        } else if sessionErrors[detail.id] != nil { sessionErrors[detail.id] = nil }
        guard store.reducers[peer]?.hasDigest(id: detail.id, seq: seq, bufferedAt: bufferedAt) != true else { return }
        upsert(makeDigest(from: detail, running: running), peer: peer)
    }

    func deleteLocal(peer: String?, id: String, epoch: String? = nil, seq: Int? = nil) {
        guard store.reducers[peer, default: .init()].accept(.deleted, id: id, epoch: epoch, seq: seq) else { return }
        if let peer { peerSessions[peer]?.removeAll { $0.id == id } }
        else { sessions.removeAll { $0.id == id } }
        clearDetail(peer: peer, id: id)
        onSessionsSynced?()
    }

    private func clearDetail(peer: String?, id: String) {
        store.cancel(.init(peer: peer, id: id))
        detailCache.remove(detailKey(peer, id))
        if let peer { peerSessionErrors["\(peer):\(id)"] = nil } else { sessionErrors[id] = nil }
    }

    private func finishedTurn(_ peer: String?) {
        if let onTurnFinished { onTurnFinished(peer); return }
        Task {
            if let peer { await refreshPeerFiles(peerHostId: peer, force: true) }
            else { await refreshFiles(force: true) }
        }
    }

    func upsert(_ digest: SessionDigest, peer: String?) {
        var rows = list(peer)
        let index = rows.firstIndex { $0.id == digest.id }
        let previous = index.map { rows[$0] }
        guard previous != digest else { return }
        if let i = index, (i == 0 || rows[i - 1].updatedAt >= digest.updatedAt),
           (i + 1 == rows.count || rows[i + 1].updatedAt <= digest.updatedAt) {
            rows[i] = digest
        } else {
            if let index { rows.remove(at: index) }
            let position = rows.firstIndex { $0.updatedAt <= digest.updatedAt } ?? rows.endIndex
            rows.insert(digest, at: position)
        }
        // Streaming timestamps and body previews do not affect counts or approvals.
        skipSummaryUpdate = previous?.running == digest.running && previous?.needsYou == false && !digest.needsYou
        if let peer {
            peerSessions[peer] = rows
            skipSummaryUpdate = false
            if hasPeer(peer) { onPeerNotificationEvent?(peer, previous, digest) }
        } else {
            sessions = rows
            skipSummaryUpdate = false
            onNotificationEvent?(previous, digest)
        }
        if previous?.running == true && !digest.running { finishedTurn(peer) }
    }
}
