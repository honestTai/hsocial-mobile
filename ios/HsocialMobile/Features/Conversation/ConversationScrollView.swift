import SwiftUI

/// iOS 17 坐标系测量偏好键，用于可靠计算底部哨兵相对于可视区域底部的像素距离，
/// 替代在普通 VStack 中不可靠的 `onAppear/onDisappear`。
private struct BottomAnchorMaxYKey: PreferenceKey {
    static var defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

/// 统一的防跳动聊天滚动容器（SessionDetailView 与 BotDetailView 共享）：
/// - 彻底移除 `.defaultScrollAnchor(.bottom)` 与多重竞争 `scrollTo`；
/// - iOS 18+ 使用 `onScrollGeometryChange` + `onScrollPhaseChange` 区分拖动/惯性/静止；
/// - iOS 17 使用命名坐标系实时测量距底部像素距离 + 手势拖动检测；
/// - 向上阅读历史时显示右下角轻量「回到底部」胶囊按钮。
struct ConversationScrollContainer<Content: View>: View {
    let conversationKey: String
    let hasContent: Bool
    let contentSignature: String
    let scrollToBottomToken: Int
    let restoreTopAnchorRequest: (token: Int, itemId: String)?
    let horizontalPadding: CGFloat
    let bottomPadding: CGFloat
    let onTapBackground: () -> Void
    let onRefresh: (() async -> Void)?
    @ViewBuilder let content: () -> Content

    @State private var scrollState = ConversationScrollState()
    @State private var viewportHeight: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0
    @State private var pendingScroll: Task<Void, Never>?
    @State private var legacyIdleTask: Task<Void, Never>?
    @State private var isLegacyDragging = false

    private let coordinateSpaceName = "hsocial-conversation-scroll"
    private let bottomAnchorId = "hsocial-conversation-bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                platformScrollView(proxy: proxy)
                    .scrollDismissesKeyboard(.immediately)
                    .onGeometryChange(for: CGSize.self) {
                        CGSize(width: max(0, $0.size.width), height: max(0, $0.size.height - $0.safeAreaInsets.bottom))
                    } action: { newSize in
                        let widthChanged = abs(viewportWidth - newSize.width) > 0.5
                        if widthChanged {
                            viewportWidth = newSize.width
                        }
                        let newHeight = newSize.height
                        let shrank = viewportHeight > 0 && newHeight < viewportHeight - 2
                        viewportHeight = newHeight
                        if shrank || (widthChanged && hasContent && scrollState.mode == .following) {
                            let cmd = scrollState.onViewportShrank(now: Date.timeIntervalSinceReferenceDate)
                            execute(cmd, proxy: proxy)
                        }
                    }
                    .onChange(of: conversationKey) { _, _ in
                        cancelPendingScroll()
                        isLegacyDragging = false
                        scrollState.resetForNewConversation()
                        updateContent(proxy: proxy)
                    }
                    .onChange(of: contentSignature) { _, _ in updateContent(proxy: proxy) }
                    .onChange(of: hasContent) { _, _ in updateContent(proxy: proxy) }
                    .onChange(of: scrollToBottomToken) { _, _ in
                        let cmd = scrollState.requestExplicitJumpToBottom(now: Date.timeIntervalSinceReferenceDate)
                        execute(cmd, proxy: proxy)
                    }
                    .onChange(of: restoreTopAnchorRequest?.token) { _, _ in
                        guard let anchorId = restoreTopAnchorRequest?.itemId else { return }
                        let cmd = scrollState.beginRestoringAnchor(anchorId)
                        execute(cmd, proxy: proxy)
                    }
                    .onAppear { updateContent(proxy: proxy) }
                    .onDisappear {
                        cancelPendingScroll()
                        scrollState.finishRestoringAnchor()
                        scrollState.scrollBecameIdle(distanceFromBottom: scrollState.distanceFromBottom)
                        isLegacyDragging = false
                    }

                if scrollState.showsJumpToBottomButton {
                    Button {
                        Haptics.select()
                        let cmd = scrollState.requestExplicitJumpToBottom(now: Date.timeIntervalSinceReferenceDate)
                        execute(cmd, proxy: proxy)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 11.5, weight: .bold))
                            Text("回到底部")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .glassCapsule(interactive: true)
                        .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 16)
                    .padding(.bottom, 12)
                    .accessibilityLabel("回到底部")
                }
            }
        }
    }

    @available(iOS 18.0, *)
    static func distanceFromBottom(for geo: ScrollGeometry) -> Double {
        // `visibleRect.size` 包含底部 safeAreaInset（例如底栏输入区与键盘），
        // 必须把 `contentInsets.bottom` 计入底部边界，否则向上拖动低于输入栏高度时会被误判为“贴底”并拉回，
        // 且流式输出前 160pt 也会因误判为 0 而被输入栏遮住后突然跳动。
        let bottomEdge = geo.contentSize.height + geo.contentInsets.bottom
        return max(0, Double(bottomEdge - geo.visibleRect.maxY))
    }

    @ViewBuilder
    private func platformScrollView(proxy: ScrollViewProxy) -> some View {
        if #available(iOS 18.0, *) {
            baseScrollView
                .onScrollPhaseChange { _, newPhase, context in
                    switch newPhase {
                    case .interacting, .tracking:
                        cancelPendingScroll()
                        scrollState.userBeganDragging()
                    case .decelerating:
                        cancelPendingScroll()
                        scrollState.userBeganDecelerating()
                    case .idle:
                        scrollState.scrollBecameIdle(distanceFromBottom: Self.distanceFromBottom(for: context.geometry))
                    case .animating:
                        break
                    @unknown default:
                        break
                    }
                }
                .onScrollGeometryChange(for: Double.self) { geo in
                    // 精确停靠距离由 idle 提供；此处按阈值量化为 4 档，避免拖动过程逐像素触发 SwiftUI 视图重绘。
                    let d = Self.distanceFromBottom(for: geo)
                    if d <= 1 { return 0 }
                    if d <= ConversationScrollState.reattachThreshold { return 2 }
                    if d <= ConversationScrollState.detachThreshold { return ConversationScrollState.reattachThreshold + 1 }
                    return ConversationScrollState.detachThreshold + 1
                } action: { _, distance in
                    scrollState.updateDistanceFromBottom(distance, isInteracting: false)
                }
        } else {
            baseScrollView
                .coordinateSpace(name: coordinateSpaceName)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { _ in
                            if !isLegacyDragging {
                                isLegacyDragging = true
                                cancelPendingScroll()
                                scrollState.userBeganDragging()
                            }
                        }
                        .onEnded { _ in
                            isLegacyDragging = false
                            scrollState.userBeganDecelerating()
                            scheduleLegacyIdle()
                        }
                )
                .onPreferenceChange(BottomAnchorMaxYKey.self) { bottomMaxY in
                    guard let bottomMaxY, viewportHeight > 0 else { return }
                    let distance = max(0, Double(bottomMaxY - viewportHeight))
                    scrollState.updateDistanceFromBottom(distance, isInteracting: isLegacyDragging)
                    if scrollState.mode == .userDecelerating { scheduleLegacyIdle() }
                }
        }
    }

    @ViewBuilder
    private var baseScrollView: some View {
        let clampedViewport = viewportWidth > 0 ? viewportWidth : nil
        let innerWidth = clampedViewport.map { max(0, $0 - horizontalPadding * 2) }
        let sv = ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                content()
                bottomSentinel
            }
            .frame(width: innerWidth, alignment: .topLeading)
            .frame(maxWidth: innerWidth == nil ? .infinity : nil, alignment: .topLeading)
            .padding(.horizontal, horizontalPadding)
            .padding(.top, 8)
            .frame(width: clampedViewport, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded(onTapBackground))
        }
        if let onRefresh {
            sv.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .refreshable { await onRefresh() }
        } else {
            sv.scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        }
    }

    private var bottomSentinel: some View {
        Color.clear
            // 贴底锚点必须包含尾部留白，否则手动滑到底后下一次跟随会反向移动这段距离。
            .frame(height: 10 + bottomPadding)
            .id(bottomAnchorId)
            .background {
                if #unavailable(iOS 18.0) {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: BottomAnchorMaxYKey.self,
                            value: geo.frame(in: .named(coordinateSpaceName)).maxY
                        )
                    }
                }
            }
    }

    private func cancelPendingScroll() {
        pendingScroll?.cancel()
        pendingScroll = nil
        legacyIdleTask?.cancel()
        legacyIdleTask = nil
    }

    // iOS 17 松手后还有惯性，等底部坐标停止变化再决定是否跟随。
    private func scheduleLegacyIdle() {
        legacyIdleTask?.cancel()
        legacyIdleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, scrollState.mode == .userDecelerating else { return }
            scrollState.scrollBecameIdle(distanceFromBottom: scrollState.distanceFromBottom)
        }
    }

    private func updateContent(proxy: ScrollViewProxy) {
        let changed = scrollState.lastContentSignature != contentSignature
        let command = scrollState.onContentUpdated(
            signature: contentSignature, hasContent: hasContent, now: Date.timeIntervalSinceReferenceDate
        )
        if hasContent && changed && command == .none && scrollState.mode == .following && pendingScroll == nil {
            // 最后一帧恰好落在节流区间也要贴底。已排队的任务会读取最新布局。
            execute(.followBottomCoalesced, proxy: proxy)
        } else {
            execute(command, proxy: proxy)
        }
    }

    private func execute(_ command: ConversationScrollCommand, proxy: ScrollViewProxy) {
        guard command != .none else { return }
        if command == .followBottomCoalesced && pendingScroll != nil { return }
        cancelPendingScroll()
        switch command {
        case .none:
            break
        case .jumpBottomImmediate, .followBottomCoalesced:
            pendingScroll = Task { @MainActor in
                if command == .followBottomCoalesced {
                    try? await Task.sleep(for: .seconds(ConversationScrollState.streamingFollowInterval))
                } else {
                    await Task.yield()
                }
                guard !Task.isCancelled, scrollState.mode == .following else { return }
                pendingScroll = nil
                // 文本变化但没有新增行时，避免重发 scrollTo 干扰刚开始的手势。
                if command == .followBottomCoalesced && scrollState.distanceFromBottom <= 1 { return }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { proxy.scrollTo(bottomAnchorId, anchor: .bottom) }
            }
        case .scrollBottomAnimated:
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(bottomAnchorId, anchor: .bottom)
            }
        case .restoreTopAnchor(let itemId):
            pendingScroll = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled, scrollState.mode == .restoringAnchor else { return }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) { proxy.scrollTo(itemId, anchor: .top) }
                scrollState.finishRestoringAnchor()
                pendingScroll = nil
            }
        }
    }
}
