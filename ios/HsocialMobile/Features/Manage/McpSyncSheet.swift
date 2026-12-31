import SwiftUI

/// 跨设备无密钥 MCP 同步抽屉（对齐桌面端 McpSyncModal.tsx）：
/// - 仅同步服务定义与策略，绝不跨机传输 API Key、Header 或 OAuth 令牌；
/// - 同步后若目标主机需要 OAuth，可直接一键在手机浏览器为其代办 OAuth 2.1 授权！
struct McpSyncSheet: View {
    @Environment(\.dismiss) private var dismiss
    let client: ManageClient
    let item: McpV2InstanceView
    var onRemoteOAuth: ((_ targetHostId: String, _ targetInstanceId: String) async -> Void)? = nil

    @State private var selectedIds: Set<String> = []
    @State private var includePolicy = true
    @State private var includeDisabledTools = true
    @State private var syncing = false
    @State private var oauthBusyHostId: String? = nil
    @State private var results: [McpV2SyncPeerResult]? = nil

    private var targetHosts: [ControlTarget] {
        client.model.controlTargets.filter { $0.hostId != client.hostId && $0.usable }
    }

    private var resultMap: [String: McpV2SyncPeerResult] {
        Dictionary(uniqueKeysWithValues: (results ?? []).map { ($0.hostId, $0) })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Zero-secret guarantee banner
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.ok)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("来源设备：\(client.target?.name ?? client.hostId)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("仅同步服务定义与策略，绝不跨设备传输 API Key、Bearer Token 或 OAuth 令牌。同步后可直接为目标设备代办 OAuth 授权。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.ink3)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))

                    // Target Hosts
                    CardSection(title: "选择目标设备 (\(selectedIds.count)/\(targetHosts.count))") {
                        if targetHosts.isEmpty {
                            EmptyRow(icon: "laptopcomputer.and.iphone", text: "当前没有其他在线的已配对电脑或服务器。")
                        } else {
                            ForEach(Array(targetHosts.enumerated()), id: \.element.id) { idx, target in
                                if idx > 0 { RowDivider(inset: 52) }
                                let checked = selectedIds.contains(target.hostId)
                                let rec = resultMap[target.hostId]
                                VStack(alignment: .leading, spacing: 8) {
                                    Button {
                                        guard !syncing else { return }
                                        Haptics.select()
                                        if checked { selectedIds.remove(target.hostId) } else { selectedIds.insert(target.hostId) }
                                    } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 20))
                                                .foregroundStyle(checked ? Theme.ink : Theme.faint)
                                            IconTile(
                                                systemName: target.isLinuxNode ? "server.rack" : "desktopcomputer",
                                                color: Theme.ink2,
                                                size: 34
                                            )
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(target.name)
                                                    .font(.system(size: 15, weight: .medium))
                                                    .foregroundStyle(Theme.ink)
                                                Text([
                                                    target.isLinuxNode ? "无头服务器" : target.platform,
                                                    target.hasFullAccess ? "完全访问" : "权限不足（需完全访问）",
                                                ].joined(separator: " · "))
                                                .font(.system(size: 12))
                                                .foregroundStyle(target.hasFullAccess ? Theme.ink3 : Theme.attentionText)
                                            }
                                            Spacer(minLength: 4)
                                            if let rec {
                                                statusBadge(for: rec)
                                            }
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if let rec, rec.status == "needs_auth",
                                       let targetInstId = rec.targetInstanceId,
                                       let onRemoteOAuth {
                                        HStack {
                                            Spacer()
                                            Button {
                                                Task {
                                                    oauthBusyHostId = target.hostId
                                                    defer { oauthBusyHostId = nil }
                                                    await onRemoteOAuth(target.hostId, targetInstId)
                                                }
                                            } label: {
                                                HStack(spacing: 5) {
                                                    if oauthBusyHostId == target.hostId {
                                                        SquareSpinner(size: 11, tint: Theme.ink2)
                                                    } else {
                                                        Image(systemName: "arrow.up.right.square").font(.system(size: 11.5))
                                                    }
                                                    Text("代办 OAuth 授权")
                                                }
                                            }
                                            .buttonStyle(PillButtonStyle(solid: true))
                                            .disabled(oauthBusyHostId != nil)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.bottom, 10)
                                    }
                                }
                            }
                        }
                    } trailing: {
                        if !targetHosts.isEmpty {
                            Button(selectedIds.count == targetHosts.count ? "取消全选" : "全选") {
                                Haptics.select()
                                if selectedIds.count == targetHosts.count {
                                    selectedIds.removeAll()
                                } else {
                                    selectedIds = Set(targetHosts.map(\.hostId))
                                }
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.link)
                            .disabled(syncing)
                        }
                    }

                    // Options
                    CardSection(title: "同步内容") {
                        VStack(spacing: 0) {
                            Toggle("同步共享与智能体范围策略", isOn: $includePolicy)
                                .tint(Theme.online)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 48)
                            RowDivider(inset: 14)
                            Toggle("同步已禁用的工具列表", isOn: $includeDisabledTools)
                                .tint(Theme.online)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 48)
                        }
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.ink)
                        .disabled(syncing)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("同步「\(item.name)」")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(syncing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if syncing {
                        SquareSpinner(size: 14, tint: Theme.ink2)
                    } else {
                        Button("开始同步") {
                            Task { await runSync() }
                        }
                        .fontWeight(.semibold)
                        .disabled(selectedIds.isEmpty || targetHosts.isEmpty)
                    }
                }
            }
        }
        .onAppear {
            if selectedIds.isEmpty {
                selectedIds = Set(targetHosts.filter(\.hasFullAccess).map(\.hostId))
            }
        }
    }

    @ViewBuilder
    private func statusBadge(for r: McpV2SyncPeerResult) -> some View {
        switch r.status {
        case "synced":
            StatusChip(text: "已同步", tone: .good, icon: "checkmark")
        case "updated":
            StatusChip(text: "已更新", tone: .good, icon: "checkmark")
        case "already_exists":
            StatusChip(text: "已存在")
        case "needs_auth":
            StatusChip(text: "待 OAuth", tone: .attention)
        case "needs_config":
            let count = r.missingKeys?.count ?? 0
            StatusChip(text: count > 0 ? "待填 \(count) 密钥" : "待填密钥", tone: .attention, icon: "key.fill")
        case "unsupported":
            StatusChip(text: "暂不支持")
        default:
            StatusChip(text: r.error ?? "失败", tone: .attention)
        }
    }

    private func runSync() async {
        let ordered = targetHosts.map(\.hostId).filter { selectedIds.contains($0) }
        guard !ordered.isEmpty else { return }
        syncing = true
        defer { syncing = false }
        do {
            let res = try await client.syncMcp(
                instanceId: item.id,
                includePolicy: includePolicy,
                includeDisabledTools: includeDisabledTools,
                targetHostIds: ordered
            )
            results = res
            let okCount = res.filter(\.ok).count
            Haptics.success()
            client.model.showToast(
                icon: okCount == res.count ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                text: "跨设备同步完成：\(okCount)/\(res.count) 台成功",
                isError: okCount == 0
            )
        } catch {
            client.model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}
