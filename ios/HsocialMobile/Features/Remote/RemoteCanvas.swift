import SwiftUI
import UIKit

/// 远端画面在手机上的缩放与平移。坐标换算都在这里，方便单独测试。
struct RemoteViewport: Equatable {
    var container: CGSize = .zero
    var content: CGSize = .zero
    private(set) var zoom: CGFloat = 1
    private(set) var pan: CGSize = .zero

    static let maxZoom: CGFloat = 6

    private var fit: CGFloat {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return 1 }
        return min(container.width / content.width, container.height / content.height)
    }
    var scale: CGFloat { fit * zoom }
    var frame: CGRect {
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (container.width - size.width) / 2 + pan.width, y: (container.height - size.height) / 2 + pan.height,
                      width: size.width, height: size.height)
    }
    /// 当前可见的远端区域，0…1。
    var visible: CGRect {
        let f = frame
        guard f.width > 0, f.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let r = f.intersection(CGRect(origin: .zero, size: container))
        guard !r.isNull else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: (r.minX - f.minX) / f.width, y: (r.minY - f.minY) / f.height, width: r.width / f.width, height: r.height / f.height)
    }

    /// 点在画面外时返回 nil，不把黑边上的误触变成点击。
    func remotePoint(_ p: CGPoint) -> CGPoint? {
        let f = frame
        guard scale > 0, f.contains(p) else { return nil }
        return clampRemote(CGPoint(x: (p.x - f.minX) / scale, y: (p.y - f.minY) / scale))
    }
    func viewPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: frame.minX + p.x * scale, y: frame.minY + p.y * scale) }
    func clampRemote(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), max(content.width - 1, 0)), y: min(max(p.y, 0), max(content.height - 1, 0)))
    }

    mutating func layout(container: CGSize, content: CGSize) {
        self.container = container
        self.content = content
        clamp()
    }
    mutating func move(_ d: CGPoint) {
        pan.width += d.x
        pan.height += d.y
        clamp()
    }
    /// 以手指位置为中心缩放。
    mutating func magnify(_ factor: CGFloat, around p: CGPoint) {
        let before = scale
        let origin = frame.origin
        zoom = min(max(zoom * factor, 1), Self.maxZoom)
        guard before > 0 else { return }
        let k = scale / before
        let want = CGPoint(x: p.x - (p.x - origin.x) * k, y: p.y - (p.y - origin.y) * k)
        pan.width += want.x - frame.origin.x
        pan.height += want.y - frame.origin.y
        clamp()
    }
    /// 触控板模式下让画面跟着光标走。
    mutating func follow(_ remote: CGPoint, margin: CGFloat = 36) {
        let p = viewPoint(remote)
        let mx = min(margin, container.width / 3), my = min(margin, container.height / 3)
        if p.x < mx { pan.width += mx - p.x } else if p.x > container.width - mx { pan.width -= p.x - (container.width - mx) }
        if p.y < my { pan.height += my - p.y } else if p.y > container.height - my { pan.height -= p.y - (container.height - my) }
        clamp()
    }
    private mutating func clamp() {
        let mx = max(0, (content.width * scale - container.width) / 2), my = max(0, (content.height * scale - container.height) / 2)
        pan = CGSize(width: min(max(pan.width, -mx), mx), height: min(max(pan.height, -my), my))
    }
}

enum RemotePointerMode: String, CaseIterable, Identifiable {
    case trackpad = "触控板", direct = "直接点按", scroll = "滚动"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .trackpad: return "cursorarrow"
        case .direct: return "hand.tap"
        case .scroll: return "arrow.up.and.down"
        }
    }
}

/// 显示远端画面并把手势变成点击和滚动。
struct RemoteCanvas: View {
    let image: UIImage?
    /// 远端逻辑尺寸，点击坐标以它为准，和图片像素无关。
    let size: CGSize
    let mode: RemotePointerMode
    let enabled: Bool
    let onClick: (CGPoint, _ right: Bool, _ clicks: Int) -> Void
    let onScroll: (CGPoint, _ dx: Int, _ dy: Int) -> Void

    @State private var viewport = RemoteViewport()
    @State private var cursor: CGPoint?
    @State private var ripple: CGPoint?
    @State private var scrollRest = CGPoint.zero
    @State private var showMap = false
    @State private var mapTick = 0

    var body: some View {
        GeometryReader { geo in
            let f = viewport.frame
            ZStack(alignment: .topLeading) {
                Color.black
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(f.width, 1), height: max(f.height, 1))
                        .offset(x: f.minX, y: f.minY)
                }
                if mode == .trackpad, enabled, image != nil, let cursor {
                    let p = viewport.viewPoint(cursor)
                    ZStack {
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(.black)
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .offset(x: p.x - 3, y: p.y - 2)
                        .allowsHitTesting(false)
                }
                if let ripple {
                    let p = viewport.viewPoint(ripple)
                    Circle().stroke(Theme.orange, lineWidth: 2).frame(width: 26, height: 26)
                        .offset(x: p.x - 13, y: p.y - 13)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                GestureSurface(
                    mode: mode,
                    onTap: tap,
                    onPan: { delta, fingers in pan(delta, fingers: fingers) },
                    onPinch: { factor, center in
                        viewport.magnify(factor, around: center)
                        flashMap()
                    }
                )
                .accessibilityLabel("远端画面")
                .accessibilityIdentifier("remote.canvas")
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) { minimap }
            .onAppear { sync(geo.size) }
            .onChange(of: geo.size) { _, s in sync(s) }
            .onChange(of: size) { _, _ in sync(geo.size) }
        }
    }

    private func sync(_ container: CGSize) {
        viewport.layout(container: container, content: size)
        if size.width > 0 { cursor = viewport.clampRemote(cursor ?? CGPoint(x: size.width / 2, y: size.height / 2)) }
    }

    @ViewBuilder private var minimap: some View {
        if viewport.zoom > 1.01, let image, size.width > 0 {
            let w: CGFloat = 92, h = min(120, w * size.height / size.width)
            let v = viewport.visible
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable().frame(width: w, height: h).opacity(0.55)
                Rectangle().stroke(Theme.orange, lineWidth: 1.5)
                    .frame(width: max(6, v.width * w), height: max(6, v.height * h))
                    .offset(x: v.minX * w, y: v.minY * h)
            }
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.25), lineWidth: 0.5))
            .overlay(alignment: .topLeading) {
                Text(String(format: "%.1f×", viewport.zoom)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white).padding(3)
            }
            .padding(10)
            .opacity(showMap ? 1 : 0.35)
            .allowsHitTesting(false)
        }
    }

    private func flashMap() {
        showMap = true
        mapTick += 1
        let tick = mapTick
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if tick == mapTick { withAnimation { showMap = false } }
        }
    }

    private func tap(_ p: CGPoint, right: Bool, clicks: Int) {
        guard enabled, image != nil else { return }
        let hit = mode == .trackpad ? cursor : viewport.remotePoint(p)
        guard let hit else { return }
        cursor = hit
        Haptics.tap()
        onClick(hit, right, clicks)
        ripple = hit
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.easeOut(duration: 0.15)) { ripple = nil }
        }
    }

    private func pan(_ d: CGPoint, fingers: Int) {
        // 双指始终滚动；单指按当前模式。
        if fingers >= 2 || mode == .scroll {
            guard enabled, image != nil, viewport.scale > 0 else { return }
            scrollRest.x -= d.x / viewport.scale
            scrollRest.y -= d.y / viewport.scale
            let dx = Int(scrollRest.x), dy = Int(scrollRest.y)
            guard dx != 0 || dy != 0 else { return }
            scrollRest.x -= CGFloat(dx)
            scrollRest.y -= CGFloat(dy)
            onScroll(cursor ?? CGPoint(x: size.width / 2, y: size.height / 2), dx, dy)
        } else if mode == .trackpad, enabled, let c = cursor {
            let next = viewport.clampRemote(CGPoint(x: c.x + d.x * 1.2 / max(viewport.scale, 0.01), y: c.y + d.y * 1.2 / max(viewport.scale, 0.01)))
            cursor = next
            viewport.follow(next)
        } else {
            viewport.move(d)
            if viewport.zoom > 1 { flashMap() }
        }
    }
}

/// SwiftUI 手势分不清手指数量，这里用 UIKit。
private struct GestureSurface: UIViewRepresentable {
    let mode: RemotePointerMode
    let onTap: (CGPoint, Bool, Int) -> Void
    let onPan: (CGPoint, Int) -> Void
    let onPinch: (CGFloat, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isMultipleTouchEnabled = true
        let c = context.coordinator
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single))
        single.require(toFail: double)
        let two = UITapGestureRecognizer(target: c, action: #selector(Coordinator.right))
        two.numberOfTouchesRequired = 2
        let hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch))
        for g in [double, single, two, hold, pan, pinch] as [UIGestureRecognizer] {
            g.delegate = c
            view.addGestureRecognizer(g)
        }
        return view
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: GestureSurface
        private var pinching = false
        init(_ parent: GestureSurface) { self.parent = parent }

        @objc func single(_ g: UITapGestureRecognizer) { parent.onTap(g.location(in: g.view), false, 1) }
        @objc func double(_ g: UITapGestureRecognizer) { parent.onTap(g.location(in: g.view), false, 2) }
        @objc func right(_ g: UITapGestureRecognizer) { parent.onTap(g.location(in: g.view), true, 1) }
        @objc func hold(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { parent.onTap(g.location(in: g.view), true, 1) }
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            let d = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            if g.state == .changed, !pinching { parent.onPan(d, g.numberOfTouches) }
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            // 双指滚动时手指间距也会轻微变化，超过阈值才算缩放。
            if g.state == .began { pinching = false }
            if !pinching, abs(g.scale - 1) > 0.08 { pinching = true; g.scale = 1 }
            if pinching, g.state == .changed {
                parent.onPinch(g.scale, g.location(in: g.view))
                g.scale = 1
            }
            if g.state == .ended || g.state == .cancelled { pinching = false }
        }
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            (a is UIPanGestureRecognizer && b is UIPinchGestureRecognizer) || (a is UIPinchGestureRecognizer && b is UIPanGestureRecognizer)
        }
    }
}

// MARK: - 三个遥控页面共用的深色外观

struct RemoteTopBar<Trailing: View>: View {
    let title: String
    let subtitle: String
    let online: Bool
    let onBack: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("返回")
            .accessibilityIdentifier("remote.back")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15.5, weight: .semibold)).lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(online ? Theme.online : Color(hex: 0x77777A)).frame(width: 6, height: 6)
                    Text(subtitle).lineLimit(1)
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 4)
            trailing
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 6)
        .frame(height: 52)
        .background(Theme.desk)
    }
}

struct RemoteModeMenu: View {
    @Binding var mode: RemotePointerMode
    var body: some View {
        Menu {
            Picker("操作方式", selection: $mode) { ForEach(RemotePointerMode.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) } }
        } label: {
            Label(mode.rawValue, systemImage: mode.icon).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 10).frame(height: 36).background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// 「智能体正在使用 / 你正在操作」提示条。
struct RemoteHoldBar: View {
    let text: String
    let held: Bool
    let busy: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.attentionDot).frame(width: 7, height: 7)
            Text(text).font(.system(size: 13, weight: .medium)).lineLimit(2)
            Spacer(minLength: 6)
            Button(action: onToggle) {
                Text(held ? "交还" : "接管").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.onInkFill)
                    .padding(.horizontal, 14).frame(height: 30)
                    .background(Theme.inkFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityIdentifier("remote.hold")
        }
        .foregroundStyle(Theme.attentionText)
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(minHeight: 44)
        .background(Theme.attentionTint)
    }
}

struct RemoteKey: View {
    let label: String
    var icon: String? = nil
    var active = false
    var locked = false
    let action: () -> Void

    var body: some View {
        Button { Haptics.select(); action() } label: {
            Group {
                if let icon { Image(systemName: icon).font(.system(size: 14, weight: .medium)) }
                else { Text(label).font(.system(size: 13.5, weight: .medium)) }
            }
            .foregroundStyle(active ? Theme.onInkFill : Theme.ink)
            .frame(minWidth: 38, minHeight: 36)
            .padding(.horizontal, label.count > 2 && icon == nil ? 6 : 0)
            .background(active ? Theme.inkFill : Theme.subtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .bottom) {
                if locked { Capsule().fill(Theme.orange).frame(width: 14, height: 2.5).padding(.bottom, 3) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// 断开、无授权或资源关闭时盖在画面位置上的说明。
struct RemoteNotice: View {
    let icon: String
    let title: String
    var detail: String = ""
    var action: (label: String, run: () -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.ink3)
            Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 13.5)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
            }
            if let action {
                Button(action.label, action: action.run)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.onInkFill)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20).frame(height: 44)
                    .background(Theme.inkFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.desk)
    }
}

/// 输入法友好的文字条：先在手机上组好整段文字，再一次发到电脑。
struct RemoteTextBar: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let placeholder: String
    let onSend: (_ submit: Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 16))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused(focused)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("remote.text")
                .submitLabel(.send)
                .onChange(of: text) { old, new in
                    // 键盘上的回车等于电脑上的回车；粘贴进来的多行文字保持原样。
                    guard new == old + "\n" else { return }
                    text = old
                    onSend(true)
                }
            Button("输入") { onSend(false) }
                .font(.system(size: 14, weight: .semibold)).frame(minWidth: 40, minHeight: 40)
                .disabled(text.isEmpty)
            Button { onSend(true) } label: { Image(systemName: "return").font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40) }
                .accessibilityLabel("输入并回车")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}
