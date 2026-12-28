import Foundation

/// One clock per physical route. RPCs carry a local read barrier because older
/// hosts omit seq from getSession and updateSession responses.
struct SessionEventReducer {
    enum Projection: Hashable { case detail, digest, deleted }
    struct Ticket: Equatable {
        fileprivate let generation: UUID
        fileprivate let revision: Int
    }
    private struct Version {
        var seq = 0
        var revision = 0
        var projections: Set<Projection> = []
        var deleted: Bool { projections.contains(.deleted) }
    }
    private var generation = UUID()
    private var revision = 0
    private var epoch: String?
    private var retired: [String] = []
    private var versions: [String: Version] = [:]
    private var tombstones: [String] = []
    private var floor = 0
    private var globalDigestCursor = 0
    private var detailCursor: [String: Int] = [:]
    private var snapshotRevision = 0
    private let limit: Int
    var ticket: Ticket { Ticket(generation: generation, revision: revision) }
    var deletionCount: Int { tombstones.count }
    var currentEpoch: String? { epoch }

    // Live digests may be throttled and delivered out of order across sessions.
    // Only a complete list snapshot or a validated global page covers a prefix.
    func cursor(for id: String? = nil) -> (epoch: String, seq: Int)? {
        guard let epoch, !epoch.isEmpty else { return nil }
        let seq = id.map { detailCursor[$0] ?? 0 } ?? globalDigestCursor
        return seq > 0 ? (epoch, seq) : nil
    }

    mutating func invalidateReads() { generation = UUID() }

    func acceptsPage(_ request: Ticket, epoch incoming: String, through: Int, latest: Int, id: String?) -> Bool {
        guard sameGeneration(request), request.revision >= max(floor, snapshotRevision),
              !incoming.isEmpty, epoch == nil || incoming == epoch,
              through >= (cursor(for: id)?.seq ?? 0) else { return false }
        guard let id else { return true }
        return current(request, id: id) && latest >= (versions[id]?.seq ?? 0)
    }

    mutating func alignCursor(epoch nextEpoch: String?, seq: Int, id: String? = nil) {
        guard advanceEpoch(nextEpoch), seq >= 0 else { return }
        revision += 1
        if let id {
            detailCursor[id] = max(seq, detailCursor[id] ?? 0)
            // The page can cover unrelated sessions after the last detail. Do not mask their digests.
            versions[id, default: Version()].revision = revision
        } else {
            globalDigestCursor = max(globalDigestCursor, seq)
            snapshotRevision = revision
        }
    }

    /// 按主机当前权威待处理审批/问题集合对账本地会话：
    /// 已在其它设备处理的 pending 卡片立刻转为 resolved，不再允许误点；未变化时原样返回避免 UI 抖动。
    static func reconcileApprovals(
        in detail: SessionDetail,
        pendingPermissionIds: Set<String>,
        pendingQuestionIds: Set<String>
    ) -> SessionDetail {
        var changed = false
        var updatedEntries = detail.entries
        for i in updatedEntries.indices {
            let entry = updatedEntries[i]
            guard entry.status == "pending" else { continue }
            if entry.kind == .permission && !pendingPermissionIds.contains(entry.id) {
                updatedEntries[i].status = "resolved"
                changed = true
            } else if entry.kind == .question && !pendingQuestionIds.contains(entry.id) {
                updatedEntries[i].status = "resolved"
                changed = true
            }
        }
        guard changed else { return detail }
        var copy = detail
        copy.entries = updatedEntries
        return copy
    }

    init(tombstoneLimit: Int = 256) { limit = max(1, tombstoneLimit) }

    private mutating func advanceEpoch(_ next: String?) -> Bool {
        guard let next, !next.isEmpty, next != epoch else { return true }
        guard !retired.contains(next) else { return false }
        if let epoch {
            retired = Array((retired + [epoch]).suffix(8))
            versions.removeAll()
            detailCursor.removeAll()
            tombstones.removeAll()
            generation = UUID()
            floor = 0
            snapshotRevision = 0
            globalDigestCursor = 0
        }
        epoch = next
        return true
    }

    func sameGeneration(_ request: Ticket) -> Bool { request.generation == generation }

    func current(_ request: Ticket, id: String) -> Bool {
        request.generation == generation && request.revision >= max(floor, snapshotRevision) &&
        (versions[id]?.revision ?? 0) <= request.revision && versions[id]?.deleted != true
    }

    mutating func acceptRPC(_ request: Ticket, id: String) -> Bool {
        guard current(request, id: id) else { return false }
        revision += 1
        versions[id, default: Version()].revision = revision
        return true
    }

    mutating func accept(_ kind: Projection, id: String, epoch: String?, seq: Int?) -> Bool {
        guard advanceEpoch(epoch) else { return false }
        var v = versions[id] ?? Version()
        let number = seq ?? 0
        if number > 0 {
            if kind == .detail {
                guard number > (detailCursor[id] ?? 0), !v.deleted,
                      versions[id] != nil || number >= globalDigestCursor else { return false }
                detailCursor[id] = number
            } else {
                guard number >= v.seq, number >= globalDigestCursor || versions[id] != nil else { return false }
                if number == v.seq && (v.deleted || v.projections.contains(kind)) { return false }
            }
        } else if v.deleted { return false }
        if v.deleted { tombstones.removeAll { $0 == id } }
        if number > v.seq || number == 0 { v.projections.removeAll() }
        v.seq = max(v.seq, number)
        revision += 1
        v.revision = revision
        if number == v.seq || number == 0 { v.projections.insert(kind) }
        versions[id] = v
        if kind == .deleted {
            detailCursor[id] = nil
            tombstones.append(id)
            if tombstones.count > limit {
                let evicted = tombstones.removeFirst()
                floor = max(floor, versions.removeValue(forKey: evicted)?.revision ?? 0)
            }
        }
        return true
    }

    /// A deferred body may still fill the detail cache, but cannot synthesize
    /// an older digest over a server digest or a newer snapshot.
    func hasDigest(id: String, seq: Int?, bufferedAt: Ticket? = nil) -> Bool {
        guard let version = versions[id] else { return false }
        if let bufferedAt, version.revision > bufferedAt.revision || snapshotRevision > bufferedAt.revision { return true }
        guard let seq, seq > 0 else { return false }
        return version.seq > seq || (version.seq == seq && version.projections.contains(.digest))
    }

    mutating func merge(_ snapshot: MobileSessionsResponse, since request: Ticket, existing: [SessionDigest]) -> [SessionDigest]? {
        let seq = snapshot.seq ?? 0
        guard request.generation == generation, request.revision >= floor,
              request.revision >= snapshotRevision || seq > globalDigestCursor else { return nil }
        if let incoming = snapshot.epoch, let epoch, incoming != epoch, request.revision < revision { return nil }
        guard advanceEpoch(snapshot.epoch), seq == 0 || seq >= globalDigestCursor else { return nil }
        var rows = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let incoming = Set(snapshot.sessions.map(\.id))
        func newer(_ id: String) -> Bool {
            guard let v = versions[id] else { return false }
            return (seq > 0 && v.seq > seq) || (v.revision > request.revision && (seq == 0 || v.seq == 0 || v.seq >= seq))
        }
        for row in snapshot.sessions where !newer(row.id) {
            guard versions[row.id]?.deleted != true else { continue }
            rows[row.id] = row
            var version = versions[row.id] ?? Version()
            if seq > version.seq {
                version.seq = seq
                version.projections.removeAll()
            }
            if seq > 0 { version.projections.insert(.digest) }
            versions[row.id] = version
        }
        for id in Array(rows.keys) where !incoming.contains(id) && !newer(id) {
            rows[id] = nil
            _ = accept(.deleted, id: id, epoch: nil, seq: seq)
        }
        globalDigestCursor = max(globalDigestCursor, seq)
        revision += 1
        snapshotRevision = revision
        return rows.values.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }
}
