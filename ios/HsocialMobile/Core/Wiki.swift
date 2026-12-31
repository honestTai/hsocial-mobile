import Foundation

/// Older bridges omit optional metadata or send a value of an obsolete type.
@propertyWrapper struct WikiOptional<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var wrappedValue: Value?
    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = try? Value(from: decoder) }
    func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

private extension KeyedDecodingContainer {
    func decode<T>(_ type: WikiOptional<T>.Type, forKey key: Key) throws -> WikiOptional<T> {
        WikiOptional(wrappedValue: try? decodeIfPresent(T.self, forKey: key))
    }
}

private extension KeyedEncodingContainer {
    mutating func encode<T>(_ value: WikiOptional<T>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue, forKey: key)
    }
}

struct WikiVaultSummary: Codable, Sendable, Equatable, Identifiable {
    let id, kind, name: String
    @WikiOptional var projectId: String? = nil
    let pageCount, rawCount: Int
    let exists: Bool
}

struct WikiPageSummary: Codable, Sendable, Equatable, Identifiable {
    var id: String { slug }
    let slug, title, path: String
    let tags: [String]
    let updatedAt, excerpt: String
    let links: [String]
    let backlinkCount: Int
    @WikiOptional var sessionId: String? = nil
    @WikiOptional var agentId: String? = nil
}

struct WikiHeadingItem: Codable, Sendable, Equatable, Identifiable {
    let level: Int
    let text, id: String
}
struct WikiLinkItem: Codable, Sendable, Equatable {
    let slug, label: String
    let exists: Bool
}
struct WikiBacklinkItem: Codable, Sendable, Equatable {
    let slug, title, excerpt: String
}
struct WikiPageDetail: Codable, Sendable, Equatable {
    let vaultId, slug, title, path, content, body: String
    let tags, sources: [String]
    let updatedAt: String
    @WikiOptional var version: String? = nil
    @WikiOptional var redacted: Bool? = nil
    @WikiOptional var sessionId: String? = nil
    @WikiOptional var agentId: String? = nil
    let headings: [WikiHeadingItem]
    let links: [WikiLinkItem]
    let backlinks: [WikiBacklinkItem]
}
struct WikiSearchResult: Codable, Sendable, Equatable, Identifiable {
    var id: String { "\(vaultId)/\(slug)" }
    let vaultId, vaultName, slug, title: String
    let tags: [String]
    let snippet: String
    let score: Double
    let updatedAt: String
}
struct WikiGraphNode: Codable, Sendable, Equatable, Identifiable {
    let id, title: String
    let tags: [String]
    let degree: Int
    @WikiOptional var missing: Bool? = nil
}
struct WikiGraphEdge: Codable, Sendable, Hashable {
    let source, target: String
}
struct WikiGraphData: Codable, Sendable, Equatable {
    let vaultId: String
    let nodes: [WikiGraphNode]
    let edges: [WikiGraphEdge]
}
struct WikiRawItem: Codable, Sendable, Equatable, Identifiable {
    var id: String { relPath }
    let name, relPath: String
    let size: Int
    let updatedAt: String
    @WikiOptional var ext: String? = nil
}
struct WikiRawReadResp: Codable, Sendable, Equatable {
    let vaultId, name, content: String
    @WikiOptional var redacted: Bool? = nil
}
struct WikiVaultsResp: Codable, Sendable, Equatable { let vaults: [WikiVaultSummary] }
struct WikiTagCount: Codable, Sendable, Equatable {
    let tag: String
    let count: Int
}
struct WikiPagesResp: Codable, Sendable, Equatable {
    @WikiOptional var vaultId: String? = nil
    let pages: [WikiPageSummary]
    @WikiOptional var tags: [WikiTagCount]? = nil
}
struct WikiPageResp: Codable, Sendable, Equatable {
    let page: WikiPageDetail
    @WikiOptional var created: Bool? = nil
}
struct WikiSearchResp: Codable, Sendable, Equatable {
    @WikiOptional var query: String? = nil
    let results: [WikiSearchResult]
}
struct WikiRawListResp: Codable, Sendable, Equatable {
    @WikiOptional var vaultId: String? = nil
    let items: [WikiRawItem]
}
struct WikiDeleteResp: Codable, Sendable, Equatable {
    let ok: Bool
    @WikiOptional var slug: String? = nil
}
struct WikiIngestRawResp: Codable, Sendable, Equatable { let item: WikiRawItem }

@MainActor struct WikiClient {
    let rpc: TargetRPC
    init(rpc: TargetRPC) { self.rpc = rpc }
    init(model: AppModel, hostId: String, viaHostId: String? = nil) {
        rpc = TargetRPC(model: model, hostId: hostId, viaHostId: viaHostId)
    }
    func listVaults() async throws -> WikiVaultsResp { try await rpc.call("wiki.listVaults") }
    func listPages(vaultId: String, tag: String? = nil, query: String? = nil) async throws -> WikiPagesResp {
        try await rpc.call("wiki.listPages", ["vaultId": .string(vaultId), "tag": tag.map(JSONValue.string),
                                              "query": query.map(JSONValue.string)])
    }
    func readPage(vaultId: String, slug: String) async throws -> WikiPageResp {
        try await rpc.call("wiki.readPage", ["vaultId": .string(vaultId), "slug": .string(slug)])
    }
    func search(query: String, vaultId: String? = nil, limit: Int = 20) async throws -> WikiSearchResp {
        try await rpc.call("wiki.search", ["query": .string(query), "vaultId": vaultId.map(JSONValue.string), "limit": .from(limit)])
    }
    func graph(vaultId: String) async throws -> WikiGraphData {
        try await rpc.call("wiki.graph", ["vaultId": .string(vaultId)])
    }
    func listRaw(vaultId: String) async throws -> WikiRawListResp {
        try await rpc.call("wiki.listRaw", ["vaultId": .string(vaultId)])
    }
    func readRaw(vaultId: String, name: String) async throws -> WikiRawReadResp {
        try await rpc.call("wiki.readRaw", ["vaultId": .string(vaultId), "name": .string(name)])
    }
    func savePage(vaultId: String, slug: String? = nil, title: String, body: String, tags: [String]? = nil,
                  sources: [String]? = nil, mode: String? = nil, expectedVersion: String? = nil) async throws -> WikiPageResp {
        try await rpc.call("wiki.savePage", ["vaultId": .string(vaultId), "slug": slug.map(JSONValue.string),
            "title": .string(title), "body": .string(body), "tags": tags.map(JSONValue.from), "sources": sources.map(JSONValue.from),
            "mode": mode.map(JSONValue.string), "expectedVersion": expectedVersion.map(JSONValue.string)])
    }
    func deletePage(vaultId: String, slug: String, confirmed: Bool, expectedVersion: String? = nil) async throws -> WikiDeleteResp {
        try TargetRPC.requireConfirmation(confirmed)
        return try await rpc.call("wiki.deletePage", ["vaultId": .string(vaultId), "slug": .string(slug),
            "confirmed": true, "expectedVersion": expectedVersion.map(JSONValue.string)])
    }
    func ingestRaw(vaultId: String, name: String, content: String) async throws -> WikiIngestRawResp {
        try await rpc.call("wiki.ingestRaw", ["vaultId": .string(vaultId), "name": .string(name), "content": .string(content)])
    }
}

enum WikiReferenceFormatter {
    static func formatReference(vaultId: String, slug: String, title: String, excerptOrBody: String,
                                vaultName: String? = nil) -> String {
        let name = vaultName ?? (vaultId == "global" ? "全局库" : vaultId.hasPrefix("project:") ? "项目库" : vaultId)
        let body = excerptOrBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = body.utf16.count > 2400 ? String(decoding: body.utf16.prefix(2400), as: UTF16.self) + "\n…" : body
        return "[Wiki · \(name) (\(vaultId)) / \(title) (\(slug))]\n\(clipped)"
    }
}

enum WikiQuickTrigger {
    /// nil means no trigger. The empty string opens the recent pages list.
    static func detect(in text: String) -> String? {
        guard let range = text.range(of: #"(?i)(?:^|\s)@wiki(?:\s[^\n]*)?\z"#, options: .regularExpression),
              let trigger = text[range].firstIndex(of: "@") else { return nil }
        return String(text[trigger...].dropFirst(6))
    }
}

// MARK: - Force-directed graph (world coordinates, time in seconds)

struct WikiSimNode: Sendable, Equatable, Identifiable {
    let id, title: String
    let tags: [String]
    let degree: Int
    let missing: Bool
    var x, y: Double
    var vx = 0.0, vy = 0.0
    var pinned = false
    var radius: Double { missing ? 5.4 : max(5.8, min(13.5, 5.6 + sqrt(Double(max(0, degree))) * 1.95)) }
}

struct WikiSimEdge: Sendable, Equatable {
    let source, target: String
    let bidirectional: Bool
    let curveSign: Double
}

struct WikiGraphSimulation: Sendable {
    private(set) var nodes: [WikiSimNode] = []
    private(set) var edges: [WikiSimEdge] = []
    private(set) var alpha = 1.0
    private var index: [String: Int] = [:]
    private var neighbors: [Set<Int>] = []
    private var springs: [(Int, Int)] = []
    private let spacing: Double
    private struct Cell: Hashable { let x, y: Int }

    init(graph: WikiGraphData) {
        spacing = max(78, min(118, 122 - sqrt(Double(graph.nodes.count)) * 4.5))
        let sorted = graph.nodes.sorted { $0.degree == $1.degree ? $0.id < $1.id : $0.degree > $1.degree }
        for node in sorted where index[node.id] == nil {
            let i = nodes.count
            index[node.id] = i
            let angle = Double(i) * .pi * (3 - sqrt(5))
            let r = i == 0 ? 0 : spacing * 0.8 * sqrt(Double(i) + 0.6)
            nodes.append(WikiSimNode(id: node.id, title: node.title, tags: node.tags, degree: node.degree,
                                     missing: node.missing == true, x: cos(angle) * r, y: sin(angle) * r))
            neighbors.append([])
        }
        let pairs = Set(graph.edges)
        var seen = Set<WikiGraphEdge>()
        for edge in graph.edges where seen.insert(edge).inserted {
            guard let a = index[edge.source], let b = index[edge.target], a != b else { continue }
            neighbors[a].insert(b)
            neighbors[b].insert(a)
            springs.append((a, b))
            let both = pairs.contains(.init(source: edge.target, target: edge.source))
            // Reversing endpoints also reverses the normal of the Bezier curve.
            edges.append(.init(source: edge.source, target: edge.target, bidirectional: both,
                               curveSign: both || a < b ? 1 : -1))
        }
    }

    mutating func step(dt: Double) {
        guard dt.isFinite, dt > 0, !nodes.isEmpty, alpha > 0 else { return }
        let frames = min(0.04, max(0.004, dt)) * 60
        let steps = Int(ceil(frames))
        for _ in 0..<steps { integrate(frames / Double(steps)) }
    }

    private mutating func integrate(_ h: Double) {
        alpha *= pow(0.974, h)
        if alpha < 0.002 {
            alpha = 0
            for i in nodes.indices { nodes[i].vx = 0; nodes[i].vy = 0 }
            return
        }
        let cutoff = max(340, spacing * 3.4)
        var grid: [Cell: [Int]] = [:]
        for i in nodes.indices {
            if nodes.count <= 90 {
                for j in 0..<i { repel(i, j, cutoff: cutoff, h: h) }
            } else {
                let x = Int(floor(nodes[i].x / cutoff)), y = Int(floor(nodes[i].y / cutoff))
                for dx in -1...1 {
                    for dy in -1...1 {
                        for j in grid[Cell(x: x + dx, y: y + dy)] ?? [] { repel(i, j, cutoff: cutoff, h: h) }
                    }
                }
                grid[Cell(x: x, y: y), default: []].append(i)
            }
        }
        for (i, j) in springs {
            let dx = nodes[j].x - nodes[i].x, dy = nodes[j].y - nodes[i].y
            let distance = max(0.01, hypot(dx, dy))
            let rest = spacing + 1.15 * (nodes[i].radius + nodes[j].radius)
            let f = (distance - rest) * 0.044 * alpha * h / distance
            impulse(i, j, dx * f, dy * f)
        }
        let damping = pow(0.84, h)
        for i in nodes.indices where !nodes[i].pinned {
            var n = nodes[i]
            let gravity = 0.026 * (1 + Double(min(8, max(0, n.degree))) * 0.06) * alpha * h
            n.vx = (n.vx - n.x * gravity) * damping
            n.vy = (n.vy - n.y * gravity) * damping
            let scale = 28 / max(28, hypot(n.vx, n.vy))
            n.vx *= scale; n.vy *= scale
            n.x += n.vx * h; n.y += n.vy * h
            nodes[i] = n
        }
    }

    private mutating func impulse(_ i: Int, _ j: Int, _ dx: Double, _ dy: Double) {
        if !nodes[i].pinned { nodes[i].vx += dx; nodes[i].vy += dy }
        if !nodes[j].pinned { nodes[j].vx -= dx; nodes[j].vy -= dy }
    }

    private mutating func repel(_ i: Int, _ j: Int, cutoff: Double, h: Double) {
        var dx = nodes[i].x - nodes[j].x, dy = nodes[i].y - nodes[j].y
        if dx * dx + dy * dy > cutoff * cutoff { return }
        if abs(dx) + abs(dy) < 0.1 { dx = 0.185; dy = 0.41 }
        let distance = hypot(dx, dy)
        let gap = nodes[i].radius + nodes[j].radius + spacing * 0.48
        let repulsion = min(22, spacing * spacing * 1.15 / (distance * distance + 120))
        let f = (repulsion + max(0, 1 - distance / gap) * 3.6) * alpha * h / distance
        impulse(i, j, dx * f, dy * f)
    }

    mutating func relax(steps: Int = 120) {
        for _ in 0..<max(0, steps) {
            if alpha == 0 || nodes.isEmpty { break }
            step(dt: 1 / 60)
        }
    }
    mutating func reheat() { alpha = 1 }
    mutating func beginDrag(nodeId: String) {
        guard let i = index[nodeId] else { return }
        nodes[i].pinned = true
        nodes[i].vx = 0; nodes[i].vy = 0
        reheat()
    }
    mutating func moveDrag(nodeId: String, x: Double, y: Double) {
        guard let i = index[nodeId], nodes[i].pinned, x.isFinite, y.isFinite,
              abs(x) <= 1e7, abs(y) <= 1e7 else { return }
        let dx = x - nodes[i].x, dy = y - nodes[i].y
        nodes[i].x = x; nodes[i].y = y
        let first = neighbors[i]
        var second = Set<Int>()
        for j in first { second.formUnion(neighbors[j]) }
        second.subtract(first)
        second.remove(i)
        for (group, weight) in [(first, 0.28), (second, 0.08)] {
            for j in group where !nodes[j].pinned {
                nodes[j].x += dx * weight; nodes[j].y += dy * weight
            }
        }
        reheat()
    }
    mutating func endDrag(nodeId: String) {
        guard let i = index[nodeId] else { return }
        nodes[i].pinned = false
        reheat()
    }
    func bounds() -> CGRect {
        guard !nodes.isEmpty else { return .zero }
        return nodes.reduce(CGRect.null) { rect, n in
            let r = n.radius + 26
            return rect.union(CGRect(x: n.x - r, y: n.y - r, width: 2 * r, height: 2 * r))
        }
    }
}
