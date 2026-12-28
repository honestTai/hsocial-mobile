import ActivityKit
import Foundation
import Observation
import UIKit
import UserNotifications

/// 统一管理 iOS 本地通知（UNUserNotificationCenter）与灵动岛 / 锁屏实时活动（ActivityKit）。
@MainActor
@Observable
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    enum DeepLinkTarget: Equatable {
        case session(hostId: String, sessionId: String)
        case schedules(hostId: String)
        case inbox
    }

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private(set) var liveActivitiesEnabled: Bool = ActivityAuthorizationInfo().areActivitiesEnabled
    private(set) var hasActiveLiveActivity: Bool = false

    var notificationsEnabled: Bool {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "notify.enabled") }
    }
    var approvalAlertsEnabled: Bool {
        didSet { UserDefaults.standard.set(approvalAlertsEnabled, forKey: "notify.approvals") }
    }
    var completionAlertsEnabled: Bool {
        didSet { UserDefaults.standard.set(completionAlertsEnabled, forKey: "notify.completions") }
    }
    var liveActivityEnabled: Bool {
        didSet {
            UserDefaults.standard.set(liveActivityEnabled, forKey: "notify.liveActivity")
            if !liveActivityEnabled {
                Task { await endLiveActivity(immediate: true) }
            }
        }
    }

    @ObservationIgnored var onOpenTarget: ((DeepLinkTarget) -> Void)?
    @ObservationIgnored private var notifiedApprovalIds = Set<String>()
    @ObservationIgnored private var activeActivity: Activity<HsocialActivityAttributes>?
    @ObservationIgnored private var endTask: Task<Void, Never>?
    @ObservationIgnored private var lastStateSignature: String?
    @ObservationIgnored private var runStart: (id: String?, at: Date)?
    @ObservationIgnored private var transientAlertUntil: Date?

    var hasActiveTransientAlert: Bool {
        guard let until = transientAlertUntil else { return false }
        return until > Date()
    }

    private override init() {
        let defaults = UserDefaults.standard
        notificationsEnabled = defaults.object(forKey: "notify.enabled") as? Bool ?? true
        approvalAlertsEnabled = defaults.object(forKey: "notify.approvals") as? Bool ?? true
        completionAlertsEnabled = defaults.object(forKey: "notify.completions") as? Bool ?? true
        liveActivityEnabled = defaults.object(forKey: "notify.liveActivity") as? Bool ?? true
        super.init()
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshAuthorizationStatus() }
    }

    var permissionStatusLabel: String {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return "已允许"
        case .denied: return "已关闭"
        default: return "未授权"
        }
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
        liveActivitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        hasActiveLiveActivity = !(Activity<HsocialActivityAttributes>.activities.isEmpty)
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge, .timeSensitive]
            )
            await refreshAuthorizationStatus()
            return granted
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Local Notifications

    func notifyPendingApproval(
        hostId: String,
        hostName: String,
        sessionId: String,
        sessionTitle: String,
        approvalId: String,
        command: String
    ) {
        guard notificationsEnabled, approvalAlertsEnabled else { return }
        guard notifiedApprovalIds.insert("\(hostId):\(approvalId)").inserted else { return }
        if notifiedApprovalIds.count > 200 { notifiedApprovalIds.removeAll() }

        let content = UNMutableNotificationContent()
        content.title = "待你审批 · \(hostName)"
        let cleanCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        content.subtitle = sessionTitle
        content.body = cleanCmd.isEmpty ? "Agent 正在等待你确认操作" : String(cleanCmd.prefix(120))
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["hostId": hostId, "sessionId": sessionId, "kind": "approval"]
        content.threadIdentifier = "hsocial-approval-\(hostId)"

        let req = UNNotificationRequest(
            identifier: "hsocial.approval.\(approvalId)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    func notifyQuestion(hostId: String, hostName: String, sessionId: String, sessionTitle: String, at: String) {
        guard notificationsEnabled, approvalAlertsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "等你回答 · \(hostName)"
        content.subtitle = sessionTitle
        content.body = "智能体有问题需要你确认后才能继续"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["hostId": hostId, "sessionId": sessionId, "kind": "question"]
        content.threadIdentifier = "hsocial-approval-\(hostId)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hsocial.question.\(sessionId).\(at)", content: content, trigger: nil))
    }

    func notifySessionFinished(
        hostId: String,
        hostName: String,
        sessionId: String,
        sessionTitle: String,
        failed: Bool,
        summary: String
    ) {
        guard notificationsEnabled, completionAlertsEnabled else { return }
        // 仅在 App 处于非前台时弹窗提醒，避免打断当前阅读
        guard UIApplication.shared.applicationState != .active else { return }

        let content = UNMutableNotificationContent()
        content.title = failed ? "任务执行失败 · \(hostName)" : "任务已完成 · \(hostName)"
        content.subtitle = sessionTitle
        let clean = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = clean.isEmpty ? (failed ? "请点开查看错误详情" : "请点开查看结果与产出文件") : String(clean.prefix(120))
        content.sound = .default
        content.userInfo = ["hostId": hostId, "sessionId": sessionId, "kind": failed ? "failed" : "completed"]
        content.threadIdentifier = "hsocial-session-\(hostId)"

        let req = UNNotificationRequest(
            identifier: "hsocial.session.\(sessionId).\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    func notifyScheduleEvent(
        hostId: String,
        hostName: String,
        jobId: String,
        jobName: String,
        sessionId: String?,
        kind: String, // circuit_breaker | approval | failed | escalated | completed
        summary: String
    ) {
        guard notificationsEnabled else { return }
        let isUrgent = (kind == "circuit_breaker" || kind == "approval" || kind == "failed")
        if isUrgent {
            guard approvalAlertsEnabled || completionAlertsEnabled else { return }
        } else {
            guard completionAlertsEnabled, UIApplication.shared.applicationState != .active else { return }
        }

        let content = UNMutableNotificationContent()
        switch kind {
        case "circuit_breaker":
            content.title = "定时任务已熔断 · \(hostName)"
            content.interruptionLevel = .timeSensitive
        case "approval":
            content.title = "定时任务待审批 · \(hostName)"
            content.interruptionLevel = .timeSensitive
        case "failed":
            content.title = "定时任务执行失败 · \(hostName)"
            content.interruptionLevel = .timeSensitive
        case "escalated":
            content.title = "定时任务已唤醒 AI 诊断 · \(hostName)"
        default:
            content.title = "定时任务已完成 · \(hostName)"
        }
        content.subtitle = jobName
        let clean = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = clean.isEmpty ? "点开查看本次运行结果与详情" : String(clean.prefix(120))
        content.sound = .default
        var userInfo: [String: Any] = ["hostId": hostId, "jobId": jobId, "kind": "schedule", "tab": "schedules"]
        if let sessionId, !sessionId.isEmpty { userInfo["sessionId"] = sessionId }
        content.userInfo = userInfo
        content.threadIdentifier = "hsocial-schedule-\(hostId)"

        let req = UNNotificationRequest(
            identifier: "hsocial.schedule.\(hostId).\(jobId).\(kind).\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    func sendTestAlertAndLiveActivity(hostName: String = "Zhou的MacBook Pro") async {
        if authorizationStatus == .notDetermined {
            _ = await requestAuthorization()
        }
        let content = UNMutableNotificationContent()
        content.title = "hsocial 通知测试 · \(hostName)"
        content.body = "通知通道正常！后续待审批与任务完成会即时提醒。"
        content.sound = .default
        content.userInfo = ["kind": "inbox"]
        let req = UNNotificationRequest(
            identifier: "hsocial.test.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
        )
        try? await UNUserNotificationCenter.current().add(req)

        if liveActivityEnabled && ActivityAuthorizationInfo().areActivitiesEnabled {
            updateLiveActivity(
                hostName: hostName,
                hostPlatform: "darwin",
                title: "灵动岛实时状态预览",
                statusText: "正在同步远程任务与审批状态…",
                phase: "running",
                runningCount: 1,
                pendingCount: 0,
                agentName: "hsocial",
                sessionId: nil,
                hostId: nil,
                autoDismissAfter: 12
            )
        }
    }

    func syncBadge(count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count))
    }

    // MARK: - Live Activity / Dynamic Island

    func updateLiveActivity(
        hostName: String,
        hostPlatform: String,
        title: String,
        statusText: String,
        phase: String,
        runningCount: Int,
        pendingCount: Int,
        agentName: String,
        sessionId: String?,
        hostId: String?,
        permissionId: String? = nil,
        canAllow: Bool = false,
        stepDone: Int? = nil,
        stepTotal: Int? = nil,
        isSchedule: Bool = false,
        routeKind: String? = nil,
        autoDismissAfter: TimeInterval? = nil
    ) {
        endTask?.cancel()
        endTask = nil
        transientAlertUntil = autoDismissAfter.map { Date().addingTimeInterval($0) }

        guard liveActivityEnabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }

        let signature = "\(hostName)|\(title)|\(statusText)|\(phase)|\(runningCount)|\(pendingCount)|\(agentName)|\(sessionId ?? "")|\(permissionId ?? "")|\(canAllow)|\(stepDone ?? -1)/\(stepTotal ?? 0)|\(isSchedule)|\(routeKind ?? "")"
        if signature == lastStateSignature, !(Activity<HsocialActivityAttributes>.activities.isEmpty), autoDismissAfter == nil {
            return
        }
        lastStateSignature = signature
        // 换了对话或定时任务才重新计时，同一轮里的状态更新不清零。
        let runKey = sessionId ?? "\(hostId ?? ""):\(title)"
        if runStart?.id != runKey { runStart = (runKey, Date()) }

        let state = HsocialActivityAttributes.ContentState(
            title: title,
            statusText: statusText,
            phase: phase,
            runningCount: runningCount,
            pendingCount: pendingCount,
            agentName: agentName,
            updatedAt: Date(),
            sessionId: sessionId,
            hostId: hostId,
            hostName: hostName,
            permissionId: permissionId,
            canAllow: canAllow,
            stepDone: stepDone,
            stepTotal: stepTotal,
            startedAt: runStart?.at,
            isSchedule: isSchedule ? true : nil,
            routeKind: routeKind
        )

        if let existing = activeActivity ?? Activity<HsocialActivityAttributes>.activities.first {
            activeActivity = existing
            hasActiveLiveActivity = true
            Task {
                await existing.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)))
            }
        } else {
            let attrs = HsocialActivityAttributes(hostName: hostName, hostPlatform: hostPlatform)
            do {
                let activity = try Activity.request(
                    attributes: attrs,
                    content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)),
                    pushType: nil
                )
                activeActivity = activity
                hasActiveLiveActivity = true
            } catch {
                hasActiveLiveActivity = false
            }
        }

        if let autoDismissAfter {
            endTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(autoDismissAfter))
                guard !Task.isCancelled else { return }
                await self?.endLiveActivity(immediate: false)
            }
        }
    }

    /// 实况按钮处理过程中的提示，例如没连上电脑。
    func showLiveActivityNote(_ text: String) async {
        lastStateSignature = nil
        for act in Activity<HsocialActivityAttributes>.activities {
            var state = act.content.state
            state.statusText = text
            state.permissionId = nil
            await act.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)))
        }
    }

    func endLiveActivity(immediate: Bool) async {
        runStart = nil
        transientAlertUntil = nil
        endTask?.cancel()
        endTask = nil
        lastStateSignature = nil
        let policy: ActivityUIDismissalPolicy = immediate ? .immediate : .default
        for act in Activity<HsocialActivityAttributes>.activities {
            await act.end(nil, dismissalPolicy: policy)
        }
        activeActivity = nil
        hasActiveLiveActivity = false
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        return [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let hostId = info["hostId"] as? String
        let sessionId = info["sessionId"] as? String
        let tab = info["tab"] as? String
        await MainActor.run {
            if let hostId, let sessionId, !hostId.isEmpty, !sessionId.isEmpty {
                self.onOpenTarget?(.session(hostId: hostId, sessionId: sessionId))
            } else if tab == "schedules", let hostId, !hostId.isEmpty {
                self.onOpenTarget?(.schedules(hostId: hostId))
            } else {
                self.onOpenTarget?(.inbox)
            }
        }
    }
}
