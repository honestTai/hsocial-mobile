import SwiftUI
import UIKit

/// 视觉令牌（克制极简美学：纯白/纯暗纸面、柔和控制蓝、提示橙仅用于待处理/运行、0.5pt 细线）。
enum Theme {
    // Grounds
    static let app = Color(light: 0xFFFFFF, dark: 0x141416)
    static let canvas = Color(light: 0xFFFFFF, dark: 0x141416)
    static let desk = Color(light: 0xF6F6F7, dark: 0x0E0E10)
    static let card = Color(light: 0xFFFFFF, dark: 0x212124)
    static let subtle = Color(light: 0xF4F4F5, dark: 0x2A2A2D)
    static let raised = Color(light: 0xFFFFFF, dark: 0x333336)
    static let codeBlock = Color(light: 0xF5F5F7, dark: 0x1B1B1F)
    static let composerTray = Color(light: 0xF4F4F4, dark: 0x1D1D20)
    static let composerCard = Color(light: 0xFFFFFF, dark: 0x1B1B1E)

    // Text
    static let ink = Color(light: 0x1F1F1F, dark: 0xE9E9EA)
    static let ink2 = Color(light: 0x5C5C5C, dark: 0xABABAD)
    static let ink3 = Color(light: 0x6E6E6E, dark: 0x98989B)
    static let faint = Color(light: 0x9A9A9A, dark: 0x77777A)
    static let icon = Color(light: 0x636363, dark: 0xA5A5A7)
    static let prose = Color(light: 0x1F1F1F, dark: 0xE2E2E5)
    static let workText = Color(light: 0x595959, dark: 0xA8A8AD)

    // Hairlines (0.5pt)
    static let line = Color(light: 0x000000, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.12)
    static let lineSubtle = Color(light: 0x000000, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let lineControl = Color(light: 0x000000, lightAlpha: 0.14, dark: 0xFFFFFF, darkAlpha: 0.16)
    static let threadRail = Color(hex: 0x7FAFEF, alpha: 0.55)

    // Control blue（柔和控制蓝：主操作用 9%/16% 淡蓝底 + 品牌蓝字，克制耐看）
    static let link = Color(light: 0x0060E2, dark: 0x5B9AFF)
    static let primaryFill = Color(light: 0x1B1C1F, lightAlpha: 0.07, dark: 0xECECEE, darkAlpha: 0.12)
    static let primaryLabel = Color(light: 0x1B1C1F, dark: 0xECECEE)
    static let controlTint = Color(light: 0x1B1C1F, lightAlpha: 0.05, dark: 0xECECEE, darkAlpha: 0.08)

    // Attention orange（仅用于待审批 / 正在运行）
    static let orange = Color(hex: 0xF2581B)
    static let attentionDot = Color(light: 0xFA5615, dark: 0xFA6E28)
    static let attentionText = Color(light: 0xC2410C, dark: 0xFB8A55)
    static let attentionTint = Color(light: 0xFFF4EE, dark: 0x2E211B)
    static let attentionRing = Color(light: 0xFA5615, lightAlpha: 0.30, dark: 0xFA6E28, darkAlpha: 0.34)

    // Status
    static let online = Color(hex: 0x2FB26A)
    static let ok = Color(light: 0x22A06B, dark: 0x3FBF86)
    static let okTint = Color(light: 0xECF8F2, dark: 0x172B22)
    static let successText = Color(light: 0x2E7550, dark: 0x6FBF8F)
    static let warning = Color(light: 0x936600, dark: 0xD9B463)
    static let warningTint = Color(light: 0xF9F4E6, dark: 0x2D281C)
    static let danger = Color(light: 0xDC3F3A, dark: 0xE5605A)
    static let dangerText = Color(light: 0xAC3B2D, dark: 0xEA8A7D)
    static let dangerTint = Color(light: 0xFAF3F2, dark: 0x2E1C1B)
    static let dangerBorder = Color(light: 0xF0DCD9, dark: 0x522926)
    static let violet = Color(light: 0x7A5CC0, dark: 0xA78DF0)

    // Dark fill（停止按钮、选中筛选芯片）
    static let inkFill = Color(light: 0x1B1C1F, dark: 0xECECEE)
    static let onInkFill = Color(light: 0xFFFFFF, dark: 0x141416)

    // Inline code
    static let inlineCodeText = Color(light: 0xA8431C, dark: 0xFB9B6B)
    static let inlineCodeBg = Color(light: 0xF2581B, lightAlpha: 0.10, dark: 0xFA6E28, darkAlpha: 0.16)

    // Chart palette
    static let chartSeries: [Color] = [
        Color(hex: 0x2A78D6),
        Color(hex: 0xEB6834),
        Color(hex: 0x1BAF7A),
        Color(hex: 0xEDA100),
        Color(hex: 0x7A5CC0),
        Color(hex: 0x7E8792),
    ]
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    init(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) {
        self.init(UIColor { trait in
            let darkMode = trait.userInterfaceStyle == .dark
            let hex = darkMode ? dark : light
            let a = darkMode ? darkAlpha : lightAlpha
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: a)
        })
    }
}

// MARK: - Haptics（复用实例，零分配延迟）

@MainActor
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()

    static func tap() { light.impactOccurred() }
    static func impact() { medium.impactOccurred() }
    static func select() { selection.selectionChanged() }
    static func success() { notification.notificationOccurred(.success) }
    static func warning() { notification.notificationOccurred(.warning) }
}

// MARK: - Native Swipe-Back Enabler（隐藏系统导航栏后保持 0 延迟左边缘右滑返回，杜绝根页卡死与内嵌滚动冲突）

private final class SafeInteractivePopDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav = navigationController else { return false }
        // 仅在二级及以上页面且当前没有进行中转场时允许右滑返回，彻底杜绝根页右滑假死
        return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 左边缘右滑优先于内嵌横向/纵向 ScrollView 滚动手势，保证边缘一划即回零延迟
        gestureRecognizer is UIScreenEdgePanGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer
    }
}

private enum InteractivePopStorage {
    static var delegateKey: UInt8 = 0
    static var contentPopOwnerKey: UInt8 = 0
}

private final class WeakControllerBox {
    weak var controller: UIViewController?
    init(_ controller: UIViewController) { self.controller = controller }
}

struct InteractivePopEnabler: UIViewControllerRepresentable {
    /// 默认关闭 iOS 26+ 全屏 `interactiveContentPopGestureRecognizer`，仅保留左边缘右滑返回，
    /// 彻底避免在会话内容区任意位置微斜滑动时把整个页面横向拖走。
    var disableContentPop: Bool = true

    func makeUIViewController(context: Context) -> Controller {
        let vc = Controller()
        vc.disableContentPop = disableContentPop
        return vc
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.disableContentPop = disableContentPop
        uiViewController.enablePopGesture()
    }

    final class Controller: UIViewController {
        var disableContentPop: Bool = true
        private weak var trackedNav: UINavigationController?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            enablePopGesture()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enablePopGesture()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            restoreContentPopIfOwner()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil {
                restoreContentPopIfOwner()
            } else {
                enablePopGesture()
            }
        }

        func enablePopGesture() {
            guard let nav = navigationController, let pop = nav.interactivePopGestureRecognizer else { return }
            trackedNav = nav
            let delegate: SafeInteractivePopDelegate
            if let existing = objc_getAssociatedObject(nav, &InteractivePopStorage.delegateKey) as? SafeInteractivePopDelegate {
                delegate = existing
            } else {
                delegate = SafeInteractivePopDelegate(navigationController: nav)
                objc_setAssociatedObject(nav, &InteractivePopStorage.delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            pop.isEnabled = true
            if pop.delegate !== delegate {
                pop.delegate = delegate
            }
            if #available(iOS 26.0, *), disableContentPop {
                nav.interactiveContentPopGestureRecognizer?.isEnabled = false
                objc_setAssociatedObject(nav, &InteractivePopStorage.contentPopOwnerKey, WeakControllerBox(self), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
        }

        private func restoreContentPopIfOwner() {
            guard disableContentPop, let nav = trackedNav ?? navigationController else { return }
            if #available(iOS 26.0, *) {
                let owner = (objc_getAssociatedObject(nav, &InteractivePopStorage.contentPopOwnerKey) as? WeakControllerBox)?.controller
                if owner == nil || owner === self {
                    nav.interactiveContentPopGestureRecognizer?.isEnabled = true
                    objc_setAssociatedObject(nav, &InteractivePopStorage.contentPopOwnerKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
            }
        }
    }
}

// MARK: - Glass & Surface Modifiers

struct GlassShapeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    var border: Color? = nil
    var borderWidth: CGFloat = 0.5

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
                .overlay {
                    if let border { shape.stroke(border, lineWidth: borderWidth) }
                }
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(border ?? Theme.lineControl, lineWidth: borderWidth))
        }
    }
}

extension View {
    func glassCapsule(interactive: Bool = true, border: Color? = nil, borderWidth: CGFloat = 0.5) -> some View {
        modifier(GlassShapeModifier(shape: Capsule(), interactive: interactive, border: border, borderWidth: borderWidth))
    }

    func glassRounded(_ radius: CGFloat, interactive: Bool = false, border: Color? = nil, borderWidth: CGFloat = 0.5) -> some View {
        modifier(GlassShapeModifier(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), interactive: interactive, border: border, borderWidth: borderWidth))
    }

    func surfaceCard(radius: CGFloat = 18, padding: CGFloat = 14) -> some View {
        self
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
    }

    /// 启用原生左边缘右滑返回手势（用于隐藏系统 navigationBar 的二级页面）。
    func enableSwipeBack() -> some View {
        background(InteractivePopEnabler().frame(width: 0, height: 0))
    }
}

// MARK: - Button Styles（墨色主按钮 + 白环次按钮）

struct PrimaryTintButtonStyle: ButtonStyle {
    var height: CGFloat = 48
    var radius: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 48 ? 16 : 14, weight: .semibold))
            .foregroundStyle(Theme.primaryLabel)
            .padding(.horizontal, 16)
            .frame(minHeight: height)
            .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

/// 实心墨色按钮（仅用于最关键的引导 CTA，如欢迎页配对）。
struct SolidPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 48
    var radius: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 48 ? 16 : 14.5, weight: .semibold))
            .foregroundStyle(Theme.onInkFill)
            .padding(.horizontal, 16)
            .frame(minHeight: height)
            .background(Theme.inkFill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.80 : 1)
    }
}

struct SecondaryRingButtonStyle: ButtonStyle {
    var height: CGFloat = 46
    var radius: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 44 ? 15 : 13.5, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.lineControl, lineWidth: 0.5))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct DangerTintButtonStyle: ButtonStyle {
    var height: CGFloat = 46
    var radius: CGFloat = 15

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 44 ? 15 : 13.5, weight: .semibold))
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 14)
            .frame(minHeight: height)
            .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Theme.dangerBorder, lineWidth: 0.5))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct QuietButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    var radius: CGFloat = 9

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 11)
            .frame(minHeight: height)
            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

// MARK: - Branded Micro-Components

struct AgentMark: View, Equatable {
    let agentId: String
    var size: CGFloat = 17

    var body: some View {
        if let asset = Self.asset(agentId) {
            Image(asset).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            // 与桌面端相同的通用标志，用于没有品牌图形的智能体。
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(Theme.attentionDot.opacity(0.14))
                .overlay(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous).stroke(Theme.attentionDot, lineWidth: max(1, size * 0.07)))
                .overlay(Image(systemName: "terminal").resizable().scaledToFit().foregroundStyle(Theme.attentionDot).padding(size * 0.24))
                .padding(size * 0.08)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    /// 图形由 tools/gen-agent-marks.mjs 从桌面端生成，不在这里手画。
    static func asset(_ agentId: String) -> String? {
        switch agentId.lowercased() {
        case "claude", "claude-code": return "agent-claude-code"
        case "antigravity", "agy": return "agent-antigravity"
        case let id where ["codex", "kimi", "gemini", "opencode", "qwen"].contains(id): return "agent-\(id)"
        default: return nil
        }
    }
}

/// 30pt 白底细边 Agent 圆盘（无阴影，列表 120fps）。
struct AgentDisc: View, Equatable {
    let agentId: String
    var size: CGFloat = 30
    var waiting: Bool = false
    var running: Bool = false
    var failed: Bool = false
    var cutoutColor: Color = Theme.app

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.card)
                .overlay(Circle().stroke(Theme.line, lineWidth: 0.5))
            AgentMark(agentId: agentId, size: size * 0.56)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .topTrailing) {
            if waiting {
                Circle()
                    .fill(Theme.attentionDot)
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(cutoutColor, lineWidth: 2))
                    .offset(x: 2, y: -2)
            } else if failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
                    .background(Circle().fill(cutoutColor).padding(-1))
                    .offset(x: 3, y: -3)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if running && !waiting {
                SquareSpinner(size: 10, tint: Theme.orange, cornerRadius: 2.8, lineWidth: 1.5)
                    .padding(2.5)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                    .offset(x: 4, y: 3)
            }
        }
    }
}

/// 呼吸三点（使用 TimelineView 驱动相位，避免折叠/展开 withAnimation 事务被 repeatForever 捕获导致垂直漂移）。
struct TypingDots: View, Equatable {
    var dotSize: CGFloat = 3.4
    var color: Color = Theme.orange

    static func == (lhs: TypingDots, rhs: TypingDots) -> Bool {
        lhs.dotSize == rhs.dotSize && lhs.color == rhs.color
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.2) {
                ForEach(0..<3, id: \.self) { i in
                    let raw = ((t - Double(i) * 0.16) / 1.1).truncatingRemainder(dividingBy: 1.0)
                    let phase = raw < 0 ? raw + 1.0 : raw
                    let wave = 0.5 - 0.5 * cos(phase * 2.0 * .pi)
                    Circle()
                        .fill(color)
                        .frame(width: dotSize, height: dotSize)
                        .opacity(0.28 + 0.72 * wave)
                        .scaleEffect(0.84 + 0.24 * wave)
                }
            }
            .frame(height: max(dotSize * 1.4, 8))
        }
        .fixedSize()
    }
}

struct HostGlyph: View, Equatable {
    let platform: String
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size, weight: .medium))
    }

    private var icon: String {
        switch platform.lowercased() {
        case "darwin", "macos": return "laptopcomputer"
        case "win32", "windows": return "desktopcomputer"
        default: return "server.rack"
        }
    }
}

struct ComputerPill: View, Equatable {
    let name: String
    let platform: String
    var alignment: Alignment = .trailing

    var body: some View {
        HStack(spacing: 3.5) {
            HostGlyph(platform: platform, size: 10)
            Text(name).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Theme.ink3)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.subtle, in: Capsule())
        .frame(maxWidth: 132, alignment: alignment)
    }
}

/// 圆形玻璃按钮（42pt / 44pt），角标放在独立外层 ZStack + zIndex(10)，杜绝 iOS 26/27 液态玻璃遮压红点。
struct GlassCircleButton: View {
    let systemName: String
    var size: CGFloat = 42
    var badgeCount: Int = 0
    var action: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button {
                Haptics.tap()
                action()
            } label: {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.41, weight: .medium))
                    .foregroundStyle(Theme.ink)
                    .frame(width: size, height: size)
                    .glassCapsule(interactive: true)
            }
            .buttonStyle(.plain)

            if badgeCount > 0 {
                Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Theme.attentionDot, in: Capsule())
                    .overlay(Capsule().stroke(Theme.app, lineWidth: 1.5))
                    .offset(x: 5, y: -4)
                    .allowsHitTesting(false)
                    .zIndex(10)
            }
        }
    }
}

/// 6 位配对确认码（3 + 3 分组等宽大字）。
struct PairCodeDigits: View {
    let code: String?
    var fontSize: CGFloat = 42

    var body: some View {
        let valid = code.flatMap { $0.count == 6 ? $0 : nil }
        HStack(spacing: fontSize * 0.36) {
            if let valid {
                Text(String(valid.prefix(3))).kerning(fontSize * 0.04)
                Text(String(valid.suffix(3))).kerning(fontSize * 0.04)
            } else {
                Text("---").foregroundStyle(Theme.faint)
                Text("---").foregroundStyle(Theme.faint)
            }
        }
        .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity)
        .padding(.vertical, fontSize * 0.42)
        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct ToastBanner: View {
    let toast: ToastMessage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(toast.isError ? Theme.danger : Theme.ok)
            Text(toast.text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.raised, in: Capsule())
        .overlay(Capsule().stroke(Theme.lineControl, lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.10), radius: 10, y: 4)
    }
}

// MARK: - Format（内置 NSCache，避免滚动期反复解析 ISO8601）

enum Format {
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    private static let dateCache: NSCache<NSString, NSDate> = {
        let c = NSCache<NSString, NSDate>()
        c.countLimit = 512
        return c
    }()

    static func date(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let key = s as NSString
        if let hit = dateCache.object(forKey: key) { return hit as Date }
        if let parsed = isoFrac.date(from: s) ?? isoPlain.date(from: s) {
            dateCache.setObject(parsed as NSDate, forKey: key)
            return parsed
        }
        return nil
    }

    static func relative(_ s: String?) -> String {
        guard let d = date(s) else { return "" }
        return relativeDate(d)
    }

    static func relativeDate(_ d: Date) -> String {
        let sec = max(0, Date().timeIntervalSince(d))
        if sec < 45 { return "刚刚" }
        if sec < 3600 { return "\(Int(sec / 60)) 分钟前" }
        if sec < 86400 { return "\(Int(sec / 3600)) 小时前" }
        if sec < 86400 * 7 { return "\(Int(sec / 86400)) 天前" }
        return d.formatted(.dateTime.month().day())
    }

    static func time(_ s: String?) -> String {
        guard let d = date(s) else { return "—" }
        return d.formatted(.dateTime.month().day().hour().minute())
    }

    static func greeting(for hostName: String?) -> String {
        if let hostName { return "在 \(hostName) 上" }
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "早上好"
        case 12..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    static func number(_ n: Double?) -> String {
        guard let n else { return "—" }
        if n >= 100_000_000 { return String(format: "%.1f亿", n / 100_000_000) }
        if n >= 10_000 { return String(format: "%.1f万", n / 10_000) }
        return String(Int(n))
    }
}

enum PlatformNames {
    static let map: [String: String] = [
        "xhs": "小红书", "douyin": "抖音", "tiktok": "TikTok", "bilibili": "B 站", "kuaishou": "快手",
        "weibo": "微博", "xianyu": "闲鱼", "taobao": "淘宝", "jd": "京东", "x": "X", "youtube": "YouTube",
        "12306": "12306", "jimeng": "即梦", "maoyan": "猫眼", "mteam": "M-Team", "discord": "Discord",
        "juejin": "掘金", "zhihu": "知乎", "qq": "QQ", "all": "全平台",
    ]

    static func name(_ id: String) -> String { map[id] ?? id }

    static func color(_ id: String) -> Color {
        switch id {
        case "xhs": return Color(hex: 0xFF2442)
        case "douyin": return Color(light: 0x1F1F1F, dark: 0xE5E5EA)
        case "bilibili": return Color(hex: 0xFB7299)
        case "weibo": return Color(hex: 0xE6162D)
        case "zhihu": return Color(hex: 0x0066FF)
        case "juejin": return Color(hex: 0x1E80FF)
        case "x": return Color(light: 0x111111, dark: 0xE5E5EA)
        case "youtube": return Color(hex: 0xFF0000)
        default: return Color(hex: 0xF2581B)
        }
    }
}
