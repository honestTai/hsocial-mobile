import Foundation

struct SessionSubscriptionLease: Hashable, Sendable {
    let id: UUID
    let hostId: String
    let viaHostId: String?
    let sessionId: String
}

@MainActor final class SessionSubscriptionCoordinator {
    struct Target: Equatable {
        let hostId: String
        let viaHostId: String?
        let sessionId: String
    }
    private var stack: [SessionSubscriptionLease] = []
    private(set) var active: Target?
    var onChange: ((Target?, Target?) -> Void)?

    func acquire(hostId: String, viaHostId: String?, sessionId: String) -> SessionSubscriptionLease {
        let lease = SessionSubscriptionLease(id: UUID(), hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
        stack.append(lease)
        reconcile()
        return lease
    }

    func release(_ lease: SessionSubscriptionLease) {
        stack.removeAll { $0 == lease }
        reconcile()
    }

    func remove(hostId: String) {
        stack.removeAll { $0.hostId == hostId || $0.viaHostId == hostId }
        reconcile()
    }

    private func reconcile() {
        let next = stack.last.map { Target(hostId: $0.hostId, viaHostId: $0.viaHostId, sessionId: $0.sessionId) }
        guard next != active else { return }
        let old = active
        active = next
        onChange?(old, next)
    }
}
