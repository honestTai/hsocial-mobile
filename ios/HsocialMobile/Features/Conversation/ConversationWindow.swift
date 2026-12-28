import Foundation

/// 具有稳定起始锚点的分页窗口：
/// - 首次进入会话仅展示最近 `pageSize` 条；
/// - 后续新消息追加到尾部时，**绝不从顶部淘汰已展示的历史消息**，彻底消除翻看历史时的视口跳动；
/// - 点击「显示更早的记录」时向头部扩展，并返回扩展前的首条可见 ID 供滚动协调器恢复视觉锚点。
struct ConversationWindowState: Equatable, Sendable {
    var pageSize: Int
    private(set) var anchorItemId: String?

    init(pageSize: Int = 60) {
        self.pageSize = max(1, pageSize)
        self.anchorItemId = nil
    }

    struct Slice<Item>: Equatable where Item: Equatable {
        let displayed: [Item]
        let hiddenCount: Int
        let resolvedAnchorId: String?
    }

    /// 计算当前应展示的切片（纯函数，可用于渲染阶段，不直接修改状态）。
    func slice<Item: Identifiable>(for items: [Item], keepingVisible requiredId: String? = nil) -> (displayed: [Item], hiddenCount: Int, suggestedAnchorId: String?) where Item.ID == String {
        guard !items.isEmpty else { return ([], 0, nil) }
        var start = anchorItemId.flatMap { id in items.firstIndex { $0.id == id } } ?? max(0, items.count - pageSize)
        if let requiredId, let index = items.firstIndex(where: { $0.id == requiredId }) {
            start = min(start, index)
        }
        let displayed = start == 0 ? items : Array(items[start...])
        return (displayed, start, displayed.first?.id)
    }

    mutating func pin(_ id: String) { anchorItemId = id }

    /// 首次有数据时锁定起始锚点，确保后续追加消息只往尾部增长。
    mutating func lockInitialAnchorIfNeeded<Item: Identifiable>(for items: [Item]) where Item.ID == String {
        guard !items.isEmpty else { return }
        if let anchor = anchorItemId, items.contains(where: { $0.id == anchor }) {
            return
        }
        let start = max(0, items.count - pageSize)
        anchorItemId = items[start].id
    }

    /// 向前展开 `step` 条更早记录，返回展开前的原首条 ID 以便精准恢复阅读位置。
    @discardableResult
    mutating func expandEarlier<Item: Identifiable>(in items: [Item], step: Int? = nil) -> String? where Item.ID == String {
        guard !items.isEmpty else { return nil }
        let currentStart: Int
        if let anchor = anchorItemId, let idx = items.firstIndex(where: { $0.id == anchor }) {
            currentStart = idx
        } else {
            currentStart = max(0, items.count - pageSize)
        }
        let preservedTopId = items[currentStart].id
        let nextStart = max(0, currentStart - (step ?? pageSize))
        anchorItemId = items[nextStart].id
        return preservedTopId
    }

    /// 切换对话或显式重置时回到最近一页。
    mutating func reset() {
        anchorItemId = nil
    }
}

/// 聊天时间线统一滚动状态机：把所有程序滚动收口到唯一状态机，彻底消除多重 `scrollTo` 竞争和拉回跳动。
enum ConversationScrollMode: Equatable, Sendable {
    case initialLoad
    case following
    case userDragging
    case userDecelerating
    case readingHistory
    case restoringAnchor
}

enum ConversationScrollCommand: Equatable, Sendable {
    case none
    case jumpBottomImmediate
    case followBottomCoalesced
    case scrollBottomAnimated
    case restoreTopAnchor(String)
}

struct ConversationScrollState: Equatable, Sendable {
    /// 阅读历史时，超过这个距离才显示回底按钮。
    static let detachThreshold: Double = 96
    /// 用户滑到底部附近并停稳后恢复跟随。
    static let reattachThreshold: Double = 20
    /// 流式输出期间合并程序滚动的最小间隔（秒）。
    static let streamingFollowInterval: TimeInterval = 0.085

    private(set) var mode: ConversationScrollMode = .initialLoad
    private(set) var distanceFromBottom: Double = 0
    private(set) var lastContentSignature: String = ""
    private(set) var lastProgrammaticFollowAt: TimeInterval = -10

    /// 是否应显示右下角「回到底部」悬浮按钮。
    var showsJumpToBottomButton: Bool {
        mode == .readingHistory && distanceFromBottom > Self.detachThreshold
    }

    var isFollowing: Bool {
        mode == .following || mode == .initialLoad
    }

    mutating func resetForNewConversation() {
        mode = .initialLoad
        distanceFromBottom = 0
        lastContentSignature = ""
        lastProgrammaticFollowAt = -10
    }

    /// 用户手指开始拖动滚动视图：立即冻结一切程序滚动。
    mutating func userBeganDragging() {
        mode = .userDragging
    }

    /// 用户松手进入惯性减速：仍禁止程序滚动。
    mutating func userBeganDecelerating() {
        mode = .userDecelerating
    }

    /// 只有用户的滚动结束才能重新贴底。程序定位也会产生 idle，不能打断锚点恢复。
    mutating func scrollBecameIdle(distanceFromBottom: Double) {
        guard mode == .userDragging || mode == .userDecelerating else { return }
        self.distanceFromBottom = max(0, distanceFromBottom)
        mode = self.distanceFromBottom <= Self.reattachThreshold ? .following : .readingHistory
    }

    /// 图片、步骤折叠以及键盘都可以改变距离，布局变化本身不代表用户改变了阅读位置。
    mutating func updateDistanceFromBottom(_ distance: Double, isInteracting: Bool) {
        distanceFromBottom = max(0, distance)
        if isInteracting && mode != .userDragging { userBeganDragging() }
    }

    /// 内容发生更新（首次加载 / 新消息 / 流式文本变化）时询问是否需要程序滚动。
    mutating func onContentUpdated(signature: String, hasContent: Bool, now: TimeInterval) -> ConversationScrollCommand {
        guard hasContent else { return .none }
        let changed = signature != lastContentSignature
        lastContentSignature = signature

        switch mode {
        case .initialLoad:
            mode = .following
            lastProgrammaticFollowAt = now
            return .jumpBottomImmediate
        case .following:
            guard changed else { return .none }
            if now - lastProgrammaticFollowAt >= Self.streamingFollowInterval {
                lastProgrammaticFollowAt = now
                return .followBottomCoalesced
            }
            return .none
        case .userDragging, .userDecelerating, .readingHistory, .restoringAnchor:
            return .none
        }
    }

    /// 用户明确点击发送或点击「回到底部」。
    mutating func requestExplicitJumpToBottom(now: TimeInterval) -> ConversationScrollCommand {
        mode = .following
        lastProgrammaticFollowAt = now
        return .scrollBottomAnimated
    }

    /// 可视区域因键盘弹出或审批卡出现而变矮：仅在用户原本处于跟随态时贴底。
    mutating func onViewportShrank(now: TimeInterval) -> ConversationScrollCommand {
        guard mode == .following else { return .none }
        lastProgrammaticFollowAt = now
        return .followBottomCoalesced
    }

    /// 展开更早历史消息前锁入锚点恢复态。
    mutating func beginRestoringAnchor(_ anchorId: String) -> ConversationScrollCommand {
        guard mode != .userDragging && mode != .userDecelerating else { return .none }
        mode = .restoringAnchor
        return .restoreTopAnchor(anchorId)
    }

    mutating func finishRestoringAnchor() {
        if mode == .restoringAnchor {
            mode = .readingHistory
        }
    }
}
