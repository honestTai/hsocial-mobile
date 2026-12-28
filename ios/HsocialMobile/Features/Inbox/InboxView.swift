import SwiftUI

/// 待处理收件箱（汇总写入审批 + 个人助理草稿审批 + 跨设备运行中会话）：
struct InboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var path: [AppRoute]
    @Namespace private var modeAnim

    enum Mode: String, CaseIterable { case open = "待处理", running = "运行中", done = "已完成" }
    enum Filter: String, CaseIterable { case all = "全部", destructive = "高风险", regular = "其他操作" }

    @State private var mode: Mode = .open
    @State private var filter: Filter = .all
    @State private var selecting = false
    @State private var selectedIds: Set<String> = []
    @State private var batchBusy = false
    @State private var busyItemIds: Set<String> = []
    @State private var busyDraftIds: Set<String> = []

    private var openItems: [NeedsYouItem] {
        let base = model.scopedPendingItems
        switch filter {
        case .all: return base
        case .destructive: return base.filter(\.isDestructive)
        case .regular: return base.filter { !$0.isDestructive }
        }
    }

    private var openDrafts: [HostedDraftItem] {
        filter == .destructive ? [] : model.scopedPendingDrafts
    }

    private var runningSessions: [(target: ControlTarget, session: SessionDigest)] {
        model.scopedControlTargets.flatMap { target in
            model.sessions(hostId: target.hostId, viaHostId: target.viaHostId)
                .filter(\.running)
                .map { (target, $0) }
        }
    }

    private var scopedAnsweredItems: [AnsweredItem] {
        guard let scope = model.scopeHostId else { return model.answeredItems }
        return model.answeredItems.filter { $0.hostId == scope }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            if mode == .open {
                filterStrip
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch mode {
                    case .open: openList
                    case .running: runningList
                    case .done: doneList
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 100)
            }
            .refreshable { await model.refreshAll() }
        }
        .background(Theme.desk.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .enableSwipeBack()
        .overlay(alignment: .bottom) {
            bottomBar
        }
        .onChange(of: openItems.map(\.id)) { _, ids in
            let valid = Set(ids)
            selectedIds.formIntersection(valid)
            if valid.isEmpty {
                selecting = false
            }
        }
    }

    // MARK: - Top Header

    private var header: some View {
        HStack(spacing: 12) {
            GlassCircleButton(systemName: "chevron.left", size: 44) { dismiss() }
                .accessibilityIdentifier("inbox.back")

            Spacer()

            VStack(spacing: 1) {
                Text("待处理")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Text("\(model.scopedPendingItems.count + model.scopedPendingDrafts.count) 待你处理 · \(model.scopedRunningCount) 运行中")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.ink3)
            }

            Spacer()

            if mode == .open && openItems.contains(where: { !$0.isQuestion }) {
                Button(selecting ? "取消" : "选择") {
                    Haptics.select()
                    withAnimation(.snappy(duration: 0.2)) {
                        selecting.toggle()
                        selectedIds.removeAll()
                    }
                }
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .glassCapsule(interactive: true)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Filter Chips

    private var filterStrip: some View {
        let all = model.scopedPendingItems
        let destructiveCount = all.filter(\.isDestructive).count
        let regularCount = all.count - destructiveCount
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(.all, count: all.count + model.scopedPendingDrafts.count)
                if destructiveCount > 0 { filterChip(.destructive, count: destructiveCount) }
                if regularCount > 0 { filterChip(.regular, count: regularCount) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(_ f: Filter, count: Int) -> some View {
        let active = filter == f
        return Button {
            Haptics.select()
            withAnimation(.snappy(duration: 0.18)) { filter = f }
        } label: {
            HStack(spacing: 5) {
                Text(f.rawValue)
                Text("\(count)").foregroundStyle(active ? Theme.onInkFill.opacity(0.7) : Theme.ink3)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
            .padding(.horizontal, 13)
            .frame(height: 36)
            .background(active ? Theme.inkFill : Theme.card, in: Capsule())
            .overlay(Capsule().stroke(active ? .clear : Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Open Borderless High-Density List

    @ViewBuilder
    private var openList: some View {
        if openItems.isEmpty && openDrafts.isEmpty {
            emptyState(
                icon: "checkmark.seal",
                title: "全部处理完了",
                detail: "已连接的设备上没有等待确认的操作或草稿。"
            )
        } else {
            if !openDrafts.isEmpty {
                sectionTitle("助理草稿", count: openDrafts.count)

                ForEach(openDrafts) { item in
                    let isBusy = busyDraftIds.contains(item.id)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("@\(item.draft.botHandle)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.primaryLabel)
                            Text(item.draft.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Text(Format.relative(item.draft.createdAt))
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.faint)
                        }
                        Text(item.draft.content)
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(3)
                        HStack(spacing: 8) {
                            Button {
                                quickResolveDraft(item, decision: "approve")
                            } label: {
                                if isBusy {
                                    ProgressView().controlSize(.mini).tint(Theme.primaryLabel)
                                } else {
                                    Label("批准草稿", systemImage: "checkmark")
                                }
                            }
                            .buttonStyle(InkButtonStyle(height: 38, radius: 12))
                            .disabled(isBusy)

                            Button("驳回") {
                                quickResolveDraft(item, decision: "reject")
                            }
                            .buttonStyle(SecondaryRingButtonStyle(height: 38, radius: 12))
                            .disabled(isBusy)

                            Spacer()
                            ComputerPill(name: item.hostName, platform: item.hostPlatform)
                        }
                    }
                    .surfaceCard(radius: 20, padding: 14)
                }
            }

            if !openItems.isEmpty {
                sectionTitle("操作确认", count: openItems.count)

                ForEach(openItems) { item in
                    let isSelected = selectedIds.contains(item.id)
                    let isBusy = busyItemIds.contains(item.id)
                    let usable = model.isTargetUsable(hostId: item.hostId, viaHostId: item.viaHostId)

                    VStack(alignment: .leading, spacing: 14) {
                        Button {
                            Haptics.tap()
                            if selecting {
                                if item.isQuestion { return }
                                if isSelected { selectedIds.remove(item.id) } else { selectedIds.insert(item.id) }
                            } else {
                                path.append(.session(hostId: item.hostId, viaHostId: item.viaHostId, sessionId: item.sessionId))
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                if selecting, !item.isQuestion {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 21))
                                        .foregroundStyle(isSelected ? Theme.ink : Theme.faint)
                                        .padding(.top, 3)
                                }
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack(spacing: 12) {
                                        AgentMark(agentId: item.agentId, size: 22).frame(width: 40, height: 40)
                                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.sessionTitle).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                                            Text("\(item.hostName) · \(Format.relative(item.permission.at))").font(.system(size: 12.5).monospacedDigit()).foregroundStyle(Theme.ink3).lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Text(item.isQuestion ? "等你回答" : item.isDestructive ? "高风险" : item.permission.onceOnly == true ? "仅限本次" : "待确认")
                                            .font(.system(size: 11.5, weight: .semibold)).fixedSize()
                                            .foregroundStyle(item.isDestructive ? Theme.dangerText : Theme.attentionText)
                                            .padding(.horizontal, 7).padding(.vertical, 3)
                                            .background(item.isDestructive ? Theme.dangerTint : Theme.attentionTint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    if item.isQuestion {
                                        Text(item.commandHeadline).font(.system(size: 15)).foregroundStyle(Theme.ink)
                                    } else {
                                        // 完整显示要批准的命令，不截断。
                                        Text(item.commandHeadline).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                            .background(Theme.codeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if !selecting, item.isQuestion {
                            Button { path.append(.session(hostId: item.hostId, viaHostId: item.viaHostId, sessionId: item.sessionId)) } label: { Text("去回答").frame(maxWidth: .infinity) }
                                .buttonStyle(InkButtonStyle(height: 44, radius: 14))
                        } else if !selecting {
                            HStack(spacing: 10) {
                                Button { quickDecide(item, decision: "reject") } label: { Text("拒绝").frame(maxWidth: .infinity) }
                                    .buttonStyle(SecondaryRingButtonStyle(height: 44, radius: 14))
                                    .disabled(isBusy || !usable)
                                Button { quickDecide(item, decision: "allow_once") } label: {
                                    Group { if isBusy { ProgressView().controlSize(.small).tint(Theme.onInkFill) } else { Text("允许一次") } }.frame(maxWidth: .infinity)
                                }
                                .buttonStyle(InkButtonStyle(height: 44, radius: 14))
                                .disabled(isBusy || !usable || model.targetInfo(hostId: item.hostId, viaHostId: item.viaHostId)?.canConfirmWrites != true)
                            }
                        }
                    }
                    .surfaceCard(radius: 20, padding: 14)
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(isSelected ? Theme.ink : .clear, lineWidth: 1.5))
                }
            }
        }
    }

    private func sectionTitle(_ text: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            Text("\(count)").font(.system(size: 15)).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 4).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    // MARK: - Running List

    @ViewBuilder
    private var runningList: some View {
        if runningSessions.isEmpty {
            emptyState(icon: "bolt.slash", title: "当前没有运行中的任务", detail: "在「个人助理」或「设备与对话」发起任务后，可在这里查看进度。")
        } else {
            CardSection { ForEach(runningSessions, id: \.session.id) { pair in
                SessionRowButton(
                    session: pair.session,
                    agentName: model.agentName(hostId: pair.target.hostId, viaHostId: pair.target.viaHostId, agentId: pair.session.agentId),
                    modelName: model.modelName(hostId: pair.target.hostId, viaHostId: pair.target.viaHostId, agentId: pair.session.agentId, modelId: pair.session.modelId),
                    showHostPill: true,
                    hostName: pair.target.name,
                    hostPlatform: pair.target.platform
                ) {
                    path.append(.session(hostId: pair.target.hostId, viaHostId: pair.target.viaHostId, sessionId: pair.session.id))
                }
                if pair.session.id != runningSessions.last?.session.id { RowDivider(inset: 62) }
            } }
        }
    }

    // MARK: - Done List

    @ViewBuilder
    private var doneList: some View {
        if scopedAnsweredItems.isEmpty {
            emptyState(icon: "clock", title: "还没有审批记录", detail: "你在手机上允许或拒绝的操作会记录在这里。")
        } else {
            CardSection { ForEach(scopedAnsweredItems) { item in
                Button {
                    path.append(.session(hostId: item.hostId, viaHostId: item.viaHostId, sessionId: item.sessionId))
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        AgentDisc(agentId: item.agentId, size: 30, cutoutColor: Theme.desk)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.command)
                                    .font(.system(size: 14.5, design: .monospaced))
                                    .foregroundStyle(Theme.ink2)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(Format.relativeDate(item.answeredAt))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.faint)
                            }
                            HStack(spacing: 6) {
                                Text(item.outcomeLabel)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(item.approved ? Theme.ok : Theme.danger)
                                Text("·").foregroundStyle(Theme.ink3)
                                Text(item.sessionTitle).font(.system(size: 12.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                                Spacer()
                                Text(item.hostName).font(.system(size: 11.5)).foregroundStyle(Theme.faint)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if item.id != scopedAnsweredItems.last?.id { RowDivider(inset: 58) }
            } }
        }
    }

    // MARK: - Floating Bottom Segmented Control / Batch Bar

    @ViewBuilder
    private var bottomBar: some View {
        if selecting && mode == .open {
            let chosen = openItems.filter { selectedIds.contains($0.id) }
            HStack(spacing: 10) {
                Button("全部拒绝 (\(chosen.count))") {
                    Task { await batchAnswer(chosen, decision: "reject") }
                }
                .buttonStyle(SecondaryRingButtonStyle(height: 42, radius: 14))
                .frame(maxWidth: .infinity)

                Button("全部允许一次 (\(chosen.count))") {
                    Task { await batchAnswer(chosen, decision: "allow_once") }
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 42, radius: 14))
                .frame(maxWidth: .infinity)
                .disabled(chosen.contains { model.targetInfo(hostId: $0.hostId, viaHostId: $0.viaHostId)?.canConfirmWrites != true })
            }
            .disabled(chosen.isEmpty || batchBusy)
            .padding(10)
            .glassRounded(28, interactive: false)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        } else {
            HStack(spacing: 4) {
                ForEach(Mode.allCases, id: \.self) { m in
                    let active = mode == m
                    Button {
                        Haptics.select()
                        withAnimation(.snappy(duration: 0.2)) {
                            mode = m
                            selecting = false
                        }
                    } label: {
                        Text(m.rawValue)
                            .font(.system(size: 14, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Theme.ink : Theme.ink3)
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .background {
                                if active {
                                    Capsule()
                                        .fill(Theme.raised)
                                        .matchedGeometryEffect(id: "inboxModePill", in: modeAnim)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .glassCapsule(interactive: false)
            .padding(.bottom, 12)
        }
    }

    private func quickDecide(_ item: NeedsYouItem, decision: String) {
        guard !busyItemIds.contains(item.id) else { return }
        Haptics.impact()
        busyItemIds.insert(item.id)
        Task {
            _ = await model.respondPermission(item, decision: decision)
            busyItemIds.remove(item.id)
        }
    }

    private func quickResolveDraft(_ item: HostedDraftItem, decision: String) {
        guard !busyDraftIds.contains(item.id) else { return }
        Haptics.impact()
        busyDraftIds.insert(item.id)
        Task {
            _ = await model.resolveBotDraft(hostId: item.hostId, viaHostId: item.viaHostId, draftId: item.draft.id, decision: decision)
            busyDraftIds.remove(item.id)
        }
    }

    private func batchAnswer(_ items: [NeedsYouItem], decision: String) async {
        batchBusy = true
        for item in items { _ = await model.respondPermission(item, decision: decision) }
        selectedIds.removeAll()
        selecting = false
        batchBusy = false
    }

    private func emptyState(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.subtle).frame(width: 56, height: 56)
                Image(systemName: icon).font(.system(size: 24, weight: .light)).foregroundStyle(Theme.ink3)
            }
            Text(title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(detail).font(.system(size: 14.5)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 36)
        .padding(.top, 96)
    }
}
