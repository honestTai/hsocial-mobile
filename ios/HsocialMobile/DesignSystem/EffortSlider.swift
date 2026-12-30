import SafariServices
import SwiftUI

/// 可拖拽阶梯式思考强度滑块（与桌面端 EffortSlider.tsx 保持 1:1 交互语义）：
/// - 支持顺滑手指拖拽与直接点选轨道/刻度标签，跨越档位触发 `Haptics.select()`；
/// - 完整支持 Codex `persistent`（持久深思 ∞）及 `auto`（自动）档位与当前档位说明。
struct EffortSlider: View {
    let options: [EffortOption]
    @Binding var selection: String?
    var defaultEffort: String? = nil
    var allowAuto: Bool = false
    var compact: Bool = false
    var disabled: Bool = false
    var label: String = "思考强度"
    var onCommit: (() -> Void)? = nil

    @State private var dragging = false

    private struct Stop: Identifiable, Hashable {
        let value: String? // nil == auto
        let label: String
        let description: String?
        var id: String { value ?? "__auto__" }
    }

    private var stops: [Stop] {
        var list: [Stop] = []
        if allowAuto {
            list.append(Stop(value: nil, label: "自动", description: effortDescription("auto")))
        }
        var seen = Set<String>()
        for opt in options {
            let clean = opt.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            let shortLabel: String
            if clean.lowercased() == "persistent" {
                shortLabel = "∞"
            } else {
                shortLabel = opt.label.isEmpty ? effortDisplay(clean) : opt.label
            }
            list.append(Stop(value: clean, label: shortLabel, description: opt.description ?? effortDescription(clean)))
        }
        return list
    }

    private var normalizedValue: String? {
        let validIds = Set(options.map(\.id))
        if allowAuto {
            if let selection, validIds.contains(selection) { return selection }
            return nil
        }
        if let selection, validIds.contains(selection) { return selection }
        if let defaultEffort, validIds.contains(defaultEffort) { return defaultEffort }
        return options.first?.id
    }

    private var activeIndex: Int {
        guard !stops.isEmpty else { return 0 }
        return stops.firstIndex(where: { $0.value == normalizedValue }) ?? 0
    }

    private var effectiveEffort: String? {
        normalizedValue ?? defaultEffort ?? options.first?.id
    }

    private var isPersistent: Bool {
        effectiveEffort?.lowercased() == "persistent"
    }

    private var activeBadgeText: String {
        if normalizedValue == nil, let eff = effectiveEffort {
            return "自动（\(effortDisplay(eff))）"
        }
        if let eff = effectiveEffort {
            return effortDisplay(eff)
        }
        return "自动"
    }

    private var activeDescription: String {
        if let opt = options.first(where: { $0.id == effectiveEffort }), let desc = opt.description, !desc.isEmpty {
            return desc
        }
        if let eff = effectiveEffort {
            return effortDescription(eff)
        }
        return ""
    }

    private func commitIndex(_ rawIndex: Int, notifyOnFinish: Bool = false) {
        guard !disabled, !stops.isEmpty else { return }
        let idx = min(max(0, rawIndex), stops.count - 1)
        let next = stops[idx].value
        if next != normalizedValue {
            Haptics.select()
            selection = next
            if notifyOnFinish { onCommit?() }
        } else if notifyOnFinish {
            onCommit?()
        }
    }

    var body: some View {
        let list = stops
        if !list.isEmpty {
            let count = list.count
            let progress = count <= 1 ? 1.0 : CGFloat(activeIndex) / CGFloat(count - 1)

            VStack(alignment: .leading, spacing: compact ? 8 : 10) {
                // Header: label + active value pill
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        if compact {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.ink3)
                        }
                        Text(label)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                        if compact {
                            Text("（拖动或点选）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.faint)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 4) {
                        if isPersistent {
                            Image(systemName: "infinity")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(activeBadgeText)
                            .lineLimit(1)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                }

                // Tactile draggable track
                GeometryReader { geo in
                    let inset: CGFloat = 10
                    let usable = max(1, geo.size.width - inset * 2)
                    let thumbX = inset + usable * progress

                    ZStack(alignment: .leading) {
                        // Track background
                        Capsule()
                            .fill(Theme.subtle)
                            .frame(height: 5)
                            .padding(.horizontal, inset)

                        // Filled track
                        Capsule()
                            .fill(Theme.inkFill)
                            .frame(width: max(5, usable * progress), height: 5)
                            .padding(.leading, inset)

                        // Stop ticks
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, _ in
                            let frac = count <= 1 ? 1.0 : CGFloat(idx) / CGFloat(count - 1)
                            let passed = idx <= activeIndex
                            Circle()
                                .fill(passed ? Theme.inkFill : Theme.lineControl)
                                .frame(width: passed ? 7 : 6, height: passed ? 7 : 6)
                                .position(x: inset + usable * frac, y: geo.size.height / 2)
                        }

                        // Elevated thumb
                        Circle()
                            .fill(Theme.raised)
                            .frame(width: dragging ? 22 : 19, height: dragging ? 22 : 19)
                            .overlay(Circle().stroke(Theme.ink.opacity(dragging ? 0.45 : 0.22), lineWidth: dragging ? 1.5 : 0.8))
                            .shadow(color: Color.black.opacity(dragging ? 0.20 : 0.12), radius: dragging ? 6 : 3, y: 1.5)
                            .position(x: thumbX, y: geo.size.height / 2)
                            .animation(.snappy(duration: 0.14), value: dragging)
                            .animation(.snappy(duration: 0.16), value: activeIndex)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard !disabled else { return }
                                if !dragging { dragging = true }
                                let ratio = min(max(0, (value.location.x - inset) / usable), 1)
                                let idx = count <= 1 ? 0 : Int((ratio * CGFloat(count - 1)).rounded())
                                commitIndex(idx, notifyOnFinish: false)
                            }
                            .onEnded { value in
                                guard !disabled else { return }
                                dragging = false
                                let ratio = min(max(0, (value.location.x - inset) / usable), 1)
                                let idx = count <= 1 ? 0 : Int((ratio * CGFloat(count - 1)).rounded())
                                commitIndex(idx, notifyOnFinish: true)
                            }
                    )
                }
                .frame(height: 28)

                // Clickable stop labels
                HStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, stop in
                        let isActive = idx == activeIndex
                        let alignment: Alignment = idx == 0 ? .leading : (idx == count - 1 ? .trailing : .center)
                        Button {
                            commitIndex(idx, notifyOnFinish: true)
                        } label: {
                            Group {
                                if stop.value?.lowercased() == "persistent" {
                                    Image(systemName: "infinity")
                                        .font(.system(size: 12, weight: isActive ? .bold : .medium))
                                } else {
                                    Text(stop.label)
                                        .font(.system(size: count >= 6 ? 10.5 : 11.5, weight: isActive ? .semibold : .regular))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                            }
                            .foregroundStyle(isActive ? Theme.ink : Theme.ink3)
                            .frame(maxWidth: .infinity, alignment: alignment)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(disabled)
                    }
                }

                if !activeDescription.isEmpty {
                    Text(activeDescription)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(2)
                }
            }
            .opacity(disabled ? 0.5 : 1)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(label)，当前 \(activeBadgeText)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: commitIndex(activeIndex + 1, notifyOnFinish: true)
                case .decrement: commitIndex(activeIndex - 1, notifyOnFinish: true)
                @unknown default: break
                }
            }
        }
    }
}

/// 统一承载 OAuth 2.1 / Google 授权页的内置 Safari Sheet，授权完成后由回环监听自动关闭。
struct SafariOAuthSheet: UIViewControllerRepresentable {
    let url: URL
    var onDismiss: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: onDismiss) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let vc = SFSafariViewController(url: url, configuration: config)
        vc.dismissButtonStyle = .cancel
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {
        context.coordinator.onDismiss = onDismiss
    }

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        var onDismiss: (() -> Void)?
        init(onDismiss: (() -> Void)?) { self.onDismiss = onDismiss }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onDismiss?()
        }
    }
}

/// 安全渲染市场远程 HTTPS 图标，加载失败或无图标时优雅回退本地品牌块。
struct RemoteMarketIconView<Fallback: View>: View {
    let url: URL?
    var size: CGFloat = 48
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        if let url {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .background(Theme.subtle)
                        .clipShape(shape)
                        .overlay(shape.stroke(Theme.lineSubtle, lineWidth: 0.5))
                default:
                    fallback()
                }
            }
            .frame(width: size, height: size)
        } else {
            fallback()
        }
    }
}
