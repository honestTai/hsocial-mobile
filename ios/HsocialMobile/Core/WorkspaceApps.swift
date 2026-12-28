import CryptoKit
import Foundation
import SwiftUI

// MARK: - Workspace App Protocol Models (aligned 1:1 with desktop/bridge/workspace-app-manager.mjs)

struct WorkspaceAppDescriptor: Decodable, Hashable, Identifiable {
    struct Sidebar: Decodable, Hashable {
        let label: String
        let enLabel: String?
        let icon: String?
        let order: Int?
        let badgeKey: String?
    }

    struct UI: Decodable, Hashable {
        let entry: String
    }

    struct Provides: Decodable, Hashable {
        let platformsDir: String?
        let platformIds: [String]?
        let skillsDir: String?
    }

    let id: String
    let kind: String?
    let protocolVersion: String?
    let name: String
    let enName: String?
    let version: String
    let minHostVersion: String?
    let description: String?
    let enDescription: String?
    let author: String?
    let enabled: Bool
    let installedAt: String?
    let sidebar: Sidebar?
    let ui: UI?
    let provides: Provides?
    let permissions: [String]?

    var displayName: String {
        if let label = sidebar?.label, !label.isEmpty { return label }
        return name
    }

    var hasUI: Bool {
        guard let entry = ui?.entry else { return false }
        return !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var sortOrder: Int { sidebar?.order ?? 100 }
}

struct WorkspaceAppsListResponse: Decodable {
    let apps: [WorkspaceAppDescriptor]
}

struct WorkspaceAppAsset: Decodable {
    let pluginId: String
    let version: String
    let entry: String
    let path: String
    let mimeType: String
    let base64: String
    let byteLength: Int?
    let sha256: String?

    var decodedData: Data? { Data(base64Encoded: base64) }
}

// MARK: - Host SDK Protocol Helpers (aligned 1:1 with desktop/src/lib/workspace-apps.ts)

struct ParsedPluginRPC: Equatable {
    let id: JSONValue?
    let method: String
    let params: [String: JSONValue]
}

enum WorkspaceAppHostProtocol {
    static let scheme = "hsocial-app"

    static func verifyAsset(_ asset: WorkspaceAppAsset, expectedPluginId: String, expectedVersion: String,
                            expectedPath: String) -> Data? {
        guard asset.pluginId == expectedPluginId, asset.version == expectedVersion,
              asset.path.utf8.elementsEqual(expectedPath.utf8),
              let length = asset.byteLength, (0...4 * 1024 * 1024).contains(length),
              asset.base64.utf8.count == ((length + 2) / 3) * 4,
              let digest = asset.sha256, digest.utf8.count == 64,
              let data = asset.decodedData, data.count == length else { return nil }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == digest.lowercased() ? data : nil
    }

    static let hostUIMethods: Set<String> = [
        "ui.setBadge",
        "ui.toast",
        "platforms.capture",
        "schedules.openInHost",
        "agents.launchSession",
    ]

    static let uiMethodPermissions: [String: String] = [
        "platforms.capture": "browser.capture",
        "schedules.openInHost": "schedules.manage",
        "agents.launchSession": "agents.launch",
    ]

    static func hasPermission(_ app: WorkspaceAppDescriptor, _ permission: String) -> Bool {
        app.permissions?.contains(permission) == true
    }

    static func parsePluginRPC(_ rawJSON: String) -> ParsedPluginRPC? {
        guard let data = rawJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let obj) = value,
              obj["jsonrpc"]?.string == "2.0",
              let rawMethod = obj["method"]?.string
        else { return nil }

        let method = rawMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !method.isEmpty,
              method.count <= 120,
              method != "__proto__",
              method != "constructor",
              method != "prototype",
              method.range(of: #"^[a-zA-Z][a-zA-Z0-9_.:-]*$"#, options: .regularExpression) != nil
        else { return nil }

        var idValue: JSONValue? = nil
        if let rawId = obj["id"], rawId != .null {
            switch rawId {
            case .string, .number: idValue = rawId
            default: return nil
            }
        }

        var params: [String: JSONValue] = [:]
        if let rawParams = obj["params"], rawParams != .null {
            guard case .object(let dict) = rawParams else { return nil }
            params = dict
        }

        return ParsedPluginRPC(id: idValue, method: method, params: params)
    }

    /// Resolve a custom-scheme URL (`hsocial-app://<pluginId>/<relPath>`) into a safe relative path.
    static func normalizeAssetPath(url: URL, pluginId: String, entry: String) -> String? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == pluginId.lowercased()
        else { return nil }

        let rawPath = url.path
        let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let candidate = trimmed.isEmpty ? entry : trimmed
        guard !candidate.isEmpty,
              !candidate.contains("\\"),
              !candidate.contains("\0"),
              !candidate.contains(":")
        else { return nil }

        let segments = candidate.split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." { return nil }
        }
        return segments.joined(separator: "/")
    }

    static func entryURL(pluginId: String, entry: String) -> URL? {
        let cleanEntry = entry.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = pluginId
        comps.path = "/" + cleanEntry
        return comps.url
    }

    static func summarizeConfirmAction(method: String, params: [String: JSONValue]) -> String {
        if method == "platforms.invoke" {
            let platform = params["platform"]?.string ?? "?"
            let resource = params["resource"]?.string ?? ""
            let action = params["action"]?.string ?? ""
            return "执行平台写操作：\([platform, resource, action].filter { !$0.isEmpty }.joined(separator: " "))"
        }
        return "执行操作：\(method)"
    }

    static func callTimeout(for method: String) -> Double {
        switch method {
        case "platforms.invoke", "service.call": return 95
        case "platforms.health": return 45
        default: return 35
        }
    }

    static func themeTokens(isDark: Bool) -> [String: JSONValue] {
        if isDark {
            return [
                "--bg-canvas": "#0E0E10",
                "--bg-sheet": "#141416",
                "--bg-surface": "#1C1C20",
                "--bg-sidebar": "#141416",
                "--bg-subtle": "#27272C",
                "--bg-hover": "#2A2A30",
                "--bg-selected": "#2E211B",
                "--bg-card-soft": "#17171B",
                "--text-primary": "#F4F4F6",
                "--text-secondary": "#B4B5BC",
                "--text-tertiary": "#878892",
                "--border-subtle": "rgba(255,255,255,0.08)",
                "--border-default": "rgba(255,255,255,0.13)",
                "--border-strong": "rgba(255,255,255,0.22)",
                "--fox": "#FA6E28",
                "--fox-soft": "rgba(250,110,40,0.16)",
                "--fox-ink": "#FF9866",
                "--fox-border": "rgba(250,110,40,0.34)",
                "--accent": "#5B9AFF",
                "--accent-soft": "rgba(91,154,255,0.16)",
                "--success": "#3FBF86",
                "--success-tint": "#172B22",
                "--warning": "#D9B463",
                "--warning-tint": "#2D281C",
                "--danger": "#E5605A",
                "--danger-tint": "#2E1C1B",
            ]
        }
        return [
            "--bg-canvas": "#F6F6F7",
            "--bg-sheet": "#FFFFFF",
            "--bg-surface": "#FFFFFF",
            "--bg-sidebar": "#F6F6F7",
            "--bg-subtle": "#ECEEF2",
            "--bg-hover": "#F2F4F8",
            "--bg-selected": "#FFF4EE",
            "--bg-card-soft": "#FAFBFD",
            "--text-primary": "#18181B",
            "--text-secondary": "#52525B",
            "--text-tertiary": "#71717A",
            "--border-subtle": "rgba(0,0,0,0.07)",
            "--border-default": "rgba(0,0,0,0.12)",
            "--border-strong": "rgba(0,0,0,0.20)",
            "--fox": "#F2581B",
            "--fox-soft": "#FFF3EC",
            "--fox-ink": "#C2410C",
            "--fox-border": "#F9C7AE",
            "--accent": "#2563EB",
            "--accent-soft": "#EFF6FF",
            "--success": "#16A34A",
            "--success-tint": "#ECF8F2",
            "--warning": "#B45309",
            "--warning-tint": "#FEF3C7",
            "--danger": "#DC2626",
            "--danger-tint": "#FEE2E2",
        ]
    }

    static func sfSymbol(for icon: String?) -> String {
        switch (icon ?? "").lowercased() {
        case "sparkles", "sparkle": return "sparkles"
        case "bar-chart", "bar-chart-2", "chart", "analytics": return "chart.bar.xaxis"
        case "video", "film", "clapperboard": return "film"
        case "message", "messages", "comments": return "bubble.left.and.bubble.right"
        case "calendar", "clock": return "calendar.badge.clock"
        case "globe", "compass": return "globe"
        case "bot", "cpu": return "cpu"
        case "flame", "trending-up": return "flame"
        default: return "square.grid.2x2.fill"
        }
    }
}

/// Bind asset replies to the descriptor previously loaded over this connection, including forwarded calls.
struct WorkspaceAssetPolicy {
    private var versions: [String: [String: String]] = [:]

    mutating func check(_ result: Any, method: String, params: [String: JSONValue], hostId: String) throws {
        let forwarded = method == "mobile.peers.call"
        let target = forwarded ? params["hostId"]?.string : hostId
        let action = forwarded ? params["method"]?.string : method
        let args = forwarded ? params["params"]?.object : params
        if let list = result as? WorkspaceAppsListResponse, action == "workspaceApps.list", let target {
            versions[target] = Dictionary(list.apps.filter(\.enabled).map { ($0.id, $0.version) }, uniquingKeysWith: { _, last in last })
        }
        guard let asset = result as? WorkspaceAppAsset else { return }
        guard action == "workspaceApps.readAsset", let target, let plugin = args?["pluginId"]?.string,
              let version = versions[target]?[plugin], let path = args?["path"]?.string,
              WorkspaceAppHostProtocol.verifyAsset(asset, expectedPluginId: plugin, expectedVersion: version, expectedPath: path) != nil
        else { throw RemoteError(code: "invalid_asset", message: "插件资源校验失败，请刷新插件列表") }
    }
}

/// Session-scoped in-memory cache for static workspace app UI assets keyed by host + plugin + version + path.
@MainActor
final class WorkspaceAppAssetCache {
    static let shared = WorkspaceAppAssetCache()

    private struct Key: Hashable {
        let hostId: String
        let pluginId: String
        let version: String
        let path: String
    }

    private var entries: [Key: (data: Data, mimeType: String)] = [:]
    private var order: [Key] = []
    private let maxEntries = 96
    private let maxBytes = 24 * 1024 * 1024
    private var totalBytes = 0

    private func remove(_ key: Key) {
        if let old = entries.removeValue(forKey: key) {
            totalBytes -= old.data.count
            order.removeAll { $0 == key }
        }
    }

    func get(hostId: String, pluginId: String, version: String, path: String) -> (data: Data, mimeType: String)? {
        let key = Key(hostId: hostId, pluginId: pluginId, version: version, path: path)
        guard let entry = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry
    }

    func put(hostId: String, pluginId: String, version: String, path: String, data: Data, mimeType: String) {
        guard data.count <= maxBytes else { return }
        let key = Key(hostId: hostId, pluginId: pluginId, version: version, path: path)
        remove(key)
        while order.count >= maxEntries || totalBytes + data.count > maxBytes { remove(order[0]) }
        entries[key] = (data, mimeType)
        order.append(key)
        totalBytes += data.count
    }

    func invalidate(hostId: String, pluginId: String) {
        for key in order where key.hostId == hostId && key.pluginId == pluginId { remove(key) }
    }
}
