import XCTest
@testable import hsocial

final class WorkspaceAppsTests: XCTestCase {
    func testDecodesWorkspaceAppDescriptorAndMarket() throws {
        let json = """
        {
          "apps": [
            {
              "id": "creator-studio",
              "kind": "workspace-app",
              "protocolVersion": "1",
              "name": "自媒体工作台",
              "enName": "Creator Studio",
              "version": "1.0.0",
              "description": "多平台内容与评论数据看板",
              "enabled": true,
              "sidebar": { "label": "自媒体工作台", "icon": "sparkles", "order": 10 },
              "ui": { "entry": "ui/index.html" },
              "permissions": ["platforms.read", "storage.private", "agents.launch"]
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(WorkspaceAppsListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.apps.count, 1)
        let app = decoded.apps[0]
        XCTAssertEqual(app.id, "creator-studio")
        XCTAssertEqual(app.displayName, "自媒体工作台")
        XCTAssertTrue(app.hasUI)
        XCTAssertTrue(WorkspaceAppHostProtocol.hasPermission(app, "agents.launch"))
        XCTAssertFalse(WorkspaceAppHostProtocol.hasPermission(app, "schedules.manage"))

        let marketJSON = """
        {
          "registryStatus": "connected",
          "platforms": [],
          "workspaceApps": [
            { "id": "creator-studio", "kind": "workspace-app", "name": "自媒体工作台", "installed": true, "enabled": true, "ui": { "entry": "ui/index.html" } }
          ]
        }
        """
        let market = try JSONDecoder().decode(ManagedMarket.self, from: Data(marketJSON.utf8))
        XCTAssertEqual(market.allWorkspaceApps.count, 1)
        XCTAssertTrue(market.allWorkspaceApps[0].isWorkspaceApp)
        XCTAssertTrue(market.allWorkspaceApps[0].hasUI)
    }

    func testLegacyMarketWithoutWorkspaceAppsDecodesCleanly() throws {
        let legacyJSON = #"{"platforms":[{"id":"x","name":"X","installed":true}]}"#
        let market = try JSONDecoder().decode(ManagedMarket.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(market.allWorkspaceApps.isEmpty)
        XCTAssertEqual(market.platforms.count, 1)
    }

    func testParsePluginRPCValidation() {
        let valid = WorkspaceAppHostProtocol.parsePluginRPC(#"{"jsonrpc":"2.0","id":"req-1","method":"platforms.health","params":{"verifyOnline":false}}"#)
        XCTAssertEqual(valid?.id, .string("req-1"))
        XCTAssertEqual(valid?.method, "platforms.health")
        XCTAssertEqual(valid?.params["verifyOnline"], .bool(false))

        XCTAssertNil(WorkspaceAppHostProtocol.parsePluginRPC(#"{"jsonrpc":"1.0","id":1,"method":"ui.toast"}"#))
        XCTAssertNil(WorkspaceAppHostProtocol.parsePluginRPC(#"{"jsonrpc":"2.0","id":1,"method":"__proto__"}"#))
        XCTAssertNil(WorkspaceAppHostProtocol.parsePluginRPC(#"{"jsonrpc":"2.0","id":1,"method":"ui.toast","params":[1,2]}"#))
    }

    func testNormalizeAssetPathRejectsTraversalAndForeignHost() throws {
        let entry = "ui/index.html"
        let ok = try XCTUnwrap(URL(string: "hsocial-app://creator-studio/ui/styles.css"))
        XCTAssertEqual(WorkspaceAppHostProtocol.normalizeAssetPath(url: ok, pluginId: "creator-studio", entry: entry), "ui/styles.css")

        let sdk = try XCTUnwrap(URL(string: "hsocial-app://creator-studio/ui/__hsocial_sdk__.js"))
        XCTAssertEqual(WorkspaceAppHostProtocol.normalizeAssetPath(url: sdk, pluginId: "creator-studio", entry: entry), "ui/__hsocial_sdk__.js")

        let root = try XCTUnwrap(URL(string: "hsocial-app://creator-studio/"))
        XCTAssertEqual(WorkspaceAppHostProtocol.normalizeAssetPath(url: root, pluginId: "creator-studio", entry: entry), entry)

        let traversal = try XCTUnwrap(URL(string: "hsocial-app://creator-studio/ui/../secret.json"))
        XCTAssertNil(WorkspaceAppHostProtocol.normalizeAssetPath(url: traversal, pluginId: "creator-studio", entry: entry))

        let wrongHost = try XCTUnwrap(URL(string: "hsocial-app://other-plugin/ui/index.html"))
        XCTAssertNil(WorkspaceAppHostProtocol.normalizeAssetPath(url: wrongHost, pluginId: "creator-studio", entry: entry))

        let wrongScheme = try XCTUnwrap(URL(string: "https://creator-studio/ui/index.html"))
        XCTAssertNil(WorkspaceAppHostProtocol.normalizeAssetPath(url: wrongScheme, pluginId: "creator-studio", entry: entry))
    }

    func testSummarizeConfirmAction() {
        let s = WorkspaceAppHostProtocol.summarizeConfirmAction(
            method: "platforms.invoke",
            params: ["platform": "x", "resource": "comment", "action": "add"]
        )
        XCTAssertEqual(s, "执行平台写操作：x comment add")
    }

    func testAssetVerificationAndForwardedVersionIsolation() throws {
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        func asset(_ base64: String = "YWJj", length: Int? = 3, digest: String? = nil) -> WorkspaceAppAsset {
            WorkspaceAppAsset(pluginId: "app", version: "1", entry: "index.html", path: "a.js", mimeType: "text/javascript",
                              base64: base64, byteLength: length, sha256: digest ?? hash)
        }
        func verify(_ value: WorkspaceAppAsset, plugin: String = "app", version: String = "1", path: String = "a.js") -> Data? {
            WorkspaceAppHostProtocol.verifyAsset(value, expectedPluginId: plugin, expectedVersion: version, expectedPath: path)
        }
        XCTAssertEqual(verify(asset()), Data("abc".utf8))
        XCTAssertNil(verify(asset(), plugin: "other"))
        XCTAssertNil(verify(asset(), version: "2"))
        XCTAssertNil(verify(asset(), path: "b.js"))
        for invalid in [asset("!!!!"), asset("YWJk"), asset(length: 2), asset(length: nil), asset(digest: "")] {
            XCTAssertNil(verify(invalid))
        }
        let list = try JSONDecoder().decode(WorkspaceAppsListResponse.self, from: Data(#"{"apps":[{"id":"app","name":"A","version":"1","enabled":true}]}"#.utf8))
        var policy = WorkspaceAssetPolicy()
        let args: [String: JSONValue] = ["pluginId": "app", "path": "a.js"]
        try policy.check(list, method: "workspaceApps.list", params: [:], hostId: "hub")
        try policy.check(asset(), method: "workspaceApps.readAsset", params: args, hostId: "hub")
        XCTAssertThrowsError(try policy.check(asset("YWJk"), method: "workspaceApps.readAsset", params: args, hostId: "hub"))
        let peer: [String: JSONValue] = ["hostId": "peer", "method": "workspaceApps.readAsset", "params": .object(args)]
        XCTAssertThrowsError(try policy.check(asset(), method: "mobile.peers.call", params: peer, hostId: "hub"))
        try policy.check(list, method: "mobile.peers.call", params: ["hostId": "peer", "method": "workspaceApps.list"], hostId: "hub")
        try policy.check(asset(), method: "mobile.peers.call", params: peer, hostId: "hub")
    }

    @MainActor func testAccessLRUAndByteLimit() {
        let cache = WorkspaceAppAssetCache()
        func put(_ path: String, _ data: Data) {
            cache.put(hostId: "h", pluginId: "app", version: "1", path: path, data: data, mimeType: "text/plain")
        }
        func get(_ path: String) -> Data? {
            cache.get(hostId: "h", pluginId: "app", version: "1", path: path)?.data
        }
        let chunk = Data(repeating: 1, count: 4 * 1024 * 1024)
        for index in 0..<6 { put(String(index), chunk) }
        XCTAssertNotNil(get("0"))
        put("6", Data([1]))
        XCTAssertNil(get("1"))
        XCTAssertNotNil(get("0"))
        put("6", chunk)
        XCTAssertNotNil(get("2"))
        cache.invalidate(hostId: "h", pluginId: "app")
        XCTAssertNil(get("0"))
        for index in 0..<96 { put(String(index), Data([1])) }
        XCTAssertNotNil(get("0"))
        put("96", Data([1]))
        XCTAssertNil(get("1"))
        XCTAssertNotNil(get("0"))
    }
}
