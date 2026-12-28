/// Small caches (20–24 entries). A linear recency list avoids retained nodes
/// and makes eviction with pinned keys deterministic.
struct BoundedLRU<Key: Hashable, Value> {
    let limit: Int
    let budget: Int
    private var values: [Key: (value: Value, cost: Int)] = [:]
    private var order: [Key] = []
    private(set) var cost = 0
    var count: Int { values.count }
    var keys: [Key] { order }

    init(limit: Int, budget: Int) {
        self.limit = limit
        self.budget = budget
    }

    mutating func get(_ key: Key) -> Value? {
        guard let entry = values[key] else { return nil }
        if order.last != key {
            order.removeAll { $0 == key }
            order.append(key)
        }
        return entry.value
    }

    mutating func remove(_ key: Key) {
        guard let value = values.removeValue(forKey: key) else { return }
        cost -= value.cost
        order.removeAll { $0 == key }
    }

    mutating func put(_ value: Value, for key: Key, cost bytes: Int, protecting pinned: Set<Key> = []) {
        remove(key)
        values[key] = (value, max(0, bytes))
        order.append(key)
        cost += max(0, bytes)
        trim(protecting: pinned)
    }

    mutating func trim(protecting pinned: Set<Key>, purge: Bool = false) {
        while purge || count > limit || cost > budget {
            guard let victim = order.first(where: { !pinned.contains($0) }) else { break }
            remove(victim)
        }
    }
}
