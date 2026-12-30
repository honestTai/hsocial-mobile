import XCTest
@testable import hsocial

final class ManageV081Tests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    private func snapshot(_ state: String? = nil, disabled: Bool = false) throws -> McpV2Snapshot {
        let raw = #"""
        {"schemaVersion":2,"hostId":"mac","revision":1,"summary":{"total":1,"hidden":0,"enabled":1,"pending":0},
         "items":[{"id":"tool","definitionId":"tool","name":"Test","label":"Test","description":"","owner":"hsocial",
           "distribution":"vendor","publisher":"test","transport":"http","missingTarget":false,
           "credentials":{"envKeys":[],"headerKeys":[],"missingKeys":[]},"sources":[],"bindings":[],
           "policy":{"mode":"managed","agents":{"mode":"all"},"projects":{"mode":"all"},"disabledTools":[],
             "shareWithOtherAgents":false,"isolation":"session","hidden":false,"revision":1},
           "health":{"status":"connected","tools":[]},"actions":{"canShare":false,"canManage":true,"canToggle":true,
             "canEditPolicy":true,"canCheck":true,"canRemove":true,"canForget":false,"canEditCredentials":false,"canManageApp":false}}],
         "catalog":[{"id":"tool","name":"Test","transport":"http","requiredEnvKeys":[],"trusted":true,"requiresInstall":false}],
         "agentCapabilities":[],"sourceErrors":[],"migration":{"version":2,"pending":[]}}
        """#
        var root = try XCTUnwrap(try decode(JSONValue.self, raw).object)
        if let state {
            var item = try XCTUnwrap(root["items"]?.array?.first?.object)
            var actions = try XCTUnwrap(item["actions"]?.object)
            actions["canOAuth"] = true
            item["actions"] = .object(actions)
            if disabled {
                var policy = try XCTUnwrap(item["policy"]?.object)
                policy["mode"] = "disabled"
                item["policy"] = .object(policy)
            }
            item["oauth"] = .object(["state": .string(state), "supported": true, "hasRefreshToken": true,
                                      "hasCustomClient": false, "flowId": "flow", "expiresAt": "2026-12-30T00:00:00Z"])
            item["authMode"] = "oauth"
            item["docsUrl"] = "https://example.org/doc"
            item["keyUrl"] = "https://example.org/setup"
            root["items"] = .array([.object(item)])
            root["categories"] = .array([.object(["id": "dev", "name": "开发", "enName": "Development", "order": 1])])
            var template = try XCTUnwrap(root["catalog"]?.array?.first?.object)
            template["maintenanceStatus"] = "archived"
            template["requiresCustomClient"] = true
            template["accessMode"] = "readonly"
            template["authMode"] = "oauth"
            template["docsUrl"] = item["docsUrl"]
            template["keyUrl"] = item["keyUrl"]
            template["requiredEnvKeys"] = .array(["FIELD"])
            var legacy = template
            legacy["authMode"] = nil
            root["catalog"] = .array([.object(template), .object(legacy)])
        }
        return try JSONValue.object(root).decode()
    }

    func testLegacyAndNewMcpSnapshot() throws {
        let old = try snapshot()
        XCTAssertNil(old.categories)
        XCTAssertNil(old.items[0].oauth)
        XCTAssertFalse(old.items[0].actions.canOAuth)
        XCTAssertEqual(old.catalog[0].authGroup, "instant")
        let current = try snapshot("expired")
        XCTAssertEqual(current.categories?.first?.enName, "Development")
        XCTAssertEqual(current.categories?.first?.order, 1)
        XCTAssertEqual(current.catalog.map(\.authGroup), ["oauth", "api_key"])
        XCTAssertEqual(current.catalog.first?.requiresCustomClient, true)
        XCTAssertEqual(current.catalog.first?.maintenanceStatus, "archived")
        XCTAssertEqual(current.catalog.first?.accessMode, "readonly")
        let item = current.items[0]
        XCTAssertEqual(item.authMode, "oauth")
        XCTAssertEqual(item.docsUrl, current.catalog.first?.docsUrl)
        XCTAssertEqual(item.keyUrl, current.catalog.first?.keyUrl)
        XCTAssertTrue(item.actions.canOAuth)
        XCTAssertTrue(item.needsAttention)
        XCTAssertEqual(item.healthChip.text, "授权已过期")
        XCTAssertEqual(item.oauth?.flowId, "flow")
        XCTAssertEqual(item.oauth?.hasRefreshToken, true)
        XCTAssertEqual(item.oauth?.hasCustomClient, false)
        XCTAssertNotNil(item.oauth?.expiresAt)
        XCTAssertTrue(try snapshot("needs_auth").items[0].needsAttention)
        XCTAssertEqual(try snapshot("signing_in").items[0].healthChip.text, "等待浏览器授权…")
        XCTAssertEqual(try snapshot("refreshing").items[0].healthChip.text, "刷新授权中…")
        XCTAssertFalse(try snapshot("expired", disabled: true).items[0].needsAttention)
        XCTAssertFalse(try snapshot("connected").items[0].needsAttention)
        let immediate = try decode(McpV2OAuthStartResult.self, #"{"status":"authorized","url":null,"flowId":null}"#)
        XCTAssertNil(immediate.url)
        let partial = try decode(McpV2OAuthStartResult.self, #"{"status":"redirect","flowId":"flow","url":"https://example.org/auth","oauth":{"state":"signing_in"}}"#)
        XCTAssertEqual(partial.oauth?.state, "signing_in")
        XCTAssertEqual(partial.oauth?.hasCustomClient, false)
        XCTAssertEqual(partial.oauth?.supported, false)
    }

    func testGoogleServicesAndLegacyStatus() throws {
        let old = try decode(ManagedGoogleEnvelope.self, #"{"google":{"available":true,"connected":false,"services":[{"id":"drive","name":"Drive","granted":false}]}}"#)
        XCTAssertNil(old.google.signingIn)
        XCTAssertNil(old.google.enabledServiceIds)
        XCTAssertNil(old.google.services.first?.enabled)
        let ids = ["gmail", "calendar", "drive", "docs", "sheets", "slides", "tasks", "people", "chat", "forms", "meet", "classroom", "youtube"]
        let services = ids.enumerated().map { i, id in
            JSONValue.object(["id": .string(id), "name": .string(id), "description": "服务", "granted": .bool(i < 3),
                "enName": .string(id.capitalized), "enDescription": "Service", "enabled": .bool(i < 2),
                "kind": i < 9 ? "mcp" : "rest", "group": i < 9 ? "workspace" : i < 12 ? "workspace_extra" : "media"])
        }
        let google: ManagedGoogle = try JSONValue.object(["available": true, "connected": true, "signingIn": false,
            "enabledServiceIds": .from(Array(ids.prefix(2))), "services": .array(services)]).decode()
        XCTAssertEqual(google.services.map(\.id), ids)
        XCTAssertEqual(google.services.filter { $0.enabled == true }.map(\.id), google.enabledServiceIds)
        XCTAssertEqual(google.services.last?.group, "media")
        XCTAssertEqual(google.services.last?.kind, "rest")
        XCTAssertEqual(google.services.first?.enDescription, "Service")
        XCTAssertEqual(google.signingIn, false)
    }

    func testProviderAndMarket() throws {
        let old = try decode(ManagedProviders.Item.self, #"{"id":"p","name":"P","models":{"sonnet":"a"}}"#)
        XCTAssertNil(old.modelList)
        XCTAssertEqual(old.modelSummary, "a")
        let item = try decode(ManagedProviders.Item.self, #"{"id":"p","name":"P","protocol":"acp","source":"manual","keyField":"key","modelList":["a","b"],"icon":"p.svg","web":"https://example.org"}"#)
        XCTAssertEqual(item.protocolName, "acp")
        XCTAssertEqual(item.modelList, ["a", "b"])
        XCTAssertEqual(item.modelSummary, "a · 共 2 个模型")
        XCTAssertEqual(item.source, "manual")
        XCTAssertEqual(item.keyField, "key")
        func icon(_ value: String?) throws -> URL? {
            try JSONValue.object(["id": "p", "name": "P", "icon": value.json]).decode(ManagedMarket.Item.self).safeIconURL
        }
        XCTAssertNil(try icon(nil))
        XCTAssertEqual(try icon("https://cdn.example.com/a.svg?v=1")?.host, "cdn.example.com")
        for value in ["javascript:void(0)", "file:///icon", "http://example.com/img", "https://u:p@example.com", "https://localhost/",
                      "https://10.0.0.1", "https://127.1", "https://0x7f000001", "https://2130706433", "https://[::1]", "https://[fd00::1]",
                      "https://[::ffff:127.0.0.1]", "https://192.168.0.1", "https://m.local", "https://router.lan", "https://intranet"] {
            XCTAssertNil(try icon(value))
        }
    }

    func testEffortCatalog() {
        XCTAssertEqual(canonicalEffortOrder, ["auto", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"])
        XCTAssertEqual(canonicalEffortOrder.map(effortDisplay), ["自动", "低", "中", "高", "超高", "极高", "极限", "持久深思 ∞"])
        XCTAssertTrue(canonicalEffortOrder.allSatisfy { !effortDescription($0).isEmpty })
        XCTAssertEqual(effortDisplay("EXTRA"), effortDisplay("xhigh"))
        XCTAssertEqual(effortDisplay("future"), "future")
    }

    func testSyncProjectionOmitsSecretsAndRejectsUnsafeRawTargets() throws {
        var raw: [String: JSONValue] = ["policy": .object(["mode": "managed", "disabledTools": .array(["delete"]),
            "agents": .object(["mode": "all", "secret": "ignored"])]), "url": "https://example.org/mcp",
            "envKeys": .array(["FIELD"]), "headerKeys": .array(["Authorization"]), "env": .object(["FIELD": "ignored"]),
            "headers": .object(["Authorization": "ignored"]), "oauth": .object(["state": "ignored"])]
        func project(_ policy: Bool = true, _ disabled: Bool = true) throws -> JSONValue {
            try JSONValue.object(raw).decode(McpSyncExport.self).projected(includePolicy: policy, includeDisabledTools: disabled)
        }
        let result = try project()
        XCTAssertNil(result["headers"])
        XCTAssertNil(result["env"])
        XCTAssertNil(result["oauth"])
        XCTAssertNil(result["policy"]?["agents"]?["secret"])
        XCTAssertEqual(try project(false)["policy"], .object(["disabledTools": .array(["delete"])]))
        XCTAssertNil(try project(true, false)["policy"]?["disabledTools"])
        raw["url"] = "https://example.org/mcp?token=ignored"
        XCTAssertThrowsError(try project())
        raw["url"] = nil
        raw["command"] = "npx"
        raw["args"] = .array(["-y", "@org/server"])
        XCTAssertNotNil(try project()["command"])
        raw["args"] = .array(["--password", "ignored"])
        XCTAssertThrowsError(try project())
        raw["catalogId"] = "org/server"
        XCTAssertEqual(try project(false, false), .object(["catalogId": "org/server", "policy": .object([:])]))
    }

    func testCallbackParser() throws {
        func parse(_ target: String, path: String? = nil) -> OAuthCallbackPayload? {
            OAuthLoopbackServer.parseOAuthCallbackRequest("GET \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", expectedPath: path)
        }
        let payload = try XCTUnwrap(parse("/oauth/callback?state=s%2B1&code=a%2Fb%3D&other=x", path: "/oauth/callback"))
        XCTAssertEqual(payload.state, "s+1")
        XCTAssertEqual(payload.code, "a/b=")
        XCTAssertEqual(parse("/?code=c&state=s", path: "/")?.code, "c")
        let failure = try XCTUnwrap(parse("/?error=access_denied&error_description=user+cancelled&state=s"))
        XCTAssertEqual(failure.error, "access_denied")
        XCTAssertEqual(failure.errorDescription, "user cancelled")
        XCTAssertNil(failure.code)
        XCTAssertEqual(parse("/?error=server_error")?.error, "server_error")
        XCTAssertNil(parse("/?state=s&code=c", path: "/oauth/callback"))
        XCTAssertNil(parse("/oauth/callback?state=s&code=c", path: "/"))
        for target in ["/", "/?state=s", "/?code=c", "/?code=&state=s", "/?error=", "/?error=x&code=y&state=s", "/?code=x&state=",
                       "/?state=s&code=x&%63ode=y", "/?code=c&state=s&state=t", "/?state=%ZZ&code=c", "/?state=s&code=%0D",
                       "//host/?state=s&code=c", "/other?code=c&state=s", "/oauth/callback/?state=s&code=c", "/?code=c&state=s#x"] {
            XCTAssertNil(parse(target))
        }
        XCTAssertNil(OAuthLoopbackServer.parseOAuthCallbackRequest("POST /?code=c&state=s HTTP/1.1", expectedPath: "/"))
        XCTAssertNil(OAuthLoopbackServer.parseOAuthCallbackRequest("bad request", expectedPath: nil))
    }

    @MainActor
    func testRealLoopbackAndOneShotPages() async throws {
        for path in ["/", "/oauth/callback"] {
            let receiver = OAuthLoopbackServer()
            let uri = try await receiver.start(path: path, timeout: 5)
            let pattern = path == "/" ? #"^http://127\.0\.0\.1:\d{2,5}$"# : #"^http://127\.0\.0\.1:[1-9]\d{0,4}/oauth/callback$"#
            XCTAssertNotNil(uri.range(of: pattern, options: .regularExpression))
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            var auth = try XCTUnwrap(URLComponents(string: "https://example.org/authorize"))
            auth.queryItems = [URLQueryItem(name: "state", value: "expected"), URLQueryItem(name: "redirect_uri", value: uri),
                               URLQueryItem(name: "code_challenge_method", value: "plain")]
            XCTAssertThrowsError(try receiver.bindAuthorizationURL(XCTUnwrap(auth.url)))
            auth.queryItems?[2].value = "S256"
            try receiver.bindAuthorizationURL(XCTUnwrap(auth.url))
            let wrongState = try XCTUnwrap(URL(string: uri + "?state=wrong&code=unrelated"))
            let (_, wrongReply) = try await session.data(from: wrongState)
            XCTAssertEqual((wrongReply as? HTTPURLResponse)?.statusCode, 400)
            async let callback = receiver.waitForCallback()
            let invalid = try XCTUnwrap(URL(string: uri + "/wrong?state=expected&code=unrelated"))
            let (_, rejected) = try await session.data(from: invalid)
            XCTAssertEqual((rejected as? HTTPURLResponse)?.statusCode, 400)
            let query = path == "/" ? "error=access_denied&error_description=privateDetail" : "code=callbackValue"
            let url = try XCTUnwrap(URL(string: uri + "?state=expected&" + query))
            let (data, response) = try await session.data(from: url)
            let page = String(decoding: data, as: UTF8.self)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, path == "/" ? 400 : 200)
            XCTAssertTrue(page.contains("返回 hsocial") && page.contains("Return to hsocial"))
            XCTAssertFalse(page.contains("callbackValue") || page.contains("privateDetail") || page.contains("expected"))
            let received = try await callback
            XCTAssertEqual(received.state, "expected")
            XCTAssertEqual(received.error, path == "/" ? "access_denied" : nil)
            do { _ = try await receiver.waitForCallback(); XCTFail("Callback was reusable") }
            catch OAuthLoopbackServer.Failure.alreadyUsed {}
        }
    }

    @MainActor
    func testLoopbackTimeoutAndCancellation() async throws {
        let server = OAuthLoopbackServer()
        do {
            _ = try await server.start(timeout: 0.05)
            _ = try await server.waitForCallback()
            XCTFail("Missing timeout")
        } catch OAuthLoopbackServer.Failure.timedOut {}
        let other = OAuthLoopbackServer()
        _ = try await other.start()
        other.cancel()
        do { _ = try await other.waitForCallback(); XCTFail("Missing cancellation") } catch is CancellationError {}
    }
}
