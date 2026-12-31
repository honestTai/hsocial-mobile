import SwiftUI
import UIKit

/// 会话顶部的子智能体协作导航条（仅在当前会话有父会话或子智能体时展示）：
/// - 子会话视角：一键回父会话 + 角色标签 + 同级子智能体快切 + 完成后「汇入父会话」；
/// - 父会话视角：始终保持单行紧凑摘要（不铺满屏幕），有进行中/少量时最多横显前 3 个高优胶囊；
///   点击「全部 / +N」弹出原生可筛选、可搜索的 Sheet 抽屉，彻底避免 10–50 个子智能体把聊天区顶出屏外。
struct SessionSubagentBar: View {
    let parentSession: SessionDigest?
    let delegateRole: String?
    let childSessions: [SessionDigest]
    let siblingSessions: [SessionDigest]
    let currentSessionId: String
    var remoteOrigin: RemoteOriginRef? = nil
    var canJumpToRemoteOrigin: Bool = false
    var onJumpToRemoteOrigin: (() -> Void)? = nil
    var remoteLinkedSessions: [RemoteLinkedSession] = []
    var onOpenRemoteSession: ((String, String?, String) -> Void)? = nil
    var workflowNodeCount: Int = 0
    var onOpenWorkflow: (() -> Void)? = nil
    let canReportToParent: Bool
    let reportingToParent: Bool
    let onOpenSession: (String) -> Void
    let onReportToParent: () -> Void

    @State private var showAllSheet = false

    private static let maxInlineCount = 3

    private var orderedChildren: [SessionDigest] {
        childSessions.sorted { lhs, rhs in
            let lp = Self.priority(lhs)
            let rp = Self.priority(rhs)
            if lp != rp { return lp < rp }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
    }

    private var runningCount: Int { childSessions.filter(\.running).count }
    private var waitingCount: Int { childSessions.filter(\.needsYou).count }
    private var hasActiveChildren: Bool { runningCount > 0 || waitingCount > 0 }
    /// 全部已完成且数量较多时，默认收成单行摘要节省手机屏空间；有进行中或数量 ≤ 3 时展示精简前 3 条快切胶囊。
    private var shouldShowInlineStrip: Bool {
        !childSessions.isEmpty && (hasActiveChildren || childSessions.count <= Self.maxInlineCount)
    }
    private var inlineChildren: [SessionDigest] {
        Array(orderedChildren.prefix(Self.maxInlineCount))
    }
    private var overflowCount: Int {
        max(0, childSessions.count - inlineChildren.count)
    }

    private static func priority(_ s: SessionDigest) -> Int {
        if s.needsYou { return 0 }
        if s.running { return 1 }
        if s.tone == .failed { return 2 }
        return 3
    }

    var body: some View {
        if parentSession != nil || remoteOrigin != nil || !childSessions.isEmpty || !remoteLinkedSessions.isEmpty || workflowNodeCount > 0 {
            VStack(alignment: .leading, spacing: 7) {
                if parentSession == nil, let origin = remoteOrigin {
                    remoteOriginRow(origin)
                }

                if let parentSession {
                    parentBreadcrumbRow(parentSession)
                }

                if !childSessions.isEmpty {
                    childSummaryHeader
                    if shouldShowInlineStrip {
                        compactChildStrip
                    }
                } else if workflowNodeCount > 0, let onOpenWorkflow {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.link)
                        Text("协作拓扑 · \(workflowNodeCount) 节点")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 4)
                        Button {
                            Haptics.tap()
                            onOpenWorkflow()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "point.3.connected.trianglepath.dotted")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("查看拓扑")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 9)
                            .frame(height: 25)
                            .background(Theme.subtle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !remoteLinkedSessions.isEmpty {
                    remoteLinkedStrip
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
            .sheet(isPresented: $showAllSheet) {
                SubagentListSheet(
                    children: orderedChildren,
                    onSelect: { id in
                        showAllSheet = false
                        onOpenSession(id)
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func remoteOriginRow(_ origin: RemoteOriginRef) -> some View {
        HStack(spacing: 7) {
            if canJumpToRemoteOrigin, let onJumpToRemoteOrigin {
                Button {
                    Haptics.tap()
                    onJumpToRemoteOrigin()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                        Image(systemName: origin.symbolName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                        Text(origin.sessionTitle?.isEmpty == false ? "来自 \(origin.hostName) · \(origin.sessionTitle!)" : "来自 \(origin.hostName)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: origin.symbolName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink3)
                    Text(origin.sessionTitle?.isEmpty == false ? "来自 \(origin.hostName) · \(origin.sessionTitle!)" : "来自设备：\(origin.hostName)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 27)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Spacer(minLength: 4)
        }
    }

    private var remoteLinkedStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(remoteLinkedSessions) { rs in
                    Button {
                        Haptics.tap()
                        onOpenRemoteSession?(rs.hostId, rs.viaHostId, rs.sessionId)
                    } label: {
                        HStack(spacing: 5) {
                            if rs.waiting {
                                Circle().fill(Theme.attentionDot).frame(width: 6, height: 6)
                            } else if rs.running {
                                Circle().fill(Theme.link).frame(width: 6, height: 6)
                            } else if rs.failed {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(Theme.danger)
                            } else {
                                Image(systemName: rs.symbolName)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Theme.ink3)
                            }
                            Text(rs.hostName)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            AgentMark(agentId: rs.agentId, size: 12)
                            Text(rs.role?.isEmpty == false ? rs.role! : rs.title)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(1)
                                .frame(maxWidth: 120, alignment: .leading)
                            if !rs.waiting && !rs.running && !rs.failed {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Theme.ink3)
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(rs.waiting ? Theme.lineControl : Theme.line, lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func parentBreadcrumbRow(_ parent: SessionDigest) -> some View {
        HStack(spacing: 7) {
            Button {
                Haptics.tap()
                onOpenSession(parent.id)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text("父会话：\(parent.title.isEmpty ? "主对话" : parent.title)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Theme.subtle, in: Capsule())
            }
            .buttonStyle(.plain)

            if let role = delegateRole, !role.isEmpty {
                Text(role)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.primaryLabel)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Theme.primaryFill, in: Capsule())
            }

            Spacer(minLength: 4)

            if siblingSessions.count > 1 {
                Menu {
                    ForEach(siblingSessions) { sib in
                        Button {
                            if sib.id != currentSessionId {
                                onOpenSession(sib.id)
                            }
                        } label: {
                            let label = sib.delegateRole?.isEmpty == false ? "\(sib.delegateRole!) · \(sib.title)" : sib.title
                            if sib.id == currentSessionId {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("\(siblingSessions.count)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    }
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Theme.subtle, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if canReportToParent {
                Button {
                    Haptics.impact()
                    onReportToParent()
                } label: {
                    HStack(spacing: 4) {
                        if reportingToParent {
                            SquareSpinner(size: 11, tint: Theme.attentionText)
                        } else {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 10))
                        }
                        Text("汇入父会话")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.attentionText)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(Theme.attentionTint, in: Capsule())
                    .overlay(Capsule().stroke(Theme.attentionRing, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .disabled(reportingToParent)
            }
        }
    }

    private var childSummaryHeader: some View {
        Button {
            Haptics.select()
            showAllSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(runningCount > 0 || waitingCount > 0 ? Theme.attentionDot : Theme.ink2)

                Text("子智能体 · \(childSessions.count) 个")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)

                if waitingCount > 0 {
                    Text("\(waitingCount) 待处理")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.attentionText)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Theme.attentionTint, in: Capsule())
                } else if runningCount > 0 {
                    HStack(spacing: 4) {
                        SquareSpinner(size: 10, tint: Theme.orange, cornerRadius: 2.8, lineWidth: 1.5)
                        Text("\(runningCount) 运行中")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.attentionText)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Theme.attentionTint, in: Capsule())
                } else {
                    Text("全部完成")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ok)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Theme.okTint, in: Capsule())
                }

                Spacer(minLength: 4)

                if let onOpenWorkflow {
                    Button {
                        Haptics.tap()
                        onOpenWorkflow()
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 10, weight: .semibold))
                            Text("拓扑")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Text("全部")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.faint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var compactChildStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(inlineChildren) { child in
                    Button {
                        Haptics.tap()
                        onOpenSession(child.id)
                    } label: {
                        HStack(spacing: 5) {
                            AgentMark(agentId: child.agentId, size: 13)
                            Text(displayName(for: child))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .frame(maxWidth: 140, alignment: .leading)
                            SubagentStatusGlyph(child: child)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 27)
                        .background(child.needsYou ? Theme.attentionTint : Theme.subtle, in: Capsule())
                        .overlay(
                            Capsule().stroke(child.needsYou ? Theme.attentionRing : Color.clear, lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if overflowCount > 0 {
                    Button {
                        Haptics.select()
                        showAllSheet = true
                    } label: {
                        Text("+\(overflowCount) 全部")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 9)
                            .frame(height: 27)
                            .background(Theme.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func displayName(for child: SessionDigest) -> String {
        if let role = child.delegateRole, !role.isEmpty {
            return role
        }
        return child.title.isEmpty ? "子智能体" : child.title
    }
}

private struct SubagentStatusGlyph: View {
    let child: SessionDigest

    var body: some View {
        if child.needsYou {
            Circle().fill(Theme.attentionDot).frame(width: 7, height: 7)
        } else if child.running {
            SquareSpinner(size: 10, tint: Theme.orange, cornerRadius: 2.8, lineWidth: 1.5)
        } else if child.tone == .failed {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Theme.danger)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Theme.ok)
        }
    }
}

/// 手机端全量子智能体列表抽屉：支持按状态筛选与关键词搜索，彻底替代原先无限拉长的内联列表。
private struct SubagentListSheet: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case active = "进行中"
        case done = "已完成"
        var id: String { rawValue }
    }

    let children: [SessionDigest]
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all
    @State private var query = ""

    private var filtered: [SessionDigest] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return children.filter { child in
            let active = child.running || child.needsYou
            switch filter {
            case .all: break
            case .active: guard active else { return false }
            case .done: guard !active else { return false }
            }
            guard !q.isEmpty else { return true }
            return child.title.lowercased().contains(q)
                || (child.delegateRole?.lowercased().contains(q) ?? false)
                || child.agentId.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("状态筛选", selection: $filter) {
                    ForEach(Filter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

                if filtered.isEmpty {
                    ContentUnavailableView("没有匹配的子智能体", systemImage: "arrow.triangle.branch")
                } else {
                    List(filtered) { child in
                        Button {
                            Haptics.tap()
                            onSelect(child.id)
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                AgentMark(agentId: child.agentId, size: 20)
                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 5) {
                                        if let role = child.delegateRole, !role.isEmpty {
                                            Text(role)
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(Theme.primaryLabel)
                                                .padding(.horizontal, 5.5)
                                                .padding(.vertical, 1.5)
                                                .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        }
                                        Text(child.title.isEmpty ? "子智能体会话" : child.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.ink)
                                            .lineLimit(1)
                                    }
                                    if !child.line.isEmpty {
                                        Text(child.line)
                                            .font(.system(size: 12))
                                            .foregroundStyle(child.needsYou ? Theme.attentionText : child.tone == .failed ? Theme.dangerText : Theme.ink3)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                                VStack(alignment: .trailing, spacing: 3) {
                                    SubagentStatusGlyph(child: child)
                                    Text(Format.relative(child.updatedAt))
                                        .font(.system(size: 10.5).monospacedDigit())
                                        .foregroundStyle(Theme.faint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("子智能体 · \(children.count) 个")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索标题或角色")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 当父会话登记了 `watch_sessions`（等待子智能体完成后自动继续）时的状态提示条。
struct SessionWatchBanner: View {
    let watch: SessionWatch
    let canCancel: Bool
    let onOpenSession: (String) -> Void
    let onCancelWatch: () -> Void
    @State private var cancelling = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: "clock.badge.checkmark")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.orange)
                Text("等待子智能体结束后自动继续")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if canCancel {
                    Button(cancelling ? "取消中…" : "取消等待") {
                        guard !cancelling else { return }
                        cancelling = true
                        Haptics.tap()
                        onCancelWatch()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                    .buttonStyle(.plain)
                    .disabled(cancelling)
                }
            }
            if !watch.sessions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(watch.sessions) { ws in
                            Button {
                                Haptics.tap()
                                onOpenSession(ws.id)
                            } label: {
                                HStack(spacing: 4) {
                                    SquareSpinner(size: 10, tint: Theme.orange, cornerRadius: 2.8, lineWidth: 1.5)
                                    Text(ws.title.isEmpty ? ws.id : ws.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 8.5)
                                .frame(height: 25)
                                .background(Theme.subtle, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}

/// 轻量消息操作条（替代 `.contextMenu` 整块长按浮起拖动）：
/// 零 `UIContextMenuInteraction`、零拖动劫持，一键复制全文或打开自由划词 Sheet。
struct MessageInlineActions: View {
    let text: String
    var alignment: HorizontalAlignment = .leading
    let onSelectText: (String) -> Void
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            if alignment == .trailing { Spacer(minLength: 0) }
            Button {
                UIPasteboard.general.string = text
                Haptics.select()
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(copied ? Theme.ok : Theme.ink3)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                Haptics.select()
                onSelectText(text)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "selection.pin.in.out")
                        .font(.system(size: 11, weight: .medium))
                    Text("选词")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Theme.ink3)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if alignment == .leading { Spacer(minLength: 0) }
        }
    }
}

/// 用户消息气泡：点击轻触切换下方「复制 / 选词」行，绝不挂 `.contextMenu` 或 `.textSelection` 导致滑动时整块浮起拖动。
struct UserMessageBubble: View {
    let text: String
    var fontSize: CGFloat = 15.5
    var lineSpacing: CGFloat = 3
    var cornerRadius: CGFloat = 20
    let onSelectText: (String) -> Void
    @State private var showActions = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(text)
                .font(.system(size: fontSize))
                .foregroundStyle(Theme.ink)
                .lineSpacing(lineSpacing)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onTapGesture {
                    Haptics.select()
                    withAnimation(.snappy(duration: 0.16)) { showActions.toggle() }
                }

            if showActions {
                MessageInlineActions(text: text, alignment: .trailing, onSelectText: onSelectText)
                    .padding(.trailing, 4)
            }
        }
    }
}

/// 命令块右上角轻巧复制按钮（替代 `.textSelection(.enabled)`，避免展开工具/审批区误触文字浮起拖动）。
struct InlineCopyMiniButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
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
        .accessibilityLabel("复制命令")
    }
}

/// 自由选取文本 Sheet（基于原生只读 `UITextView`）：替代主聊天流中的 `.textSelection(.enabled)`，
/// 彻底杜绝滑动/轻按误触发整段浮起拖动，同时需要局部划词复制时体验更精确。
struct SelectableTextSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NativeSelectableTextView(text: text)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("复制全部") {
                            UIPasteboard.general.string = text
                            Haptics.success()
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct NativeSelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.textColor = UIColor.label
        tv.backgroundColor = UIColor.systemBackground
        tv.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
    }
}
