import SwiftUI
import XCTest
@testable import hsocial

final class ConversationScrollTests: XCTestCase {
    private struct DummyItem: Identifiable, Equatable {
        let id: String
    }

    func testWindowPinsStartAnchorAndNeverEvictsTopDuringStreaming() {
        var window = ConversationWindowState(pageSize: 60)
        var items = (1...100).map { DummyItem(id: "m-\($0)") }

        window.lockInitialAnchorIfNeeded(for: items)
        let initial = window.slice(for: items)
        XCTAssertEqual(initial.displayed.count, 60)
        XCTAssertEqual(initial.displayed.first?.id, "m-41")
        XCTAssertEqual(initial.displayed.last?.id, "m-100")
        XCTAssertEqual(initial.hiddenCount, 40)

        // 模拟流式阶段持续新增 50 条消息：顶部 m-41 绝不可被淘汰，窗口只向尾部自然增长
        for n in 101...150 {
            items.append(DummyItem(id: "m-\(n)"))
            let next = window.slice(for: items)
            XCTAssertEqual(next.displayed.first?.id, "m-41")
            XCTAssertEqual(next.displayed.last?.id, "m-\(n)")
            XCTAssertEqual(next.hiddenCount, 40)
        }
    }

    func testWindowExpandEarlierPreservesPreviousTopAnchor() {
        var window = ConversationWindowState(pageSize: 60)
        let items = (1...150).map { DummyItem(id: "m-\($0)") }
        window.lockInitialAnchorIfNeeded(for: items)
        XCTAssertEqual(window.slice(for: items).displayed.first?.id, "m-91")

        let preserved = window.expandEarlier(in: items, step: 60)
        XCTAssertEqual(preserved, "m-91")
        let expanded = window.slice(for: items)
        XCTAssertEqual(expanded.displayed.first?.id, "m-31")
        XCTAssertEqual(expanded.hiddenCount, 30)

        let preserved2 = window.expandEarlier(in: items, step: 60)
        XCTAssertEqual(preserved2, "m-31")
        let all = window.slice(for: items)
        XCTAssertEqual(all.displayed.first?.id, "m-1")
        XCTAssertEqual(all.hiddenCount, 0)
    }

    func testScrollStateNeverPullsBackWhileDraggingOrReadingHistory() {
        var state = ConversationScrollState()

        // T0: 首次有内容时无动画跳底一次
        XCTAssertEqual(
            state.onContentUpdated(signature: "s1", hasContent: true, now: 1.0),
            .jumpBottomImmediate
        )
        XCTAssertEqual(state.mode, .following)

        // T1: 流式 30ms 内连续更新应被节流合并，不抢动画
        XCTAssertEqual(
            state.onContentUpdated(signature: "s2", hasContent: true, now: 1.03),
            .none
        )
        // 超过合并间隔后允许一次合并贴底
        XCTAssertEqual(
            state.onContentUpdated(signature: "s3", hasContent: true, now: 1.12),
            .followBottomCoalesced
        )

        // T2: 用户开始拖动 → 禁止一切程序滚动
        state.userBeganDragging()
        XCTAssertEqual(state.mode, .userDragging)
        XCTAssertEqual(state.onContentUpdated(signature: "s4", hasContent: true, now: 2.0), .none)

        // T3: 惯性减速期间 → 仍禁止一切程序滚动
        state.userBeganDecelerating()
        XCTAssertEqual(state.mode, .userDecelerating)
        XCTAssertEqual(state.onContentUpdated(signature: "s5", hasContent: true, now: 2.5), .none)

        // T4: 静止于距底部 240pt → 进入阅读历史态，持续 100 次流式更新 0 次自动拉回
        state.scrollBecameIdle(distanceFromBottom: 240)
        XCTAssertEqual(state.mode, .readingHistory)
        XCTAssertTrue(state.showsJumpToBottomButton)

        for i in 1...100 {
            let cmd = state.onContentUpdated(signature: "stream-\(i)", hasContent: true, now: 3.0 + Double(i) * 0.2)
            XCTAssertEqual(cmd, .none, "Reading history must never trigger programmatic scroll")
        }

        // T5: 阅读历史时键盘弹出/视口缩小，也不得强行滚到底部
        XCTAssertEqual(state.onViewportShrank(now: 30.0), .none)

        // T6: 用户滑回底部（<= 32pt）停止后自动恢复跟随
        state.userBeganDragging()
        state.scrollBecameIdle(distanceFromBottom: 12)
        XCTAssertEqual(state.mode, .following)
        XCTAssertFalse(state.showsJumpToBottomButton)
        XCTAssertEqual(state.onViewportShrank(now: 31.0), .followBottomCoalesced)
    }

    func testLayoutChangesAloneCannotResumeFollowingWhileReadingImages() {
        var state = ConversationScrollState()
        _ = state.onContentUpdated(signature: "images", hasContent: true, now: 0)
        state.userBeganDragging()
        state.userBeganDecelerating()
        state.scrollBecameIdle(distanceFromBottom: 240)
        // 一组图片或步骤重新排版，短暂贴底，随后又撑开。
        state.updateDistanceFromBottom(0, isInteracting: false)
        state.scrollBecameIdle(distanceFromBottom: 0)
        XCTAssertEqual(state.onContentUpdated(signature: "reflow", hasContent: true, now: 1), .none)
        state.updateDistanceFromBottom(480, isInteracting: false)
        XCTAssertEqual(state.mode, .readingHistory)
    }

    func testContentGrowthDoesNotDetachReaderAtBottom() {
        var state = ConversationScrollState()
        _ = state.onContentUpdated(signature: "text", hasContent: true, now: 0)
        state.updateDistanceFromBottom(640, isInteracting: false)
        XCTAssertEqual(state.onContentUpdated(signature: "images", hasContent: true, now: 1), .followBottomCoalesced)
    }

    func testSessionFoldsOnlyIntermediateNotesBeforeLaterWorkInTheSameTurn() throws {
        let entries = try JSONDecoder().decode([SessionEntry].self, from: Data(#"""
        [
          {"id":"u1","kind":"user","at":"1","text":"生成图"},
          {"id":"note","kind":"assistant","at":"2","text":"开始生成"},
          {"id":"t1","kind":"tool","at":"3","status":"done"},
          {"id":"a1","kind":"assistant","at":"4","text":"完成"},
          {"id":"u2","kind":"user","at":"5","text":"继续"},
          {"id":"t2","kind":"thought","at":"6"},
          {"id":"a2","kind":"assistant","at":"7","text":"第二张"}
        ]
        """#.utf8))
        let blocks = ThreadBlock.group(entries)
        XCTAssertEqual(blocks.map(\.id), ["u1", "work-note", "a1", "u2", "work-t2", "a2"])
        guard case .work(_, let steps) = blocks[1] else { return XCTFail("中间进度应保留在步骤内") }
        XCTAssertEqual(steps.map(\.id), ["note", "t1"])
    }

    func testDragAndExplicitJumpSupersedeDelayedAnchorRestoration() {
        var state = ConversationScrollState()
        _ = state.beginRestoringAnchor("m1")
        state.scrollBecameIdle(distanceFromBottom: 0)
        XCTAssertEqual(state.mode, .restoringAnchor)
        state.userBeganDragging()
        XCTAssertEqual(state.beginRestoringAnchor("m2"), .none)
        state.finishRestoringAnchor()
        XCTAssertEqual(state.mode, .userDragging)
        state.userBeganDecelerating()
        XCTAssertEqual(state.beginRestoringAnchor("m3"), .none)
        state.scrollBecameIdle(distanceFromBottom: 240)
        _ = state.beginRestoringAnchor("m4")
        _ = state.requestExplicitJumpToBottom(now: 5)
        state.finishRestoringAnchor()
        XCTAssertEqual(state.mode, .following)
    }

    func testScrollStateRestoreAnchorTransitionsBackToReadingHistory() {
        var state = ConversationScrollState()
        _ = state.onContentUpdated(signature: "init", hasContent: true, now: 1.0)

        let cmd = state.beginRestoringAnchor("m-91")
        XCTAssertEqual(cmd, .restoreTopAnchor("m-91"))
        XCTAssertEqual(state.mode, .restoringAnchor)
        XCTAssertEqual(state.onContentUpdated(signature: "expand", hasContent: true, now: 2.0), .none)

        state.finishRestoringAnchor()
        XCTAssertEqual(state.mode, .readingHistory)
    }

    func testScrollStateExplicitJumpToBottomResumesFollowing() {
        var state = ConversationScrollState()
        _ = state.onContentUpdated(signature: "init", hasContent: true, now: 1.0)
        state.userBeganDragging()
        state.scrollBecameIdle(distanceFromBottom: 300)
        XCTAssertEqual(state.mode, .readingHistory)

        XCTAssertEqual(state.requestExplicitJumpToBottom(now: 5.0), .scrollBottomAnimated)
        XCTAssertEqual(state.mode, .following)
    }

    func testStructuredArtifactsMergeAndDeduplicateWithTextFallback() {
        let structured = [
            SessionArtifact(
                id: "art_1",
                title: "季度复盘",
                kind: "pdf",
                relPath: "exports/report.pdf",
                projectId: "prj_1",
                createdAt: 1000,
                updatedAt: 2000
            )
        ]
        let links = ArtifactLinkExtractor.resolveLinks(
            structured: structured,
            fallbackText: "已输出 `exports/report.pdf` 和 `exports/summary.csv`。",
            projectId: "prj_1",
            sessionId: "s1",
            fullAccess: false
        )
        XCTAssertEqual(links.count, 2)
        XCTAssertEqual(links[0].name, "季度复盘")
        XCTAssertEqual(links[0].target, "project-exports/prj_1/report.pdf")
        XCTAssertEqual(links[1].name, "summary.csv")
        XCTAssertEqual(links[1].target, "exports/summary.csv")
    }

    func testTurnWindowKeepsCompleteHistoryAndPendingContext() throws {
        var entries: [SessionEntry] = []
        for i in 1...12 {
            let raw = """
            [
              {"id":"u\(i)","kind":"user","at":"1","text":"请求"},
              {"id":"t\(i)","kind":"thought","at":"2"},
              {"id":"a\(i)","kind":"assistant","at":"3","text":"完成"}
            ]
            """
            entries += try JSONDecoder().decode([SessionEntry].self, from: Data(raw.utf8))
        }
        let turns = SessionTurn.build(from: entries, artifacts: [])
        var window = ConversationWindowState(pageSize: SessionTurn.pageSize)
        let first = window.slice(for: turns)
        XCTAssertEqual(first.hiddenCount, 4)
        XCTAssertEqual(first.displayed.first?.blocks.map(\.id), ["u5", "work-t5", "a5"])
        window.pin(try XCTUnwrap(first.suggestedAnchorId))
        XCTAssertEqual(window.expandEarlier(in: turns), "u5")
        XCTAssertEqual(window.slice(for: turns).displayed.count, 12)

        entries.insert(try JSONDecoder().decode(SessionEntry.self, from: Data(
            #"{"id":"p","kind":"permission","at":"2","status":"pending"}"#.utf8)), at: 5)
        let pending = SessionTurn.build(from: entries, artifacts: [])
        window.reset()
        let visible = window.slice(for: pending, keepingVisible: pending.first(where: \.hasPending)?.id)
        XCTAssertEqual(visible.displayed.first?.id, "u2")
        XCTAssertTrue(visible.displayed.first?.hasPending == true)
    }

    func testFilesBelongToPublishingTurnsAndSearchNeverReassignsThem() throws {
        let entries = try JSONDecoder().decode([SessionEntry].self, from: Data(#"""
        [
          {"id":"u1","kind":"user","at":"1970-01-01T00:00:01.000Z","text":"初稿"},
          {"id":"a1","kind":"assistant","at":"2","text":"`exports/one.png` `exports/doc.pdf`"},
          {"id":"u2","kind":"user","at":"1970-01-01T00:00:05Z","text":"无关问题"},
          {"id":"u3","kind":"user","at":"1970-01-01T00:00:10.000Z","text":"更新"},
          {"id":"a3","kind":"assistant","at":"11","text":"[新版](exports/one.png)"}
        ]
        """#.utf8))
        let file = SessionArtifact(id: "image", title: "图", kind: "image", relPath: "exports/one.png",
                                   projectId: "prj_1", createdAt: 2000, updatedAt: 11000)
        let turns = SessionTurn.build(from: entries, artifacts: [file])
        XCTAssertEqual(turns.map(\.artifacts), [[file], [], [file]])
        let context = SessionFileContext(hostId: "h", viaHostId: "v", projectId: "prj_1", sessionId: "s", fullAccess: true)
        let links = context.links(for: turns[0], streaming: false)
        XCTAssertEqual(links.map(\.target), ["project-exports/prj_1/one.png", "project-exports/prj_1/doc.pdf"])
        XCTAssertEqual(links.map(\.canPreviewInline), [true, false])
        XCTAssertEqual(context.links(for: turns[2], streaming: false).count, 1)
        let matches = SessionTurn.build(from: entries, artifacts: [file], search: "无关")
        XCTAssertEqual(matches.map(\.id), ["u2"])
        XCTAssertEqual(matches.first?.artifacts, [])
    }

    func testReplyUsesEntryStreamingStatusWithLegacyFallback() throws {
        let entries = try JSONDecoder().decode([SessionEntry].self, from: Data(#"""
        [
          {"id":"u1","kind":"user","auto":"background","at":"1","text":"internal"},
          {"id":"a1","kind":"assistant","streaming":false,"at":"2","text":"`exports/a.png`"},
          {"id":"u2","kind":"user","at":"3","text":"继续"},
          {"id":"a2","kind":"assistant","streaming":true,"at":"4","text":"`exports/b.png`"},
          {"id":"u3","kind":"user","at":"5","text":"旧版"},
          {"id":"a3","kind":"assistant","at":"6","text":"`exports/c.png`"}
        ]
        """#.utf8))
        XCTAssertEqual(entries.first?.auto, "background")
        let turns = SessionTurn.build(from: entries, artifacts: [])
        let context = SessionFileContext(hostId: "h", viaHostId: nil, projectId: nil, sessionId: "s", fullAccess: false)
        XCTAssertEqual(context.links(for: turns[0], streaming: true).map(\.name), ["a.png"])
        XCTAssertTrue(context.links(for: turns[1], streaming: true).isEmpty)
        XCTAssertEqual(context.links(for: turns[1], streaming: false).map(\.name), ["b.png"])
        XCTAssertTrue(context.links(for: turns[2], streaming: true).isEmpty)
        XCTAssertEqual(context.links(for: turns[2], streaming: false).map(\.name), ["c.png"])
    }

    func testPreviewSourcesExcludeExamplesExternalLinksAndArbitraryFiles() {
        let text = """
        `exports/valid.jpg` `private.png` ![external](https://example.invalid/exports/external.jpg)
        ```swift
        `exports/example.png`
        ```
        `exports/ok.png`
        ```
        exports/unfinished.jpg
        """
        let links = ArtifactLinkExtractor.resolveLinks(structured: nil, fallbackText: text, projectId: "prj_1",
                                                       fullAccess: true, resolveTextTargets: true)
        XCTAssertEqual(links.map(\.name), ["valid.jpg", "private.png", "ok.png"])
        XCTAssertEqual(links.map(\.canPreviewInline), [true, false, true])
        let id = "ft_00000000-1234-4567-8123-123456789012"
        XCTAssertEqual(RemoteFileMeta.attachmentId(for: "attachment/\(id)"), id)
        XCTAssertNil(RemoteFileMeta.attachmentId(for: "attachment/\(id)/other.png"))
        XCTAssertNil(RemoteFileMeta.attachmentId(for: "attachment/ft_.."))
        XCTAssertTrue(ResolvedArtifactLink(id: id, target: "attachment/\(id)", name: "图片.PNG", kind: nil).canPreviewInline)
    }

    @MainActor func testRepublishedImageReplacesPreviewCacheForSameTarget() async throws {
        let repo = FileRepository()
        let key = FileRequest(hostId: "host", viaHostId: nil, target: "exports/p.png", original: false)
        _ = try await repo.read(key, force: false, revision: 1) { CoreFixture.payload("old") }
        let changed = try await repo.read(key, force: false, revision: 2) { CoreFixture.payload("new") }
        XCTAssertEqual(changed.text, "new")
        let opened = try await repo.read(key, force: false) { CoreFixture.payload("unexpected") }
        XCTAssertEqual(opened.text, "new")
    }

    @MainActor func testImageFramesDoNotMoveTheViewportWhileScrolling() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let images = [CGSize(width: 24, height: 96), CGSize(width: 96, height: 24)].map { size in
            UIGraphicsImageRenderer(size: size).image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
        }
        func timeline(_ step: Int, signature: String = "stable") -> some View {
            ConversationScrollContainer(conversationKey: "test", hasContent: true, contentSignature: signature,
                                        scrollToBottomToken: 0, restoreTopAnchorRequest: nil, horizontalPadding: 18,
                                        bottomPadding: 12, onTapBackground: {}, onRefresh: nil) {
                ForEach(0..<48, id: \.self) { i in
                    let visible = (step..<(step + 6)).contains(i)
                    SessionImageFrame(image: visible ? images[i % 2] : nil, name: "\(i).png", failed: i < step)
                }
            }
        }
        let host = UIHostingController(rootView: timeline(-6))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        func firstScroll(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            for child in view.subviews {
                if let scroll = firstScroll(in: child) { return scroll }
            }
            return nil
        }
        let scroll = try XCTUnwrap(firstScroll(in: host.view))
        let height = scroll.contentSize.height
        XCTAssertGreaterThan(height, 48 * 100)
        let distance = height - scroll.bounds.height
        let bottom = distance + scroll.adjustedContentInset.bottom
        XCTAssertEqual(scroll.contentOffset.y, bottom, accuracy: 1, "首次滚动应抵达包含尾部留白的真实底部")
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        host.rootView = timeline(-6, signature: "updated")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(scroll.contentOffset.y, bottom, accuracy: 1, "内容等高更新不能把用户向上拉回")
        for step in 0..<48 {
            let offset = distance * CGFloat(step + 1) / 49
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            host.rootView = timeline(step, signature: "updated")
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(18))
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1, "step \(step)")
            XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1, "step \(step)")
        }
    }

    func testBotChatRowModelFiltersToolsAndSanitizesOnce() {
        let entries: [SessionEntry] = [
            SessionEntry(id: "u1", kind: .user, at: "1", text: "你好", toolCallId: nil, title: nil, command: nil, status: nil, output: nil, durationMs: nil, datasetIds: nil),
            SessionEntry(id: "t1", kind: .tool, at: "2", text: nil, toolCallId: "c1", title: "search", command: "ls", status: "done", output: nil, durationMs: 12, datasetIds: nil),
            SessionEntry(id: "a1", kind: .assistant, at: "3", text: "已经处理完成", toolCallId: nil, title: nil, command: nil, status: nil, output: nil, durationMs: nil, datasetIds: nil),
        ]
        let rows = BotChatRowModel.build(from: entries, isMainRunning: false)
        XCTAssertEqual(rows.map(\.id), ["u1", "a1"])
        XCTAssertEqual(rows[1].displayText, "已经处理完成")
    }

    func testSubagentSessionTreeNestsChildrenAndHandlesOrphansAndCycles() {
        func makeSession(_ id: String, parent: String? = nil, role: String? = nil, running: Bool = false, waiting: Bool = false, at: String) -> SessionDigest {
            SessionDigest(
                id: id,
                title: id,
                agentId: "codex",
                modelId: "gpt",
                createdAt: at,
                updatedAt: at,
                running: running,
                tone: waiting ? .waiting : running ? .running : .idle,
                line: "",
                pending: waiting ? [PendingPermission(id: "p-\(id)", command: "ls", at: at, destructive: nil)] : [],
                parentSessionId: parent,
                delegateRole: role
            )
        }

        let sessions = [
            makeSession("root-1", at: "10"),
            makeSession("child-1", parent: "root-1", role: "Core Engineer", running: true, at: "9"),
            makeSession("grandchild-1", parent: "child-1", role: "Tester", waiting: true, at: "8"),
            makeSession("orphan", parent: "missing-parent", role: "Researcher", at: "7"),
            makeSession("cyc-a", parent: "cyc-b", at: "6"),
            makeSession("cyc-b", parent: "cyc-a", at: "5"),
        ]

        let tree = ConversationFolder.buildSessionTree(sessions)
        // root-1 + orphan + cyc-a（环被安全提升且不丢节点）
        XCTAssertEqual(tree.map(\.id), ["root-1", "orphan", "cyc-a"])
        XCTAssertEqual(tree[0].descendantCount, 2)
        XCTAssertTrue(tree[0].anyDescendantRunning)
        XCTAssertTrue(tree[0].anyDescendantNeedsYou)
        XCTAssertEqual(tree[0].children.map(\.id), ["child-1"])
        XCTAssertEqual(tree[0].children[0].children.map(\.id), ["grandchild-1"])
        XCTAssertEqual(tree[1].session.delegateRole, "Researcher")
        XCTAssertEqual(tree[2].children.map(\.id), ["cyc-b"])
    }

    func testSubagentAndWatchFieldsDecodeWithBackwardsCompatibility() throws {
        let withSubagent = Data("""
        {
          "id": "s_child",
          "title": "Core Refactor",
          "agentId": "codex",
          "modelId": "gpt-6.3-astra",
          "createdAt": "2026-12-27T00:00:00Z",
          "updatedAt": "2026-12-27T00:10:00Z",
          "parentSessionId": "s_parent",
          "delegateRole": "iOS Core Engineer",
          "watch": {
            "at": "2026-12-27T00:05:00Z",
            "prompt": "继续验收",
            "sessions": [{"id": "s_sub1", "title": "审计子任务"}]
          },
          "entries": []
        }
        """.utf8)
        let detail = try JSONDecoder().decode(SessionDetail.self, from: withSubagent)
        XCTAssertEqual(detail.parentSessionId, "s_parent")
        XCTAssertEqual(detail.delegateRole, "iOS Core Engineer")
        XCTAssertEqual(detail.watch?.sessions.map(\.id), ["s_sub1"])
        XCTAssertEqual(detail.watch?.sessions.first?.title, "审计子任务")

        // 旧桌面端不含 parentSessionId / delegateRole / watch 字段时保持完全兼容
        let legacy = Data("""
        {
          "id": "s_old",
          "title": "Old",
          "agentId": "codex",
          "modelId": "gpt",
          "createdAt": "2026-12-27T00:00:00Z",
          "updatedAt": "2026-12-27T00:10:00Z",
          "entries": []
        }
        """.utf8)
        let legacyDetail = try JSONDecoder().decode(SessionDetail.self, from: legacy)
        XCTAssertNil(legacyDetail.parentSessionId)
        XCTAssertNil(legacyDetail.delegateRole)
        XCTAssertNil(legacyDetail.watch)
    }

    @MainActor func testDistanceFromBottomAccountsForSafeAreaInsetAndLocksHorizontalWidth() async throws {
        guard #available(iOS 18.0, *) else { return }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }

        final class ProbeBox {
            var distance: Double = -999
            var bottomInset: CGFloat = 0
        }
        let box = ProbeBox()
        let longMarkdown = """
        # 测试长回复标题
        这是一段包含超长连续路径的内容：`https://example.com/very/long/unbroken/path/segment/one/two/three/four/five/six/seven/eight/file.json`

        ```swift
        let veryLongCodeLine = "0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz"
        ```

        | 列一很长很长 | 列二很长很长 | 列三很长很长 | 列四很长很长 |
        | --- | --- | --- | --- |
        | alpha-1234567890 | beta-1234567890 | gamma-1234567890 | delta-1234567890 |
        """

        let rootView = VStack(spacing: 0) {
            Text("TopBar").frame(height: 52)
            ConversationScrollContainer(
                conversationKey: "safe-inset-test",
                hasContent: true,
                contentSignature: "sig-1",
                scrollToBottomToken: 0,
                restoreTopAnchorRequest: nil,
                horizontalPadding: 18,
                bottomPadding: 12,
                onTapBackground: {},
                onRefresh: nil
            ) {
                ForEach(0..<10, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 8) {
                        UserMessageBubble(text: "用户消息 \(i)", onSelectText: { _ in })
                        MarkdownText(text: longMarkdown)
                        MessageInlineActions(text: longMarkdown, onSelectText: { _ in })
                        SessionImageFrame(image: nil, name: "img-\(i).png", failed: false)
                            .frame(maxWidth: 480)
                    }
                }
            }
            .onScrollGeometryChange(for: Double.self) { geo in
                box.bottomInset = geo.contentInsets.bottom
                return ConversationScrollContainer<EmptyView>.distanceFromBottom(for: geo)
            } action: { _, d in
                box.distance = d
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.gray.opacity(0.2).frame(height: 128)
        }

        let host = UIHostingController(rootView: rootView)
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        func firstScroll(in view: UIView) -> UIScrollView? {
            if let sv = view as? UIScrollView { return sv }
            for sub in view.subviews { if let hit = firstScroll(in: sub) { return hit } }
            return nil
        }
        func countContextMenus(in view: UIView) -> Int {
            let own = view.interactions.filter { $0 is UIContextMenuInteraction }.count
            return own + view.subviews.reduce(0) { $0 + countContextMenus(in: $1) }
        }

        let scroll = try XCTUnwrap(firstScroll(in: host.view))
        // 宽度必须严格锁定在视口内，禁止横向溢出拖动
        XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 0.5)
        XCTAssertFalse(scroll.alwaysBounceHorizontal)
        // 主聊天流消息内不得残留 UIContextMenuInteraction（避免按住浮起拖动）
        XCTAssertEqual(countContextMenus(in: scroll), 0)
        // 含底部输入栏 safeAreaInset 时，贴底距离必须为 0，向上滚 delta 后精确等于 delta
        XCTAssertGreaterThan(box.bottomInset, 100)
        XCTAssertEqual(box.distance, 0, accuracy: 1.5)

        let maxY = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        for up in [CGFloat(25), 60, 120, 200] {
            scroll.setContentOffset(CGPoint(x: 0, y: maxY - up), animated: false)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(box.distance, Double(up), accuracy: 1.5, "up=\(up)")
        }
    }

    @MainActor func testEnableSwipeBackKeepsEdgePopAndDisablesContentPopOnIOS26() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }

        final class PopBox {
            var popAction: (() -> Void)?
        }
        let popBox = PopBox()

        struct NavProbeView: View {
            let popBox: PopBox
            @State private var path: [Int] = [1]

            var body: some View {
                NavigationStack(path: $path) {
                    Text("Root")
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: Int.self) { _ in
                            Text("Session")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .toolbar(.hidden, for: .navigationBar)
                                .enableSwipeBack()
                        }
                }
                .onAppear {
                    popBox.popAction = { path.removeAll() }
                }
            }
        }

        let host = UIHostingController(rootView: NavProbeView(popBox: popBox))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        func findNav(in vc: UIViewController) -> UINavigationController? {
            if let nav = vc as? UINavigationController { return nav }
            for child in vc.children { if let hit = findNav(in: child) { return hit } }
            return nil
        }

        let nav = try XCTUnwrap(findNav(in: host))
        XCTAssertEqual(nav.viewControllers.count, 2)
        XCTAssertTrue(nav.interactivePopGestureRecognizer?.isEnabled == true)
        if #available(iOS 26.0, *) {
            XCTAssertEqual(nav.interactiveContentPopGestureRecognizer?.isEnabled, false)
            popBox.popAction?()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            XCTAssertEqual(nav.interactiveContentPopGestureRecognizer?.isEnabled, true)
        }
    }
}
