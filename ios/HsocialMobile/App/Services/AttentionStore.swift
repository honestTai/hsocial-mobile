import Observation

@MainActor @Observable final class AttentionStore {
    private(set) var items: [NeedsYouItem] = []
    private(set) var bots: [HostedBotItem] = []
    private(set) var drafts: [HostedDraftItem] = []
    @ObservationIgnored private var pending: [String: [NeedsYouItem]] = [:]
    @ObservationIgnored private var assistants: [String: [HostedBotItem]] = [:]
    @ObservationIgnored private var approvals: [String: [HostedDraftItem]] = [:]

    func updatePending(_ routes: [ControlTarget], runtimes: [HostRuntime], changedHub: String?) {
        if changedHub == nil { pending.removeAll() }
        let active = Set(routes.map(\.id))
        for rt in runtimes where changedHub == nil || changedHub == rt.id {
            pending[rt.id] = rt.pendingItems.filter { item in
                active.contains(item.viaHostId.map { "\($0)->\(item.hostId)" } ?? item.hostId)
            }
        }
        var seen = Set<String>()
        let next = runtimes.flatMap { pending[$0.id] ?? [] }.filter { seen.insert($0.id).inserted }
            .sorted { $0.permission.at > $1.permission.at }
        if next != items { items = next }
    }

    func updateBots(_ routes: [ControlTarget], runtimes: [HostRuntime], changedHub: String?) {
        if changedHub == nil { assistants.removeAll(); approvals.removeAll() }
        for t in routes where t.hostsAssistants {
            let hub = t.viaHostId ?? t.hostId
            guard changedHub == nil || changedHub == hub, let rt = runtimes.first(where: { $0.id == hub }) else { continue }
            let snapshot = t.isProxied ? rt.peerBots[t.hostId] : rt.botsSnapshot
            assistants[t.id] = snapshot?.bots.map {
                HostedBotItem(hostId: t.hostId, viaHostId: t.viaHostId, viaHostName: t.viaHostName,
                              hostName: t.name, hostPlatform: t.platform, bot: $0)
            }
            approvals[t.id] = snapshot?.drafts.filter { $0.status == "pending" }.map {
                HostedDraftItem(hostId: t.hostId, viaHostId: t.viaHostId, viaHostName: t.viaHostName,
                                hostName: t.name, hostPlatform: t.platform, draft: $0)
            }
        }
        let nextBots = routes.flatMap { assistants[$0.id] ?? [] }.sorted {
            let first = ($0.bot.runningCount ?? 0) > 0, second = ($1.bot.runningCount ?? 0) > 0
            return first != second ? first : $0.bot.updatedAt > $1.bot.updatedAt
        }
        let nextDrafts = routes.flatMap { approvals[$0.id] ?? [] }.sorted { $0.draft.createdAt > $1.draft.createdAt }
        if nextBots != bots { bots = nextBots }
        if nextDrafts != drafts { drafts = nextDrafts }
    }
}
