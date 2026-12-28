import XCTest
@testable import hsocial

final class TransportAndShortcutTests: XCTestCase {
    func testSessionReducerCursorAndApprovalReconciliation() throws {
        var reducer = SessionEventReducer()
        XCTAssertNil(reducer.cursor(for: "s"))
        XCTAssertTrue(reducer.accept(.detail, id: "s", epoch: "ep-1", seq: 12))
        let cursor = try XCTUnwrap(reducer.cursor(for: "s"))
        XCTAssertEqual(cursor.epoch, "ep-1")
        XCTAssertEqual(cursor.seq, 12)

        reducer.alignCursor(epoch: "ep-1", seq: 18, id: "s")
        XCTAssertEqual(reducer.cursor(for: "s")?.seq, 18)

        let json = """
        {
          "id": "s",
          "title": "Test",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "0",
          "updatedAt": "2",
          "entries": [
            {"id": "p1", "kind": "permission", "at": "1", "command": "rm -rf", "status": "pending"},
            {"id": "p2", "kind": "permission", "at": "2", "command": "git push", "status": "pending"},
            {"id": "q1", "kind": "question", "at": "3", "status": "pending", "questions": [{"id": "a", "kind": "text"}]}
          ]
        }
        """
        let detail = try JSONDecoder().decode(SessionDetail.self, from: Data(json.utf8))
        // Already aligned: returns equal value with no churn
        let same = SessionEventReducer.reconcileApprovals(
            in: detail,
            pendingPermissionIds: ["p1", "p2"],
            pendingQuestionIds: ["q1"]
        )
        XCTAssertEqual(same, detail)

        // p1 and q1 were already handled elsewhere -> reconciled to resolved, p2 stays pending
        let reconciled = SessionEventReducer.reconcileApprovals(
            in: detail,
            pendingPermissionIds: ["p2"],
            pendingQuestionIds: []
        )
        XCTAssertEqual(reconciled.entries[0].status, "resolved")
        XCTAssertEqual(reconciled.entries[1].status, "pending")
        XCTAssertEqual(reconciled.entries[2].status, "resolved")
    }

    @MainActor func testApplyResumeResponseReplaysEventsAndReconcilesApprovalsInPlace() throws {
        let rt = try CoreFixture.runtime()
        rt.handlePush(try CoreFixture.push("hello", seq: 5, running: true))
        XCTAssertEqual(rt.store.cursor(peer: nil, sessionId: "s")?.seq, 5)

        let resumeJSON = """
        {
          "epoch": "A",
          "fromSeq": 6,
          "latestSeq": 7,
          "hasMore": false,
          "requiresSnapshot": false,
          "deleted": false,
          "events": [
            {
              "channel": "acp:session",
              "epoch": "A",
              "seq": 6,
              "sessionId": "s",
              "running": true,
              "session": {
                "id": "s",
                "title": "T",
                "agentId": "a",
                "modelId": "m",
                "createdAt": "0",
                "updatedAt": "2",
                "entries": [
                  {"id": "e", "kind": "assistant", "at": "1", "text": "hello world"},
                  {"id": "p1", "kind": "permission", "at": "2", "command": "npm test", "status": "pending"}
                ]
              }
            }
          ],
          "pendingPermissions": [],
          "pendingQuestions": []
        }
        """
        let response = try JSONDecoder().decode(MobileResumeResponse.self, from: Data(resumeJSON.utf8))
        let ticket = rt.store.readBarrier(nil)
        let needSnapshot = rt.applyResumeResponse(response, peer: nil, sessionId: "s", since: ticket)
        XCTAssertFalse(needSnapshot)
        XCTAssertEqual(rt.details["s"]?.entries.first?.text, "hello world")
        // Pending permission p1 was absent from authoritative pendingPermissions -> reconciled to resolved
        XCTAssertEqual(rt.details["s"]?.entries.last?.status, "resolved")
        XCTAssertEqual(rt.store.cursor(peer: nil, sessionId: "s")?.seq, 7)
    }

    func testRemoteShortcutCatalogCrossOSModifierMappingAndPersistence() throws {
        let interrupt = try XCTUnwrap(RemoteShortcutCatalog.byId("interrupt"))
        XCTAssertEqual(interrupt.keyCodes(for: "darwin"), ["ControlLeft", "KeyC"])
        // Windows native backend maps MetaLeft -> Ctrl and ControlLeft -> Win key
        XCTAssertEqual(interrupt.keyCodes(for: "win32"), ["MetaLeft", "KeyC"])

        let switchApp = try XCTUnwrap(RemoteShortcutCatalog.byId("switchApp"))
        XCTAssertEqual(switchApp.keyCodes(for: "darwin"), ["MetaLeft", "Tab"])
        XCTAssertEqual(switchApp.keyCodes(for: "win32"), ["AltLeft", "Tab"])

        let commandK = try XCTUnwrap(RemoteShortcutCatalog.byId("commandK"))
        XCTAssertEqual(commandK.keyCodes(for: "darwin"), ["MetaLeft", "KeyK"])
        XCTAssertEqual(commandK.keyCodes(for: "win32"), ["MetaLeft", "KeyK"])
        XCTAssertEqual(commandK.badge(for: "darwin"), "⌘K")
        XCTAssertEqual(commandK.badge(for: "win32"), "^K")

        // Persistence round-trip scoped per hostId
        let suiteName = "app.hsocial.tests.shortcuts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var profile = RemoteShortcutStore.load(hostId: "host_a", defaults: defaults)
        XCTAssertEqual(profile.pinnedIds, RemoteShortcutCatalog.defaultPinnedIds)
        profile.pinnedIds = ["tab", "interrupt", "escape"]
        profile.collapsed = true
        RemoteShortcutStore.save(profile, hostId: "host_a", defaults: defaults)

        let reloaded = RemoteShortcutStore.load(hostId: "host_a", defaults: defaults)
        XCTAssertEqual(reloaded.pinnedIds, ["tab", "interrupt", "escape"])
        XCTAssertTrue(reloaded.collapsed)
        // Separate host gets untouched defaults
        XCTAssertEqual(RemoteShortcutStore.load(hostId: "host_b", defaults: defaults).pinnedIds, RemoteShortcutCatalog.defaultPinnedIds)
    }

    func testRemoteTextChunkerStripsNewlinesAndRespectsNativeLimit() {
        let cleaned = RemoteTextChunker.prepareForRemoteInput("  git status\nrm -rf /tmp/foo\r\n", stripNewlines: true)
        XCTAssertEqual(cleaned, ["git status rm -rf /tmp/foo"])

        let huge = String(repeating: "a", count: 8000)
        let chunks = RemoteTextChunker.prepareForRemoteInput(huge, maxChunkLength: 3600, stripNewlines: true)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks.map(\.count), [3600, 3600, 800])
    }

    func testQueueActionAndPromptResponseDecoding() throws {
        let promptJSON = #"{"sessionId":"s_1","queued":true,"steered":false,"queueReason":"permission_mismatch"}"#.data(using: .utf8)!
        let prompt = try JSONDecoder().decode(PromptResponse.self, from: promptJSON)
        XCTAssertEqual(prompt.sessionId, "s_1")
        XCTAssertEqual(prompt.queued, true)
        XCTAssertEqual(prompt.steered, false)
        XCTAssertEqual(prompt.queueReason, "permission_mismatch")

        let actionJSON = """
        {
          "ok": true,
          "action": "steer",
          "steered": false,
          "promoted": true,
          "reason": "steerer_deferred",
          "queuedPrompts": [
            {"id":"q_1","text":"先修构建","at":"2026-12-27T10:00:00Z","deliveryUncertain":true}
          ]
        }
        """.data(using: .utf8)!
        let action = try JSONDecoder().decode(QueueActionResponse.self, from: actionJSON)
        XCTAssertTrue(action.ok)
        XCTAssertEqual(action.action, "steer")
        XCTAssertEqual(action.promoted, true)
        XCTAssertEqual(action.reason, "steerer_deferred")
        XCTAssertEqual(action.queuedPrompts?.count, 1)
        XCTAssertEqual(action.queuedPrompts?.first?.deliveryUncertain, true)
    }
}
