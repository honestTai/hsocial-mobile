import UIKit
import XCTest
@testable import hsocial

final class SessionCacheTests: XCTestCase {
    @MainActor func testLRUAcrossHubsAndPinnedBudget() throws {
        let cache = SessionDetailCache(limit: 2, budget: 8192)
        let keys = ["a", "b", "c"].map { SessionDetailCache.Key(hub: $0, peer: "p", id: "s") }
        let detail = try CoreFixture.detail("body")
        cache.put(detail, for: keys[0]); cache.put(detail, for: keys[1])
        XCTAssertNotNil(cache.get(keys[0]))
        cache.put(detail, for: keys[2])
        XCTAssertNil(cache.get(keys[1]))
        cache.pin(hub: "a", direct: nil, peerKey: "p:s")
        cache.put(try CoreFixture.detail(String(repeating: "a", count: 9000)), for: keys[0])
        XCTAssertNil(cache.get(keys[2]))
        cache.trim(purge: true)
        XCTAssertNotNil(cache.get(keys[0]))
        cache.pin(hub: "a", direct: nil, peerKey: nil)
        XCTAssertNil(cache.get(keys[0]))
    }

    @MainActor func testMemoryWarningAndPeerPruning() throws {
        let model = AppModel(savedHosts: [CoreFixture.host()])
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.meshPeers = [try CoreFixture.peer()]
        rt.subscribedSessionId = "s"
        rt.details["s"] = try CoreFixture.detail("direct")
        rt.details["t"] = try CoreFixture.detail("inactive", id: "t")
        rt.peerDetails["peer"] = ["s": try CoreFixture.detail("peer")]
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(Set(rt.details.keys), ["s"])
        XCTAssertTrue(rt.peerDetails.isEmpty)
        rt.peerDetails["peer"] = ["s": try CoreFixture.detail("peer")]
        rt.peerSessions["peer"] = []
        rt.peerFiles["peer"] = []
        rt.peerSessionErrors["peer:s"] = "offline"
        rt.peerLoadingSessions = ["peer:s"]
        rt.peerAgents["peer"] = try JSONDecoder().decode(AgentsResponse.self, from: Data(#"{"agents":[],"defaultAgent":"a"}"#.utf8))
        rt.peerBots["peer"] = BotsSnapshot(bots: [], drafts: [], templates: nil, pendingDraftCount: 0)
        rt.meshPeers = []
        XCTAssertTrue(rt.peerDetails.isEmpty && rt.peerSessions.isEmpty && rt.peerFiles.isEmpty)
        XCTAssertTrue(rt.peerSessionErrors.isEmpty && rt.peerLoadingSessions.isEmpty && rt.peerAgents.isEmpty && rt.peerBots.isEmpty)
    }
}
