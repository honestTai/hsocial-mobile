import SwiftUI

/// 轻量 GFM 渲染：标题、列表、引用、代码块、表格 + 橙色行内代码。
/// - 双层带字节上限缓存（`totalCostLimit`）+ 块级 `Equatable` 隔离；
/// - `isStreaming: true` 时使用前缀切分缓存，历史稳定块 100% 命中缓存且不向长期缓存写入中间态；
/// - `lazy: true` 时改用 `LazyVStack`（适用于长 Markdown 生成物预览），聊天时间线内保持 `VStack` 精确测量。
struct MarkdownText: View, Equatable {
    let text: String
    var isStreaming: Bool = false
    var lazy: Bool = false
    /// 聊天流默认关闭整块 `textSelection(.enabled)` 与 `.contextMenu`（避免 iOS 滑动/轻按误触发整段浮起拖动，改由消息下方「复制 / 选词」操作条提供复制）；
    /// 生成物全屏预览（`FilePreviewView`）传 `true` 保留自由选取。
    var selectable: Bool = false

    static func == (lhs: MarkdownText, rhs: MarkdownText) -> Bool {
        lhs.text == rhs.text
            && lhs.isStreaming == rhs.isStreaming
            && lhs.lazy == rhs.lazy
            && lhs.selectable == rhs.selectable
    }

    var body: some View {
        let blocks = MarkdownCache.blocks(for: text, isStreaming: isStreaming)
        if !blocks.isEmpty {
            Group {
                if lazy {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        blockRows(blocks)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        blockRows(blocks)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(OptionalTextSelectionModifier(enabled: selectable))
        }
    }

    @ViewBuilder
    private func blockRows(_ blocks: [MarkdownBlock]) -> some View {
        let lastIndex = blocks.count - 1
        ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
            MarkdownBlockRow(
                block: block,
                cacheInline: !(isStreaming && idx == lastIndex)
            )
            .equatable()
        }
    }
}

/// 单个 Markdown 块视图：`Equatable` 隔离使流式追加末块时前置已完成块直接跳过重绘与重排。
private struct MarkdownBlockRow: View, Equatable {
    let block: MarkdownBlock
    let cacheInline: Bool

    static func == (lhs: MarkdownBlockRow, rhs: MarkdownBlockRow) -> Bool {
        lhs.block == rhs.block && lhs.cacheInline == rhs.cacheInline
    }

    var body: some View {
        switch block {
        case .heading(let level, let s):
            MarkdownCache.inlineText(s, allowCache: cacheInline)
                .font(.system(size: level <= 1 ? 18.5 : level == 2 ? 16.5 : 15.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        case .paragraph(let s):
            MarkdownCache.inlineText(s, allowCache: cacheInline)
                .font(.system(size: 15.5))
                .foregroundStyle(Theme.prose)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .bullet(let items, let ordered):
            VStack(alignment: .leading, spacing: 5.5) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(ordered ? "\(i + 1)." : "•")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                        MarkdownCache.inlineText(item, allowCache: cacheInline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 15.5))
                    .foregroundStyle(Theme.prose)
                    .lineSpacing(3.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .quote(let s):
            MarkdownCache.inlineText(s, allowCache: cacheInline)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 11)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.lineControl).frame(width: 2.5)
                }
        case .code(let s):
            ZStack(alignment: .topTrailing) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(s)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12)
                        .padding(.trailing, 40)
                        .padding(.vertical, 10)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

                CopyCodeMiniButton(code: s)
                    .padding(.top, 6)
                    .padding(.trailing, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
            .clipped()
        case .table(let rows):
            let displayRows = rows.count > 120 ? Array(rows.prefix(120)) : rows
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                        ForEach(Array(displayRows.enumerated()), id: \.offset) { r, row in
                            GridRow {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                    MarkdownCache.inlineText(cell, allowCache: cacheInline)
                                        .font(.system(size: 13, weight: r == 0 ? .semibold : .regular))
                                        .foregroundStyle(r == 0 ? Theme.ink : Theme.prose)
                                        .lineLimit(3)
                                        .frame(maxWidth: 220, alignment: .leading)
                                }
                            }
                            if r == 0 { Divider().background(Theme.lineSubtle) }
                        }
                    }
                    .padding(11)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                .clipped()
                if rows.count > displayRows.count {
                    Text("表格共 \(rows.count) 行，为保持流畅已展示前 \(displayRows.count) 行")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                }
            }
        case .rule:
            Divider().background(Theme.lineSubtle)
        }
    }
}

private struct OptionalTextSelectionModifier: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.textSelection(.enabled)
        } else {
            content
        }
    }
}

private struct CopyCodeMiniButton: View {
    let code: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = code
            Haptics.select()
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(copied ? Theme.ok : Theme.ink3)
                .frame(width: 26, height: 26)
                .background(Theme.card.opacity(0.9), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("复制代码")
    }
}

enum MarkdownCache {
    private final class BlocksBox: NSObject {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }
    private final class AttrBox: NSObject {
        let attr: AttributedString
        init(_ attr: AttributedString) { self.attr = attr }
    }

    private static let blockCache: NSCache<NSString, BlocksBox> = {
        let c = NSCache<NSString, BlocksBox>()
        c.countLimit = 256
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()
    private static let inlineCache: NSCache<NSString, AttrBox> = {
        let c = NSCache<NSString, AttrBox>()
        c.countLimit = 512
        c.totalCostLimit = 4 * 1024 * 1024
        return c
    }()

    static func clear() {
        blockCache.removeAllObjects()
        inlineCache.removeAllObjects()
    }

    /// 供流式增量解析寻找安全稳定前缀边界：
    /// 仅在非未闭合代码围栏内，取最后一个双换行 `\n\n` 之前作为稳定前缀，确保前置块缓存命中。
    static func stableStreamingSplit(for text: String) -> (prefix: String, tail: String)? {
        guard text.utf8.count >= 256 else { return nil }
        let normalized = text.contains("\r\n") ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let lines = normalized.components(separatedBy: "\n")
        var inFence = false
        var lastSafeLineEnd = -1

        for idx in 0..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
            } else if !inFence && trimmed.isEmpty && idx > 0 && idx < lines.count - 1 {
                lastSafeLineEnd = idx
            }
        }
        guard lastSafeLineEnd > 0 else { return nil }
        let prefix = lines[0..<lastSafeLineEnd].joined(separator: "\n")
        let tail = lines[(lastSafeLineEnd + 1)...].joined(separator: "\n")
        guard !prefix.isEmpty else { return nil }
        return (prefix, tail)
    }

    static func blocks(for text: String, isStreaming: Bool = false) -> [MarkdownBlock] {
        guard !text.isEmpty else { return [] }
        if isStreaming, let split = stableStreamingSplit(for: text) {
            let prefixBlocks = cachedBlocks(for: split.prefix)
            if split.tail.isEmpty { return prefixBlocks }
            // 流式尾部不写入长期缓存，防止数百个中间态字符串污染和挤出历史缓存
            let tailBlocks = MarkdownBlock.parse(split.tail)
            return prefixBlocks + tailBlocks
        }
        if isStreaming {
            return MarkdownBlock.parse(text)
        }
        return cachedBlocks(for: text)
    }

    private static func cachedBlocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = blockCache.object(forKey: key) { return hit.blocks }
        let parsed = MarkdownBlock.parse(text)
        let cost = max(64, text.utf8.count * 2 + parsed.count * 64)
        blockCache.setObject(BlocksBox(parsed), forKey: key, cost: cost)
        return parsed
    }

    static func inlineText(_ s: String, allowCache: Bool = true) -> Text {
        // 纯文本无常见 Markdown 符号时直接跳过 cmark，极速返回
        if !s.contains("*") && !s.contains("`") && !s.contains("[") && !s.contains("_") && !s.contains("~") {
            return Text(s)
        }
        let key = s as NSString
        if let hit = inlineCache.object(forKey: key) { return Text(hit.attr) }
        if var attr = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            for run in attr.runs where run.inlinePresentationIntent?.contains(.code) == true {
                attr[run.range].foregroundColor = Theme.inlineCodeText
                attr[run.range].backgroundColor = Theme.inlineCodeBg
                attr[run.range].font = .system(size: 13.5, design: .monospaced)
            }
            if allowCache {
                let cost = max(64, s.utf8.count * 3)
                inlineCache.setObject(AttrBox(attr), forKey: key, cost: cost)
            }
            return Text(attr)
        }
        return Text(s)
    }
}

enum MarkdownBlock: Equatable, Hashable {
    case heading(Int, String)
    case paragraph(String)
    case bullet([String], ordered: Bool)
    case quote(String)
    case code(String)
    case table([[String]])
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let normalized = text.contains("\r\n") ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let lines = normalized.components(separatedBy: "\n")
        var i = 0
        var para: [String] = []

        func flushPara() {
            if !para.isEmpty {
                blocks.append(.paragraph(para.joined(separator: "\n")))
                para = []
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flushPara()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                blocks.append(.code(code.joined(separator: "\n")))
                i += 1
                continue
            }
            if trimmed.isEmpty { flushPara(); i += 1; continue }
            if trimmed == "---" || trimmed == "***" { flushPara(); blocks.append(.rule); i += 1; continue }
            if let level = headingLevel(trimmed) {
                flushPara()
                blocks.append(.heading(level, String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }
            if trimmed.hasPrefix("|") {
                flushPara()
                var rows: [[String]] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    let cells = lines[i].trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                        .components(separatedBy: "|")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                    if !cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { rows.append(cells) }
                    i += 1
                }
                blocks.append(.table(rows))
                continue
            }
            if trimmed.hasPrefix(">") {
                flushPara()
                var quote: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quote.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                blocks.append(.quote(quote.joined(separator: "\n")))
                continue
            }
            if let (_, ordered) = listMarker(trimmed) {
                flushPara()
                var items: [String] = []
                while i < lines.count, let (content, o) = listMarker(lines[i].trimmingCharacters(in: .whitespaces)), o == ordered {
                    items.append(content)
                    i += 1
                }
                blocks.append(.bullet(items, ordered: ordered))
                continue
            }
            para.append(line)
            i += 1
        }
        flushPara()
        return blocks
    }

    private static func headingLevel(_ s: String) -> Int? {
        let hashes = s.prefix { $0 == "#" }.count
        guard hashes > 0, hashes <= 6, s.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func listMarker(_ s: String) -> (String, Bool)? {
        if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("+ ") { return (String(s.dropFirst(2)), false) }
        let digits = s.prefix { $0.isNumber }
        if !digits.isEmpty, s.dropFirst(digits.count).hasPrefix(". ") {
            return (String(s.dropFirst(digits.count + 2)), true)
        }
        return nil
    }
}
