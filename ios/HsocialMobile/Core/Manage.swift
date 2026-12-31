import Foundation
import SwiftUI

// 管理电脑上的工作台：与桌面端 desktop/bridge/remote-manage.mjs 对齐。
// 读取按电脑授予的权限开放，修改都需要「完全访问」。

enum ManagePage: Hashable {
    case providers, agents, memory, wiki, usage, tools, market, accounts, google, projects, settings
    case folder(projectId: String, name: String, dir: String)

    static let hub: [ManagePage] = [.providers, .agents, .memory, .wiki, .usage, .tools, .market, .accounts, .google, .projects, .settings]

    var title: String {
        switch self {
        case .providers: return "模型与供应商"
        case .agents: return "智能体"
        case .memory: return "共享记忆"
        case .wiki: return "知识库 Wiki"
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
        case .wiki: return "books.vertical"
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
        case .wiki: return Theme.orange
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
        case .wiki: return "词条、原稿与图谱"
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

struct McpV2OAuthStatus: Decodable, Hashable {
    let supported: Bool
    let state: String
    let expiresAt: String?
    let hasCustomClient: Bool
    let hasRefreshToken: Bool
    let flowId: String?

    private enum CodingKeys: String, CodingKey {
        case supported, state, expiresAt, hasCustomClient, hasRefreshToken, flowId
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        supported = try fields.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        state = try fields.decodeIfPresent(String.self, forKey: .state) ?? "none"
        expiresAt = try fields.decodeIfPresent(String.self, forKey: .expiresAt)
        hasCustomClient = try fields.decodeIfPresent(Bool.self, forKey: .hasCustomClient) ?? false
        hasRefreshToken = try fields.decodeIfPresent(Bool.self, forKey: .hasRefreshToken) ?? false
        flowId = try fields.decodeIfPresent(String.self, forKey: .flowId)
    }
}

struct McpV2CatalogCategory: Decodable, Hashable, Identifiable {
    let id: String
    let name: String
    let enName: String?
    let order: Int
}

struct McpV2OAuthStartResult: Decodable {
    let status: String
    let url: URL?
    let flowId: String?
    let oauth: McpV2OAuthStatus?
}

struct McpV2SyncPeerResult: Decodable, Identifiable, Sendable {
    var id: String { hostId }
    let hostId: String
    let hostName: String
    let ok: Bool
    let status: String
    var targetInstanceId: String?
    var missingKeys: [String]?
    var canRemoteOAuth: Bool?
    var error: String?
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
    private let oauthAllowed: Bool?
    var canOAuth: Bool { oauthAllowed ?? false }

    enum CodingKeys: String, CodingKey {
        case canShare, canManage, canToggle, canEditPolicy, canCheck, canRemove, canForget, canEditCredentials, canManageApp
        case oauthAllowed = "canOAuth"
    }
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
    let authMode: String?
    let docsUrl: String?
    let keyUrl: String?
    let oauth: McpV2OAuthStatus?

    var isEnabled: Bool { policy.mode != "disabled" }

    var needsAttention: Bool {
        guard isEnabled else { return false }
        if missingTarget || !credentials.missingKeys.isEmpty { return true }
        if oauth?.state == "expired" || oauth?.state == "needs_auth" { return true }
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
        switch oauth?.state {
        case "signing_in": return StatusChip(text: "等待浏览器授权…", tone: .attention)
        case "refreshing": return StatusChip(text: "刷新授权中…", tone: .attention)
        default: break
        }
        if !credentials.missingKeys.isEmpty || health.status == "needs_config" {
            let n = credentials.missingKeys.count
            return StatusChip(text: n > 0 ? "待填 \(n) 项密钥" : "待配置", tone: .attention, icon: "key.fill")
        }
        if oauth?.state == "expired" { return StatusChip(text: "授权已过期", tone: .attention) }
        if oauth?.state == "needs_auth" { return StatusChip(text: "需授权登录", tone: .attention) }
        switch health.status {
        case "connected":
            let total = health.tools.count
            let active = max(0, total - policy.disabledTools.count)
            return StatusChip(text: total > 0 ? "已连接 · \(active)/\(total) 工具" : "已连接", tone: .good)
        case "needs_auth":
            return StatusChip(text: "需授权登录", tone: .attention)
        case "missing_dependency":
            return StatusChip(text: "路径缺失", tone: .attention)
        case "source_missing":
            return StatusChip(text: "来源失效", tone: .attention)
        case "error":
            return StatusChip(text: "检测失败", tone: .attention)
        default:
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
    let authMode: String?
    let docsUrl: String?
    let keyUrl: String?
    let maintenanceStatus: String?
    let requiresCustomClient: Bool?
    let accessMode: String?

    var authGroup: String {
        if authMode == "oauth" { return "oauth" }
        return authMode == "api_key" || !requiredEnvKeys.isEmpty ? "api_key" : "instant"
    }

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
    let categories: [McpV2CatalogCategory]?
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
        let icon: String?

        // Market artwork must use a public DNS name. Reject IP literals (including
        // abbreviated/hex IPv4), local suffixes, userinfo and ambiguous authorities.
        var safeIconURL: URL? {
            guard let icon, !icon.contains("\\"),
                  let url = URL(string: icon, encodingInvalidCharacters: false),
                  url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
                  let host = url.host?.lowercased(), host.count <= 253,
                  host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#, options: .regularExpression) != nil,
                  !["localhost", "local", "localdomain", "internal", "lan", "home", "home.arpa", "intranet"].contains(where: {
                      host == $0 || host.hasSuffix("." + $0)
                  }) else { return nil }
            return url
        }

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
        let modelList: [String]?
        let source: String?
        let keyField: String?
        let icon: String?
        let custom: Bool?

        enum CodingKeys: String, CodingKey {
            case id, name, note, web, base, keyTail, models, custom, modelList, source, keyField, icon
            case protocolName = "protocol"
        }

        var modelSummary: String? {
            if let list = modelList?.filter({ !$0.isEmpty }), let first = list.first {
                return list.count > 1 ? "\(first) · 共 \(list.count) 个模型" : first
            }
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
    let savedId: String?
    let syncedAgents: [String]?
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

struct ManagedGoogle: Decodable {
    struct Service: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let description: String?
        let granted: Bool
        let enName: String?
        let enDescription: String?
        let kind: String?
        let group: String?
        let enabled: Bool?
    }
    let available: Bool
    let connected: Bool
    let expired: Bool?
    let signingIn: Bool?
    let email: String?
    let enabledServiceIds: [String]?
    let services: [Service]
}

struct ManagedGoogleEnvelope: Decodable {
    typealias Status = ManagedGoogle
    typealias Service = ManagedGoogle.Service
    let google: ManagedGoogle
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

// MARK: - Remote management (desktop/bridge/remote-manage.mjs)

extension ManageClient {
    private func mcpEdit(_ instanceId: String, _ revision: Int) -> [String: JSONValue] {
        ["instanceId": .string(instanceId), "expectedRevision": .number(Double(revision)),
         "clientRequestId": .string(Self.newClientRequestId())]
    }

    func beginMcpOAuth(instanceId: String, expectedRevision: Int, redirectUri: String,
                       clientId: String? = nil, clientSecret: String? = nil,
                       clearCustomClient: Bool = false, force: Bool = false) async throws -> McpV2OAuthStartResult {
        var args = mcpEdit(instanceId, expectedRevision)
        args["redirectUri"] = .string(redirectUri)
        args["clientId"] = clientId.map(JSONValue.string)
        args["clientSecret"] = clientSecret.map(JSONValue.string)
        args["clearCustomClient"] = .bool(clearCustomClient)
        args["force"] = .bool(force)
        let result: McpV2OAuthStartResult = try await call("mcp.oauthBegin", args, timeout: 60)
        guard ["redirect", "authorized", "no_auth_required"].contains(result.status) else { throw Self.invalidAuthorization }
        if result.status == "redirect" {
            guard let url = result.url, url.host != nil, url.user == nil, url.password == nil, url.fragment == nil,
                  url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1"),
                  result.flowId?.isEmpty == false,
                  (try? OAuthLoopbackServer.authorizationState(url, redirectUri: redirectUri)) != nil else { throw Self.invalidAuthorization }
        } else if result.url != nil { throw Self.invalidAuthorization }
        return result
    }

    private static var invalidAuthorization: RemoteError {
        RemoteError(code: "invalid_oauth", message: "无法完成授权，请重新登录")
    }

    private struct OAuthReply: Decodable {
        let ok: Bool?
        let oauth: McpV2OAuthStatus?
    }

    func finishMcpOAuth(instanceId: String, expectedRevision: Int, flowId: String,
                        state: String, code: String?) async throws -> McpV2OAuthStatus? {
        var args = mcpEdit(instanceId, expectedRevision)
        args["flowId"] = .string(flowId)
        args["state"] = .string(state)
        args["code"] = code.json
        let reply: OAuthReply = try await call("mcp.oauthFinish", args, timeout: 60)
        guard reply.ok != false else { throw Self.invalidAuthorization }
        return reply.oauth
    }

    @discardableResult
    func cancelMcpOAuth(instanceId: String, flowId: String) async throws -> McpV2OAuthStatus? {
        let reply: OAuthReply = try await call("mcp.oauthCancel", ["instanceId": .string(instanceId), "flowId": .string(flowId)])
        return reply.oauth
    }

    @discardableResult
    func signOutMcpOAuth(instanceId: String, expectedRevision: Int) async throws -> McpV2OAuthStatus? {
        let reply: OAuthReply = try await call("mcp.oauthSignOut", mcpEdit(instanceId, expectedRevision), timeout: 60)
        return reply.oauth
    }

    func setMcpShare(instanceId: String, expectedRevision: Int, shareWithOtherAgents: Bool,
                     shareWithAllAgents: Bool = false) async throws {
        var args = mcpEdit(instanceId, expectedRevision)
        args["shareWithOtherAgents"] = .bool(shareWithOtherAgents)
        args["shareWithAllAgents"] = .bool(shareWithAllAgents)
        try await send("mcp.setShare", args, timeout: 60)
    }

    func setGoogleServices(_ serviceIds: [String]) async throws -> ManagedGoogleEnvelope {
        try await call("google.setServices", ["serviceIds": .from(serviceIds)])
    }

    func beginGoogleOAuth(redirectUri: String, serviceIds: [String]? = nil) async throws -> URL {
        struct Reply: Decodable { let url: URL }
        var args: [String: JSONValue] = ["redirectUri": .string(redirectUri)]
        if let serviceIds { args["serviceIds"] = .from(serviceIds) }
        let reply: Reply = try await call("google.begin", args)
        guard reply.url.scheme == "https", reply.url.host == "accounts.google.com",
              reply.url.user == nil, reply.url.password == nil, reply.url.fragment == nil,
              (try? OAuthLoopbackServer.authorizationState(reply.url, redirectUri: redirectUri)) != nil else { throw Self.invalidAuthorization }
        return reply.url
    }

    func finishGoogleOAuth(state: String, code: String?) async throws -> ManagedGoogleEnvelope {
        try await call("google.finish", ["state": .string(state), "code": code.json], timeout: 45)
    }

    @discardableResult
    func saveProvider(agentId: String, provider: [String: JSONValue]) async throws -> ManagedProviders {
        try await call("providers.save", ["agentId": .string(agentId), "provider": .object(provider)], timeout: 45)
    }

    @discardableResult
    func applyProvider(agentId: String, provider: [String: JSONValue]) async throws -> ManagedProviders {
        try await call("providers.apply", ["agentId": .string(agentId), "provider": .object(provider)], timeout: 45)
    }

    @discardableResult
    func syncProviderToAgents(agentId: String, id: String, targetAgentIds: [String], activate: Bool = false) async throws -> ManagedProviders {
        try await call("providers.syncAgents", ["agentId": .string(agentId), "id": .string(id),
            "targetAgentIds": .from(targetAgentIds), "activate": .bool(activate)], timeout: 45)
    }

    @discardableResult
    func moveProvider(agentId: String, id: String, delta: Int) async throws -> ManagedProviders {
        try await call("providers.move", ["agentId": .string(agentId), "id": .string(id), "delta": .number(Double(delta))])
    }
}

// A projected export never includes env/headers, OAuth state or unknown nested fields.
// Re-check strings before crossing the next device boundary, even for older hosts.
struct McpSyncExport: Decodable {
    struct Policy: Codable {
        var mode: String?
        var agents: McpV2Scope?
        var projects: McpV2Scope?
        var isolation: String?
        var disabledTools: [String]?
    }
    let policy: Policy
    let catalogId: String?
    let name, description, authMode, url, command: String?
    let args, envKeys, headerKeys: [String]?

    func projected(includePolicy: Bool, includeDisabledTools: Bool) throws -> JSONValue {
        let unsafe = RemoteError(code: "UNSAFE_SYNC", message: "此配置无法安全同步，请在目标设备手动配置")
        func matches(_ text: String, _ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        func suspect(_ text: String) -> Bool {
            matches(text, #"(?i)(?:Bearer|Basic)\s|(?:sk|gh[pousr]|github_pat|xox[baprs])[-_]|[A-Za-z0-9_-]{36,}|(?:token|cookie|password|api.?key|secret|credential|auth)\s*[:=]"#)
        }
        func safeKey(_ key: String) -> Bool {
            matches(key, #"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,95}\z"#) && (!suspect(key) || UUID(uuidString: key) != nil)
        }
        var patch = includePolicy ? policy : Policy()
        patch.disabledTools = includeDisabledTools ? policy.disabledTools : nil
        for scope in [patch.agents, patch.projects].compactMap({ $0 }) {
            guard ["all", "none", "include", "exclude"].contains(scope.mode),
                  (scope.ids ?? []).allSatisfy(safeKey) else { throw unsafe }
        }
        guard (patch.disabledTools ?? []).allSatisfy(safeKey),
              patch.mode.map({ ["managed", "disabled", "follow_native"].contains($0) }) ?? true,
              patch.isolation.map({ ["session", "project", "shared"].contains($0) }) ?? true else { throw unsafe }
        var payload: [String: JSONValue] = ["policy": .from(patch)]
        if let catalogId {
            guard matches(catalogId, #"\A[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)?\z"#), !suspect(catalogId) else { throw unsafe }
            payload["catalogId"] = .string(catalogId)
            return .object(payload)
        }
        guard let envKeys, let headerKeys,
              envKeys.allSatisfy({ safeKey($0) && matches($0, #"^[A-Za-z_]\w*$"#) }),
              headerKeys.allSatisfy({ safeKey($0) && !$0.contains(".") }) else { throw unsafe }
        payload["envKeys"] = .from(envKeys)
        payload["headerKeys"] = .from(headerKeys)
        let mode = authMode ?? "none"
        payload["authMode"] = .string(["oauth", "api_key"].contains(mode) ? mode : "none")
        for (key, value) in [("name", name ?? "MCP"), ("description", description ?? "")] {
            guard !suspect(value), !matches(value, #"[\\/:=${}\r\n]"#) else { throw unsafe }
            payload[key] = .string(String(value.prefix(160)))
        }
        if let url {
            guard let target = URLComponents(string: url), target.scheme == "https", let host = target.host,
                  target.user == nil, target.password == nil, target.query == nil, target.fragment == nil,
                  !suspect(host), !matches(url, #"(?i)[\\$%]|token|secret|key|auth|password|cookie|localhost|127\.0\.0\.1|\[::1\]"#),
                  matches(target.path, #"(?i)\A/(?:[a-z][a-z0-9_-]{0,23}/)*[a-z0-9_-]{0,24}\z"#) else { throw unsafe }
            payload["url"] = .string(url)
        } else {
            guard let command, let args, safeKey(command),
                  !matches(command, #"(?i)^(bash|sh|zsh|cmd|pwsh|powershell|env|curl|wget)(\.exe)?$"#) else { throw unsafe }
            var allowPackage = ["npx", "uvx", "bunx", "pnpx"].contains(command.lowercased())
            for arg in args {
                guard !suspect(arg), !matches(arg, #"(?i)secret|auth|passw|cookie|token|key|header|credential|bearer|^-[Hecp]$|--eval|[\r\n]"#) else { throw unsafe }
                if matches(arg, #"(?i)^--?[a-z][\w-]*(?:=(?:true|false|\d{1,6}))?$"#) { continue }
                if allowPackage && matches(arg, #"^(?:@[\w.-]+/)?[\w-][\w.-]*(?:@(?:latest|[\d.]+))?$"#) {
                    allowPackage = false
                } else if !matches(arg, #"^(?:stdio|run|serve|start|true|false|\d{1,6})$"#) { throw unsafe }
            }
            payload["command"] = .string(command)
            payload["args"] = .from(args)
        }
        return .object(payload)
    }
}

extension ManageClient {
    private struct ImportReply: Decodable {
        let ok: Bool
        let status: String
        let targetInstanceId: String?
        let missingKeys: [String]?
        let canRemoteOAuth: Bool?
    }

    func syncMcp(instanceId: String, includePolicy: Bool = true, includeDisabledTools: Bool = true,
                 targetHostIds: [String]) async throws -> [McpV2SyncPeerResult] {
        var seen: Set<String> = [hostId, ""]
        let targets = targetHostIds.filter { seen.insert($0).inserted }
        guard !targets.isEmpty else { throw RemoteError(code: "USAGE", message: "请选择目标设备") }
        let payload: JSONValue
        do {
            let source: McpSyncExport = try await call("mcp.syncExport", ["instanceId": .string(instanceId),
                "includePolicy": .bool(includePolicy), "includeDisabledTools": .bool(includeDisabledTools)], timeout: 60)
            payload = try source.projected(includePolicy: includePolicy, includeDisabledTools: includeDisabledTools)
        } catch {
            let message = error.remoteCode == "UNSAFE_SYNC" ? "此配置无法安全同步，请在目标设备手动配置" : "无法读取来源设备配置"
            return targets.map { McpV2SyncPeerResult(hostId: $0, hostName: model.targetInfo(hostId: $0, viaHostId: nil)?.name ?? $0,
                                                      ok: false, status: "unsupported", error: message) }
        }
        return await withTaskGroup(of: McpV2SyncPeerResult.self) { group in
            for id in targets {
                let client = ManageClient(model: model, hostId: id)
                group.addTask { @MainActor in
                    let name = client.target?.name ?? id
                    guard client.canEdit else {
                        return McpV2SyncPeerResult(hostId: id, hostName: name, ok: false, status: "error", error: "设备离线或缺少完全访问权限")
                    }
                    do {
                        let result: ImportReply = try await client.call("mcp.syncImport", ["payload": payload,
                            "clientRequestId": .string(Self.newClientRequestId())], timeout: 60)
                        return McpV2SyncPeerResult(hostId: id, hostName: name, ok: result.ok, status: result.status,
                            targetInstanceId: result.targetInstanceId, missingKeys: result.missingKeys, canRemoteOAuth: result.canRemoteOAuth)
                    } catch {
                        return McpV2SyncPeerResult(hostId: id, hostName: name, ok: false, status: "error", error: "同步失败，请检查目标设备、权限与目录版本")
                    }
                }
            }
            var results: [String: McpV2SyncPeerResult] = [:]
            for await result in group { results[result.hostId] = result }
            return targets.compactMap { results[$0] }
        }
    }
}
