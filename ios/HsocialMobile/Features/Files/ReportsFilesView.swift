import SwiftUI

/// 浏览各设备已共享的导出文件，按设备打开收件箱。
/// - 单次快照计算筛选与设备统计，彻底消除逐行重算 `allFiles` 的 O(n² log n) 开销；
/// - 导出文件列表直接挂载在 `LazyVStack` 中（不再被普通 `VStack` 的 `CardSection` 包裹），大目录零卡顿。
struct ReportsFilesView: View {
    @Environment(AppModel.self) private var model
    @Binding var path: [AppRoute]

    enum KindFilter: String, CaseIterable {
        case all = "全部"
        case docs = "报告/文档"
        case sheets = "表格"
        case web = "网页/图表"
        case images = "图片"
    }

    @State private var inboxTarget: ControlTarget?
    private let initialHostId: String?
    @State private var searchText = ""
    @State private var selectedKind: KindFilter = .all
    @State private var selectedDeviceHostId: String?

    init(path: Binding<[AppRoute]>, initialHostId: String? = nil) {
        _path = path
        self.initialHostId = initialHostId
        _selectedDeviceHostId = State(initialValue: initialHostId)
    }

    private func computeDeviceFilterOptions(
        targets: [ControlTarget],
        allFiles: [AggregatedFileItem]
    ) -> [(hostId: String, name: String, platform: String, count: Int)] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(targets.count)
        for item in allFiles { counts[item.hostId, default: 0] += 1 }
        return targets.compactMap { target in
            let c = counts[target.hostId] ?? 0
            guard c > 0 || target.online else { return nil }
            return (target.hostId, target.name, target.platform, c)
        }
    }

    private func computeFilteredFiles(from allFiles: [AggregatedFileItem]) -> [AggregatedFileItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasQuery = !q.isEmpty
        return allFiles.filter { item in
            if let dev = selectedDeviceHostId, item.hostId != dev { return false }
            if hasQuery
                && !item.file.name.lowercased().contains(q)
                && !item.hostName.lowercased().contains(q)
                && item.file.projectName?.lowercased().contains(q) != true {
                return false
            }
            switch selectedKind {
            case .all: return true
            case .docs: return ["markdown", "pdf", "docx", "pptx", "text", "json"].contains(item.file.kind)
            case .sheets: return ["xlsx", "csv"].contains(item.file.kind)
            case .web: return ["html", "svg"].contains(item.file.kind)
            case .images: return item.file.kind == "image"
            }
        }
    }

    var body: some View {
        // 单次快照：整个 body 周期仅读取一次聚合目录与设备列表
        let targets = model.controlTargets
        let allFiles = model.allFiles
        let totalPendingInbox = model.totalPendingInboxCount
        let deviceOptions = computeDeviceFilterOptions(targets: targets, allFiles: allFiles)
        let files = computeFilteredFiles(from: allFiles)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                headerSection
                    .padding(.horizontal, 20)
                    .padding(.top, 8)

                Menu {
                    ForEach(targets) { target in
                        let pending = model.pendingInboxCount(for: target.hostId)
                        Button { inboxTarget = target } label: {
                            Label(
                                pending > 0
                                    ? "\(target.name) · \(pending) 待下载"
                                    : target.name + " · " + target.routeCaption,
                                systemImage: target.isLinuxNode ? "server.rack" : "desktopcomputer"
                            )
                        }
                        .disabled(!target.usable)
                    }
                } label: {
                    CardSection {
                        CardRow(
                            title: "文件互传",
                            detail: targets.isEmpty
                                ? "先配对设备"
                                : totalPendingInbox > 0
                                    ? "\(totalPendingInbox) 个新文件待下载，点击选择设备查看"
                                    : "选择设备，收发手机和电脑上的文件"
                        ) {
                            IconTile(systemName: "arrow.up.arrow.down", color: totalPendingInbox > 0 ? Theme.orange : Theme.ok, size: 40)
                        } trail: {
                            HStack(spacing: 6) {
                                if totalPendingInbox > 0 {
                                    Text("\(totalPendingInbox)")
                                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Theme.orange, in: Capsule())
                                }
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Theme.ink3)
                            }
                        }
                    }
                }.padding(.horizontal, 16).disabled(targets.isEmpty)

                // 搜索框
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink3)
                    TextField("搜索报告、表格、PDF 或文件名…", text: $searchText)
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.ink)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.faint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 46)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                .padding(.horizontal, 16)

                // 设备筛选条
                if deviceOptions.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            deviceChip(hostId: nil, name: "全部设备", platform: nil, count: allFiles.count)
                            ForEach(deviceOptions, id: \.hostId) { dev in
                                deviceChip(hostId: dev.hostId, name: dev.name, platform: dev.platform, count: dev.count)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                // 格式筛选条
                FilterTabs(selection: $selectedKind, items: KindFilter.allCases.map { ($0, $0.rawValue) }).padding(.horizontal, 16)

                // 工作区生成的文件列表（真实 LazyVStack 虚拟化圆角卡片）
                if files.isEmpty {
                    emptyStateView
                        .padding(.top, 36)
                        .padding(.horizontal, 24)
                } else {
                    Text("导出文件 \(files.count)")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)
                        .padding(.bottom, -4)

                    LazyVStack(spacing: 0) {
                        let lastIdx = files.count - 1
                        ForEach(Array(files.enumerated()), id: \.element.id) { idx, item in
                            ReportFileRowView(
                                item: item,
                                isFirst: idx == 0,
                                isLast: idx == lastIdx,
                                onOpen: {
                                    Haptics.tap()
                                    path.append(.file(hostId: item.hostId, viaHostId: item.viaHostId, target: item.file.relPath, name: item.file.name))
                                }
                            )
                            .equatable()
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 36)
        }
        .background(Theme.desk)
        .sheet(item: $inboxTarget) { target in DeviceInboxView(target: target) }
        .refreshable {
            await model.refreshAllFiles()
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("文件与报告")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Button {
                    Haptics.tap()
                    Task { await model.refreshAllFiles() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.ink2)
                        .frame(width: 40, height: 40)
                        .background(Theme.card, in: Circle())
                        .overlay(Circle().stroke(Theme.line, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }
            Text("查看设备导出，传输文件或保存原件。")
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
        }
    }

    private func deviceChip(hostId: String?, name: String, platform: String?, count: Int) -> some View {
        let active = selectedDeviceHostId == hostId
        return Button {
            Haptics.select()
            withAnimation(.snappy(duration: 0.18)) { selectedDeviceHostId = hostId }
        } label: {
            HStack(spacing: 5) {
                if let platform {
                    HostGlyph(platform: platform, size: 11)
                }
                Text(name).lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(active ? Theme.primaryLabel.opacity(0.8) : Theme.faint)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? Theme.primaryLabel : Theme.ink2)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(active ? Theme.primaryFill : Theme.card, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.richtext")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.faint)
            Text("暂无可预览的文件或报告")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text("让 Agent 把 PPT、表格或报告保存到 exports/。使用项目目录时，请先在执行设备上打开导出共享。")
                .font(.system(size: 13.5))
                .foregroundStyle(Theme.ink3)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ReportFileRowView: View, Equatable {
    let item: AggregatedFileItem
    let isFirst: Bool
    let isLast: Bool
    let onOpen: () -> Void

    static func == (lhs: ReportFileRowView, rhs: ReportFileRowView) -> Bool {
        lhs.item == rhs.item && lhs.isFirst == rhs.isFirst && lhs.isLast == rhs.isLast
    }

    var body: some View {
        let color = kindTint(item.file.kind)
        let topRadius: CGFloat = isFirst ? 20 : 0
        let bottomRadius: CGFloat = isLast ? 20 : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )

        VStack(spacing: 0) {
            if !isFirst {
                RowDivider(inset: 68)
            }
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(color.opacity(0.12))
                        Image(systemName: item.file.iconName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(color)
                    }
                    .frame(width: 38, height: 38)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.file.projectName.map { "\($0) / \(item.file.name)" } ?? item.file.name)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Format.relative(item.file.updatedAt))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(Theme.faint)
                        }

                        HStack(spacing: 6) {
                            Text(item.file.kindLabel)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(color)
                            Text("· \(item.file.sizeText)")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(Theme.ink3)
                            Spacer(minLength: 4)
                            HStack(spacing: 3.5) {
                                HostGlyph(platform: item.hostPlatform, size: 10)
                                Text(item.viaHostName != nil ? "\(item.hostName) · 跨机" : item.hostName)
                                    .lineLimit(1)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(Theme.subtle, in: Capsule())
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(Theme.card, in: shape)
        .overlay(shape.stroke(Theme.lineSubtle, lineWidth: isFirst || isLast ? 0.5 : 0))
    }

    private func kindTint(_ kind: String) -> Color {
        switch kind {
        case "markdown": return Theme.link
        case "html", "svg": return Theme.orange
        case "pdf": return Theme.danger
        case "pptx": return Theme.orange
        case "docx": return Color(hex: 0x2563EB)
        case "xlsx", "csv": return Theme.ok
        case "image": return Theme.violet
        default: return Theme.icon
        }
    }
}
