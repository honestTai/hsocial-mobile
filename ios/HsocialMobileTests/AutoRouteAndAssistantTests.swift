import XCTest
@testable import hsocial

final class AutoRouteAndAssistantTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    // MARK: - Fastest relay choice, fallback, unreachable last

    func testFastestRelayChoiceAndTieBreaking() {
        let candidates = [
            "https://us.example.com/",
            "https://hk.example.com",
            "https://sg.example.com",
            "https://jp.example.com",
        ]
        let probes: [String: Int?] = [
            "https://us.example.com": 180,
            "https://hk.example.com": 38,
            "https://sg.example.com": 38,
            "https://jp.example.com": 72,
        ]
        let ranked = RelaySelector.rank(candidates: candidates, probes: probes)
        XCTAssertEqual(ranked, [
            "https://hk.example.com",
            "https://sg.example.com",
            "https://jp.example.com",
            "https://us.example.com",
        ])
    }

    func testUnreachableRelaysSortLast() {
        let candidates = [
            "https://down1.example.com",
            "https://slow.example.com",
            "https://down2.example.com",
            "https://fast.example.com",
        ]
        let probes: [String: Int?] = [
            "https://down1.example.com": nil,
            "https://slow.example.com": 120,
            "https://down2.example.com": nil,
            "https://fast.example.com": 24,
        ]
        let ranked = RelaySelector.rank(candidates: candidates, probes: probes)
        XCTAssertEqual(ranked, [
            "https://fast.example.com",
            "https://slow.example.com",
            "https://down1.example.com",
            "https://down2.example.com",
        ])
    }

    func testRelayRoundFallbackToNextRelayAndAfterDrop() {
        let candidates = [
            "https://r1.example.com",
            "https://r2.example.com",
            "https://r3.example.com",
        ]
        let probes: [String: Int?] = [
            "https://r1.example.com": 90,
            "https://r2.example.com": 30,
            "https://r3.example.com": nil,
        ]

        // Same-round fallback: fastest first, then next fastest, then unreachable last.
        var round = RelayRound(candidates: candidates, probes: probes)
        XCTAssertEqual(round.next(), "https://r2.example.com")
        XCTAssertEqual(round.next(), "https://r1.example.com")
        XCTAssertEqual(round.next(), "https://r3.example.com")
        XCTAssertNil(round.next())

        // After active relay r2 drops, reconnect immediately tries another relay first.
        var afterDrop = RelayRound(candidates: candidates, probes: probes, droppedOrigin: "https://r2.example.com")
        XCTAssertEqual(afterDrop.next(), "https://r1.example.com")
        XCTAssertEqual(afterDrop.next(), "https://r3.example.com")
        XCTAssertEqual(afterDrop.next(), "https://r2.example.com")
        XCTAssertNil(afterDrop.next())
    }

    func testFasterRelaySwitchThresholdPreventsFlapping() {
        // Exactly 30 ms and 30% faster (100 -> 70) => switch
        XCTAssertTrue(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: 100,
            candidateOrigin: "https://b.example.com",
            candidateLatencyMs: 70
        ))
        // 29 ms faster (100 -> 71) => do not switch
        XCTAssertFalse(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: 100,
            candidateOrigin: "https://b.example.com",
            candidateLatencyMs: 71
        ))
        // 50% faster but only 25 ms saved (50 -> 25) => do not switch
        XCTAssertFalse(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: 50,
            candidateOrigin: "https://b.example.com",
            candidateLatencyMs: 25
        ))
        // 50 ms saved but only 25% faster (200 -> 150) => do not switch
        XCTAssertFalse(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: 200,
            candidateOrigin: "https://b.example.com",
            candidateLatencyMs: 150
        ))
        // Same relay or unknown latency => do not switch
        XCTAssertFalse(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: 120,
            candidateOrigin: "https://a.example.com",
            candidateLatencyMs: 20
        ))
        XCTAssertFalse(RelaySelector.shouldSwitchToFasterRelay(
            currentOrigin: "https://a.example.com",
            currentLatencyMs: nil,
            candidateOrigin: "https://b.example.com",
            candidateLatencyMs: 20
        ))
    }

    @MainActor func testRelayDisplayNameUsesKnownRegionOrHostname() {
        XCTAssertEqual(RelaySelector.displayName(for: "https://hk.relay.example.com"), "香港中继")
        XCTAssertEqual(RelaySelector.displayName(for: "https://sg-1.example.com"), "新加坡中继")
        XCTAssertEqual(RelaySelector.displayName(for: "https://relay.mycompany.net:8443"), "relay.mycompany.net")
        XCTAssertEqual(ActiveTransport.lan(label: "192.168.1.2:18642").displayLabel, "局域网")
        XCTAssertEqual(ActiveTransport.relay(origin: "https://hk.example.com").relayHost, "hk.example.com")
    }

    // MARK: - Migration of saved policies

    func testSavedPolicyMigrationDecodesAllLegacyValuesAsAutomatic() throws {
        let base = #""hostId":"abc","hostStatic":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","name":"Mac","platform":"darwin","version":"0.4.0","pairedAt":0,"wasRemoved":false"#

        let lanOnlyJSON = #"{\#(base),"relays":["https://a.example.com"],"relayPolicy":"lanOnly"}"#
        let lanOnly = try decode(KnownHost.self, lanOnlyJSON)
        XCTAssertEqual(lanOnly.relayPolicy, .followHost)
        XCTAssertEqual(lanOnly.effectiveRelays, ["https://a.example.com"])

        let relayOnlyJSON = #"{\#(base),"relays":["https://a.example.com"],"relayPolicy":"relayOnly","customRelayOrigin":"https://custom.example.com/"}"#
        let relayOnly = try decode(KnownHost.self, relayOnlyJSON)
        XCTAssertEqual(relayOnly.relayPolicy, .followHost)
        XCTAssertEqual(relayOnly.customRelayOrigin, "https://custom.example.com")
        XCTAssertEqual(relayOnly.effectiveRelays, ["https://a.example.com", "https://custom.example.com"])

        // Duplicate custom relay is deduplicated; invalid custom relay is dropped safely.
        let customDupJSON = #"{\#(base),"relays":["https://a.example.com"],"relayPolicy":"custom","customRelayOrigin":"https://A.Example.com/"}"#
        let customDup = try decode(KnownHost.self, customDupJSON)
        XCTAssertEqual(customDup.relayPolicy, .followHost)
        XCTAssertEqual(customDup.effectiveRelays, ["https://a.example.com"])

        let invalidCustomJSON = #"{\#(base),"relays":["https://a.example.com"],"relayPolicy":"custom","customRelayOrigin":"https://bad.example.com#secret"}"#
        let invalidCustom = try decode(KnownHost.self, invalidCustomJSON)
        XCTAssertEqual(invalidCustom.relayPolicy, .followHost)
        XCTAssertNil(invalidCustom.customRelayOrigin)
        XCTAssertEqual(invalidCustom.effectiveRelays, ["https://a.example.com"])
    }

    // MARK: - Optional bot/draft JSON fields & MainAssistantSelector

    func testDecodeOptionalEmailDraftAndLegacyDraft() throws {
        let emailDraftJSON = """
        {
          "id": "drf_1",
          "botId": "bot_1",
          "botHandle": "assistant",
          "botName": "助理",
          "title": "回复：周五评审",
          "platform": "gmail",
          "actionType": "email",
          "content": "好的，周五下午三点准时参加。",
          "email": {
            "to": ["alex@example.com"],
            "cc": ["pm@example.com"],
            "subject": "Re: 周五评审"
          },
          "status": "pending",
          "createdAt": "2026-12-24T04:00:00Z"
        }
        """
        let emailDraft = try decode(BotDraftApproval.self, emailDraftJSON)
        XCTAssertTrue(emailDraft.isEmail)
        XCTAssertEqual(emailDraft.email?.to, ["alex@example.com"])
        XCTAssertEqual(emailDraft.email?.cc, ["pm@example.com"])
        XCTAssertEqual(emailDraft.email?.subject, "Re: 周五评审")

        // Older host draft without `email` object must still decode cleanly.
        let legacyDraftJSON = """
        {
          "id": "drf_2",
          "botId": "bot_1",
          "botHandle": "assistant",
          "botName": "助理",
          "title": "发布帖子",
          "platform": "x",
          "actionType": "publish",
          "content": "Hello",
          "status": "pending",
          "createdAt": "2026-12-24T04:00:00Z"
        }
        """
        let legacyDraft = try decode(BotDraftApproval.self, legacyDraftJSON)
        XCTAssertFalse(legacyDraft.isEmail)
        XCTAssertNil(legacyDraft.email)
    }

    func testDecodeBotOptionalNeedsAndRoutinesAndOlderHostPayload() throws {
        let modernBotJSON = """
        {
          "id": "bot_1",
          "handle": "assistant",
          "name": "个人助理",
          "avatar": "sparkles",
          "accent": "#2563EB",
          "description": "日常助理",
          "roleMarkdown": "",
          "enabled": true,
          "agentId": "codex",
          "modelId": "gpt-5.5",
          "targetHostId": "local",
          "permissionCeiling": "confirm_writes",
          "requireApprovalForWrites": true,
          "allowedPlatforms": [],
          "rateLimits": {"maxActionsPerHour": 30, "maxActionsPerDay": 150, "cooldownSec": 10},
          "circuitBreaker": {"tripped": false},
          "memory": [],
          "workLedger": [],
          "stats": {"totalRuns": 1, "todayRuns": 1, "hourRuns": 1},
          "needs": [{"kind": "google", "title": "Gmail 和日历"}],
          "routines": [{"id": "rt_1", "title": "晨间邮件汇总", "scheduleText": "每天 08:30", "enabled": true}],
          "createdAt": "2026-12-24T04:00:00Z",
          "updatedAt": "2026-12-24T04:00:00Z"
        }
        """
        let modern = try decode(BotSummary.self, modernBotJSON)
        XCTAssertEqual(modern.needs?.count, 1)
        XCTAssertEqual(modern.needs?.first?.kind, "google")
        XCTAssertEqual(modern.needs?.first?.title, "Gmail 和日历")
        XCTAssertEqual(modern.routines?.count, 1)
        XCTAssertEqual(modern.routines?.first?.id, "rt_1")
        XCTAssertEqual(modern.routines?.first?.scheduleText, "每天 08:30")
        XCTAssertEqual(modern.routines?.first?.enabled, true)

        // Older host payload without `needs` or `routines` must decode cleanly with nil values.
        let olderBotJSON = modernBotJSON
            .replacingOccurrences(of: #""needs": [{"kind": "google", "title": "Gmail 和日历"}],"#, with: "")
            .replacingOccurrences(of: #""routines": [{"id": "rt_1", "title": "晨间邮件汇总", "scheduleText": "每天 08:30", "enabled": true}],"#, with: "")
        let older = try decode(BotSummary.self, olderBotJSON)
        XCTAssertNil(older.needs)
        XCTAssertNil(older.routines)
    }

    func testMainAssistantSelectorPrefersSavedThenOnlineHeadlessThenFirst() throws {
        let rawBot = """
        {
          "id": "ID", "handle": "h", "name": "N", "avatar": "sparkles", "accent": "#2563EB",
          "description": "", "roleMarkdown": "", "enabled": true, "agentId": "codex", "modelId": "m",
          "targetHostId": "local", "permissionCeiling": "confirm_writes", "requireApprovalForWrites": true,
          "allowedPlatforms": [], "rateLimits": {"maxActionsPerHour": 10, "maxActionsPerDay": 50, "cooldownSec": 0},
          "circuitBreaker": {"tripped": false}, "memory": [], "workLedger": [],
          "stats": {"totalRuns": 0, "todayRuns": 0, "hourRuns": 0}, "createdAt": "0", "updatedAt": "0"
        }
        """
        let b1 = try decode(BotSummary.self, rawBot.replacingOccurrences(of: "\"ID\"", with: "\"b1\""))
        let b2 = try decode(BotSummary.self, rawBot.replacingOccurrences(of: "\"ID\"", with: "\"b2\""))
        let items = [
            HostedBotItem(hostId: "mac", viaHostId: nil, viaHostName: nil, hostName: "Mac", hostPlatform: "darwin", bot: b1),
            HostedBotItem(hostId: "vps", viaHostId: nil, viaHostName: nil, hostName: "VPS", hostPlatform: "linux", bot: b2),
        ]

        // 1. Saved last opened wins
        let pickedSaved = MainAssistantSelector.pick(bots: items, lastOpenedKey: "mac:b1") { $0.hostId == "vps" }
        XCTAssertEqual(pickedSaved?.bot.id, "b1")

        // 2. Otherwise online headless/Linux wins
        let pickedHeadless = MainAssistantSelector.pick(bots: items, lastOpenedKey: nil) { $0.hostId == "vps" }
        XCTAssertEqual(pickedHeadless?.bot.id, "b2")

        // 3. Otherwise first
        let pickedFirst = MainAssistantSelector.pick(bots: items, lastOpenedKey: nil) { _ in false }
        XCTAssertEqual(pickedFirst?.bot.id, "b1")
    }

    func testAssistantsLiveOnlyOnServers() {
        func target(_ platform: String, headless: Bool) -> ControlTarget {
            ControlTarget(hostId: "h", viaHostId: nil, viaHostName: nil, name: "h", platform: platform, headless: headless,
                          online: true, usable: true, transportLabel: "LAN", latencyMs: nil, grant: "full",
                          sessionCount: 0, runningCount: 0, pendingCount: 0)
        }
        XCTAssertTrue(target("linux", headless: true).hostsAssistants)
        XCTAssertTrue(target("linux", headless: false).hostsAssistants)
        XCTAssertFalse(target("darwin", headless: false).hostsAssistants)
        XCTAssertFalse(target("win32", headless: false).hostsAssistants)
    }

    func testBaseNeedsAnAccountOnlyWhenTheServerSaysSo() throws {
        func bot(_ base: String) throws -> BotSummary {
            try decode(BotSummary.self, """
            {"id":"b","handle":"h","name":"N","avatar":"sparkles","accent":"#2563EB","description":"","roleMarkdown":"",
             "enabled":true,\(base),"modelId":"m","targetHostId":"local","permissionCeiling":"confirm_writes",
             "requireApprovalForWrites":true,"allowedPlatforms":[],"rateLimits":{"maxActionsPerHour":1,"maxActionsPerDay":1,"cooldownSec":0},
             "circuitBreaker":{"tripped":false},"memory":[],"workLedger":[],"stats":{"totalRuns":0,"todayRuns":0,"hourRuns":0},
             "createdAt":"0","updatedAt":"0"}
            """)
        }
        func snapshot(_ signIns: String) throws -> BotsSnapshot {
            try decode(BotsSnapshot.self, "{\"bots\":[],\"drafts\":[]\(signIns)}")
        }
        let agents = try decode([AgentInfo].self, """
        [{"id":"codex","name":"Codex","installed":true,"models":[],"defaultModel":""},
         {"id":"claude-code","name":"Claude Code","installed":true,"models":[],"defaultModel":""},
         {"id":"kimi","name":"Kimi","installed":false,"models":[],"defaultModel":""}]
        """)
        let auto = try bot(#""agentId":"codex""#)
        let chosen = try bot(#""agentAuto":false,"agentId":"codex""#)
        XCTAssertTrue(auto.baseIsAuto, "older servers do not send agentAuto")
        XCTAssertFalse(chosen.baseIsAuto)

        let none = try snapshot(#","signIns":{"codex":false,"claude-code":false}"#)
        let other = try snapshot(#","signIns":{"codex":false,"claude-code":true}"#)
        let unknown = try snapshot(#","signIns":{"codex":null,"claude-code":false}"#)
        XCTAssertTrue(none.baseNeedsAccount(auto, agents: agents))
        XCTAssertTrue(none.baseNeedsAccount(chosen, agents: agents))
        XCTAssertFalse(other.baseNeedsAccount(auto, agents: agents))
        XCTAssertTrue(other.baseNeedsAccount(chosen, agents: agents))
        XCTAssertFalse(unknown.baseNeedsAccount(auto, agents: agents))
        XCTAssertFalse(unknown.baseNeedsAccount(chosen, agents: agents))
        XCTAssertFalse(try snapshot("").baseNeedsAccount(auto, agents: agents))
        XCTAssertFalse(none.baseNeedsAccount(auto, agents: []))
    }

    func testDevicesIntroducedByAPairedComputerConnectDirectly() throws {
        let key = Data(repeating: 5, count: 32)
        func peer(_ id: String, _ extra: String) throws -> MeshPeerInfo {
            try decode(MeshPeerInfo.self, #"{"hostId":"\#(id)","name":"\#(id)","platform":"linux","headless":true,"online":true\#(extra)}"#)
        }
        let direct = #","direct":{"hostStatic":"\#(key.base64URL)","addresses":["10.0.0.9:18642"],"relays":["https://relay.example.com"]}"#
        let peers = [try peer("server", direct), try peer("old", ""), try peer("known", direct), try peer("gone", direct + #","revoked":true"#),
                     try peer("broken", #","direct":{"hostStatic":"AAAA"}"#)]
        var mac = KnownHost(hostId: "mac", hostStatic: Data(repeating: 1, count: 32), relays: [], name: "Mac")
        let found = KnownHost.introduced(by: mac, peers: peers, known: ["mac", "known"])
        XCTAssertEqual(found.map(\.hostId), ["server"])
        XCTAssertEqual(found[0].hostStatic, key)
        XCTAssertEqual(found[0].relays, ["https://relay.example.com"])
        XCTAssertEqual(found[0].addresses, ["10.0.0.9:18642"])
        XCTAssertTrue(found[0].headless)

        let stored = try JSONDecoder().decode(KnownHost.self, from: JSONEncoder().encode(found[0]))
        XCTAssertEqual(stored.introducedBy, "mac")
        // 自动互联来的设备不再继续介绍别的设备。
        mac.introducedBy = "other"
        XCTAssertTrue(KnownHost.introduced(by: mac, peers: peers, known: []).isEmpty)
    }
}
