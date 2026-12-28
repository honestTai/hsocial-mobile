import ActivityKit
import Foundation

/// hsocial 灵动岛与锁屏实时活动共享模型（同时编译进主 App 与 Widget Extension）。
struct HsocialActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var statusText: String
        /// "running" | "pending" | "completed" | "failed"
        var phase: String
        var runningCount: Int
        var pendingCount: Int
        var agentName: String
        var updatedAt: Date
        var sessionId: String?
        var hostId: String?
        var hostName: String? = nil
        /// 可以直接在锁屏处理的审批；为空时只能打开 App。
        var permissionId: String? = nil
        /// 命令能完整显示且不属于高风险时才提供「允许」。
        var canAllow: Bool? = nil
        var stepDone: Int? = nil
        var stepTotal: Int? = nil
        var startedAt: Date? = nil
        /// 是否来自定时任务（Agent 定时会话或零 Token Shell 定时任务）。
        var isSchedule: Bool? = nil
        /// 灵动岛点击深链目标："session" | "schedules" | "inbox"
        var routeKind: String? = nil
    }

    var hostName: String
    var hostPlatform: String
}
