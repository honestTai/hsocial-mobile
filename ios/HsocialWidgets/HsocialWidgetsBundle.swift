import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct HsocialWidgetsBundle: WidgetBundle {
    var body: some Widget {
        HsocialLiveActivityWidget()
    }
}

struct HsocialLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HsocialActivityAttributes.self) { context in
            LockScreenLiveActivityView(
                attributes: context.attributes,
                state: context.state
            )
            .widgetURL(deepLink(for: context.state))
            .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.92))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let accent = phaseColor(state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(accent.opacity(0.22))
                                .frame(width: 24, height: 24)
                            Image(systemName: phaseIcon(state.phase, isSchedule: state.isSchedule == true))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(state.hostName ?? context.attributes.hostName)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if state.isSchedule == true {
                                    Text("定时")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(accent.opacity(0.2), in: Capsule())
                                }
                            }
                            Text(state.agentName.isEmpty ? "hsocial" : state.agentName)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if state.pendingCount > 0 {
                            Text("\(state.pendingCount) 待处理")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.35))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color(red: 1.0, green: 0.45, blue: 0.15).opacity(0.2), in: Capsule())
                        } else if state.phase == "running" {
                            Text(state.startedAt ?? state.updatedAt, style: .timer)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color(red: 0.56, green: 0.78, blue: 1.0))
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        } else {
                            Text(phaseLabel(state.phase))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(accent)
                        }
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(accent)
                                .frame(width: 6, height: 6)
                            Text(state.statusText)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if state.runningCount > 0 {
                                Text("\(state.runningCount) 运行中")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                    StepBar(state: state).padding(.horizontal, 4)
                    ApprovalButtons(state: state)
                }
            } compactLeading: {
                Image(systemName: phaseIcon(state.phase, isSchedule: state.isSchedule == true))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.leading, 2)
            } compactTrailing: {
                if state.pendingCount > 0 {
                    Text("等你处理")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.35))
                        .monospacedDigit()
                } else if state.phase == "running" {
                    Text(state.startedAt ?? state.updatedAt, style: .timer)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.56, green: 0.78, blue: 1.0))
                        .monospacedDigit()
                        .frame(maxWidth: 44)
                } else {
                    Text(phaseLabel(state.phase))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                }
            } minimal: {
                Image(systemName: phaseIcon(state.phase, isSchedule: state.isSchedule == true))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .widgetURL(deepLink(for: state))
            .keylineTint(accent)
        }
    }

    private func deepLink(for state: HsocialActivityAttributes.ContentState) -> URL? {
        var comps = URLComponents()
        comps.scheme = "hsocial"
        comps.host = "live"
        var items: [URLQueryItem] = []
        if let hid = state.hostId, !hid.isEmpty {
            items.append(URLQueryItem(name: "hostId", value: hid))
        }
        if let sid = state.sessionId, !sid.isEmpty {
            items.append(URLQueryItem(name: "sessionId", value: sid))
        }
        if state.routeKind == "schedules", (state.sessionId?.isEmpty ?? true) {
            items.append(URLQueryItem(name: "tab", value: "schedules"))
        } else if state.pendingCount > 0 && (state.sessionId?.isEmpty ?? true) {
            items.append(URLQueryItem(name: "tab", value: "inbox"))
        }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.url
    }
}

private struct LockScreenLiveActivityView: View {
    let attributes: HsocialActivityAttributes
    let state: HsocialActivityAttributes.ContentState

    var body: some View {
        let accent = phaseColor(state.phase)
        VStack(spacing: 10) {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accent.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: phaseIcon(state.phase, isSchedule: state.isSchedule == true))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(state.hostName ?? attributes.hostName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                    if state.isSchedule == true {
                        Text("定时")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(accent.opacity(0.2), in: Capsule())
                    }
                    if !state.agentName.isEmpty {
                        Text("· \(state.agentName)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
                Text(state.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(state.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 4) {
                if state.pendingCount > 0 {
                    Text("\(state.pendingCount) 待处理")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.35))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(red: 1.0, green: 0.45, blue: 0.15).opacity(0.22), in: Capsule())
                } else if state.phase == "running" {
                    Text(state.startedAt ?? state.updatedAt, style: .timer)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(red: 0.56, green: 0.78, blue: 1.0))
                        .monospacedDigit()
                } else {
                    Text(phaseLabel(state.phase))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                }

                if state.runningCount > 0 {
                    Text("\(state.runningCount) 运行中")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        StepBar(state: state)
        ApprovalButtons(state: state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

/// 「第 n / m 步」进度，只有智能体给出计划时显示。
private struct StepBar: View {
    let state: HsocialActivityAttributes.ContentState
    var body: some View {
        if let done = state.stepDone, let total = state.stepTotal, total > 0 {
            HStack(spacing: 8) {
                ProgressView(value: Double(min(done, total)), total: Double(total)).tint(phaseColor(state.phase))
                Text("\(min(done + 1, total)) / \(total) 步").font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.65))
            }
        }
    }
}

private struct ApprovalButtons: View {
    let state: HsocialActivityAttributes.ContentState
    var body: some View {
        if state.phase == "pending", let host = state.hostId, let session = state.sessionId, let id = state.permissionId {
            HStack(spacing: 10) {
                Button(intent: RejectIntent(hostId: host, sessionId: session, permissionId: id)) {
                    Text("拒绝").font(.system(size: 14, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 34)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                if state.canAllow == true {
                    Button(intent: AllowOnceIntent(hostId: host, sessionId: session, permissionId: id)) {
                        Text("允许").font(.system(size: 14, weight: .semibold)).foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 34)
                            .background(.white, in: Capsule())
                    }
                } else {
                    Text("打开 App 查看完整命令").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.plain).foregroundStyle(.white)
        }
    }
}

private func phaseColor(_ phase: String) -> Color {
    switch phase {
    case "pending": return Color(red: 0.98, green: 0.45, blue: 0.18)
    case "completed": return Color(red: 0.25, green: 0.78, blue: 0.52)
    case "failed": return Color(red: 0.92, green: 0.38, blue: 0.36)
    default: return Color(red: 0.36, green: 0.64, blue: 1.0)
    }
}

private func phaseIcon(_ phase: String, isSchedule: Bool = false) -> String {
    switch phase {
    case "pending": return "exclamationmark.circle.fill"
    case "completed": return "checkmark.circle.fill"
    case "failed": return "xmark.circle.fill"
    default: return isSchedule ? "calendar.badge.clock" : "sparkles"
    }
}

private func phaseLabel(_ phase: String) -> String {
    switch phase {
    case "pending": return "等你处理"
    case "completed": return "已完成"
    case "failed": return "已失败"
    default: return "运行中"
    }
}
