import Foundation
import ImageIO
import PDFKit
import UIKit

/// 后台单次预处理服务：
/// - 全部 Base64 解码、临时文件写入、ImageIO 下采样、PDFDocument 构建、CSV 解码与 HTML 视口包装均在后台线程只执行一次；
/// - 杜绝 `FilePreviewView.body` 重绘时重复消耗主线程 CPU 或翻倍分配内存；
/// - 保留完整取消检查，取消或出错时自动清理临时目录。
enum PreviewContentPreparer {
    static let maxSpreadsheetRows = 500
    static let maxSpreadsheetColumns = 64
    static let maxImageDisplayPixelSize: CGFloat = 2400

    static func revisionKey(hostId: String, target: String, payload: RemoteFilePayload) -> String {
        "\(hostId)|\(target)|\(payload.file.updatedAt)|\(Int64(payload.file.size))|\(payload.encoding)"
    }

    static func prepare(
        hostId: String,
        target: String,
        payload: RemoteFilePayload
    ) async throws -> PreparedFilePreview {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let revKey = revisionKey(hostId: hostId, target: target, payload: payload)
            let kind = payload.file.kind

            // 1. 需要实体临时文件或二进制的格式：Base64 仅解码一次，供磁盘写入与 PDF/Image 渲染共享
            let decodedBinary: Data?
            if let b64 = payload.base64 {
                guard let bytes = Data(base64Encoded: b64) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if payload.encoding != "pptx" && payload.encoding != "xlsx" {
                    guard Double(bytes.count) == payload.file.size else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                decodedBinary = bytes
            } else {
                decodedBinary = nil
            }

            try Task.checkCancellation()

            var tempURL: URL?
            if payload.encoding != "pptx" && payload.encoding != "xlsx" {
                tempURL = try writeTempFile(fileName: payload.file.name, binary: decodedBinary, text: payload.text)
            }

            do {
                try Task.checkCancellation()
                let content = buildContent(
                    payload: payload,
                    kind: kind,
                    revisionKey: revKey,
                    decodedBinary: decodedBinary,
                    tempURL: tempURL
                )
                try Task.checkCancellation()
                return PreparedFilePreview(
                    revisionKey: revKey,
                    file: payload.file,
                    encoding: payload.encoding,
                    rawText: payload.text,
                    content: content,
                    tempFileURL: tempURL
                )
            } catch {
                if let tempURL {
                    try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
                }
                throw error
            }
        }.value
    }

    static func writeTempFile(fileName: String, binary: Data?, text: String?) throws -> URL {
        let safeName = fileName.replacingOccurrences(of: "/", with: "_")
        guard !["", ".", ".."].contains(safeName) else { throw CocoaError(.fileReadInvalidFileName) }
        let bytes: Data
        if let binary {
            bytes = binary
        } else if let text {
            bytes = Data(text.utf8)
        } else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hsocial-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(safeName)
        do {
            try bytes.write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// 后台预构建 HTML / SVG 文档（避免 `WebHTMLView.updateUIView` 每次重绘都扫描和 lowercased 整个大字符串）。
    static func wrapHTML(_ html: String, isSVG: Bool) -> String {
        if isSVG {
            return """
            <!doctype html>
            <html>
            <head>
            <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes">
            <style>
              body { margin: 0; padding: 16px; display: flex; justify-content: center; align-items: flex-start; background: transparent; }
              svg { max-width: 100%; height: auto; }
            </style>
            </head>
            <body>\(html)</body>
            </html>
            """
        }
        // 只检查前 4 KiB 头部区间是否已含 viewport meta，避免对含巨型内联图片/数据的 HTML 全文 lowercased
        let headScanEnd = html.index(html.startIndex, offsetBy: min(html.count, 4096))
        let headPrefix = html[..<headScanEnd]
        if headPrefix.range(of: "name=\"viewport\"", options: .caseInsensitive) != nil
            || headPrefix.range(of: "name='viewport'", options: .caseInsensitive) != nil {
            return html
        }
        let meta = "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0, maximum-scale=4.0, user-scalable=yes\">"
        if let headRange = html.range(of: "<head>", options: .caseInsensitive, range: html.startIndex..<headScanEnd) {
            var copy = html
            copy.insert(contentsOf: meta, at: headRange.upperBound)
            return copy
        }
        return "<!doctype html><html><head>\(meta)<style>body{font-family:-apple-system,sans-serif;padding:16px;line-height:1.6;}</style></head><body>\(html)</body></html>"
    }

    /// 使用 ImageIO 下采样解码超大图，大幅降低 RGBA 内存峰值且不在主线程解压 JPEG/PNG。
    static func decodeDownsampledImage(from data: Data, maxPixelSize: CGFloat = maxImageDisplayPixelSize) -> (UIImage, CGSize)? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            guard let fallback = UIImage(data: data) else { return nil }
            return (fallback, fallback.size)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(256, Int(maxPixelSize)),
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            let uiImage = UIImage(cgImage: cgImage)
            return (uiImage, CGSize(width: cgImage.width, height: cgImage.height))
        }
        guard let fallback = UIImage(data: data) else { return nil }
        return (fallback, fallback.size)
    }

    private static func buildContent(
        payload: RemoteFilePayload,
        kind: String,
        revisionKey: String,
        decodedBinary: Data?,
        tempURL: URL?
    ) -> PreparedPreviewContent {
        if payload.encoding == "pptx", let slides = payload.slides {
            return .pptx(slides: slides, totalSlides: payload.totalSlides ?? slides.count)
        }

        if payload.encoding == "xlsx", let sheets = payload.sheets {
            let preparedSheets = sheets.enumerated().map { idx, sheet -> PreparedSheet in
                let limitedRows = sheet.rows.count > maxSpreadsheetRows
                    ? Array(sheet.rows.prefix(maxSpreadsheetRows))
                    : sheet.rows
                let maxCols = min(maxSpreadsheetColumns, limitedRows.reduce(0) { max($0, $1.count) })
                let trimmedRows = limitedRows.map { row in
                    row.count > maxCols ? Array(row.prefix(maxCols)) : row
                }
                let wasTruncated = (sheet.truncated == true)
                    || sheet.rows.count > maxSpreadsheetRows
                    || limitedRows.contains(where: { $0.count > maxSpreadsheetColumns })
                return PreparedSheet(
                    id: idx,
                    name: sheet.name,
                    rows: trimmedRows,
                    columnCount: maxCols,
                    totalRows: sheet.totalRows ?? sheet.rows.count,
                    truncated: wasTruncated
                )
            }
            return .spreadsheet(sheets: preparedSheets, truncated: payload.truncated == true)
        }

        if kind == "csv", let text = payload.text {
            let delimiter: UInt8 = payload.file.ext == ".tsv" ? UInt8(ascii: "\t") : UInt8(ascii: ",")
            let decoded = CSVDecoder.decode(
                text,
                delimiter: delimiter,
                maxRows: maxSpreadsheetRows,
                maxColumns: maxSpreadsheetColumns
            )
            let sheet = PreparedSheet(
                id: 0,
                name: payload.file.name,
                rows: decoded.rows,
                columnCount: decoded.maxColumnCount,
                totalRows: decoded.totalParsedRows,
                truncated: decoded.truncated
            )
            return .spreadsheet(sheets: [sheet], truncated: decoded.truncated)
        }

        if kind == "markdown", let text = payload.text {
            return .markdown(text: text)
        }

        if kind == "html", let html = payload.text {
            return .web(preparedHTML: wrapHTML(html, isSVG: false), isSVG: false, revisionKey: revisionKey)
        }

        if kind == "svg", let svg = payload.text {
            return .web(preparedHTML: wrapHTML(svg, isSVG: true), isSVG: true, revisionKey: revisionKey)
        }

        if kind == "pdf" {
            if let tempURL, let doc = PDFDocument(url: tempURL) {
                return .pdf(document: doc, revisionKey: revisionKey)
            }
            if let decodedBinary, let doc = PDFDocument(data: decodedBinary) {
                return .pdf(document: doc, revisionKey: revisionKey)
            }
        }

        if kind == "docx", let tempURL {
            return .quickLook(url: tempURL)
        }

        if kind == "image", let decodedBinary, let (img, size) = decodeDownsampledImage(from: decodedBinary) {
            return .image(image: img, pixelSize: size)
        }

        if let text = payload.text {
            return .rawText(text: text)
        }

        return .unsupported
    }
}
