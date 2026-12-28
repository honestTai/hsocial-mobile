import Foundation

extension AppModel {
    func handleSessionNotification(hostId: String, hostName: String, previous: SessionDigest?, current: SessionDigest) {
        if let previous, previous.running == current.running, previous.pending == current.pending,
           previous.openQuestions == current.openQuestions, previous.tone == current.tone,
           previous.title == current.title, previous.agentId == current.agentId,
           previous.plan == current.plan, previous.line == current.line { return }
        let nm = NotificationManager.shared
        // 1. 新增待审批通知（高优先级 time-sensitive）
        let prevPendingIds = Set((previous?.pending ?? []).map(\.id))
        for p in current.pending where !prevPendingIds.contains(p.id) {
            nm.notifyPendingApproval(
                hostId: hostId,
                hostName: hostName,
                sessionId: current.id,
                sessionTitle: current.title,
                approvalId: p.id,
                command: p.command
            )
        }
        if current.openQuestions > (previous?.openQuestions ?? 0) {
            nm.notifyQuestion(hostId: hostId, hostName: hostName, sessionId: current.id,
                              sessionTitle: current.title, at: current.updatedAt)
        }
        // 2. 任务从运行中变为完成/失败
        if previous?.running == true && !current.running {
            nm.notifySessionFinished(
                hostId: hostId,
                hostName: hostName,
                sessionId: current.id,
                sessionTitle: current.title,
                failed: current.tone == .failed,
                summary: current.line
            )
        }
        // 3. 更新角标与灵动岛 / 锁屏实时活动
        syncLiveActivity()
    }

    struct LiveActivityPresentation: Equatable {
        let hostName: String
        let hostPlatform: String
        let title: String
        let statusText: String
        let phase: String
        let runningCount: Int
        let pendingCount: Int
        let agentName: String
        let sessionId: String?
        let hostId: String
        let permissionId: String?
        let canAllow: Bool
        let stepDone: Int?
        let stepTotal: Int?
        let isSchedule: Bool
        let routeKind: String?
    }

    static func resolveLiveActivityPresentation(
        targets: [ControlTarget],
        pendingItems: [NeedsYouItem],
        pendingDraftsCount: Int,
        sessionsForTarget: (ControlTarget) -> [SessionDigest],
        detailForTarget: (ControlTarget, String) -> SessionDetail?,
        schedulesForTarget: (ControlTarget) -> SchedulesSnapshot?
    ) -> LiveActivityPresentation? {
        let targetByHost = Dictionary(uniqueKeysWithValues: targets.map { ($0.hostId, $0) })
        let runningShellJobs: [(ControlTarget, ScheduleJob)] = targets.flatMap { target in
            (schedulesForTarget(target)?.jobs ?? [])
                .filter { $0.isRunning && $0.isZeroTokenShell }
                .map { (target, $0) }
        }
        let runningSessions: [(ControlTarget, SessionDigest)] = targets.flatMap { target in
            sessionsForTarget(target).filter(\.running).map { (target, $0) }
        }
        let totalPending = pendingItems.count + pendingDraftsCount
        let totalRunning = max(
            targets.reduce(0) { $0 + $1.runningCount },
            runningSessions.count
        ) + runningShellJobs.count

        if let pending = pendingItems.first {
            let route = targetByHost[pending.hostId]
            let isSched = route.flatMap { t in
                sessionsForTarget(t).first(where: { $0.id == pending.sessionId })?.isScheduled
            } ?? false
            return LiveActivityPresentation(
                hostName: pending.hostName,
                hostPlatform: pending.hostPlatform,
                title: pending.sessionTitle,
                statusText: pending.commandHeadline,
                phase: "pending",
                runningCount: totalRunning,
                pendingCount: totalPending,
                agentName: pending.agentId,
                sessionId: pending.sessionId,
                hostId: pending.hostId,
                permissionId: pending.isQuestion ? nil : pending.permission.id,
                canAllow: pending.fitsQuickApproval && route?.canConfirmWrites == true,
                stepDone: nil,
                stepTotal: nil,
                isSchedule: isSched,
                routeKind: "session"
            )
        }

        if let (target, active) = runningSessions.first {
            let plan = detailForTarget(target, active.id)?.planProgress ?? active.planProgress
            return LiveActivityPresentation(
                hostName: target.name,
                hostPlatform: target.platform,
                title: active.title,
                statusText: plan?.current ?? (active.line.isEmpty ? "正在执行任务…" : active.line),
                phase: "running",
                runningCount: max(1, totalRunning),
                pendingCount: 0,
                agentName: active.agentId,
                sessionId: active.id,
                hostId: target.hostId,
                permissionId: nil,
                canAllow: false,
                stepDone: plan?.done,
                stepTotal: plan?.total,
                isSchedule: active.isScheduled,
                routeKind: "session"
            )
        }

        if let (target, job) = runningShellJobs.first {
            return LiveActivityPresentation(
                hostName: target.name,
                hostPlatform: target.platform,
                title: job.name,
                statusText: job.scheduleText ?? "零 Token 脚本运行中…",
                phase: "running",
                runningCount: max(1, totalRunning),
                pendingCount: 0,
                agentName: job.executorBadge,
                sessionId: job.state?.activeSessionId,
                hostId: target.hostId,
                permissionId: nil,
                canAllow: false,
                stepDone: nil,
                stepTotal: nil,
                isSchedule: true,
                routeKind: (job.state?.activeSessionId?.isEmpty == false) ? "session" : "schedules"
            )
        }

        return nil
    }

    func liveActivityPresentation() -> LiveActivityPresentation? {
        Self.resolveLiveActivityPresentation(
            targets: controlTargets,
            pendingItems: allPendingItems,
            pendingDraftsCount: allPendingDrafts.count,
            sessionsForTarget: { [self] target in
                sessions(hostId: target.hostId, viaHostId: target.viaHostId)
            },
            detailForTarget: { [self] target, sessionId in
                sessionDetail(hostId: target.hostId, viaHostId: target.viaHostId, sessionId: sessionId)
            },
            schedulesForTarget: { [self] target in
                schedulesSnapshot(for: target)
            }
        )
    }

    func syncLiveActivity() {
        let nm = NotificationManager.shared
        let totalPending = allPendingItems.count + allPendingDrafts.count
        nm.syncBadge(count: totalPending)

        if let p = liveActivityPresentation() {
            nm.updateLiveActivity(
                hostName: p.hostName,
                hostPlatform: p.hostPlatform,
                title: p.title,
                statusText: p.statusText,
                phase: p.phase,
                runningCount: p.runningCount,
                pendingCount: p.pendingCount,
                agentName: p.agentName,
                sessionId: p.sessionId,
                hostId: p.hostId,
                permissionId: p.permissionId,
                canAllow: p.canAllow,
                stepDone: p.stepDone,
                stepTotal: p.stepTotal,
                isSchedule: p.isSchedule,
                routeKind: p.routeKind
            )
            return
        }

        if nm.hasActiveTransientAlert { return }
        Task { await nm.endLiveActivity(immediate: false) }
    }
}
