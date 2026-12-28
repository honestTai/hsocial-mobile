import SwiftUI

/// 从任意页面点底部「待你处理」浮条弹出的快捷审批 Sheet：逐条一键处理，无需离开当前页面。
struct RequestSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onJumpToSession: (String, String?, String) -> Void

    @State private var index = 0
    @State private var busy = false

    private var items: [NeedsYouItem] { model.allPendingItems }
    private var current: NeedsYouItem? {
        guard !items.isEmpty else { return nil }
        return items[min(index, items.count - 1)]
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item = current {
                    VStack(alignment: .leading, spacing: 16) {
                        // 头部：Agent + 会话 + 电脑 + 分页
                        HStack(spacing: 10) {
                            AgentDisc(agentId: item.agentId, size: 34, waiting: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.sessionTitle)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(Format.relative(item.permission.at))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.ink3)
                                    ComputerPill(name: item.hostName, platform: item.hostPlatform, alignment: .leading)
                                }
                            }
                            Spacer()
                            if items.count > 1 {
                                pager
                            }
                        }

                        // 风险提示
                        HStack(spacing: 8) {
                            Image(systemName: item.isDestructive ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                                .foregroundStyle(item.isDestructive ? Theme.danger : Theme.attentionDot)
                            Text(item.isQuestion ? "智能体在等你回答" : item.permission.approvalTitle)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Spacer()
                            if item.isDestructive {
                                Text("高风险")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Theme.danger)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Theme.dangerTint, in: Capsule())
                                    .overlay(Capsule().stroke(Theme.dangerBorder, lineWidth: 0.5))
                            }
                        }

                        // 操作摘要可能来自命令、插件或文件传输。
                        ScrollView {
                            HStack(alignment: .top, spacing: 7) {
                                Text(item.commandHeadline)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(Theme.ink)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                        }
                        .frame(maxHeight: 160)
                        .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.line, lineWidth: 0.5))

                        Spacer(minLength: 4)

                        // 一键审批操作（50pt 饱满品牌蓝主按钮 + 次按钮）
                        if item.isQuestion {
                            Button { onJumpToSession(item.hostId, item.viaHostId, item.sessionId) } label: { Text("去回答").frame(maxWidth: .infinity) }
                                .buttonStyle(InkButtonStyle(height: 50, radius: 17))
                                .accessibilityIdentifier("request.answer")
                        } else {
                        VStack(spacing: 10) {
                            Button {
                                decide(item, "allow_once")
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark")
                                    Text("允许这次操作")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(InkButtonStyle(height: 50, radius: 17))
                            .accessibilityIdentifier("request.allowOnce")
                            .disabled(model.targetInfo(hostId: item.hostId, viaHostId: item.viaHostId)?.canConfirmWrites != true)

                            HStack(spacing: 10) {
                                Button {
                                    decide(item, "reject")
                                } label: {
                                    Label("拒绝", systemImage: "xmark").frame(maxWidth: .infinity)
                                }
                                .buttonStyle(DangerTintButtonStyle(height: 44, radius: 14))

                                if item.permission.onceOnly != true && model.targetInfo(hostId: item.hostId, viaHostId: item.viaHostId)?.canConfirmWrites == true {
                                    Button {
                                        decide(item, "allow_always")
                                    } label: {
                                        Text("本对话始终允许").frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(SecondaryRingButtonStyle(height: 44, radius: 14))
                                }
                            }

                            Button {
                                onJumpToSession(item.hostId, item.viaHostId, item.sessionId)
                            } label: {
                                Label("进入对话查看完整上下文", systemImage: "arrow.up.right.square")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.top, 4)
                            }
                            .buttonStyle(.plain)
                        }
                        .disabled(busy || !model.isTargetUsable(hostId: item.hostId, viaHostId: item.viaHostId))
                        }
                    }
                    .padding(20)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(Theme.ok)
                        Text("已全部处理").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { dismiss() }
                    }
                }
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("待你处理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var pager: some View {
        HStack(spacing: 6) {
            Button {
                index = max(0, index - 1)
            } label: {
                Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
            }
            .disabled(index == 0)

            Text("\(min(index + 1, items.count))/\(items.count)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.ink2)

            Button {
                index = min(items.count - 1, index + 1)
            } label: {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
            }
            .disabled(index >= items.count - 1)
        }
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.subtle, in: Capsule())
    }

    private func decide(_ item: NeedsYouItem, _ decision: String) {
        guard !busy else { return }
        busy = true
        Haptics.impact()
        Task {
            _ = await model.respondPermission(item, decision: decision)
            busy = false
            if items.isEmpty { dismiss() }
        }
    }
}
