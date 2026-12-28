import XCTest
@testable import hsocial

private final class CatalogHTTP: URLProtocol {
    static var reply: (URLRequest) -> (Int, String) = { _ in (503, "") }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (code, text) = Self.reply(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class OfficialRelayCatalogTests: XCTestCase {
    private let suite = UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogHTTP.self]
        return URLSession(configuration: config)
    }()

    override func tearDown() {
        CatalogHTTP.reply = { _ in (503, "") }
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private static let row = """
    {"id":"hk","name":"香港免费节点 01","enName":"HK 01","region":"HK","countryCode":"HK",
     "url":"https://HK.example/","tier":"free","providerName":"hsocial","authMode":"ticket",
     "status":"active","isDefault":true,"priority":10,"maxHosts":500,"note":"","enNote":"",
     "liveHosts":50,"loadPercent":10,"loadLevel":"low","healthStatus":"online","liveTunnels":9}
    """
    private static let catalog = """
    {"ok":true,"schemaVersion":1,"relays":[\(row),
    \(row.replacingOccurrences(of: "HK.example", with: "bad.example/path")),
    \(row.replacingOccurrences(of: "https://", with: "http://")),
    \(row.replacingOccurrences(of: "hk", with: "sg").replacingOccurrences(of: "HK.example", with: "sg.example")),
    \(row.replacingOccurrences(of: "hk", with: "jp").replacingOccurrences(of: "HK.example", with: "jp.example").replacingOccurrences(of: "active", with: "draining"))]}
    """

    @MainActor func testFreeRelayIsTerminal() {
        XCTAssertTrue(RemoteDesktopStream.terminalCodes.contains("free_relay_desktop_disabled"))
        let stream = RemoteDesktopStream()
        stream.receiveControl(Data([2]) + Data(#"{"type":"ended","code":"free_relay_desktop_disabled"}"#.utf8))
        XCTAssertEqual(stream.phase, .ended(freeRelayDesktopDisabledMessage))
        stream.receiveControl(Data([2]) + Data(#"{"type":"ended","code":"stopped"}"#.utf8))
        XCTAssertEqual(stream.phase, .ended(freeRelayDesktopDisabledMessage))
    }

    @MainActor func testDesktopOpenFailurePreservesTerminalReason() throws {
        let stream = RemoteDesktopStream()
        stream.handleOpenFailure(RemoteError(code: "timeout", message: "超时"))
        XCTAssertEqual(stream.phase, .connecting(""))
        let reply = #"{"type":"error","id":1,"error":{"code":"free_relay_desktop_disabled","message":"桌面已禁用"}}"#
        let frame = try IncomingMessage.decode(Data(reply.utf8), projections: [1: .raw], typedEvents: false)
        guard case .reply(1, .failure(let error)) = frame else { return XCTFail("Expected an RPC error") }
        stream.handleOpenFailure(error)
        XCTAssertEqual(stream.phase, .ended("桌面已禁用"))
        stream.receiveControl(Data([2]) + Data(#"{"type":"ended","code":"stopped"}"#.utf8))
        XCTAssertEqual(stream.phase, .ended("桌面已禁用"))
    }

    func testDesktopStatusFromOldAndNewHosts() throws {
        func desktop(_ json: String) throws -> RemoteStatus.Desktop {
            let status = try JSONDecoder().decode(RemoteStatus.self, from: Data(json.utf8))
            return try XCTUnwrap(status.desktop)
        }
        let legacy = try desktop(#"{"allowed":true,"desktop":{"supported":true}}"#)
        XCTAssertNil(legacy.blockedByFreeRelay)
        XCTAssertNil(legacy.blockedReason)
        let blocked = try desktop(#"{"allowed":true,"desktop":{"supported":true,"blockedByFreeRelay":true,"blockedReason":"\#(freeRelayDesktopDisabledMessage)"}}"#)
        XCTAssertTrue(blocked.supported)
        XCTAssertEqual(blocked.blockedByFreeRelay, true)
        XCTAssertEqual(blocked.blockedReason, freeRelayDesktopDisabledMessage)
    }

    #if targetEnvironment(simulator)
    @MainActor func testLiveRelayRTTAndOfflineLabelsFollowCurrentRoute() async throws {
        let client = OfficialRelayCatalogClient(defaults: defaults, session: session)
        let model = AppModel(savedHosts: [CoreFixture.host()], relayCatalog: client)
        let hub = try XCTUnwrap(model.runtime("hub"))
        hub.connection.simulateConnectedRoute(.relay(origin: "https://HK.example/"), latencyMs: 43)
        CatalogHTTP.reply = { _ in (200, #"{"ok":true,"relays":[\#(Self.row)]}"#) }
        await model.refreshOfficialRelays()
        XCTAssertEqual(model.targetInfo(hostId: "hub", viaHostId: nil)?.transportLabel, "官方免费")
        CatalogHTTP.reply = { _ in XCTFail("Live relay must skip HTTP"); return (503, "") }
        await model.probeOfficialRelays()
        XCTAssertEqual(model.officialRelays.first?.measuredLatencyMs, 43)

        hub.allowPeerMesh = true
        let offline = #"{"hostId":"peer","name":"Peer","online":false,"transport":"lan","latencyMs":12}"#
        hub.meshPeers = [try JSONDecoder().decode(MeshPeerInfo.self, from: Data(offline.utf8))]
        let peer = try XCTUnwrap(model.targetInfo(hostId: "peer", viaHostId: "hub"))
        XCTAssertEqual(peer.transportLabel, "离线")
        XCTAssertNil(peer.latencyMs)
        hub.connection.simulateConnectedRoute(.lan(label: "Wi-Fi"), latencyMs: 2, state: .reconnecting)
        XCTAssertEqual(model.targetInfo(hostId: "hub", viaHostId: nil)?.transportLabel, ConnectionState.reconnecting.shortLabel)
        hub.connection.simulateConnectedRoute(.relay(origin: "https://hk.example"), latencyMs: 43, state: .hostOffline(since: nil))
        var paths = [String]()
        CatalogHTTP.reply = { req in
            paths.append(req.url!.path)
            return (req.url?.path == "/healthz" ? 200 : 503, "")
        }
        await model.probeOfficialRelays()
        XCTAssertEqual(paths, ["/healthz", "/v1/ping"])
        XCTAssertNotNil(model.officialRelays.first?.measuredLatencyMs)
    }

    @MainActor func testDesktopPolicyFollowsActiveRouteAndHub() async throws {
        let client = OfficialRelayCatalogClient(defaults: defaults, session: session)
        let model = AppModel(savedHosts: [CoreFixture.host()], relayCatalog: client)
        let hub = try XCTUnwrap(model.runtime("hub"))
        hub.allowPeerMesh = true
        hub.meshPeers = [try CoreFixture.peer()]
        hub.host.relays = ["https://hk.example"]
        hub.connection.simulateConnectedRoute(.relay(origin: "https://HK.example/"))
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "hub"))
        CatalogHTTP.reply = { _ in (200, Self.catalog) }
        await model.refreshOfficialRelays()
        XCTAssertEqual(model.officialRelayInfo(forOrigin: " https://HK.example/ ")?.id, "hk")
        XCTAssertNil(model.officialRelayInfo(forOrigin: "https://hk.example/path"))
        XCTAssertTrue(model.isRemoteDesktopBlockedByFreeRelay(hostId: "hub"))
        XCTAssertEqual(model.targetInfo(hostId: "peer", viaHostId: nil)?.viaHostId, "hub")
        XCTAssertTrue(model.isRemoteDesktopBlockedByFreeRelay(hostId: "peer"))
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "unknown"))

        let stream = RemoteDesktopStream()
        let run = Task { await stream.run(client: RemoteClient(model: model, hostId: "peer")) }
        let timeout = Task {
            try await Task.sleep(for: .seconds(2))
            run.cancel()
        }
        await run.value
        timeout.cancel()
        XCTAssertFalse(run.isCancelled)
        XCTAssertEqual(stream.phase, .ended(freeRelayDesktopDisabledMessage))

        hub.host.customRelayOrigin = "https://HK.example/"
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "peer"))
        hub.host.customRelayOrigin = "https://private.example"
        XCTAssertTrue(model.isRemoteDesktopBlockedByFreeRelay(hostId: "hub"))
        hub.connection.simulateConnectedRoute(.relay(origin: "https://private.example"))
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "hub"))
        hub.connection.simulateConnectedRoute(.lan(label: "Wi-Fi"))
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "peer"))

        let enabled = Self.catalog.replacingOccurrences(of: #""maxHosts":500"#, with: #""maxHosts":500,"maxBpsPerHost":123456,"allowRemoteDesktop":true"#)
        CatalogHTTP.reply = { _ in (200, enabled) }
        await model.refreshOfficialRelays(force: true)
        hub.connection.simulateConnectedRoute(.relay(origin: "https://hk.example"))
        XCTAssertEqual(model.officialRelays.first?.maxBpsPerHost, 123456)
        XCTAssertEqual(model.officialRelays.first?.allowRemoteDesktop, true)
        XCTAssertEqual(client.cachedRelays, model.officialRelays)
        XCTAssertFalse(model.isRemoteDesktopBlockedByFreeRelay(hostId: "hub"))
    }
    #endif

    func testCatalogAndPrivateFirstDiscovery() throws {
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(Self.catalog.utf8))
        XCTAssertEqual(relays.map(\.id), ["hk", "sg", "jp"])
        XCTAssertEqual(relays.first?.loadPercent, 10)
        XCTAssertEqual(relays.first?.maxBpsPerHost, 0)
        XCTAssertEqual(relays.first?.allowRemoteDesktop, false)
        XCTAssertEqual(relays.first?.name, "香港免费节点 01")
        XCTAssertNil(relays.first?.measuredLatencyMs)
        let routes = ShortPairingCode.Routes(known: ["https://Mine.example/", "https://mine.example",
                                                    "https://jp.example", "https://hk.example"], official: relays)
        XCTAssertEqual(routes.candidates, ["https://mine.example", "https://hk.example", "https://sg.example"])
        XCTAssertEqual(routes.attempts(from: "https://mine.example"), ["https://mine.example"])
        XCTAssertEqual(routes.attempts(from: ""), routes.candidates)
        XCTAssertTrue(routes.attempts(from: "https://jp.example").isEmpty)
    }

    func testSparseCatalogPartialDecodeAndPrivatePriority() throws {
        let body = #"{"ok":true,"relays":[null,42,{"id":"broken"},{"url":"https://bad.example"},{"id":"hk","status":"active","url":"https://hk.example","maxBpsPerHost":4294967296}]}"#
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(body.utf8))
        XCTAssertEqual(relays.map(\.id), ["hk"])
        XCTAssertEqual(relays.first?.name, "hk")
        XCTAssertEqual(relays.first?.loadLevel, "unknown")
        XCTAssertEqual(relays.first?.maxBpsPerHost, 4_294_967_296)
        let official = ShortPairingCode.Routes(known: [], official: relays).catalog
        let free = "https://hk.example", fast = "https://a.example", slow = "https://b.example"
        let times = [free: 1, slow: 95, fast: 50]
        let candidates = [free, slow, fast]
        XCTAssertEqual(RelaySelector.rank(candidates: candidates, probes: times, officialOrigins: official), [fast, slow, free])
        XCTAssertEqual(RelayRound(candidates: candidates, probes: times, droppedOrigin: fast, officialOrigins: official).remaining, [slow, fast, free])
    }

    @MainActor func testCustomCodeNeverFallsBackToCatalog() async throws {
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(Self.catalog.utf8))
        let previous = ShortPairingCode.routes
        defer { ShortPairingCode.routes = previous }
        ShortPairingCode.routes = { .init(known: [], official: relays) }
        var attempts = [String]()
        CatalogHTTP.reply = { request in
            attempts.append(request.url!.host!)
            return (404, "")
        }
        do {
            _ = try await ShortPairingCode.redeem("K7M9-P4X2", relayOrigin: "https://mine.example", session: session)
            XCTFail("unexpected success")
        } catch is ShortPairingCode.RedeemError {}
        XCTAssertEqual(attempts, ["mine.example"])
    }

    func testInstallHashPersistsAndUsesFirstTwelveBytes() {
        let hash = OfficialRelayCatalogClient(defaults: defaults).installHash
        XCTAssertNotNil(hash.range(of: "^[0-9a-f]{24}$", options: .regularExpression))
        XCTAssertEqual(hash, OfficialRelayCatalogClient(defaults: defaults).installHash)
        defaults.set("123e4567-e89b-42d3-a456-426614174000", forKey: "hsocial.anonymous.install_id")
        XCTAssertEqual(OfficialRelayCatalogClient(defaults: defaults).installHash, "320159ebe3219112484baaa0")
    }

    func testHeadersIndependentCachesAndSilentFallback() async {
        var now = Date()
        let client = OfficialRelayCatalogClient(defaults: defaults, session: session, now: { now })
        let hash = client.installHash
        var calls = 0
        CatalogHTTP.reply = { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.host, "hsocial.app")
            if request.url?.path == "/api/public/github" {
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Hsocial-Install"))
                return (200, #"{"ok":true,"data":{"stars":0}}"#)
            }
            XCTAssertEqual(request.url?.path, "/api/relays/catalog")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Hsocial-Install"), hash)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Hsocial-Platform"), "ios")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Hsocial-Relay-Mode"), "mixed")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Hsocial-Version"))
            return (200, Self.catalog)
        }
        let relays = await client.fetchCatalog(relayMode: "mixed")
        let stars = await client.fetchGithubStarCount()
        XCTAssertEqual(stars, 0)
        XCTAssertEqual(relays.count, 3)
        now.addTimeInterval(21_599)
        _ = await client.fetchCatalog(relayMode: "mixed")
        _ = await client.fetchGithubStarCount()
        XCTAssertEqual(calls, 2)
        CatalogHTTP.reply = { _ in calls += 1; return (503, "") }
        let forced = await client.fetchCatalog(force: true, relayMode: "mixed")
        XCTAssertEqual(forced, relays)
        now.addTimeInterval(1)
        let stale = await client.fetchCatalog(relayMode: "mixed")
        let oldStars = await client.fetchGithubStarCount()
        XCTAssertEqual(stale, relays)
        XCTAssertEqual(oldStars, 0)
        XCTAssertEqual(calls, 5)
    }

    @MainActor func testColdStartFailureAndModelRefresh() async {
        let client = OfficialRelayCatalogClient(defaults: defaults, session: session)
        let model = AppModel(savedHosts: [], relayCatalog: client)
        CatalogHTTP.reply = { _ in (404, "") }
        await model.refreshOfficialRelays()
        await model.refreshGithubStarCount()
        XCTAssertTrue(model.officialRelays.isEmpty)
        XCTAssertNil(model.githubStarCount)
        XCTAssertNil(model.toast)
        XCTAssertFalse(model.isRefreshingOfficialRelays)
        CatalogHTTP.reply = { request in
            if request.url?.path == "/api/public/github" { return (200, #"{"ok":true,"data":{"stars":42}}"#) }
            return (200, Self.catalog)
        }
        await model.refreshOfficialRelays()
        await model.refreshGithubStarCount()
        XCTAssertEqual(model.relayLabel(for: "https://HK.example/")?.name, "香港免费节点 01")
        XCTAssertEqual(model.relayLabel(for: "https://hk.example")?.isOfficial, true)
        XCTAssertEqual(model.relayLabel(for: "https://private.example")?.isOfficial, false)
        XCTAssertNil(model.relayLabel(for: ""))
        XCTAssertEqual(model.githubStarCount, 42)
        let restored = AppModel(savedHosts: [], relayCatalog: client)
        XCTAssertEqual(restored.officialRelays, model.officialRelays)
        XCTAssertEqual(restored.githubStarCount, 42)
        CatalogHTTP.reply = { _ in (200, #"{"ok":false,"relays":[]}"#) }
        await model.refreshOfficialRelays(force: true)
        XCTAssertEqual(model.officialRelays.count, 3)
        CatalogHTTP.reply = { _ in (200, #"{"ok":true,"relays":[]}"#) }
        await model.refreshOfficialRelays(force: true)
        XCTAssertTrue(model.officialRelays.isEmpty)
    }

    @MainActor func testOfficialRelayNeverBecomesPrivateInput() throws {
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(Self.catalog.utf8))
        let previous = ShortPairingCode.routes
        let saved = UserDefaults.standard.string(forKey: "pairing.relay")
        defer {
            ShortPairingCode.routes = previous
            UserDefaults.standard.set(saved, forKey: "pairing.relay")
        }
        ShortPairingCode.routes = { .init(known: [], official: relays) }
        UserDefaults.standard.set("https://JP.example/", forKey: "pairing.relay")
        XCTAssertEqual(ShortPairingCode.savedPrivateRelay(), "")
        XCTAssertEqual(RelaySelector.displayName(for: "https://HK.example/"), "官方免费中继")
        XCTAssertEqual(RelaySelector.displayName(for: "https://relay.hsocial.app"), "官方免费中继")
        XCTAssertEqual(ActiveTransport.relay(origin: "https://hk.example:443").routeLabel, "官方免费中继")
        XCTAssertFalse(ShortPairingCode.isOfficialRelay("https://hk.example:8443"))
        XCTAssertEqual(ShortPairingCode.saveDefaultRelay("https://Mine.example/"), "https://mine.example")
        XCTAssertNil(ShortPairingCode.saveDefaultRelay("https://hk.example"))
        XCTAssertEqual(ShortPairingCode.savedPrivateRelay(), "https://mine.example")
    }

    func testProbesKeepOrderAndNeverSendInstallHeader() async throws {
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(Self.catalog.utf8))
        let ping = expectation(description: "Warm ping after successful health check")
        CatalogHTTP.reply = { request in
            if request.url?.path == "/v1/ping" {
                ping.fulfill()
                XCTAssertEqual(request.url?.host, "hk.example")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Hsocial-Install"))
                return (204, "")
            }
            XCTAssertEqual(request.url?.path, "/healthz")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Hsocial-Install"))
            return (request.url?.host == "hk.example" ? 200 : 503, "{}")
        }
        let measured = await OfficialRelayCatalogClient(defaults: defaults, session: session).measureLatencies(relays)
        await fulfillment(of: [ping], timeout: 1)
        XCTAssertEqual(measured.map(\.id), relays.map(\.id))
        XCTAssertEqual(measured.compactMap(\.measuredLatencyMs).count, 1)
        XCTAssertNotNil(measured.first?.measuredLatencyMs)
    }

    @MainActor func testFreshInstallRedeemsOnSecondActiveRelay() async throws {
        let relays = try OfficialRelayCatalogClient.decodeCatalog(Data(Self.catalog.utf8))
        let previous = ShortPairingCode.routes
        defer { ShortPairingCode.routes = previous }
        ShortPairingCode.routes = { .init(known: [], official: relays) }
        let origin = ShortPairingCode.savedDefaultRelay()
        XCTAssertEqual(origin, "https://hk.example")
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "interop-vectors", withExtension: "json"))
        let link = try JSONDecoder().decode(E2ETests.InteropVector.self, from: Data(contentsOf: file)).linkV2Both
        var attempts = [String]()
        CatalogHTTP.reply = { request in
            let host = request.url!.host!
            attempts.append(host)
            return host == "sg.example" ? (200, "{\"link\":\"\(link)\"}") : (404, "")
        }
        let result = try await ShortPairingCode.redeem("K7M9-P4X2", relayOrigin: origin, session: session)
        XCTAssertEqual(result, try PairingLink.parse(link))
        XCTAssertEqual(attempts, ["hk.example", "sg.example"])
    }
}
