import PDFKit
import SwiftUI
import UIKit

/// 已预计算列数的表格页数据，渲染阶段禁止遍历全量行重算列数或解析 CSV。
struct PreparedSheet: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let rows: [[String]]
    let columnCount: Int
    let totalRows: Int
    let truncated: Bool
}

/// 后台预处理完毕的生成物渲染载荷：SwiftUI `body` 仅读取这里，严禁做任何 Base64 / CSV / HTML / ImageIO 解码。
enum PreparedPreviewContent: Equatable {
    case pptx(slides: [PresentationSlide], totalSlides: Int)
    case spreadsheet(sheets: [PreparedSheet], truncated: Bool)
    case markdown(text: String)
    case web(preparedHTML: String, isSVG: Bool, revisionKey: String)
    case pdf(document: PDFDocument, revisionKey: String)
    case quickLook(url: URL)
    case image(image: UIImage, pixelSize: CGSize)
    case rawText(text: String)
    case unsupported

    var supportsRawSourceToggle: Bool {
        switch self {
        case .markdown, .web, .spreadsheet:
            return true
        default:
            return false
        }
    }

    static func == (lhs: PreparedPreviewContent, rhs: PreparedPreviewContent) -> Bool {
        switch (lhs, rhs) {
        case (.pptx(let a, let at), .pptx(let b, let bt)):
            return a.count == b.count && at == bt && a.first?.id == b.first?.id && a.last?.id == b.last?.id
        case (.spreadsheet(let a, let at), .spreadsheet(let b, let bt)):
            return a == b && at == bt
        case (.markdown(let a), .markdown(let b)):
            return a == b
        case (.web(_, let aSvg, let aRev), .web(_, let bSvg, let bRev)):
            return aSvg == bSvg && aRev == bRev
        case (.pdf(_, let aRev), .pdf(_, let bRev)):
            return aRev == bRev
        case (.quickLook(let a), .quickLook(let b)):
            return a == b
        case (.image(let a, let aSz), .image(let b, let bSz)):
            return a === b && aSz == bSz
        case (.rawText(let a), .rawText(let b)):
            return a == b
        case (.unsupported, .unsupported):
            return true
        default:
            return false
        }
    }
}

struct PreparedFilePreview: Equatable {
    let revisionKey: String
    let file: RemoteFileMeta
    let encoding: String
    let rawText: String?
    let content: PreparedPreviewContent
    let tempFileURL: URL?

    var canToggleRawSource: Bool {
        rawText != nil && (file.kind == "markdown" || file.kind == "csv" || file.kind == "html")
    }

    static func == (lhs: PreparedFilePreview, rhs: PreparedFilePreview) -> Bool {
        lhs.revisionKey == rhs.revisionKey
            && lhs.tempFileURL == rhs.tempFileURL
            && lhs.content == rhs.content
    }
}

/// 可插拔的生成物预览渲染器协议：扩展新文件格式只需实现该协议并注册到 `PreviewRendererRegistry`。
protocol FilePreviewRendererPlugin {
    var id: String { get }
    func canRender(_ content: PreparedPreviewContent) -> Bool
    @MainActor func makeView(
        preview: PreparedFilePreview,
        selectedSheetIndex: Binding<Int>,
        onShare: @escaping () -> Void
    ) -> AnyView
}

/// 插拔式生成物渲染器注册中心（按注册优先级匹配，支持动态注册自定义插件与测试替换）。
final class PreviewRendererRegistry {
    static let shared = PreviewRendererRegistry()

    private var plugins: [FilePreviewRendererPlugin]

    init(plugins: [FilePreviewRendererPlugin]? = nil) {
        self.plugins = plugins ?? Self.defaultPlugins()
    }

    static func defaultPlugins() -> [FilePreviewRendererPlugin] {
        [
            PPTXPreviewRenderer(),
            SpreadsheetPreviewRenderer(),
            MarkdownPreviewRenderer(),
            WebPreviewRenderer(),
            PDFPreviewRenderer(),
            QuickLookPreviewRenderer(),
            ImagePreviewRenderer(),
            RawTextPreviewRenderer(),
            UnsupportedPreviewRenderer(),
        ]
    }

    var registeredIds: [String] {
        plugins.map(\.id)
    }

    /// 头部优先注册，便于覆盖或插入新的专有格式渲染器。
    func register(_ plugin: FilePreviewRendererPlugin, priority: Bool = true) {
        plugins.removeAll { $0.id == plugin.id }
        if priority {
            plugins.insert(plugin, at: 0)
        } else {
            plugins.append(plugin)
        }
    }

    func resolve(for content: PreparedPreviewContent) -> FilePreviewRendererPlugin {
        plugins.first(where: { $0.canRender(content) }) ?? UnsupportedPreviewRenderer()
    }
}

// MARK: - Built-in Pluggable Renderers

struct PPTXPreviewRenderer: FilePreviewRendererPlugin {
    let id = "pptx"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .pptx = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .pptx(let slides, let totalSlides) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(PPTXSlideListView(slides: slides, totalSlides: totalSlides))
    }
}

struct SpreadsheetPreviewRenderer: FilePreviewRendererPlugin {
    let id = "spreadsheet"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .spreadsheet = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .spreadsheet(let sheets, let truncated) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(NativeSpreadsheetView(sheets: sheets, selectedSheetIndex: selectedSheetIndex, truncated: truncated))
    }
}

struct MarkdownPreviewRenderer: FilePreviewRendererPlugin {
    let id = "markdown"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .markdown = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .markdown(let text) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(MarkdownArtifactPreviewView(text: text))
    }
}

struct WebPreviewRenderer: FilePreviewRendererPlugin {
    let id = "web"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .web = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .web(let html, let isSVG, let revisionKey) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(WebHTMLView(preparedHTML: html, isSVG: isSVG, revisionKey: revisionKey).ignoresSafeArea(edges: .bottom))
    }
}

struct PDFPreviewRenderer: FilePreviewRendererPlugin {
    let id = "pdf"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .pdf = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .pdf(let doc, let revisionKey) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(NativePDFView(document: doc, revisionKey: revisionKey).ignoresSafeArea(edges: .bottom))
    }
}

struct QuickLookPreviewRenderer: FilePreviewRendererPlugin {
    let id = "quicklook"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .quickLook = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .quickLook(let url) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(QuickLookDocView(url: url).ignoresSafeArea(edges: .bottom))
    }
}

struct ImagePreviewRenderer: FilePreviewRendererPlugin {
    let id = "image"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .image = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .image(let image, _) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(ZoomableImageView(image: image))
    }
}

struct RawTextPreviewRenderer: FilePreviewRendererPlugin {
    let id = "raw_text"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .rawText = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        guard case .rawText(let text) = preview.content else { return AnyView(EmptyView()) }
        return AnyView(RawTextPreviewView(text: text))
    }
}

struct UnsupportedPreviewRenderer: FilePreviewRendererPlugin {
    let id = "unsupported"
    func canRender(_ content: PreparedPreviewContent) -> Bool {
        if case .unsupported = content { return true }
        return false
    }
    @MainActor func makeView(preview: PreparedFilePreview, selectedSheetIndex: Binding<Int>, onShare: @escaping () -> Void) -> AnyView {
        AnyView(
            VStack(spacing: 12) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Theme.ink3)
                Text("当前格式可点右上角分享或保存到系统「文件」打开")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink2)
                Button("分享 / 打开方式", action: onShare)
                    .buttonStyle(PrimaryTintButtonStyle(height: 40, radius: 12))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
    }
}
