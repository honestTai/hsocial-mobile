import XCTest
@testable import hsocial

final class SessionSubscriptionTests: XCTestCase {
    @MainActor func testNestedSameTargetAndOutOfOrderRelease() {
        let coordinator = SessionSubscriptionCoordinator()
        var changes: [String?] = []
        coordinator.onChange = { _, next in changes.append(next?.sessionId) }
        let bot = coordinator.acquire(hostId: "p", viaHostId: "hub", sessionId: "bot")
        let middle = coordinator.acquire(hostId: "p", viaHostId: "hub", sessionId: "bot")
        let detail = coordinator.acquire(hostId: "h", viaHostId: nil, sessionId: "s")
        coordinator.release(middle)
        coordinator.release(detail)
        coordinator.release(detail)
        coordinator.release(bot)
        XCTAssertEqual(changes, ["bot", "s", "bot", nil])
    }

    @MainActor func testModelRestoresProxiedBotAndPinsOnlyTop() throws {
        let model = AppModel(savedHosts: [CoreFixture.host()])
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.meshPeers = [try CoreFixture.peer()]
        let root = model.acquireSessionSubscription(hostId: "peer", viaHostId: "hub", sessionId: "bot")
        let detail = model.acquireSessionSubscription(hostId: "hub", viaHostId: nil, sessionId: "s")
        XCTAssertNil(rt.subscribedPeerKey)
        XCTAssertEqual(rt.subscribedSessionId, "s")
        model.releaseSessionSubscription(detail)
        XCTAssertNil(rt.subscribedSessionId)
        XCTAssertEqual(rt.subscribedPeerKey, "peer:bot")
        model.releaseSessionSubscription(root)
        XCTAssertNil(rt.subscribedPeerKey)
    }
}
