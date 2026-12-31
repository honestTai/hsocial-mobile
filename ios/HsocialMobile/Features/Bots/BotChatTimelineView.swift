import SwiftUI

/// 助理主对话时间线（从 `BotDetailView` 抽离，彻底隔离输入框草稿、焦点与检查器表单状态）：
/// - 复用共享 `ConversationScrollContainer` + `ConversationWindowState`，消除跳动与顶部淘汰；
/// - 每条历史气泡通过 `BotEntryRowView: Equatable` 隔离开销，仅流式末条随增量更新。
struct BotChatTimelineView<EmptyStage: View, FooterCards: View>: View {
    let conversationKey: String
    let rows: [BotChatRowModel]
    let isMainRunning: Bool
    let runningToolTitle: String?
    let scrollToBottomToken: Int
    let canConfirmWrites: Bool
    let effectiveMainSessionId: String?
    let onTapBackground: () -> Void
    let onRefresh: () async -> Void
    let onOpenFile: (String, String) -> Void
    let onRespondPermission: (String, SessionEntry, String) -> Void
    @ViewBuilder let emptyStage: () -> EmptyStage
    @ViewBuilder let footerCards: () -> FooterCards

    @State private var window = ConversationWindowState(pageSize: 30)
    @State private var restoreTopAnchorRequest: (token: Int, itemId: String)?
    @State private var restoreToken = 0
    @State private var freeSelectText: String?

    var body: some View {
        let sliced = window.slice(for: rows)
        let displayed = sliced.displayed
        let hiddenCount = sliced.hiddenCount
        let lastRow = displayed.last
        let signature = "\(conversationKey)|\(rows.count)|\(lastRow?.id ?? "")|\(lastRow?.displayText.utf8.count ?? 0)|\(isMainRunning)"

        ConversationScrollContainer(
            conversationKey: conversationKey,
            hasContent: !rows.isEmpty,
            contentSignature: signature,
            scrollToBottomToken: scrollToBottomToken,
            restoreTopAnchorRequest: restoreTopAnchorRequest,
            horizontalPadding: 16,
            bottomPadding: 14,
            onTapBackground: onTapBackground,
            onRefresh: onRefresh
        ) {
            if rows.isEmpty {
                emptyStage()
            } else {
                if hiddenCount > 0 {
                    Button {
                        Haptics.select()
                        if let preservedId = window.expandEarlier(in: rows, step: 40) {
                            restoreToken &+= 1
                            restoreTopAnchorRequest = (restoreToken, preservedId)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle")
                                .font(.system(size: 13))
                            Text("显示更早的 \(hiddenCount) 条记录")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 4)
                }

                let lastIndex = displayed.count - 1
                ForEach(Array(displayed.enumerated()), id: \.element.id) { idx, row in
                    BotEntryRowView(
                        row: row,
                        isStreaming: isMainRunning && idx == lastIndex,
                        canConfirmWrites: canConfirmWrites,
                        effectiveMainSessionId: effectiveMainSessionId,
                        onOpenFile: onOpenFile,
                        onRespondPermission: onRespondPermission,
                        onSelectText: { text in freeSelectText = text }
                    )
                    .equatable()
                    .id(row.id)
                }

                if isMainRunning {
                    HStack(spacing: 8) {
                        SquareSpinner(size: 11, tint: Theme.ink3, cornerRadius: 2.8, lineWidth: 1.5)
                        Text(runningToolTitle?.isEmpty == false ? "正在执行：\(runningToolTitle!)…" : "思考中…")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink3)
                    }
                    .padding(.vertical, 4)
                    .id("typing-indicator")
                }
            }

            footerCards()
        }
        .onChange(of: conversationKey) { _, _ in
            window.reset()
            restoreTopAnchorRequest = nil
        }
        .onChange(of: rows.count) { _, _ in
            if !rows.isEmpty {
                window.lockInitialAnchorIfNeeded(for: rows)
            }
        }
        .onAppear {
            if !rows.isEmpty {
                window.lockInitialAnchorIfNeeded(for: rows)
            }
        }
        .sheet(isPresented: Binding(get: { freeSelectText != nil }, set: { if !$0 { freeSelectText = nil } })) {
            if let text = freeSelectText {
                SelectableTextSheet(title: "选择文本", text: text)
            }
        }
    }
}

private struct BotEntryRowView: View, Equatable {
    let row: BotChatRowModel
    let isStreaming: Bool
    let canConfirmWrites: Bool
    let effectiveMainSessionId: String?
    let onOpenFile: (String, String) -> Void
    let onRespondPermission: (String, SessionEntry, String) -> Void
    let onSelectText: (String) -> Void

    static func == (lhs: BotEntryRowView, rhs: BotEntryRowView) -> Bool {
        lhs.row == rhs.row
            && lhs.isStreaming == rhs.isStreaming
            && lhs.canConfirmWrites == rhs.canConfirmWrites
            && lhs.effectiveMainSessionId == rhs.effectiveMainSessionId
    }

    var body: some View {
        let entry = row.entry
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 44)
                VStack(alignment: .trailing, spacing: 4) {
                    AttachedFileNames(entry: entry)
                    if !row.displayText.isEmpty {
                        UserMessageBubble(
                            text: row.displayText,
                            fontSize: 15,
                            lineSpacing: 2.5,
                            cornerRadius: 18,
                            onSelectText: onSelectText
                        )
                    }
                }
            }

        case .assistant:
            if !row.displayText.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    MarkdownText(text: row.displayText, isStreaming: isStreaming)
                        .equatable()
                    if !isStreaming {
                        ArtifactPreviewLinks(text: row.displayText, onOpenFile: onOpenFile)
                            .equatable()
                        MessageInlineActions(text: row.displayText, onSelectText: onSelectText)
                    }
                }
            }

        case .permission:
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(Theme.attentionDot)
                    Text("请求确认操作")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                }
                if let cmd = entry.command, !cmd.isEmpty {
                    Text(cmd)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.ink2)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if entry.status == "pending" && entry.localOnly == true {
                    Label("请在执行电脑上确认", systemImage: "desktopcomputer")
                        .font(.footnote).foregroundStyle(Theme.attentionText)
                } else if entry.status == "pending", let sid = effectiveMainSessionId {
                    HStack(spacing: 8) {
                        Button("允许一次") {
                            onRespondPermission(sid, entry, "allow_once")
                        }
                        .buttonStyle(PrimaryTintButtonStyle(height: 32, radius: 10))
                        .disabled(!canConfirmWrites)
                        .frame(maxWidth: .infinity)
                        Button("拒绝") {
                            onRespondPermission(sid, entry, "reject")
                        }
                        .buttonStyle(QuietButtonStyle(height: 32, radius: 10))
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    Text(entry.status == "approved" ? "已授权执行" : "已拒绝 / 已取消")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                }
            }
            .surfaceCard(radius: 15, padding: 13)

        case .error:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(Theme.danger)
                Text(entry.text ?? "发生错误")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dangerText)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        default:
            EmptyView()
        }
    }
}
