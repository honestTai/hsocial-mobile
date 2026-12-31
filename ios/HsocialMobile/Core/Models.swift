import Foundation

// 与桌面端 desktop/src/types.ts、mobile-link.mjs、bot-manager.mjs、file-preview.mjs 对齐的强类型模型。

struct EffortOption: Codable, Hashable, Identifiable {
    let id: String
    let label: String
    let description: String?
}

struct AgentModel: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let efforts: [String]?
    let effortOptions: [EffortOption]?
    let defaultEffort: String?
}

struct AgentCapabilities: Codable, Hashable {
    let attachments, mcp, delegation, steering, resume, reasoning: String?
    var summary: String {
        let features = [(attachments, "文件引用"), (delegation, "委派任务"), (steering, "实时追问"), (resume, "恢复上下文"), (reasoning, "思考强度")]
        return features.compactMap { $0.0 == "supported" ? $0.1 : nil }.joined(separator: " · ")
    }
}

struct AgentPrefs: Codable, Hashable {
    let followUp: String?
    let modelId: String?
    let effort: String?
}

struct AgentInfo: Codable, Hashable, Identifiable {
    let capabilities: AgentCapabilities?
    var prefs: AgentPrefs? = nil
    let id: String
    let name: String
    let vendor: String?
    let badge: String?
    let accent: String?
    let installed: Bool
    let models: [AgentModel]
    let defaultModel: String
    let efforts: [String]?
    let defaultEffort: String?
    var installedVersion: String? = nil
    var latestVersion: String? = nil
    var updateAvailable: Bool? = nil
    var supportsAutoInstall: Bool? = nil
    var supportsAutoUpdate: Bool? = nil

    func model(_ id: String?) -> AgentModel? {
        models.first { $0.id == id } ?? models.first { $0.id == defaultModel } ?? models.first
    }
}

struct AgentsResponse: Codable {
    struct Settings: Codable, Hashable { let autoUpdateEnabled: Bool }
    var agentSettings: Settings? = nil
    let agents: [AgentInfo]
    let defaultAgent: String

    /// 这台电脑上能用的智能体，顺序与电脑端一致。
    var installed: [AgentInfo] { agents.filter(\.installed) }
    /// 电脑端的默认智能体。没装时用第一个能用的，都没有则为 nil。
    var preferred: AgentInfo? { installed.first { $0.id == defaultAgent } ?? installed.first }
}

struct ExecutionWorkspace: Decodable {
    struct Project: Decodable, Identifiable {
        let id: String
        let name: String
        let isGit: Bool?
        let branch: String?
        let exists: Bool?
        let shareExports: Bool?
    }
    struct Tool: Decodable, Identifiable {
        let id: String
        let name: String
    }
    let projects: [Project]
    let agentId: String
    let projectId: String?
    let mcpServers: [Tool]
    let skills: [Tool]
}

/// 会话父子协作树节点（与桌面端 `buildSessionTree` 语义一致）：支持子智能体嵌套折叠与状态聚合。
struct SessionTreeNode: Identifiable, Equatable {
    let session: SessionDigest
    let children: [SessionTreeNode]
    let descendantCount: Int

    var id: String { session.id }
    var hasChildren: Bool { !children.isEmpty }
    var anyDescendantRunning: Bool {
        children.contains { $0.session.running || $0.anyDescendantRunning }
    }
    var anyDescendantNeedsYou: Bool {
        children.contains { $0.session.needsYou || $0.anyDescendantNeedsYou }
    }
}

/// 首页「设备 → 文件夹 → 对话」中的一个文件夹。projectId 为 nil 表示未归入文件夹。
struct ConversationFolder: Identifiable, Equatable {
    let projectId: String?
    let name: String
    let branch: String?
    let available: Bool
    let sessions: [SessionDigest]

    var id: String { projectId ?? "" }
    var waitingCount: Int { sessions.filter(\.needsYou).count }
    var runningCount: Int { sessions.filter { $0.running && !$0.needsYou }.count }

    /// 将当前文件夹内的扁平会话列表构建为父→子智能体树（保留排序，环/孤儿自动提升为根节点，防止丢失）。
    var sessionTree: [SessionTreeNode] {
        Self.buildSessionTree(sessions)
    }

    static func buildSessionTree(_ list: [SessionDigest]) -> [SessionTreeNode] {
        guard !list.isEmpty else { return [] }
        var byId: [String: SessionDigest] = [:]
        byId.reserveCapacity(list.count)
        for s in list { byId[s.id] = s }

        var childrenMap: [String: [SessionDigest]] = [:]
        var roots: [SessionDigest] = []
        for s in list {
            if let pid = s.parentSessionId, !pid.isEmpty, pid != s.id, byId[pid] != nil {
                childrenMap[pid, default: []].append(s)
            } else {
                roots.append(s)
            }
        }

        var visited = Set<String>()
        func build(_ session: SessionDigest, depth: Int) -> SessionTreeNode {
            visited.insert(session.id)
            let rawChildren = depth < 4 ? (childrenMap[session.id] ?? []) : []
            var builtChildren: [SessionTreeNode] = []
            var count = 0
            for child in rawChildren where !visited.contains(child.id) {
                let node = build(child, depth: depth + 1)
                builtChildren.append(node)
                count += 1 + node.descendantCount
            }
            return SessionTreeNode(session: session, children: builtChildren, descendantCount: count)
        }

        var result: [SessionTreeNode] = []
        for root in roots where !visited.contains(root.id) {
            result.append(build(root, depth: 0))
        }
        for s in list where !visited.contains(s.id) {
            result.append(build(s, depth: 0))
        }
        return result
    }

    /// 文件夹保持执行设备上的顺序，避免运行时跳动。projects 为 nil 表示列表还没读到，
    /// 此时先按对话自带的项目信息归组。
    static func group(projects: [ExecutionWorkspace.Project]?, sessions: [SessionDigest]) -> [ConversationFolder] {
        let grouped = Dictionary(grouping: sessions) { $0.projectId ?? "" }
        func sorted(_ key: String) -> [SessionDigest] {
            (grouped[key] ?? []).sorted {
                let l = rank($0), r = rank($1)
                return l == r ? $0.updatedAt > $1.updatedAt : l < r
            }
        }
        var folders = (projects ?? []).map {
            ConversationFolder(projectId: $0.id, name: $0.name, branch: $0.isGit == true ? $0.branch : nil,
                               available: $0.exists != false, sessions: sorted($0.id))
        }
        let known = Set(folders.map(\.id))
        let orphans = grouped.keys.filter { !$0.isEmpty && !known.contains($0) }.map { key in
            ConversationFolder(projectId: key, name: grouped[key]?.compactMap(\.projectName).first ?? "已移除的文件夹",
                               branch: nil, available: projects == nil, sessions: sorted(key))
        }
        folders += orphans.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        folders.append(ConversationFolder(projectId: nil, name: "未归入文件夹", branch: nil, available: true, sessions: sorted("")))
        return folders
    }

    private static func rank(_ s: SessionDigest) -> Int { s.needsYou ? 0 : s.running ? 1 : 2 }
}

/// 首页「定时会话」视图中按定时任务归类的分组。
struct ScheduledSessionGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let scheduleId: String?
    let sessions: [SessionDigest]

    var waitingCount: Int { sessions.filter(\.needsYou).count }
    var runningCount: Int { sessions.filter { $0.running && !$0.needsYou }.count }
    var latestUpdatedAt: String { sessions.map(\.updatedAt).max() ?? "" }
    var sessionTree: [SessionTreeNode] { ConversationFolder.buildSessionTree(sessions) }

    static func group(_ sessions: [SessionDigest]) -> [ScheduledSessionGroup] {
        guard !sessions.isEmpty else { return [] }
        var byId: [String: SessionDigest] = [:]
        byId.reserveCapacity(sessions.count)
        for s in sessions { byId[s.id] = s }

        func rootSession(for s: SessionDigest) -> SessionDigest {
            var cur = s
            var visited: Set<String> = [s.id]
            while let pid = cur.parentSessionId, !pid.isEmpty, !visited.contains(pid), let parent = byId[pid] {
                visited.insert(pid)
                cur = parent
            }
            return cur
        }

        let grouped = Dictionary(grouping: sessions) { rootSession(for: $0).scheduleGroupKey }
        return grouped.map { key, list in
            let sorted = list.sorted {
                let l = $0.needsYou ? 0 : ($0.running ? 1 : 2)
                let r = $1.needsYou ? 0 : ($1.running ? 1 : 2)
                return l == r ? $0.updatedAt > $1.updatedAt : l < r
            }
            let anchor = sorted.first(where: { $0.parentSessionId?.isEmpty != false }) ?? sorted[0]
            return ScheduledSessionGroup(
                id: key,
                title: anchor.scheduleGroupTitle,
                scheduleId: sorted.compactMap(\.scheduleId).first(where: { !$0.isEmpty }),
                sessions: sorted
            )
        }.sorted { lhs, rhs in
            if lhs.waitingCount != rhs.waitingCount { return lhs.waitingCount > rhs.waitingCount }
            if lhs.runningCount != rhs.runningCount { return lhs.runningCount > rhs.runningCount }
            return lhs.latestUpdatedAt > rhs.latestUpdatedAt
        }
    }
}

struct PromptResponse: Decodable {
    let sessionId: String
    var queued: Bool? = nil
    var steered: Bool? = nil
    var queueReason: String? = nil
}

struct QueueActionResponse: Decodable {
    let ok: Bool
    var action: String? = nil
    var steered: Bool? = nil
    var promoted: Bool? = nil
    var started: Bool? = nil
    var interrupted: Bool? = nil
    var reason: String? = nil
    var queuedPrompts: [QueuedPrompt]? = nil
}

/// A retry must carry the same ID only while the entire submitted task is unchanged.
struct PromptAttempt {
    private var last: [String: JSONValue]?
    private var requestId = ""
    mutating func prepare(_ payload: [String: JSONValue]) -> [String: JSONValue] {
        if payload != last {
            last = payload
            requestId = UUID().uuidString
        }
        var request = payload
        request["clientRequestId"] = .string(requestId)
        return request
    }
}

enum PermissionMode: String, Codable, CaseIterable, Identifiable {
    case readonly
    case confirmWrites = "confirm_writes"
    case full

    var id: String { rawValue }
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    func capped(at limit: PermissionMode) -> PermissionMode { rank <= limit.rank ? self : limit }
    /// 转发时每一跳都要允许，取较低的一级。无法识别的值按只读处理。
    static func tighter(_ a: String?, _ b: String?) -> PermissionMode {
        let x = a.flatMap(Self.init(rawValue:)) ?? .readonly, y = b.flatMap(Self.init(rawValue:)) ?? .readonly
        return x.capped(at: y)
    }

    var label: String {
        switch self {
        case .readonly: return "只读分析"
        case .confirmWrites: return "写入确认"
        case .full: return "完全访问"
        }
    }

    var shortLabel: String {
        switch self {
        case .readonly: return "只读"
        case .confirmWrites: return "确认写入"
        case .full: return "完全访问"
        }
    }

    var icon: String {
        switch self {
        case .readonly: return "lock"
        case .confirmWrites: return "checkmark.shield"
        case .full: return "bolt.shield"
        }
    }

    var detail: String {
        switch self {
        case .readonly: return "只允许读取类命令，所有写入动作一律拦截"
        case .confirmWrites: return "按 Agent 的权限规则审批文件修改、命令或发布操作"
        case .full: return "不再逐条确认，直接修改文件和运行命令"
        }
    }
}

// MARK: - Session Digest & Pending Permissions

struct PendingPermission: Codable, Hashable, Identifiable {
    let id: String
    let command: String
    let at: String
    let destructive: Bool?
    var onceOnly: Bool? = nil

    var approvalTitle: String {
        onceOnly == true ? "请确认本次操作" : "Agent 请求确认操作"
    }

    func accepts(_ decision: String) -> Bool {
        decision == "reject" || decision == "allow_once" || (decision == "allow_always" && onceOnly != true)
    }
}

enum SessionTone: String, Codable, Hashable {
    case waiting, running, failed, idle
}

struct SessionDigest: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var agentId: String
    var modelId: String
    var effort: String?
    var permissionMode: PermissionMode?
    var projectId: String?
    var projectName: String?
    let createdAt: String
    var updatedAt: String
    var entryCount: Double?
    var running: Bool
    var tone: SessionTone
    var line: String
    var toolCount: Double?
    var pending: [PendingPermission]
    /// 智能体在等你回答的问题数。旧版电脑端不带这个字段。
    var questionCount: Int? = nil
    /// 定时任务触发来源与关联任务元数据。旧版电脑端不带这些字段。
    var origin: String? = nil
    var scheduleId: String? = nil
    var scheduleName: String? = nil
    var plan: JSONValue? = nil
    /// 子智能体关联字段（与桌面端 `digest.mjs` 协议一致，旧主机不带此字段）。
    var parentSessionId: String? = nil
    var delegateRole: String? = nil
    /// 跨设备来源与当前实时协作摘要（旧主机不带此字段）。
    var remoteOrigin: RemoteOriginRef? = nil
    var activeCollab: ActiveCollabSummary? = nil
    var archived: Bool? = nil
    var failed: Bool? = nil
    var pendingCount: Int? = nil
    var worktreePath: String? = nil
    var worktreeBranch: String? = nil
    var worktreeRemoved: Bool? = nil
    var sourceHostId: String? = nil
    var sourceSessionId: String? = nil
    var targetHostId: String? = nil
    var targetSessionId: String? = nil

    var openQuestions: Int { questionCount ?? 0 }
    var needsYou: Bool { !pending.isEmpty || openQuestions > 0 }
    var isScheduled: Bool {
        if origin == "schedule" { return true }
        if let sid = scheduleId, !sid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return Self.hasScheduledTitlePrefix(title)
    }
    var isSubagent: Bool { parentSessionId?.isEmpty == false }

    static func hasScheduledTitlePrefix(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[定时]") || trimmed.hasPrefix("[定时诊断]") || trimmed.hasPrefix("[定时：") || trimmed.hasPrefix("[定时:") {
            return true
        }
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("[定时]") || rest.hasPrefix("[定时诊断]") || rest.hasPrefix("[定时：") || rest.hasPrefix("[定时:") {
                return true
            }
        }
        return false
    }

    static func strippedScheduleTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let prefix = String(s[...close])
            if !prefix.hasPrefix("[定时") {
                let rest = s[s.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("[定时") { s = String(rest) }
            }
        }
        for marker in ["[定时诊断：", "[定时诊断:", "[定时：", "[定时:"] {
            if s.hasPrefix(marker), let close = s.firstIndex(of: "]") {
                let start = s.index(s.startIndex, offsetBy: marker.count)
                let named = String(s[start..<close]).trimmingCharacters(in: .whitespaces)
                if !named.isEmpty { return named }
            }
        }
        for prefix in ["[定时诊断]", "[定时]"] {
            if s.hasPrefix(prefix) {
                return String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return s
    }

    var scheduleGroupKey: String {
        if let sid = scheduleId?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            return "id:\(sid)"
        }
        if let name = scheduleName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return "name:\(name)"
        }
        let cleaned = Self.strippedScheduleTitle(title)
        return cleaned.isEmpty ? "unnamed" : "title:\(cleaned)"
    }

    var scheduleGroupTitle: String {
        if let name = scheduleName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let cleaned = Self.strippedScheduleTitle(title)
        return cleaned.isEmpty ? "定时任务" : cleaned
    }

    /// 将同一设备上的会话拆分为「正常对话」与「定时会话」（定时会话派生的子智能体会一并归入定时分组）。
    static func partitionBySchedule(_ sessions: [SessionDigest]) -> (normal: [SessionDigest], scheduled: [SessionDigest]) {
        guard !sessions.isEmpty else { return ([], []) }
        var byId: [String: SessionDigest] = [:]
        byId.reserveCapacity(sessions.count)
        for s in sessions { byId[s.id] = s }

        var memo: [String: Bool] = [:]
        func belongsToSchedule(_ s: SessionDigest) -> Bool {
            if let cached = memo[s.id] { return cached }
            if s.isScheduled {
                memo[s.id] = true
                return true
            }
            var visited: Set<String> = [s.id]
            var pid = s.parentSessionId
            while let id = pid, !id.isEmpty, !visited.contains(id) {
                visited.insert(id)
                guard let parent = byId[id] else { break }
                if memo[parent.id] == true || parent.isScheduled {
                    for vid in visited { memo[vid] = true }
                    return true
                }
                if memo[parent.id] == false { break }
                pid = parent.parentSessionId
            }
            memo[s.id] = false
            return false
        }

        var normal: [SessionDigest] = []
        var scheduled: [SessionDigest] = []
        for s in sessions {
            if belongsToSchedule(s) {
                scheduled.append(s)
            } else {
                normal.append(s)
            }
        }
        return (normal, scheduled)
    }

    var planProgress: (done: Int, total: Int, current: String?)? {
        guard let steps = plan?["entries"]?.array, !steps.isEmpty else { return nil }
        return (steps.filter { $0["status"]?.string == "completed" }.count, steps.count,
                steps.first { $0["status"]?.string == "in_progress" }?["content"]?.string)
    }
}

struct MobileSessionsResponse: Codable {
    let epoch: String?
    let seq: Int?
    let sessions: [SessionDigest]
}

struct OkResponse: Codable {
    let ok: Bool
}

struct RunRoutineResponse: Codable {
    let started: Bool?
    let alreadyRunning: Bool?
    let routineId: String?
}

struct QueuedPrompt: Codable, Hashable, Identifiable {
    let id: String
    let text: String
    let at: String
    var deliveryUncertain: Bool? = nil
}

enum EntryKind: String, Codable {
    case user, thought, assistant, error, tool, permission, question
    /// 电脑端以后新增的类型：忽略这一条，而不是让整个对话打不开。
    case unknown

    init(from decoder: Decoder) throws {
        self = EntryKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

/// 智能体向用户提的一个问题。
struct AgentQuestion: Codable, Hashable, Identifiable {
    struct Option: Codable, Hashable, Identifiable {
        let id: String
        let label: String
        var description: String? = nil
        var recommended: Bool? = nil
    }
    let id: String
    var header: String? = nil
    var prompt: String? = nil
    /// single | multi | boolean | text | number
    let kind: String
    var required: Bool? = nil
    var allowOther: Bool? = nil
    var isSecret: Bool? = nil
    var options: [Option]? = nil
    var defaultValue: JSONValue? = nil

    var choices: [Option] { options ?? [] }
    var isChoice: Bool { kind == "single" || kind == "multi" }
    var acceptsCustom: Bool { isChoice && allowOther != false }
}

/// 一道题在手机上的作答状态，提交格式与电脑端问题卡一致。
struct QuestionDraft: Equatable {
    var picked: [String] = []
    var custom = ""
    var flag: Bool?

    init() {}
    init(_ q: AgentQuestion) {
        switch q.kind {
        case "single", "multi":
            let preset = q.defaultValue?.array?.compactMap(\.string) ?? q.defaultValue?.string.map { [$0] } ?? []
            let valid = preset.filter { id in q.choices.contains { $0.id == id } }
            picked = valid.isEmpty ? q.choices.filter { $0.recommended == true }.map(\.id) : valid
            if q.kind == "single" { picked = Array(picked.prefix(1)) }
        case "boolean":
            flag = q.defaultValue?.bool ?? true
        default:
            custom = q.defaultValue?.string ?? ""
        }
    }

    private var text: String { custom.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func toggle(_ id: String, in q: AgentQuestion) {
        if q.kind == "multi" {
            if let i = picked.firstIndex(of: id) { picked.remove(at: i) } else { picked.append(id) }
        } else {
            picked = picked == [id] ? [] : [id]
        }
    }

    /// nil 表示还没有作答。
    func answer(_ q: AgentQuestion) -> JSONValue? {
        switch q.kind {
        case "multi":
            let all = q.choices.map(\.id).filter(picked.contains) + (text.isEmpty ? [] : [text])
            return all.isEmpty ? nil : .array(all.map { .string($0) })
        case "single":
            guard let id = picked.first else { return text.isEmpty ? nil : .string(text) }
            return .string(text.isEmpty ? id : "\(id) (\(text))")
        case "boolean":
            return flag.map { .bool($0) }
        case "number":
            guard let n = Double(text), n.isFinite else { return nil }
            return .number(n)
        default:
            return text.isEmpty ? nil : .string(text)
        }
    }

    func isReady(_ q: AgentQuestion) -> Bool {
        if answer(q) != nil { return true }
        // 填了内容却不是数字时不能悄悄丢掉。
        return q.required == false && (q.kind != "number" || text.isEmpty)
    }
}

struct CollabHostRef: Codable, Hashable, Sendable {
    let hostId: String
    let hostName: String
    var platform: String? = nil
    var headless: Bool? = nil

    var symbolName: String {
        let key = (platform ?? "").lowercased()
        if headless == true || key == "linux" { return "server.rack" }
        if key == "win32" || key == "windows" { return "pc" }
        if key == "darwin" || key == "macos" || key == "mac" { return "laptopcomputer" }
        return "desktopcomputer"
    }
}

struct CollabTargetRef: Codable, Hashable, Identifiable, Sendable {
    let sessionId: String
    let title: String
    var agentId: String? = nil
    var hostId: String? = nil
    var hostName: String? = nil

    var id: String { "\(hostId ?? "local"):\(sessionId)" }
}

struct CollabMeta: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let scope: String          // "device" | "agent"
    let action: String
    let direction: String      // "outbound" | "inbound" | "sync"
    let status: String         // "running" | "done" | "error"
    let sourceHost: CollabHostRef
    var targetHost: CollabHostRef? = nil
    var sourceAgentId: String? = nil
    var targetAgentId: String? = nil
    var targetModelId: String? = nil
    var targetSessionId: String? = nil
    var targetTitle: String? = nil
    var role: String? = nil
    var summary: String? = nil
    var targets: [CollabTargetRef]? = nil
    let startedAt: String
    var finishedAt: String? = nil
    var durationMs: Double? = nil
    var error: String? = nil
    var toolEntryId: String? = nil
    var native: Bool? = nil
    var dispatchAccepted: Bool? = nil
    var targetStatus: String? = nil
    var targetEffort: String? = nil

    var isDevice: Bool { scope == "device" }
    var isRunning: Bool { status == "running" }
    var isError: Bool { status == "error" }

    var isRichAction: Bool {
        switch action {
        case "start_session", "send_message", "get_session", "watch_sessions",
             "stop_session", "archive_session", "send_attachment", "schedule", "connect_provider":
            return true
        default:
            return false
        }
    }

    var isSessionAction: Bool {
        action == "start_session" || action == "send_message" || action == "get_session" || action == "stop_session"
    }

    var actionLabel: String {
        let hostLabel = targetHost?.hostName ?? "远端设备"
        if isError {
            return isDevice ? "与「\(hostLabel)」协作未完成" : "子智能体协作未完成"
        }
        switch action {
        case "start_session":
            if isDevice { return isRunning ? "正在向「\(hostLabel)」派发任务" : "已在「\(hostLabel)」执行任务" }
            return isRunning ? "正在委派子智能体执行" : "子智能体已完成协作"
        case "send_message":
            if isDevice { return isRunning ? "正在向「\(hostLabel)」发送协作消息" : "已与「\(hostLabel)」完成消息交互" }
            return isRunning ? "正在向子智能体发送指令" : "已与子智能体完成接力"
        case "get_session":
            if isDevice { return isRunning ? "正在接收「\(hostLabel)」执行结果" : "已接收「\(hostLabel)」执行结果" }
            return isRunning ? "正在等待子智能体回报" : "已收回子智能体结论"
        case "watch_sessions":
            return "已挂载子智能体完成后自动继续"
        case "stop_session":
            return isDevice ? "已停止「\(hostLabel)」上的会话" : "已停止子智能体会话"
        case "archive_session":
            return isDevice ? "已归档「\(hostLabel)」上的会话" : "已归档子智能体会话"
        case "send_attachment":
            return isRunning ? "正在向「\(hostLabel)」跨设备传输文件" : "已传输文件到「\(hostLabel)」"
        case "schedule":
            return isRunning ? "正在「\(hostLabel)」配置定时任务" : "已在「\(hostLabel)」同步定时任务"
        case "connect_provider":
            return isRunning ? "正在为「\(hostLabel)」配置模型供应商" : "已为「\(hostLabel)」配置模型供应商"
        case "list_targets":
            return isRunning ? "正在探测在线配对设备" : "已确认在线配对设备"
        case "list_agents":
            return isDevice ? (isRunning ? "正在查询「\(hostLabel)」可用智能体" : "已获取「\(hostLabel)」可用智能体") : "已查看可用智能体"
        case "list_workspace":
            return isDevice ? (isRunning ? "正在查看「\(hostLabel)」项目与工具" : "已读取「\(hostLabel)」项目与工具") : "已查看本地工作区"
        case "list_sessions":
            return isDevice ? (isRunning ? "正在获取「\(hostLabel)」会话列表" : "已获取「\(hostLabel)」会话列表") : "已查看会话列表"
        default:
            return isDevice ? "跨设备协作" : "子智能体协作"
        }
    }

    var formattedDuration: String? {
        guard let ms = durationMs, ms >= 500 else { return nil }
        if ms < 10_000 { return String(format: "%.1fs", ms / 1000) }
        let sec = Int((ms / 1000).rounded())
        if sec < 60 { return "\(sec)s" }
        return "\(sec / 60)分\(sec % 60)秒"
    }

    static func shortAgentName(_ agentId: String?) -> String {
        let key = (agentId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "codex": return "Codex"
        case "claude", "claude-code": return "Claude"
        case "antigravity": return "Antigravity"
        case "gemini": return "Gemini"
        case "kimi": return "Kimi"
        case "opencode": return "OpenCode"
        case "qwen": return "Qwen"
        default: return agentId?.isEmpty == false ? String(agentId!.prefix(18)) : "Agent"
        }
    }
}

struct RemoteOriginRef: Codable, Hashable, Sendable {
    let hostId: String
    let hostName: String
    var platform: String? = nil
    var headless: Bool? = nil
    var sessionId: String? = nil
    var sessionTitle: String? = nil
    var agentId: String? = nil
    var collabId: String? = nil

    var symbolName: String {
        CollabHostRef(hostId: hostId, hostName: hostName, platform: platform, headless: headless).symbolName
    }
}

struct ActiveCollabSummary: Codable, Hashable, Sendable {
    let id: String
    let scope: String
    let action: String
    let direction: String
    var targetHostId: String? = nil
    var targetHostName: String? = nil
    var targetPlatform: String? = nil
    var targetAgentId: String? = nil
    var targetSessionId: String? = nil
    var targetTitle: String? = nil
    var role: String? = nil
    let startedAt: String

    var liveLine: String {
        let who = scope == "agent" ? "子智能体" : (targetHostName?.isEmpty == false ? "「\(targetHostName!)」" : "其他设备")
        if action == "send_attachment" { return "正在向\(who)发送文件" }
        if action == "list_targets" { return "正在查看在线设备" }
        let label = role?.isEmpty == false ? role! : (targetTitle?.isEmpty == false ? targetTitle! : "")
        return "正在与\(who)协作" + (label.isEmpty ? "" : " · \(label)")
    }
}

struct SessionEntry: Codable, Hashable, Identifiable {
    let id: String
    struct Attachment: Codable, Hashable, Identifiable { let id, name: String }
    var attachments: [Attachment]? = nil
    var localOnly: Bool? = nil
    var onceOnly: Bool? = nil
    var streaming: Bool? = nil
    var auto: String? = nil
    let kind: EntryKind
    let at: String
    let text: String?
    let toolCallId: String?
    let title: String?
    let command: String?
    var status: String?
    let output: String?
    let durationMs: Double?
    let datasetIds: [String]?
    var collab: CollabMeta? = nil
    var message: String? = nil
    var questions: [AgentQuestion]? = nil
    var answers: [String: JSONValue]? = nil

    /// 已回答问题的展示文本。
    func answerText(_ q: AgentQuestion) -> String? {
        func label(_ v: String) -> String { q.choices.first { $0.id == v }?.label ?? v }
        switch answers?[q.id] {
        case .array(let list): return list.compactMap(\.string).map(label).joined(separator: "、")
        case .bool(let b): return b ? "是" : "否"
        case .some(let v): return v.string.map(label)
        case nil: return nil
        }
    }
}

struct AgentRetry: Codable, Hashable {
    let attempt: Int
    let status: Int?

    var label: String {
        let code = status.map { "（HTTP \($0)）" } ?? ""
        return "模型服务暂时不可用\(code)，第 \(attempt) 次重试中。可停止后切换模型。"
    }
}

struct SessionArtifact: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let kind: String
    let relPath: String
    let projectId: String?
    let createdAt: Double?
    let updatedAt: Double?
}

struct SessionWatch: Codable, Hashable, Sendable {
    struct WatchedSession: Codable, Hashable, Identifiable, Sendable {
        let id: String
        let title: String
    }
    let at: String?
    let prompt: String?
    let sessions: [WatchedSession]
}

struct SessionDetail: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var agentId: String
    var modelId: String
    var effort: String?
    var permissionMode: PermissionMode?
    var projectId: String?
    var projectName: String?
    let createdAt: String
    var updatedAt: String
    var entries: [SessionEntry]
    var retry: AgentRetry?
    var queuedPrompts: [QueuedPrompt]?
    var mcpServerIds: [String]?
    var usage: JSONValue? = nil
    var plan: JSONValue? = nil
    var origin: String? = nil
    var scheduleId: String? = nil
    var scheduleName: String? = nil
    var scheduleRunId: String? = nil
    var artifacts: [SessionArtifact]? = nil
    var parentSessionId: String? = nil
    var delegateRole: String? = nil
    var watch: SessionWatch? = nil
    var pinned: Bool? = nil
    var archived: Bool? = nil
    var collabs: [CollabMeta]? = nil
    var remoteOrigin: RemoteOriginRef? = nil
    var worktreePath: String? = nil
    var worktreeBranch: String? = nil
    var worktreeRemoved: Bool? = nil

    var activeCollab: ActiveCollabSummary? {
        guard let list = collabs else { return nil }
        for item in list.reversed() where item.isRunning {
            return ActiveCollabSummary(
                id: item.id,
                scope: item.scope,
                action: item.action,
                direction: item.direction,
                targetHostId: item.targetHost?.hostId,
                targetHostName: item.targetHost?.hostName,
                targetPlatform: item.targetHost?.platform,
                targetAgentId: item.targetAgentId,
                targetSessionId: item.targetSessionId,
                targetTitle: item.targetTitle,
                role: item.role,
                startedAt: item.startedAt
            )
        }
        return nil
    }

    struct PlanStep: Identifiable, Hashable {
        let index: Int
        let content: String
        let status: String
        var id: String { "\(index)-\(content)" }
    }

    var planSteps: [PlanStep] {
        guard let entries = plan?["entries"]?.array else { return [] }
        return entries.enumerated().compactMap { idx, item in
            guard let content = item["content"]?.string, !content.isEmpty else { return nil }
            return PlanStep(index: idx, content: content, status: item["status"]?.string ?? "pending")
        }
    }

    /// 上下文占用比例 0…1；智能体没有上报时为 nil。
    var contextFraction: Double? {
        guard let used = usage?["contextUsed"]?.double, let size = usage?["contextSize"]?.double, size > 0, used >= 0 else { return nil }
        return min(1, used / size)
    }
    var planProgress: (done: Int, total: Int, current: String?)? {
        guard let steps = plan?["entries"]?.array, !steps.isEmpty else { return nil }
        return (steps.filter { $0["status"]?.string == "completed" }.count, steps.count,
                steps.first { $0["status"]?.string == "in_progress" }?["content"]?.string)
    }
    var pendingQuestions: [SessionEntry] {
        entries.filter { $0.kind == .question && $0.status == "pending" && $0.questions?.isEmpty == false }
    }

    var pendingPermissions: [SessionEntry] {
        entries.filter { $0.kind == .permission && $0.status == "pending" && $0.localOnly != true }
    }
}

struct SessionResponse: Codable {
    let session: SessionDetail?
    let running: Bool?
}

/// 跨电脑（含跨机穿透节点）汇总的「待你处理」项（收件箱与底部浮条共用）。
struct NeedsYouItem: Identifiable, Hashable {
    var id: String { "\(hostId):\(permission.id)" }
    let hostId: String
    let viaHostId: String?
    let viaHostName: String?
    let hostName: String
    let hostPlatform: String
    let sessionId: String
    let sessionTitle: String
    let agentId: String
    let permission: PendingPermission
    /// 大于 0 时这是「等你回答」，要进对话里处理，不能批准或拒绝。
    let questionCount: Int

    init(
        hostId: String,
        viaHostId: String? = nil,
        viaHostName: String? = nil,
        hostName: String,
        hostPlatform: String,
        sessionId: String,
        sessionTitle: String,
        agentId: String,
        permission: PendingPermission,
        questionCount: Int = 0
    ) {
        self.hostId = hostId
        self.viaHostId = viaHostId
        self.viaHostName = viaHostName
        self.hostName = hostName
        self.hostPlatform = hostPlatform
        self.sessionId = sessionId
        self.sessionTitle = sessionTitle
        self.agentId = agentId
        self.permission = permission
        self.questionCount = questionCount
    }

    var isQuestion: Bool { questionCount > 0 }
    /// 锁屏和灵动岛只对能完整显示、且不属于高风险的命令提供「允许」。
    var fitsQuickApproval: Bool {
        let cmd = permission.command.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isQuestion && !isDestructive && !cmd.isEmpty && cmd.count <= 80 && !cmd.contains("\n")
    }

    static func all(in s: SessionDigest, hostId: String, viaHostId: String?, viaHostName: String?,
                    hostName: String, hostPlatform: String) -> [NeedsYouItem] {
        func item(_ p: PendingPermission, _ questions: Int = 0) -> NeedsYouItem {
            NeedsYouItem(hostId: hostId, viaHostId: viaHostId, viaHostName: viaHostName, hostName: hostName,
                         hostPlatform: hostPlatform, sessionId: s.id, sessionTitle: s.title.isEmpty ? "未命名对话" : s.title,
                         agentId: s.agentId, permission: p, questionCount: questions)
        }
        guard s.openQuestions > 0 else { return s.pending.map { item($0) } }
        let ask = PendingPermission(id: "question:\(s.id)", command: "", at: s.updatedAt, destructive: nil)
        return s.pending.map { item($0) } + [item(ask, s.openQuestions)]
    }

    var isDestructive: Bool { permission.destructive == true }
    var commandHeadline: String {
        if isQuestion { return questionCount == 1 ? "有一个问题等你回答" : "有 \(questionCount) 个问题等你回答" }
        let cmd = permission.command.trimmingCharacters(in: .whitespacesAndNewlines)
        return cmd.isEmpty ? permission.approvalTitle : cmd
    }
}

struct AnsweredItem: Identifiable, Hashable {
    let id: String
    let hostId: String
    let viaHostId: String?
    let hostName: String
    let sessionId: String
    let sessionTitle: String
    let agentId: String
    let command: String
    let decision: String // allow_once | allow_always | reject
    let answeredAt: Date

    var outcomeLabel: String {
        switch decision {
        case "allow_once": return "已允许一次"
        case "allow_always": return "本对话始终允许"
        default: return "已拒绝"
        }
    }

    var approved: Bool { decision != "reject" }
}

// MARK: - Multi-Control Mesh Peers

struct MeshPeerSystemInfo: Codable, Hashable {
    let cpuCount: Double?
    let cpuLoad1m: Double?
    let memoryTotalMb: Double?
    let memoryFreeMb: Double?
    let memoryUsedPct: Double?
    let uptimeSec: Double?
}

struct MeshPeerAgentSummary: Codable, Hashable {
    let id: String
    let name: String?
    let installed: Bool?
}

struct MeshPeerInfo: Codable, Hashable, Identifiable {
    var id: String { hostId }
    let hostId: String
    let name: String
    let platform: String?
    let arch: String?
    let version: String?
    let headless: Bool?
    let online: Bool
    let revoked: Bool?
    let viaReverseTunnel: Bool?
    let transport: String?
    let latencyMs: Double?
    let grant: String?
    let system: MeshPeerSystemInfo?
    let agents: [MeshPeerAgentSummary]?
    let sessionCount: Double?
    let activeSessionCount: Double?
    let routineCount: Double?
    /// 这台手机可以自己直接连上它时，对方的公钥和地址。
    var direct: DirectRoute? = nil
    var deviceId: String? = nil

    struct DirectRoute: Codable, Hashable {
        let hostStatic: String
        let addresses: [String]?
        let relays: [String]?
    }

    var safePlatform: String { platform ?? "unknown" }
    var isLinuxNode: Bool { safePlatform.lowercased() == "linux" }
}

struct MobilePeersListResponse: Codable {
    let peers: [MeshPeerInfo]
    let allowPeerMesh: Bool?
}

/// 统一可控目标：既可以是手机直连的电脑/Linux，也可以是经由 Hub 1 跳跨机穿透的同网电脑。
struct ControlTarget: Identifiable, Hashable {
    var id: String { viaHostId.map { "\($0)->\(hostId)" } ?? hostId }
    let hostId: String
    let viaHostId: String?
    let viaHostName: String?
    let name: String
    let platform: String
    let headless: Bool
    let online: Bool
    let usable: Bool
    let transportLabel: String
    var latencyMs: Int?
    let grant: String?
    let sessionCount: Int
    let runningCount: Int
    let pendingCount: Int

    /// 电脑授予这台手机的权限，经转发时取沿途最低的一级。
    var ceiling: PermissionMode { grant.flatMap(PermissionMode.init(rawValue:)) ?? .readonly }
    var canConfirmWrites: Bool { ceiling != .readonly }
    var hasFullAccess: Bool { ceiling == .full }
    var allowedPermissions: [PermissionMode] { PermissionMode.allCases.filter { $0.rank <= ceiling.rank } }
    func mobilePermission(_ mode: PermissionMode?) -> PermissionMode { (mode ?? .readonly).capped(at: ceiling) }
    var isProxied: Bool { viaHostId != nil }

    // One entry per destination. Prefer a live route, then the direct connection.
    static func preferredRoutes(_ routes: [ControlTarget]) -> [ControlTarget] {
        var indices: [String: Int] = [:]
        var result: [ControlTarget] = []
        for target in routes {
            if let index = indices[target.hostId] {
                let old = result[index]
                if target.usable != old.usable ? target.usable : (old.isProxied && !target.isProxied) {
                    result[index] = target
                }
            } else {
                indices[target.hostId] = result.count
                result.append(target)
            }
        }
        return result
    }
    var isLinuxNode: Bool { platform.lowercased() == "linux" }
    /// 助理只住在云服务器上，不在个人电脑上运行。
    var hostsAssistants: Bool { headless || isLinuxNode }
    var routeCaption: String {
        if let via = viaHostName {
            return online ? "经 \(via) 转发" : "经 \(via) · 离线"
        }
        return transportLabel
    }
}

// MARK: - Remote Files & Reports Preview

struct RemoteFileMeta: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    var projectName: String?
    let relPath: String
    let ext: String
    let kind: String
    let mime: String
    let size: Double
    let updatedAt: String

    /// 导出目录之外的文件只有「完全访问」的手机能读：项目内按项目路径，其余按对话提到的路径。
    static func target(for path: String, projectId: String?, sessionId: String? = nil, fullAccess: Bool = false) -> String {
        let clean = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        guard let projectId, clean.hasPrefix("exports/") else {
            guard fullAccess, !clean.hasPrefix("exports/"), !clean.hasPrefix("project-exports/"), projectId == nil || !clean.hasPrefix("workspace/") else { return path }
            let absolute = clean.hasPrefix("/") || clean.hasPrefix("~/") || clean.dropFirst().hasPrefix(":")
            if let projectId, !absolute { return "project-files/\(projectId)/\(clean)" }
            return sessionId.map { "session-files/\($0)/\(clean)" } ?? path
        }
        return "project-exports/\(projectId)/\(clean.dropFirst("exports/".count))"
    }

    static func isAgentFile(_ target: String) -> Bool { target.hasPrefix("project-files/") || target.hasPrefix("session-files/") }

    var sizeText: String {
        if size >= 1_048_576 { return String(format: "%.1f MB", size / 1_048_576) }
        if size >= 1024 { return String(format: "%.1f KB", size / 1024) }
        return "\(Int(size)) B"
    }

    var kindLabel: String {
        switch kind {
        case "markdown": return "报告"
        case "html": return "网页报告"
        case "pdf": return "PDF"
        case "pptx": return "演示文稿"
        case "docx": return "Word"
        case "xlsx": return "Excel"
        case "csv": return "表格"
        case "svg": return "矢量图"
        case "image": return "图片"
        case "json": return "JSON"
        default: return "文档"
        }
    }

    var iconName: String {
        switch kind {
        case "markdown": return "doc.richtext"
        case "html": return "globe"
        case "pdf": return "doc.text.fill"
        case "pptx": return "rectangle.on.rectangle.angled"
        case "docx": return "doc.append"
        case "xlsx", "csv": return "tablecells"
        case "svg", "image": return "photo"
        case "json": return "curlybraces"
        default: return "doc.plaintext"
        }
    }
}

struct RemoteFilesResponse: Codable {
    let files: [RemoteFileMeta]
}

struct XlsxSheetData: Codable, Hashable, Identifiable {
    var id: String { name }
    let name: String
    let rows: [[String]]
    let totalRows: Int?
    let truncated: Bool?
}

struct PresentationSlide: Codable, Identifiable {
    var id: Int { index }
    let index: Int
    let title: String
    let bullets: [String]
    let notes: String?
}

struct RemoteFilePayload: Codable {
    let slides: [PresentationSlide]?
    let totalSlides: Int?
    let file: RemoteFileMeta
    let encoding: String // utf8 | base64 | xlsx | pptx
    let text: String?
    let base64: String?
    let sheets: [XlsxSheetData]?
    let truncated: Bool?
}

struct AggregatedFileItem: Identifiable, Hashable {
    var id: String { "\(hostId):\(viaHostId ?? "direct"):\(file.relPath)" }
    let hostId: String
    let viaHostId: String?
    let viaHostName: String?
    let hostName: String
    let hostPlatform: String
    let file: RemoteFileMeta
}

// MARK: - hsocial Bots (Digital Employees)

struct BotRateLimits: Codable, Hashable {
    let maxActionsPerHour: Int
    let maxActionsPerDay: Int
    let cooldownSec: Int
}

struct BotCircuitBreaker: Codable, Hashable {
    let tripped: Bool
    let reason: String?
    let trippedAt: String?
}

struct BotMemoryItem: Codable, Hashable, Identifiable {
    let id: String
    let text: String
    let category: String
    let createdAt: String

    var categoryLabel: String {
        switch category {
        case "style": return "人设风格"
        case "lead": return "客户线索"
        case "rule": return "运营规则"
        default: return "业务事实"
        }
    }
}

struct BotNotice: Codable, Hashable, Identifiable {
    let id: String
    let kind: String // job_done | error | action | routine
    let title: String
    let summary: String
    let sessionId: String?
    let targetHostId: String?
    let datasetId: String?
    let artifacts: [String]?
    let createdAt: String
}

enum BotTextSanitizer {
    private static let actionTagRegex = try? NSRegularExpression(
        pattern: #"<<<BOT_(?:MEMORY|DRAFT|HANDOFF):[\s\S]*?>>>"#,
        options: []
    )

    static func stripActionTags(_ text: String) -> String {
        guard !text.isEmpty, let regex = actionTagRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let stripped = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        return stripped
            .replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stripContextHeader(_ text: String) -> String {
        guard text.hasPrefix("[个人 Agent 身份]") || text.hasPrefix("[数字员工身份]") else { return text }
        if let r = text.range(of: "=== 用户消息 ===\n", options: .backwards) {
            return String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let r = text.range(of: "=== 本次指令 ===\n", options: .backwards) {
            return String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}

struct BotWorkLedgerItem: Codable, Hashable, Identifiable {
    let id: String
    let kind: String // chat | routine | handoff
    let status: String // queued | running | waiting_approval | done | failed
    let prompt: String
    let summary: String
    let targetHostId: String
    let targetHostName: String
    let sessionId: String?
    let fromBotHandle: String?
    let permissionMode: String?
    let artifacts: [String]?
    let datasetId: String?
    let createdAt: String
    let updatedAt: String
    let finishedAt: String?
    let error: String?

    var statusLabel: String {
        switch status {
        case "queued": return "离线排队"
        case "running": return "执行中"
        case "waiting_approval": return "待审批"
        case "done": return "已完成"
        case "failed": return "执行失败"
        default: return status
        }
    }
}

struct BotStats: Codable, Hashable {
    let totalRuns: Int
    let todayRuns: Int
    let hourRuns: Int
    let hourWindowStart: Double?
    let dayKey: String?
    let lastRunAt: String?
}

struct BotNeed: Codable, Hashable, Identifiable {
    let kind: String
    let title: String?

    var id: String { "\(kind):\(title ?? "")" }
}

struct BotRoutine: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let scheduleText: String
    let enabled: Bool
}

struct BotSummary: Codable, Hashable, Identifiable {
    let id: String
    let handle: String
    let name: String
    let avatar: String
    let accent: String
    let templateId: String?
    let description: String
    let roleMarkdown: String
    let enabled: Bool
    let agentId: String
    let modelId: String
    let effort: String?
    let targetHostId: String
    let permissionCeiling: String
    let requireApprovalForWrites: Bool
    let allowedPlatforms: [String]
    let accountBindings: [String: String]?
    let rateLimits: BotRateLimits
    let circuitBreaker: BotCircuitBreaker
    let memory: [BotMemoryItem]
    let workLedger: [BotWorkLedgerItem]
    let stats: BotStats
    let mainSessionId: String?
    let mainSessionHostId: String?
    let mainRunning: Bool?
    let lastNotice: BotNotice?
    let queuedCount: Int?
    let runningCount: Int?
    let pendingDraftsCount: Int?
    let needs: [BotNeed]?
    let routines: [BotRoutine]?
    /// 底座由服务器自动挑选。旧版服务器不带这个字段，按自动处理。
    var agentAuto: Bool? = nil
    let createdAt: String
    let updatedAt: String

    var baseIsAuto: Bool { agentAuto != false }

    var iconName: String {
        switch avatar {
        case "sparkles": return "sparkles"
        case "flame": return "flame.fill"
        case "pen": return "pencil.and.outline"
        case "magnet": return "person.2.wave.2.fill"
        default: return "cpu.fill"
        }
    }

    var accentColorHex: UInt32 {
        let hex = accent.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        return UInt32(hex, radix: 16) ?? 0x2563EB
    }
}

struct BotTemplate: Codable, Hashable, Identifiable {
    let id: String
    let handle: String
    let name: String
    let avatar: String
    let accent: String
    let description: String
    let permissionCeiling: String
    let requireApprovalForWrites: Bool
    let targetHostId: String
    let allowedPlatforms: [String]
    let rateLimits: BotRateLimits
    let roleMarkdown: String

    var iconName: String {
        switch avatar {
        case "sparkles": return "sparkles"
        case "flame": return "flame.fill"
        case "pen": return "pencil.and.outline"
        case "magnet": return "person.2.wave.2.fill"
        default: return "cpu.fill"
        }
    }

    var accentColorHex: UInt32 {
        let hex = accent.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        return UInt32(hex, radix: 16) ?? 0x2563EB
    }
}

struct BotDraftEmail: Codable, Hashable {
    let to: [String]?
    let cc: [String]?
    let subject: String?
}

struct BotDraftApproval: Codable, Hashable, Identifiable {
    let id: String
    let botId: String
    let botHandle: String
    let botName: String
    let title: String
    let platform: String
    let actionType: String
    let content: String
    let targetUrl: String?
    let sessionId: String?
    let email: BotDraftEmail?
    let status: String // pending | approved | rejected
    let createdAt: String
    let resolvedAt: String?
    let resolutionNote: String?

    var isEmail: Bool { actionType == "email" }

    var actionLabel: String {
        switch actionType {
        case "email": return "发送邮件"
        case "publish": return "公开发布"
        case "comment": return "发表评论"
        case "reply_dm": return "私信回复"
        case "outreach": return "客户触达"
        default: return "报告交付"
        }
    }
}

struct BotsSnapshot: Codable {
    let bots: [BotSummary]
    let drafts: [BotDraftApproval]
    let templates: [BotTemplate]?
    let pendingDraftCount: Int?
    /// 各底座在服务器上有没有账号：false 为没有，null 为读不到。
    var signIns: [String: Bool?]? = nil

    func signedOut(_ agentId: String) -> Bool { signIns?[agentId] == .some(.some(false)) }

    /// 当前底座在服务器上确定没有账号，助理还不能干活。
    func baseNeedsAccount(_ bot: BotSummary, agents: [AgentInfo]) -> Bool {
        let installed = agents.filter(\.installed)
        guard !installed.isEmpty else { return false }
        return bot.baseIsAuto ? installed.allSatisfy { signedOut($0.id) } : signedOut(bot.agentId)
    }
}

struct BotDispatchResponse: Codable {
    let ok: Bool
    let mode: String?
    let queued: Bool?
    let botId: String?
    let botHandle: String?
    let ledger: BotWorkLedgerItem?
    let targetHostId: String?
    let targetHostName: String?
    let sessionId: String?
}

struct BotMainSessionResponse: Codable {
    let sessionId: String
    let created: Bool?
    let bot: BotSummary?
}

struct BotSaveResponse: Codable {
    let bot: BotSummary?
}

struct HostedBotItem: Identifiable, Hashable {
    var id: String { "\(hostId):\(viaHostId ?? "direct"):\(bot.id)" }
    let hostId: String
    let viaHostId: String?
    let viaHostName: String?
    let hostName: String
    let hostPlatform: String
    let bot: BotSummary
}

/// 纯函数式主助理选择：上次打开 → 在线服务器上的第一个 → 第一个。
enum MainAssistantSelector {
    static func pick(
        bots: [HostedBotItem],
        lastOpenedKey: String?,
        isOnlineHeadless: (HostedBotItem) -> Bool
    ) -> HostedBotItem? {
        guard !bots.isEmpty else { return nil }
        if let saved = lastOpenedKey, !saved.isEmpty {
            if let exact = bots.first(where: { "\($0.hostId):\($0.bot.id)" == saved }) { return exact }
            if let byId = bots.first(where: { $0.bot.id == saved }) { return byId }
        }
        if let headlessOnline = bots.first(where: isOnlineHeadless) {
            return headlessOnline
        }
        return bots.first
    }
}

struct HostedDraftItem: Identifiable, Hashable {
    var id: String { "\(hostId):\(viaHostId ?? "direct"):\(draft.id)" }
    let hostId: String
    let viaHostId: String?
    let viaHostName: String?
    let hostName: String
    let hostPlatform: String
    let draft: BotDraftApproval
}

// MARK: - Welcome

struct InboxSummary: Codable, Equatable {
    let total, incoming: Int
    var latestId: String? = nil
    var latestCreatedAt: String? = nil
}

struct WelcomePayload: Codable {
    var inbox: InboxSummary? = nil
    /// 这台电脑能显示手机的屏幕。
    var screenShare: Bool? = nil
    struct HostInfo: Codable {
        let name: String
        let platform: String
        let version: String
        let hostId: String
        let headless: Bool?
    }
    struct DeviceInfo: Codable {
        let grant: String?
        let deviceId: String
        let name: String
        let remoteControl: Bool?
    }
    struct TransferProtocol: Codable {
        let version, chunkBytes, maxBytes: Int
        let hash: String
    }
    let transfers: TransferProtocol?
    let protocolVersion: Int?
    let host: HostInfo
    let device: DeviceInfo?
    let addresses: [String]?
    let relays: [String]?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case host, device, addresses, relays, transfers, screenShare, inbox
    }
}

// MARK: - Dashboard

struct DashboardStats: Codable, Hashable {
    let datasetCount: Double?
    let totalCollectedItems: Double?
    let uniqueStructuredItems: Double?
    let hotPlatformCount: Double?
    let totalHotKeywords: Double?
    let operationCount: Double?
}

struct HotKeyword: Codable, Hashable, Identifiable {
    var id: String { "\(rank ?? 0)-\(word)" }
    let rank: Double?
    let word: String
    let hot: JSONValue?
    let tag: JSONValue?
    let url: String?

    var tagText: String? {
        guard let s = tag?.string, !s.isEmpty else { return nil }
        return s
    }
}

struct HotSnapshot: Codable, Hashable {
    let platformId: String
    let updatedAt: String
    let keywords: [HotKeyword]
}

struct DatasetTopItem: Codable, Hashable, Identifiable {
    let rank: Double?
    let id: String
    let platformId: String
    let title: String
    let authorName: String?
    let primaryMetric: String?
    let likes: Double?
    let comments: Double?
    let collects: Double?
    let score: Double?
    let scoreReason: String?
    let url: String?
}

struct DatasetSummary: Codable, Hashable {
    let recordKind: String?
    let totalCount: Double?
    let maxScore: Double?
    let topItems: [DatasetTopItem]?
}

struct DatasetBrief: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let queryHint: String?
    let platformId: String
    let resource: String?
    let action: String?
    let cliCommand: String?
    let source: String?
    let createdAt: String
    let count: Double?
    let itemCount: Double?
    let summary: DatasetSummary?
    let reportMarkdown: String?
}

struct OperationRecord: Codable, Hashable, Identifiable {
    let id: String
    let at: String
    let cliCommand: String
    let platformId: String
    let ok: Bool
    let count: Double?
    let durationMs: Double?
    let source: String?
    let summary: String?
}

struct MobileDashboard: Codable {
    let stats: DashboardStats?
    let hotSnapshots: [String: HotSnapshot]
    let datasets: [DatasetBrief]
    let operations: [OperationRecord]
}

struct DatasetDetail: Codable {
    let id: String
    let title: String
    let platformId: String
    let createdAt: String
    let cliCommand: String?
    let count: Double?
    let summary: DatasetSummary?
    let reportMarkdown: String?
    let items: [JSONValue]?
}

struct DatasetResponse: Codable {
    let dataset: DatasetDetail?
}

// MARK: - Routines

struct Routine: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    var enabled: Bool
    let keywords: [String]
    let platforms: [String]
    let scheduleType: String
    let intervalMinutes: Double?
    let dailyTime: String?
    let agentId: String?
    let lastRunAt: String?
    let nextRunAt: String?
    let lastStatus: String?
    let lastError: String?

    var scheduleText: String {
        scheduleType == "daily" ? "每天 \(dailyTime ?? "--:--")" : "每 \(Int(intervalMinutes ?? 0)) 分钟"
    }
}

struct RoutineRun: Codable, Hashable, Identifiable {
    let id: String
    let routineId: String
    let routineName: String
    let trigger: String
    let status: String
    let startedAt: String
    let finishedAt: String?
    let durationMs: Double?
    let rawCollectedCount: Double?
    let rankedCount: Double?
    let datasetId: String?
    let reportMarkdown: String?
    let topItems: [DatasetTopItem]?
    let errors: [String]?
}

struct RoutinesSnapshot: Codable {
    let routines: [Routine]
    let runs: [RoutineRun]
    let runningIds: [String]
}

// MARK: - Unified Per-Device Scheduler (SchedulerService)

struct ScheduleActiveWindow: Codable, Hashable {
    let start: String
    let end: String
    let days: [Int]?
}

struct ScheduleTrigger: Codable, Hashable {
    let kind: String // cron | interval | once
    var expr: String? = nil
    var everyMinutes: Int? = nil
    var runAt: String? = nil
    var timezone: String? = nil
    var activeWindow: ScheduleActiveWindow? = nil
}

struct ScheduleEscalate: Codable, Hashable {
    var onNonZeroExit: Bool? = nil
    var matchRegex: String? = nil
    var agentPrompt: String? = nil
    var agentId: String? = nil
    var modelId: String? = nil
    var effort: String? = nil
    var permissionMode: String? = nil
}

struct ScheduleExecutor: Codable, Hashable {
    let kind: String // agent_session | bot_task | shell_command
    var prompt: String? = nil
    var projectId: String? = nil
    var agentId: String? = nil
    var agentAuto: Bool? = nil
    var modelId: String? = nil
    var effort: String? = nil
    var mcpServerIds: [String]? = nil
    var sessionPolicy: String? = nil
    var dedicatedSessionId: String? = nil
    var botId: String? = nil
    var delivery: String? = nil
    var command: String? = nil
    var escalate: ScheduleEscalate? = nil
}

struct SchedulePolicy: Codable, Hashable {
    var misfire: String? = nil
    var catchUpWindowSec: Int? = nil
    var overlap: String? = nil
    var timeoutSec: Int? = nil
    var maxRetries: Int? = nil
    var retryBackoffSec: Int? = nil
    var circuitBreakerAfter: Int? = nil
    var notifyOn: String? = nil
}

struct ScheduleState: Codable, Hashable {
    var nextRunAt: String? = nil
    var lastRunAt: String? = nil
    var lastStatus: String? = nil
    var lastSummary: String? = nil
    var lastError: String? = nil
    var lastSessionId: String? = nil
    var lastDurationMs: Int? = nil
    var activeRunId: String? = nil
    var activeSessionId: String? = nil
    var queuedTrigger: Bool? = nil
    var consecutiveFailures: Int? = nil
    var circuitTripped: Bool? = nil
    var circuitReason: String? = nil
    var totalRuns: Int? = nil
    var succeededRuns: Int? = nil
    var failedRuns: Int? = nil
}

struct ScheduleJob: Codable, Hashable, Identifiable {
    let id: String
    var name: String
    var description: String? = nil
    var enabled: Bool
    var tags: [String]? = nil
    var origin: String? = nil // user | bot_tag | mcp | migrated
    var trigger: ScheduleTrigger
    var executor: ScheduleExecutor
    var permissionMode: String? = nil
    var policy: SchedulePolicy? = nil
    var state: ScheduleState? = nil
    var scheduleText: String? = nil
    var scheduleTextEn: String? = nil
    var running: Bool? = nil
    var createdAt: String? = nil
    var updatedAt: String? = nil

    var isRunning: Bool { running == true || state?.lastStatus == "running" }
    var isWaitingApproval: Bool { state?.lastStatus == "waiting_approval" }
    var isCircuitTripped: Bool { state?.circuitTripped == true }
    var needsAttention: Bool { isCircuitTripped || isWaitingApproval || state?.lastStatus == "failed" }
    var isAiCreated: Bool { origin == "mcp" || origin == "bot_tag" }
    var isZeroTokenShell: Bool { executor.kind == "shell_command" }

    /// 统一权限门槛：普通任务需 target.ceiling >= job.permissionMode；Shell 与 full 任务必须 full。
    func canMutate(on target: ControlTarget) -> Bool {
        guard target.usable, target.canConfirmWrites else { return false }
        if isZeroTokenShell { return target.hasFullAccess }
        let required = permissionMode.flatMap(PermissionMode.init(rawValue:)) ?? .confirmWrites
        return target.ceiling.rank >= required.rank
    }

    var executorBadge: String {
        switch executor.kind {
        case "shell_command":
            return executor.escalate?.agentPrompt?.isEmpty == false ? "零 Token · 异常唤醒 AI" : "零 Token 脚本"
        case "bot_task":
            return "云端助理"
        default:
            return executor.agentId.map { $0.isEmpty ? "自动选智能体" : $0 } ?? "智能体"
        }
    }
}

struct ScheduleSettings: Codable, Hashable {
    var maxConcurrent: Int
    var pausedAll: Bool
}

struct ScheduleCounts: Codable, Hashable {
    var total: Int
    var enabled: Int
    var running: Int
    var attention: Int
}

struct ScheduleLastChange: Codable, Hashable {
    let action: String // created | updated | toggled | deleted
    let job: ScheduleJob?
    let jobId: String?
    var sourceSessionId: String? = nil
}

struct SchedulesSnapshot: Codable, Hashable {
    var revision: Int? = nil
    var hostName: String? = nil
    var headless: Bool? = nil
    var timezone: String? = nil
    var settings: ScheduleSettings
    var counts: ScheduleCounts
    var jobs: [ScheduleJob]
    var lastChange: ScheduleLastChange? = nil
}

struct ScheduleJobReply: Codable {
    let job: ScheduleJob
}

struct ScheduleTriggerReply: Codable, Hashable {
    var launched: Bool? = nil
    var skipped: Bool? = nil
    var queued: Bool? = nil
    var reason: String? = nil
    var error: String? = nil
    var runId: String? = nil
    var sessionId: String? = nil
}

struct ScheduleCancelReply: Codable, Hashable {
    var ok: Bool? = nil
    var cancelled: Bool? = nil
}

struct AiScheduleReceipt: Equatable, Identifiable {
    let hostId: String
    let sessionId: String
    var jobId: String
    var name: String
    var scheduleText: String
    var enabled: Bool
    var permissionMode: String?
    var isZeroTokenShell: Bool
    let createdAt: Date
    var id: String { "\(hostId):\(sessionId):\(jobId)" }

    func canMutate(on target: ControlTarget) -> Bool {
        guard target.usable, target.canConfirmWrites else { return false }
        if isZeroTokenShell { return target.hasFullAccess }
        let required = permissionMode.flatMap(PermissionMode.init(rawValue:)) ?? .confirmWrites
        return target.ceiling.rank >= required.rank
    }
}

struct ScheduleRunRecord: Codable, Hashable, Identifiable {
    let id: String
    let jobId: String
    let status: String
    let source: String?
    let attempt: Int?
    let scheduledFor: String?
    let startedAt: String?
    let finishedAt: String?
    let durationMs: Int?
    let sessionId: String?
    var projectId: String? = nil
    let escalated: Bool?
    let exitCode: Int?
    let tokens: Int?
    let artifacts: [String]?
    let summary: String?
    let error: String?

    var statusLabel: String {
        switch status {
        case "succeeded": return "成功"
        case "failed": return "失败"
        case "timed_out": return "超时"
        case "skipped": return "已跳过"
        case "cancelled": return "已取消"
        case "running": return "运行中"
        case "waiting_approval": return "待审批"
        default: return status
        }
    }
}

struct ScheduleRunsResponse: Codable {
    let jobId: String
    let total: Int?
    let runs: [ScheduleRunRecord]
}

struct SchedulePreviewRun: Codable, Hashable, Identifiable {
    let iso: String
    let localText: String
    let ts: Double
    var id: String { iso }
    var local: String { localText }

    enum CodingKeys: String, CodingKey {
        case iso, localText, local, ts
    }

    init(iso: String, localText: String, ts: Double) {
        self.iso = iso
        self.localText = localText
        self.ts = ts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        iso = try c.decode(String.self, forKey: .iso)
        ts = try c.decode(Double.self, forKey: .ts)
        localText = try c.decodeIfPresent(String.self, forKey: .localText)
            ?? c.decodeIfPresent(String.self, forKey: .local)
            ?? iso
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(iso, forKey: .iso)
        try c.encode(localText, forKey: .localText)
        try c.encode(ts, forKey: .ts)
    }
}

struct SchedulePreviewResponse: Codable {
    let trigger: ScheduleTrigger?
    let scheduleText: String?
    let runs: [SchedulePreviewRun]
}

/// 纯函数式定时频率构造/反解析器，便于移动端可视化编辑与单测覆盖。
enum ScheduleVisualFrequency: String, CaseIterable, Identifiable {
    case daily = "每天"
    case weekly = "每周"
    case monthly = "每月"
    case interval = "间隔"
    case once = "单次"
    case cron = "Cron"
    var id: String { rawValue }
}

struct ScheduleVisualDraft: Equatable {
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

    var frequency: ScheduleVisualFrequency = .weekly
    var hour: Int = 9
    var minute: Int = 0
    var weekdays: Set<Int> = [1, 2, 3, 4, 5] // weekly mode: 0 = Sun, 1..6 = Mon..Sat
    var intervalWeekdays: Set<Int> = Set(0...6) // interval activeWindow defaults to every day
    var monthDay: Int = 1
    var everyMinutes: Int = 30
    var useActiveWindow: Bool = true
    var windowStartHour: Int = 8
    var windowStartMinute: Int = 0
    var windowEndHour: Int = 22
    var windowEndMinute: Int = 0
    var onceDate: Date = Date().addingTimeInterval(3600)
    var cronExpr: String = "0 9 * * 1-5"
    var timezone: String = TimeZone.current.identifier
    var parseFailed: Bool = false

    var windowStartMinutes: Int { max(0, min(23, windowStartHour)) * 60 + max(0, min(59, windowStartMinute)) }
    var windowEndMinutes: Int { max(0, min(23, windowEndHour)) * 60 + max(0, min(59, windowEndMinute)) }
    var isActiveWindowValid: Bool { !useActiveWindow || windowEndMinutes > windowStartMinutes }

    func toTriggerJSON() -> [String: JSONValue] {
        let tz = timezone.isEmpty ? TimeZone.current.identifier : timezone
        let h = max(0, min(23, hour))
        let m = max(0, min(59, minute))
        switch frequency {
        case .daily:
            return ["kind": .string("cron"), "expr": .string("\(m) \(h) * * *"), "timezone": .string(tz)]
        case .weekly:
            let sorted = weekdays.filter { (0...6).contains($0) }.sorted()
            let dow = sorted.isEmpty ? "*" : sorted.map(String.init).joined(separator: ",")
            return ["kind": .string("cron"), "expr": .string("\(m) \(h) * * \(dow)"), "timezone": .string(tz)]
        case .monthly:
            let d = max(1, min(31, monthDay))
            return ["kind": .string("cron"), "expr": .string("\(m) \(h) \(d) * *"), "timezone": .string(tz)]
        case .interval:
            var out: [String: JSONValue] = [
                "kind": .string("interval"),
                "everyMinutes": .number(Double(max(1, min(1440, everyMinutes)))),
                "timezone": .string(tz),
            ]
            if useActiveWindow {
                let s = String(format: "%02d:%02d", max(0, min(23, windowStartHour)), max(0, min(59, windowStartMinute)))
                let e = String(format: "%02d:%02d", max(0, min(23, windowEndHour)), max(0, min(59, windowEndMinute)))
                let days = intervalWeekdays.filter { (0...6).contains($0) }.sorted()
                var win: [String: JSONValue] = ["start": .string(s), "end": .string(e)]
                if !days.isEmpty && days.count < 7 {
                    win["days"] = .array(days.map { .number(Double($0)) })
                }
                out["activeWindow"] = .object(win)
            }
            return out
        case .once:
            return ["kind": .string("once"), "runAt": .string(Self.isoPlain.string(from: onceDate)), "timezone": .string(tz)]
        case .cron:
            let expr = cronExpr.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["kind": .string("cron"), "expr": .string(expr.isEmpty ? "0 9 * * *" : expr), "timezone": .string(tz)]
        }
    }

    static func from(_ trigger: ScheduleTrigger) -> ScheduleVisualDraft {
        var d = ScheduleVisualDraft()
        if let tz = trigger.timezone, !tz.isEmpty { d.timezone = tz }
        switch trigger.kind {
        case "interval":
            d.frequency = .interval
            d.everyMinutes = max(1, trigger.everyMinutes ?? 30)
            if let win = trigger.activeWindow {
                d.useActiveWindow = true
                let sParts = win.start.split(separator: ":").compactMap { Int($0) }
                let eParts = win.end.split(separator: ":").compactMap { Int($0) }
                d.windowStartHour = sParts.first.map { max(0, min(23, $0)) } ?? 8
                d.windowStartMinute = sParts.count > 1 ? max(0, min(59, sParts[1])) : 0
                d.windowEndHour = eParts.first.map { max(0, min(23, $0)) } ?? 22
                d.windowEndMinute = eParts.count > 1 ? max(0, min(59, eParts[1])) : 0
                if let days = win.days, !days.isEmpty { d.intervalWeekdays = Set(days) } else { d.intervalWeekdays = Set(0...6) }
            } else {
                d.useActiveWindow = false
            }
        case "once":
            d.frequency = .once
            if let raw = trigger.runAt, let parsed = isoFractional.date(from: raw) ?? isoPlain.date(from: raw) {
                d.onceDate = parsed
            } else {
                d.parseFailed = true
            }
        default:
            let expr = (trigger.expr ?? "0 9 * * *").trimmingCharacters(in: .whitespacesAndNewlines)
            d.cronExpr = expr
            let parts = expr.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count == 5, let m = Int(parts[0]), let h = Int(parts[1]), parts[3] == "*" {
                d.minute = max(0, min(59, m))
                d.hour = max(0, min(23, h))
                if parts[2] == "*" && parts[4] == "*" {
                    d.frequency = .daily
                } else if parts[2] == "*", let days = parseDowList(parts[4]) {
                    d.frequency = .weekly
                    d.weekdays = days
                } else if parts[4] == "*", let dom = Int(parts[2]), (1...31).contains(dom) {
                    d.frequency = .monthly
                    d.monthDay = dom
                } else {
                    d.frequency = .cron
                }
            } else {
                d.frequency = .cron
            }
        }
        return d
    }

    private static func parseDowList(_ raw: String) -> Set<Int>? {
        var out = Set<Int>()
        for seg in raw.split(separator: ",") {
            let s = String(seg)
            if s.contains("-") {
                let bounds = s.split(separator: "-").compactMap { Int($0) }
                guard bounds.count == 2, bounds[0] <= bounds[1] else { return nil }
                for v in bounds[0]...bounds[1] { out.insert(v == 7 ? 0 : v) }
            } else if let v = Int(s), (0...7).contains(v) {
                out.insert(v == 7 ? 0 : v)
            } else {
                return nil
            }
        }
        return out.isEmpty ? nil : out
    }
}

// Display order only. The model's advertised efforts determine which stops are available.
let canonicalEffortOrder = ["auto", "low", "medium", "high", "xhigh", "max", "ultra", "persistent"]

private let effortCatalog: [String: (label: String, description: String)] = [
    "auto": ("自动", "使用当前模型的默认思考强度"),
    "none": ("关闭", "关闭显式推理，最快响应"),
    "on": ("开启", "开启显式推理"),
    "minimal": ("极低", "极轻量推理，适合简单问答"),
    "low": ("低", "轻度推理，响应迅速"),
    "medium": ("中", "速度与推理深度均衡，适合日常任务"),
    "high": ("高", "更深层次的推理分析，适合复杂问题"),
    "xhigh": ("超高", "超高推理深度，适合高难度重构与排错"),
    "max": ("极高", "最大单轮推理深度，攻克最复杂问题"),
    "ultra": ("极限", "极限推理并支持自动拆解委派子任务"),
    "persistent": ("持久深思 ∞", "持续自主推进复杂长任务，自动测试、自检与休眠等待直至完成"),
]

private func effortKey(_ effort: String) -> String {
    let key = effort.lowercased()
    return ["extra": "xhigh", "off": "none"][key] ?? key
}

func effortDisplay(_ effort: String) -> String { effortCatalog[effortKey(effort)]?.label ?? effort }
func effortDescription(_ effort: String) -> String { effortCatalog[effortKey(effort)]?.description ?? "" }
