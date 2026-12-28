import Foundation

@MainActor final class RequestCoalescer<Key: Hashable, Value> {
    private var flights: [Key: (id: UUID, task: Task<Value, Error>)] = [:]

    func run(_ key: Key, operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        if let flight = flights[key] { return try await flight.task.value }
        let id = UUID()
        let task = Task { @MainActor in
            defer { if flights[key]?.id == id { flights[key] = nil } }
            try Task.checkCancellation()
            let value = try await operation()
            try Task.checkCancellation()
            return value
        }
        flights[key] = (id, task)
        return try await task.value
    }

    func cancel(where matches: (Key) -> Bool) {
        for key in flights.keys.filter(matches) { flights.removeValue(forKey: key)?.task.cancel() }
    }
}

/// Shared across bootstrap, user refresh and completion events on every route.
@MainActor final class RequestLimiter {
    private var available: Int
    private var queue: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { precondition(limit > 0); available = limit }

    func run<T>(_ operation: @MainActor () async throws -> T) async throws -> T {
        if available > 0 { available -= 1 }
        else { await withCheckedContinuation { queue.append($0) } }
        defer {
            if queue.isEmpty { available += 1 } else { queue.removeFirst().resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}
