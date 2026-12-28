import XCTest
@testable import hsocial

final class MarkdownRenderingTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MarkdownCache.clear()
    }

    func testStableStreamingSplitPreservesUnclosedCodeFence() {
        let longPrefix = String(repeating: "这是一段已经完成的历史分析说明。\n", count: 16)
        let openFenceText = "\(longPrefix)\n```swift\nlet x = 1\n\nlet y = 2"
        let split = MarkdownCache.stableStreamingSplit(for: openFenceText)
        XCTAssertNotNil(split)
        // 切分点绝不能落在未闭合代码围栏内部
        XCTAssertFalse(split?.prefix.contains("```swift") == true)
        XCTAssertTrue(split?.tail.contains("```swift") == true)
        XCTAssertTrue(split?.tail.contains("let y = 2") == true)
    }

    func testStreamingBlocksMatchFullParseEquivalence() {
        let intro = String(repeating: "第一部分详细结论说明，包含多句正文以便触发稳定前缀切分。\n", count: 10)
        let markdown = """
        # 总结报告

        \(intro)

        - 第一项要点
        - 第二项要点

        | 指标 | 数值 |
        | --- | --- |
        | 延迟 | 12ms |

        ```swift
        print("ok")
        ```

        正在流式生成的最后一段话
        """
        let fullBlocks = MarkdownBlock.parse(markdown)
        let streamingBlocks = MarkdownCache.blocks(for: markdown, isStreaming: true)
        XCTAssertEqual(streamingBlocks, fullBlocks)
    }

    func testMarkdownParsesCRLFAndTablesCleanly() {
        let md = "# 标题\r\n\r\n段落一\r\n\r\n| A | B |\r\n|---|---|\r\n| 1 | 2 |\r\n"
        let blocks = MarkdownBlock.parse(md)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[0], .heading(1, "标题"))
        XCTAssertEqual(blocks[1], .paragraph("段落一"))
        XCTAssertEqual(blocks[2], .table([["A", "B"], ["1", "2"]]))
    }
}
