import Observation
import XCTest
@testable import hsocial

final class ObservationIsolationTests: XCTestCase {
    @MainActor func testFileAndNameReadersIgnoreLatencyDetailsAndSessionCounts() throws {
        let model = AppModel(savedHosts: [CoreFixture.host(), CoreFixture.host("other")])
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.meshPeers = [try CoreFixture.peer()]
        rt.files = [CoreFixture.payload("1").file, CoreFixture.payload("2").file]
        XCTAssertEqual(model.fileCount(hostId: "hub"), 2)
        XCTAssertEqual(model.allFiles.map(\.file.id), ["2", "1"])
        withObservationTracking {
            XCTAssertEqual(model.hostDisplayName(hostId: "peer", viaHostId: "hub"), "Peer")
            XCTAssertEqual(model.hostDisplayName(hostId: "hub", viaHostId: nil), "Mac-hub")
            _ = model.deviceFiles(hostId: "hub")
            _ = model.allBots
            _ = model.allPendingDrafts
        } onChange: { XCTFail("unrelated preview invalidation") }
        rt.meshPeers = [try CoreFixture.peer(latency: 90)]
        rt.details["s"] = try CoreFixture.detail("x")
        rt.sessions = [rt.makeDigest(from: try CoreFixture.detail("work"), running: true)]
        XCTAssertEqual(model.controlTargets.first?.runningCount, 1)
        model.runtime("other")?.files = [CoreFixture.payload("3").file]
        XCTAssertEqual(model.allFiles.first?.file.id, "3")
    }

    @MainActor func testDirectoryAndAttentionIgnoreDetailMutation() throws {
        let model = AppModel(savedHosts: [CoreFixture.host()])
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.sessions = [rt.makeDigest(from: try CoreFixture.detail("ask", kind: "question"), running: true)]
        XCTAssertEqual(model.allPendingItems.count, 1)
        withObservationTracking {
            _ = model.directory.preferred
            _ = model.allFiles
            _ = model.allPendingItems
        } onChange: { XCTFail("detail leaked into a snapshot") }
        rt.connection.onLatencyChanged?()
        rt.details["s"] = try CoreFixture.detail("x")
    }
}
