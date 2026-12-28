import Observation

@MainActor @Observable final class FileCatalogStore {
    @Observable final class Slice {
        var items: [AggregatedFileItem] = []
    }
    private var slices: [String: Slice] = [:]
    private(set) var all: [AggregatedFileItem] = []
    func files(_ host: String) -> [AggregatedFileItem] { slices[host]?.items ?? [] }

    func update(_ routes: [ControlTarget], runtimes: [HostRuntime], changedHub: String?) {
        var dirty = false
        if changedHub == nil {
            let live = Set(routes.map(\.hostId))
            for id in slices.keys.filter({ !live.contains($0) }) { slices[id] = nil; dirty = true }
        }
        for route in routes {
            let hub = route.viaHostId ?? route.hostId
            guard changedHub == nil || hub == changedHub,
                  let rt = runtimes.first(where: { $0.id == hub }) else { continue }
            let source = route.isProxied ? rt.peerFiles[route.hostId] ?? [] : rt.files
            let slice = slices[route.hostId] ?? Slice()
            if slices[route.hostId] == nil { slices[route.hostId] = slice }
            let next = source.map {
                AggregatedFileItem(hostId: route.hostId, viaHostId: route.viaHostId, viaHostName: route.viaHostName,
                                   hostName: route.name, hostPlatform: route.platform, file: $0)
            }.sorted { $0.file.updatedAt > $1.file.updatedAt }
            if slice.items != next { slice.items = next; dirty = true }
        }
        if dirty { all = routes.flatMap { files($0.hostId) }.sorted { $0.file.updatedAt > $1.file.updatedAt } }
    }
}
