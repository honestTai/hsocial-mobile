import Foundation

struct FileRequest: Hashable {
    let hostId: String
    let viaHostId: String?
    let target: String
    let original: Bool
    var sessionId: String? = nil
    var worktreePath: String? = nil
    var projectId: String? = nil
}

extension Dictionary where Key == String, Value == JSONValue {
    mutating func setFileScope(sessionId: String?, worktreePath: String?, projectId: String?) {
        self["sessionId"] = sessionId.map(JSONValue.string)
        self["worktreePath"] = worktreePath.map(JSONValue.string)
        self["projectId"] = projectId.map(JSONValue.string)
    }
}

typealias FilePayloadCache = BoundedLRU<FileRequest, (revision: Double?, payload: RemoteFilePayload)>

extension RemoteFilePayload {
    var estimatedBytes: Int {
        var bytes = 512 + (text?.utf8.count ?? 0) + (base64?.utf8.count ?? 0)
        for sheet in sheets ?? [] {
            for row in sheet.rows {
                bytes += 32 + row.reduce(0) { $0 + 24 + $1.utf8.count }
            }
        }
        for slide in slides ?? [] {
            bytes += 64 + slide.title.utf8.count + (slide.notes?.utf8.count ?? 0)
            bytes += slide.bullets.reduce(0) { $0 + 24 + $1.utf8.count }
        }
        return bytes
    }
}

@MainActor final class FileRepository {
    private struct Flight: Hashable { let key: FileRequest; let force: Bool; let revision: Double? }
    private let requests = RequestCoalescer<Flight, RemoteFilePayload>()
    private var cache: FilePayloadCache
    private var latest: [FileRequest: UUID] = [:]

    init(limit: Int = 24, budget: Int = 24 * 1024 * 1024) {
        cache = FilePayloadCache(limit: limit, budget: budget)
    }

    func read(_ key: FileRequest, force: Bool, revision: Double? = nil, fetch: @escaping @MainActor () async throws -> RemoteFilePayload) async throws -> RemoteFilePayload {
        if !force, let value = cache.get(key), revision == nil || revision == value.revision { return value.payload }
        return try await requests.run(Flight(key: key, force: force, revision: revision)) { [self] in
            let id = UUID()
            latest[key] = id
            defer { if latest[key] == id { latest[key] = nil } }
            let payload = try await fetch()
            try Task.checkCancellation()
            if latest[key] == id { cache.put((revision, payload), for: key, cost: payload.estimatedBytes) }
            return payload
        }
    }

    func invalidate(hostId: String? = nil) {
        func matches(_ key: FileRequest) -> Bool {
            hostId == nil || key.hostId == hostId || key.viaHostId == hostId
        }
        requests.cancel { matches($0.key) }
        for key in cache.keys where matches(key) { cache.remove(key) }
        for key in latest.keys.filter(matches) { latest[key] = nil }
    }
}
