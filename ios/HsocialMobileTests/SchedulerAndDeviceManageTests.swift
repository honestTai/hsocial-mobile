import CryptoKit
import SwiftUI
import UIKit
import XCTest
@testable import hsocial

final class SchedulerAndDeviceManageTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(raw.utf8))
    }

    private func makeTarget(grant: String, usable: Bool = true) -> ControlTarget {
        ControlTarget(
            hostId: "host_1",
            viaHostId: nil,
            viaHostName: nil,
            name: "MacBook Pro",
            platform: "darwin",
            headless: false,
            online: usable,
            usable: usable,
            transportLabel: "局域网",
            latencyMs: 5,
            grant: grant,
            sessionCount: 0,
            runningCount: 0,
            pendingCount: 0
        )
    }

    func testScheduleVisualDraftBuildsAndParsesTriggers() {
        var weekly = ScheduleVisualDraft()
        weekly.frequency = .weekly
        weekly.hour = 9
        weekly.minute = 30
        weekly.weekdays = [1, 3, 5]
        weekly.timezone = "Asia/Shanghai"
        let weeklyJson = weekly.toTriggerJSON()
        XCTAssertEqual(weeklyJson["kind"]?.string, "cron")
        XCTAssertEqual(weeklyJson["expr"]?.string, "30 9 * * 1,3,5")

        let parsedWeekly = ScheduleVisualDraft.from(ScheduleTrigger(kind: "cron", expr: "30 9 * * 1-5", timezone: "Asia/Shanghai"))
        XCTAssertEqual(parsedWeekly.frequency, .weekly)
        XCTAssertEqual(parsedWeekly.hour, 9)
        XCTAssertEqual(parsedWeekly.minute, 30)
        XCTAssertEqual(parsedWeekly.weekdays, Set([1, 2, 3, 4, 5]))

        let parsedDaily = ScheduleVisualDraft.from(ScheduleTrigger(kind: "cron", expr: "0 8 * * *", timezone: "UTC"))
        XCTAssertEqual(parsedDaily.frequency, .daily)
        XCTAssertEqual(parsedDaily.hour, 8)

        let parsedMonthly = ScheduleVisualDraft.from(ScheduleTrigger(kind: "cron", expr: "15 10 15 * *", timezone: "UTC"))
        XCTAssertEqual(parsedMonthly.frequency, .monthly)
        XCTAssertEqual(parsedMonthly.monthDay, 15)

        // Default interval activeWindow covers all 7 days (omits `days` in JSON) and supports minute precision.
        var interval = ScheduleVisualDraft()
        interval.frequency = .interval
        interval.everyMinutes = 15
        interval.useActiveWindow = true
        interval.windowStartHour = 8
        interval.windowStartMinute = 30
        interval.windowEndHour = 22
        interval.windowEndMinute = 45
        XCTAssertTrue(interval.isActiveWindowValid)
        let defaultIntervalJson = interval.toTriggerJSON()
        XCTAssertEqual(defaultIntervalJson["kind"]?.string, "interval")
        XCTAssertEqual(defaultIntervalJson["everyMinutes"]?.double, 15)
        XCTAssertEqual(defaultIntervalJson["activeWindow"]?["start"]?.string, "08:30")
        XCTAssertEqual(defaultIntervalJson["activeWindow"]?["end"]?.string, "22:45")
        XCTAssertNil(defaultIntervalJson["activeWindow"]?["days"])

        interval.intervalWeekdays = Set([1, 2, 3, 4, 5])
        let weekdayIntervalJson = interval.toTriggerJSON()
        XCTAssertEqual(weekdayIntervalJson["activeWindow"]?["days"]?.array?.compactMap(\.double), [1, 2, 3, 4, 5])

        interval.windowEndHour = 8
        interval.windowEndMinute = 30
        XCTAssertFalse(interval.isActiveWindowValid)

        let parsedInterval = ScheduleVisualDraft.from(ScheduleTrigger(
            kind: "interval",
            everyMinutes: 20,
            timezone: "Asia/Shanghai",
            activeWindow: ScheduleActiveWindow(start: "09:15", end: "21:45", days: [1, 2, 3])
        ))
        XCTAssertEqual(parsedInterval.frequency, .interval)
        XCTAssertEqual(parsedInterval.everyMinutes, 20)
        XCTAssertTrue(parsedInterval.useActiveWindow)
        XCTAssertEqual(parsedInterval.windowStartHour, 9)
        XCTAssertEqual(parsedInterval.windowStartMinute, 15)
        XCTAssertEqual(parsedInterval.windowEndHour, 21)
        XCTAssertEqual(parsedInterval.windowEndMinute, 45)
        XCTAssertEqual(parsedInterval.intervalWeekdays, Set([1, 2, 3]))

        // Fractional-second ISO8601 `once` dates must parse without failing.
        let parsedOnce = ScheduleVisualDraft.from(ScheduleTrigger(
            kind: "once",
            runAt: "2027-05-01T10:00:00.000Z",
            timezone: "UTC"
        ))
        XCTAssertEqual(parsedOnce.frequency, .once)
        XCTAssertFalse(parsedOnce.parseFailed)
        XCTAssertEqual(Int(parsedOnce.onceDate.timeIntervalSince1970), 1_809_165_600)

        let badOnce = ScheduleVisualDraft.from(ScheduleTrigger(kind: "once", runAt: "not-a-date", timezone: "UTC"))
        XCTAssertTrue(badOnce.parseFailed)
    }

    func testSchedulePreviewRunDecodesLocalTextAndLegacyLocal() throws {
        let preview = try decode(SchedulePreviewResponse.self, #"""
        {
          "scheduleText": "工作日 09:00",
          "runs": [
            { "iso": "2026-12-28T01:00:00.000Z", "localText": "2026-12-28 09:00", "ts": 1798419600000 },
            { "iso": "2026-12-29T01:00:00.000Z", "local": "2026-12-29 09:00", "ts": 1798506000000 }
          ]
        }
        """#)
        XCTAssertEqual(preview.runs.count, 2)
        XCTAssertEqual(preview.runs[0].localText, "2026-12-28 09:00")
        XCTAssertEqual(preview.runs[0].local, "2026-12-28 09:00")
        XCTAssertEqual(preview.runs[1].localText, "2026-12-29 09:00")
    }

    func testScheduleJobPermissionCeilingMutationGuard() throws {
        let confirmJob = try decode(ScheduleJob.self, #"""
        {
          "id": "sch_confirm",
          "name": "普通巡检",
          "enabled": true,
          "trigger": { "kind": "cron", "expr": "0 9 * * *" },
          "executor": { "kind": "agent_session", "prompt": "check" },
          "permissionMode": "confirm_writes"
        }
        """#)
        let fullJob = try decode(ScheduleJob.self, #"""
        {
          "id": "sch_full",
          "name": "完全权限巡检",
          "enabled": true,
          "trigger": { "kind": "cron", "expr": "0 9 * * *" },
          "executor": { "kind": "agent_session", "prompt": "deploy" },
          "permissionMode": "full"
        }
        """#)
        let shellJob = try decode(ScheduleJob.self, #"""
        {
          "id": "sch_shell",
          "name": "Shell 探活",
          "enabled": true,
          "trigger": { "kind": "interval", "everyMinutes": 15 },
          "executor": { "kind": "shell_command", "command": "echo ok" },
          "permissionMode": "confirm_writes"
        }
        """#)

        let readonlyTarget = makeTarget(grant: "readonly")
        let confirmTarget = makeTarget(grant: "confirm_writes")
        let fullTarget = makeTarget(grant: "full")
        let offlineFullTarget = makeTarget(grant: "full", usable: false)

        XCTAssertFalse(confirmJob.canMutate(on: readonlyTarget))
        XCTAssertTrue(confirmJob.canMutate(on: confirmTarget))
        XCTAssertTrue(confirmJob.canMutate(on: fullTarget))
        XCTAssertFalse(confirmJob.canMutate(on: offlineFullTarget))

        XCTAssertFalse(fullJob.canMutate(on: readonlyTarget))
        XCTAssertFalse(fullJob.canMutate(on: confirmTarget))
        XCTAssertTrue(fullJob.canMutate(on: fullTarget))

        XCTAssertFalse(shellJob.canMutate(on: readonlyTarget))
        XCTAssertFalse(shellJob.canMutate(on: confirmTarget))
        XCTAssertTrue(shellJob.canMutate(on: fullTarget))
    }

    func testScheduleTriggerAndCancelRepliesDecode() throws {
        let skipped = try decode(ScheduleTriggerReply.self, #"{"launched":false,"skipped":true,"reason":"already_running"}"#)
        XCTAssertEqual(skipped.launched, false)
        XCTAssertEqual(skipped.skipped, true)
        XCTAssertEqual(skipped.reason, "already_running")

        let queued = try decode(ScheduleTriggerReply.self, #"{"launched":false,"queued":true,"reason":"max_concurrent"}"#)
        XCTAssertEqual(queued.queued, true)

        let cancelled = try decode(ScheduleCancelReply.self, #"{"ok":true,"cancelled":false}"#)
        XCTAssertEqual(cancelled.ok, true)
        XCTAssertEqual(cancelled.cancelled, false)
    }

    func testSchedulesSnapshotDecodesAiCreatedAndShellEscalate() throws {
        let raw = #"""
        {
          "revision": 7,
          "hostName": "MacBook Pro",
          "headless": false,
          "timezone": "Asia/Shanghai",
          "settings": { "maxConcurrent": 3, "pausedAll": false },
          "counts": { "total": 2, "enabled": 1, "running": 0, "attention": 1 },
          "lastChange": {
            "action": "created",
            "sourceSessionId": "acp_99",
            "job": {
              "id": "sch_abc123",
              "name": "每日 PR 巡检",
              "enabled": true,
              "origin": "mcp",
              "trigger": { "kind": "cron", "expr": "0 9 * * 1-5", "timezone": "Asia/Shanghai" },
              "executor": { "kind": "agent_session", "prompt": "review PRs", "agentId": "codex" },
              "permissionMode": "confirm_writes",
              "scheduleText": "工作日 09:00",
              "running": false
            }
          },
          "jobs": [
            {
              "id": "sch_abc123",
              "name": "每日 PR 巡检",
              "enabled": true,
              "origin": "mcp",
              "trigger": { "kind": "cron", "expr": "0 9 * * 1-5", "timezone": "Asia/Shanghai" },
              "executor": { "kind": "agent_session", "prompt": "review PRs", "agentId": "codex" },
              "permissionMode": "confirm_writes",
              "scheduleText": "工作日 09:00",
              "running": false
            },
            {
              "id": "sch_shell1",
              "name": "API 探活",
              "enabled": false,
              "origin": "user",
              "trigger": { "kind": "interval", "everyMinutes": 15, "timezone": "UTC" },
              "executor": {
                "kind": "shell_command",
                "command": "curl -fsS https://example.com",
                "escalate": { "onNonZeroExit": true, "agentPrompt": "diagnose" }
              },
              "state": { "circuitTripped": true, "circuitReason": "连续失败 5 次" }
            }
          ]
        }
        """#
        let snap = try decode(SchedulesSnapshot.self, raw)
        XCTAssertEqual(snap.revision, 7)
        XCTAssertEqual(snap.counts.total, 2)
        XCTAssertEqual(snap.counts.attention, 1)
        XCTAssertEqual(snap.lastChange?.action, "created")
        XCTAssertEqual(snap.lastChange?.sourceSessionId, "acp_99")
        XCTAssertTrue(snap.jobs[0].isAiCreated)
        XCTAssertFalse(snap.jobs[0].isZeroTokenShell)
        XCTAssertTrue(snap.jobs[1].isZeroTokenShell)
        XCTAssertTrue(snap.jobs[1].isCircuitTripped)
        XCTAssertEqual(snap.jobs[1].executorBadge, "零 Token · 异常唤醒 AI")
    }

    func testNewDeviceManagementModelsDecodeAndRespectGrantCeilings() throws {
        let providers = try decode(ManagedProviders.self, #"""
        {
          "ccSwitch": true,
          "agents": {
            "claude-code": {
              "file": "~/.claude/settings.json",
              "current": "p1",
              "items": [
                { "id": "p1", "name": "主力中转", "base": "https://relay.example.com", "keyTail": "9f2a", "models": { "sonnet": "claude-sonnet-4-6" } }
              ]
            }
          }
        }
        """#)
        XCTAssertEqual(providers.ccSwitch, true)
        XCTAssertEqual(providers.agents["claude-code"]?.items.first?.modelSummary, "claude-sonnet-4-6")

        let mem = try decode(ManagedMemory.self, #"{"enabled":true,"items":[{"id":"m1","text":"统一简洁回复","projectId":null,"at":"2026-12-26T00:00:00Z"}]}"#)
        XCTAssertTrue(mem.enabled)
        XCTAssertEqual(mem.items.count, 1)

        let market = try decode(ManagedMarket.self, #"{"registryStatus":"connected","autoUpdatePlugins":true,"updatablePluginCount":1,"platforms":[{"id":"x","name":"X","origin":"hsocial","installed":true,"enabled":true,"installedVersion":"1.0.0","availableVersion":"1.1.0","updateAvailable":true}]}"#)
        XCTAssertEqual(market.autoUpdatePlugins, true)
        XCTAssertEqual(market.updatablePluginCount, 1)
        XCTAssertEqual(market.platforms.first?.updateAvailable, true)

        let google = try decode(ManagedGoogleEnvelope.self, #"{"google":{"available":true,"connected":true,"email":"a@example.com","services":[{"id":"gmail","name":"Gmail","granted":true}]}}"#)
        XCTAssertTrue(google.google.connected)
        XCTAssertEqual(google.google.services.first?.granted, true)

        // Desktop returns cacheHitRate on 0...100 scale and stable sessionKey.
        let sessions = try decode(UsageSessionsResponse.self, #"{"items":[{"sessionKey":"s1","agentId":"codex","model":"gpt-5.4","totalTokens":12000,"cacheHitRate":82.5}],"total":1,"page":1,"pageSize":15,"totalPages":1}"#)
        XCTAssertEqual(sessions.items.first?.id, "s1")
        XCTAssertEqual(sessions.items.first?.cacheHitRate, 82.5)

        XCTAssertEqual(ManagePage.providers.needs, .confirmWrites)
        XCTAssertEqual(ManagePage.memory.needs, .confirmWrites)
        XCTAssertEqual(ManagePage.google.needs, .confirmWrites)
        XCTAssertEqual(ManagePage.usage.needs, .readonly)
        XCTAssertEqual(ManagePage.projects.needs, .full)
    }

    func testSessionDigestDecodesScheduleMetadataAndPlanProgress() throws {
        let digest = try decode(SessionDigest.self, #"""
        {
          "id": "acp_1",
          "title": "[定时] 每日 PR 巡检",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-26T01:00:00Z",
          "updatedAt": "2026-12-26T01:01:00Z",
          "running": true,
          "tone": "running",
          "line": "checking",
          "pending": [],
          "origin": "schedule",
          "scheduleId": "sch_abc123",
          "scheduleName": "每日 PR 巡检",
          "plan": { "entries": [{"content": "A", "status": "completed"}, {"content": "B", "status": "in_progress"}] }
        }
        """#)
        XCTAssertTrue(digest.isScheduled)
        XCTAssertEqual(digest.planProgress?.done, 1)
        XCTAssertEqual(digest.planProgress?.total, 2)
    }

    @MainActor
    func testHostRuntimePreservesScheduleMetadataAndRejectsStaleRevision() throws {
        let host = KnownHost(
            hostId: "host_test_1",
            hostStatic: Data(repeating: 1, count: 32),
            relays: [],
            addresses: [],
            name: "Test Mac",
            platform: "darwin",
            version: "1.0.0",
            headless: false,
            pairedAt: Date(),
            lastConnectedAt: nil,
            wasRemoved: false,
            relayPolicy: .lanOnly,
            customRelayOrigin: nil
        )
        let identity = DeviceIdentity(staticKey: Curve25519.KeyAgreement.PrivateKey(), deviceId: "dev_test", keychainError: nil)
        let runtime = HostRuntime(host: host, connection: HostConnection(host: host, identity: identity))

        let detail = try decode(SessionDetail.self, #"""
        {
          "id": "acp_sched_1",
          "title": "[定时] 每日巡检",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-26T01:00:00Z",
          "updatedAt": "2026-12-26T01:01:00Z",
          "entries": [],
          "pendingPermissions": [],
          "origin": "schedule",
          "scheduleId": "sch_1",
          "scheduleName": "每日巡检",
          "plan": { "entries": [{"content": "步骤 1", "status": "completed"}, {"content": "步骤 2", "status": "in_progress"}] }
        }
        """#)
        let runningDigest = runtime.makeDigest(from: detail, running: true)
        XCTAssertTrue(runningDigest.isScheduled)
        XCTAssertEqual(runningDigest.scheduleId, "sch_1")
        XCTAssertEqual(runningDigest.scheduleName, "每日巡检")
        XCTAssertEqual(runningDigest.planProgress?.done, 1)
        XCTAssertEqual(runningDigest.planProgress?.total, 2)

        let finishedDigest = runtime.makeDigest(from: detail, running: false)
        XCTAssertTrue(finishedDigest.isScheduled)
        XCTAssertNil(finishedDigest.plan)

        let snapRev5 = SchedulesSnapshot(
            revision: 5,
            hostName: "Test Mac",
            headless: false,
            timezone: "UTC",
            settings: ScheduleSettings(maxConcurrent: 3, pausedAll: false),
            counts: ScheduleCounts(total: 1, enabled: 1, running: 0, attention: 0),
            jobs: []
        )
        let snapRev3 = SchedulesSnapshot(
            revision: 3,
            hostName: "Test Mac",
            headless: false,
            timezone: "UTC",
            settings: ScheduleSettings(maxConcurrent: 3, pausedAll: true),
            counts: ScheduleCounts(total: 0, enabled: 0, running: 0, attention: 0),
            jobs: []
        )
        runtime.applySchedulesSnapshot(snapRev5)
        XCTAssertEqual(runtime.schedulesSnapshot?.revision, 5)
        XCTAssertEqual(runtime.schedulesSnapshot?.counts.total, 1)

        // Stale lower revision must be ignored.
        runtime.applySchedulesSnapshot(snapRev3)
        XCTAssertEqual(runtime.schedulesSnapshot?.revision, 5)
        XCTAssertEqual(runtime.schedulesSnapshot?.counts.total, 1)
    }

    @MainActor
    func testLiveActivityResolutionCoversPeerSessionsSummaryPlanAndShellSchedules() throws {
        let directTarget = makeTarget(grant: "confirm_writes")
        let peerTarget = ControlTarget(
            hostId: "linux_peer",
            viaHostId: "host_1",
            viaHostName: "MacBook Pro",
            name: "香港云服务器",
            platform: "linux",
            headless: true,
            online: true,
            usable: true,
            transportLabel: "跨机穿透",
            latencyMs: 18,
            grant: "full",
            sessionCount: 1,
            runningCount: 1,
            pendingCount: 0
        )

        // 1. Mesh-proxied running scheduled session with summary planProgress fallback (detail == nil)
        let peerSession = try decode(SessionDigest.self, #"""
        {
          "id": "acp_peer_1",
          "title": "[定时] 晚间巡检",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-26T01:00:00Z",
          "updatedAt": "2026-12-26T01:05:00Z",
          "running": true,
          "tone": "running",
          "line": "检查日志",
          "pending": [],
          "origin": "schedule",
          "scheduleId": "sch_peer_1",
          "scheduleName": "晚间巡检",
          "plan": { "entries": [{"content": "拉取日志", "status": "completed"}, {"content": "分析异常", "status": "in_progress"}] }
        }
        """#)

        let peerPresentation = AppModel.resolveLiveActivityPresentation(
            targets: [directTarget, peerTarget],
            pendingItems: [],
            pendingDraftsCount: 0,
            sessionsForTarget: { $0.hostId == "linux_peer" ? [peerSession] : [] },
            detailForTarget: { _, _ in nil },
            schedulesForTarget: { _ in nil }
        )
        XCTAssertEqual(peerPresentation?.hostId, "linux_peer")
        XCTAssertEqual(peerPresentation?.hostName, "香港云服务器")
        XCTAssertEqual(peerPresentation?.sessionId, "acp_peer_1")
        XCTAssertEqual(peerPresentation?.phase, "running")
        XCTAssertEqual(peerPresentation?.isSchedule, true)
        XCTAssertEqual(peerPresentation?.stepDone, 1)
        XCTAssertEqual(peerPresentation?.stepTotal, 2)
        XCTAssertEqual(peerPresentation?.statusText, "分析异常")

        // 2. Zero-Token Shell running schedule job (no running Agent session) routes directly to schedules
        let shellSnap = try decode(SchedulesSnapshot.self, #"""
        {
          "hostName": "香港云服务器",
          "headless": true,
          "timezone": "Asia/Shanghai",
          "settings": { "maxConcurrent": 3, "pausedAll": false },
          "counts": { "total": 1, "enabled": 1, "running": 1, "attention": 0 },
          "jobs": [
            {
              "id": "sch_shell_live",
              "name": "API 探活脚本",
              "enabled": true,
              "running": true,
              "scheduleText": "每 15 分钟",
              "trigger": { "kind": "interval", "everyMinutes": 15 },
              "executor": { "kind": "shell_command", "command": "curl -fsS https://example.com" }
            }
          ]
        }
        """#)
        let idlePeerTarget = ControlTarget(
            hostId: "linux_peer", viaHostId: "host_1", viaHostName: "MacBook Pro",
            name: "香港云服务器", platform: "linux", headless: true, online: true, usable: true,
            transportLabel: "跨机穿透", latencyMs: 18, grant: "full", sessionCount: 0, runningCount: 0, pendingCount: 0
        )
        let shellPresentation = AppModel.resolveLiveActivityPresentation(
            targets: [directTarget, idlePeerTarget],
            pendingItems: [],
            pendingDraftsCount: 0,
            sessionsForTarget: { _ in [] },
            detailForTarget: { _, _ in nil },
            schedulesForTarget: { $0.hostId == "linux_peer" ? shellSnap : nil }
        )
        XCTAssertEqual(shellPresentation?.hostId, "linux_peer")
        XCTAssertEqual(shellPresentation?.title, "API 探活脚本")
        XCTAssertEqual(shellPresentation?.phase, "running")
        XCTAssertEqual(shellPresentation?.isSchedule, true)
        XCTAssertEqual(shellPresentation?.routeKind, "schedules")
        XCTAssertNil(shellPresentation?.sessionId)
        XCTAssertEqual(shellPresentation?.runningCount, 1)
    }

    func testSessionDigestPartitionByScheduleAndGrouping() throws {
        let normal = try decode(SessionDigest.self, #"""
        {
          "id": "n1",
          "title": "帮我写一个定时脚本",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T01:00:00Z",
          "updatedAt": "2026-12-27T01:00:00Z",
          "running": false,
          "tone": "idle",
          "line": "",
          "pending": []
        }
        """#)
        let schedMeta = try decode(SessionDigest.self, #"""
        {
          "id": "s1",
          "title": "[定时] 每日热榜",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T02:00:00Z",
          "updatedAt": "2026-12-27T02:00:00Z",
          "running": true,
          "tone": "running",
          "line": "",
          "pending": [],
          "origin": "schedule",
          "scheduleId": "sch_hot",
          "scheduleName": "每日热榜"
        }
        """#)
        let schedChild = try decode(SessionDigest.self, #"""
        {
          "id": "s1_sub",
          "title": "子研究",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T02:01:00Z",
          "updatedAt": "2026-12-27T02:01:00Z",
          "running": false,
          "tone": "idle",
          "line": "",
          "pending": [],
          "parentSessionId": "s1",
          "delegateRole": "Research"
        }
        """#)
        let legacyTitle = try decode(SessionDigest.self, #"""
        {
          "id": "s2",
          "title": "[小助] [定时：晚报汇总] 整理今日要闻",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T01:30:00Z",
          "updatedAt": "2026-12-27T01:30:00Z",
          "running": false,
          "tone": "idle",
          "line": "",
          "pending": []
        }
        """#)

        XCTAssertFalse(normal.isScheduled)
        XCTAssertTrue(schedMeta.isScheduled)
        XCTAssertTrue(legacyTitle.isScheduled)
        XCTAssertEqual(legacyTitle.scheduleGroupTitle, "晚报汇总")

        let parts = SessionDigest.partitionBySchedule([normal, schedMeta, schedChild, legacyTitle])
        XCTAssertEqual(parts.normal.map(\.id), ["n1"])
        XCTAssertEqual(parts.scheduled.map(\.id), ["s1", "s1_sub", "s2"])

        let groups = ScheduledSessionGroup.group(parts.scheduled)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.id, "id:sch_hot")
        XCTAssertEqual(groups.first?.title, "每日热榜")
        XCTAssertEqual(groups.first?.sessionTree.first?.descendantCount, 1)
    }

    #if targetEnvironment(simulator)
    @MainActor func testHomeViewSwitchingToScheduledScopeRendersScheduledDeviceTree() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }

        let model = AppModel(savedHosts: [CoreFixture.host()])
        let hub = try XCTUnwrap(model.runtime("hub"))
        hub.connection.simulateConnectedRoute(.lan(label: "局域网"), latencyMs: 12)

        let normal = try decode(SessionDigest.self, #"""
        {
          "id": "n1",
          "title": "普通对话",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T01:00:00Z",
          "updatedAt": "2026-12-27T01:00:00Z",
          "running": false,
          "tone": "idle",
          "line": "",
          "pending": []
        }
        """#)
        let sched = try decode(SessionDigest.self, #"""
        {
          "id": "s1",
          "title": "[定时] 每日热榜",
          "agentId": "codex",
          "modelId": "gpt-5.4",
          "createdAt": "2026-12-27T02:00:00Z",
          "updatedAt": "2026-12-27T02:00:00Z",
          "running": false,
          "tone": "idle",
          "line": "",
          "pending": [],
          "origin": "schedule",
          "scheduleId": "sch_hot",
          "scheduleName": "每日热榜"
        }
        """#)
        let ticket = hub.store.readBarrier(nil)
        let response = MobileSessionsResponse(epoch: "e1", seq: 1, sessions: [normal, sched])
        hub.mergeSessions(response, peer: nil, since: ticket)

        let driver = HomeScopeTestDriver()
        let host = UIHostingController(rootView: HomeScopeTestHostView(driver: driver, model: model))
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(driver.renderedBranches.contains("device:hub"), "Normal scope should render DeviceTree: \(driver.renderedBranches)")
        XCTAssertTrue(driver.renderedBranches.contains("normal-session:n1"), "Normal scope should render normal session: \(driver.renderedBranches)")
        XCTAssertFalse(driver.renderedBranches.contains("scheduled:hub"))

        // Switch from normal -> scheduled on live iOS hierarchy
        driver.scope = .scheduled
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(driver.renderedBranches.contains("scheduled:hub"), "Scheduled scope MUST render ScheduledDeviceTree: \(driver.renderedBranches)")
        XCTAssertTrue(driver.renderedBranches.contains("scheduled-group:每日热榜"), "Scheduled scope MUST render schedule group: \(driver.renderedBranches)")
        XCTAssertTrue(driver.renderedBranches.contains("scheduled-session:s1"), "Scheduled scope MUST render scheduled session: \(driver.renderedBranches)")
        XCTAssertFalse(driver.renderedBranches.contains("device:hub"), "DeviceTree must be replaced when switching to scheduled scope: \(driver.renderedBranches)")
        XCTAssertFalse(driver.renderedBranches.contains("normal-session:n1"))

        // Switch back scheduled -> normal
        driver.scope = .normal
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertTrue(driver.renderedBranches.contains("device:hub"), "Returning to normal scope should render DeviceTree: \(driver.renderedBranches)")
        XCTAssertTrue(driver.renderedBranches.contains("normal-session:n1"))
        XCTAssertFalse(driver.renderedBranches.contains("scheduled:hub"))
    }
    #endif

    func testMcpV2ScopeToggleNeverCollapsesEmptyToAllAndSnapshotDecodes() throws {
        let agents = ["claude-code", "codex", "gemini"]
        // Turning off the last included agent produces explicit `none`, NEVER `all`.
        let noneScope = McpV2Scope(mode: "include", ids: ["claude-code"]).toggling("claude-code", allIds: agents)
        XCTAssertEqual(noneScope, .none)
        XCTAssertFalse(noneScope.includes("claude-code"))

        let oneScope = McpV2Scope.none.toggling("codex", allIds: agents)
        XCTAssertEqual(oneScope, McpV2Scope(mode: "include", ids: ["codex"]))
        XCTAssertTrue(oneScope.includes("codex"))
        XCTAssertFalse(oneScope.includes("claude-code"))

        let allBack = McpV2Scope(mode: "include", ids: ["claude-code", "codex"]).toggling("gemini", allIds: agents)
        XCTAssertEqual(allBack, .all)
        XCTAssertEqual(allBack.jsonValue["mode"]?.string, "all")
        XCTAssertEqual(noneScope.jsonValue["mode"]?.string, "none")

        let raw = #"""
        {
          "schemaVersion": 2,
          "hostId": "host_mac",
          "revision": 42,
          "summary": { "total": 1, "hidden": 0, "enabled": 1, "pending": 1 },
          "items": [
            {
              "id": "ext_github_1",
              "legacyIds": ["mcp_old_1"],
              "definitionId": "io.github.modelcontextprotocol/github",
              "name": "GitHub",
              "label": "GitHub",
              "description": "Official GitHub MCP",
              "owner": "agent",
              "pluginId": null,
              "catalogId": "io.github.modelcontextprotocol/github",
              "distribution": "vendor",
              "publisher": "GitHub",
              "transport": "stdio",
              "displayTarget": "",
              "missingTarget": false,
              "credentials": { "envKeys": ["GITHUB_TOKEN"], "headerKeys": [], "missingKeys": [] },
              "sources": [
                {
                  "id": "src_1",
                  "label": ".claude.json",
                  "kind": "config",
                  "agentId": "claude-code",
                  "agentName": "Claude Code",
                  "projectId": null,
                  "pluginId": null,
                  "nativeName": "github",
                  "status": "present",
                  "disabled": false
                }
              ],
              "policy": {
                "mode": "follow_native",
                "agents": { "mode": "all" },
                "projects": { "mode": "all" },
                "disabledTools": [],
                "shareWithOtherAgents": false,
                "isolation": "session",
                "hidden": false,
                "preferredSourceId": null,
                "revision": 3
              },
              "bindings": [
                { "agentId": "claude-code", "mode": "native", "enforcement": "external", "reasonCode": "follow_native" },
                { "agentId": "codex", "mode": "unshared", "enforcement": "none", "reasonCode": "not_shared" }
              ],
              "health": { "status": "untested", "tools": [], "checkedAt": null, "error": null },
              "actions": {
                "canShare": true,
                "canManage": true,
                "canToggle": true,
                "canEditPolicy": true,
                "canCheck": true,
                "canRemove": false,
                "canForget": true,
                "canEditCredentials": false,
                "canManageApp": false
              }
            }
          ],
          "catalog": [
            {
              "id": "io.github.modelcontextprotocol/github",
              "name": "GitHub MCP",
              "enName": "GitHub MCP",
              "category": "developer",
              "origin": "vendor",
              "author": "GitHub",
              "featured": true,
              "description": "Repos & PRs",
              "enDescription": "Repos & PRs",
              "transport": "stdio",
              "requiredEnvKeys": ["GITHUB_PERSONAL_ACCESS_TOKEN"],
              "trusted": true,
              "requiresInstall": true
            }
          ],
          "agentCapabilities": [
            { "agentId": "claude-code", "protocol": "claude-cli", "supportsSessionMcp": true, "strictMcpConfig": true, "supportsNativeSuppression": true },
            { "agentId": "pi", "protocol": "acp", "supportsSessionMcp": false, "strictMcpConfig": false, "supportsNativeSuppression": false }
          ],
          "sourceErrors": [],
          "migration": {
            "version": 2,
            "legacyIds": { "mcp_old_1": "ext_github_1" },
            "pending": [
              { "legacyId": "mcp_old_1", "instanceId": "ext_github_1", "migrationState": "matched", "needsShareReview": true }
            ]
          }
        }
        """#
        let snap = try decode(McpV2Snapshot.self, raw)
        XCTAssertEqual(snap.schemaVersion, 2)
        XCTAssertEqual(snap.items.count, 1)
        let gh = snap.items[0]
        XCTAssertEqual(gh.ownerLabel, "Agent 原生")
        XCTAssertEqual(gh.healthChip.text, "未检测")
        XCTAssertFalse(gh.actions.canRemove)
        XCTAssertTrue(gh.actions.canForget)
        XCTAssertEqual(snap.catalog[0].matchingInstances(in: snap.items).map(\.id), ["ext_github_1"])

        let rtRaw = #"{"schemaVersion":2,"hostId":"local","revision":4,"hub":{"upstreams":2,"connected":1,"activeProcesses":1},"watcherActive":true,"watchedDirs":3,"agentStats":[{"agentId":"claude-code","protocol":"claude-cli","supportsSessionMcp":true,"nativeCount":1,"managedCount":1,"disabledCount":0}]}"#
        let rt = try decode(McpV2RuntimeSnapshot.self, rtRaw)
        XCTAssertEqual(rt.hub.connected, 1)
        XCTAssertEqual(rt.watcherActive, true)
        XCTAssertEqual(rt.watchedDirs, 3)
        XCTAssertEqual(rt.agentStats?.first?.nativeCount, 1)
    }
}

#if targetEnvironment(simulator)
@MainActor @Observable
private final class HomeScopeTestDriver {
    var scope: HomeSessionScope = .normal
    var path: [AppRoute] = []
    var renderedBranches: [String] = []
}

private struct HomeScopeTestHostView: View {
    @Bindable var driver: HomeScopeTestDriver
    let model: AppModel

    var body: some View {
        HomeView(
            path: $driver.path,
            onReview: {},
            onSearch: {},
            onAddComputer: {},
            externalScope: $driver.scope
        )
        .environment(model)
        .onPreferenceChange(HomeRenderedBranchKey.self) { branches in
            driver.renderedBranches = branches
        }
    }
}
#endif
