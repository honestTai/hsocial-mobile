import AVFoundation
import SwiftUI
import UIKit

/// 远端桌面的画面、光标和手势。全部在 UIKit 里完成，移动光标和缩放不经过 SwiftUI 刷新。
struct DesktopCanvas: UIViewRepresentable {
    let stream: RemoteDesktopStream
    let mode: RemotePointerMode
    @Binding var typing: Bool
    /// 按下了修饰键，下一个字符是快捷键。
    let shortcut: Bool
    /// 键盘输入的文字；nil 表示退格。
    let onText: (String?) -> Void

    func makeUIView(context: Context) -> DesktopCanvasView { DesktopCanvasView(stream: stream) }
    func updateUIView(_ view: DesktopCanvasView, context: Context) {
        view.mode = mode
        view.onText = onText
        view.onKeyboardHidden = { typing = false }
        view.updateSize(stream.size)
        view.setTyping(typing)
        view.setShortcut(shortcut)
    }
}

final class DesktopCanvasView: UIView, UIGestureRecognizerDelegate, UITextViewDelegate {
    private let stream: RemoteDesktopStream
    var mode: RemotePointerMode = .trackpad { didSet { cursorView.isHidden = mode != .trackpad } }
    var onText: ((String?) -> Void)?
    var onKeyboardHidden: (() -> Void)?

    private var viewport = RemoteViewport()
    private var cursor = CGPoint.zero
    private var placed = false
    private let cursorView = UIImageView(image: DesktopCanvasView.makeFlatCursorImage())

    private static func makeFlatCursorImage() -> UIImage {
        let size = CGSize(width: 24, height: 24)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let outerCfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .bold)
            let innerCfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            if let bg = UIImage(systemName: "cursorarrow", withConfiguration: outerCfg)?.withTintColor(.black, renderingMode: .alwaysOriginal) {
                bg.draw(at: CGPoint(x: (size.width - bg.size.width) * 0.5, y: (size.height - bg.size.height) * 0.5))
            }
            if let fg = UIImage(systemName: "cursorarrow", withConfiguration: innerCfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                fg.draw(at: CGPoint(x: (size.width - fg.size.width) * 0.5, y: (size.height - fg.size.height) * 0.5))
            }
        }
    }
    private var clicks = ClickCounter()
    private var dragging = false
    private var holdMoved = false
    private var holdStart = CGPoint.zero
    private var holdLast = CGPoint.zero
    private var pinching = false
    private var glide: CADisplayLink?
    private var glideSpeed = CGPoint.zero
    private var moves: CGPoint?
    private var wheel = CGPoint.zero
    private var pump: CADisplayLink?
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)

    init(stream: RemoteDesktopStream) {
        self.stream = stream
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true
        stream.layer.videoGravity = .resize
        layer.addSublayer(stream.layer)
        addSubview(cursorView)
        accessibilityIdentifier = "remote.canvas"
        accessibilityLabel = "远端桌面"
        isAccessibilityElement = true
        accessibilityTraits = .allowsDirectInteraction
        stream.onCursor = { [weak self] in self?.place($0) }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let two = UITapGestureRecognizer(target: self, action: #selector(rightTapped))
        two.numberOfTouchesRequired = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.35
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        for g in [tap, two, hold, pan, pinch] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        keyboard.delegate = self
        keyboard.autocorrectionType = .no
        keyboard.autocapitalizationType = .none
        keyboard.spellCheckingType = .no
        keyboard.smartQuotesType = .no
        keyboard.smartDashesType = .no
        keyboard.smartInsertDeleteType = .no
        keyboard.keyboardAppearance = .dark
        keyboard.text = Self.sentinel
        keyboard.isAccessibilityElement = false
        keyboard.alpha = 0.01
        addSubview(keyboard)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil {
            stopGlide()
            pump?.invalidate()
            pump = nil
        } else if pump == nil {
            // 移动和滚动每次屏幕刷新合并发一次，点击和按键立即发。
            let link = CADisplayLink(target: self, selector: #selector(flushPending))
            pump = link
            link.add(to: .main, forMode: .common)
        }
    }

    // MARK: - 布局

    func updateSize(_ size: CGSize) {
        guard size != viewport.content else { return }
        placed = placed && size == viewport.content
        setNeedsLayout()
        viewport.layout(container: bounds.size, content: size)
        if !placed { cursor = CGPoint(x: size.width / 2, y: size.height / 2) }
        render()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        keyboard.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        viewport.layout(container: bounds.size, content: stream.size)
        if mode == .trackpad { viewport.follow(cursor) }
        render()
    }
    private func place(_ p: CGPoint) {
        placed = true
        cursor = p
        render()
    }
    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stream.layer.frame = viewport.frame
        let p = viewport.viewPoint(cursor)
        cursorView.frame.origin = CGPoint(x: p.x - 4, y: p.y - 2)
        CATransaction.commit()
    }

    // MARK: - 发送

    private func at(_ p: CGPoint) -> [String: JSONValue] {
        ["x": .number(p.x / max(stream.size.width, 1)), "y": .number(p.y / max(stream.size.height, 1))]
    }
    @objc private func flushPending() {
        var events: [JSONValue] = []
        if let m = moves { events.append(.object(at(m).merging(["t": "move"]) { a, _ in a })) }
        if wheel != .zero { events.append(.object(["t": "wheel", "dx": .number(wheel.x), "dy": .number(wheel.y)])) }
        moves = nil
        wheel = .zero
        if !events.isEmpty { stream.input(events) }
    }
    private func button(_ down: Bool, _ p: CGPoint, right: Bool = false, clicks: Int = 1) {
        flushPending()
        stream.input([.object(at(p).merging(["t": down ? "down" : "up", "button": .number(right ? 1 : 0), "clicks": .number(Double(clicks))]) { a, _ in a })])
    }
    private func click(_ p: CGPoint, right: Bool, clicks: Int = 1) {
        tapFeedback.impactOccurred()
        button(true, p, right: right, clicks: clicks)
        button(false, p, right: right, clicks: clicks)
        ripple(p)
    }
    private func ripple(_ p: CGPoint) {
        let c = viewport.viewPoint(p)
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: -13, y: -13, width: 26, height: 26)).cgPath
        ring.position = c
        ring.fillColor = nil
        ring.strokeColor = UIColor(Theme.orange).cgColor
        ring.lineWidth = 2
        ring.opacity = 0
        layer.addSublayer(ring)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.35
        ring.add(fade, forKey: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ring.removeFromSuperlayer() }
    }

    // MARK: - 手势

    /// 触控板模式用光标位置，直接点按用手指位置。
    private func target(_ g: UIGestureRecognizer) -> CGPoint? {
        mode == .trackpad ? cursor : viewport.remotePoint(g.location(in: self))
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stopGlide()
        super.touchesBegan(touches, with: event)
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let p = target(g) else { return }
        cursor = p
        click(p, right: false, clicks: clicks.tap(at: g.location(in: self), time: CACurrentMediaTime()))
    }
    @objc private func rightTapped(_ g: UITapGestureRecognizer) {
        if let p = target(g) { click(p, right: true) }
    }
    /// 长按后移动是拖拽，不动就松开是右键。
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        let finger = g.location(in: self)
        switch g.state {
        case .began:
            guard let p = target(g) else { return }
            cursor = p
            holdStart = finger
            holdLast = finger
            holdMoved = false
            dragging = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            guard dragging else { return }
            if !holdMoved {
                guard hypot(finger.x - holdStart.x, finger.y - holdStart.y) > 6 else { return }
                holdMoved = true
                button(true, cursor)
            }
            if mode == .trackpad { moveCursor(CGPoint(x: finger.x - holdLast.x, y: finger.y - holdLast.y), speed: 0) } else {
                let f = viewport.frame
                cursor = viewport.clampRemote(CGPoint(x: (finger.x - f.minX) / max(viewport.scale, 0.01), y: (finger.y - f.minY) / max(viewport.scale, 0.01)))
                moves = cursor
                render()
            }
            holdLast = finger
        case .ended, .cancelled, .failed:
            guard dragging else { return }
            dragging = false
            if holdMoved { button(false, cursor) } else if g.state == .ended { click(cursor, right: true) }
        default: break
        }
    }
    private func moveCursor(_ d: CGPoint, speed: CGFloat) {
        // 慢移精确，快移更远。
        let gain = (1 + min(speed / 900, 1.6)) / max(viewport.scale, 0.01)
        cursor = viewport.clampRemote(CGPoint(x: cursor.x + d.x * gain, y: cursor.y + d.y * gain))
        viewport.follow(cursor)
        moves = cursor
        render()
    }
    private func scroll(_ d: CGPoint) {
        let k = 1 / max(viewport.scale, 0.2)
        wheel.x -= d.x * k
        wheel.y -= d.y * k
    }
    private var scrolling = false
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self), v = g.velocity(in: self)
        g.setTranslation(.zero, in: self)
        guard !dragging else { return }
        switch g.state {
        case .began: scrolling = g.numberOfTouches >= 2 || mode != .trackpad
        case .changed:
            if pinching { return }
            // 滚动途中抬起一根手指，不会突然变成移动光标。
            if g.numberOfTouches >= 2 { scrolling = true }
            if mode == .direct, g.numberOfTouches < 2, viewport.zoom > 1.01 {
                viewport.move(d)
                render()
            } else if scrolling {
                if mode != .trackpad, let p = viewport.remotePoint(g.location(in: self)), moves == nil { moves = p }
                scroll(d)
            } else { moveCursor(d, speed: hypot(v.x, v.y)) }
        case .ended:
            if scrolling, !pinching, !(mode == .direct && viewport.zoom > 1.01), hypot(v.x, v.y) > 250 { startGlide(v) }
        default: break
        }
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        // 双指滚动时间距也会轻微变化，超过阈值才算缩放。
        if g.state == .began { pinching = false }
        if !pinching, abs(g.scale - 1) > 0.1 { pinching = true; g.scale = 1 }
        if pinching, g.state == .changed {
            viewport.magnify(g.scale, around: g.location(in: self))
            g.scale = 1
            render()
        }
        if g.state == .ended || g.state == .cancelled { DispatchQueue.main.async { self.pinching = false } }
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        (a is UIPanGestureRecognizer && b is UIPinchGestureRecognizer) || (a is UIPinchGestureRecognizer && b is UIPanGestureRecognizer)
    }

    // 松手后继续滑动，和 iPhone 自己的列表一样。
    private func startGlide(_ v: CGPoint) {
        glideSpeed = v
        let link = CADisplayLink(target: self, selector: #selector(glideStep))
        glide = link
        link.add(to: .main, forMode: .common)
    }
    private func stopGlide() {
        glide?.invalidate()
        glide = nil
    }
    @objc private func glideStep(_ link: CADisplayLink) {
        let dt = CGFloat(link.targetTimestamp - link.timestamp)
        scroll(CGPoint(x: glideSpeed.x * dt, y: glideSpeed.y * dt))
        let decay = pow(0.05, dt)
        glideSpeed = CGPoint(x: glideSpeed.x * decay, y: glideSpeed.y * decay)
        if hypot(glideSpeed.x, glideSpeed.y) < 30 { stopGlide() }
    }

    // MARK: - 键盘

    /// 始终留一个占位字符，才能收到退格。中文输入法选字完成后再发送。
    private static let sentinel = "\u{200B}"
    private let keyboard = UITextView()
    private var settling = false

    func setTyping(_ on: Bool) {
        if on, !keyboard.isFirstResponder, window != nil { DispatchQueue.main.async { self.keyboard.becomeFirstResponder() } }
        if !on, keyboard.isFirstResponder { DispatchQueue.main.async { self.keyboard.resignFirstResponder() } }
    }
    /// 拼音等输入法会把字母留着组词，快捷键需要英文键盘。
    func setShortcut(_ on: Bool) {
        let type: UIKeyboardType = on ? .asciiCapable : .default
        guard keyboard.keyboardType != type else { return }
        if keyboard.markedTextRange != nil {
            // 还没选字的拼音原样输入，不能和刚按下的修饰键组成快捷键。
            settling = true
            keyboard.unmarkText()
            let text = (keyboard.text ?? "").replacingOccurrences(of: Self.sentinel, with: "")
            if !text.isEmpty { stream.input([.object(["t": "text", "text": .string(text)])]) }
            keyboard.text = Self.sentinel
            settling = false
        }
        keyboard.keyboardType = type
        keyboard.reloadInputViews()
    }
    func textViewDidChange(_ view: UITextView) {
        guard !settling, view.markedTextRange == nil else { return }
        let text = view.text ?? ""
        if text != Self.sentinel {
            let typed = text.replacingOccurrences(of: Self.sentinel, with: "")
            onText?(typed.isEmpty ? nil : typed)
            view.text = Self.sentinel
        }
    }
    func textViewDidEndEditing(_ view: UITextView) {
        view.text = Self.sentinel
        onKeyboardHidden?()
    }
}
