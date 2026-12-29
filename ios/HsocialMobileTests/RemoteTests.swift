import XCTest
@testable import hsocial

final class RemoteTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    func testQuestionsDecodeAndUnknownEntriesDoNotBreakTheConversation() throws {
        let detail = try decode(SessionDetail.self, #"{"id":"s","title":"T","agentId":"codex","modelId":"m","createdAt":"0","updatedAt":"1","usage":{"contextUsed":50,"contextSize":200},"plan":{"entries":[{"content":"A","status":"completed"},{"content":"B","status":"in_progress"}]},"entries":[{"id":"x","kind":"hologram","at":"0"},{"id":"q","kind":"question","status":"pending","at":"1","questions":[{"id":"way","kind":"single","options":[{"id":"a","label":"A"}]}]},{"id":"old","kind":"question","status":"answered","at":"1","questions":[{"id":"way","kind":"text"}]}]}"#)
        XCTAssertEqual(detail.entries.first?.kind, .unknown)
        XCTAssertEqual(detail.pendingQuestions.map(\.id), ["q"])
        XCTAssertEqual(detail.contextFraction, 0.25)
        XCTAssertEqual(detail.planProgress?.done, 1)
        XCTAssertEqual(detail.planProgress?.current, "B")
    }

    func testQuestionDraftAnswers() {
        let options = [AgentQuestion.Option(id: "a", label: "A"), .init(id: "b", label: "B", recommended: true)]
        let single = AgentQuestion(id: "q", kind: "single", options: options)
        var draft = QuestionDraft(single)
        XCTAssertEqual(draft.answer(single), .string("b"))
        draft.toggle("a", in: single)
        XCTAssertEqual(draft.answer(single), .string("a"))
        draft.toggle("a", in: single)
        XCTAssertNil(draft.answer(single))
        XCTAssertFalse(draft.isReady(single))

        let multi = AgentQuestion(id: "q", kind: "multi", options: options)
        var many = QuestionDraft(multi)
        many.toggle("a", in: multi)
        many.custom = " 其他 "
        XCTAssertEqual(many.answer(multi), .array([.string("a"), .string("b"), .string("其他")]))

        XCTAssertEqual(QuestionDraft(AgentQuestion(id: "q", kind: "boolean", defaultValue: .bool(false))).answer(AgentQuestion(id: "q", kind: "boolean")), .bool(false))
        let number = AgentQuestion(id: "q", kind: "number", required: false)
        var typed = QuestionDraft(number)
        XCTAssertTrue(typed.isReady(number))
        typed.custom = "abc"
        XCTAssertFalse(typed.isReady(number))
        typed.custom = "3"
        XCTAssertEqual(typed.answer(number), .number(3))
    }

    func testQuestionsCountAsNeedingYouButCannotBeQuicklyApproved() {
        func digest(_ questions: Int?, _ commands: [String]) -> SessionDigest {
            SessionDigest(id: "s", title: "", agentId: "codex", modelId: "m", createdAt: "0", updatedAt: "1", running: true, tone: .idle, line: "",
                          pending: commands.map { PendingPermission(id: $0, command: $0, at: "0", destructive: nil) }, questionCount: questions)
        }
        func items(_ d: SessionDigest) -> [NeedsYouItem] {
            NeedsYouItem.all(in: d, hostId: "pc", viaHostId: nil, viaHostName: nil, hostName: "PC", hostPlatform: "darwin")
        }
        XCTAssertFalse(digest(nil, []).needsYou)
        XCTAssertTrue(digest(2, []).needsYou)
        let mixed = items(digest(2, ["ls"]))
        XCTAssertEqual(mixed.map(\.isQuestion), [false, true])
        XCTAssertEqual(mixed.map(\.fitsQuickApproval), [true, false])
        XCTAssertFalse(items(digest(nil, ["ls\nrm x"]))[0].fitsQuickApproval)
        XCTAssertFalse(items(digest(nil, [String(repeating: "a", count: 81)]))[0].fitsQuickApproval)
    }

    func testViewportMapsTouchesToRemotePixels() throws {
        var v = RemoteViewport()
        v.layout(container: CGSize(width: 400, height: 800), content: CGSize(width: 800, height: 400))
        XCTAssertEqual(v.frame, CGRect(x: 0, y: 300, width: 400, height: 200))
        XCTAssertNil(v.remotePoint(CGPoint(x: 200, y: 100)), "taps on the letterbox are ignored")
        XCTAssertEqual(v.remotePoint(CGPoint(x: 200, y: 400)), CGPoint(x: 400, y: 200))

        let anchor = CGPoint(x: 100, y: 400)
        let before = try XCTUnwrap(v.remotePoint(anchor))
        v.magnify(5, around: anchor)
        let after = try XCTUnwrap(v.remotePoint(anchor))
        XCTAssertEqual(after.x, before.x, accuracy: 0.5)
        XCTAssertEqual(after.y, before.y, accuracy: 0.5)
        v.magnify(100, around: anchor)
        XCTAssertEqual(v.zoom, RemoteViewport.maxZoom)
        v.move(CGPoint(x: 99_999, y: 0))
        XCTAssertEqual(v.frame.minX, 0, accuracy: 0.01)
        v.follow(CGPoint(x: 799, y: 200))
        XCTAssertLessThanOrEqual(v.viewPoint(CGPoint(x: 799, y: 200)).x, 400)
        v.magnify(0.001, around: anchor)
        XCTAssertEqual(v.pan, .zero)
    }

    func testDesktopVideoPacketMatchesTheBridge() throws {
        let raw = Data([1, 1, 0, 0, 1, 2, 0x0A, 0x00, 0x06, 0x76, 0, 4, 1, 0x64, 0, 0x33, 9, 8, 7])
        let p = try XCTUnwrap(DesktopVideoPacket(raw))
        XCTAssertTrue(p.key)
        XCTAssertEqual([Int(p.seq), p.width, p.height], [258, 2560, 1654])
        XCTAssertEqual(p.config, Data([1, 0x64, 0, 0x33]))
        XCTAssertEqual(p.data, Data([9, 8, 7]))
        XCTAssertEqual(DesktopVideoPacket((Data([0]) + raw).dropFirst())?.width, 2560, "a slice keeps its parent's indices")
        XCTAssertNil(DesktopVideoPacket(raw.prefix(14)))
    }

    func testDoubleClickNeedsTwoCloseTaps() {
        var c = ClickCounter()
        XCTAssertEqual(c.tap(at: .zero, time: 1), 1)
        XCTAssertEqual(c.tap(at: CGPoint(x: 5, y: 5), time: 1.2), 2)
        XCTAssertEqual(c.tap(at: CGPoint(x: 90, y: 5), time: 1.3), 1)
        XCTAssertEqual(c.tap(at: CGPoint(x: 90, y: 5), time: 2), 1)
    }

    func testShortcutKeys() {
        XCTAssertEqual(DesktopKeys.code(for: "c"), "KeyC")
        XCTAssertEqual(DesktopKeys.code(for: "3"), "Digit3")
        XCTAssertNil(DesktopKeys.code(for: "你"))
        XCTAssertEqual(DesktopKeys.chord(["MetaLeft", "KeyC"]).map { "\($0["code"]?.string ?? "")\($0["down"]?.bool == true ? "+" : "-")" }, ["MetaLeft+", "KeyC+", "KeyC-", "MetaLeft-"])
    }

    func testRemoteStatusDecodesDenialAndOwnership() throws {
        let denied = try decode(RemoteStatus.self, #"{"allowed":false,"reason":"switch","hop":"target"}"#)
        XCTAssertFalse(denied.allowed)
        XCTAssertEqual(denied.reason, "switch")
        let list = try decode(RemoteTerminalList.self, #"{"terminals":[{"id":"a","name":"zsh","exitCode":null,"agent":true,"held":false},{"id":"b","name":"zsh","agent":true,"held":true},{"id":"c","name":"zsh","exitCode":0,"agent":false,"held":false}]}"#)
        XCTAssertEqual(list.terminals.map(\.writable), [false, true, false])
    }

    func testSystemStatsDecodeAndOldHostsStayEmpty() throws {
        let s = try decode(SystemStats.self, #"{"cpuPercent":12,"memUsedMB":6144,"memPercent":38,"totalMemMB":16384,"cpuCores":8,"loadAvg":[1.25,0.9,0.7],"diskTotalMB":500000,"diskFreeMB":200000,"diskPercent":60}"#)
        XCTAssertEqual([s.cpuPercent, s.memUsedMB, s.memPercent, s.totalMemMB, s.cpuCores, s.diskPercent], [12, 6144, 38, 16384, 8, 60])
        XCTAssertEqual(s.loadAvg?.first, 1.25)
        let windows = try decode(SystemStats.self, #"{"cpuPercent":5,"memPercent":20,"loadAvg":null}"#)
        XCTAssertNil(windows.loadAvg)
        XCTAssertNil(windows.totalMemMB)
        XCTAssertNil(try decode(SystemStats.self, "{}").cpuPercent)
    }

    func testSavedPoliciesMigrateToAutomaticAndKeepCustomCandidate() throws {
        var host = KnownHost(hostId: "pc", hostStatic: Data(repeating: 1, count: 32), relays: ["https://host.example.com"], name: "PC")
        host.customRelayOrigin = "https://mine.example.com"
        host.relayPolicy = .relayOnly
        let saved = try JSONDecoder().decode(KnownHost.self, from: JSONEncoder().encode(host))
        XCTAssertEqual(saved.relayPolicy, .followHost)
        XCTAssertEqual(saved.effectiveRelays, ["https://host.example.com", "https://mine.example.com"])
        host.relayPolicy = .lanOnly
        XCTAssertEqual(host.effectiveRelays, ["https://host.example.com", "https://mine.example.com"])
        host.customRelayOrigin = nil
        XCTAssertEqual(host.effectiveRelays, ["https://host.example.com"])
    }

    func testThreadBlockSkipsEmptyAssistantEntriesAndGroupsWork() throws {
        let raw = #"""
        [
          {"id":"u1","kind":"user","at":"1","text":"hi"},
          {"id":"t1","kind":"thought","at":"2","text":"thinking"},
          {"id":"tool1","kind":"tool","at":"3","title":"ls","status":"done"},
          {"id":"a_empty","kind":"assistant","at":"4","text":"   \n  "},
          {"id":"a_ok","kind":"assistant","at":"5","text":"done"}
        ]
        """#
        let entries = try decode([SessionEntry].self, raw)
        let blocks = ThreadBlock.group(entries)
        XCTAssertEqual(blocks.map(\.id), ["u1", "work-t1", "a_ok"])
        XCTAssertTrue(MarkdownBlock.parse("   \n\n  ").isEmpty)
    }

    func testCollabToolEntryLiftsOutOfWorkGroupAndDecodesRemoteOrigin() throws {
        let raw = #"""
        {
          "id": "s1",
          "title": "Main",
          "agentId": "antigravity",
          "modelId": "gemini-4",
          "createdAt": "2026-12-28T10:00:00.000Z",
          "updatedAt": "2026-12-28T10:01:00.000Z",
          "remoteOrigin": {
            "hostId": "host_mac",
            "hostName": "MacBook Pro",
            "platform": "darwin",
            "sessionId": "parent_1",
            "sessionTitle": "架构联调",
            "collabId": "clb_1"
          },
          "collabs": [
            {
              "id": "clb_1",
              "scope": "device",
              "action": "start_session",
              "direction": "outbound",
              "status": "running",
              "sourceHost": {"hostId": "host_mac", "hostName": "MacBook Pro", "platform": "darwin"},
              "targetHost": {"hostId": "host_linux", "hostName": "Linux Server", "platform": "linux", "headless": true},
              "targetAgentId": "codex",
              "role": "后端联调",
              "startedAt": "2026-12-28T10:00:00.000Z"
            }
          ],
          "entries": [
            {"id": "u1", "kind": "user", "at": "1", "text": "dispatch"},
            {"id": "tool1", "kind": "tool", "at": "2", "title": "read", "status": "done"},
            {
              "id": "tool_collab",
              "kind": "tool",
              "at": "3",
              "title": "启动子智能体会话",
              "status": "running",
              "collab": {
                "id": "clb_1",
                "scope": "device",
                "action": "start_session",
                "direction": "outbound",
                "status": "running",
                "sourceHost": {"hostId": "host_mac", "hostName": "MacBook Pro", "platform": "darwin"},
                "targetHost": {"hostId": "host_linux", "hostName": "Linux Server", "platform": "linux", "headless": true},
                "targetAgentId": "codex",
                "role": "后端联调",
                "startedAt": "2026-12-28T10:00:00.000Z"
              }
            }
          ]
        }
        """#
        let detail = try decode(SessionDetail.self, raw)
        XCTAssertEqual(detail.remoteOrigin?.hostId, "host_mac")
        XCTAssertEqual(detail.remoteOrigin?.collabId, "clb_1")
        XCTAssertEqual(detail.activeCollab?.targetHostId, "host_linux")
        XCTAssertEqual(detail.activeCollab?.liveLine, "正在与「Linux Server」协作 · 后端联调")
        let blocks = ThreadBlock.group(detail.entries)
        XCTAssertEqual(blocks.map(\.id), ["u1", "work-tool1", "tool_collab"])
        if case .collab(let entry) = blocks[2] {
            XCTAssertEqual(entry.collab?.targetHost?.hostName, "Linux Server")
        } else {
            XCTFail("collab tool entry should lift into .collab block")
        }
    }
}
