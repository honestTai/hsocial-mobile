import Foundation

extension AppModel {
    func handleScheduleSnapshot(hostId: String, snap: SchedulesSnapshot) {
        updateScheduleCounts(hostId: hostId, counts: snap.counts)
        syncLiveActivity()
        guard let change = snap.lastChange else { return }
        let hostName = snap.hostName ?? targetInfo(hostId: hostId, viaHostId: nil)?.name ?? "设备"
        if change.action == "created", let job = change.job, job.isAiCreated {
            if let sid = change.sourceSessionId, !sid.isEmpty {
                let receipt = AiScheduleReceipt(
                    hostId: hostId,
                    sessionId: sid,
                    jobId: job.id,
                    name: job.name,
                    scheduleText: job.scheduleText ?? job.trigger.expr ?? "定时",
                    enabled: job.enabled,
                    permissionMode: job.permissionMode,
                    isZeroTokenShell: job.isZeroTokenShell,
                    createdAt: Date()
                )
                recentAiScheduleBySession["\(hostId):\(sid)"] = receipt
                // 限制回执缓存上限，防止长时间运行累积
                if recentAiScheduleBySession.count > 16 {
                    let oldest = recentAiScheduleBySession.min { $0.value.createdAt < $1.value.createdAt }?.key
                    if let oldest { recentAiScheduleBySession.removeValue(forKey: oldest) }
                }
            }
            Haptics.success()
            showToast(icon: "calendar.badge.clock", text: "AI 已在 \(hostName) 创建定时：\(job.name)")
        } else if change.action == "deleted", let delId = change.jobId {
            recentAiScheduleBySession = recentAiScheduleBySession.filter { !($0.value.hostId == hostId && $0.value.jobId == delId) }
        } else if let job = change.job {
            for (k, var rec) in recentAiScheduleBySession where rec.hostId == hostId && rec.jobId == job.id {
                rec.enabled = job.enabled
                rec.name = job.name
                rec.scheduleText = job.scheduleText ?? rec.scheduleText
                recentAiScheduleBySession[k] = rec
            }
        }
    }

    func handleScheduleNotice(hostId: String, channel: String, event: JSONValue) {
        let target = targetInfo(hostId: hostId, viaHostId: nil)
        let hostName = target?.name ?? "设备"
        let hostPlatform = target?.platform ?? "darwin"
        let jobId = event["jobId"]?.string ?? "schedule"
        let name = event["jobName"]?.string ?? "定时任务"
        let nm = NotificationManager.shared
        switch channel {
        case "schedule:attention":
            let kind = event["kind"]?.string ?? ""
            let reason = event["reason"]?.string ?? ""
            let sid = event["sessionId"]?.string
            Haptics.warning()
            if kind == "circuit_breaker" {
                showToast(icon: "exclamationmark.triangle.fill", text: "\(hostName) 定时「\(name)」连续失败已熔断", isError: true)
                nm.notifyScheduleEvent(hostId: hostId, hostName: hostName, jobId: jobId, jobName: name, sessionId: sid, kind: "circuit_breaker", summary: reason.isEmpty ? "连续失败已暂停，请打开定时中心检查" : reason)
                flashScheduleLiveActivity(hostId: hostId, hostName: hostName, hostPlatform: hostPlatform, title: name, statusText: reason.isEmpty ? "连续失败已熔断" : reason, phase: "failed", sessionId: sid)
            } else {
                showToast(icon: "hand.raised.fill", text: "\(hostName) 定时「\(name)」等待你审批")
                nm.notifyScheduleEvent(hostId: hostId, hostName: hostName, jobId: jobId, jobName: name, sessionId: sid, kind: "approval", summary: reason.isEmpty ? "定时任务正在等待你的确认" : reason)
                syncLiveActivity()
            }
        case "schedule:runFinished":
            if let run = try? event["run"]?.decode(ScheduleRunRecord.self) {
                let sid = run.sessionId
                let detail = run.error ?? run.summary ?? ""
                if run.status == "failed" || run.status == "timed_out" {
                    showToast(icon: "exclamationmark.triangle.fill", text: "\(hostName)「\(name)」执行失败", isError: true)
                    nm.notifyScheduleEvent(hostId: hostId, hostName: hostName, jobId: run.jobId, jobName: name, sessionId: sid, kind: "failed", summary: detail.isEmpty ? "执行失败，点开查看详情" : detail)
                    flashScheduleLiveActivity(hostId: hostId, hostName: hostName, hostPlatform: hostPlatform, title: name, statusText: detail.isEmpty ? "定时任务执行失败" : detail, phase: "failed", sessionId: sid)
                } else if run.escalated == true {
                    showToast(icon: "sparkles", text: "\(hostName)「\(name)」检测到异常，已完成 AI 诊断")
                    nm.notifyScheduleEvent(hostId: hostId, hostName: hostName, jobId: run.jobId, jobName: name, sessionId: sid, kind: "escalated", summary: detail.isEmpty ? "已唤醒 AI 完成诊断" : detail)
                    flashScheduleLiveActivity(hostId: hostId, hostName: hostName, hostPlatform: hostPlatform, title: name, statusText: detail.isEmpty ? "异常已由 AI 诊断" : detail, phase: "completed", sessionId: sid)
                } else if run.status == "succeeded" {
                    nm.notifyScheduleEvent(hostId: hostId, hostName: hostName, jobId: run.jobId, jobName: name, sessionId: sid, kind: "completed", summary: detail.isEmpty ? "定时任务已完成" : detail)
                    syncLiveActivity()
                }
            }
        default:
            break
        }
    }

    /// 定时任务触发熔断/失败/异常诊断且当前没有更高优先级待审批或运行中任务时，短暂在灵动岛展示 12 秒提醒。
    private func flashScheduleLiveActivity(hostId: String, hostName: String, hostPlatform: String, title: String, statusText: String, phase: String, sessionId: String?) {
        guard liveActivityPresentation() == nil else {
            syncLiveActivity()
            return
        }
        NotificationManager.shared.updateLiveActivity(
            hostName: hostName,
            hostPlatform: hostPlatform,
            title: title,
            statusText: statusText,
            phase: phase,
            runningCount: 0,
            pendingCount: 0,
            agentName: "定时任务",
            sessionId: sessionId,
            hostId: hostId,
            isSchedule: true,
            routeKind: (sessionId?.isEmpty == false) ? "session" : "schedules",
            autoDismissAfter: 12
        )
    }

    // MARK: - Unified Per-Device Schedules RPC

    /// 唯一单次拉取入口（避免调用方重复拉取两次 `schedules.list`）。
    @discardableResult
    func reloadSchedulesForTarget(hostId: String, viaHostId: String? = nil) async throws -> SchedulesSnapshot {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let snap = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.list",
            params: ["expectedHostId": .string(hostId)],
            as: SchedulesSnapshot.self,
            timeout: 20
        )
        if let route {
            runtime(route)?.applyPeerSchedulesSnapshot(peerHostId: hostId, snap)
        } else {
            runtime(hostId)?.applySchedulesSnapshot(snap)
        }
        return snap
    }

    func refreshSchedulesForTarget(hostId: String, viaHostId: String? = nil) async {
        _ = try? await reloadSchedulesForTarget(hostId: hostId, viaHostId: viaHostId)
    }

    func saveSchedule(hostId: String, viaHostId: String? = nil, job: [String: JSONValue]) async throws -> ScheduleJob {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.save",
            params: ["expectedHostId": .string(hostId), "job": .object(job)],
            as: ScheduleJobReply.self,
            timeout: 25
        )
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return res.job
    }

    func toggleSchedule(hostId: String, viaHostId: String? = nil, id: String, enabled: Bool) async throws -> ScheduleJob {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.toggle",
            params: ["expectedHostId": .string(hostId), "id": .string(id), "enabled": .bool(enabled)],
            as: ScheduleJobReply.self,
            timeout: 20
        )
        for (k, var rec) in recentAiScheduleBySession where rec.hostId == hostId && rec.jobId == res.job.id {
            rec.enabled = res.job.enabled
            recentAiScheduleBySession[k] = rec
        }
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return res.job
    }

    func deleteSchedule(hostId: String, viaHostId: String? = nil, id: String) async throws -> Bool {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.delete",
            params: ["expectedHostId": .string(hostId), "id": .string(id)],
            as: OkResponse.self,
            timeout: 20
        )
        recentAiScheduleBySession = recentAiScheduleBySession.filter { !($0.value.hostId == hostId && $0.value.jobId == id) }
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return res.ok
    }

    @discardableResult
    func triggerSchedule(hostId: String, viaHostId: String? = nil, id: String) async throws -> ScheduleTriggerReply {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let reply = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.trigger",
            params: ["expectedHostId": .string(hostId), "id": .string(id)],
            as: ScheduleTriggerReply.self,
            timeout: 25
        )
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return reply
    }

    @discardableResult
    func cancelScheduleRun(hostId: String, viaHostId: String? = nil, id: String) async throws -> ScheduleCancelReply {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let reply = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.cancelRun",
            params: ["expectedHostId": .string(hostId), "id": .string(id)],
            as: ScheduleCancelReply.self,
            timeout: 20
        )
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return reply
    }

    func resetScheduleBreaker(hostId: String, viaHostId: String? = nil, id: String, enable: Bool = true) async throws -> ScheduleJob {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.resetBreaker",
            params: ["expectedHostId": .string(hostId), "id": .string(id), "enable": .bool(enable)],
            as: ScheduleJobReply.self,
            timeout: 20
        )
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
        return res.job
    }

    func setScheduleSettings(hostId: String, viaHostId: String? = nil, maxConcurrent: Int? = nil, pausedAll: Bool? = nil) async throws {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        var params: [String: JSONValue] = ["expectedHostId": .string(hostId)]
        if let maxConcurrent { params["maxConcurrent"] = .number(Double(maxConcurrent)) }
        if let pausedAll { params["pausedAll"] = .bool(pausedAll) }
        _ = try await callTargetRaw(hostId: hostId, viaHostId: route, method: "schedules.setSettings", params: params, timeout: 20)
        await refreshSchedulesForTarget(hostId: hostId, viaHostId: route)
    }

    func listScheduleRuns(hostId: String, viaHostId: String? = nil, jobId: String, limit: Int = 30) async throws -> ScheduleRunsResponse {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        return try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.runs",
            params: ["expectedHostId": .string(hostId), "id": .string(jobId), "limit": .number(Double(limit))],
            as: ScheduleRunsResponse.self,
            timeout: 20
        )
    }

    func previewSchedule(hostId: String, viaHostId: String? = nil, trigger: [String: JSONValue], count: Int = 5) async throws -> SchedulePreviewResponse {
        let route = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        return try await callTarget(
            hostId: hostId,
            viaHostId: route,
            method: "schedules.preview",
            params: ["expectedHostId": .string(hostId), "trigger": .object(trigger), "count": .number(Double(count))],
            as: SchedulePreviewResponse.self,
            timeout: 15
        )
    }
}
