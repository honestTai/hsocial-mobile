import CryptoKit
import XCTest
@testable import hsocial

final class V082FeaturesTests: XCTestCase {
    private func previewFailure() throws -> RPCError {
        let body = #"{"type":"error","id":9,"error":{"code":"too_large","message":"preview limit","detail":{"file":{"id":"session-files/s/report.zip","name":"report.zip","relPath":"report.zip","kind":"archive","mime":"application/zip","ext":".zip","size":9000000,"realPath":"private"},"downloadTarget":"session-files/s/report.zip"}}}"#
        guard case .reply(9, .failure(let error)) = try IncomingMessage.decode(Data(body.utf8), projections: [9: .file], typedEvents: false) else {
            throw CocoaError(.coderInvalidValue)
        }
        return try XCTUnwrap(error as? RPCError)
    }

    func testPreviewErrorRetainsDownloadTarget() throws {
        let error = try previewFailure()
        XCTAssertEqual(error.detail?["downloadTarget"]?.string, "session-files/s/report.zip")
    }
}

extension V082FeaturesTests {
    private func decode<T: Decodable>(_ json: String, as: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
    private var page: String {
        ##"{"page":{"vaultId":"global","slug":"s","title":"Title","path":"pages/s.md","content":"# T","body":"T","tags":[],"sources":["raw/a"],"updatedAt":"now","version":"v1","redacted":false,"headings":[{"level":1,"text":"T","id":"t"}],"links":[{"slug":"u","label":"U","exists":false}],"backlinks":[{"slug":"p","title":"P","excerpt":"context"}]},"created":true}"##
    }
    private var raw: String { #"{"name":"a.txt","relPath":"raw/a.txt","size":7,"updatedAt":"now","ext":".txt"}"# }

    func testVaultLegacyMetadataAndRoundtrip() throws {
        let result: WikiVaultsResp = try decode(#"{"vaults":[{"id":"global","name":"G","kind":"global","projectId":null,"pageCount":2,"rawCount":1,"exists":true}]}"#)
        XCTAssertNil(result.vaults.first?.projectId)
        XCTAssertEqual(try JSONValue.from(result).decode(WikiVaultsResp.self), result)
        XCTAssertNil(JSONValue.from(result.vaults[0])["projectId"])
    }
    func testPagesTagCountsAndMissingTags() throws {
        let pages: WikiPagesResp = try decode(#"{"vaultId":"v","pages":[{"slug":"s","title":"Title","path":"s.md","tags":["t"],"updatedAt":"now","excerpt":"E","links":["x"],"backlinkCount":4,"sessionId":false}],"tags":[{"tag":"t","count":3}]}"#)
        XCTAssertEqual(pages.tags?.first?.count, 3)
        XCTAssertEqual(pages.pages.first?.links, ["x"])
        XCTAssertNil(pages.pages.first?.sessionId)
        XCTAssertNil(try decode(#"{"pages":[]}"#, as: WikiPagesResp.self).tags)
    }
    func testDetailLinksAndOptionalVersion() throws {
        let result: WikiPageResp = try decode(page)
        XCTAssertEqual(result.page.version, "v1")
        XCTAssertEqual(result.page.headings.first?.level, 1)
        XCTAssertEqual(result.page.links.first?.exists, false)
        XCTAssertEqual(result.page.backlinks.first?.excerpt, "context")
        XCTAssertEqual(result.created, true)
        let legacy: WikiPageResp = try decode(page.replacingOccurrences(of: #""version":"v1","redacted":false,"#, with: ""))
        XCTAssertNil(legacy.page.version)
        XCTAssertNil(legacy.page.redacted)
        XCTAssertEqual(try JSONValue.from(result).decode(WikiPageResp.self), result)
    }
    func testSearchScoreAndRawFormats() throws {
        let search: WikiSearchResp = try decode(#"{"results":[{"vaultId":"a","vaultName":"A","slug":"s","title":"S","tags":[],"snippet":"test","score":0.8,"updatedAt":"1"}]}"#)
        XCTAssertEqual(search.results.first?.score, 0.8)
        let list: WikiRawListResp = try decode("{\"items\":[\(raw)]}")
        XCTAssertEqual(list.items.first?.ext, ".txt")
        let read: WikiRawReadResp = try decode(#"{"vaultId":"a","name":"a.txt","content":"","redacted":true}"#)
        XCTAssertEqual(read.redacted, true)
    }
    func testWikiTriggerBoundaries() {
        XCTAssertEqual(WikiQuickTrigger.detect(in: "@wiki"), "")
        XCTAssertEqual(WikiQuickTrigger.detect(in: "你好\n@WIKI swift ui"), "swift ui")
        XCTAssertEqual(WikiQuickTrigger.detect(in: "check @wiki "), "")
        XCTAssertNil(WikiQuickTrigger.detect(in: "mail@wiki"))
        XCTAssertNil(WikiQuickTrigger.detect(in: "@wikipedia"))
        XCTAssertNil(WikiQuickTrigger.detect(in: "@wiki x\nnext"))
    }
    func testPickerBlockAndUTF16Limit() {
        XCTAssertEqual(WikiReferenceFormatter.formatReference(vaultId: "global", slug: "s", title: "T", excerptOrBody: "  hello \n"),
                       "[Wiki · 全局库 (global) / T (s)]\nhello")
        let body = String(repeating: "😀", count: 1200)
        let block = WikiReferenceFormatter.formatReference(vaultId: "project:p", slug: "s", title: "T", excerptOrBody: body + "a", vaultName: "Demo")
        XCTAssertEqual(block, "[Wiki · Demo (project:p) / T (s)]\n" + body + "\n…")
    }
    @MainActor func testWikiReadMethodsAndOmittedFilters() async throws {
        var methods = [String]()
        let client = WikiClient(rpc: TargetRPC(hostId: "h") { method, args, _ in
            methods.append(method)
            XCTAssertEqual(args["expectedHostId"], "h")
            switch method {
            case "wiki.listVaults": return ["vaults": .array([])]
            case "wiki.listPages":
                XCTAssertEqual(args["tag"], "t"); XCTAssertNil(args["query"])
                return ["pages": .array([])]
            case "wiki.search":
                XCTAssertNil(args["vaultId"]); XCTAssertEqual(args["limit"], 12)
                return ["results": .array([])]
            case "wiki.readPage": return try self.decode(self.page)
            case "wiki.graph": return ["vaultId": "v", "nodes": .array([]), "edges": .array([])]
            case "wiki.listRaw": return ["items": .array([])]
            case "wiki.readRaw": return ["vaultId": "v", "name": "a", "content": "raw"]
            default: throw CocoaError(.coderInvalidValue)
            }
        })
        _ = try await client.listVaults()
        _ = try await client.listPages(vaultId: "v", tag: "t")
        _ = try await client.readPage(vaultId: "v", slug: "s")
        _ = try await client.search(query: "x", limit: 12)
        _ = try await client.graph(vaultId: "v")
        _ = try await client.listRaw(vaultId: "v")
        _ = try await client.readRaw(vaultId: "v", name: "a")
        XCTAssertEqual(Set(methods).count, 7)
    }
    @MainActor func testWikiWritesOnlyTextAndChecksConfirmation() async throws {
        var calls = 0
        let client = WikiClient(rpc: TargetRPC(hostId: "h") { method, args, _ in
            calls += 1
            switch method {
            case "wiki.savePage":
                XCTAssertEqual(args["expectedVersion"], "v1"); XCTAssertNil(args["sources"])
                XCTAssertEqual(args["tags"], .array([])); XCTAssertEqual(args["mode"], "update")
                return try self.decode(self.page)
            case "wiki.ingestRaw":
                XCTAssertEqual(args, ["expectedHostId": "h", "content": "plain", "vaultId": "v", "name": "a.txt"])
                return ["item": try self.decode(self.raw)]
            case "wiki.deletePage":
                XCTAssertEqual(args["confirmed"], true); XCTAssertEqual(args["expectedVersion"], "v2")
                return ["ok": true, "slug": "s"]
            default: throw CocoaError(.coderInvalidValue)
            }
        })
        do { _ = try await client.deletePage(vaultId: "v", slug: "s", confirmed: false); XCTFail() }
        catch { XCTAssertEqual(error.remoteCode, "CONFIRM_REQUIRED") }
        _ = try await client.savePage(vaultId: "v", slug: "s", title: "T", body: "body", tags: [], mode: "update", expectedVersion: "v1")
        _ = try await client.ingestRaw(vaultId: "v", name: "a.txt", content: "plain")
        _ = try await client.deletePage(vaultId: "v", slug: "s", confirmed: true, expectedVersion: "v2")
        XCTAssertEqual(calls, 3)
    }

    private func graph(_ count: Int) -> WikiGraphData {
        let nodes = (0..<count).map { WikiGraphNode(id: String($0), title: "T", tags: [], degree: 2) }
        let edges = (1..<max(1, count)).map { WikiGraphEdge(source: String($0 - 1), target: String($0)) }
        return .init(vaultId: "v", nodes: nodes, edges: edges)
    }
    func testEmptyAndDegenerateGraphs() throws {
        var empty = WikiGraphSimulation(graph: graph(0))
        empty.relax(steps: -2)
        XCTAssertEqual(empty.bounds(), .zero)
        let data: WikiGraphData = try decode(#"{"vaultId":"v","nodes":[{"id":"a","title":"A","degree":1,"tags":[]},{"id":"b","title":"B","degree":1,"missing":true,"tags":[]}],"edges":[{"source":"a","target":"b"},{"source":"b","target":"a"},{"source":"a","target":"b"},{"source":"a","target":"a"},{"source":"a","target":"z"}]}"#)
        let sim = WikiGraphSimulation(graph: data)
        XCTAssertEqual(sim.edges.count, 2)
        XCTAssertTrue(sim.edges.allSatisfy(\.bidirectional))
        XCTAssertTrue(sim.nodes[1].missing)
    }
    func testSimulationConvergesAndReheats() {
        var sim = WikiGraphSimulation(graph: graph(9))
        let original = sim.nodes
        sim.relax()
        XCTAssertNotEqual(sim.nodes, original)
        sim.relax(steps: 300)
        let settled = sim.nodes
        sim.step(dt: 0.02)
        XCTAssertEqual(sim.nodes, settled)
        XCTAssertTrue(settled.allSatisfy { $0.vx == 0 && $0.vy == 0 })
        XCTAssertGreaterThan(sim.bounds().width, 100)
        sim.reheat(); sim.step(dt: 0.02)
        XCTAssertNotEqual(sim.nodes, settled)
    }
    func testDragFollowsExactlyTwoHops() {
        var sim = WikiGraphSimulation(graph: graph(4))
        let before = sim.nodes
        sim.beginDrag(nodeId: "0")
        sim.moveDrag(nodeId: "0", x: 100, y: -10)
        XCTAssertEqual(sim.nodes[1].x - before[1].x, 28, accuracy: 0.001)
        XCTAssertEqual(sim.nodes[2].x - before[2].x, 8, accuracy: 0.001)
        XCTAssertEqual(sim.nodes[3], before[3])
        sim.relax()
        XCTAssertEqual(sim.nodes[0].x, 100)
        sim.endDrag(nodeId: "0"); sim.step(dt: 1 / 60)
        XCTAssertFalse(sim.nodes[0].pinned)
        XCTAssertNotEqual(sim.nodes[0].x, 100)
    }
    func testGridCoincidentNodesAndInvalidTimeRemainFinite() {
        var sim = WikiGraphSimulation(graph: graph(110))
        sim.beginDrag(nodeId: "0")
        let other = sim.nodes[4]
        sim.moveDrag(nodeId: "0", x: other.x, y: other.y)
        sim.moveDrag(nodeId: "0", x: .nan, y: .infinity)
        sim.moveDrag(nodeId: "0", x: .greatestFiniteMagnitude, y: 1)
        for dt in [Double.nan, .infinity, -1, 0, 1e9, 0.01] { sim.step(dt: dt) }
        XCTAssertEqual(sim.nodes[0].x, other.x)
        let rect = sim.bounds()
        XCTAssertTrue(sim.nodes.allSatisfy { $0.vx.isFinite && $0.vy.isFinite && rect.contains(CGPoint(x: $0.x, y: $0.y)) })
    }
}

extension V082FeaturesTests {
    private func target(_ id: String, via: String? = nil, online: Bool = true) -> ControlTarget {
        ControlTarget(hostId: id, viaHostId: via, viaHostName: via, name: "Host " + id, platform: "darwin", headless: false,
                      online: online, usable: online, transportLabel: "LAN", latencyMs: 12, grant: "full",
                      sessionCount: 0, runningCount: 0, pendingCount: 0)
    }
    private func digest(_ id: String, time: String = "1", running: Bool = false, parent: String? = nil) -> SessionDigest {
        SessionDigest(id: id, title: id, agentId: "a", modelId: "vendor/gemini-4-neon", effort: nil, permissionMode: .full,
                      projectId: "p", projectName: nil, createdAt: "0", updatedAt: time, entryCount: 0,
                      running: running, tone: .idle, line: "", toolCount: 0, pending: [], parentSessionId: parent)
    }
    func testDirectWinsAndOfflineDirectFallsBackToHub() {
        let hub = target("a", via: "hub")
        let data = [hub.id: [digest("peer", running: true)], "a": [digest("direct", running: true)]]
        let first = LiveTopologyEngine.build(targets: [hub, target("a")], sessionsByTarget: data)
        XCTAssertEqual(first.nodes.map(\.key), ["a:direct"])
        XCTAssertNil(first.devices.first?.viaHostId)
        let second = LiveTopologyEngine.build(targets: [target("a", online: false), hub], sessionsByTarget: data)
        XCTAssertEqual(second.nodes.map(\.key), ["a:peer"])
        XCTAssertEqual(second.devices.first?.viaHostId, "hub")
    }
    func testUrgencyAndRecencyWithDistinctHostKeys() {
        var waiting = digest("w", running: true), error = digest("e", time: "8")
        waiting.pendingCount = 2; waiting.questionCount = 3; error.failed = true
        let data = ["a": [digest("s", running: true)], "b": [digest("d", time: "9"), error, digest("s", running: true),
                                                              digest("r", time: "2", running: true), waiting]]
        let snap = LiveTopologyEngine.build(targets: [target("a"), target("b")], sessionsByTarget: data, scope: .recent)
        XCTAssertEqual(snap.devices.map(\.hostId), ["b", "a"])
        XCTAssertEqual(snap.nodes.map(\.key), ["b:w", "b:r", "b:s", "b:e", "b:d", "a:s"])
        XCTAssertEqual(snap.nodes.first?.waitingCount, 3)
        XCTAssertEqual(snap.waitingCount, 1)
        XCTAssertEqual(snap.runningCount, 3)
        XCTAssertEqual(snap.activeDeviceCount, 2)
        XCTAssertEqual(snap.devices[0].errorCount, 1)
        XCTAssertEqual(snap.devices[0].doneCount, 1)
        XCTAssertEqual(snap.liveTotalBeforeFilters, 4)
    }
    func testLiveAncestorsAndRemoteOwnership() {
        var child = digest("c", running: true)
        child.remoteOrigin = .init(hostId: "a", hostName: "Mac", sessionId: "p")
        child.activeCollab = .init(id: "i", scope: "device", action: "send_message", direction: "outbound",
                                   targetHostId: "a", targetSessionId: "p", startedAt: "0")
        let snap = LiveTopologyEngine.build(targets: [target("a"), target("b")], sessionsByTarget: [
            "a": [digest("p", parent: "root"), digest("root"), digest("other")], "b": [child]])
        XCTAssertEqual(snap.nodes.count, 3)
        XCTAssertEqual(snap.nodes.first?.parentKey, "a:p")
        XCTAssertEqual(snap.edges.map(\.kind), [.localDelegate, .crossDevice])
        XCTAssertEqual(snap.nodes.filter(\.contextParent).count, 2)
        XCTAssertTrue(snap.devices.last?.hasLocalHierarchy == true)
    }
    func testExplicitCrossHostAndCollabEdges() {
        var a = digest("a", running: true), b = digest("b", running: true, parent: "a")
        b.sourceHostId = "x"
        a.activeCollab = .init(id: "i", scope: "device", action: "start_session", direction: "outbound",
                               targetHostId: "y", targetSessionId: "c", role: "review", startedAt: "0")
        let snap = LiveTopologyEngine.build(targets: [target("x"), target("y")], sessionsByTarget: [
            "x": [a], "y": [b, digest("c", running: true)]])
        XCTAssertEqual(snap.edges.map(\.id), ["x:a->y:b", "x:a->y:c"])
        XCTAssertEqual(snap.edges.last?.label, "review")
        XCTAssertTrue(snap.edges.allSatisfy { $0.kind == .crossDevice })
    }
    func testFiltersDoNotChangeFallbackOrOfferDanglingEdges() throws {
        let agent: AgentInfo = try decode(#"{"id":"a","name":"Agent A","models":[],"installed":true,"defaultModel":"m"}"#)
        let data = ["a": [digest("root"), digest("c", running: true, parent: "root")]]
        let snap = LiveTopologyEngine.build(targets: [target("a")], sessionsByTarget: data, agentsByTarget: ["a": [agent]], agentFilter: "other")
        XCTAssertFalse(snap.fallbackToRecent)
        XCTAssertTrue(snap.nodes.isEmpty && snap.edges.isEmpty)
        XCTAssertEqual(snap.availableDevices.first?.count, 2)
        XCTAssertEqual(snap.availableAgents.first?.agentLabel, "Agent A")
        XCTAssertEqual(snap.liveTotalBeforeFilters, 1)
        let filtered = LiveTopologyEngine.build(targets: [target("a")], sessionsByTarget: data, deviceFilter: "z")
        XCTAssertTrue(filtered.devices.isEmpty)
    }
    func testRecentQuotaAndStableTieBreak() {
        let data = (0..<12).map { digest(String($0), time: String(format: "%02d", $0)) }
        let snap = LiveTopologyEngine.build(targets: [target("h")], sessionsByTarget: ["h": data])
        XCTAssertTrue(snap.fallbackToRecent)
        XCTAssertEqual(snap.nodes.count, 8)
        XCTAssertEqual(snap.nodes.first?.sessionId, "11")
        XCTAssertEqual(snap.nodes.last?.sessionId, "4")
        let tied = LiveTopologyEngine.build(targets: [target("h")], sessionsByTarget: ["h": [digest("z"), digest("a")]], scope: .recent)
        XCTAssertFalse(tied.fallbackToRecent)
        XCTAssertEqual(tied.nodes.map(\.sessionId), ["a", "z"])
    }
    func testHiddenScheduledAndArchivedSessions() {
        var scheduled = digest("timer"), bot = digest("bot", running: true), old = digest("old", running: true)
        scheduled.origin = "schedule"; bot.origin = "bot"; old.archived = true
        let data = ["h": [scheduled, bot, old, digest("worker", running: true, parent: "timer"), digest("idle")]]
        let snap = LiveTopologyEngine.build(targets: [target("h")], sessionsByTarget: data, includeScheduled: false)
        XCTAssertTrue(snap.fallbackToRecent)
        XCTAssertEqual(snap.nodes.map(\.key), ["h:idle"])
        let included = LiveTopologyEngine.build(targets: [target("h")], sessionsByTarget: data)
        XCTAssertEqual(included.nodes.count, 2)
        XCTAssertTrue(included.nodes.allSatisfy(\.isScheduled))
    }
    func testQuestionOnlyAndCycleStayBounded() {
        var child = digest("a", parent: "b")
        child.questionCount = 1
        let snap = LiveTopologyEngine.build(targets: [target("h")], sessionsByTarget: ["h": [child, digest("b", parent: "a")]])
        XCTAssertFalse(snap.fallbackToRecent)
        XCTAssertEqual(snap.nodes.count, 2)
        XCTAssertEqual(snap.nodes.first?.status, .waiting)
        XCTAssertEqual(snap.nodes.first?.modelLabel, "Gemini Neon")
    }
    @MainActor func testEmptyModelSnapshot() async {
        let snap = AppModel(savedHosts: []).liveTopologySnapshot()
        XCTAssertTrue(snap.fallbackToRecent)
        XCTAssertTrue(snap.devices.isEmpty && snap.nodes.isEmpty && snap.edges.isEmpty)
    }
}

extension V082FeaturesTests {
    private var statusJSON: String {
        #"{"projectId":"p","projectName":"Project","isGit":true,"branch":"feature","head":null,"changedFiles":[{"path":"b","oldPath":"a","code":"R","staged":true,"unstaged":false,"untracked":false},{"path":"u","code":"??","staged":false,"unstaged":true,"untracked":true}],"totalChangedCount":240,"truncated":true}"#
    }
    func testGitStatusRenameUntrackedAndTruncation() throws {
        let status: GitStatusResp = try decode(statusJSON)
        XCTAssertNil(status.head)
        XCTAssertTrue(status.truncated)
        XCTAssertEqual(status.totalChangedCount, 240)
        XCTAssertEqual(status.changedFiles.first?.oldPath, "a")
        XCTAssertTrue(status.changedFiles[1].untracked)
        XCTAssertNil(status.changedFiles[1].oldPath)
    }
    func testCommitHashAliases() throws {
        for key in ["sha", "hash", "commitHash"] {
            let result: GitCommitResp = try decode(#"{"ok":true,"\#(key)":"abc","branch":null}"#)
            XCTAssertEqual(result.commitHash, "abc")
            XCTAssertEqual(result.hash, result.sha)
            XCTAssertEqual(result.summary, "")
        }
        let result: GitCommitResp = try decode(#"{"ok":true,"sha":null,"summary":"first"}"#)
        XCTAssertNil(result.hash)
        XCTAssertEqual(result.summary, "first")
    }
    @MainActor func testWorktreeLifecycleParameters() async throws {
        let client = GitWorktreeClient(rpc: TargetRPC(hostId: "h") { method, args, _ in
            XCTAssertEqual(args["expectedHostId"], "h")
            XCTAssertEqual(args["projectId"], "p")
            switch method {
            case "projects.worktrees":
                XCTAssertEqual(args.count, 2)
                return ["projectId": "p", "isGit": true, "worktrees": .array([["path": "/main", "branch": .null,
                    "isMain": true, "isManaged": false, "dirty": true]])]
            case "projects.createWorktree":
                XCTAssertNil(args["branch"]); XCTAssertEqual(args["sessionTitle"], "Session")
                return ["projectId": "p", "branch": "auto", "worktreePath": "/w", "baseBranch": "main"]
            case "projects.removeWorktree":
                XCTAssertEqual(args["confirmed"], true); XCTAssertEqual(args["confirmDeliverablesLoss"], false)
                XCTAssertEqual(args["deleteBranch"], true); XCTAssertEqual(args["force"], false)
                XCTAssertEqual(args["worktreePath"], "/w")
                return ["ok": true, "removedPath": "/w", "deletedBranch": "auto"]
            default: throw CocoaError(.coderInvalidValue)
            }
        })
        let list = try await client.listWorktrees(projectId: "p")
        XCTAssertNil(list.worktrees.first?.branch)
        XCTAssertTrue(list.worktrees[0].dirty)
        let created = try await client.createWorktree(projectId: "p", baseBranch: "main", sessionTitle: "Session")
        let removed = try await client.removeWorktree(projectId: "p", worktreePath: created.worktreePath, deleteBranch: true, confirmed: true)
        XCTAssertEqual(removed.deletedBranch, created.branch)
    }
    @MainActor func testGitIndexAndDiffAreScoped() async throws {
        let client = GitWorktreeClient(rpc: TargetRPC(hostId: "h") { method, args, _ in
            XCTAssertEqual(args["worktreePath"], "/tree")
            switch method {
            case "projects.gitStatus": return try self.decode(self.statusJSON)
            case "projects.gitDiff":
                XCTAssertEqual(args["staged"], true); XCTAssertEqual(args["relPath"], "b")
                return ["projectId": "p", "diff": "patch", "relPath": "b", "staged": true, "truncated": false]
            case "projects.gitStage": XCTAssertEqual(args["paths"], .array(["a b"])); XCTAssertEqual(args["all"], false)
            case "projects.gitUnstage": XCTAssertEqual(args["paths"], .array([])); XCTAssertEqual(args["all"], true)
            default: throw CocoaError(.coderInvalidValue)
            }
            return ["ok": true]
        })
        _ = try await client.gitStatus(projectId: "p", worktreePath: "/tree")
        let diff = try await client.gitDiff(projectId: "p", worktreePath: "/tree", relPath: "b", staged: true)
        XCTAssertEqual(diff.diff, "patch")
        _ = try await client.gitStage(projectId: "p", worktreePath: "/tree", paths: ["a b"])
        _ = try await client.gitUnstage(projectId: "p", worktreePath: "/tree", all: true)
    }
    @MainActor func testApprovedGitWritesKeepExpectedRefAndTimeout() async throws {
        let client = GitWorktreeClient(rpc: TargetRPC(hostId: "h") { method, args, timeout in
            XCTAssertEqual(args["confirmed"], true); XCTAssertEqual(args["expectedBranch"], "dev")
            XCTAssertEqual(args["worktreePath"], "/w")
            switch method {
            case "projects.gitCommit":
                XCTAssertEqual(args["message"], "first"); XCTAssertEqual(args["expectedHead"], .null)
                return ["ok": true, "sha": "abc", "summary": "first"]
            case "projects.gitPush":
                XCTAssertEqual(timeout, 180); XCTAssertEqual(args["setUpstream"], false); XCTAssertEqual(args["expectedHead"], "abc")
                return ["ok": true, "remote": "origin", "branch": "dev", "compareUrl": .null]
            case "projects.gitCreatePr":
                XCTAssertEqual(timeout, 180); XCTAssertEqual(args["draft"], true); XCTAssertEqual(args["baseBranch"], "main")
                XCTAssertEqual(args["expectedHead"], "abc"); XCTAssertEqual(args["body"], "body")
                return ["ok": false, "usedGh": false, "url": .null, "fallbackUrl": "compare", "message": "manual"]
            default: throw CocoaError(.coderInvalidValue)
            }
        })
        let commit = try await client.gitCommit(projectId: "p", worktreePath: "/w", message: "first", expectedBranch: "dev", expectedHead: nil, confirmed: true)
        let push = try await client.gitPush(projectId: "p", worktreePath: "/w", setUpstream: false, expectedBranch: "dev", expectedHead: commit.sha, confirmed: true)
        let pr = try await client.gitCreatePr(projectId: "p", worktreePath: "/w", title: "title", body: "body", baseBranch: "main",
                                             draft: true, expectedBranch: push.branch, expectedHead: commit.sha, confirmed: true)
        XCTAssertFalse(pr.usedGh)
        XCTAssertEqual(pr.fallbackUrl, "compare")
    }
    @MainActor func testUnconfirmedGitRequestsNeverReachBridge() async throws {
        let client = GitWorktreeClient(rpc: TargetRPC(hostId: "h") { _, _, _ in XCTFail("Unexpected write"); return .null })
        let operations: [() async throws -> Void] = [
            { _ = try await client.gitCommit(projectId: "p", message: "m", expectedBranch: nil, expectedHead: nil, confirmed: false) },
            { _ = try await client.gitPush(projectId: "p", expectedBranch: nil, expectedHead: nil, confirmed: false) },
            { _ = try await client.gitCreatePr(projectId: "p", title: "PR", expectedBranch: nil, expectedHead: nil, confirmed: false) },
            { _ = try await client.removeWorktree(projectId: "p", worktreePath: "/w", force: true, confirmed: false) }
        ]
        for run in operations {
            do { try await run(); XCTFail() } catch { XCTAssertEqual(error.remoteCode, "CONFIRM_REQUIRED") }
        }
    }
    @MainActor func testSessionCreationWorktreeOptionsAndHostBinding() async throws {
        let service = SessionService(rpc: TargetRPC(hostId: "h") { method, args, _ in
            XCTAssertEqual(method, "acp.createSession")
            XCTAssertEqual(args["expectedHostId"], "h")
            if args["projectId"] == "p" {
                XCTAssertEqual(args["useWorktree"], true); XCTAssertEqual(args["worktreeBranch"], "dev")
            } else {
                XCTAssertNil(args["useWorktree"]); XCTAssertNil(args["worktreeBranch"])
            }
            return ["session": .from(try CoreFixture.detail("hello"))]
        })
        _ = try await service.createSession()
        let session = try await service.createSession(params: ["projectId": "p", "expectedHostId": "wrong"], useWorktree: true, worktreeBranch: "dev")
        XCTAssertEqual(session.id, "s")
    }
    @MainActor func testWorktreeMetadataSurvivesDetailProjectionAndLegacyDigests() async throws {
        var detail = try CoreFixture.detail("hello")
        XCTAssertNil(detail.worktreePath)
        let old = try JSONValue.from(digest("legacy")).decode(SessionDigest.self)
        XCTAssertNil(old.worktreeRemoved)
        detail.worktreeBranch = "dev"; detail.worktreePath = "/w"; detail.worktreeRemoved = true
        let restored = try JSONValue.from(detail).decode(SessionDetail.self)
        let summary = try CoreFixture.runtime().makeDigest(from: restored, running: false)
        XCTAssertEqual(summary.worktreePath, "/w")
        XCTAssertEqual(summary.worktreeBranch, "dev")
        XCTAssertEqual(try JSONValue.from(summary).decode(SessionDigest.self).worktreeRemoved, true)
    }
}

extension V082FeaturesTests {
    func testLargePreviewIsTypedAndDoesNotRetainNativePath() throws {
        let error = try previewFailure()
        let info = try XCTUnwrap(error.tooLargeInfo)
        XCTAssertEqual(info.size, 9_000_000)
        XCTAssertEqual(info.name, "report.zip")
        XCTAssertEqual(info.ext, ".zip")
        XCTAssertEqual(info.kind, "archive")
        XCTAssertEqual(info.mime, "application/zip")
        XCTAssertEqual(info.relPath, "report.zip")
        XCTAssertNil(error.detail?["file"]?["realPath"])
        XCTAssertFalse(String(reflecting: error).contains(info.name))
    }
    func testNoDownloadForUploadErrorsOrSpoofedTargets() throws {
        let error = try previewFailure()
        XCTAssertNil(RPCError(code: "offline", message: "x", detail: error.detail).tooLargeInfo)
        XCTAssertNil(RPCError(code: "too_large", message: "upload limit").tooLargeInfo)
        var file = try XCTUnwrap(error.detail?["file"]?.object)
        func info(_ target: String) -> FilePreviewTooLargeInfo? {
            RPCError(code: "too_large", message: "x", detail: ["file": .object(file), "downloadTarget": .string(target)]).tooLargeInfo
        }
        XCTAssertNil(info("session-files/b/report.zip"))
        file["id"] = nil
        XCTAssertNil(info("session-files/a/../report.zip"))
        XCTAssertNil(info("/private/report.zip"))
        file["size"] = 8388608
        XCTAssertNil(info("session-files/s/report.zip"))
    }
    func testFileScopeOmitsNilAndPreservesProject() {
        var args: [String: JSONValue] = ["target": "test"]
        args.setFileScope(sessionId: nil, worktreePath: nil, projectId: nil)
        XCTAssertEqual(args, ["target": "test"])
        args.setFileScope(sessionId: "s", worktreePath: "/w", projectId: "p")
        XCTAssertEqual(args, ["target": "test", "sessionId": "s", "worktreePath": "/w", "projectId": "p"])
    }
    @MainActor func testScopedPreviewsCannotReuseAnotherWorktree() async throws {
        let repo = FileRepository()
        var key = FileRequest(hostId: "h", viaHostId: nil, target: "workspace/x", original: false)
        var keys = [key]
        key.sessionId = "s"; keys.append(key)
        key.worktreePath = "/w"; keys.append(key)
        key.projectId = "p"; keys.append(key)
        for (i, k) in keys.enumerated() {
            let data = try await repo.read(k, force: false) { CoreFixture.payload(String(i)) }
            XCTAssertEqual(data.text, String(i))
        }
        let cached = try await repo.read(keys[0], force: false) { XCTFail(); return CoreFixture.payload("wrong") }
        XCTAssertEqual(cached.text, "0")
    }
    @MainActor func testScopedOpenExportAndLargeResumedDownload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TransferReceiptStore(directory: directory)
        let info = try XCTUnwrap(previewFailure().tooLargeInfo)
        let prefix = Data(repeating: 42, count: info.size - 3)
        let tail = Data("abc".utf8)
        let digest = SHA256.hash(data: prefix + tail).map { String(format: "%02x", $0) }.joined()
        let client = TransferClient(hostId: "h") { method, args in
            XCTAssertEqual(args["expectedHostId"], "h")
            if method == "transfers.openExport" {
                XCTAssertEqual(args, ["expectedHostId": "h", "target": .string(info.downloadTarget), "sessionId": "s",
                                      "worktreePath": "/w", "projectId": "p"])
                return ["id": "f", "name": .string(info.name), "size": .from(info.size), "sha256": .string(digest)]
            }
            XCTAssertEqual(method, "transfers.read")
            XCTAssertEqual(args, ["expectedHostId": "h", "id": "f", "offset": .from(prefix.count)])
            return ["offset": .from(info.size), "data": .string(tail.base64EncodedString()), "eof": true]
        }
        let file = try await client.original(info.downloadTarget, sessionId: "s", worktreePath: "/w", projectId: "p")
        let partial = store.partialURL(hostId: "h", file: file)
        try FileManager.default.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        try prefix.write(to: partial)
        var progress = [Double]()
        let url = try await client.download(file, receiptStore: store) { progress.append($0) }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, info.name)
        XCTAssertEqual(try Data(contentsOf: url), prefix + tail)
        XCTAssertEqual(progress.last, 1)
        XCTAssertTrue(store.isVerified(hostId: "h", file: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }
}

extension V082FeaturesTests {
    func testDeviceAliasesResolveParentsWithoutReplacingPhysicalIDs() {
        var child = digest("c", running: true)
        child.remoteOrigin = .init(hostId: "device-a", hostName: "Mac", sessionId: "p")
        var parent = digest("p")
        parent.targetHostId = "device-b"; parent.targetSessionId = "c"
        let snapshot = LiveTopologyEngine.build(targets: [target("a"), target("b")],
            sessionsByTarget: ["a": [parent], "b": [child]], hostAliases: ["device-a": "a", "device-b": "b", "b": "a"])
        XCTAssertEqual(snapshot.edges.map(\.id), ["a:p->b:c"])
        XCTAssertEqual(snapshot.nodes.first?.parentKey, "a:p")
        XCTAssertEqual(snapshot.nodes.first?.session.remoteOrigin?.hostId, "device-a")
    }

    func testStructuredErrorDetailsStayOutOfDiagnostics() throws {
        let body = #"{"type":"error","id":1,"error":{"code":"conflict","message":"changed","detail":{"revision":3,"paths":["changed.md"]}}}"#
        guard case .reply(1, .failure(let error)) = try IncomingMessage.decode(Data(body.utf8), projections: [1: .raw], typedEvents: false) else {
            return XCTFail("Expected error")
        }
        let failure = try XCTUnwrap(error as? RPCError)
        XCTAssertEqual(failure.detail?["revision"], 3)
        XCTAssertEqual(failure.detail?["paths"]?.array, ["changed.md"])
        XCTAssertFalse(String(reflecting: failure).contains("changed.md"))
    }
}
