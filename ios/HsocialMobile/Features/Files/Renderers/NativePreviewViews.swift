import PDFKit
import QuickLook
import SwiftUI
import UIKit
import WebKit

// MARK: - Markdown Artifact Renderer (LazyVStack for 100k-char reports)

struct MarkdownArtifactPreviewView: View, Equatable {
    let text: String

    static func == (lhs: MarkdownArtifactPreviewView, rhs: MarkdownArtifactPreviewView) -> Bool {
        lhs.text == rhs.text
    }

    var body: some View {
        ScrollView {
            MarkdownText(text: text, isStreaming: false, lazy: true, selectable: true)
                .equatable()
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
        }
    }
}

// MARK: - PPTX Slide List Renderer

struct PPTXSlideListView: View {
    let slides: [PresentationSlide]
    let totalSlides: Int

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("幻灯片文字预览 · \(slides.count) / \(totalSlides) 页")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink3)
                ForEach(slides) { slide in
                    PPTXSlideCard(slide: slide)
                }
            }
            .padding(16)
            .textSelection(.enabled)
        }
    }
}

private struct PPTXSlideCard: View {
    let slide: PresentationSlide
    @State private var notesExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(slide.index)   \(slide.title)")
                .font(.headline)
            ForEach(Array(slide.bullets.enumerated()), id: \.offset) { _, text in
                Text(text)
            }
            if let notes = slide.notes, !notes.isEmpty {
                Divider()
                if notes.count > 220 && !notesExpanded {
                    Text(notes)
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(3)
                    Button("展开演讲备注") { notesExpanded = true }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.link)
                        .buttonStyle(.plain)
                } else {
                    Text(notes)
                        .font(.footnote)
                        .foregroundStyle(Theme.ink2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(radius: 14, padding: 16)
    }
}

// MARK: - Raw Source Text Renderer

struct RawTextPreviewView: View, Equatable {
    let text: String

    static func == (lhs: RawTextPreviewView, rhs: RawTextPreviewView) -> Bool {
        lhs.text == rhs.text
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(text)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .background(Theme.codeBlock)
    }
}

// MARK: - Native Multi-Sheet Table (Excel & CSV with Precomputed Columns & Fixed Row Height)

struct NativeSpreadsheetView: View {
    let sheets: [PreparedSheet]
    @Binding var selectedSheetIndex: Int
    let truncated: Bool

    private var activeSheet: PreparedSheet? {
        guard !sheets.isEmpty else { return nil }
        return sheets[min(max(0, selectedSheetIndex), sheets.count - 1)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if sheets.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(sheets) { sheet in
                            let active = sheet.id == min(selectedSheetIndex, sheets.count - 1)
                            Button {
                                Haptics.select()
                                selectedSheetIndex = sheet.id
                            } label: {
                                Text(sheet.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(active ? Theme.inkFill : Theme.subtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            if let sheet = activeSheet {
                if sheet.columnCount == 0 {
                    Text("该工作表暂无数据")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(sheet.rows.enumerated()), id: \.offset) { rowIdx, row in
                                SpreadsheetRowView(rowIdx: rowIdx, row: row, columnCount: sheet.columnCount)
                                    .equatable()
                            }
                            if truncated || sheet.truncated {
                                Text("为保障移动端流畅度，仅展示前 \(PreviewContentPreparer.maxSpreadsheetRows) 行 / \(PreviewContentPreparer.maxSpreadsheetColumns) 列；点右上角可导出完整文件。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(14)
                            }
                        }
                    }
                    .id(sheet.id)
                }
            }
        }
    }
}

private struct SpreadsheetRowView: View, Equatable {
    let rowIdx: Int
    let row: [String]
    let columnCount: Int

    static func == (lhs: SpreadsheetRowView, rhs: SpreadsheetRowView) -> Bool {
        lhs.rowIdx == rhs.rowIdx && lhs.columnCount == rhs.columnCount && lhs.row == rhs.row
    }

    var body: some View {
        let isHeader = rowIdx == 0
        let bg = isHeader ? Theme.subtle : (rowIdx % 2 == 1 ? Theme.canvas : Theme.desk.opacity(0.5))
        HStack(spacing: 0) {
            Text(isHeader ? "#" : "\(rowIdx)")
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.faint)
                .frame(width: 36, height: 42, alignment: .center)
                .background(isHeader ? Theme.subtle : Theme.canvas)

            ForEach(0..<columnCount, id: \.self) { colIdx in
                let cell = colIdx < row.count ? row[colIdx] : ""
                Text(cell)
                    .font(.system(size: 13, weight: isHeader ? .semibold : .regular))
                    .foregroundStyle(isHeader ? Theme.ink : Theme.ink2)
                    .lineLimit(2)
                    .frame(width: 148, height: 42, alignment: .leading)
                    .padding(.horizontal, 10)
                    .background(bg)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Theme.lineSubtle).frame(width: 0.5)
                    }
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.lineSubtle).frame(height: 0.5)
        }
    }
}

// MARK: - Revision-Guarded WKWebView HTML / SVG Renderer

struct WebHTMLView: UIViewRepresentable {
    let preparedHTML: String
    let isSVG: Bool
    let revisionKey: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = !isSVG
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        context.coordinator.loadedRevision = revisionKey
        web.loadHTMLString(preparedHTML, baseURL: nil)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        // 仅当文件版本真正变化时才重新加载，彻底避免后台无关状态导致 WebView 跳回顶部
        guard context.coordinator.loadedRevision != revisionKey else { return }
        context.coordinator.loadedRevision = revisionKey
        web.loadHTMLString(preparedHTML, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedRevision: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                if url.scheme == "http" || url.scheme == "https" {
                    UIApplication.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }
    }
}

// MARK: - Revision-Guarded PDFKit Viewer

struct NativePDFView: UIViewRepresentable {
    let document: PDFDocument
    let revisionKey: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor.systemBackground
        context.coordinator.loadedRevision = revisionKey
        view.document = document
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        // 同版本零重建，保留当前页码与缩放；新版本自动切换文档
        guard context.coordinator.loadedRevision != revisionKey else { return }
        context.coordinator.loadedRevision = revisionKey
        uiView.document = document
    }

    final class Coordinator {
        var loadedRevision: String = ""
    }
}

// MARK: - Zero-Jump QuickLook (.docx) Viewer

struct QuickLookDocView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let ctrl = QLPreviewController()
        ctrl.dataSource = context.coordinator
        return ctrl
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {
        // P0 修复：URL 未变绝不调用 reloadData()，根治 Word 阅读中闪回顶部
        guard context.coordinator.shouldReload(for: url) else { return }
        uiViewController.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        private(set) var reloadCount = 0

        init(url: URL) { self.url = url }

        func shouldReload(for nextURL: URL) -> Bool {
            guard url != nextURL else { return false }
            url = nextURL
            reloadCount += 1
            return true
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

// MARK: - Native UIScrollView Zoomable Image Viewer (60/120fps pinch & double-tap zoom)

struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = ZoomImageScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 5.0
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        scroll.imageView = imageView
        scroll.addSubview(imageView)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        context.coordinator.scrollView = scroll
        context.coordinator.imageView = imageView
        context.coordinator.currentImage = image
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        guard context.coordinator.currentImage !== image else { return }
        context.coordinator.currentImage = image
        context.coordinator.imageView?.image = image
        scroll.setZoomScale(1.0, animated: false)
        scroll.setNeedsLayout()
    }

    final class ZoomImageScrollView: UIScrollView {
        weak var imageView: UIImageView?
        private var lastBoundsSize: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let imageView else { return }
            if bounds.size != lastBoundsSize && bounds.width > 0 && bounds.height > 0 {
                lastBoundsSize = bounds.size
                if zoomScale <= 1.01 {
                    imageView.frame = CGRect(origin: .zero, size: bounds.size)
                    contentSize = bounds.size
                }
            }
            centerImageIfNeeded()
        }

        func centerImageIfNeeded() {
            guard let imageView else { return }
            let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
            let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
            imageView.center = CGPoint(x: contentSize.width * 0.5 + offsetX, y: contentSize.height * 0.5 + offsetY)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: ZoomImageScrollView?
        weak var imageView: UIImageView?
        var currentImage: UIImage?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? ZoomImageScrollView)?.centerImageIfNeeded()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView, let imageView else { return }
            if scrollView.zoomScale > 1.2 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let targetScale: CGFloat = 2.6
                let w = scrollView.bounds.width / targetScale
                let h = scrollView.bounds.height / targetScale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}

// MARK: - Native Share Sheet

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
