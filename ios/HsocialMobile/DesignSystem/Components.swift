import SwiftUI

// 管理、遥控和个人页共用的组件：图标块、状态标签、分组卡片、开关行、统一圆角方形 Loading。

/// 统一圆角方形流光加载指示器（对齐桌面端 `.ks-wf-sq-spinner` / `.ks-orbit-frame`）。
/// 采用透明镂空蒙版，适配纯白卡片、暗色表面、实心按钮与毛玻璃等任意背景，并遵循减弱动态效果设置。
struct SquareSpinner: View, Equatable {
    var size: CGFloat = 14
    var tint: Color = Theme.ink2
    var secondaryTint: Color? = nil
    var cornerRadius: CGFloat? = nil
    var lineWidth: CGFloat? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    static func == (lhs: SquareSpinner, rhs: SquareSpinner) -> Bool {
        lhs.size == rhs.size && lhs.cornerRadius == rhs.cornerRadius && lhs.lineWidth == rhs.lineWidth
    }

    var body: some View {
        let radius = cornerRadius ?? max(2.8, size * 0.28)
        let stroke = lineWidth ?? max(1.5, min(2.6, size * 0.145))
        let tip = secondaryTint ?? tint

        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(tint.opacity(reduceMotion ? 0.45 : 0.18), lineWidth: stroke)

            if reduceMotion {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .trim(from: 0.0, to: 0.28)
                    .stroke(tint, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .padding(stroke * 0.5)
            } else {
                AngularGradient(
                    gradient: Gradient(stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .clear, location: 0.54),
                        .init(color: tint.opacity(0.42), location: 0.72),
                        .init(color: tint, location: 0.88),
                        .init(color: tip, location: 0.96),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: .center
                )
                .frame(width: size * 2.3, height: size * 2.3)
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .frame(width: size, height: size)
                .mask(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(lineWidth: stroke)
                )
                .onAppear {
                    spinning = false
                    withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                        spinning = true
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 圆角图标块。
struct IconTile: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 38
    var body: some View {
        Image(systemName: systemName).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 平台与 MCP 的品牌块，配色与桌面端市场一致。没有图形的用首字母。
struct BrandTile: View {
    let id: String
    let name: String
    var size: CGFloat = 40

    private static let marks: Set<String> = ["x", "tiktok", "youtube"]
    private static let mcp: [(key: String, color: UInt32, glyph: String)] = [
        ("context7", 0x0F766E, "C7"), ("memory", 0x7C3AED, "MG"), ("sequential", 0x0284C7, "ST"), ("playwright", 0x15803D, "PW"),
        ("cloudflare", 0xF97316, "CF"), ("notion", 0x111827, "N"), ("linear", 0x4F46E5, "LN"), ("sentry", 0x5B21B6, "SE"),
        ("stripe", 0x635BFF, "S"), ("vercel", 0x09090B, "▲"), ("figma", 0x0F172A, "FG"), ("supabase", 0x059669, "SB"),
        ("chrome", 0x2563EB, "CR"), ("github", 0x18181B, "GH"),
    ]
    private var style: (color: Color, glyph: String) {
        let key = id.lowercased()
        switch key {
        case "x": return (Color(hex: 0x111113), "")
        case "tiktok": return (Color(hex: 0x11131C), "")
        case "youtube": return (Color(hex: 0xE8231B), "")
        default: break
        }
        if PlatformNames.map[key] != nil { return (key == "douyin" ? Color(hex: 0x11131C) : PlatformNames.color(key), String(PlatformNames.name(key).prefix(1))) }
        if let hit = Self.mcp.first(where: { key.contains($0.key) || name.lowercased().contains($0.key) }) { return (Color(hex: hit.color), hit.glyph) }
        return (Color(hex: 0x52525B), String(name.prefix(1)).uppercased())
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        ZStack {
            shape.fill(style.color)
            if Self.marks.contains(id.lowercased()) {
                Image("platform-\(id.lowercased())").resizable().scaledToFit().padding(size * 0.25)
            } else {
                Text(style.glyph).font(.system(size: size * (style.glyph.count > 1 ? 0.34 : 0.42), weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay(shape.stroke(Color.white.opacity(0.10), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

struct StatusChip: View {
    enum Tone { case good, attention, neutral
        var fg: Color { self == .good ? Theme.successText : self == .attention ? Theme.attentionText : Theme.ink3 }
        var bg: Color { self == .good ? Theme.okTint : self == .attention ? Theme.attentionTint : Theme.subtle }
    }
    let text: String
    var tone: Tone = .neutral
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .semibold)) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(tone.fg)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(tone.bg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// 标题 + 卡片 + 说明。
struct CardSection<Content: View, Trailing: View>: View {
    var title: String? = nil
    var note: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    trailing()
                }.padding(.horizontal, 4)
            }
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
            if let note { Text(note).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).padding(.horizontal, 6) }
        }
    }
}
extension CardSection where Trailing == EmptyView {
    init(title: String? = nil, note: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, note: note, content: content, trailing: { EmptyView() })
    }
}

/// 卡片里的一行：左侧图形、标题、说明和右侧控件。
struct CardRow<Lead: View, Trail: View>: View {
    let title: String
    var detail: String? = nil
    var chip: StatusChip? = nil
    @ViewBuilder let lead: () -> Lead
    @ViewBuilder let trail: () -> Trail
    var body: some View {
        HStack(spacing: 12) {
            lead()
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 15.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                if let detail, !detail.isEmpty { Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineLimit(2) }
                chip
            }
            Spacer(minLength: 6)
            trail()
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct RowDivider: View {
    var inset: CGFloat = 66
    var body: some View { Rectangle().fill(Theme.lineSubtle).frame(height: 0.5).padding(.leading, inset) }
}

struct Chevron: View {
    var body: some View { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint).accessibilityHidden(true) }
}

/// 小号胶囊按钮，用于行内的安装、更新、导入。
struct PillButtonStyle: ButtonStyle {
    var solid = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(solid ? Theme.onInkFill : Theme.ink)
            .padding(.horizontal, 15).frame(height: 32)
            .background(solid ? Theme.inkFill : Theme.subtle, in: Capsule())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .frame(minHeight: 44).contentShape(Rectangle())
    }
}

/// 横向筛选标签。
struct FilterTabs<T: Hashable>: View {
    @Binding var selection: T
    let items: [(T, String)]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.0) { value, title in
                    let on = value == selection
                    Button { Haptics.select(); withAnimation(.snappy(duration: 0.2)) { selection = value } } label: {
                        Text(title).font(.system(size: 14, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? Theme.onInkFill : Theme.ink2)
                            .padding(.horizontal, 15).frame(height: 36)
                            .background(on ? Theme.inkFill : Theme.card, in: Capsule())
                            .overlay(Capsule().stroke(on ? .clear : Theme.line, lineWidth: 0.5))
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }.padding(.horizontal, 16)
        }.padding(.horizontal, -16)
    }
}

/// 输入框外观。
extension View {
    func inputField() -> some View {
        font(.system(size: 15)).foregroundStyle(Theme.ink).padding(.horizontal, 13).padding(.vertical, 12)
            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension AgentMark {
    /// 图表里每个智能体固定一种颜色，不随排名变化。
    static func chartColor(_ id: String) -> Color {
        switch id {
        case "codex": return Color(light: 0x257DE0, dark: 0x338CED)
        case "claude-code", "claude": return Color(light: 0xF47230, dark: 0xE76624)
        case "antigravity": return Color(light: 0x00B894, dark: 0x00A888)
        case "kimi": return Color(light: 0xF2A600, dark: 0xD28E05)
        case "gemini": return Color(light: 0xEE7FAC, dark: 0xE24D8B)
        case "opencode": return Color(light: 0x008A17, dark: 0x0AAC23)
        case "qwen": return Color(light: 0x6A4CE2, dark: 0x9887EF)
        default: return Theme.faint
        }
    }
    static let chartOrder = ["codex", "claude-code", "antigravity", "kimi", "gemini", "opencode", "qwen"]
}
