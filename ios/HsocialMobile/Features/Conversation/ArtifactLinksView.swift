import SwiftUI

struct ResolvedArtifactLink: Identifiable, Hashable, Sendable {
    let id: String
    let target: String
    let name: String
    let kind: String?
    var updatedAt: Double? = nil

    // 仅对本轮明确共享的图片和有效传输附件发起自动预览，其余文件仍需点开。
    var canPreviewInline: Bool {
        let attachment = RemoteFileMeta.attachmentId(for: target) != nil
        let path = attachment ? name : target
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "webp", "gif", "avif", "bmp", "ico"].contains(ext),
              !path.split(separator: "/").contains("..") else { return false }
        return attachment || target.hasPrefix("exports/") || target.hasPrefix("project-exports/")
            || target.hasPrefix("workspace/exports/") || kind == "image"
    }
}

/// 内联生成物链接提取器：
/// - 保留既有 `extract(from:)` 公开签名与规则，兼容 `WorkspaceTests` 及旧桌面端；
/// - 新增有界 `NSCache`（按字符串长度估算内存成本），消除滚动或重绘时重复跑正则；
/// - 支持与桌面端结构化 `SessionArtifact` 合并去重。
enum ArtifactLinkExtractor {
    private final class ResultBox: NSObject {
        let items: [(target: String, name: String)]
        init(_ items: [(target: String, name: String)]) { self.items = items }
    }

    private static let cache: NSCache<NSString, ResultBox> = {
        let c = NSCache<NSString, ResultBox>()
        c.countLimit = 512
        c.totalCostLimit = 2 * 1024 * 1024
        return c
    }()

    private static let regex = try? NSRegularExpression(
        pattern: #"`([^`\r\n]{1,300})`|\[[^\]\r\n]{0,300}\]\(([^)\r\n]{1,300})\)|(?:^|[\s（(，。：“、])([\p{L}\p{N}_./-]{1,300}\.[a-z0-9]{2,10})(?![a-z0-9_/-]|\.[\p{L}\p{N}_/-])"#,
        options: [.caseInsensitive]
    )
    private static let extensions: Set<String> = [
        "md", "markdown", "html", "htm", "pdf", "docx", "pptx", "xlsx", "csv", "tsv",
        "png", "jpg", "jpeg", "webp", "svg", "json", "gif", "avif", "bmp", "ico", "txt", "xml", "yaml", "yml",
        "mp4", "webm", "mov",
    ]

    static func clearCache() {
        cache.removeAllObjects()
    }

    static func extract(from text: String) -> [(target: String, name: String)] {
        guard !text.isEmpty, text.contains("."), let regex else { return [] }
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.items }

        // 流式输出的代码围栏也可能尚未闭合，示例路径不能触发文件读取。
        var inFence = false
        let prose = text.contains("```") ? text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            if line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```") {
                inFence.toggle()
                return false
            }
            return !inFence
        }.joined(separator: "\n") : text
        let ns = prose as NSString
        var seen = Set<String>()
        var out: [(String, String)] = []
        for match in regex.matches(in: prose, range: NSRange(location: 0, length: ns.length)) {
            guard let group = (1...3).first(where: { match.range(at: $0).location != NSNotFound }) else { continue }
            var raw = ns.substring(with: match.range(at: group)).trimmingCharacters(in: .whitespaces)
            if group == 2 { raw = raw.removingPercentEncoding ?? raw }
            if group == 3 {
                raw = raw.replacingOccurrences(of: #"^\p{Han}+(?=(?:exports|workspace)/)"#, with: "", options: .regularExpression)
            }
            let clean = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            guard !clean.hasPrefix("attachment/"), extensions.contains((clean as NSString).pathExtension.lowercased()), !clean.contains(".."),
                  clean.range(of: #"^[\p{L}\p{N}_-][\p{L}\p{N}_.() /-]*$"#, options: .regularExpression) != nil,
                  clean.range(of: #"^(?:git|cat|cd|ls|open|node|python3?|npm|rm|cp|mv|curl|bash|sh)\s"#, options: [.regularExpression, .caseInsensitive]) == nil else { continue }
            if seen.insert(clean).inserted {
                out.append((clean, (clean as NSString).lastPathComponent))
                if out.count >= 12 { break }
            }
        }
        cache.setObject(ResultBox(out), forKey: key, cost: max(64, text.utf8.count))
        return out
    }

    /// 优先合并结构化 `SessionArtifact` 与文本提取结果，按目标路径规范化去重。
    static func resolveLinks(
        structured: [SessionArtifact]?,
        fallbackText: String,
        projectId: String? = nil,
        sessionId: String? = nil,
        fullAccess: Bool = false,
        resolveTextTargets: Bool = false
    ) -> [ResolvedArtifactLink] {
        var seenTargets = Set<String>()
        var result: [ResolvedArtifactLink] = []

        if let structured, !structured.isEmpty {
            for item in structured {
                let resolvedTarget = RemoteFileMeta.target(
                    for: item.relPath,
                    projectId: item.projectId ?? projectId,
                    sessionId: sessionId,
                    fullAccess: fullAccess
                )
                guard seenTargets.insert(resolvedTarget).inserted else { continue }
                let label = item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (item.relPath as NSString).lastPathComponent
                    : item.title
                result.append(ResolvedArtifactLink(id: item.id, target: resolvedTarget, name: label, kind: item.kind, updatedAt: item.updatedAt))
            }
        }

        for extracted in extract(from: fallbackText) {
            let resolvedTarget = RemoteFileMeta.target(
                for: extracted.target,
                projectId: projectId,
                sessionId: sessionId,
                fullAccess: fullAccess
            )
            guard seenTargets.insert(resolvedTarget).inserted else { continue }
            result.append(ResolvedArtifactLink(id: resolvedTarget, target: resolveTextTargets ? resolvedTarget : extracted.target, name: extracted.name, kind: nil))
        }
        return result
    }
}

struct ArtifactPreviewLinks: View, Equatable {
    let text: String
    let onOpenFile: (String, String) -> Void

    static func == (lhs: ArtifactPreviewLinks, rhs: ArtifactPreviewLinks) -> Bool {
        lhs.text == rhs.text
    }

    var body: some View {
        let artifacts = ArtifactLinkExtractor.extract(from: text)
        if !artifacts.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(artifacts, id: \.target) { file in
                        Button {
                            Haptics.tap()
                            onOpenFile(file.target, file.name)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.richtext")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("预览 \(file.name)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Theme.primaryLabel)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Theme.primaryFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct SessionFileContext: Hashable {
    let hostId: String
    let viaHostId: String?
    let projectId: String?
    let sessionId: String
    let fullAccess: Bool

    func links(for turn: SessionTurn, streaming: Bool) -> [ResolvedArtifactLink] {
        let replies = turn.blocks.compactMap { block -> String? in
            guard case .assistant(let entry) = block,
                  !block.isStreaming(activeTail: streaming && block.id == turn.blocks.last?.id) else { return nil }
            return BotPresentationCache.assistantDisplayText(entry.text ?? "")
        }
        return ArtifactLinkExtractor.resolveLinks(
            structured: turn.artifacts, fallbackText: replies.joined(separator: "\n"),
            projectId: projectId, sessionId: sessionId, fullAccess: fullAccess, resolveTextTargets: true
        )
    }
}

struct SessionFileButton: View {
    let link: ResolvedArtifactLink
    let files: SessionFileContext
    let onOpen: (String, String) -> Void

    var body: some View {
        Button {
            Haptics.tap()
            onOpen(link.target, link.name)
        } label: {
            if link.canPreviewInline {
                SessionInlineImage(link: link, files: files)
                    .id(link)
                    .frame(maxWidth: link.target.hasPrefix("attachment/") ? 192 : 480)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "doc.richtext")
                    Text(link.name).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "eye").font(.caption)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 12)
                .frame(minHeight: 38)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 0.5))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("预览 \(link.name)")
    }
}

/// 占位、加载完成、失败和离屏回收始终由同一个 4:3 容器参与布局。
struct SessionImageFrame: View {
    let image: UIImage?
    let name: String
    let failed: Bool

    var body: some View {
        Theme.subtle
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: failed ? "exclamationmark.triangle" : "photo")
                        Text(failed ? "点按查看 · \(name)" : name).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.ink3)
                    .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 0.5))
            .contentShape(Rectangle())
    }
}

private struct SessionInlineImage: View {
    @Environment(AppModel.self) private var model
    let link: ResolvedArtifactLink
    let files: SessionFileContext
    @State private var nearViewport = false
    @State private var image: UIImage?
    @State private var failed = false
    private static let limiter = RequestLimiter(limit: 3)

    var body: some View {
        SessionImageFrame(image: image, name: link.name, failed: failed)
            .onGeometryChange(for: Bool.self) { proxy in
                guard let visible = proxy.bounds(of: .scrollView(axis: .vertical)) else { return false }
                return visible.insetBy(dx: 0, dy: -240).intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { nearViewport = $0 }
            .task(id: nearViewport ? files : nil) {
                image = nil
                failed = false
                guard nearViewport else { return }
                do {
                    // 快速掠过的图片不占用远程传输通道。复用文件仓库的权限校验、合并与缓存。
                    try await Task.sleep(for: .milliseconds(80))
                    let thumb = try await Self.limiter.run {
                        let payload = try await model.readRemoteFile(
                            hostId: files.hostId, viaHostId: files.viaHostId, target: link.target, revision: link.updatedAt
                        )
                        try Task.checkCancellation()
                        guard payload.file.kind == "image", let encoded = payload.base64 else { throw CocoaError(.fileReadCorruptFile) }
                        return try await Task.detached(priority: .utility) {
                            guard let data = Data(base64Encoded: encoded), Double(data.count) == payload.file.size,
                                  let (thumbnail, _) = PreviewContentPreparer.decodeDownsampledImage(from: data, maxPixelSize: 960)
                            else { throw CocoaError(.fileReadCorruptFile) }
                            return thumbnail
                        }.value
                    }
                    if !Task.isCancelled { image = thumb }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
    }
}
