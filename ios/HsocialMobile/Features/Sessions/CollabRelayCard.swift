import SwiftUI

struct RemoteLinkedSession: Identifiable, Hashable {
    let hostId: String
    let viaHostId: String?
    let hostName: String
    let platform: String?
    let headless: Bool?
    let sessionId: String
    let title: String
    let agentId: String
    let role: String?
    let running: Bool
    let waiting: Bool
    let failed: Bool
    let updatedAt: String

    var id: String { "\(hostId):\(sessionId)" }
    var symbolName: String {
        CollabHostRef(hostId: hostId, hostName: hostName, platform: platform, headless: headless).symbolName
    }
}

// MARK: - Semantic Tool Runtime Brand Tiles & Orbital Loading Arc

enum ToolRuntimeKind: Equatable {
    case python, typescript, node, rust, swift, go, git, docker, mcp, browser, shell

    static func detect(title: String?, command: String?, category: String? = nil) -> ToolRuntimeKind {
        let raw = "\(title ?? "") \(command ?? "")".lowercased()
        if raw.contains("browser") || raw.contains("playwright") || raw.contains("web_search") || raw.contains("web_fetch") || raw.contains("navigate") {
            return .browser
        }
        if category == "mcp" || raw.contains("mcp__") || raw.contains("device_") || raw.contains("workbench_agents") {
            if raw.contains("python") || raw.contains(".py") { return .python }
            return .mcp
        }
        if raw.contains("python") || raw.contains("pytest") || raw.contains("pip ") || raw.contains("pip3") || raw.contains("uv ") || raw.contains(".py") {
            return .python
        }
        if raw.contains("git ") || raw.contains("gh ") { return .git }
        if raw.contains("docker") || raw.contains("kubectl") || raw.contains("podman") { return .docker }
        if raw.contains("cargo") || raw.contains("rustc") || raw.contains(".rs") { return .rust }
        if raw.contains("swift") || raw.contains("xcodebuild") || raw.contains("simctl") { return .swift }
        if raw.contains("go test") || raw.contains("go build") || raw.contains("go run") || raw.contains(".go") { return .go }
        if raw.contains("tsc") || raw.contains("vite") || raw.contains("eslint") || raw.contains(".tsx") || raw.contains(".ts") {
            return .typescript
        }
        if raw.contains("node ") || raw.contains("npm ") || raw.contains("pnpm ") || raw.contains("npx ") || raw.contains("vitest") || raw.contains("yarn ") {
            return .node
        }
        return .shell
    }

    var verbLabel: String {
        switch self {
        case .python: return "运行 Python"
        case .typescript: return "前端构建"
        case .node: return "运行 Node"
        case .rust: return "运行 Cargo"
        case .swift: return "运行 Swift"
        case .go: return "运行 Go"
        case .git: return "Git 操作"
        case .docker: return "容器命令"
        case .mcp: return "调用工具"
        case .browser: return "浏览网页"
        case .shell: return "运行脚本"
        }
    }

    var ringColors: (Color, Color) {
        switch self {
        case .python: return (Color(hex: 0x3776AB), Color(hex: 0xFFD43B))
        case .typescript: return (Color(hex: 0x3178C6), Color(hex: 0x60A5FA))
        case .node: return (Color(hex: 0x5FA04E), Color(hex: 0x86EFAC))
        case .rust: return (Color(hex: 0xCE422B), Color(hex: 0xF59E0B))
        case .swift: return (Color(hex: 0xF05138), Color(hex: 0xFB923C))
        case .go: return (Color(hex: 0x00ADD8), Color(hex: 0x38BDF8))
        case .git: return (Color(hex: 0xF05032), Color(hex: 0xFB923C))
        case .docker: return (Color(hex: 0x2496ED), Color(hex: 0x60A5FA))
        case .mcp: return (Color(hex: 0x6D5EF6), Color(hex: 0xA78BFA))
        case .browser: return (Theme.link, Color(hex: 0x38BDF8))
        case .shell: return (Theme.ink3, Theme.faint)
        }
    }
}

/// 光学统一 24pt 语义品牌底块：识别 Python / TS / Node / Rust / Git / Docker / MCP 等生态标，
/// 仅在 `loading == true` 且未开启减弱动效时挂载贴边微弧旋转（空闲零动画开销）。
struct ToolRuntimeTile: View, Equatable {
    let runtime: ToolRuntimeKind
    var loading: Bool = false
    var failed: Bool = false
    var size: CGFloat = 24

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (lhs: ToolRuntimeTile, rhs: ToolRuntimeTile) -> Bool {
        lhs.runtime == rhs.runtime && lhs.loading == rhs.loading && lhs.failed == rhs.failed && lhs.size == rhs.size
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(failed ? Theme.dangerTint : Theme.subtle)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                        .stroke(failed ? Theme.dangerBorder : Theme.lineSubtle, lineWidth: 0.5)
                )

            if loading && !failed && !reduceMotion {
                OrbitalMicroArc(colorA: runtime.ringColors.0, colorB: runtime.ringColors.1)
                    .frame(width: size + 4, height: size + 4)
            }

            if failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(Theme.danger)
            } else {
                runtimeGlyph
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private var runtimeGlyph: some View {
        switch runtime {
        case .python:
            // Two-tone Python interlocking mark
            ZStack {
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .fill(Color(hex: 0x3776AB))
                    .frame(width: 8.5, height: 6.5)
                    .offset(x: -1.6, y: -2.4)
                RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                    .fill(Color(hex: 0xFFD43B))
                    .frame(width: 8.5, height: 6.5)
                    .offset(x: 1.6, y: 2.4)
                Circle().fill(.white).frame(width: 1.8, height: 1.8).offset(x: -3.2, y: -3.6)
                Circle().fill(.white).frame(width: 1.8, height: 1.8).offset(x: 3.2, y: 3.6)
            }
        case .typescript:
            Text("TS")
                .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 14.5, height: 14.5)
                .background(Color(hex: 0x3178C6), in: RoundedRectangle(cornerRadius: 3.2, style: .continuous))
        case .node:
            Image(systemName: "hexagon.fill")
                .font(.system(size: 13))
                .foregroundStyle(Color(hex: 0x5FA04E))
                .overlay(
                    Text("N")
                        .font(.system(size: 7.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                )
        case .rust:
            Image(systemName: "gearshape.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(hex: 0xCE422B))
        case .swift:
            Image(systemName: "swift")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0xF05138))
        case .go:
            Text("Go")
                .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 15.5, height: 12.5)
                .background(Color(hex: 0x00ADD8), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        case .git:
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(Color(hex: 0xF05032))
        case .docker:
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(hex: 0x2496ED))
        case .mcp:
            Image(systemName: "cube.transparent")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0x6D5EF6))
        case .browser:
            Image(systemName: "globe")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.link)
        case .shell:
            Image(systemName: "terminal")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.ink2)
        }
    }
}

/// 轻量贴边旋转微弧（纯 rotationEffect，30fps Canvas 零布局重排）。
private struct OrbitalMicroArc: View {
    let colorA: Color
    let colorB: Color
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.0, to: 0.34)
            .stroke(
                AngularGradient(
                    gradient: Gradient(colors: [colorA.opacity(0), colorA, colorB]),
                    center: .center,
                    startAngle: .degrees(0),
                    endAngle: .degrees(125)
                ),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
            )
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
    }
}

/// 极细 1.5pt 底部流光边线（仅运行态挂载，纯 offset 位移，零重排）。
struct SubtleBottomShimmer: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        GeometryReader { geo in
            if !reduceMotion {
                LinearGradient(
                    colors: [.clear, color.opacity(0.45), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: max(60, geo.size.width * 0.48), height: 1.5)
                .offset(x: sweep ? geo.size.width * 1.05 : -geo.size.width * 0.55)
                .onAppear {
                    withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: false)) {
                        sweep = true
                    }
                }
            }
        }
        .frame(height: 1.5)
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - Fiber-Optic Comet Conduit

/// 极简纤细光尾彗星连线（无大色块；空闲态自动停止动画零功耗）。
struct CollabSignalConduit: View {
    let isDevice: Bool
    let direction: String
    let status: String
    var waiting: Bool = false
    var width: CGFloat = 42

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var accent: Color { isDevice ? Theme.link : Theme.orange }

    var body: some View {
        HStack(spacing: 4.5) {
            if status == "running" && !waiting && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    let phase = (t * 0.62).truncatingRemainder(dividingBy: 1.0)
                    cometCanvas(progress: mappedProgress(phase))
                }
                .frame(width: width, height: 10)
            } else {
                Capsule()
                    .fill(status == "error" ? Theme.dangerBorder : Theme.line)
                    .frame(width: width - 16, height: 1.5)
                if waiting {
                    Text("!")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Theme.warning)
                        .frame(width: 14, height: 14)
                        .background(Theme.warningTint, in: Circle())
                } else if status == "error" {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.danger)
                } else if status == "done" {
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Theme.ok)
                        .frame(width: 14, height: 14)
                        .background(Theme.okTint, in: Circle())
                } else {
                    Circle().fill(accent).frame(width: 5.5, height: 5.5)
                }
            }
        }
    }

    private func mappedProgress(_ p: Double) -> CGFloat {
        if direction == "inbound" { return CGFloat(1.0 - p) }
        if direction == "sync" {
            let tri = p < 0.5 ? p * 2.0 : (1.0 - p) * 2.0
            return CGFloat(tri)
        }
        return CGFloat(p)
    }

    private func cometCanvas(progress: CGFloat) -> some View {
        Canvas { ctx, size in
            let midY = size.height / 2
            let track = Path(roundedRect: CGRect(x: 0, y: midY - 0.75, width: size.width, height: 1.5), cornerRadius: 0.75)
            ctx.fill(track, with: .color(Theme.line))

            let tailLen = min(18, size.width * 0.45)
            let headX = progress * size.width
            let startX = direction == "inbound" ? headX : max(0, headX - tailLen)
            let endX = direction == "inbound" ? min(size.width, headX + tailLen) : headX
            if endX > startX {
                let tailRect = CGRect(x: startX, y: midY - 0.85, width: endX - startX, height: 1.7)
                let colors: [Color] = direction == "inbound" ? [accent.opacity(0.75), .clear] : [.clear, accent.opacity(0.75)]
                ctx.fill(
                    Path(roundedRect: tailRect, cornerRadius: 0.85),
                    with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: tailRect.minX, y: midY), endPoint: CGPoint(x: tailRect.maxX, y: midY))
                )
            }
            let headRect = CGRect(x: headX - 2.4, y: midY - 2.4, width: 4.8, height: 4.8)
            ctx.fill(Path(ellipseIn: headRect), with: .color(accent))
        }
    }
}

// MARK: - Lifecycle Merge & Parent-Child Tree Group

/// 合并同一目标会话的 start_session / send_message / get_session，避免重复堆叠多张大卡。
func mergeCollabEntries(_ entries: [SessionEntry], snapshots: [String: ResolvedCollabSnapshot]) -> [CollabMeta] {
    var order: [String] = []
    var buckets: [String: [CollabMeta]] = [:]

    for entry in entries {
        guard let c = entry.collab, c.isRichAction else { continue }
        let snap = snapshots[c.id]
        let sid = snap?.sessionId ?? c.targetSessionId
        let hostKey = c.isDevice ? (snap?.targetHostId ?? c.targetHost?.hostId ?? "remote") : "local"
        let key: String
        if let sid, !sid.isEmpty {
            key = "\(c.scope):\(hostKey):session:\(sid)"
        } else if let label = (c.role ?? c.targetTitle)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            key = "\(c.scope):\(hostKey):label:\(label.lowercased())"
        } else {
            key = "\(c.scope):\(hostKey):\(c.id)"
        }
        if buckets[key] == nil {
            order.append(key)
            buckets[key] = []
        }
        buckets[key]?.append(c)
    }

    return order.compactMap { key in
        guard let group = buckets[key], !group.isEmpty else { return nil }
        var lead = group.last(where: { $0.isRunning }) ?? group.last!
        for ev in group {
            if (lead.role ?? "").isEmpty, let r = ev.role, !r.isEmpty { lead.role = r }
            if (lead.targetTitle ?? "").isEmpty, let t = ev.targetTitle, !t.isEmpty { lead.targetTitle = t }
            if (lead.targetAgentId ?? "").isEmpty, let a = ev.targetAgentId, !a.isEmpty { lead.targetAgentId = a }
            if (lead.targetSessionId ?? "").isEmpty, let s = ev.targetSessionId, !s.isEmpty { lead.targetSessionId = s }
            if lead.targetHost == nil, let h = ev.targetHost { lead.targetHost = h }
            if (lead.sourceAgentId ?? "").isEmpty, let sa = ev.sourceAgentId, !sa.isEmpty { lead.sourceAgentId = sa }
        }
        return lead
    }
}

/// 统一纯白/暗面细描边协作容器：单目标单行展示，多目标自动呈现清晰的「父节点 → 缩进子分支」树形层级。
struct CollabRelayGroup: View, Equatable {
    let entries: [SessionEntry]
    let collabSnapshots: [String: ResolvedCollabSnapshot]
    let onJump: (CollabMeta) -> Void
    let onOpenWatchTarget: (CollabTargetRef) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries == rhs.entries && lhs.collabSnapshots == rhs.collabSnapshots
    }

    private var merged: [CollabMeta] { mergeCollabEntries(entries, snapshots: collabSnapshots) }

    var body: some View {
        let items = merged
        if items.count == 1, let collab = items.first {
            let snap = collabSnapshots[collab.id]
            CollabRelayCard(
                collab: collab,
                resolvedSessionId: snap?.sessionId ?? collab.targetSessionId,
                resolvedTitle: snap?.title ?? collab.targetTitle,
                resolvedAgentId: snap?.agentId ?? collab.targetAgentId,
                liveRunning: snap?.liveRunning ?? collab.isRunning,
                canJump: snap?.canJump ?? false,
                jumpLabel: snap?.jumpLabel,
                onJump: { onJump(collab) },
                onOpenWatchTarget: onOpenWatchTarget
            )
            .equatable()
        } else if items.count > 1, let first = items.first {
            let isDeviceGroup = items.allSatisfy(\.isDevice)
            let parentLabel = isDeviceGroup ? first.sourceHost.hostName : CollabMeta.shortAgentName(first.sourceAgentId)
            let runningCount = items.filter(\.isRunning).count

            VStack(alignment: .leading, spacing: 0) {
                // Explicit Parent Tree Header
                HStack(spacing: 6) {
                    if isDeviceGroup {
                        Image(systemName: first.sourceHost.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.ink2)
                    } else {
                        AgentMark(agentId: first.sourceAgentId ?? "codex", size: 13.5)
                    }
                    Text(parentLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                    Text(isDeviceGroup ? "跨设备并行 · \(items.count) 项" : "并行委派 · \(items.count) 个子智能体")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if runningCount > 0 {
                        HStack(spacing: 4) {
                            TypingDots(dotSize: 2.5)
                            Text("\(runningCount) 运行中")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.ink3)
                        }
                    } else {
                        Text("全部完成")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.faint)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.subtle.opacity(0.65))

                ForEach(Array(items.enumerated()), id: \.element.id) { idx, collab in
                    Divider().overlay(Theme.lineSubtle)
                    let snap = collabSnapshots[collab.id]
                    CollabRelayCard(
                        collab: collab,
                        resolvedSessionId: snap?.sessionId ?? collab.targetSessionId,
                        resolvedTitle: snap?.title ?? collab.targetTitle,
                        resolvedAgentId: snap?.agentId ?? collab.targetAgentId,
                        liveRunning: snap?.liveRunning ?? collab.isRunning,
                        canJump: snap?.canJump ?? false,
                        jumpLabel: snap?.jumpLabel,
                        embedded: true,
                        treeChild: true,
                        isLastChild: idx == items.count - 1,
                        onJump: { onJump(collab) },
                        onOpenWatchTarget: onOpenWatchTarget
                    )
                    .equatable()
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// 极简克制流式协作卡（纯白/暗面细描边，无大块橙/蓝底与盒套盒）。
struct CollabRelayCard: View, Equatable {
    let collab: CollabMeta
    let resolvedSessionId: String?
    let resolvedTitle: String?
    let resolvedAgentId: String?
    let liveRunning: Bool
    let canJump: Bool
    let jumpLabel: String?
    var embedded: Bool = false
    var treeChild: Bool = false
    var isLastChild: Bool = false
    let onJump: () -> Void
    let onOpenWatchTarget: (CollabTargetRef) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collab == rhs.collab
            && lhs.resolvedSessionId == rhs.resolvedSessionId
            && lhs.resolvedTitle == rhs.resolvedTitle
            && lhs.resolvedAgentId == rhs.resolvedAgentId
            && lhs.liveRunning == rhs.liveRunning
            && lhs.canJump == rhs.canJump
            && lhs.jumpLabel == rhs.jumpLabel
            && lhs.embedded == rhs.embedded
            && lhs.treeChild == rhs.treeChild
            && lhs.isLastChild == rhs.isLastChild
    }

    private var sourceLabel: String {
        collab.isDevice ? collab.sourceHost.hostName : CollabMeta.shortAgentName(collab.sourceAgentId)
    }

    private var targetPrimary: String {
        if collab.isDevice { return collab.targetHost?.hostName ?? "远端设备" }
        if let aid = resolvedAgentId, !aid.isEmpty { return CollabMeta.shortAgentName(aid) }
        if let role = collab.role, !role.isEmpty { return role }
        return resolvedTitle ?? "子智能体"
    }

    private var detailSegment: String? {
        if collab.isError, let err = collab.error, !err.isEmpty { return err }
        if collab.action == "send_attachment", let summary = collab.summary, !summary.isEmpty {
            return "文件 · \(summary)"
        }
        var parts: [String] = []
        let topic: String? = {
            if collab.isDevice { return collab.role ?? resolvedTitle ?? collab.summary }
            if let r = collab.role, !r.isEmpty, r != targetPrimary { return r }
            if let t = resolvedTitle, !t.isEmpty, t != targetPrimary { return t }
            return collab.summary
        }()
        if let topic, !topic.isEmpty { parts.append(topic) }
        if collab.isRunning {
            if parts.isEmpty { parts.append(collab.actionLabel) }
        } else if collab.action == "get_session" {
            parts.append("已收回结论")
        } else if parts.isEmpty {
            parts.append(collab.actionLabel)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var effectiveJumpLabel: String? {
        guard canJump else { return nil }
        if let jumpLabel, !jumpLabel.isEmpty {
            return collab.isRunning ? jumpLabel : (embedded ? "查看" : (collab.isDevice ? "前往查看" : "查看子会话"))
        }
        return collab.isRunning ? (collab.isDevice ? "前往查看" : "实时查看") : (embedded ? "查看" : "查看子会话")
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if treeChild {
                    // Explicit L-branch hairline connector showing Parent -> Child hierarchy
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.faint)
                        .frame(width: 14)
                } else {
                    HStack(spacing: 4.5) {
                        if collab.isDevice {
                            Image(systemName: collab.sourceHost.symbolName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.ink2)
                        } else {
                            AgentMark(agentId: collab.sourceAgentId ?? "codex", size: 13.5)
                        }
                        Text(sourceLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: 102, alignment: .leading)
                }

                CollabSignalConduit(
                    isDevice: collab.isDevice,
                    direction: collab.direction,
                    status: collab.status,
                    width: treeChild ? 30 : 36
                )

                HStack(spacing: 4.5) {
                    if collab.isDevice {
                        Image(systemName: collab.targetHost?.symbolName ?? "desktopcomputer")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                    } else {
                        AgentMark(agentId: resolvedAgentId ?? "codex", size: 13.5)
                    }
                    Text(targetPrimary)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(collab.isError ? Theme.dangerText : Theme.ink)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if collab.isRunning {
                    HStack(spacing: 4) {
                        TypingDots(dotSize: 2.3)
                        CollabElapsedBadge(startedAt: collab.startedAt)
                    }
                } else if let dur = collab.formattedDuration {
                    Text(dur)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.faint)
                }
            }

            HStack(spacing: 8) {
                if let detail = detailSegment {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(collab.isError ? Theme.dangerText : Theme.ink3)
                        .lineLimit(2)
                        .padding(.leading, treeChild ? 20 : 0)
                }
                Spacer(minLength: 6)

                if let label = effectiveJumpLabel {
                    Button {
                        Haptics.tap()
                        onJump()
                    } label: {
                        HStack(spacing: 3) {
                            Text(label)
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(collab.isRunning ? Theme.ink : Theme.ink2)
                        .padding(.horizontal, collab.isRunning ? 9 : 4)
                        .frame(height: 25)
                        .background(
                            collab.isRunning ? Theme.subtle : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                } else if collab.isRunning && collab.isDevice && collab.action == "start_session" && resolvedSessionId == nil {
                    Text("建立中…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink3)
                }
            }

            if let targets = collab.targets, !targets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(targets) { tgt in
                            Button {
                                Haptics.tap()
                                onOpenWatchTarget(tgt)
                            } label: {
                                HStack(spacing: 4) {
                                    if let aid = tgt.agentId { AgentMark(agentId: aid, size: 11) }
                                    Text(tgt.title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink3)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 24)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) {
            if collab.isRunning {
                SubtleBottomShimmer(color: collab.isDevice ? Theme.link : Theme.orange)
            }
        }

        if embedded {
            content
        } else {
            content
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(collab.isError ? Theme.dangerBorder : Theme.line, lineWidth: 0.6)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// 轻量化单行跨设备探测条。
struct CollabProbePill: View, Equatable {
    let collab: CollabMeta

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(collab.isError ? Theme.danger : collab.isRunning ? Theme.link : Theme.ink3)
            Text(collab.sourceHost.hostName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink2)
                .lineLimit(1)
            if let tgt = collab.targetHost {
                Text("→")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.faint)
                Text(tgt.hostName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
            }
            Text(collab.actionLabel)
                .font(.system(size: 12))
                .foregroundStyle(collab.isError ? Theme.dangerText : Theme.ink3)
                .lineLimit(1)
            Spacer(minLength: 4)
            if collab.isRunning {
                TypingDots(dotSize: 2.4)
            } else if let dur = collab.formattedDuration {
                Text(dur)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.vertical, 2)
    }
}

/// 输入栏上方的极简实时协作状态条（纯白/暗面细描边 + 纤细彗星微流光）。
struct CollabLiveDock: View {
    let collab: CollabMeta
    let parallelCount: Int
    let resolvedTitle: String?
    let resolvedAgentId: String?
    let canJump: Bool
    let jumpLabel: String
    let onJump: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            if collab.isDevice {
                Image(systemName: collab.sourceHost.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink2)
            } else {
                AgentMark(agentId: collab.sourceAgentId ?? "codex", size: 13)
            }

            CollabSignalConduit(
                isDevice: collab.isDevice,
                direction: collab.direction,
                status: "running",
                width: 28
            )

            if collab.isDevice {
                Image(systemName: collab.targetHost?.symbolName ?? "desktopcomputer")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink2)
            } else {
                AgentMark(agentId: resolvedAgentId ?? "codex", size: 13)
            }

            Text(primaryLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)

            if parallelCount > 1 {
                Text("+\(parallelCount - 1)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Theme.subtle, in: Capsule())
            }

            Spacer(minLength: 4)

            TypingDots(dotSize: 2.3)
            CollabElapsedBadge(startedAt: collab.startedAt)

            if canJump {
                Button {
                    Haptics.tap()
                    onJump()
                } label: {
                    HStack(spacing: 3) {
                        Text(jumpLabel)
                            .font(.system(size: 11.5, weight: .medium))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            SubtleBottomShimmer(color: collab.isDevice ? Theme.link : Theme.orange)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var primaryLabel: String {
        if collab.isDevice {
            let host = collab.targetHost?.hostName ?? "远端设备"
            if let role = collab.role, !role.isEmpty { return "\(host) · \(role)" }
            if let title = resolvedTitle, !title.isEmpty { return "\(host) · \(title)" }
            return host
        }
        let who = CollabMeta.shortAgentName(resolvedAgentId)
        if let role = collab.role, !role.isEmpty, role != who { return "\(who) · \(role)" }
        if let title = resolvedTitle, !title.isEmpty, title != who { return "\(who) · \(title)" }
        return who
    }
}

private struct CollabElapsedBadge: View {
    let startedAt: String

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoFallback = ISO8601DateFormatter()

    private var startDate: Date? {
        Self.isoFormatter.date(from: startedAt) ?? Self.isoFallback.date(from: startedAt)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let sec = startDate.map { max(0, Int(ctx.date.timeIntervalSince($0))) } ?? 0
            Text(sec > 0 ? "\(sec)s" : "进行中")
                .font(.system(size: 11, weight: .regular).monospacedDigit())
                .foregroundStyle(Theme.ink3)
        }
    }
}
