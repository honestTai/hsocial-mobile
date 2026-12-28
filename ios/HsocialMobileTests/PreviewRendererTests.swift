import PDFKit
import SwiftUI
import UIKit
import XCTest
@testable import hsocial

final class PreviewRendererTests: XCTestCase {
    private struct CustomRendererPlugin: FilePreviewRendererPlugin {
        let id = "custom-markdown-override"
        func canRender(_ content: PreparedPreviewContent) -> Bool {
            if case .markdown = content { return true }
            return false
        }
        @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
            AnyView(EmptyView())
        }
    }

    func testRegistryResolvesBuiltInPluginsAndSupportsPluggableOverride() {
        let registry = PreviewRendererRegistry()
        XCTAssertEqual(registry.resolve(for: .markdown(text: "# Hi")).id, "markdown")
        XCTAssertEqual(registry.resolve(for: .web(preparedHTML: "<html/>", isSVG: false, revisionKey: "r1")).id, "web")
        XCTAssertEqual(registry.resolve(for: .pdf(document: PDFDocument(), revisionKey: "r1")).id, "pdf")
        XCTAssertEqual(registry.resolve(for: .quickLook(url: URL(fileURLWithPath: "/tmp/a.docx"))).id, "quicklook")
        XCTAssertEqual(registry.resolve(for: .rawText(text: "plain")).id, "raw_text")
        XCTAssertEqual(registry.resolve(for: .unsupported).id, "unsupported")

        registry.register(CustomRendererPlugin(), priority: true)
        XCTAssertEqual(registry.resolve(for: .markdown(text: "# Hi")).id, "custom-markdown-override")
    }

    func testWrapHTMLPreservesViewportAndInjectsWhenMissing() {
        let withViewport = "<html><head><meta name=\"viewport\" content=\"width=device-width\"></head><body>OK</body></html>"
        XCTAssertEqual(PreviewContentPreparer.wrapHTML(withViewport, isSVG: false), withViewport)

        let withoutViewport = "<html><head><title>Report</title></head><body>Hello</body></html>"
        let wrapped = PreviewContentPreparer.wrapHTML(withoutViewport, isSVG: false)
        XCTAssertTrue(wrapped.contains("name=\"viewport\""))
        XCTAssertTrue(wrapped.contains("<title>Report</title>"))

        let svgWrapped = PreviewContentPreparer.wrapHTML("<svg><rect/></svg>", isSVG: true)
        XCTAssertTrue(svgWrapped.contains("<svg><rect/></svg>"))
        XCTAssertTrue(svgWrapped.contains("max-width: 100%"))
    }

    func testPrepareCSVAppliesRowAndColumnBudgetOffMainActor() async throws {
        var lines = ["c1,c2,c3"]
        for i in 1...650 {
            lines.append("row\(i),val\(i),note\(i)")
        }
        let csv = lines.joined(separator: "\r\n")
        let meta = RemoteFileMeta(
            id: "csv-1",
            name: "sales.csv",
            projectName: nil,
            relPath: "exports/sales.csv",
            ext: ".csv",
            kind: "csv",
            mime: "text/csv",
            size: Double(csv.utf8.count),
            updatedAt: "2026-12-27T00:00:00Z"
        )
        let payload = RemoteFilePayload(
            slides: nil,
            totalSlides: nil,
            file: meta,
            encoding: "utf8",
            text: csv,
            base64: nil,
            sheets: nil,
            truncated: false
        )

        let prepared = try await PreviewContentPreparer.prepare(hostId: "mac", target: "exports/sales.csv", payload: payload)
        defer {
            if let url = prepared.tempFileURL {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }

        guard case .spreadsheet(let sheets, let truncated) = prepared.content else {
            return XCTFail("Expected spreadsheet content")
        }
        XCTAssertEqual(sheets.count, 1)
        XCTAssertEqual(sheets[0].rows.count, PreviewContentPreparer.maxSpreadsheetRows)
        XCTAssertEqual(sheets[0].columnCount, 3)
        XCTAssertTrue(truncated)
        XCTAssertEqual(sheets[0].rows.first, ["c1", "c2", "c3"])
        XCTAssertEqual(sheets[0].rows[1], ["row1", "val1", "note1"])
    }

    func testPrepareImageDecodesBase64OnceAndDownsamples() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
        let pngData = renderer.pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let meta = RemoteFileMeta(
            id: "img-1",
            name: "chart.png",
            projectName: nil,
            relPath: "exports/chart.png",
            ext: ".png",
            kind: "image",
            mime: "image/png",
            size: Double(pngData.count),
            updatedAt: "2026-12-27T00:00:00Z"
        )
        let payload = RemoteFilePayload(
            slides: nil,
            totalSlides: nil,
            file: meta,
            encoding: "base64",
            text: nil,
            base64: pngData.base64EncodedString(),
            sheets: nil,
            truncated: false
        )

        let prepared = try await PreviewContentPreparer.prepare(hostId: "mac", target: "exports/chart.png", payload: payload)
        defer {
            if let url = prepared.tempFileURL {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }

        XCTAssertNotNil(prepared.tempFileURL)
        guard case .image(let img, let pixelSize) = prepared.content else {
            return XCTFail("Expected image preview")
        }
        XCTAssertGreaterThan(img.size.width, 0)
        XCTAssertEqual(Int(pixelSize.width), 64)
        XCTAssertEqual(Int(pixelSize.height), 64)

        // 同步验证超大图下采样边界：1200x800 按 maxPixelSize=300 下采样后最大边 <= 300px
        let bigRenderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800), format: format)
        let bigPng = bigRenderer.pngData { ctx in
            UIColor.systemOrange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
        }
        let downsampled = PreviewContentPreparer.decodeDownsampledImage(from: bigPng, maxPixelSize: 300)
        XCTAssertNotNil(downsampled)
        XCTAssertLessThanOrEqual(Int(downsampled?.1.width ?? 9999), 300)
        XCTAssertLessThanOrEqual(Int(downsampled?.1.height ?? 9999), 300)
    }

    func testQuickLookCoordinatorSkipsReloadForUnchangedURL() {
        let u1 = URL(fileURLWithPath: "/tmp/doc-v1.docx")
        let u2 = URL(fileURLWithPath: "/tmp/doc-v2.docx")
        let coord = QuickLookDocView.Coordinator(url: u1)

        // 模拟后台事件触发 100 次 SwiftUI updateUIViewController：相同 URL 必须 0 次 reloadData
        for _ in 0..<100 {
            XCTAssertFalse(coord.shouldReload(for: u1))
        }
        XCTAssertEqual(coord.reloadCount, 0)

        // 文件版本变化时触发 1 次 reloadData
        XCTAssertTrue(coord.shouldReload(for: u2))
        XCTAssertEqual(coord.reloadCount, 1)
        XCTAssertFalse(coord.shouldReload(for: u2))
        XCTAssertEqual(coord.reloadCount, 1)
    }
}
