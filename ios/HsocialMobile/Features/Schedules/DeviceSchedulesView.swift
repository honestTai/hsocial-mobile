import SwiftUI

// MARK: - Cached Date Formatters (avoid per-row allocations inside SwiftUI body)

enum ScheduleDateFormat {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let shortClock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    static func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return isoFractional.date(from: raw) ?? isoPlain.date(from: raw)
    }

    static func nextLabel(_ raw: String?) -> String {
        guard let date = parse(raw) else { return "未排程" }
        let delta = date.timeIntervalSinceNow
        if delta < 0 { return "即将触发" }
        if delta < 60 { return "1 分钟内" }
        if delta < 3600 { return "\(Int(delta / 60)) 分钟后" }
        if delta < 86_400 { return "\(Int(delta / 3600)) 小时后" }
        return shortClock.string(from: date)
    }

    static func timestamp(_ raw: String?) -> String {
        guard let date = parse(raw) else { return "-" }
        return shortClock.string(from: date)
    }

    static func duration(_ ms: Int?) -> String {
        guard let ms, ms >= 0 else { return "-" }
        if ms < 1000 { return "\(ms) ms" }
        let sec = Double(ms) / 1000
        if sec < 60 { return String(format: "%.1fs", sec) }
        return "\(ms / 60_000)m \((ms % 60_000) / 1000)s"
    }
}

// MARK: - Single-Device Schedules Center

/// 单台设备的定时任务中心：定时严格归属设备，顶部可切换其他已配对电脑/云服务器。
struct DeviceSchedulesView: View {
    @Environment(AppModel.self) private var model
    @State private var currentHostId: String
    @Binding var path: [AppRoute]

    @State private var busyKey: String?
    @State private var editingJob: ScheduleJob?
    @State private var showCreateSheet = false
    @State private var inspectingJob: ScheduleJob?
    @State private var deletingJob: ScheduleJob?
    @State private var loadError: String?

    init(hostId: String, path: Binding<[AppRoute]>) {
        _currentHostId = State(initialValue: hostId)
        _path = path
    }

    private var target: ControlTarget? {
        model.targetInfo(hostId: currentHostId, viaHostId: nil)
    }

    private var snapshot: SchedulesSnapshot? {
        target.flatMap { model.schedulesSnapshot(for: $0) }
    }

    private var canCreateOrEdit: Bool {
        target?.usable == true && target?.canConfirmWrites == true
    }

    var body: some View {
        Group {
            if let target {
                if !target.usable {
                    ContentUnavailableView("\(target.name) 离线", systemImage: "wifi.slash",
                                           description: Text("重新连接后可以查看和管理这台设备的定时任务。"))
                } else {
                    content(target)
                }
            } else {
                ContentUnavailableView("找不到这台设备", systemImage: "calendar.badge.clock")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.desk.ignoresSafeArea())
        .navigationTitle("定时任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    ForEach(model.controlTargets) { t in
                        Button {
                            Haptics.select()
                            currentHostId = t.hostId
                        } label: {
                            Label("\(t.name) · \(t.routeCaption)", systemImage: t.hostId == currentHostId ? "checkmark" : (t.headless ? "server.rack" : "desktopcomputer"))
                        }
                    }
                } label: {
                    VStack(spacing: 1) {
                        Text("定时任务").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                        HStack(spacing: 4) {
                            Circle().fill(target?.online == true ? Theme.online : Theme.faint).frame(width: 6, height: 6)
                            Text(target?.name ?? "选择设备").font(.system(size: 11.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.faint)
                        }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    editingJob = nil
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(!canCreateOrEdit)
                .accessibilityLabel("新建定时任务")
            }
        }
        .task(id: "\(target?.id ?? currentHostId)-\(target?.usable == true)-\(target?.grant ?? "")") {
            loadError = nil
            busyKey = nil
            await reload()
        }
        .sheet(isPresented: $showCreateSheet) {
            if let target {
                ScheduleEditorSheet(target: target, existing: editingJob)
            }
        }
        .sheet(item: $inspectingJob) { job in
            if let target {
                ScheduleJobDetailSheet(
                    target: target,
                    job: snapshot?.jobs.first(where: { $0.id == job.id }) ?? job,
                    path: $path,
                    onEdit: { targetJob in
                        inspectingJob = nil
                        editingJob = targetJob
                        showCreateSheet = true
                    },
                    onDelete: { targetJob in
                        inspectingJob = nil
                        deletingJob = targetJob
                    }
                )
            }
        }
        .confirmationDialog(
            "删除定时「\(deletingJob?.name ?? "")」？",
            isPresented: Binding(get: { deletingJob != nil }, set: { if !$0 { deletingJob = nil } }),
            titleVisibility: .visible,
            presenting: deletingJob
        ) { job in
            Button("删除", role: .destructive) {
                Task { await performDelete(job) }
            }
        } message: { _ in
            Text("删除后将停止该设备的自动触发，历史运行日志也会一并清理。")
        }
    }

    @ViewBuilder
    private func content(_ target: ControlTarget) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let snap = snapshot {
                    overviewCard(snap, target: target)
                    if !target.canConfirmWrites {
                        readonlyHint
                    }
                    hostSettingsCard(snap, target: target)
                    jobsSection(snap, target: target)
                } else if let loadError {
                    VStack(spacing: 12) {
                        IconTile(systemName: "exclamationmark.triangle", color: Theme.attentionDot, size: 48)
                        Text(loadError).font(.system(size: 14.5)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                        Button("重试") { Task { await reload() } }.buttonStyle(PillButtonStyle(solid: true))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    VStack(spacing: 12) {
                        SquareSpinner(size: 20, tint: Theme.ink3)
                        Text("正在读取 \(target.name) 的定时任务…").font(.system(size: 14)).foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 72)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 36)
        }
        .refreshable { await reload() }
    }

    private func overviewCard(_ snap: SchedulesSnapshot, target: ControlTarget) -> some View {
        HStack(spacing: 0) {
            overviewMetric(value: "\(snap.counts.enabled)", label: "已启用", attention: false)
            Rectangle().fill(Theme.lineSubtle).frame(width: 0.5, height: 34)
            overviewMetric(value: "\(snap.settings.maxConcurrent)", label: "并发上限", attention: false)
            Rectangle().fill(Theme.lineSubtle).frame(width: 0.5, height: 34)
            overviewMetric(value: "\(snap.counts.attention)", label: "待关注", attention: snap.counts.attention > 0)
        }
        .surfaceCard(radius: 20, padding: 16)
    }

    private func overviewMetric(value: String, label: String, attention: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(attention ? Theme.attentionText : Theme.ink)
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink3)
        }
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var readonlyHint: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 13)).padding(.top, 2)
            Text("当前为只读权限，仅可查看。如需新建或开关定时，请在电脑的设备页调整为「写入确认」或「完全访问」。")
                .font(.system(size: 13.5))
        }
        .foregroundStyle(Theme.ink2)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func hostSettingsCard(_ snap: SchedulesSnapshot, target: ControlTarget) -> some View {
        CardSection(
            title: "节点调度",
            note: target.headless
                ? "\(target.name) 为 24/7 常驻服务器，手机和电脑关机也会按时执行。"
                : "\(target.name) 为桌面设备，唤醒后会自动按每个任务的漏触策略决定补跑或跳过。"
        ) {
            CardRow(
                title: "启用此设备调度",
                detail: snap.settings.pausedAll ? "已全局暂停，不会自动触发任何定时" : "正常按计划调度中"
            ) {
                IconTile(systemName: snap.settings.pausedAll ? "pause.circle.fill" : "clock.badge.checkmark",
                         color: snap.settings.pausedAll ? Theme.ink3 : Theme.ok, size: 38)
            } trail: {
                if busyKey == "pauseAll" {
                    SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 52)
                } else {
                    Toggle("启用此设备调度", isOn: Binding(
                        get: { !snap.settings.pausedAll },
                        set: { active in
                            Haptics.select()
                            Task { await updateSettings(pausedAll: !active) }
                        }
                    ))
                    .labelsHidden()
                    .tint(Theme.online)
                    .disabled(!target.hasFullAccess || busyKey != nil)
                }
            }
            if target.hasFullAccess {
                RowDivider()
                CardRow(title: "最大并发任务数", detail: "超出上限的任务会自动排队等待") {
                    IconTile(systemName: "square.stack.3d.up", color: Theme.ink2, size: 38)
                } trail: {
                    Stepper("\(snap.settings.maxConcurrent)", value: Binding(
                        get: { snap.settings.maxConcurrent },
                        set: { v in
                            Haptics.select()
                            Task { await updateSettings(maxConcurrent: v) }
                        }
                    ), in: 1...10)
                    .labelsHidden()
                    .disabled(busyKey != nil)
                }
            }
        }
    }

    private func jobsSection(_ snap: SchedulesSnapshot, target: ControlTarget) -> some View {
        CardSection(title: "\(target.name) 的定时任务 (\(snap.jobs.count))") {
            if snap.jobs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Theme.faint)
                    Text("还没有定时任务").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink2)
                    Text("你可以点右上角「+」可视化创建，或直接在对话里告诉智能体「每天早上 9 点帮我巡检」。")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink3)
                        .multilineTextAlignment(.center)
                    if canCreateOrEdit {
                        Button("新建定时任务") {
                            Haptics.tap()
                            editingJob = nil
                            showCreateSheet = true
                        }
                        .buttonStyle(PillButtonStyle(solid: true))
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .padding(.horizontal, 20)
            } else {
                ForEach(Array(snap.jobs.enumerated()), id: \.element.id) { idx, job in
                    if idx > 0 { RowDivider(inset: 16) }
                    jobRow(job, target: target)
                }
            }
        }
    }

    private func jobRow(_ job: ScheduleJob, target: ControlTarget) -> some View {
        let canToggle = job.canMutate(on: target)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    Haptics.tap()
                    inspectingJob = job
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(job.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)

                        if job.isAiCreated || job.isCircuitTripped || job.isRunning || job.isZeroTokenShell {
                            HStack(spacing: 5) {
                                if job.isAiCreated {
                                    StatusChip(text: "AI 创建", tone: .attention, icon: "sparkles")
                                }
                                if job.isCircuitTripped {
                                    StatusChip(text: "已熔断", tone: .attention, icon: "exclamationmark.triangle.fill")
                                } else if job.isRunning {
                                    StatusChip(text: "运行中", tone: .attention)
                                } else if job.isZeroTokenShell {
                                    StatusChip(text: "零 Token")
                                }
                            }
                        }

                        Text("\(job.scheduleText ?? job.trigger.expr ?? "定时") · \(job.executorBadge)")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(1)

                        if let summary = job.state?.lastSummary, !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 12))
                                .foregroundStyle(job.needsAttention ? Theme.attentionText : Theme.ink3)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if busyKey == job.id {
                    SquareSpinner(size: 13, tint: Theme.ink3).frame(width: 52, height: 32)
                } else {
                    Toggle(job.name, isOn: Binding(
                        get: { job.enabled },
                        set: { on in
                            Haptics.select()
                            Task { await performToggle(job, enabled: on) }
                        }
                    ))
                    .labelsHidden()
                    .tint(Theme.online)
                    .disabled(!canToggle || busyKey != nil)
                }
            }

            HStack(spacing: 8) {
                Text(job.enabled ? "下次：\(ScheduleDateFormat.nextLabel(job.state?.nextRunAt))" : (job.isCircuitTripped ? "已熔断暂停" : "已暂停"))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
                Spacer()
                if job.isCircuitTripped, canToggle {
                    Button("恢复熔断") { Task { await performResetBreaker(job) } }
                        .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                        .disabled(busyKey != nil)
                } else if job.isRunning, canToggle {
                    Button("停止") { Task { await performCancel(job) } }
                        .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                        .disabled(busyKey != nil)
                } else if canToggle {
                    Button("立即试跑") { Task { await performTrigger(job) } }
                        .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
                        .disabled(busyKey != nil)
                }
                Button("详情") {
                    Haptics.tap()
                    inspectingJob = job
                }
                .buttonStyle(QuietButtonStyle(height: 30, radius: 9))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Actions

    private func reload() async {
        guard let target, target.usable else { return }
        let reqHostId = target.hostId
        loadError = nil
        do {
            _ = try await model.reloadSchedulesForTarget(hostId: reqHostId, viaHostId: target.viaHostId)
        } catch {
            guard !Task.isCancelled, currentHostId == reqHostId else { return }
            if snapshot == nil { loadError = ManageClient.explain(error) }
        }
    }

    private func performToggle(_ job: ScheduleJob, enabled: Bool) async {
        guard let target, busyKey == nil else { return }
        busyKey = job.id
        defer { busyKey = nil }
        do {
            _ = try await model.toggleSchedule(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id, enabled: enabled)
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func performTrigger(_ job: ScheduleJob) async {
        guard let target, busyKey == nil else { return }
        busyKey = job.id
        defer { busyKey = nil }
        do {
            let reply = try await model.triggerSchedule(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id)
            if reply.launched == true {
                Haptics.success()
                model.showToast(icon: "play.fill", text: "已在 \(target.name) 启动「\(job.name)」")
            } else if reply.queued == true {
                model.showToast(icon: "clock", text: "「\(job.name)」已进入等待队列")
            } else if reply.skipped == true {
                model.showToast(icon: "forward.end", text: "上一轮仍在运行，本次已按防重叠策略跳过")
            } else if let err = reply.error, !err.isEmpty {
                model.showToast(icon: "exclamationmark.triangle.fill", text: err, isError: true)
            } else {
                model.showToast(icon: "info.circle", text: "任务未启动")
            }
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func performCancel(_ job: ScheduleJob) async {
        guard let target, busyKey == nil else { return }
        busyKey = job.id
        defer { busyKey = nil }
        do {
            let reply = try await model.cancelScheduleRun(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id)
            model.showToast(icon: reply.cancelled == true ? "stop.circle" : "info.circle",
                            text: reply.cancelled == true ? "已停止运行" : "当前没有运行中的任务")
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func performResetBreaker(_ job: ScheduleJob) async {
        guard let target else { return }
        busyKey = job.id
        defer { busyKey = nil }
        do {
            _ = try await model.resetScheduleBreaker(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id)
            Haptics.success()
            model.showToast(icon: "checkmark.shield.fill", text: "已解除熔断并重新启用")
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func performDelete(_ job: ScheduleJob) async {
        guard let target else { return }
        busyKey = job.id
        defer { busyKey = nil }
        do {
            _ = try await model.deleteSchedule(hostId: target.hostId, viaHostId: target.viaHostId, id: job.id)
            model.showToast(icon: "trash", text: "已删除「\(job.name)」")
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func updateSettings(maxConcurrent: Int? = nil, pausedAll: Bool? = nil) async {
        guard let target else { return }
        busyKey = "pauseAll"
        defer { busyKey = nil }
        do {
            try await model.setScheduleSettings(hostId: target.hostId, viaHostId: target.viaHostId, maxConcurrent: maxConcurrent, pausedAll: pausedAll)
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}

// MARK: - Schedule Job Detail & Run History Sheet

private struct ScheduleJobDetailSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ControlTarget
    let job: ScheduleJob
    @Binding var path: [AppRoute]
    let onEdit: (ScheduleJob) -> Void
    let onDelete: (ScheduleJob) -> Void

    @State private var runs: [ScheduleRunRecord]?
    @State private var errorText: String?

    private var canMutate: Bool {
        job.canMutate(on: target)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    CardSection {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(job.name).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.ink)
                                Spacer()
                                if job.isAiCreated { StatusChip(text: "AI 创建", tone: .attention, icon: "sparkles") }
                            }
                            if let desc = job.description, !desc.isEmpty {
                                Text(desc).font(.system(size: 13.5)).foregroundStyle(Theme.ink2)
                            }
                            Divider().overlay(Theme.lineSubtle)
                            infoRow("归属设备", target.name)
                            infoRow("触发计划", job.scheduleText ?? job.trigger.expr ?? "-")
                            infoRow("执行方式", job.executorBadge)
                            infoRow("下次执行", job.enabled ? ScheduleDateFormat.nextLabel(job.state?.nextRunAt) : "已暂停")
                            infoRow("累计统计", "总 \(job.state?.totalRuns ?? 0) · 成功 \(job.state?.succeededRuns ?? 0) · 失败 \(job.state?.failedRuns ?? 0)")
                        }
                        .padding(14)
                    }

                    if let reason = job.state?.circuitReason, job.isCircuitTripped {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attentionDot)
                            Text(reason).font(.system(size: 13.5)).foregroundStyle(Theme.attentionText)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.attentionTint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    CardSection(title: "最近运行记录") {
                        if let runs {
                            if runs.isEmpty {
                                Text("还没有运行记录").font(.system(size: 14)).foregroundStyle(Theme.ink3)
                                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                            } else {
                                ForEach(Array(runs.enumerated()), id: \.element.id) { idx, run in
                                    if idx > 0 { RowDivider(inset: 14) }
                                    runRow(run)
                                }
                            }
                        } else if let errorText {
                            Text(errorText).font(.system(size: 13.5)).foregroundStyle(Theme.attentionText).padding(16)
                        } else {
                            SquareSpinner(size: 18, tint: Theme.ink3).frame(maxWidth: .infinity).padding(.vertical, 28)
                        }
                    }

                    if canMutate {
                        HStack(spacing: 10) {
                            Button { onEdit(job) } label: { Text("编辑配置").frame(maxWidth: .infinity) }
                                .buttonStyle(SecondaryRingButtonStyle())
                            Button { onDelete(job) } label: { Text("删除定时").frame(maxWidth: .infinity) }
                                .buttonStyle(DangerTintButtonStyle())
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("定时详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task {
                do {
                    runs = try await model.listScheduleRuns(hostId: target.hostId, viaHostId: target.viaHostId, jobId: job.id, limit: 25).runs
                } catch {
                    errorText = ManageClient.explain(error)
                }
            }
        }
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
            Spacer()
            Text(v).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
        }
    }

    private func runRow(_ run: ScheduleRunRecord) -> some View {
        let tone: StatusChip.Tone = run.status == "succeeded" ? .good : (run.status == "failed" || run.status == "timed_out" ? .attention : .neutral)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                StatusChip(text: run.statusLabel, tone: tone)
                if run.escalated == true { StatusChip(text: "AI 诊断", tone: .attention, icon: "sparkles") }
                Spacer()
                Text(ScheduleDateFormat.timestamp(run.startedAt))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
            }
            if let summary = run.summary, !summary.isEmpty {
                Text(summary).font(.system(size: 13)).foregroundStyle(Theme.ink2).lineLimit(3)
            }
            HStack(spacing: 10) {
                Text("耗时 \(ScheduleDateFormat.duration(run.durationMs))")
                if let tokens = run.tokens { Text(tokens == 0 ? "0 Token" : "\(tokens) Token") }
                Spacer()
                if let sid = run.sessionId, !sid.isEmpty {
                    Button("打开对话") {
                        dismiss()
                        path.append(.session(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: sid))
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.link)
                }
            }
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(Theme.ink3)

            if let artifacts = run.artifacts, !artifacts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(artifacts, id: \.self) { rel in
                            let name = (rel as NSString).lastPathComponent
                            Button {
                                dismiss()
                                let resolved = RemoteFileMeta.target(
                                    for: rel,
                                    projectId: run.projectId ?? job.executor.projectId,
                                    sessionId: run.sessionId,
                                    fullAccess: target.hasFullAccess
                                )
                                path.append(.file(hostId: target.hostId, viaHostId: target.viaHostId, target: resolved, name: name))
                            } label: {
                                Label(name, systemImage: "doc.richtext")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.primaryLabel)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Theme.primaryFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
    }
}

// MARK: - Visual Schedule Configurator Sheet

/// 移动端可视化定时配置器：场景模板 + 零术语频率/时段配置 + 未来 5 次实时预览。
struct ScheduleEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let target: ControlTarget
    let existing: ScheduleJob?
    var onSaved: (() -> Void)? = nil

    @State private var name = ""
    @State private var draft = ScheduleVisualDraft()
    @State private var executorKind = "agent_session" // agent_session | bot_task | shell_command
    @State private var prompt = ""
    @State private var selectedAgentId = ""
    @State private var sessionPolicy = "isolated"
    @State private var selectedBotId = ""
    @State private var command = ""
    @State private var enableEscalate = true
    @State private var escalatePrompt = "检查命令输出中的故障根因，总结简明排查建议"
    @State private var escalateRegex = ""
    @State private var permissionMode: PermissionMode = .confirmWrites
    @State private var misfire = "catch_up_window"
    @State private var overlap = "skip"
    @State private var notifyOn = "attention"
    @State private var showAdvanced = false

    @State private var preview: SchedulePreviewResponse?
    @State private var previewError: String?
    @State private var saving = false

    private var installedAgents: [AgentInfo] {
        model.agentsResponse(hostId: target.hostId, viaHostId: target.viaHostId)?.installed ?? []
    }

    private var hostBots: [BotSummary] {
        model.botsSnapshot(hostId: target.hostId, viaHostId: target.viaHostId)?.bots ?? []
    }

    private var clockBinding: Binding<Date> {
        Binding(
            get: {
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                comps.hour = draft.hour
                comps.minute = draft.minute
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                draft.hour = c.hour ?? 9
                draft.minute = c.minute ?? 0
            }
        )
    }

    private var canSave: Bool {
        guard !saving, !draft.parseFailed, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if draft.frequency == .interval && !draft.isActiveWindowValid { return false }
        if let existing, !existing.canMutate(on: target) { return false }
        switch executorKind {
        case "shell_command":
            return target.hasFullAccess && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case "bot_task":
            return !selectedBotId.isEmpty && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func windowTimeBinding(hour: Binding<Int>, minute: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
                comps.hour = hour.wrappedValue
                comps.minute = minute.wrappedValue
                return Calendar.current.date(from: comps) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                hour.wrappedValue = c.hour ?? 0
                minute.wrappedValue = c.minute ?? 0
            }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if existing == nil { templatesSection }
                    basicSection
                    triggerSection
                    executorSection
                    policySection
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle(existing == nil ? "新建定时 · \(target.name)" : "编辑定时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { SquareSpinner(size: 15, tint: Theme.ink2) } else {
                        Button("保存") { Task { await save() } }.disabled(!canSave)
                    }
                }
            }
            .onAppear { hydrate() }
            .task(id: draft) {
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled else { return }
                await loadPreview()
            }
        }
    }

    private var templatesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("一键场景模板").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.ink3).padding(.leading, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    templatePill("每日简报", icon: "sun.max") {
                        name = "每日工作简报"
                        draft.frequency = .daily; draft.hour = 8; draft.minute = 30
                        executorKind = "agent_session"
                        prompt = "汇总今天 {{date}} 在 {{host.name}} 上的重点待办与昨日遗留进展，输出简明清单。"
                    }
                    templatePill("代码巡检", icon: "chevron.left.forwardslash.chevron.right") {
                        name = "工作日代码与 PR 巡检"
                        draft.frequency = .weekly; draft.weekdays = [1, 2, 3, 4, 5]; draft.hour = 9; draft.minute = 0
                        executorKind = "agent_session"
                        prompt = "检查仓库最近提交与未合并 PR，标出潜在风险点，结合上次摘要：{{last_run.summary}}"
                    }
                    if target.hasFullAccess {
                        templatePill("零 Token 探活", icon: "waveform.path.ecg") {
                            name = "服务健康探活"
                            draft.frequency = .interval; draft.everyMinutes = 15; draft.useActiveWindow = true
                            executorKind = "shell_command"
                            command = "curl -fsS https://example.com/health"
                            enableEscalate = true
                            escalatePrompt = "接口健康检查异常，请分析错误码与输出并给出修复建议。"
                        }
                    }
                    templatePill("单次提醒", icon: "bell") {
                        name = "定时检查提醒"
                        draft.frequency = .once; draft.onceDate = Date().addingTimeInterval(3600)
                        executorKind = "agent_session"
                        prompt = "帮我核对当前任务进度，并生成简洁状态摘要。"
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.horizontal, -16)
        }
    }

    private func templatePill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            action()
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .background(Theme.card, in: Capsule())
                .overlay(Capsule().stroke(Theme.line, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private var basicSection: some View {
        CardSection(title: "归属与名称") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    HostGlyph(platform: target.platform, size: 14).foregroundStyle(Theme.ink2)
                    Text(target.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    Spacer()
                    StatusChip(text: target.headless ? "24/7 云端节点" : "本机唤醒执行", tone: target.headless ? .good : .neutral)
                }
                TextField("给定时任务起个名字，例如：每日 PR 巡检", text: $name)
                    .inputField()
            }
            .padding(14)
        }
    }

    private var triggerSection: some View {
        CardSection(title: "触发时间") {
            VStack(alignment: .leading, spacing: 14) {
                FilterTabs(selection: $draft.frequency, items: ScheduleVisualFrequency.allCases.map { ($0, $0.rawValue) })

                switch draft.frequency {
                case .daily:
                    DatePicker("每天执行时间", selection: clockBinding, displayedComponents: .hourAndMinute)
                        .font(.system(size: 15))
                case .weekly:
                    weekdayPicker(selection: $draft.weekdays)
                    DatePicker("执行时间", selection: clockBinding, displayedComponents: .hourAndMinute)
                        .font(.system(size: 15))
                case .monthly:
                    Stepper("每月第 \(draft.monthDay) 号", value: $draft.monthDay, in: 1...31)
                        .font(.system(size: 15))
                    DatePicker("执行时间", selection: clockBinding, displayedComponents: .hourAndMinute)
                        .font(.system(size: 15))
                case .interval:
                    HStack(spacing: 8) {
                        ForEach([15, 30, 60, 240], id: \.self) { mins in
                            let on = draft.everyMinutes == mins
                            Button(mins >= 60 ? "\(mins / 60)小时" : "\(mins)分钟") {
                                Haptics.select()
                                draft.everyMinutes = mins
                            }
                            .font(.system(size: 13, weight: on ? .semibold : .medium))
                            .foregroundStyle(on ? Theme.onInkFill : Theme.ink2)
                            .padding(.horizontal, 11).frame(height: 32)
                            .background(on ? Theme.inkFill : Theme.subtle, in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                    Stepper("每隔 \(draft.everyMinutes) 分钟", value: $draft.everyMinutes, in: 1...1440, step: 5)
                        .font(.system(size: 14.5))
                    Toggle("仅在活跃时段触发", isOn: $draft.useActiveWindow)
                        .font(.system(size: 14.5))
                        .tint(Theme.online)
                    if draft.useActiveWindow {
                        activeWindowVisual
                    }
                case .once:
                    if draft.parseFailed {
                        Text("原有单次时间无法解析，请重新选择触发时间后再保存。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.attentionText)
                    }
                    DatePicker("单次触发时间", selection: Binding(
                        get: { draft.onceDate },
                        set: { draft.onceDate = $0; draft.parseFailed = false }
                    ), in: Date()...)
                        .font(.system(size: 15))
                case .cron:
                    TextField("5 段 Cron，例如：0 9 * * 1-5", text: $draft.cronExpr)
                        .font(.system(size: 14.5, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .inputField()
                }

                Divider().overlay(Theme.lineSubtle)

                if let preview, !preview.runs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preview.scheduleText ?? "未来触发预览")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        ForEach(preview.runs.prefix(3)) { item in
                            Text("· \(item.local)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Theme.ink3)
                        }
                    }
                } else if let previewError {
                    Text(previewError).font(.system(size: 12.5)).foregroundStyle(Theme.attentionText)
                }
            }
            .padding(14)
        }
    }

    private func weekdayPicker(selection: Binding<Set<Int>>) -> some View {
        let ordered: [(Int, String)] = [(1, "一"), (2, "二"), (3, "三"), (4, "四"), (5, "五"), (6, "六"), (0, "日")]
        return HStack(spacing: 6) {
            ForEach(ordered, id: \.0) { day, label in
                let on = selection.wrappedValue.contains(day)
                Button {
                    Haptics.select()
                    if on, selection.wrappedValue.count > 1 { selection.wrappedValue.remove(day) } else { selection.wrappedValue.insert(day) }
                } label: {
                    Text(label)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(on ? Theme.onInkFill : Theme.ink2)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(on ? Theme.inkFill : Theme.subtle, in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var activeWindowVisual: some View {
        let valid = draft.isActiveWindowValid
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 2) {
                ForEach(0..<24, id: \.self) { hour in
                    let startMin = hour * 60
                    let endMin = (hour + 1) * 60
                    let inRange = valid && endMin > draft.windowStartMinutes && startMin < draft.windowEndMinutes
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(inRange ? Theme.ink : Theme.subtle)
                        .frame(height: 14)
                }
            }
            HStack {
                Text("00:00"); Spacer(); Text("12:00"); Spacer(); Text("24:00")
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(Theme.faint)

            DatePicker("开始时间", selection: windowTimeBinding(hour: $draft.windowStartHour, minute: $draft.windowStartMinute), displayedComponents: .hourAndMinute)
                .font(.system(size: 14))
            DatePicker("结束时间", selection: windowTimeBinding(hour: $draft.windowEndHour, minute: $draft.windowEndMinute), displayedComponents: .hourAndMinute)
                .font(.system(size: 14))
            if !valid {
                Text("结束时间必须晚于开始时间（暂不支持跨午夜窗口）")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.attentionText)
            }
            weekdayPicker(selection: $draft.intervalWeekdays)
        }
    }

    private var executorSection: some View {
        CardSection(title: "执行内容") {
            VStack(alignment: .leading, spacing: 12) {
                let modes: [(String, String)] = [
                    ("agent_session", "智能体"),
                    ("shell_command", "Shell 零 Token"),
                ] + (hostBots.isEmpty ? [] : [("bot_task", "云端助理")])
                FilterTabs(selection: $executorKind, items: modes)

                if executorKind == "shell_command" {
                    if !target.hasFullAccess {
                        Text("创建 Shell 定时任务需要在电脑设备页授予这台手机「完全访问」权限。")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.attentionText)
                    }
                    TextField("输入要执行的 Shell 命令，例如：curl -fsS https://...", text: $command, axis: .vertical)
                        .font(.system(size: 13.5, design: .monospaced))
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .inputField()
                    Toggle("失败或命中异常时自动唤醒 AI 诊断", isOn: $enableEscalate)
                        .font(.system(size: 14))
                        .tint(Theme.online)
                    if enableEscalate {
                        TextField("异常匹配正则（可选，例如：DEGRADED|502）", text: $escalateRegex)
                            .font(.system(size: 13, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .inputField()
                        TextField("唤醒 AI 后的诊断指令", text: $escalatePrompt, axis: .vertical)
                            .lineLimit(2...5)
                            .inputField()
                    }
                } else if executorKind == "bot_task" {
                    Picker("目标助理", selection: $selectedBotId) {
                        ForEach(hostBots) { bot in Text(bot.name).tag(bot.id) }
                    }
                    .pickerStyle(.menu)
                    TextField("交给助理定时执行的任务内容", text: $prompt, axis: .vertical)
                        .lineLimit(3...8)
                        .inputField()
                } else {
                    if !installedAgents.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                agentChip(id: "", label: "自动挑选")
                                ForEach(installedAgents) { ag in agentChip(id: ag.id, label: ag.name) }
                            }
                        }
                    }
                    TextField("写下每次触发时交给智能体的指令…", text: $prompt, axis: .vertical)
                        .lineLimit(4...10)
                        .inputField()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(["{{date}}", "{{host.name}}", "{{last_run.summary}}"], id: \.self) { token in
                                Button(token) {
                                    Haptics.select()
                                    prompt += (prompt.isEmpty ? "" : " ") + token
                                }
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Theme.subtle, in: Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Picker("对话方式", selection: $sessionPolicy) {
                        Text("每次新建独立对话").tag("isolated")
                        Text("持续复用同一专用对话").tag("reuse_dedicated")
                    }
                    .pickerStyle(.segmented)
                }
            }
            .padding(14)
        }
    }

    private func agentChip(id: String, label: String) -> some View {
        let on = selectedAgentId == id
        return Button {
            Haptics.select()
            selectedAgentId = id
        } label: {
            HStack(spacing: 6) {
                if !id.isEmpty { AgentMark(agentId: id, size: 15) }
                Text(label).font(.system(size: 13, weight: on ? .semibold : .medium))
            }
            .foregroundStyle(on ? Theme.onInkFill : Theme.ink)
            .padding(.horizontal, 11).frame(height: 34)
            .background(on ? Theme.inkFill : Theme.subtle, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var policySection: some View {
        CardSection(title: "权限与策略") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("任务权限上限", selection: $permissionMode) {
                    ForEach(target.allowedPermissions) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                DisclosureGroup("高级策略（漏触补跑、防重叠与通知）", isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("设备睡眠错过时", selection: $misfire) {
                            Text("窗口内补跑一次").tag("catch_up_window")
                            Text("直接跳过").tag("skip")
                            Text("总是补跑一次").tag("run_once")
                        }
                        Picker("上次未结束时", selection: $overlap) {
                            Text("跳过本次").tag("skip")
                            Text("排队等待").tag("queue")
                            Text("终止旧运行").tag("cancel_previous")
                        }
                        Picker("结果通知", selection: $notifyOn) {
                            Text("仅异常或产出文件").tag("attention")
                            Text("每次完成通知").tag("always")
                            Text("静默不打扰").tag("never")
                        }
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 14))
                .foregroundStyle(Theme.ink2)
            }
            .padding(14)
        }
    }

    private func hydrate() {
        permissionMode = PermissionMode.confirmWrites.capped(at: target.ceiling)
        if let firstBot = hostBots.first { selectedBotId = firstBot.id }
        guard let existing else { return }
        name = existing.name
        draft = ScheduleVisualDraft.from(existing.trigger)
        executorKind = existing.executor.kind
        prompt = existing.executor.prompt ?? ""
        selectedAgentId = existing.executor.agentId ?? ""
        sessionPolicy = existing.executor.sessionPolicy ?? "isolated"
        if let b = existing.executor.botId { selectedBotId = b }
        command = existing.executor.command ?? ""
        enableEscalate = existing.executor.escalate != nil
        if let esc = existing.executor.escalate {
            escalatePrompt = esc.agentPrompt ?? escalatePrompt
            escalateRegex = esc.matchRegex ?? ""
        }
        if let rawPerm = existing.permissionMode, let parsed = PermissionMode(rawValue: rawPerm) {
            permissionMode = parsed.capped(at: target.ceiling)
        }
        if let p = existing.policy {
            misfire = p.misfire ?? misfire
            overlap = p.overlap ?? overlap
            notifyOn = p.notifyOn ?? notifyOn
        }
    }

    private func loadPreview() async {
        let reqDraft = draft
        preview = nil
        previewError = nil
        if reqDraft.frequency == .interval && !reqDraft.isActiveWindowValid {
            previewError = "活跃时段结束时间需晚于开始时间"
            return
        }
        if reqDraft.parseFailed {
            previewError = "请先重新选择有效的触发时间"
            return
        }
        do {
            let next = try await model.previewSchedule(hostId: target.hostId, viaHostId: target.viaHostId, trigger: reqDraft.toTriggerJSON(), count: 3)
            guard !Task.isCancelled, draft == reqDraft else { return }
            preview = next
        } catch {
            guard !Task.isCancelled, draft == reqDraft else { return }
            preview = nil
            previewError = ManageClient.explain(error)
        }
    }

    private func save() async {
        guard canSave else { return }
        saving = true
        defer { saving = false }
        let sameKind = existing?.executor.kind == executorKind
        let prevEx = sameKind ? existing?.executor : nil

        var executor: [String: JSONValue] = ["kind": .string(executorKind)]
        switch executorKind {
        case "shell_command":
            executor["command"] = .string(command.trimmingCharacters(in: .whitespacesAndNewlines))
            if let pid = prevEx?.projectId { executor["projectId"] = .string(pid) }
            if enableEscalate, !escalatePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let prevEsc = prevEx?.escalate
                var esc: [String: JSONValue] = [
                    "onNonZeroExit": .bool(prevEsc?.onNonZeroExit ?? true),
                    "agentPrompt": .string(escalatePrompt.trimmingCharacters(in: .whitespacesAndNewlines)),
                    "permissionMode": .string(prevEsc?.permissionMode ?? PermissionMode.readonly.rawValue),
                ]
                if let aid = prevEsc?.agentId, !aid.isEmpty { esc["agentId"] = .string(aid) }
                if let mid = prevEsc?.modelId, !mid.isEmpty { esc["modelId"] = .string(mid) }
                if let eff = prevEsc?.effort, !eff.isEmpty { esc["effort"] = .string(eff) }
                let rx = escalateRegex.trimmingCharacters(in: .whitespacesAndNewlines)
                if !rx.isEmpty { esc["matchRegex"] = .string(rx) }
                executor["escalate"] = .object(esc)
            }
        case "bot_task":
            executor["botId"] = .string(selectedBotId)
            executor["prompt"] = .string(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
            executor["delivery"] = .string(prevEx?.delivery ?? "main_chat")
        default:
            executor["prompt"] = .string(prompt.trimmingCharacters(in: .whitespacesAndNewlines))
            executor["sessionPolicy"] = .string(sessionPolicy)
            if let pid = prevEx?.projectId { executor["projectId"] = .string(pid) }
            if let dedicated = prevEx?.dedicatedSessionId { executor["dedicatedSessionId"] = .string(dedicated) }
            if let mcps = prevEx?.mcpServerIds { executor["mcpServerIds"] = .array(mcps.map(JSONValue.string)) }
            let agentChanged = (prevEx?.agentId ?? "") != selectedAgentId
            if !agentChanged {
                if let mid = prevEx?.modelId, !mid.isEmpty { executor["modelId"] = .string(mid) }
                if let eff = prevEx?.effort, !eff.isEmpty { executor["effort"] = .string(eff) }
            }
            if selectedAgentId.isEmpty {
                executor["agentAuto"] = .bool(true)
            } else {
                executor["agentId"] = .string(selectedAgentId)
                executor["agentAuto"] = .bool(false)
            }
        }

        var policyObj: [String: JSONValue] = [
            "misfire": .string(misfire),
            "overlap": .string(overlap),
            "notifyOn": .string(notifyOn),
        ]
        if let p = existing?.policy {
            if let v = p.catchUpWindowSec { policyObj["catchUpWindowSec"] = .number(Double(v)) }
            if let v = p.timeoutSec { policyObj["timeoutSec"] = .number(Double(v)) }
            if let v = p.maxRetries { policyObj["maxRetries"] = .number(Double(v)) }
            if let v = p.retryBackoffSec { policyObj["retryBackoffSec"] = .number(Double(v)) }
            if let v = p.circuitBreakerAfter { policyObj["circuitBreakerAfter"] = .number(Double(v)) }
        }

        var job: [String: JSONValue] = [
            "name": .string(name.trimmingCharacters(in: .whitespacesAndNewlines)),
            "enabled": .bool(existing?.enabled ?? true),
            "trigger": .object(draft.toTriggerJSON()),
            "executor": .object(executor),
            "permissionMode": .string(permissionMode.capped(at: target.ceiling).rawValue),
            "policy": .object(policyObj),
        ]
        if let existing {
            job["id"] = .string(existing.id)
            if let desc = existing.description { job["description"] = .string(desc) }
            if let tags = existing.tags { job["tags"] = .array(tags.map(JSONValue.string)) }
        }

        do {
            _ = try await model.saveSchedule(hostId: target.hostId, viaHostId: target.viaHostId, job: job)
            Haptics.success()
            model.showToast(icon: "checkmark.circle.fill", text: existing == nil ? "已在 \(target.name) 创建定时任务" : "已保存定时修改")
            onSaved?()
            dismiss()
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}
