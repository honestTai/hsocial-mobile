import CryptoKit
import XCTest
@testable import hsocial

enum CoreFixture {
    static func host(_ id: String = "hub") -> KnownHost {
        KnownHost(hostId: id, hostStatic: Data(repeating: 1, count: 32), relays: [], name: "Mac-" + id)
    }
    static func peer(latency: Int = 2, grant: String = "full") throws -> MeshPeerInfo {
        let text = #"{"hostId":"peer","name":"Peer","online":true,"latencyMs":\#(latency),"grant":"\#(grant)"}"#
        return try JSONDecoder().decode(MeshPeerInfo.self, from: Data(text.utf8))
    }
    @MainActor static func runtime() throws -> HostRuntime {
        let identity = DeviceIdentity(staticKey: Curve25519.KeyAgreement.PrivateKey(), deviceId: "phone", keychainError: nil)
        let rt = HostRuntime(host: host(), connection: HostConnection(host: host(), identity: identity))
        rt.meshPeers = [try peer()]
        return rt
    }
    static func detail(_ text: String, id: String = "s", kind: String = "assistant") throws -> SessionDetail {
        let json = #"{"id":"\#(id)","title":"T","agentId":"a","modelId":"m","createdAt":"0","updatedAt":"1","entries":[{"id":"e","kind":"\#(kind)","at":"1","text":"\#(text)","status":"pending","questions":[{"id":"q","kind":"text"}]}]}"#
        return try JSONDecoder().decode(SessionDetail.self, from: Data(json.utf8))
    }
    static func push(_ text: String, seq: Int, running: Bool = true, peer: String? = nil, kind: String = "assistant") throws -> SessionPush {
        SessionPush(peer: peer, epoch: "A", seq: seq, projection: .detail(try detail(text, kind: kind), running: running))
    }
}

final class SessionEventReducerTests: XCTestCase {
    func testProjectionOrderEpochAndBoundedDeletionBarrier() {
        var reducer = SessionEventReducer(tombstoneLimit: 2)
        let before = reducer.ticket
        XCTAssertTrue(reducer.accept(.digest, id: "s", epoch: "a", seq: 5))
        XCTAssertTrue(reducer.accept(.detail, id: "s", epoch: "a", seq: 5))
        XCTAssertFalse(reducer.accept(.detail, id: "s", epoch: "a", seq: 5))
        XCTAssertFalse(reducer.acceptRPC(before, id: "s"))
        let stale = reducer.ticket
        for id in ["s", "t", "u"] { XCTAssertTrue(reducer.accept(.deleted, id: id, epoch: "a", seq: 6)) }
        XCTAssertEqual(reducer.deletionCount, 2)
        XCTAssertFalse(reducer.acceptRPC(stale, id: "s"))
        XCTAssertFalse(reducer.accept(.detail, id: "u", epoch: "a", seq: 4))
        XCTAssertTrue(reducer.accept(.detail, id: "s", epoch: "b", seq: 1))
        XCTAssertFalse(reducer.accept(.digest, id: "s", epoch: "a", seq: 9))
    }

    @MainActor func testSlowGetAndUpdateSnapshotAndDeleteOnBothRoutes() throws {
        let rt = try CoreFixture.runtime()
        for peer: String? in [nil, "peer"] {
            let ticket = rt.store.readBarrier(peer)
            let response = SessionResponse(session: try CoreFixture.detail("old"), running: false)
            rt.handlePush(try CoreFixture.push("new", seq: 5, peer: peer))
            rt.applySessionResponse(response, peer: peer, id: "s", since: ticket)
            rt.mergeSessions(.init(epoch: "A", seq: 4, sessions: []), peer: peer, since: ticket)
            XCTAssertEqual(rt.detailCache.get(rt.detailKey(peer, "s"))?.entries.last?.text, "new")
            XCTAssertEqual(rt.list(peer).first?.running, true)
            let next = rt.store.readBarrier(peer)
            let old = rt.list(peer)
            rt.deleteLocal(peer: peer, id: "s", epoch: "A", seq: 7)
            rt.applySessionResponse(response, peer: peer, id: "s", since: next)
            rt.mergeSessions(.init(epoch: "A", seq: 6, sessions: old), peer: peer, since: next)
            rt.handlePush(try CoreFixture.push("stale", seq: 6, peer: peer))
            XCTAssertTrue(rt.list(peer).isEmpty)
            XCTAssertNil(rt.detailCache.get(rt.detailKey(peer, "s")))
        }
    }

    @MainActor func testStreamingCoalescesAndCompletionRefreshesOnce() async throws {
        let rt = try CoreFixture.runtime()
        var transitions: [String?] = []
        rt.onTurnFinished = { transitions.append($0) }
        rt.handlePush(try CoreFixture.push("a", seq: 1))
        let request = rt.store.readBarrier(nil)
        for i in 2...20 { rt.handlePush(try CoreFixture.push(String(repeating: "a", count: i), seq: i)) }
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "a")
        rt.applySessionResponse(.init(session: try CoreFixture.detail("late"), running: false), peer: nil, id: "s", since: request)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(rt.details["s"]?.entries.last?.text?.count, 20)
        for (i, kind) in ["permission", "question", "error"].enumerated() {
            rt.handlePush(try CoreFixture.push(kind, seq: 21 + i, kind: kind))
            XCTAssertEqual(rt.details["s"]?.entries.last?.text, kind)
        }
        for i in 24...28 { rt.handlePush(try CoreFixture.push("finished", seq: i, running: false)) }
        rt.handlePush(try CoreFixture.push("idle", seq: 1, running: false, peer: "peer"))
        rt.handlePush(try CoreFixture.push("work", seq: 2, peer: "peer"))
        rt.handlePush(try CoreFixture.push("end", seq: 3, running: false, peer: "peer"))
        XCTAssertEqual(transitions, [nil, "peer"])
    }

    @MainActor func testDigestAndDetailShareSequenceWithoutOverwritingEachOther() throws {
        let rt = try CoreFixture.runtime()
        var digest = rt.makeDigest(from: try CoreFixture.detail("a"), running: true)
        digest.line = "server summary"
        rt.handlePush(.init(peer: nil, epoch: "A", seq: 7, projection: .digest(digest)))
        rt.handlePush(try CoreFixture.push("body", seq: 7))
        XCTAssertEqual(rt.sessions.first?.line, digest.line)
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "body")
    }

    @MainActor func testDelayedBodyCannotRollBackNewerDigestOrRepopulatePurgedEntry() async throws {
        let rt = try CoreFixture.runtime()
        rt.handlePush(try CoreFixture.push("a", seq: 1))
        rt.handlePush(try CoreFixture.push("ab", seq: 2))
        var newer = try XCTUnwrap(rt.sessions.first)
        newer.line = "newer"
        rt.handlePush(.init(peer: nil, epoch: "A", seq: 3, projection: .digest(newer)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(rt.sessions.first?.line, "newer")
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "ab")
        rt.handlePush(try CoreFixture.push("abc", seq: 4))
        let barrier = rt.store.readBarrier(nil)
        rt.mergeSessions(.init(epoch: "A", seq: 5, sessions: [newer]), peer: nil, since: barrier)
        rt.handlePush(try CoreFixture.push("abcd", seq: 5))
        rt.store.discardInactive(direct: nil, peerKey: nil)
        rt.detailCache.trim(purge: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(rt.details["s"])
    }
}

extension SessionEventReducerTests {
    private func page(_ events: String = "", through: Int, latest: Int, more: Bool = false, snapshot: Bool = false, extra: String = "") throws -> MobileResumeResponse {
        let payload = """
        {"epoch":"A","fromSeq":1,"throughSeq":\(through),"nextCursor":\(through),"latestSeq":\(latest),
         "hasMore":\(more),"requiresSnapshot":\(snapshot),"events":[\(events)],"pendingQuestions":[]\(extra)}
        """
        return try JSONDecoder().decode(MobileResumeResponse.self, from: Data(payload.utf8))
    }

    @MainActor func testDetailPaginationDoesNotSkipAnotherSessionsApproval() throws {
        let rt = try CoreFixture.runtime()
        rt.mergeSessions(.init(epoch: "A", seq: 1, sessions: []), peer: nil, since: rt.store.readBarrier(nil))
        func body(_ n: Int) -> String {
            #"{"channel":"acp:session","sessionId":"s","epoch":"A","seq":\#(n),"session":{"id":"s","title":"T","agentId":"a","modelId":"m","createdAt":"0","updatedAt":"2","entries":[{"id":"e","kind":"assistant","at":"1","text":"page\#(n)"}]}}"#
        }
        let first = try page(body(2), through: 2, latest: 4, more: true)
        XCTAssertFalse(rt.applyResumeResponse(first, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.store.cursor(peer: nil, sessionId: "s")?.seq, 2)
        let second = try page(body(4), through: 4, latest: 4)
        XCTAssertFalse(rt.applyResumeResponse(second, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "page4")
        XCTAssertEqual(rt.store.cursor(peer: nil)?.seq, 1)
        let digest = rt.makeDigest(from: try CoreFixture.detail("approve", id: "b", kind: "permission"), running: true)
        let row = String(decoding: try JSONEncoder().encode(digest), as: UTF8.self)
        let global = try page(#"{"channel":"acp:session:digest","epoch":"A","seq":3,"session":\#(row)}"#, through: 4, latest: 4)
        XCTAssertFalse(rt.applyResumeResponse(global, peer: nil, sessionId: nil, since: rt.store.readBarrier(nil)))
        XCTAssertTrue(rt.sessions.contains { $0.id == "b" && $0.needsYou })
        XCTAssertNil(rt.store.cursor(peer: nil, sessionId: "b"))
    }

    @MainActor func testStalePageAndReconnectCannotReplaceNewApprovalOrDropBufferedText() throws {
        let rt = try CoreFixture.runtime()
        rt.handlePush(try CoreFixture.push("a", seq: 1))
        rt.handlePush(try CoreFixture.push("ab", seq: 2))
        let before = rt.store.readBarrier(nil)
        rt.store.cancelPendingFlushes()
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "ab")
        XCTAssertFalse(rt.store.reducers[nil]!.sameGeneration(before))
        let ticket = rt.store.readBarrier(nil)
        rt.handlePush(try CoreFixture.push("new", seq: 3, kind: "permission"))
        let old = try page(through: 2, latest: 2, extra: #", "pendingPermissions":[]"#)
        rt.applyResumeResponse(old, peer: nil, sessionId: "s", since: ticket)
        XCTAssertEqual(rt.details["s"]?.entries.last?.status, "pending")
        let stale = try page(through: 4, latest: 4, snapshot: true, extra: #", "session":{"id":"s","title":"old","agentId":"a","modelId":"m","createdAt":"0","updatedAt":"1","entries":[]}"#)
        rt.applyResumeResponse(stale, peer: nil, sessionId: "s", since: before)
        XCTAssertEqual(rt.details["s"]?.entries.last?.text, "new")
        let missing = try page(through: 4, latest: 4, extra: #", "pendingPermissions":[{"id":"e"},{"id":"missing"}]"#)
        XCTAssertTrue(rt.applyResumeResponse(missing, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
    }

    @MainActor func testApprovalReconciliationRequiresMatchingFinalPageAndEpoch() throws {
        let rt = try CoreFixture.runtime()
        rt.handlePush(try CoreFixture.push("keep", seq: 3, kind: "permission"))
        let wrongWatermark = try page(through: 4, latest: 4, extra: #", "pendingPermissions":[],"approvalsSeq":5"#)
        XCTAssertTrue(rt.applyResumeResponse(wrongWatermark, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.details["s"]?.entries.first?.status, "pending")
        let old = try page(through: 9, latest: 9, extra: #", "pendingPermissions":[],"deleted":true"#)
        rt.handlePush(.init(peer: nil, epoch: "B", seq: 1, projection: .detail(try CoreFixture.detail("current"), running: true)))
        XCTAssertTrue(rt.applyResumeResponse(old, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.details["s"]?.entries.first?.text, "current")
        XCTAssertEqual(rt.store.cursor(peer: nil, sessionId: "s")?.epoch, "B")
    }

    @MainActor func testDesktopTerminalCodesAndTransportLossRetry() {
        XCTAssertEqual(RemoteDesktopStream.terminalCodes, [
            "replaced", "kicked", "stopped", "remote_disabled", "free_relay_desktop_disabled", "host_blocked",
            "restricted", "unsupported", "screen_permission", "input_permission", "encoder", "no_display",
            "invalid_target", "NOT_FOUND", "busy", "viewer_limit", "METHOD_NOT_FOUND", "unknown_method"
        ])
        XCTAssertFalse(RemoteDesktopStream.terminalCodes.contains("transport_lost"))
    }
}

extension SessionEventReducerTests {
    @MainActor func testMalformedPageCannotCommitAndMissingQuestionRequestsSnapshot() throws {
        let rt = try CoreFixture.runtime()
        rt.handlePush(try CoreFixture.push("body", seq: 1))
        let broken = try page(#"{"channel":"unknown","epoch":"A","sessionId":"s","seq":2}"#, through: 2, latest: 5, more: true)
        XCTAssertTrue(rt.applyResumeResponse(broken, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.store.cursor(peer: nil, sessionId: "s")?.seq, 1)
        let json = #"{"epoch":"A","fromSeq":1,"latestSeq":3,"hasMore":false,"requiresSnapshot":false,"events":[],"pendingPermissions":[],"pendingQuestions":[{"id":"q"}]}"#
        let missing = try JSONDecoder().decode(MobileResumeResponse.self, from: Data(json.utf8))
        XCTAssertTrue(rt.applyResumeResponse(missing, peer: nil, sessionId: "s", since: rt.store.readBarrier(nil)))
        XCTAssertEqual(rt.details["s"]?.entries.first?.text, "body")
    }

    @MainActor func testNetworkMonitorRestartInvalidatesPriorProbeGeneration() {
        let monitor = LanDiscovery()
        monitor.start()
        let initial = monitor.networkGeneration
        monitor.stop()
        monitor.start()
        defer { monitor.stop() }
        XCTAssertGreaterThan(monitor.networkGeneration, initial)
        XCTAssertFalse(monitor.isPathKnown)
    }
}
