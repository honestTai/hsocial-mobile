import CryptoKit
import Network
import XCTest
@testable import hsocial

/// 1. Cacophony 公开 Noise 测试向量（IK / IKpsk1，25519 + ChaChaPoly + SHA256）
/// 2. Node (mobile-noise.mjs) ↔ Swift (Noise.swift) 跨语言互通向量（含分桶、raw-deflate、6位确认码、二进制配对链接）
final class E2ETests: XCTestCase {
    struct CacophonyVector: Decodable {
        struct Msg: Decodable { let payload: String; let ciphertext: String }
        let protocol_name: String
        let init_prologue: String
        let init_psks: [String]?
        let init_static: String
        let init_ephemeral: String
        let init_remote_static: String
        let resp_prologue: String
        let resp_static: String
        let resp_ephemeral: String
        let handshake_hash: String
        let messages: [Msg]
    }

    struct InteropVector: Decodable {
        let iniStaticSeed, iniEphSeed, respStaticPub, psk: String
        let msg1, msg2, handshakeHash, pairCode, deviceId, hostId: String
        let h2cSmallFrame, h2cDeflateFrame, bigText, link, linkV2LanOnly, linkV2Both: String
    }

    private func loadJSON<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let url = try XCTUnwrap(Bundle(for: E2ETests.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    func testCacophonyStandardNoiseVectors() throws {
        let vectors = try loadJSON("noise-vectors", as: [CacophonyVector].self)
        XCTAssertEqual(vectors.count, 2)
        for v in vectors {
            let psk = try v.init_psks?.first.map { try XCTUnwrap(Data(hex: $0)) }
            let iniS = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.init_static)))
            let iniE = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.init_ephemeral)))
            let respS = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.resp_static)))
            let respE = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.resp_ephemeral)))

            let ini = try NoiseHandshake(
                initiator: true, s: iniS, rs: XCTUnwrap(Data(hex: v.init_remote_static)),
                psk: psk, prologue: XCTUnwrap(Data(hex: v.init_prologue)), fixedE: iniE
            )
            let resp = try NoiseHandshake(
                initiator: false, s: respS, psk: psk,
                prologue: XCTUnwrap(Data(hex: v.resp_prologue)), fixedE: respE
            )

            let m0 = v.messages[0]
            let c0 = try ini.writeMessage1(payload: XCTUnwrap(Data(hex: m0.payload)))
            XCTAssertEqual(c0.hexLower, m0.ciphertext, v.protocol_name)
            XCTAssertEqual(try resp.readMessage1(c0).hexLower, m0.payload, v.protocol_name)

            let m1 = v.messages[1]
            let w = try resp.writeMessage2(payload: XCTUnwrap(Data(hex: m1.payload)))
            XCTAssertEqual(w.message.hexLower, m1.ciphertext, v.protocol_name)
            let r = try ini.readMessage2(w.message)
            XCTAssertEqual(r.payload.hexLower, m1.payload, v.protocol_name)

            XCTAssertEqual(ini.handshakeHash.hexLower, v.handshake_hash, v.protocol_name)
            XCTAssertEqual(resp.handshakeHash.hexLower, v.handshake_hash, v.protocol_name)

            for (idx, m) in v.messages.dropFirst(2).enumerated() {
                let fromIni = idx % 2 == 0
                let tx = fromIni ? r.send : w.send
                let rx = fromIni ? w.recv : r.recv
                let ct = try tx.encrypt(ad: Data(), plaintext: XCTUnwrap(Data(hex: m.payload)))
                XCTAssertEqual(ct.hexLower, m.ciphertext)
                let pt = try rx.decrypt(ad: Data(), ciphertext: ct)
                XCTAssertEqual(pt.hexLower, m.payload)
            }
        }
    }

    func testNodeSwiftInterop() throws {
        let v = try loadJSON("interop-vectors", as: InteropVector.self)
        let iniS = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.iniStaticSeed)))
        let iniE = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: XCTUnwrap(Data(hex: v.iniEphSeed)))
        XCTAssertEqual(NoiseHandshake.deviceId(for: iniS.publicKey.rawRepresentation), v.deviceId)

        let ini = try NoiseHandshake(
            initiator: true, s: iniS, rs: XCTUnwrap(Data(hex: v.respStaticPub)),
            psk: XCTUnwrap(Data(hex: v.psk)), fixedE: iniE
        )
        let msg1 = try ini.writeMessage1()
        XCTAssertEqual(msg1.hexLower, v.msg1)

        let res = try ini.readMessage2(XCTUnwrap(Data(hex: v.msg2)))
        XCTAssertEqual(ini.handshakeHash.hexLower, v.handshakeHash)
        XCTAssertEqual(NoiseHandshake.pairingCode(handshakeHash: ini.handshakeHash), v.pairCode)

        let ch = SecureChannel(send: res.send, recv: res.recv)
        let small = try XCTUnwrap(ch.receive(XCTUnwrap(Data(hex: v.h2cSmallFrame))))
        XCTAssertEqual(small["type"]?.string, "welcome")
        XCTAssertEqual(small["msg"]?.string, "你好 hsocial")

        let inflated = try XCTUnwrap(ch.receive(XCTUnwrap(Data(hex: v.h2cDeflateFrame))))
        XCTAssertEqual(inflated["result"]?["text"]?.string, v.bigText)

        // Binary pairing links (v1 compat + v2 LAN-only + v2 dual-route) produced by Node decode cleanly in Swift
        let link = try PairingLink.parse(v.link, allowExpired: true)
        XCTAssertEqual(link.hostId, v.hostId)
        XCTAssertEqual(link.hostStatic.hexLower, v.respStaticPub)
        XCTAssertEqual(link.psk.hexLower, v.psk)
        XCTAssertEqual(link.relays, ["https://relay.example.com", "http://127.0.0.1:18640"])
        XCTAssertEqual(link.addresses, [])
        XCTAssertEqual(link.hostName, "工作室 MacBook Pro")

        let lanOnly = try PairingLink.parse(v.linkV2LanOnly, allowExpired: true)
        XCTAssertEqual(lanOnly.hostId, v.hostId)
        XCTAssertEqual(lanOnly.relays, [])
        XCTAssertEqual(lanOnly.addresses, ["192.168.1.25:18642", "100.64.0.9:18642"])
        XCTAssertEqual(lanOnly.hostName, "工作室 MacBook Pro")

        let dual = try PairingLink.parse(v.linkV2Both, allowExpired: true)
        XCTAssertEqual(dual.relays, ["https://my-relay.example.com"])
        XCTAssertEqual(dual.addresses, ["192.168.1.25:18642"])
    }

    func testChannelFragmentationDeflateAndTamper() throws {
        let a = Curve25519.KeyAgreement.PrivateKey()
        let b = Curve25519.KeyAgreement.PrivateKey()
        let ini = try NoiseHandshake(initiator: true, s: a, rs: b.publicKey.rawRepresentation)
        let resp = try NoiseHandshake(initiator: false, s: b)
        _ = try resp.readMessage1(ini.writeMessage1())
        let w = try resp.writeMessage2()
        let r = try ini.readMessage2(w.message)

        let client = SecureChannel(send: r.send, recv: r.recv)
        let server = SecureChannel(send: w.send, recv: w.recv)

        // High-entropy > 180 KiB payload forces multi-frame MORE fragmentation even after deflate
        var rng = SystemRandomNumberGenerator()
        let raw = Data((0..<130_000).map { _ in UInt8.random(in: 0...255, using: &rng) })
        let bigStr = raw.base64EncodedString()
        let frames = try client.sealJSON(.object(["blob": .string(bigStr)]))
        XCTAssertGreaterThan(frames.count, 1)
        XCTAssertTrue(frames.allSatisfy { $0.count <= 65535 })

        var decoded: JSONValue?
        for f in frames { decoded = try server.receive(f) }
        XCTAssertEqual(decoded?["blob"]?.string, bigStr)

        // Tamper fails closed
        var bad = try client.sealJSON(.object(["ok": true]))[0]
        bad[10] ^= 0x01
        XCTAssertThrowsError(try server.receive(bad))
    }

    func testShortCodeFormattingAndMarkdown() {
        XCTAssertEqual(ShortPairingCode.normalize(" k7m9—p4x2 "), "K7M9P4X2")
        XCTAssertTrue(ShortPairingCode.isValid("K7M9-P4X2"))
        XCTAssertFalse(ShortPairingCode.isValid("0000-1111"))
        XCTAssertEqual(ShortPairingCode.formatted("k7m9p4x2"), "K7M9-P4X2")

        let blocks = MarkdownBlock.parse("# 标题\n\n- a\n- b\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```")
        XCTAssertEqual(blocks.count, 4)
    }

    func testWelcomeAndBridgeModelDecoders() throws {
        let welcomeJSON: JSONValue = .object([
            "type": "welcome",
            "protocol": 1,
            "host": .object(["name": "Studio Mac", "platform": "darwin", "version": "0.4.0", "hostId": "abc123"]),
            "device": .object(["deviceId": "00112233445566778899aabbccddeeff", "name": "iPhone"]),
            "addresses": .array([.string("192.168.1.25:18642")]),
            "relays": .array([.string("https://my-relay.example.com")]),
        ])
        let welcome = try welcomeJSON.decode(WelcomePayload.self)
        XCTAssertEqual(welcome.protocolVersion, 1)
        XCTAssertEqual(welcome.host.name, "Studio Mac")
        XCTAssertEqual(welcome.addresses, ["192.168.1.25:18642"])
        XCTAssertEqual(welcome.relays, ["https://my-relay.example.com"])

        // LanAddress parsing + legacy KnownHost decoding without addresses field
        XCTAssertEqual(LanAddress.parse("192.168.1.25:18642")?.port, 18642)
        XCTAssertEqual(LanAddress.parse("[fe80::1]:18642")?.host, "fe80::1")
        XCTAssertNil(LanAddress.parse("192.168.1.25:0"))
        XCTAssertNil(LanAddress.parse("not-an-address"))

        let legacyHostJSON = #"{"hostId":"abc","hostStatic":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","relays":["https://Relay.Example.com/","https://bad.example.com#hrk_secret"],"name":"Old Mac","platform":"darwin","version":"0.3.0","pairedAt":0,"wasRemoved":false}"#
        let decodedLegacy = try JSONDecoder().decode(KnownHost.self, from: Data(legacyHostJSON.utf8))
        XCTAssertEqual(decodedLegacy.addresses, [])
        XCTAssertEqual(decodedLegacy.name, "Old Mac")
        XCTAssertEqual(decodedLegacy.relays, ["https://relay.example.com"])
        XCTAssertEqual(decodedLegacy.relayPolicy, .followHost)
        XCTAssertEqual(decodedLegacy.effectiveRelays, ["https://relay.example.com"])

        // Relay origin strict sanitization & policy precedence (P1-N09 / P1-N10)
        XCTAssertEqual(ShortPairingCode.normalizedRelayOrigin("https://Relay.Example.com/"), "https://relay.example.com")
        XCTAssertEqual(ShortPairingCode.normalizedRelayOrigin("http://127.0.0.1:18640"), "http://127.0.0.1:18640")
        XCTAssertNil(ShortPairingCode.normalizedRelayOrigin("https://relay.example.com#hrk_secret"))
        XCTAssertNil(ShortPairingCode.normalizedRelayOrigin("https://relay.example.com?token=1"))
        XCTAssertNil(ShortPairingCode.normalizedRelayOrigin("https://user:pass@relay.example.com"))
        XCTAssertNil(ShortPairingCode.normalizedRelayOrigin("https://relay.example.com/path"))
        var policyHost = decodedLegacy
        policyHost.relayPolicy = .lanOnly
        XCTAssertEqual(policyHost.effectiveRelays, ["https://relay.example.com"])
        policyHost.relayPolicy = .custom
        policyHost.customRelayOrigin = "https://custom.example.com"
        XCTAssertEqual(policyHost.effectiveRelays, ["https://relay.example.com", "https://custom.example.com"])

        // HotKeyword tolerates string, numeric, or null tags (P2-15)
        let kwNum = try JSONValue.object(["rank": 1, "word": "热点", "hot": 12000, "tag": 42]).decode(HotKeyword.self)
        XCTAssertEqual(kwNum.tagText, "42")
        let kwStr = try JSONValue.object(["rank": 2, "word": "热点2", "tag": "爆"]).decode(HotKeyword.self)
        XCTAssertEqual(kwStr.tagText, "爆")
        let kwNull = try JSONValue.object(["rank": 3, "word": "热点3", "tag": .null]).decode(HotKeyword.self)
        XCTAssertNil(kwNull.tagText)

        // OkResponse / RunRoutineResponse / MobileSessionsResponse with seq (P1-02 / P1-10 / P1-12)
        let okRes = try JSONValue.object(["ok": false]).decode(OkResponse.self)
        XCTAssertFalse(okRes.ok)

        let runRes = try JSONValue.object(["started": false, "alreadyRunning": true, "routineId": "r1"]).decode(RunRoutineResponse.self)
        XCTAssertEqual(runRes.started, false)
        XCTAssertEqual(runRes.alreadyRunning, true)
        XCTAssertEqual(runRes.routineId, "r1")

        let sessRes = try JSONValue.object(["seq": 17, "sessions": .array([])]).decode(MobileSessionsResponse.self)
        XCTAssertEqual(sessRes.seq, 17)
        XCTAssertTrue(sessRes.sessions.isEmpty)
    }

    func testConnectionStateAndKeychainNotFound() {
        let incompat = ConnectionState.closing(code: "incompatible", message: "版本不兼容")
        XCTAssertTrue(incompat.isTerminal)
        XCTAssertFalse(incompat.isConnected)
        XCTAssertEqual(incompat.shortLabel, "版本不兼容")

        let removed = ConnectionState.closing(code: "removed", message: "已移除")
        XCTAssertEqual(removed.shortLabel, "已移除")

        // Non-existent account returns .notFound rather than .error
        if case .notFound = Keychain.readResult("unit.test.missing.\(UUID().uuidString)") {
            // expected
        } else {
            XCTFail("Expected .notFound for unused keychain account")
        }
    }

    @MainActor
    func testLiveLanPairingIfPresent() async throws {
        let pairPath = "/tmp/hsocial-swift-lan-pair.txt"
        guard let raw = try? String(contentsOfFile: pairPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            throw XCTSkip("No live LAN probe host running")
        }
        let link = try PairingLink.parse(raw)
        XCTAssertFalse(link.addresses.isEmpty)
        let id = DeviceIdentity(
            staticKey: Curve25519.KeyAgreement.PrivateKey(),
            deviceId: "00112233445566778899aabbccddeeff",
            keychainError: nil
        )
        let host = KnownHost(hostId: link.hostId, hostStatic: link.hostStatic, relays: link.relays, addresses: link.addresses, name: link.hostName)
        let conn = HostConnection(host: host, identity: id, pairing: link)
        conn.start()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if conn.state.isConnected { break }
            if conn.state.isTerminal {
                XCTFail("Pairing terminated early: \(conn.state)")
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(conn.state.isConnected, "Expected connected, got \(conn.state) hint=\(conn.dialingHint ?? "nil")")
        XCTAssertEqual(conn.activeTransport?.isLan, true)
        let res = try await conn.call("mobile.sessions")
        XCTAssertNotNil(res["sessions"])
        if conn.welcome?.transfers?.version == 1, conn.welcome?.device?.grant == "confirm_writes" {
            XCTAssertEqual(conn.welcome?.transfers?.hash, "sha256")
            XCTAssertEqual(conn.welcome?.transfers?.chunkBytes, TransferClient.chunkSize)
            let client = TransferClient(hostId: host.hostId) { method, params in try await conn.call(method, params) }
            let bytes = Data((0..<136000).map { _ in UInt8.random(in: 0...255) })
            let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pptx")
            try bytes.write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }
            let request = UUID().uuidString
            var chunks = 0
            let file = try await client.upload(source, requestId: request) { _ in chunks += 1 }
            XCTAssertEqual(chunks, 3)
            let repeated = try await client.upload(source, requestId: request) { _ in XCTFail("re-sent completed chunk") }
            XCTAssertEqual(repeated.id, file.id)
            let inbox = try await client.list()
            XCTAssertEqual(inbox.first?.id, file.id)
            let dest = try await client.download(file) { _ in }
            defer { try? FileManager.default.removeItem(at: dest.deletingLastPathComponent()) }
            XCTAssertEqual(try Data(contentsOf: dest), bytes)
            try await client.remove(file)
            let remaining = try await client.list()
            XCTAssertTrue(remaining.isEmpty)
        }
        conn.suspend()
    }

    func testLanSocketCancelReturnsImmediately() async throws {
        // 使用不存在的 Bonjour 服务复现 raceLanCandidates 中落后候选长时间处于解析/waiting 的真实取消场景
        let fakeBonjour = NWEndpoint.service(
            name: "hsocial-nonexistent-\(UUID().uuidString.prefix(8))",
            type: "_hsocial._tcp",
            domain: "local.",
            interface: nil
        )
        let sock = LanSocket(endpoint: fakeBonjour, displayLabel: "fake-bonjour")
        let started = Date()
        let task = Task {
            try await sock.connect(timeout: .seconds(5))
        }
        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancelled LanSocket.connect to throw")
        } catch {
            let elapsed = Date().timeIntervalSince(started)
            XCTAssertLessThan(elapsed, 1.0, "Cancelled LanSocket.connect should return immediately, took \(elapsed)s")
        }
    }

    func testLanSocketConnectWhenAlreadyCancelledDoesNotCrash() async throws {
        // 复现真机崩溃：raceLanCandidates 某个候选快速胜出并 group.cancelAll() 时，
        // 尚未启动或刚进入 connect() 的兄弟任务在 timer.resume() 前就被取消，
        // 旧实现会释放未激活的 DispatchSourceTimer 触发 libdispatch SIGTRAP。
        for _ in 0..<20 {
            let fakeBonjour = NWEndpoint.service(
                name: "hsocial-cancelled-\(UUID().uuidString.prefix(8))",
                type: "_hsocial._tcp",
                domain: "local.",
                interface: nil
            )
            let sock = LanSocket(endpoint: fakeBonjour, displayLabel: "pre-cancelled")
            let task = Task {
                // 等待取消标志生效后再直接进入 connect()，精准命中 timer.resume() 前取消的崩溃路径
                try? await Task.sleep(for: .milliseconds(5))
                XCTAssertTrue(Task.isCancelled)
                try await sock.connect(timeout: .seconds(5))
            }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("Expected already-cancelled LanSocket.connect to throw")
            } catch {
                // expected cancellation error without crashing
            }
        }

        // 同时并发压力测试：创建后立即在 0~2ms 内随机取消，覆盖 setCancelAction 与 timer.activate 之间的竞态窗口
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    let endpoint = NWEndpoint.hostPort(host: "192.0.2.1", port: NWEndpoint.Port(rawValue: UInt16(18640 + (i % 10)))!)
                    let sock = LanSocket(endpoint: endpoint, displayLabel: "race-\(i)")
                    let t = Task {
                        _ = try? await sock.connect(timeout: .seconds(2), failFastOnHardWaiting: true)
                    }
                    if i % 3 != 0 {
                        try? await Task.sleep(for: .microseconds(UInt64((i % 7) * 100)))
                    }
                    t.cancel()
                    await t.value
                }
            }
        }
    }
}
