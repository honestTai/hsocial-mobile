import Foundation

/// 助理聊天展示文本清洗缓存：避免在 `BotDetailView` 列表过滤和气泡渲染时反复跑 `BotTextSanitizer` 正则。
enum BotPresentationCache {
    private final class TextBox: NSObject {
        let value: String
        init(_ value: String) { self.value = value }
    }

    private static let sanitizedAssistantCache: NSCache<NSString, TextBox> = {
        let c = NSCache<NSString, TextBox>()
        c.countLimit = 512
        c.totalCostLimit = 2 * 1024 * 1024
        return c
    }()

    private static let sanitizedUserCache: NSCache<NSString, TextBox> = {
        let c = NSCache<NSString, TextBox>()
        c.countLimit = 256
        c.totalCostLimit = 1 * 1024 * 1024
        return c
    }()

    static func clear() {
        sanitizedAssistantCache.removeAllObjects()
        sanitizedUserCache.removeAllObjects()
    }

    static func assistantDisplayText(_ raw: String, isStreaming: Bool = false) -> String {
        guard !raw.isEmpty else { return "" }
        // 不含动作标签尖括号或连续空行时快路径直返
        if !raw.contains("[[") && !raw.contains("<") && !raw.contains("\n\n\n") {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !isStreaming {
            let key = raw as NSString
            if let hit = sanitizedAssistantCache.object(forKey: key) { return hit.value }
            let clean = BotTextSanitizer.stripActionTags(raw)
            sanitizedAssistantCache.setObject(TextBox(clean), forKey: key, cost: max(32, raw.utf8.count))
            return clean
        }
        return BotTextSanitizer.stripActionTags(raw)
    }

    static func userDisplayText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let key = raw as NSString
        if let hit = sanitizedUserCache.object(forKey: key) { return hit.value }
        let clean = BotTextSanitizer.stripContextHeader(raw)
        sanitizedUserCache.setObject(TextBox(clean), forKey: key, cost: max(32, raw.utf8.count))
        return clean
    }
}

/// 助理主会话的单条渲染模型：提前清洗一次，支持 `Equatable` 历史行隔离。
struct BotChatRowModel: Identifiable, Equatable {
    let id: String
    let entry: SessionEntry
    let displayText: String

    static func build(from entries: [SessionEntry], isMainRunning: Bool) -> [BotChatRowModel] {
        var out: [BotChatRowModel] = []
        out.reserveCapacity(entries.count)
        let lastIndex = entries.count - 1
        for (idx, entry) in entries.enumerated() {
            switch entry.kind {
            case .thought, .tool, .unknown:
                continue
            case .user:
                let clean = BotPresentationCache.userDisplayText(entry.text ?? "")
                out.append(BotChatRowModel(id: entry.id, entry: entry, displayText: clean))
            case .assistant:
                let clean = BotPresentationCache.assistantDisplayText(
                    entry.text ?? "",
                    isStreaming: isMainRunning && idx == lastIndex
                )
                guard !clean.isEmpty else { continue }
                out.append(BotChatRowModel(id: entry.id, entry: entry, displayText: clean))
            case .permission, .error, .question:
                out.append(BotChatRowModel(id: entry.id, entry: entry, displayText: entry.text ?? ""))
            }
        }
        return out
    }
}
