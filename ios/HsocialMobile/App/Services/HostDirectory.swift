import Observation

enum RuntimeChange { case routes, latency, sessions, files, bots }

/// Stable routing excludes round-trip samples. A separate observable projection
/// decorates it for screens that explicitly request connection telemetry.
@MainActor @Observable final class HostDirectory {
    @ObservationIgnored var officialOrigins: Set<String> = []
    private(set) var preferred: [ControlTarget] = []
    @ObservationIgnored private var slices: [String: [ControlTarget]] = [:]

    func update(_ runtimes: [HostRuntime], changed: HostRuntime?) -> Bool {
        if let changed {
            let next = routes([changed])
            if slices[changed.id] == next { return false }
            slices[changed.id] = next
        } else {
            slices.removeAll()
            for rt in runtimes { slices[rt.id] = routes([rt]) }
        }
        let candidates = runtimes.flatMap { slices[$0.id] ?? [] }
        let next = ControlTarget.preferredRoutes(candidates.filter { !$0.isProxied } + candidates.filter(\.isProxied))
        guard next != preferred else { return false }
        preferred = next
        return true
    }

    private func transportLabel(_ rt: HostRuntime) -> String {
        guard rt.isConnected, let transport = rt.connection.activeTransport else { return rt.state.shortLabel }
        if let origin = transport.relayOrigin, ShortPairingCode.isOfficialRelay(origin, catalog: officialOrigins) {
            return "官方免费"
        }
        return transport.compactBadgeLabel
    }

    private func transportLabel(_ peer: MeshPeerInfo) -> String {
        guard peer.online else { return "离线" }
        if peer.viaReverseTunnel == true { return "反向隧道" }
        return peer.transport == "lan" ? "局域网" : "跨机穿透"
    }

    private func routes(_ runtimes: [HostRuntime]) -> [ControlTarget] {
        var result: [ControlTarget] = []

        for rt in runtimes {
            result.append(
                ControlTarget(
                    hostId: rt.id,
                    viaHostId: nil,
                    viaHostName: nil,
                    name: rt.host.name,
                    platform: rt.host.platform,
                    headless: rt.host.headless,
                    online: rt.isConnected,
                    usable: rt.isUsable,
                    transportLabel: transportLabel(rt),
                    latencyMs: nil,
                    grant: rt.grant,
                    sessionCount: rt.sessions.count,
                    runningCount: rt.runningCount,
                    pendingCount: rt.sessions.reduce(0) { $0 + $1.pending.count + $1.openQuestions }
                )
            )
        }

        for hub in runtimes where hub.isUsable && hub.allowPeerMesh {
            for peer in hub.meshPeers where peer.revoked != true {
                let peerSess = hub.peerSessions[peer.hostId] ?? []
                result.append(
                    ControlTarget(
                        hostId: peer.hostId,
                        viaHostId: hub.id,
                        viaHostName: hub.host.name,
                        name: peer.name,
                        platform: peer.safePlatform,
                        headless: peer.headless ?? peer.isLinuxNode,
                        online: peer.online,
                        usable: peer.online && hub.isUsable,
                        transportLabel: transportLabel(peer),
                        latencyMs: nil,
                        grant: PermissionMode.tighter(hub.grant, peer.grant).rawValue,
                        sessionCount: max(peerSess.count, Int(peer.sessionCount ?? 0)),
                        runningCount: max(peerSess.filter(\.running).count, Int(peer.activeSessionCount ?? 0)),
                        pendingCount: peerSess.reduce(0) { $0 + $1.pending.count + $1.openQuestions }
                    )
                )
            }
        }
        return result
    }
}

@MainActor @Observable final class TargetSnapshot {
    private(set) var targets: [ControlTarget] = []

    func update(_ routes: [ControlTarget], runtimes: [HostRuntime]) {
        let hubs = Dictionary(uniqueKeysWithValues: runtimes.map { ($0.id, $0) })
        let next = routes.map { route in
            var target = route
            guard route.online else { return target }
            if let via = route.viaHostId {
                target.latencyMs = hubs[via]?.meshPeers.first { $0.hostId == route.hostId }?.latencyMs.map(Int.init)
            } else { target.latencyMs = hubs[route.hostId]?.connection.relayLatencyMs }
            return target
        }
        if targets != next { targets = next }
    }
}
