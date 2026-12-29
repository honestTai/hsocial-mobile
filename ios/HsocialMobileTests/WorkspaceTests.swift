import CryptoKit
import XCTest
@testable import hsocial

final class WorkspaceTests: XCTestCase {
    func testDaemonModeDoesNotChangeTheHostPlatform() throws {
        let host = KnownHost(hostId: "mac", hostStatic: Data(repeating: 1, count: 32), relays: [],
                             name: "Mac", platform: "darwin", headless: true)
        XCTAssertEqual(host.platformDisplayName, "macOS")
        XCTAssertFalse(host.isLinuxNode)
        let payload = Data(#"{"hostId":"pc","name":"PC","platform":"win32","headless":true,"online":true}"#.utf8)
        let peer = try JSONDecoder().decode(MeshPeerInfo.self, from: payload)
        XCTAssertFalse(peer.isLinuxNode)
        XCTAssertEqual(peer.safePlatform, "win32")
        XCTAssertTrue(route("server", online: true).isLinuxNode)
    }

    func testAssistantAndProjectDeliverables() {
        let text = "交付 `exports/内容复盘 Q4.pptx`、`./exports/内容复盘 Q4.pptx` 和 exports/brief.PPTX。忽略 https://example.invalid/a.pdf 和 `../a.pdf`。"
        let files = ArtifactLinkExtractor.extract(from: text)
        XCTAssertEqual(files.map(\.target), ["exports/内容复盘 Q4.pptx", "exports/brief.PPTX"])
        XCTAssertEqual(files.first?.name, "内容复盘 Q4.pptx")
        let links = ArtifactLinkExtractor.extract(from: "已生成exports/brief.pptx，见[文档](exports/复盘%20Q4.pdf) `./exports/brief.pptx` [网页](https://example.invalid/exports/b.pdf) `cat exports/a.md` [外部](../a.pdf)")
        XCTAssertEqual(links.map(\.target), ["exports/brief.pptx", "exports/复盘 Q4.pdf"])
        XCTAssertEqual(ArtifactLinkExtractor.extract(from: "See exports/brief.pptx. Ignore exports/tmp.pdf.bak").map(\.target), ["exports/brief.pptx"])
    }

    @MainActor func testInboxAndWorkspaceNoticesStayScopedToTheirHost() {
        let host = KnownHost(hostId: "pc", hostStatic: Data(repeating: 3, count: 32), relays: [], name: "Test")
        let identity = DeviceIdentity(staticKey: Curve25519.KeyAgreement.PrivateKey(), deviceId: "phone", keychainError: nil)
        let connection = HostConnection(host: host, identity: identity)
        let runtime = HostRuntime(host: host, connection: connection)
        var arrivals = 0
        runtime.onInboxUpdated = { _, notify in if notify { arrivals += 1 } }
        for added in [true, false] {
            connection.onEvent?(.object(["channel": .string("transfers:changed"), "added": .bool(added)]))
        }
        XCTAssertEqual(arrivals, 0, "An event alone must never trigger a toast")
        XCTAssertEqual(runtime.inboxRevision, 2)
        let change: JSONValue = .object(["channel": .string("projects:changed"), "projectId": .string("p")])
        connection.onEvent?(change)
        connection.onEvent?(.object(["channel": .string("peer:event"), "hostId": .string("unknown"), "event": change]))
        XCTAssertEqual(runtime.projectRevisions, ["pc": 1])
    }

    func testProjectExportsAreScoped() {
        XCTAssertEqual(RemoteFileMeta.target(for: "./exports/brief.pptx", projectId: "prj_a"), "project-exports/prj_a/brief.pptx")
        XCTAssertEqual(RemoteFileMeta.target(for: "exports/brief.pptx", projectId: nil), "exports/brief.pptx")
        XCTAssertEqual(RemoteFileMeta.target(for: "workspace/brief.pptx", projectId: "prj_b"), "workspace/brief.pptx")
    }

    private func route(_ host: String, via: String? = nil, online: Bool, grant: String = "readonly") -> ControlTarget {
        ControlTarget(hostId: host, viaHostId: via, viaHostName: via, name: host, platform: "linux",
            headless: true, online: online, usable: online, transportLabel: "LAN", latencyMs: nil,
            grant: grant, sessionCount: 0, runningCount: 0, pendingCount: 0)
    }

    func testPhonePermissionNeverExceedsEitherGrant() {
        XCTAssertEqual(route("pc", online: true).mobilePermission(.full), .readonly)
        let writable = route("pc", online: true, grant: "confirm_writes")
        XCTAssertEqual(writable.mobilePermission(.full), .confirmWrites)
        XCTAssertEqual(writable.mobilePermission(.readonly), .readonly)
        XCTAssertEqual(writable.mobilePermission(nil), .readonly)
    }

    func testFullAccessIsOfferedOnlyWhenTheComputerGrantsIt() {
        XCTAssertEqual(route("pc", online: true, grant: "confirm_writes").allowedPermissions, [.readonly, .confirmWrites])
        let full = route("pc", online: true, grant: "full")
        XCTAssertEqual(full.allowedPermissions, PermissionMode.allCases)
        XCTAssertEqual(full.mobilePermission(.full), .full)
        XCTAssertEqual(PermissionMode.tighter("full", "confirm_writes"), .confirmWrites)
        XCTAssertEqual(route("pc", online: true, grant: "future").ceiling, .readonly)
    }

    func testAgentFilesNeedFullAccess() {
        func t(_ p: String, _ project: String?, full: Bool = true) -> String { RemoteFileMeta.target(for: p, projectId: project, sessionId: "s1", fullAccess: full) }
        XCTAssertEqual(t("./src/a.md", "p1"), "project-files/p1/src/a.md")
        XCTAssertEqual(t("/tmp/a.md", "p1"), "session-files/s1//tmp/a.md")
        XCTAssertEqual(t("notes.md", nil), "session-files/s1/notes.md")
        XCTAssertEqual(t("exports/a.pdf", "p1"), "project-exports/p1/a.pdf")
        XCTAssertEqual(t("workspace/a.md", "p1"), "workspace/a.md")
        XCTAssertEqual(t("src/a.md", "p1", full: false), "src/a.md")
    }

    func testDefaultAgentFollowsTheComputer() throws {
        func agents(_ fallback: String) throws -> AgentsResponse {
            try JSONDecoder().decode(AgentsResponse.self, from: Data("""
            {"defaultAgent":"\(fallback)","agents":[
              {"id":"codex","name":"Codex","installed":false,"models":[],"defaultModel":""},
              {"id":"claude-code","name":"Claude Code","installed":true,"models":[],"defaultModel":""},
              {"id":"kimi","name":"Kimi","installed":true,"models":[],"defaultModel":""}]}
            """.utf8))
        }
        XCTAssertEqual(try agents("kimi").preferred?.id, "kimi")
        XCTAssertEqual(try agents("codex").preferred?.id, "claude-code")
        XCTAssertEqual(try agents("codex").installed.map(\.id), ["claude-code", "kimi"])
        XCTAssertNotNil(AgentMark.asset("claude-code"))
        XCTAssertNil(AgentMark.asset("unknown"))
    }

    func testPreferOnlineThenDirectWithoutDuplicateHosts() {
        let offline = route("server", online: false)
        let first = route("server", via: "mac", online: false)
        let live = route("server", via: "pc", online: true)
        let direct = route("server", online: true)
        let another = route("other", online: true)
        XCTAssertEqual(ControlTarget.preferredRoutes([offline, another, first, live]), [live, another])
        XCTAssertEqual(ControlTarget.preferredRoutes([first, live, direct, offline]), [direct])
        XCTAssertEqual(ControlTarget.preferredRoutes([direct, live]), [direct])
        XCTAssertEqual(ControlTarget.preferredRoutes([first, offline]), [offline])
        XCTAssertFalse(live.canConfirmWrites)
    }

    func testFoldersGroupConversationsByDeviceProject() throws {
        func session(_ id: String, _ project: String?, at: String, running: Bool = false, waiting: Bool = false) -> SessionDigest {
            SessionDigest(id: id, title: id, agentId: "codex", modelId: "m", projectId: project,
                projectName: project.map { "名称 \($0)" }, createdAt: at, updatedAt: at, running: running,
                tone: .idle, line: "", pending: waiting ? [PendingPermission(id: "p", command: "ls", at: at, destructive: nil)] : [])
        }
        let raw = #"[{"id":"b","name":"乙","isGit":true,"branch":"main","exists":true},{"id":"a","name":"甲","isGit":false,"exists":false}]"#
        let projects = try JSONDecoder().decode([ExecutionWorkspace.Project].self, from: Data(raw.utf8))
        let sessions = [session("new", "b", at: "4"), session("wait", "b", at: "1", waiting: true), session("run", "b", at: "2", running: true),
                        session("gone", "x", at: "3"), session("loose", nil, at: "3")]

        let folders = ConversationFolder.group(projects: projects, sessions: sessions)
        XCTAssertEqual(folders.map(\.projectId), ["b", "a", "x", nil])
        XCTAssertEqual(folders[0].sessions.map(\.id), ["wait", "run", "new"])
        XCTAssertEqual(folders[0].branch, "main")
        XCTAssertEqual([folders[0].waitingCount, folders[0].runningCount], [1, 1])
        XCTAssertEqual(folders.map(\.available), [true, false, false, true])
        XCTAssertEqual(folders[2].name, "名称 x")
        XCTAssertEqual(folders[3].sessions.map(\.id), ["loose"])

        // Before the project list arrives, conversations still show and can be continued.
        let early = ConversationFolder.group(projects: nil, sessions: sessions)
        XCTAssertEqual(early.map(\.projectId), ["b", "x", nil])
        XCTAssertTrue(early.allSatisfy(\.available))
        XCTAssertEqual(ConversationFolder.group(projects: [], sessions: []).map(\.id), [""])
    }

    func testBranchStateAndOccupiedWorktree() throws {
        let raw = #"{"projectId":"one","isGit":true,"branch":null,"head":"123456789ab","local":["main"],"occupied":["main"],"remote":["origin/main"]}"#
        let state = try JSONDecoder().decode(Branches.self, from: Data(raw.utf8))
        XCTAssertEqual(state.display, "HEAD · 1234567")
        XCTAssertTrue(state.occupied.contains("main"))
        XCTAssertNil(state.shareGit)
    }

    func testGitReviewAndLocalOnlyApprovals() throws {
        let state = #"{"projectId":"one","isGit":true,"shareGit":true,"branch":"main","local":[],"remote":[],"occupied":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(Branches.self, from: Data(state.utf8)).shareGit, true)
        let raw = #"{"projectId":"one","branch":"main","changedFiles":[{"path":"src/页面 [v2].swift","code":"MM","staged":true,"unstaged":true}],"limited":false}"#
        let review = try JSONDecoder().decode(GitReview.self, from: Data(raw.utf8))
        XCTAssertEqual(review.changedFiles.first?.path, "src/页面 [v2].swift")
        XCTAssertEqual(review.changedFiles.first?.staged, true)
        XCTAssertEqual(review.changedFiles.first?.unstaged, true)
        let session = #"{"id":"a","title":"Coding","agentId":"codex","modelId":"default","createdAt":"0","updatedAt":"1","entries":[{"id":"pty","kind":"permission","at":"0","status":"pending","localOnly":true},{"id":"edit","kind":"permission","at":"1","status":"pending"}]}"#
        let detail = try JSONDecoder().decode(SessionDetail.self, from: Data(session.utf8))
        XCTAssertEqual(detail.pendingPermissions.map(\.id), ["edit"])
    }

    @MainActor func testDownloadRejectsCorruptPayloadAndInvalidOffsets() async throws {
        let raw = #"{"id":"file","name":"test","size":1,"sha256":"invalid"}"#
        let file = try JSONDecoder().decode(InboxFile.self, from: Data(raw.utf8))
        for offset in [0, 1] {
            let client = TransferClient(hostId: "pc") { method, args in
                XCTAssertEqual(method, "transfers.read")
                XCTAssertEqual(args["expectedHostId"], .string("pc"))
                return .object(["data": .string("YQ=="), "offset": .number(Double(offset))])
            }
            do { _ = try await client.download(file) { _ in }; XCTFail("invalid download") }
            catch { XCTAssertEqual((error as? RemoteError)?.code, "transfer") }
        }
    }

    @MainActor func testTransferRecoversLostWriteAndReadRepliesWithoutDuplicatingBytes() async throws {
        let data = Data(repeating: 0x61, count: TransferClient.chunkSize + 17)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: source, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: source) }
        var saved = Data()
        var digest: JSONValue?
        var starts = 0
        var reads: [Int] = []
        let request = UUID().uuidString
        let client = TransferClient(hostId: "cloud") { method, params in
            XCTAssertEqual(params["expectedHostId"], .string("cloud"))
            switch method {
            case "transfers.begin":
                starts += 1
                XCTAssertEqual(params["requestId"], .string(request))
                digest = params["sha256"]
                return .object(["id": .string("file"), "offset": .number(Double(saved.count)), "chunkBytes": .number(65536)])
            case "transfers.write":
                XCTAssertEqual(params["offset"], .number(Double(saved.count)))
                saved.append(try XCTUnwrap(Data(base64Encoded: params["data"]?.string ?? "")))
                if saved.count == 65536 { throw RemoteError(code: "offline", message: "lost ack") }
                return .object(["offset": .number(Double(saved.count))])
            case "transfers.finish":
                return .object(["id": .string("file"), "size": .number(Double(saved.count)),
                                "name": .string("test.txt"), "sha256": try XCTUnwrap(digest)])
            case "transfers.read":
                let offset = Int(try XCTUnwrap(params["offset"]?.double))
                reads.append(offset)
                if reads.count == 2 { throw RemoteError(code: "TIMEOUT", message: "lost read") }
                let end = min(offset + 65536, saved.count)
                return .object(["offset": .number(Double(end)), "data": .string(saved[offset..<end].base64EncodedString())])
            default:
                XCTFail(method)
                throw RemoteError(code: "unsupported", message: method)
            }
        }
        let file = try await client.upload(source, requestId: request) { _ in }
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(saved, data)
        let copy = try await client.download(file) { _ in }
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        XCTAssertEqual(reads, [0, 65536, 65536])
        XCTAssertEqual(try Data(contentsOf: copy), data)
    }

    @MainActor func testIncompatibleTransferProtocolAndRevokedAccessFailImmediately() async throws {
        var calls = 0
        let client = TransferClient(hostId: "pc") { method, _ in
            calls += 1
            if method == "transfers.list" {
                return .object(["version": .number(2), "chunkBytes": .number(65536), "hash": .string("sha256"), "files": .array([])])
            }
            throw RemoteError(code: "restricted", message: "removed")
        }
        do { _ = try await client.list(); XCTFail("unexpected version") }
        catch { XCTAssertEqual((error as? RemoteError)?.code, "unsupported") }
        let file = InboxFile(id: "f", name: "report.txt", sha256: String(repeating: "a", count: 64), size: 1, sender: nil, canRemove: nil)
        do { _ = try await client.download(file) { _ in }; XCTFail("unexpected access") }
        catch { XCTAssertEqual((error as? RemoteError)?.code, "restricted") }
        XCTAssertEqual(calls, 2)
    }

    func testRetryOnlyReusesAnIdenticalTask() {
        var attempt = PromptAttempt()
        var task: [String: JSONValue] = ["text": .string("review"), "expectedHostId": .string("pc")]
        let first = attempt.prepare(task)
        XCTAssertEqual(attempt.prepare(task), first)
        task["mcpServerIds"] = .array([])
        let next = attempt.prepare(task)
        XCTAssertNotEqual(first["clientRequestId"], next["clientRequestId"])
        XCTAssertEqual(next["mcpServerIds"], .array([]))
        task["expectedHostId"] = .string("server")
        XCTAssertNotEqual(next["clientRequestId"], attempt.prepare(task)["clientRequestId"])
    }

    func testDecodeExecutionWorkspaceAndSession() throws {
        let workspace = #"{"agentId":"codex","projectId":"demo","projects":[{"id":"demo","name":"Demo","isGit":true,"branch":"main","exists":true}],"mcpServers":[{"id":"media","name":"Media"}],"skills":[]}"#
        let result = try JSONDecoder().decode(ExecutionWorkspace.self, from: Data(workspace.utf8))
        XCTAssertEqual(result.projects.first?.id, result.projectId)
        XCTAssertEqual(result.mcpServers.first?.name, "Media")
        let session = #"{"id":"abc","agentId":"codex","modelId":"default","title":"Review","createdAt":"0","updatedAt":"1","entries":[],"mcpServerIds":[],"projectId":"demo","projectName":"Demo"}"#
        let detail = try JSONDecoder().decode(SessionDetail.self, from: Data(session.utf8))
        XCTAssertEqual(detail.mcpServerIds, [])
        XCTAssertEqual(detail.projectName, "Demo")
        XCTAssertNil(detail.retry)
    }

    func testModelRetryShowsCodeAndAttemptWithoutProviderDetails() throws {
        let session = #"{"id":"s","agentId":"claude-code","modelId":"opus","title":"Test","createdAt":"0","updatedAt":"1","entries":[],"retry":{"attempt":3,"status":503}}"#
        let detail = try JSONDecoder().decode(SessionDetail.self, from: Data(session.utf8))
        XCTAssertEqual(detail.retry?.attempt, 3)
        XCTAssertTrue(detail.retry?.label.contains("HTTP 503") == true)
        XCTAssertFalse(AgentRetry(attempt: 2, status: nil).label.contains("HTTP"))
    }

    @MainActor func testApprovalScopeSurvivesRemoteSessionRefresh() throws {
        let session = #"{"id":"s","agentId":"codex","modelId":"default","title":"Test","createdAt":"0","updatedAt":"1","entries":[{"kind":"permission","status":"pending","id":"once","at":"1","onceOnly":true},{"kind":"permission","status":"pending","id":"private","at":"1","localOnly":true}]}"#
        let detail = try JSONDecoder().decode(SessionDetail.self, from: Data(session.utf8))
        let host = KnownHost(hostId: "pc", hostStatic: Data(repeating: 3, count: 32), relays: [], name: "Test")
        let identity = DeviceIdentity(staticKey: Curve25519.KeyAgreement.PrivateKey(), deviceId: "phone", keychainError: nil)
        let runtime = HostRuntime(host: host, connection: HostConnection(host: host, identity: identity))
        let digest = runtime.makeDigest(from: detail, running: true)
        XCTAssertEqual(digest.pending.map(\.id), ["once"])
        XCTAssertTrue(digest.pending.first?.onceOnly == true)
    }

    func testSingleUseApprovalsNeverOfferPersistentConsentOrAssumeAWritingCommand() {
        var approval = PendingPermission(id: "x", command: "MCP · media / stats", at: "0", destructive: false, onceOnly: true)
        XCTAssertTrue(approval.accepts("allow_once"))
        XCTAssertTrue(approval.accepts("reject"))
        XCTAssertFalse(approval.accepts("allow_always"))
        XCTAssertFalse(approval.accepts("unknown"))
        XCTAssertFalse(approval.approvalTitle.contains("写入"))
        approval.onceOnly = nil
        XCTAssertTrue(approval.accepts("allow_always"))
    }
}

final class InboxTransferTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let file = InboxFile(id: "f", name: "report.txt",
        sha256: SHA256.hash(data: Data("ab".utf8)).map { String(format: "%02x", $0) }.joined(),
        size: 2, sender: nil, canRemove: false)

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    @MainActor private func makeStore() -> TransferReceiptStore {
        TransferReceiptStore(directory: root, cacheDirectory: root)
    }

    @MainActor private func seed(_ store: TransferReceiptStore, _ text: String) throws -> URL {
        let url = store.partialURL(hostId: "hub", file: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @MainActor func testResumeAfterRetryExhaustion() async throws {
        let store = makeStore()
        var offsets: [Int] = []
        var online = false
        let client = TransferClient(hostId: "hub") { _, args in
            let offset = Int(try XCTUnwrap(args["offset"]?.double))
            offsets.append(offset)
            if offset == 1 && !online { throw RemoteError(code: "offline", message: "offline") }
            return .object(["offset": .number(Double(offset + 1)), "data": .string(offset == 0 ? "YQ==" : "Yg==")])
        }
        do { _ = try await client.download(file, receiptStore: store); XCTFail() }
        catch { XCTAssertEqual((error as? RemoteError)?.code, "offline") }
        XCTAssertEqual(offsets, [0, 1, 1, 1])
        XCTAssertEqual(store.deliveryState(hostId: "hub", file: file), .paused(downloadedBytes: 1, totalBytes: 2))
        XCTAssertGreaterThan(store.revision, 0)
        offsets.removeAll()
        online = true
        var progress: [Double] = []
        let dest = try await client.download(file, receiptStore: makeStore()) { progress.append($0) }
        defer { try? FileManager.default.removeItem(at: dest.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: dest), Data("ab".utf8))
        XCTAssertEqual(offsets, [1])
        XCTAssertEqual(progress, [0.5, 1])
        let restored = makeStore()
        XCTAssertTrue(restored.isVerified(hostId: "hub", file: file))
        XCTAssertFalse(restored.isVerified(hostId: "other", file: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: restored.partialURL(hostId: "hub", file: file).path))
    }

    @MainActor func testTamperedPrefixAndCompletePartAreAlwaysHashed() async throws {
        let store = makeStore()
        var reads = 0
        let client = TransferClient(hostId: "hub") { _, args in
            XCTAssertEqual(args["offset"]?.double, 1)
            reads += 1
            return .object(["offset": .number(2), "data": .string("Yg==")])
        }
        for text in ["x", "xb"] {
            let url = try seed(store, text)
            do { _ = try await client.download(file, receiptStore: store); XCTFail() }
            catch { XCTAssertEqual((error as? RemoteError)?.code, "transfer") }
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertFalse(store.isVerified(hostId: "hub", file: file))
        }
        _ = try seed(store, "ab")
        XCTAssertEqual(store.partialBytes(hostId: "hub", file: file), 0)
        var progress: [Double] = []
        let dest = try await client.download(file, receiptStore: store) { progress.append($0) }
        defer { try? FileManager.default.removeItem(at: dest.deletingLastPathComponent()) }
        XCTAssertEqual(progress, [1])
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(store.isVerified(hostId: "hub", file: file))
    }

    @MainActor func testCancellationAndRevocationDiscardPartial() async throws {
        let store = makeStore()
        for cancel in [true, false] {
            let url = try seed(store, "a")
            let client = TransferClient(hostId: "hub") { _, _ in
                if cancel { throw CancellationError() }
                throw RemoteError(code: "restricted", message: "removed")
            }
            do { _ = try await client.download(file, receiptStore: store); XCTFail() }
            catch { XCTAssertEqual(error is CancellationError, cancel) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertEqual(store.deliveryState(hostId: "hub", file: file), .pending)
        }
    }

    @MainActor func testExpiryOversizeAndSymlinkNeverReuseBytes() async throws {
        let store = makeStore()
        let url = try seed(store, "a")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -1801)], ofItemAtPath: url.path)
        XCTAssertEqual(makeStore().partialBytes(hostId: "hub", file: file), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        _ = try seed(store, "abc")
        XCTAssertEqual(store.partialBytes(hostId: "hub", file: file), 0)
        let outside = root.appendingPathComponent("outside")
        try Data("x".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        let client = TransferClient(hostId: "hub") { _, args in
            XCTAssertEqual(args["offset"]?.double, 0)
            return .object(["offset": .number(2), "data": .string("YWI=")])
        }
        let dest = try await client.download(file, receiptStore: store)
        defer { try? FileManager.default.removeItem(at: dest.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: outside), Data("x".utf8))
        XCTAssertEqual(try Data(contentsOf: dest), Data("ab".utf8))
    }

    @MainActor func testSeenLimitAndReceiptIdentity() async throws {
        let store = makeStore()
        let rows = (0...500).map { InboxFile(id: "id-\($0)", name: "a", sha256: "a", size: 1, sender: nil, canRemove: false) }
        XCTAssertEqual(store.takeNewIncoming(hostId: "hub", files: rows + [rows[0]]), 501)
        XCTAssertEqual(makeStore().takeNewIncoming(hostId: "hub", files: [rows[0]]), 0)
        XCTAssertEqual(makeStore().takeNewIncoming(hostId: "hub", files: [rows[500]]), 1)
        try store.markVerified(hostId: "hub", file: file)
        XCTAssertEqual(store.takeNewIncoming(hostId: "hub", files: [file]), 0)
        let replaced = InboxFile(id: file.id, name: file.name, sha256: "changed", size: file.size, sender: nil, canRemove: false)
        XCTAssertFalse(store.isVerified(hostId: "hub", file: replaced))
        XCTAssertEqual(store.takeNewIncoming(hostId: "hub", files: [replaced]), 1)
    }

    #if targetEnvironment(simulator)
    @MainActor func testReconnectAndEventsDeduplicatePendingInbox() async throws {
        let store = makeStore()
        let host = KnownHost(hostId: "hub", hostStatic: Data(repeating: 3, count: 32), relays: [], name: "PC")
        let model = AppModel(savedHosts: [host], transferReceipts: store)
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.onHostUpdated = nil
        let raw = #"{"host":{"hostId":"hub","name":"PC","platform":"linux","version":"1"}}"#
        var welcome = try JSONDecoder().decode(WelcomePayload.self, from: Data(raw.utf8))
        XCTAssertNil(welcome.inbox)
        welcome.inbox = InboxSummary(total: 5, incoming: 4)
        let rows = #"[{"id":"f","name":"report.txt","sha256":"\#(file.sha256)","size":2,"canRemove":false},{"id":"own","name":"a","sha256":"b","size":1,"incoming":false,"canRemove":false},{"id":"chat","name":"photo.png","sha256":"e","size":1,"incoming":true,"purpose":"attachment","canRemove":true},{"id":"second","name":"s","sha256":"c","size":1,"incoming":true,"purpose":"inbox","canRemove":true}]"#
        var listing = try JSONDecoder().decode(JSONValue.self, from: Data(rows.utf8))
        rt.inboxClient = TransferClient(hostId: "hub") { method, args in
            XCTAssertEqual(method, "transfers.list")
            XCTAssertEqual(args["expectedHostId"]?.string, "hub")
            return .object(["version": .number(1), "hash": .string("sha256"), "chunkBytes": .number(65536), "files": listing])
        }
        let update = rt.onInboxUpdated
        var responses = 0
        rt.onInboxUpdated = { files, notify in update?(files, notify); responses += 1 }
        func waitForResponse(_ expected: Int) async throws {
            for _ in 0..<200 where responses < expected { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(responses, expected)
        }
        rt.connection.simulateConnectedRoute(.lan(label: "test"))
        rt.connection.onConnected?(welcome)
        XCTAssertEqual(model.totalPendingInboxCount, 4)
        try await waitForResponse(1)
        XCTAssertEqual(model.totalPendingInboxCount, 2)
        let toast = try XCTUnwrap(model.toast)
        XCTAssertTrue(toast.text.contains("2 个新文件"))
        XCTAssertEqual(model.inboxDeliveryState(hostId: "hub", file: file), .pending)
        let own = try XCTUnwrap(rt.inboxFiles.first { $0.id == "own" })
        XCTAssertEqual(model.inboxDeliveryState(hostId: "hub", file: own), .uploaded)
        let chat = try XCTUnwrap(rt.inboxFiles.first { $0.id == "chat" })
        XCTAssertTrue(chat.isAttachment)
        XCTAssertFalse(chat.isIncoming)
        XCTAssertEqual(model.inboxDeliveryState(hostId: "hub", file: chat), .attachment)
        _ = try seed(store, "a")
        XCTAssertEqual(model.inboxDeliveryState(hostId: "hub", file: file), .paused(downloadedBytes: 1, totalBytes: 2))
        model.clearPausedDownload(hostId: "hub", file: file)
        XCTAssertEqual(model.inboxDeliveryState(hostId: "hub", file: file), .pending)
        try store.markVerified(hostId: "hub", file: file)
        guard case .verified = model.inboxDeliveryState(hostId: "hub", file: file) else { return XCTFail() }
        XCTAssertEqual(model.pendingInboxCount(for: "hub"), 1)
        rt.connection.onEvent?(.object(["channel": .string("transfers:changed"), "added": .bool(true)]))
        try await waitForResponse(2)
        rt.connection.onConnected?(welcome)
        try await waitForResponse(3)
        XCTAssertEqual(rt.inboxRevision, 3)
        XCTAssertEqual(model.toast?.id, toast.id)
        XCTAssertEqual(makeStore().takeNewIncoming(hostId: "hub", files: rt.inboxFiles), 0)
        XCTAssertEqual(makeStore().takeNewIncoming(hostId: "other", files: rt.inboxFiles), 2)
        let fresh: JSONValue = .object(["id": .string("new"), "name": .string("new"), "sha256": .string("d"),
                                        "size": .number(1), "incoming": .bool(true)])
        listing = .array([fresh] + (listing.array ?? []))
        rt.connection.onConnected?(welcome)
        try await waitForResponse(4)
        XCTAssertEqual(model.totalPendingInboxCount, 2)
        XCTAssertTrue(model.toast?.text.contains("1 个新文件") == true)
        listing = .array([])
        await model.refreshInbox(for: "hub")
        XCTAssertEqual(model.totalPendingInboxCount, 0)
    }
    #endif
}
