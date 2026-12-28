import Foundation

extension AppModel {
    func acquireSessionSubscription(hostId: String, viaHostId: String?, sessionId: String) -> SessionSubscriptionLease {
        subscriptions.acquire(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
    }

    func releaseSessionSubscription(_ lease: SessionSubscriptionLease) {
        subscriptions.release(lease)
    }

    func switchSubscription(from old: SessionSubscriptionCoordinator.Target?, to next: SessionSubscriptionCoordinator.Target?) {
        // Each peer has its own subscription slot. Replacing a session in the
        // same slot needs a single subscribe, without an intervening nil.
        if let old, old.hostId != next?.hostId || old.viaHostId != next?.viaHostId {
            runtime(old.viaHostId ?? old.hostId)?.setSubscription(peer: old.viaHostId == nil ? nil : old.hostId, session: nil)
        }
        if let next {
            runtime(next.viaHostId ?? next.hostId)?.setSubscription(peer: next.viaHostId == nil ? nil : next.hostId, session: next.sessionId)
        }
    }
}

extension HostRuntime {
    @discardableResult
    func setSubscription(peer: String?, session: String?) -> Task<Void, Never>? {
        if let peer {
            let key = session.map { "\(peer):\($0)" }
            guard subscribedPeerKey != key else { return nil }
            subscribedPeerKey = key
        } else {
            guard subscribedSessionId != session else { return nil }
            subscribedSessionId = session
        }
        return sendSubscription(peer: peer, session: session)
    }

    @discardableResult
    func sendSubscription(peer: String?, session: String?) -> Task<Void, Never>? {
        guard isConnected else { return nil }
        let previous = subscriptionTasks[peer]
        let id = UUID()
        let task = Task { [weak self] in
            await previous?.task.value
            guard let self, !Task.isCancelled else { return }
            defer { if subscriptionTasks[peer]?.id == id { subscriptionTasks[peer] = nil } }
            if let peer {
                _ = try? await connection.call("mobile.peers.subscribe", ["hostId": .string(peer), "sessionId": session.json], timeout: 12)
            } else {
                _ = try? await connection.call("mobile.subscribe", ["sessionId": session.json], timeout: 12)
            }
        }
        subscriptionTasks[peer] = (id, task)
        return task
    }
}
