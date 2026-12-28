import Foundation

// 遥控电脑：与桌面端 desktop/bridge/remote-control.mjs 对齐。
// 每台电脑需要先在电脑上对这台手机打开「允许遥控」，手机不能自己开启。

struct RemoteOwner: Decodable, Hashable {
    let sessionId: String?
    let sessionTitle: String?
    let agentId: String?
}

struct RemoteTerminal: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let exitCode: Int?
    /// 由智能体启动的终端；没有接管时只能观看。
    let agent: Bool
    let held: Bool
    let projectName: String?
    let sessionId: String?
    let sessionTitle: String?
    let agentId: String?

    var writable: Bool { exitCode == nil && (!agent || held) }
}

struct RemoteWindow: Decodable, Hashable {
    struct Active: Decodable, Hashable {
        let name: String
        let title: String?
        let expires: Double?
        let held: Bool
        /// 窗口授权属于某个智能体的对话，而不是手机自己选的窗口。
        let shared: Bool
        let sessionTitle: String?
        let agentId: String?
        var writable: Bool { !shared || held }
    }
    let supported: Bool
    let active: Active?
}

struct RemoteBrowserPage: Decodable, Hashable, Identifiable {
    let id: String
    let held: Bool
    let agentUsed: Bool?
    let tabCount: Int?
    let title: String?
    let url: String?
    let projectName: String?
    let sessionId: String?
    let sessionTitle: String?
    let agentId: String?

    var writable: Bool { sessionId == nil || held }
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return url.flatMap { URL(string: $0)?.host } ?? "空白页"
    }
}

let freeRelayDesktopDisabledCode = "free_relay_desktop_disabled"
let freeRelayDesktopDisabledMessage = "官方免费中继不支持远程桌面（仅支持对话、审批、终端与文件传输），请在局域网下使用或配置自建私有中继。"

struct RemoteStatus: Decodable {
    struct Agent: Decodable, Hashable, Identifiable {
        let tool: String
        let state: String
        let id: String?
        let sessionId: String?
        let sessionTitle: String?
        let agentId: String?
        var key: String { "\(tool)-\(sessionId ?? "")" }
        var taken: Bool { state == "taken" }
    }
    struct Desktop: Decodable {
        let supported: Bool
        let blockedByFreeRelay: Bool?
        let blockedReason: String?
    }
    let allowed: Bool
    let reason: String?
    let hop: String?
    let platform: String?
    let terminals: [RemoteTerminal]?
    let computer: RemoteWindow?
    /// 旧版电脑端没有这一项。
    let desktop: Desktop?
    let browsers: [RemoteBrowserPage]?
    let agents: [Agent]?
}

/// 电脑的实时性能（system.stats）。旧版电脑端没有这些字段。
struct SystemStats: Decodable, Equatable {
    let cpuPercent: Int?
    let memUsedMB: Int?
    let memPercent: Int?
    let totalMemMB: Int?
    let cpuCores: Int?
    let loadAvg: [Double]?
    let diskTotalMB: Int?
    let diskFreeMB: Int?
    let diskPercent: Int?
}

struct RemoteFrame: Decodable {
    struct Tab: Decodable, Hashable, Identifiable {
        let targetId: String
        let title: String?
        let url: String?
        let active: Bool?
        var id: String { targetId }
    }
    let open: Bool?
    let loading: Bool?
    let id: String?
    let title: String?
    let url: String?
    let app: String?
    let held: Bool?
    let expires: Double?
    let width: Double?
    let height: Double?
    let image: String?
    let frameId: String?
    let tabs: [Tab]?
}

struct RemoteApps: Decodable {
    struct App: Decodable, Hashable, Identifiable {
        let pid: Int
        let name: String
        let active: Bool?
        var id: Int { pid }
    }
    let trusted: Bool
    let screenRecording: Bool?
    let apps: [App]
}

struct RemoteWindows: Decodable {
    struct Window: Decodable, Hashable, Identifiable {
        let index: Int
        let title: String
        var id: Int { index }
    }
    let windows: [Window]
}

struct RemoteTerminalList: Decodable { let terminals: [RemoteTerminal] }
struct RemoteBrowserList: Decodable { let browsers: [RemoteBrowserPage] }
struct RemotePageRef: Decodable { let id: String? }

struct RemoteOutput: Decodable {
    let exitCode: Int?
    let agent: Bool
    let held: Bool
    let output: String
    let reset: Bool
    let cursor: Int
    let more: Bool
}

struct UsageQuotas: Decodable {
    struct Window: Decodable, Hashable, Identifiable {
        let id: String
        let label: String
        let usedPercent: Double?
        let resetsAt: JSONValue?
    }
    struct Provider: Decodable, Identifiable {
        let agentId: String
        let name: String
        let windows: [Window]?
        var id: String { agentId }
    }
    let providers: [Provider]
}

/// 画质：自动时按当前线路选择。中继带宽有限，画面更小、刷新更慢。
enum RemoteQuality: String, CaseIterable, Identifiable {
    case auto = "自动", sharp = "清晰", smooth = "省流量"
    var id: String { rawValue }

    func settings(relayed: Bool) -> (maxDim: Int, quality: Int, pause: Double) {
        switch self {
        case .sharp: return (1920, 78, relayed ? 0.8 : 0.35)
        case .smooth: return (900, 35, 1.2)
        case .auto: return relayed ? (1000, 42, 1.0) : (1600, 65, 0.3)
        }
    }
}

/// 对某一台电脑的遥控调用。路由每次重新解析，切线后不会发到旧通道。
@MainActor
struct RemoteClient {
    let model: AppModel
    let hostId: String

    var target: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: nil) }

    func call<T: Decodable>(_ method: String, _ action: String? = nil, _ params: [String: JSONValue] = [:],
                            as type: T.Type, timeout: Double = 20) async throws -> T {
        guard let target, target.usable else { throw RemoteError(code: "offline", message: "电脑离线，重连后继续") }
        var args = params
        args["expectedHostId"] = .string(hostId)
        if let action { args["action"] = .string(action) }
        return try await model.callTarget(hostId: hostId, viaHostId: target.viaHostId, method: method,
                                          params: args, as: type, timeout: timeout)
    }

    func send(_ method: String, _ action: String, _ params: [String: JSONValue] = [:]) async throws {
        _ = try await call(method, action, params, as: JSONValue.self)
    }

    func status() async throws -> RemoteStatus { try await call("remote.status", as: RemoteStatus.self) }
}

extension Error {
    var remoteCode: String { (self as? RemoteError)?.code ?? "" }
    /// 授权被收回或资源已关闭，继续重试没有意义。
    var endsRemote: Bool { ["remote_disabled", "not_found", "restricted", "invalid_target"].contains(remoteCode) }
}

/// 按发起顺序逐个执行输入，避免网络抖动让点击和按键乱序。
@MainActor
final class RemoteQueue {
    private var tail: Task<Void, Never>?
    private(set) var depth = 0

    func add(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        depth += 1
        tail = Task { @MainActor in
            await previous?.value
            await work()
            depth -= 1
        }
    }
}

extension AppModel {
    /// 数据是否经过中继。转接设备看手机到转接电脑这一段。
    func isRelayed(_ target: ControlTarget?) -> Bool {
        guard let target, let rt = runtime(target.viaHostId ?? target.hostId) else { return false }
        return rt.connection.activeTransport?.isLan == false || (target.isProxied && target.transportLabel != "局域网")
    }

    @discardableResult
    func answerQuestion(hostId: String, viaHostId: String?, sessionId: String, questionId: String,
                        answers: [String: JSONValue]?) async -> Bool {
        do {
            let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "acp.answerQuestion", params: [
                "expectedHostId": .string(hostId), "sessionId": .string(sessionId), "questionId": .string(questionId),
                "action": .string(answers == nil ? "decline" : "accept"), "answers": .object(answers ?? [:]),
            ], as: OkResponse.self)
            if res.ok { Haptics.success() }
            await refreshSessionsForTarget(hostId: hostId, viaHostId: viaHostId, reloadSessionId: sessionId)
            return res.ok
        } catch {
            let gone = error.remoteCode == "not_found"
            showToast(icon: "exclamationmark.triangle.fill", text: gone ? "这个问题已经处理过了" : error.localizedDescription, isError: true)
            if gone { await refreshSessionsForTarget(hostId: hostId, viaHostId: viaHostId, reloadSessionId: sessionId) }
            return false
        }
    }

    func compactSession(hostId: String, viaHostId: String?, sessionId: String) async {
        do {
            let res = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "acp.compactSession",
                                              params: ["expectedHostId": .string(hostId), "sessionId": .string(sessionId)], timeout: 60)
            showToast(icon: "checkmark.circle.fill", text: res["compacted"]?.bool == true ? "已压缩上下文" : "目前没有可压缩的内容")
            await loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    func dequeuePrompt(hostId: String, viaHostId: String?, sessionId: String, queueId: String) async -> Bool {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "acp.dequeue",
                                        params: ["expectedHostId": .string(hostId), "sessionId": .string(sessionId), "queueId": .string(queueId)])
            await loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
            return true
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return false
        }
    }

    @discardableResult
    func queueAction(hostId: String, viaHostId: String?, sessionId: String, queueId: String, action: String) async -> Bool {
        do {
            let res = try await callTarget(
                hostId: hostId,
                viaHostId: viaHostId,
                method: "acp.queueAction",
                params: [
                    "expectedHostId": .string(hostId),
                    "sessionId": .string(sessionId),
                    "queueId": .string(queueId),
                    "action": .string(action),
                ],
                as: QueueActionResponse.self,
                timeout: 25
            )
            if res.steered == true {
                showToast(icon: "bolt.fill", text: "已插队引导当前回合")
            } else if res.interrupted == true || res.started == true {
                showToast(icon: "bolt.fill", text: "已立即执行插队指令")
            } else if res.promoted == true {
                let msg: String
                switch res.reason {
                case "pending_approval": msg = "当前在等审批，已置顶到队首"
                case "permission_mismatch": msg = "权限与当前回合不一致，已置顶到队首"
                case "steerer_deferred": msg = "当前回合暂未接收引导，已置顶到队首"
                case "agent_unsupported": msg = "当前 Agent 不支持运行中引导，已置顶到队首"
                default: msg = "已置顶到队首，下一轮优先执行"
                }
                showToast(icon: "arrow.up.to.line", text: msg)
            }
            await loadSession(hostId: hostId, viaHostId: viaHostId, sessionId: sessionId)
            return true
        } catch {
            let code = error.remoteCode
            if code == "METHOD_NOT_FOUND" || code == "unknown_method" {
                showToast(icon: "info.circle", text: "目标电脑端暂不支持队列插队，请更新桌面端或先撤回重发", isError: true)
            } else {
                showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            }
            return false
        }
    }

    func quotas(_ target: ControlTarget) async throws -> UsageQuotas {
        try await callTarget(hostId: target.hostId, viaHostId: target.viaHostId, method: "usage.quotas",
                             params: ["expectedHostId": .string(target.hostId)], as: UsageQuotas.self, timeout: 25)
    }

    /// 锁屏实况 / 灵动岛按钮。App 可能刚在后台被唤起，需要先连上电脑再提交。
    func respondFromLiveActivity(hostId: String, sessionId: String, permissionId: String, decision: String) async {
        func item() -> NeedsYouItem? {
            allPendingItems.first { $0.hostId == hostId && $0.sessionId == sessionId && $0.permission.id == permissionId && !$0.isQuestion }
        }
        connectAll()
        for _ in 0..<60 where targetInfo(hostId: hostId, viaHostId: nil)?.usable != true {
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let target = targetInfo(hostId: hostId, viaHostId: nil), target.usable else {
            await NotificationManager.shared.showLiveActivityNote("没能连上电脑，请打开 App 处理")
            return
        }
        await refreshSessionsForTarget(hostId: hostId, viaHostId: target.viaHostId)
        guard let hit = item() else {
            showToast(icon: "checkmark.circle", text: "这项操作已经处理过了")
            syncLiveActivity()
            return
        }
        if await respondPermission(hit, decision: decision) {
            syncLiveActivity()
        } else {
            await NotificationManager.shared.showLiveActivityNote("没有提交成功，请打开 App 处理")
        }
    }
}
