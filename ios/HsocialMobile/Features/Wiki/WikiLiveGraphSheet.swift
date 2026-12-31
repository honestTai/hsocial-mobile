import SwiftUI

/// 60fps 实时弹性力导向知识关系图谱画布（对齐桌面端 `WikiLiveGraphCanvas.tsx`）：
/// - 二次贝塞尔弧线（双向互链对称分离）+ 沿线流动光粒
/// - 当前/选中节点暖橙焦点与出链方向箭头 + 呼吸涟漪环
/// - 所有标签严格绘制在连线与粒子之上，带屏幕空间防重叠与白底胶囊/柔边描边，绝不被线横切
/// - 支持手势缩放、画布平移、拖拽节点（1/2 跳弹性联动）、暂停/继续、舒展与适配全图
struct WikiLiveGraphSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let wiki: WikiClient
    let vaultId: String
    let vaultName: String
    var activeSlug: String? = nil
    let onOpenPage: (String) -> Void

    @State private var graphData: WikiGraphData? = nil
    @State private var sim: WikiGraphSimulation? = nil
    @State private var loading = true
    @State private var error: String? = nil

    @State private var flowing = true
    @State private var selectedId: String? = nil
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    @State private var zoom: CGFloat = 1.0
    @State private var zoomBase: CGFloat = 1.0
    @State private var draggingNodeId: String? = nil
    @State private var lastFrameTime: TimeInterval = 0
    @State private var animPhase: Double = 0
    @State private var didInitialFit = false

    private var selectedNode: WikiSimNode? {
        guard let id = selectedId else { return nil }
        return sim?.nodes.first { $0.id == id }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.canvas.ignoresSafeArea()

                if loading && sim == nil {
                    VStack(spacing: 12) {
                        SquareSpinner(size: 22, tint: Theme.orange)
                        Text("正在构建知识关系图谱…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                } else if let error, sim == nil {
                    ContentUnavailableView("无法加载图谱", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if let currentSim = sim, currentSim.nodes.isEmpty {
                    ContentUnavailableView("暂无图谱关系", systemImage: "point.3.connected.trianglepath.dotted",
                                           description: Text("在词条中使用 [[词条名]] 建立双向链接后，这里会呈现完整关系网络。"))
                } else if sim != nil {
                    GeometryReader { geo in
                        graphCanvas(size: geo.size)
                            .onAppear {
                                if !didInitialFit {
                                    didInitialFit = true
                                    fitToScreen(viewSize: geo.size)
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                controlsBar(viewSize: geo.size)
                                    .padding(.leading, 14)
                                    .padding(.bottom, selectedNode == nil ? 16 : 126)
                            }
                            .overlay(alignment: .bottom) {
                                if let node = selectedNode {
                                    selectedNodeCard(node)
                                        .padding(.horizontal, 14)
                                        .padding(.bottom, 14)
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                    }
                }
            }
            .navigationTitle("\(vaultName) · 关系图谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if let g = graphData {
                    ToolbarItem(placement: .topBarTrailing) {
                        Text("\(g.nodes.count) 节点 · \(g.edges.count) 边")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(Theme.ink3)
                    }
                }
            }
            .task(id: vaultId) {
                selectedId = activeSlug
                await loadGraph()
            }
        }
    }

    @ViewBuilder
    private func graphCanvas(size: CGSize) -> some View {
        let shouldTick = flowing && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldTick)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let phase = shouldTick ? now : animPhase

            Canvas { ctx, canvasSize in
                guard let currentSim = sim else { return }
                drawGraph(ctx: &ctx, size: canvasSize, sim: currentSim, time: phase)
            }
            .contentShape(Rectangle())
            .onChange(of: context.date) { _, date in
                guard shouldTick else { return }
                let t = date.timeIntervalSinceReferenceDate
                let dt = lastFrameTime > 0 ? min(0.05, max(0.004, t - lastFrameTime)) : (1.0 / 60.0)
                lastFrameTime = t
                animPhase = t
                if sim?.alpha ?? 0 > 0 {
                    sim?.step(dt: dt)
                }
            }
            .gesture(dragOrPanGesture(size: size))
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        zoom = max(0.35, min(3.2, zoomBase * value))
                    }
                    .onEnded { _ in
                        zoomBase = zoom
                    }
            )
            .onTapGesture(count: 2) {
                Haptics.tap()
                withAnimation(.snappy(duration: 0.25)) {
                    fitToScreen(viewSize: size)
                }
            }
            .onTapGesture(coordinateSpace: .local) { pt in
                if let hit = hitTestNode(at: pt, size: size) {
                    Haptics.select()
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedId = (selectedId == hit.id) ? nil : hit.id
                    }
                } else {
                    withAnimation(.snappy(duration: 0.18)) {
                        selectedId = nil
                    }
                }
            }
        }
    }

    private func dragOrPanGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if draggingNodeId == nil && value.translation == .zero {
                    return
                }
                if draggingNodeId == nil {
                    if let hit = hitTestNode(at: value.startLocation, size: size) {
                        draggingNodeId = hit.id
                        selectedId = hit.id
                        sim?.beginDrag(nodeId: hit.id)
                        Haptics.select()
                    }
                }
                if let nodeId = draggingNodeId {
                    let world = screenToWorld(value.location, size: size)
                    sim?.moveDrag(nodeId: nodeId, x: world.x, y: world.y)
                } else {
                    pan = CGSize(width: panBase.width + value.translation.width,
                                 height: panBase.height + value.translation.height)
                }
            }
            .onEnded { _ in
                if let nodeId = draggingNodeId {
                    sim?.endDrag(nodeId: nodeId)
                    draggingNodeId = nil
                } else {
                    panBase = pan
                }
            }
    }

    private func worldToScreen(_ pt: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: size.width * 0.5 + pan.width + pt.x * zoom,
            y: size.height * 0.5 + pan.height + pt.y * zoom
        )
    }

    private func screenToWorld(_ pt: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: (pt.x - size.width * 0.5 - pan.width) / max(zoom, 0.01),
            y: (pt.y - size.height * 0.5 - pan.height) / max(zoom, 0.01)
        )
    }

    private func hitTestNode(at screenPt: CGPoint, size: CGSize) -> WikiSimNode? {
        guard let currentSim = sim else { return nil }
        var best: (node: WikiSimNode, dist: CGFloat)? = nil
        for node in currentSim.nodes {
            let p = worldToScreen(CGPoint(x: node.x, y: node.y), size: size)
            let d = hypot(p.x - screenPt.x, p.y - screenPt.y)
            let hitR = max(22, CGFloat(node.radius) * zoom + 10)
            if d <= hitR, best == nil || d < best!.dist {
                best = (node, d)
            }
        }
        return best?.node
    }

    private func fitToScreen(viewSize: CGSize) {
        guard let currentSim = sim else { return }
        let b = currentSim.bounds()
        guard b.width > 1, b.height > 1 else {
            pan = .zero; panBase = .zero; zoom = 1; zoomBase = 1
            return
        }
        let sx = (viewSize.width - 48) / b.width
        let sy = (viewSize.height - 140) / b.height
        let nextZoom = max(0.45, min(1.85, min(sx, sy)))
        zoom = nextZoom
        zoomBase = nextZoom
        pan = CGSize(width: -b.midX * nextZoom, height: -b.midY * nextZoom - 16)
        panBase = pan
    }

    // MARK: - Drawing (Edges -> Particles -> Nodes -> Labels strictly on top)

    private func drawGraph(ctx: inout GraphicsContext, size: CGSize, sim: WikiGraphSimulation, time: Double) {
        let nodeById = Dictionary(uniqueKeysWithValues: sim.nodes.map { ($0.id, $0) })
        let focusId = selectedId ?? activeSlug
        var connected = Set<String>()
        if let focusId {
            connected.insert(focusId)
            for e in sim.edges where e.source == focusId || e.target == focusId {
                connected.insert(e.source)
                connected.insert(e.target)
            }
        }

        // Subtle studio dot grid
        let gridStep: CGFloat = max(22, 28 * zoom)
        if gridStep >= 16 {
            let ox = (size.width * 0.5 + pan.width).truncatingRemainder(dividingBy: gridStep)
            let oy = (size.height * 0.5 + pan.height).truncatingRemainder(dividingBy: gridStep)
            var dotPath = Path()
            var gx = ox
            while gx < size.width {
                var gy = oy
                while gy < size.height {
                    dotPath.addEllipse(in: CGRect(x: gx - 0.7, y: gy - 0.7, width: 1.4, height: 1.4))
                    gy += gridStep
                }
                gx += gridStep
            }
            ctx.fill(dotPath, with: .color(Theme.ink.opacity(0.06)))
        }

        // 1. Quadratic Bezier edges + flowing particles
        for (idx, edge) in sim.edges.enumerated() {
            guard let a = nodeById[edge.source], let b = nodeById[edge.target] else { continue }
            let p1 = worldToScreen(CGPoint(x: a.x, y: a.y), size: size)
            let p2 = worldToScreen(CGPoint(x: b.x, y: b.y), size: size)
            let dx = p2.x - p1.x, dy = p2.y - p1.y
            let dist = max(1, hypot(dx, dy))
            let nx = -dy / dist, ny = dx / dist
            let curve = min(32, dist * (edge.bidirectional ? 0.16 : 0.08)) * CGFloat(edge.curveSign)
            let ctrl = CGPoint(x: (p1.x + p2.x) * 0.5 + nx * curve, y: (p1.y + p2.y) * 0.5 + ny * curve)

            let isOutgoing = focusId != nil && edge.source == focusId
            let isRelated = focusId != nil && (edge.source == focusId || edge.target == focusId)
            let dimmed = focusId != nil && !isRelated

            var path = Path()
            path.move(to: p1)
            path.addQuadCurve(to: p2, control: ctrl)

            let strokeColor: Color = isOutgoing ? Theme.orange.opacity(0.88) : isRelated ? Theme.ink2.opacity(0.7) : Theme.ink3.opacity(dimmed ? 0.12 : 0.28)
            ctx.stroke(path, with: .color(strokeColor), style: StrokeStyle(lineWidth: isOutgoing ? 1.8 : isRelated ? 1.3 : 1.0, lineCap: .round))

            // Directional arrowhead on focused outgoing edges
            if isOutgoing {
                let targetR = CGFloat(b.radius) * zoom + 4
                let tTip = max(0.55, min(0.95, 1.0 - targetR / max(dist, 1)))
                let tip = quadPoint(p1, ctrl, p2, t: tTip)
                let prev = quadPoint(p1, ctrl, p2, t: max(0.45, tTip - 0.06))
                let ang = atan2(tip.y - prev.y, tip.x - prev.x)
                var arrow = Path()
                let len: CGFloat = 6.5
                arrow.move(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x - len * cos(ang - 0.48), y: tip.y - len * sin(ang - 0.48)))
                arrow.move(to: tip)
                arrow.addLine(to: CGPoint(x: tip.x - len * cos(ang + 0.48), y: tip.y - len * sin(ang + 0.48)))
                ctx.stroke(arrow, with: .color(Theme.orange), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }

            // Flowing light particle along curve
            if flowing && !reduceMotion && !dimmed {
                let speed = isOutgoing ? 0.42 : 0.22
                let t = (time * speed + Double(idx) * 0.173).truncatingRemainder(dividingBy: 1.0)
                let pos = quadPoint(p1, ctrl, p2, t: CGFloat(t))
                let particleColor = isOutgoing ? Theme.orange : Theme.ink2.opacity(0.55)
                let r: CGFloat = isOutgoing ? 2.4 : 1.6
                ctx.fill(Path(ellipseIn: CGRect(x: pos.x - r, y: pos.y - r, width: r * 2, height: r * 2)),
                         with: .color(particleColor))
            }
        }

        // 2. Nodes
        for node in sim.nodes {
            let p = worldToScreen(CGPoint(x: node.x, y: node.y), size: size)
            let isFocused = node.id == focusId
            let isLinked = connected.contains(node.id)
            let dimmed = focusId != nil && !isLinked
            let r = max(4.5, CGFloat(node.radius) * zoom)

            // Breathing ripple around active/selected node
            if isFocused && flowing && !reduceMotion {
                let wave = (time * 0.75).truncatingRemainder(dividingBy: 1.0)
                let rr = r + 3 + CGFloat(wave) * 14
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)),
                    with: .color(Theme.orange.opacity((1.0 - wave) * 0.45)),
                    lineWidth: 1.4
                )
            }

            let circle = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            if node.missing {
                ctx.fill(circle, with: .color(Theme.canvas))
                ctx.stroke(circle, with: .color(Theme.ink3.opacity(dimmed ? 0.2 : 0.65)),
                           style: StrokeStyle(lineWidth: 1.2, dash: [3, 2.5]))
            } else {
                let fill: Color = isFocused ? Theme.orange : dimmed ? Theme.faint.opacity(0.35) : Theme.ink
                ctx.fill(circle, with: .color(fill))
                ctx.stroke(circle, with: .color(Theme.canvas), lineWidth: isFocused ? 2.0 : 1.2)
            }
        }

        // 3. Labels strictly ON TOP of edges & nodes with screen-space overlap avoidance
        var placedBoxes: [CGRect] = []
        let labelOrder = sim.nodes.sorted { a, b in
            let aRank = a.id == focusId ? 2 : (connected.contains(a.id) ? 1 : 0)
            let bRank = b.id == focusId ? 2 : (connected.contains(b.id) ? 1 : 0)
            if aRank != bRank { return aRank > bRank }
            return a.degree > b.degree
        }
        for node in labelOrder {
            let p = worldToScreen(CGPoint(x: node.x, y: node.y), size: size)
            guard p.x > -40, p.x < size.width + 40, p.y > -20, p.y < size.height + 20 else { continue }
            let isFocused = node.id == focusId
            let isLinked = connected.contains(node.id)
            let dimmed = focusId != nil && !isLinked
            if dimmed && zoom < 0.75 { continue }

            let title = node.title.count > 16 ? String(node.title.prefix(15)) + "…" : node.title
            let fontSize: CGFloat = isFocused ? 12 : 10.5
            let text = Text(title)
                .font(.system(size: fontSize, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused ? Theme.ink : dimmed ? Theme.ink3.opacity(0.45) : Theme.ink2)
            let resolved = ctx.resolve(text)
            let textSize = resolved.measure(in: CGSize(width: 160, height: 24))
            let r = max(4.5, CGFloat(node.radius) * zoom)
            let box = CGRect(
                x: p.x - textSize.width * 0.5 - 5,
                y: p.y + r + 4,
                width: textSize.width + 10,
                height: textSize.height + 4
            )
            if !isFocused && placedBoxes.contains(where: { $0.intersects(box.insetBy(dx: -2, dy: -1)) }) {
                continue
            }
            placedBoxes.append(box)

            let pill = Path(roundedRect: box, cornerRadius: 6)
            ctx.fill(pill, with: .color(isFocused ? Theme.card : Theme.canvas.opacity(0.9)))
            if isFocused {
                ctx.stroke(pill, with: .color(Theme.orange.opacity(0.55)), lineWidth: 0.8)
            }
            ctx.draw(resolved, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
        }
    }

    private func quadPoint(_ p0: CGPoint, _ c: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * p0.x + 2 * u * t * c.x + t * t * p2.x,
            y: u * u * p0.y + 2 * u * t * c.y + t * t * p2.y
        )
    }

    // MARK: - Controls & Selected Node Card

    private func controlsBar(viewSize: CGSize) -> some View {
        HStack(spacing: 8) {
            Button {
                Haptics.select()
                flowing.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: flowing ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5))
                    Text(flowing ? "流动中" : "已暂停")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Button {
                Haptics.tap()
                sim?.reheat()
                flowing = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5))
                    Text("舒展")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Button {
                Haptics.tap()
                withAnimation(.snappy(duration: 0.25)) {
                    fitToScreen(viewSize: viewSize)
                }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.ink2)
                    .frame(width: 32, height: 32)
                    .background(Theme.card, in: Circle())
                    .overlay(Circle().stroke(Theme.line, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("适配全图")
        }
        .shadow(color: Color.black.opacity(0.06), radius: 8, y: 2)
    }

    private func selectedNodeCard(_ node: WikiSimNode) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(node.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if node.missing {
                        StatusChip(text: "待创建", tone: .attention)
                    }
                }
                HStack(spacing: 8) {
                    Text("\(node.degree) 条关联")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.ink3)
                    if !node.tags.isEmpty {
                        Text(node.tags.prefix(3).map { "#\($0)" }.joined(separator: " "))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 6)
            Button(node.missing ? "创建词条" : "打开词条") {
                Haptics.tap()
                onOpenPage(node.id)
            }
            .buttonStyle(PillButtonStyle(solid: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .shadow(color: Color.black.opacity(0.1), radius: 14, y: 4)
    }

    private func loadGraph() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let data = try await wiki.graph(vaultId: vaultId)
            guard !Task.isCancelled else { return }
            graphData = data
            var engine = WikiGraphSimulation(graph: data)
            engine.relax(steps: 100)
            engine.reheat()
            sim = engine
        } catch {
            if !Task.isCancelled { self.error = ManageClient.explain(error) }
        }
    }
}
