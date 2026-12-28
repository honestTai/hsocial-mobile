import Foundation
import Observation

private extension JSONValue {
    var estimatedBytes: Int {
        switch self {
        case .string(let text): return 24 + text.utf8.count
        case .array(let values): return values.reduce(32) { $0 + $1.estimatedBytes }
        case .object(let map): return map.reduce(64) { $0 + $1.key.utf8.count + 32 + $1.value.estimatedBytes }
        default: return 16
        }
    }
}

extension SessionDetail {
    var estimatedBytes: Int {
        var size = 512 + entries.count * MemoryLayout<SessionEntry>.stride
        for entry in entries {
            size += entry.text?.utf8.count ?? 0
            size += entry.output?.utf8.count ?? 0
            size += entry.command?.utf8.count ?? 0
            size += entry.message?.utf8.count ?? 0
            size += entry.answers?.values.reduce(0) { $0 + $1.estimatedBytes } ?? 0
            for question in entry.questions ?? [] {
                size += question.prompt?.utf8.count ?? 0
                size += question.choices.reduce(0) { $0 + $1.label.utf8.count + ($1.description?.utf8.count ?? 0) }
            }
        }
        size += queuedPrompts?.reduce(0) { $0 + $1.text.utf8.count } ?? 0
        size += artifacts?.reduce(0) { $0 + $1.title.utf8.count + $1.relPath.utf8.count } ?? 0
        size += plan?.estimatedBytes ?? 0
        size += usage?.estimatedBytes ?? 0
        return size
    }
}

/// One pair of budgets per app, including peers reached through different hubs.
@MainActor final class SessionDetailCache {
    struct Key: Hashable {
        let hub: String
        let peer: String?
        let id: String
    }
    @Observable final class Bucket {
        var direct: [String: SessionDetail] = [:]
        var peers: [String: [String: SessionDetail]] = [:]
    }
    private var buckets: [String: Bucket] = [:]
    private var pinned = Set<Key>()
    private var budgets: [BoundedLRU<Key, Bool>]

    init(limit: Int = 20, budget: Int = 16 * 1024 * 1024) {
        budgets = Array(repeating: BoundedLRU(limit: limit, budget: budget), count: 2)
    }

    func bucket(_ hub: String) -> Bucket {
        if let existing = buckets[hub] { return existing }
        let bucket = Bucket()
        buckets[hub] = bucket
        return bucket
    }

    func pin(hub: String, direct: String?, peerKey: String?) {
        pinned = pinned.filter { $0.hub != hub }
        if let direct { pinned.insert(Key(hub: hub, peer: nil, id: direct)) }
        if let parts = peerKey?.split(separator: ":", maxSplits: 1), parts.count == 2 {
            pinned.insert(Key(hub: hub, peer: String(parts[0]), id: String(parts[1])))
        }
        trim()
    }

    func get(_ key: Key) -> SessionDetail? {
        _ = budgets[key.peer == nil ? 0 : 1].get(key)
        if let peer = key.peer { return bucket(key.hub).peers[peer]?[key.id] }
        return bucket(key.hub).direct[key.id]
    }

    func put(_ detail: SessionDetail, for key: Key) {
        let index = key.peer == nil ? 0 : 1
        let before = budgets[index].keys
        budgets[index].put(true, for: key, cost: detail.estimatedBytes, protecting: pinned)
        clearEvicted(before, index: index)
        guard budgets[index].keys.contains(key) else { return }
        if let peer = key.peer { bucket(key.hub).peers[peer, default: [:]][key.id] = detail }
        else { bucket(key.hub).direct[key.id] = detail }
    }

    func remove(_ key: Key) {
        budgets[key.peer == nil ? 0 : 1].remove(key)
        if let peer = key.peer {
            let slot = buckets[key.hub]
            slot?.peers[peer]?[key.id] = nil
            if slot?.peers[peer]?.isEmpty == true { slot?.peers[peer] = nil }
        } else { buckets[key.hub]?.direct[key.id] = nil }
    }

    func drop(hub: String, peer: String? = nil) {
        let matches: (Key) -> Bool = { $0.hub == hub && (peer == nil || $0.peer == peer) }
        pinned = pinned.filter { !matches($0) }
        for key in budgets.flatMap(\.keys).filter(matches) { remove(key) }
        if peer == nil { buckets[hub] = nil }
    }

    func trim(purge: Bool = false) {
        for i in budgets.indices {
            let before = budgets[i].keys
            budgets[i].trim(protecting: pinned, purge: purge)
            clearEvicted(before, index: i)
        }
    }

    private func clearEvicted(_ previous: [Key], index: Int) {
        let survivors = Set(budgets[index].keys)
        for key in previous where !survivors.contains(key) { remove(key) }
    }
}
