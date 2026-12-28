import Foundation
import SwiftUI

// 管理电脑上的工作台：与桌面端 desktop/bridge/remote-manage.mjs 对齐。
// 读取按电脑授予的权限开放，修改都需要「完全访问」。

enum ManagePage: Hashable {
    case providers, agents, memory, usage, tools, market, accounts, google, projects, settings
    case folder(projectId: String, name: String, dir: String)

    static let hub: [ManagePage] = [.providers, .agents, .memory, .usage, .tools, .market, .accounts, .google, .projects, .settings]

    var title: String {
        switch self {
        case .providers: return "模型与供应商"
        case .agents: return "智能体"
        case .memory: return "共享记忆"
        case .usage: return "额度与用量"
        case .tools: return "MCP 与技能"
        case .market: return "市场"
        case .accounts: return "平台账号"
        case .google: return "Google 服务"
        case .projects: return "项目与源码"
        case .settings: return "电脑设置"
        case .folder(_, let name, let dir): return dir.isEmpty ? name : (dir as NSString).lastPathComponent
        }
    }
    var icon: String {
        switch self {
        case .providers: return "slider.horizontal.below.square.and.square.filled"
        case .agents: return "cpu"
        case .memory: return "brain.head.profile"
        case .usage: return "chart.bar"
        case .tools: return "wrench.and.screwdriver"
        case .market: return "square.grid.2x2"
        case .accounts: return "person.crop.circle"
        case .google: return "envelope.badge.shield.half.filled"
        case .projects, .folder: return "folder"
        case .settings: return "gearshape"
        }
    }
    var color: Color {
        switch self {
        case .providers: return Color(light: 0x0060E2, dark: 0x5B9AFF)
        case .agents: return Color(light: 0x0F8F78, dark: 0x35BDA3)
        case .memory: return Theme.violet
        case .usage: return Color(light: 0xC27A00, dark: 0xE0A63A)
        case .tools: return Theme.violet
        case .market: return Theme.attentionDot
        case .accounts: return Color(light: 0x257DE0, dark: 0x5AA5F5)
        case .google: return Color(light: 0x1A73E8, dark: 0x669DF6)
        case .projects, .folder: return Color(light: 0x2B8FD9, dark: 0x55B4F7)
        case .settings: return Theme.ink2
        }
    }
    var summary: String {
        switch self {
        case .providers: return "官方登录与中转"
        case .agents: return "安装与更新"
        case .memory: return "跨智能体约定"
        case .usage: return "额度、趋势与账单"
        case .tools: return "发现、共享与工具权限"
        case .market: return "自营应用与平台插件"
        case .accounts: return "X、YouTube 等登录"
        case .google: return "Gmail 与日历授权"
        case .projects, .folder: return "浏览文件与共享"
        case .settings: return "指令、代理与检查"
        }
    }
    var needs: PermissionMode {
        switch self {
        case .providers, .memory, .accounts, .google, .settings: return .confirmWrites
        case .projects, .folder: return .full
        default: return .readonly
        }
    }
}

struct McpCheck: Decodable, Hashable {
    struct Tool: Decodable, Hashable { let name: String; let description: String? }
    let status: String?
    let error: String?
    let tools: [Tool]?
    var ok: Bool { status == "connected" }
}

struct ManagedPlugin: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let description: String?
    let enabled: Bool?
    let agents: [String]?
    let envKeys: [String]?
    let missingEnvKeys: [String]?
    let lastCheck: McpCheck?
    let broken: Bool?

    var isOn: Bool { enabled == true }
    var missingKeys: [String] { missingEnvKeys ?? [] }
    var needsAttention: Bool {
        guard isOn else { return false }
        if !missingKeys.isEmpty { return true }
        guard let lastCheck else { return false }
        return !lastCheck.ok
    }
}

struct ManagedTools: Decodable {
    struct Discovered: Decodable, Identifiable {
        let id: String
        let name: String
        let imported: Bool?
        let isBuiltinHsocial: Bool?
        let agents: [String]?
    }
    struct Catalog: Decodable, Identifiable {
        let id: String
        let name: String
        let author: String?
        let description: String?
        let requiredEnvKeys: [String]?
        let installed: Bool?
    }
    struct Skill: Decodable, Identifiable {
        let id: String
        let name: String
        let description: String?
        let sourceLabel: String?
        let enabled: Bool?
    }
    let plugins: [ManagedPlugin]
    let customPlugins: [ManagedPlugin]
    let discoveredMcps: [Discovered]
    let mcpCatalog: [Catalog]
    let skills: [Skill]
    var importable: [Discovered] { discoveredMcps.filter { $0.imported != true && $0.isBuiltinHsocial != true } }
}

// MARK: - MCP v2 Control Plane Models (aligned with desktop/bridge/mcp/contracts.d.mts)

struct McpV2Scope: Codable, Hashable {
    let mode: String // "all" | "none" | "include" | "exclude"
    let ids: [String]?

    static let all = McpV2Scope(mode: "all", ids: nil)
    static let none = McpV2Scope(mode: "none", ids: nil)

    func includes(_ id: String) -> Bool {
        switch mode {
        case "all": return true
        case "none": return false
        case "include": return (ids ?? []).contains(id)
        case "exclude": return !(ids ?? []).contains(id)
        default: return false
        }
    }

    /// Pure scope toggle that NEVER collapses empty selection into `all`.
    func toggling(_ targetId: String, allIds: [String]) -> McpV2Scope {
        let uniqueAll = Array(NSOrderedSet(array: allIds)).compactMap { $0 as? String }
        var nextIncluded: [String]
        switch mode {
        case "all":
            nextIncluded = uniqueAll.filter { $0 != targetId }
        case "none":
            nextIncluded = [targetId]
        case "include":
            let cur = ids ?? []
            nextIncluded = cur.contains(targetId) ? cur.filter { $0 != targetId } : cur + [targetId]
        case "exclude":
            var excluded = Set(ids ?? [])
            if excluded.contains(targetId) { excluded.remove(targetId) } else { excluded.insert(targetId) }
            nextIncluded = uniqueAll.filter { !excluded.contains($0) }
        default:
            nextIncluded = [targetId]
        }
        let dedup = Array(NSOrderedSet(array: nextIncluded)).compactMap { $0 as? String }
        if dedup.isEmpty { return .none }
        if !uniqueAll.isEmpty && uniqueAll.allSatisfy({ dedup.contains($0) }) { return .all }
        return McpV2Scope(mode: "include", ids: dedup)
    }

    var jsonValue: JSONValue {
        switch mode {
        case "all", "none":
            return .object(["mode": .string(mode)])
        default:
            return .object([
                "mode": .string(mode),
                "ids": .array((ids ?? []).map { .string($0) }),
            ])
        }
    }

    func summary(kind: String) -> String {
        switch mode {
        case "all": return kind == "project" ? "全部项目" : "全部智能体"
        case "none": return kind == "project" ? "禁止全部项目" : "禁止全部智能体"
        case "include":
            let n = ids?.count ?? 0
            return kind == "project" ? "仅 \(n) 个项目" : "仅 \(n) 个智能体"
        case "exclude":
            let n = ids?.count ?? 0
            return kind == "project" ? "排除 \(n) 个项目" : "排除 \(n) 个智能体"
        default:
            return "未配置"
        }
    }
}

struct McpV2Policy: Decodable, Hashable {
    let mode: String // "follow_native" | "managed" | "disabled"
    let agents: McpV2Scope
    let projects: McpV2Scope
    let disabledTools: [String]
    let shareWithOtherAgents: Bool
    let isolation: String // "session" | "project" | "shared"
    let hidden: Bool
    let preferredSourceId: String?
    let revision: Int
}

struct McpV2AgentCapability: Decodable, Hashable, Identifiable {
    let agentId: String
    let protocolName: String
    let supportsSessionMcp: Bool
    let strictMcpConfig: Bool
    let supportsNativeSuppression: Bool

    var id: String { agentId }

    enum CodingKeys: String, CodingKey {
        case agentId, supportsSessionMcp, strictMcpConfig, supportsNativeSuppression
        case protocolName = "protocol"
    }
}

struct McpV2Source: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let kind: String
    let agentId: String?
    let agentName: String?
    let projectId: String?
    let pluginId: String?
    let nativeName: String
    let status: String
    let disabled: Bool?
}

struct McpV2SourceError: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let agentId: String?
    let kind: String
    let status: String
}

struct McpV2Binding: Decodable, Hashable, Identifiable {
    let agentId: String
    let mode: String // "native" | "managed" | "disabled" | "unshared" | "unsupported"
    let enforcement: String // "full" | "partial" | "external" | "none"
    let reasonCode: String

    var id: String { agentId }

    var reasonLabel: String {
        switch reasonCode {
        case "no_session_mcp": return "该智能体不支持会话级 MCP 注入"
        case "disabled": return "已在 hsocial 策略中停用"
        case "not_selected": return "当前会话未选择"
        case "out_of_scope": return "不在允许的智能体或项目范围内"
        case "source_unavailable": return "原始配置来源不可用或已禁用"
        case "unavailable": return "当前主机未就绪"
        case "not_shared": return "仅原智能体自用，开启共享后可供其他智能体使用"
        case "follow_native": return "由该智能体原生配置直接运行"
        case "needs_config": return "缺少必填密钥或环境变量"
        case "cannot_suppress": return "已停止 hsocial 注入，但该智能体仍会读取自身原生配置"
        case "missing_dependency": return "本地可执行程序或脚本路径不存在"
        case "strict_config": return "严格会话模式下经由 McpHub 托管挂载"
        case "managed": return "经由 hsocial McpHub 统一托管与过滤"
        case "chrome_duplicate": return "已由受控 Chrome 通道或显式端点替代"
        default: return reasonCode
        }
    }

    func cellBadge(owner: String) -> (text: String, tone: StatusChip.Tone) {
        switch mode {
        case "native": return ("原生", .neutral)
        case "managed":
            let shared = owner == "agent" && reasonCode != "strict_config"
            return (shared ? "已共享" : "已托管", .good)
        case "unshared": return ("未共享", .neutral)
        case "unsupported": return ("不支持", .neutral)
        default:
            if enforcement == "external" || reasonCode == "cannot_suppress" {
                return ("原生残留", .attention)
            }
            return ("已关闭", .neutral)
        }
    }
}

struct McpV2Health: Decodable, Hashable {
    let status: String
    let tools: [McpCheck.Tool]
    let checkedAt: String?
    let error: String?
}

struct McpV2Credentials: Decodable, Hashable {
    let envKeys: [String]
    let headerKeys: [String]
    let missingKeys: [String]
}

struct McpV2Actions: Decodable, Hashable {
    let canShare: Bool
    let canManage: Bool
    let canToggle: Bool
    let canEditPolicy: Bool
    let canCheck: Bool
    let canRemove: Bool
    let canForget: Bool
    let canEditCredentials: Bool
    let canManageApp: Bool
}

struct McpV2Display: Decodable, Hashable {
    let name: String
    let description: String
    let transport: String
    let displayTarget: String?
    let missingTarget: Bool
    let credentials: McpV2Credentials
}

struct McpV2InstanceView: Decodable, Hashable, Identifiable {
    let id: String
    let legacyIds: [String]?
    let definitionId: String
    let name: String
    let label: String
    let description: String
    let owner: String // "agent" | "hsocial" | "workspace_app" | "builtin"
    let pluginId: String?
    let catalogId: String?
    let distribution: String
    let publisher: String
    let transport: String
    let displayTarget: String?
    let missingTarget: Bool
    let credentials: McpV2Credentials
    let sources: [McpV2Source]
    let policy: McpV2Policy
    let bindings: [McpV2Binding]
    let health: McpV2Health
    let actions: McpV2Actions

    var isEnabled: Bool { policy.mode != "disabled" }

    var needsAttention: Bool {
        guard isEnabled else { return false }
        if missingTarget || !credentials.missingKeys.isEmpty { return true }
        return ["needs_auth", "needs_config", "missing_dependency", "source_missing", "error"].contains(health.status)
    }

    var ownerLabel: String {
        switch owner {
        case "agent": return "Agent 原生"
        case "hsocial": return "hsocial 自建"
        case "workspace_app": return "工作台应用"
        case "builtin": return "工作台内置"
        default: return owner
        }
    }

    var sourceAgentsSummary: String? {
        let names = Array(NSOrderedSet(array: sources.compactMap { s -> String? in
            if let n = s.agentName, !n.isEmpty { return n }
            if let id = s.agentId, !id.isEmpty { return id }
            return nil
        })).compactMap { $0 as? String }
        guard !names.isEmpty else { return nil }
        return names.prefix(3).joined(separator: " · ") + (names.count > 3 ? " +\(names.count - 3)" : "")
    }

    var usageSummary: String {
        if !isEnabled { return "已停用" }
        let active = bindings.filter { $0.mode == "native" || $0.mode == "managed" }
        let nativeCount = active.filter { $0.mode == "native" }.count
        let managedCount = active.filter { $0.mode == "managed" }.count
        if active.isEmpty {
            return policy.agents.mode == "none" ? "未分配智能体" : "未生效"
        }
        if owner == "agent" && !policy.shareWithOtherAgents && managedCount == 0 {
            return sourceAgentsSummary.map { "仅 \($0) 原生" } ?? "\(nativeCount) 个原生"
        }
        if managedCount > 0 && nativeCount > 0 {
            return "\(nativeCount) 原生 · \(managedCount) 共享"
        }
        if managedCount > 0 { return "\(managedCount) 个智能体托管" }
        return "\(nativeCount) 个智能体原生"
    }

    var healthChip: StatusChip {
        if !isEnabled { return StatusChip(text: "已停用") }
        switch health.status {
        case "connected":
            let total = health.tools.count
            let active = max(0, total - policy.disabledTools.count)
            return StatusChip(text: total > 0 ? "已连接 · \(active)/\(total) 工具" : "已连接", tone: .good)
        case "needs_config":
            let n = credentials.missingKeys.count
            return StatusChip(text: n > 0 ? "待填 \(n) 项密钥" : "待配置", tone: .attention, icon: "key.fill")
        case "needs_auth":
            return StatusChip(text: "需授权登录", tone: .attention)
        case "missing_dependency":
            return StatusChip(text: "路径缺失", tone: .attention)
        case "source_missing":
            return StatusChip(text: "来源失效", tone: .attention)
        case "error":
            return StatusChip(text: "检测失败", tone: .attention)
        default:
            if !credentials.missingKeys.isEmpty {
                return StatusChip(text: "待填 \(credentials.missingKeys.count) 项密钥", tone: .attention, icon: "key.fill")
            }
            if missingTarget { return StatusChip(text: "路径缺失", tone: .attention) }
            return StatusChip(text: "未检测")
        }
    }
}

struct McpV2Template: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let enName: String?
    let category: String?
    let origin: String?
    let author: String?
    let featured: Bool?
    let description: String?
    let enDescription: String?
    let transport: String
    let requiredEnvKeys: [String]
    let trusted: Bool
    let requiresInstall: Bool

    func matchingInstances(in items: [McpV2InstanceView]) -> [McpV2InstanceView] {
        items.filter { $0.catalogId == id || $0.definitionId == id }
    }
}

struct McpV2Migration: Decodable, Hashable {
    struct PendingRow: Decodable, Hashable, Identifiable {
        let legacyId: String
        let instanceId: String?
        let migrationState: String // "matched" | "drifted" | "orphaned"
        let needsShareReview: Bool

        var id: String { legacyId }
    }
    let version: Int
    let legacyIds: [String: String]?
    let pending: [PendingRow]
}

struct McpV2Snapshot: Decodable, Hashable {
    struct Summary: Decodable, Hashable {
        let total: Int
        let hidden: Int
        let enabled: Int
        let pending: Int
    }
    let schemaVersion: Int
    let hostId: String
    let revision: Int
    let summary: Summary
    let items: [McpV2InstanceView]
    let catalog: [McpV2Template]
    let agentCapabilities: [McpV2AgentCapability]
    let sourceErrors: [McpV2SourceError]
    let migration: McpV2Migration
}

struct McpV2Preview: Decodable, Hashable {
    let parsed: McpV2Display
    let matchKind: String // "exact" | "family" | "none"
    let existingInstances: [McpV2InstanceView]
    let warnings: [String]
    let requiresInstall: Bool
}

struct McpV2RuntimeSnapshot: Decodable, Hashable {
    struct HubStats: Decodable, Hashable {
        let upstreams: Int
        let connected: Int
        let activeProcesses: Int
    }
    struct AgentStat: Decodable, Hashable, Identifiable {
        let agentId: String
        let protocolName: String
        let supportsSessionMcp: Bool
        let nativeCount: Int
        let managedCount: Int
        let disabledCount: Int
        var id: String { agentId }
        enum CodingKeys: String, CodingKey {
            case agentId, supportsSessionMcp, nativeCount, managedCount, disabledCount
            case protocolName = "protocol"
        }
    }
    let schemaVersion: Int
    let hostId: String
    let revision: Int
    let hub: HubStats
    let watcherActive: Bool?
    let watchedDirs: Int?
    let agentStats: [AgentStat]?
}

struct ManagedMarket: Decodable {
    struct Item: Decodable, Identifiable {
        let id: String
        let kind: String?
        let name: String
        let author: String?
        let description: String?
        let origin: String?
        let builtin: Bool?
        let installed: Bool?
        let enabled: Bool?
        let hasRemotePackage: Bool?
        let version: String?
        let installedVersion: String?
        let availableVersion: String?
        let updateAvailable: Bool?
        let ui: WorkspaceAppDescriptor.UI?

        var isWorkspaceApp: Bool { kind == "workspace-app" }
        var hasUI: Bool { !(ui?.entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }
    let registryStatus: String?
    let registryError: String?
    let registryName: String?
    let customRegistryUrl: String?
    let autoUpdatePlugins: Bool?
    let updatablePluginCount: Int?
    let platforms: [Item]
    let workspaceApps: [Item]?

    var allWorkspaceApps: [Item] { workspaceApps ?? [] }
}

struct ManagedAccounts: Decodable {
    struct Account: Decodable, Identifiable {
        struct User: Decodable { let id: String?; let name: String? }
        let platform: String
        let endpoint: String?
        let account: String
        let current: Bool?
        let label: String?
        let status: String?
        let recommendations: [String]?
        let user: User?
        var id: String { "\(platform)/\(endpoint ?? "")/\(account)" }
        var display: String { [label, user?.name, account].compactMap { $0 }.first { !$0.isEmpty } ?? account }
        var statusText: String {
            switch status {
            case "healthy": return "登录正常"
            case "warning": return "即将过期"
            case "expired": return "已失效"
            case "cooldown": return "冷却中"
            default: return "未知"
            }
        }
    }
    struct Platform: Decodable, Identifiable {
        let platformId: String
        let name: String
        let supportsChromeCapture: Bool?
        let accounts: [Account]
        var id: String { platformId }
    }
    let platforms: [Platform]
}

struct ManagedProjects: Decodable {
    struct Project: Decodable, Identifiable {
        let id: String
        let name: String
        let path: String?
        let isGit: Bool?
        let branch: String?
        let exists: Bool?
        let shareGit: Bool?
        let shareExports: Bool?
    }
    let projects: [Project]
}

struct ProjectFolder: Decodable {
    struct Entry: Decodable, Identifiable {
        let name: String
        let relPath: String
        let isDir: Bool
        let size: Double?
        var id: String { relPath }
    }
    let entries: [Entry]
}

struct ManagedUsage: Decodable {
    struct Bucket: Decodable {
        let totalTokens: Double?
        let inputTokens: Double?
        let outputTokens: Double?
        let cacheReadTokens: Double?
        let cacheWriteTokens: Double?
        let requests: Double?
    }
    struct Agent: Decodable, Identifiable { let agentId: String; let totalTokens: Double?; var id: String { agentId } }
    struct Model: Decodable, Identifiable { let agentId: String; let model: String; let totalTokens: Double?; var id: String { agentId + model } }
    struct Point: Decodable, Identifiable { let key: String; let label: String?; let totalTokens: Double?; let byAgent: [String: Double]?; var id: String { key } }
    struct Range: Decodable { let bucket: Bucket; let previousBucket: Bucket?; let byAgent: [Agent]?; let byModel: [Model]?; let series: [Point]? }
    let ranges: [String: Range]
}

struct UsageSessionItem: Decodable, Identifiable, Hashable {
    let sessionKey: String
    let agentId: String
    let model: String?
    let project: String?
    let day: String?
    let lastAt: String?
    let totalTokens: Double?
    let requests: Double?
    let cacheHitRate: Double?
    var id: String { sessionKey }
}

struct UsageSessionsResponse: Decodable {
    let items: [UsageSessionItem]
    let total: Int
    let page: Int
    let pageSize: Int
    let totalPages: Int
}

struct ManagedProviders: Decodable {
    struct Item: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let note: String?
        let web: String?
        let base: String?
        let keyTail: String?
        let protocolName: String?
        let models: JSONValue?
        let custom: Bool?

        enum CodingKeys: String, CodingKey {
            case id, name, note, web, base, keyTail, models, custom
            case protocolName = "protocol"
        }

        var modelSummary: String? {
            if let s = models?.string, !s.isEmpty { return s }
            if let o = models?.object {
                let picked = ["sonnet", "opus", "haiku"].compactMap { k in o[k]?.string.flatMap { $0.isEmpty ? nil : $0 } }
                if !picked.isEmpty { return picked.first }
            }
            return nil
        }
    }
    struct AgentSlot: Decodable {
        let file: String?
        let current: String?
        let unsaved: String?
        let unsavedTail: String?
        let unsavedBase: String?
        let items: [Item]
        let error: String?
    }
    let agents: [String: AgentSlot]
    let ccSwitch: Bool?
}

struct AgentLoginStatus: Decodable {
    let state: String? // idle | waiting | done | error
    let supported: Bool?
    let signedIn: Bool?
    let account: String?
    let url: String?
    let code: String?
    let paste: Bool?
    let error: String?
}

struct ProviderTestResult: Decodable {
    let status: String // ok | auth | reachable | error | unreachable
    let ms: Int?
    let code: Int?
    let base: String?
    let models: [String]?
}

struct CcSwitchPreviewResponse: Decodable {
    struct Item: Decodable, Identifiable {
        let id: String
        let agentId: String
        let name: String
        let base: String?
        let keyTail: String?
        let note: String?
        let compatible: Bool
        let imported: Bool
    }
    let items: [Item]
}

struct ManagedMemory: Decodable {
    struct Item: Decodable, Identifiable, Hashable {
        let id: String
        let text: String
        let projectId: String?
        let agentId: String?
        let at: String?
    }
    let enabled: Bool
    let items: [Item]
}

struct ManagedGoogleEnvelope: Decodable {
    struct Service: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let description: String?
        let granted: Bool
    }
    struct Status: Decodable {
        let available: Bool
        let connected: Bool
        let expired: Bool?
        let signingIn: Bool?
        let email: String?
        let services: [Service]
    }
    let google: Status
}

struct DoctorReport: Decodable {
    struct Check: Decodable, Identifiable { let name: String; let ok: Bool; let message: String; var id: String { name } }
    let checks: [Check]
}

struct LoginWindow: Decodable, Hashable { let sessionId: String; let platform: String }

/// 对一台电脑的管理调用。路由每次重新解析，切线后不会发到旧通道。
@MainActor @Observable
final class ManageClient {
    /// 登录窗口开在电脑上，离开页面再回来仍要能完成或关闭它。
    static var loginWindows: [String: LoginWindow] = [:]

    @ObservationIgnored let model: AppModel
    let hostId: String
    var busy: String?

    init(model: AppModel, hostId: String) { self.model = model; self.hostId = hostId }

    var target: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: nil) }
    var canEdit: Bool { target?.usable == true && target?.hasFullAccess == true }

    func call<T: Decodable>(_ method: String, _ params: [String: JSONValue] = [:], as type: T.Type = T.self, timeout: Double = 35) async throws -> T {
        guard let target, target.usable else { throw RemoteError(code: "offline", message: "电脑离线，重连后继续") }
        var args = params
        args["expectedHostId"] = .string(hostId)
        return try await model.callTarget(hostId: hostId, viaHostId: target.viaHostId, method: method, params: args, as: type, timeout: timeout)
    }

    /// 一次只做一项修改。返回是否成功，失败时提示原因。
    @discardableResult
    func run(_ key: String, done: String? = nil, _ work: @MainActor () async throws -> Void) async -> Bool {
        guard busy == nil else { return false }
        busy = key
        defer { busy = nil }
        do {
            try await work()
            if let done { model.showToast(icon: "checkmark.circle.fill", text: done) }
            return true
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: Self.explain(error), isError: true)
            return false
        }
    }

    func send(_ method: String, _ params: [String: JSONValue] = [:], timeout: Double = 35) async throws {
        _ = try await call(method, params, as: JSONValue.self, timeout: timeout)
    }

    static func newClientRequestId() -> String {
        "mcp_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    }

    static func explain(_ error: Error) -> String {
        ["unsupported", "METHOD_NOT_FOUND"].contains(error.remoteCode) || error.localizedDescription.contains("未知 Bridge 方法")
            ? "电脑端版本不支持此操作，请更新后重试" : error.localizedDescription
    }
}
