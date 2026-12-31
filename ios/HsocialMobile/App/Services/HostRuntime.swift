import Foundation
import Observation

/// 单台直连电脑/服务器的运行时状态（同时承载其作为 Hub 代理的 1 跳同网 Mesh 节点状态）。
@MainActor
@Observable
final class HostRuntime: Identifiable {
    nonisolated let id: String
    var host: KnownHost { didSet { changed?(.routes) } }
    let connection: HostConnection

    var grant: String = "readonly" {
        didSet {
            if grant != oldValue {
                catalogRequests.cancel { _ in true }
                invalidateFiles?(id)
                changed?(.routes)
            }
        }
    }
    /// 电脑端是否允许这台手机遥控。旧版电脑端不带此字段，视为未开启。
    var remoteControl = false
    var agents: AgentsResponse?
    @ObservationIgnored var skipSummaryUpdate = false
    var sessions: [SessionDigest] = [] { didSet { if !skipSummaryUpdate { changed?(.sessions) } } }
    var details: [String: SessionDetail] {
        get { detailCache.bucket(id).direct }
        set {
            for key in details.keys where newValue[key] == nil { detailCache.remove(detailKey(nil, key)) }
            for (key, value) in newValue where self.details[key] != value { detailCache.put(value, for: detailKey(nil, key)) }
        }
    }
    var botsSnapshot: BotsSnapshot? { didSet { changed?(.bots) } }
    var schedulesSnapshot: SchedulesSnapshot?
    var files: [RemoteFileMeta] = [] { didSet { changed?(.files) } }
    private(set) var inboxRevision = 0
    private(set) var inboxFiles: [InboxFile] = []
    private(set) var inboxSummary: InboxSummary?
    private(set) var inboxLoaded = false
    @ObservationIgnored private var inboxRequest = 0
    @ObservationIgnored private var notifyInbox = false
    @ObservationIgnored var inboxClient: TransferClient
    private(set) var projectRevisions: [String: Int] = [:]

    // 1 跳 Hub 跨机代理的 Mesh 节点状态
    private(set) var peerNames: [String: String] = [:]
    var meshPeers: [MeshPeerInfo] = [] {
        didSet {
            let names = Dictionary(meshPeers.filter { $0.revoked != true }.map { ($0.hostId, $0.name) }, uniquingKeysWith: { first, _ in first })
            if peerNames != names { peerNames = names }
            for peer in oldValue {
                let current = meshPeers.first { $0.hostId == peer.hostId && $0.revoked != true }
                if current == nil || current?.grant != peer.grant { invalidateFiles?(peer.hostId) }
            }
            pruneRemovedPeerCaches()
            changed?(.routes)
        }
    }
    var allowPeerMesh: Bool = false {
        didSet {
            guard oldValue != allowPeerMesh else { return }
            if !allowPeerMesh { invalidateFiles?(id) }
            changed?(.routes)
        }
    }
    var peerAgents: [String: AgentsResponse] = [:]
    var peerSessions: [String: [SessionDigest]] = [:] { didSet { if !skipSummaryUpdate { changed?(.sessions) } } }
    var peerDetails: [String: [String: SessionDetail]] {
        get { detailCache.bucket(id).peers }
        set {
            for (peer, entries) in peerDetails {
                for key in entries.keys where newValue[peer]?[key] == nil { detailCache.remove(detailKey(peer, key)) }
            }
            for (peer, entries) in newValue {
                for (key, value) in entries where self.peerDetails[peer]?[key] != value {
                    detailCache.put(value, for: detailKey(peer, key))
                }
            }
        }
    }
    var peerFiles: [String: [RemoteFileMeta]] = [:] { didSet { changed?(.files) } }
    var peerBots: [String: BotsSnapshot] = [:] { didSet { changed?(.bots) } }
    var peerSchedules: [String: SchedulesSnapshot] = [:]
    var peerLoadingSessions: Set<String> = []
    var peerSessionErrors: [String: String] = [:]

    var lastSyncedAt: Date?
    var subscribedSessionId: String? { didSet { pinDetails() } }
    var subscribedPeerKey: String? { didSet { pinDetails() } } // "\(peerHostId):\(sessionId)"

    var sessionsError: String?
    var botsError: String?
    var filesError: String?
    var sessionErrors: [String: String] = [:]
    var loadingSessionIds: Set<String> = []

    @ObservationIgnored var subscriptionTasks: [String?: (id: UUID, task: Task<Void, Never>)] = [:]
    let store = SessionStore()
    let detailCache: SessionDetailCache
    let catalogRequests = RequestCoalescer<String?, Void>()
    let catalogLimiter: RequestLimiter
    @ObservationIgnored var changed: ((RuntimeChange) -> Void)?
    @ObservationIgnored var invalidateFiles: ((String) -> Void)?
    @ObservationIgnored var onTurnFinished: ((String?) -> Void)?
    @ObservationIgnored private var scheduleRevision: Int = 0
    @ObservationIgnored private var peerScheduleRevisions: [String: Int] = [:]
    @ObservationIgnored var onHostUpdated: ((KnownHost) -> Void)?
    @ObservationIgnored var onNotificationEvent: ((SessionDigest?, SessionDigest) -> Void)?
    @ObservationIgnored var onPeerNotificationEvent: ((String, SessionDigest?, SessionDigest) -> Void)?
    @ObservationIgnored var onSessionsSynced: (() -> Void)?
    @ObservationIgnored var onInboxUpdated: (([InboxFile], Bool) -> Void)?
    @ObservationIgnored var onPeersChanged: (() -> Void)?
    @ObservationIgnored var onRemovedByHost: (() -> Void)?
    @ObservationIgnored var onScheduleSnapshot: ((String, SchedulesSnapshot) -> Void)?
    @ObservationIgnored var onScheduleNotice: ((String, String, JSONValue) -> Void)?

    init(host: KnownHost, connection: HostConnection, detailCache: SessionDetailCache? = nil, catalogLimiter: RequestLimiter? = nil) {
        self.detailCache = detailCache ?? SessionDetailCache()
        self.catalogLimiter = catalogLimiter ?? RequestLimiter(limit: 4)
        self.id = host.hostId
        self.host = host
        self.connection = connection
        self.inboxSummary = connection.welcome?.inbox
        self.inboxClient = TransferClient(hostId: host.hostId) { method, params in
            try await connection.call(method, params, timeout: 25)
        }
        self.grant = connection.welcome?.device?.grant ?? "readonly"
        self.remoteControl = connection.welcome?.device?.remoteControl ?? false
        bind()
    }

    private func bind() {
        connection.onConnected = { [weak self] welcome in
            guard let self else { return }
            self.host = self.connection.host
            self.inboxRevision &+= 1
            self.inboxRequest &+= 1
            self.inboxSummary = welcome.inbox
            self.grant = welcome.device?.grant ?? "readonly"
            self.remoteControl = welcome.device?.remoteControl ?? false
            // 保留 reducer 中的 (epoch, seq) 游标，使重连走 mobile.resume 原位增量续传而非清空重刷
            self.store.cancelPendingFlushes()
            self.scheduleRevision = 0
            self.peerScheduleRevisions.removeAll()
            self.onHostUpdated?(self.host)
            Task { await self.bootstrap(restore: true) }
        }
        connection.onRemoved = { [weak self] in
            guard let self else { return }
            self.host = self.connection.host
            self.onHostUpdated?(self.host)
            self.invalidateFiles?(self.id)
            self.inboxRequest &+= 1
            self.inboxFiles = []
            self.inboxSummary = nil
            self.inboxLoaded = false
            self.notifyInbox = false
            self.store.reset()
            self.detailCache.drop(hub: self.id)
            self.onRemovedByHost?()
        }
        connection.onSessionPush = { [weak self] push in self?.handlePush(push) }
        connection.onRouteChanged = { [weak self] in
            guard let self else { return }
            if !self.isConnected { self.store.cancelPendingFlushes() }
            self.changed?(.routes)
        }
        connection.onLatencyChanged = { [weak self] in self?.changed?(.latency) }
        connection.onEvent = { [weak self] event in
            self?.handleEvent(event)
        }
    }

    var isConnected: Bool { connection.state.isConnected }
    var isUsable: Bool { isConnected }
    var state: ConnectionState { connection.state }
    var welcome: WelcomePayload? { connection.welcome }

    var pendingItems: [NeedsYouItem] {
        var out = sessions.flatMap {
            NeedsYouItem.all(in: $0, hostId: host.hostId, viaHostId: nil, viaHostName: nil,
                             hostName: host.name, hostPlatform: host.platform)
        }
        for peer in meshPeers where peer.online && peer.revoked != true {
            out += (peerSessions[peer.hostId] ?? []).flatMap {
                NeedsYouItem.all(in: $0, hostId: peer.hostId, viaHostId: host.hostId, viaHostName: host.name,
                                 hostName: peer.name, hostPlatform: peer.safePlatform)
            }
        }
        return out
    }

    var runningCount: Int { sessions.filter(\.running).count }

    // A newer list supersedes older replies, but must inherit an outstanding arrival notice.
    func refreshInbox(notifyNew: Bool = false) async {
        guard isConnected else { return }
        let generation = connection.generation
        inboxRequest &+= 1
        let request = inboxRequest
        notifyInbox = notifyInbox || notifyNew
        guard let files = try? await inboxClient.list(), !Task.isCancelled,
              request == inboxRequest, generation == connection.generation, isConnected else { return }
        inboxFiles = files
        inboxLoaded = true
        let notify = notifyInbox
        notifyInbox = false
        onInboxUpdated?(files, notify)
    }

    func bootstrap() async { await bootstrap(restore: false) }

    private func bootstrap(restore: Bool) async {
        guard isConnected else { return }
        if restore {
            let generation = connection.generation
            // 优先恢复用户正在查看的会话与待审批状态，避免被后台目录拉取挤占带宽与 RPC 槽位
            if let sid = subscribedSessionId {
                await resumeOrLoadSession(sid, peer: nil)
            }
            guard generation == connection.generation else { return }
            if let parts = subscribedPeerKey?.split(separator: ":", maxSplits: 1), parts.count == 2 {
                await resumeOrLoadSession(String(parts[1]), peer: String(parts[0]))
            }
            guard generation == connection.generation else { return }
            await resumeOrRefreshSessions()
            guard generation == connection.generation else { return }
            // 后台延后刷新 Agents / Bots / Files / Schedules / Mesh，不阻塞当前对话交互
            async let b: Void = refreshAgents()
            async let e: Void = refreshBots()
            async let f: Void = refreshFiles(force: false)
            async let s = refreshSchedules()
            async let g: Void = refreshMeshPeers()
            async let inbox: Void = refreshInbox(notifyNew: true)
            _ = await (b, e, f, s, g, inbox)
            return
        }
        async let a: Void = refreshSessions()
        async let b: Void = refreshAgents()
        async let e: Void = refreshBots()
        async let f: Void = refreshFiles(force: false)
        async let inbox: Void = refreshInbox(notifyNew: true)
        _ = await (a, b, e, f, inbox)
        if let sid = subscribedSessionId { await loadSession(sid) }
        async let s = refreshSchedules()
        async let g: Void = refreshMeshPeers()
        _ = await (s, g)
    }

    /// 优先通过桌面端 `mobile.resume` 增量续传全局会话摘要；无游标、缓冲溢出或旧主机不支持时自动降级 `refreshSessions()`。
    func resumeOrRefreshSessions() async {
        guard let cursor = store.cursor(peer: nil, sessionId: nil) else {
            await refreshSessions()
            return
        }
        let generation = connection.generation
        do {
            var afterSeq = cursor.seq
            let epoch = cursor.epoch
            for _ in 0..<5 {
                let ticket = store.readBarrier(nil)
                let res = try await connection.call("mobile.resume", [
                    "epoch": .string(epoch),
                    "afterSeq": .number(Double(afterSeq)),
                    "limit": .number(200),
                ], as: MobileResumeResponse.self, timeout: 15)
                guard connection.generation == generation, !Task.isCancelled else { return }
                let needSnap = applyResumeResponse(res, peer: nil, sessionId: nil, since: ticket)
                if needSnap {
                    await refreshSessions()
                    return
                }
                if !res.hasMore {
                    sessionsError = nil
                    lastSyncedAt = Date()
                    return
                }
                guard let next = res.coveredThrough, next > afterSeq else { break }
                afterSeq = next
            }
            await refreshSessions()
        } catch {
            guard connection.generation == generation, !Task.isCancelled else { return }
            // 旧版主机或网络波动：无感降级到全量列表刷新
            await refreshSessions()
        }
    }

    /// 重连后优先原子订阅并按游标增量续传指定会话（含审批对账）；旧主机不支持或需降级时自动回退 `loadSession`。
    func resumeOrLoadSession(_ sessionId: String, peer: String?) async {
        guard let cursor = store.cursor(peer: peer, sessionId: sessionId) else {
            sendSubscription(peer: peer, session: sessionId)
            if let peer { await loadPeerSession(peerHostId: peer, sessionId: sessionId) }
            else { await loadSession(sessionId) }
            return
        }
        let generation = connection.generation
        do {
            var afterSeq = cursor.seq
            let epoch = cursor.epoch
            for page in 0..<5 {
                if page == 0, let peer {
                    // Older hubs need an explicit subscription before the first resume request.
                    await sendSubscription(peer: peer, session: sessionId)?.value
                    guard generation == connection.generation, !Task.isCancelled,
                          subscribedPeerKey == "\(peer):\(sessionId)" else { return }
                }
                let params: [String: JSONValue] = [
                    "sessionId": .string(sessionId),
                    "epoch": .string(epoch),
                    "afterSeq": .number(Double(afterSeq)),
                    "limit": .number(200),
                    "subscribe": .bool(page == 0),
                ]
                let ticket = store.readBarrier(peer)
                let res: MobileResumeResponse
                if let peer {
                    res = try await callPeer(peer, method: "mobile.resume", params: params, as: MobileResumeResponse.self, timeout: 15)
                } else {
                    res = try await connection.call("mobile.resume", params, as: MobileResumeResponse.self, timeout: 15)
                }
                guard connection.generation == generation, !Task.isCancelled else { return }
                let needSnap = applyResumeResponse(res, peer: peer, sessionId: sessionId, since: ticket)
                if needSnap {
                    if let peer { await loadPeerSession(peerHostId: peer, sessionId: sessionId) }
                    else { await loadSession(sessionId) }
                    return
                }
                if !res.hasMore || res.deleted == true {
                    lastSyncedAt = Date()
                    return
                }
                guard let next = res.coveredThrough, next > afterSeq else { break }
                afterSeq = next
            }
            if let peer { await loadPeerSession(peerHostId: peer, sessionId: sessionId) }
            else { await loadSession(sessionId) }
        } catch {
            guard connection.generation == generation, !Task.isCancelled else { return }
            // 兼容旧版桌面端（未实现 mobile.resume）
            sendSubscription(peer: peer, session: sessionId)
            if let peer { await loadPeerSession(peerHostId: peer, sessionId: sessionId) }
            else { await loadSession(sessionId) }
        }
    }

    func refreshSessions() async {
        let ticket = store.readBarrier(nil)
        do {
            let res = try await connection.call("mobile.sessions", as: MobileSessionsResponse.self)
            guard store.reducers[nil]?.sameGeneration(ticket) == true else { return }
            sessionsError = nil
            mergeSessions(res, peer: nil, since: ticket)
            lastSyncedAt = Date()
        } catch { sessionsError = error.localizedDescription }
    }

    func refreshAgents() async {
        do {
            agents = try await connection.call("acp.agents", as: AgentsResponse.self, timeout: 60)
        } catch {}
    }

    func refreshBots() async {
        do {
            botsSnapshot = try await connection.call("bots.list", as: BotsSnapshot.self)
            botsError = nil
            lastSyncedAt = Date()
        } catch {
            if let remote = error as? RemoteError, remote.code == "restricted" || remote.code == "unsupported" {
                botsError = nil
            } else {
                botsError = error.localizedDescription
            }
        }
    }

    func applySchedulesSnapshot(_ snap: SchedulesSnapshot) {
        if let rev = snap.revision, rev > 0 {
            if rev < scheduleRevision { return }
            scheduleRevision = rev
        }
        if schedulesSnapshot != snap {
            schedulesSnapshot = snap
        }
        lastSyncedAt = Date()
        onScheduleSnapshot?(id, snap)
    }

    func applyPeerSchedulesSnapshot(peerHostId: String, _ snap: SchedulesSnapshot) {
        guard meshPeers.contains(where: { $0.hostId == peerHostId && $0.revoked != true }) else { return }
        if let rev = snap.revision, rev > 0 {
            if rev < (peerScheduleRevisions[peerHostId] ?? 0) { return }
            peerScheduleRevisions[peerHostId] = rev
        }
        if peerSchedules[peerHostId] != snap {
            peerSchedules[peerHostId] = snap
        }
        onScheduleSnapshot?(peerHostId, snap)
    }

    @discardableResult
    func refreshSchedules() async -> SchedulesSnapshot? {
        do {
            let snap = try await connection.call("schedules.list", ["expectedHostId": .string(id)], as: SchedulesSnapshot.self, timeout: 20)
            applySchedulesSnapshot(snap)
            return snap
        } catch {
            // 旧版电脑端尚未支持 schedules.list 时保持静默降级
            return nil
        }
    }

    func refreshFiles(force: Bool = false) async { await refreshCatalog(peer: nil, force: force) }

    func refreshPeerFiles(peerHostId: String, force: Bool = false) async {
        guard isUsable, hasPeer(peerHostId) else { return }
        await refreshCatalog(peer: peerHostId, force: force)
    }

    private func refreshCatalog(peer: String?, force: Bool) async {
        do {
            try await catalogRequests.run(peer) { [self] in
                try await catalogLimiter.run {
                    let params: [String: JSONValue] = ["forceRefresh": .bool(force)]
                    if let peer {
                        let response = try await callPeer(peer, method: "files.list", params: params, as: RemoteFilesResponse.self, timeout: 25)
                        guard !Task.isCancelled, hasPeer(peer) else { return }
                        if peerFiles[peer] != response.files { peerFiles[peer] = response.files }
                    } else {
                        let response = try await connection.call("mobile.files.list", params, as: RemoteFilesResponse.self)
                        try Task.checkCancellation()
                        if files != response.files { files = response.files }
                        filesError = nil
                        lastSyncedAt = Date()
                    }
                }
            }
        } catch {
            guard peer == nil, !(error is CancellationError) else { return }
            if let remote = error as? RemoteError, remote.code == "restricted" || remote.code == "unsupported" {
                filesError = nil
            } else { filesError = error.localizedDescription }
        }
    }

    func refreshMeshPeers() async {
        do {
            let res = try await connection.call("mobile.peers.list", as: MobilePeersListResponse.self)
            allowPeerMesh = res.allowPeerMesh ?? false
            meshPeers = res.peers.filter { $0.revoked != true }
            onPeersChanged?()
            // P1-05: 限制同物理连接上的跨机预取并发（每批最多 2 台 × 4 请求 <= 8，留足余量低于 MAX_INFLIGHT_PER_PEER=16）
            let onlinePeers = Array(meshPeers.filter(\.online).prefix(8))
            for chunkStart in stride(from: 0, to: onlinePeers.count, by: 2) {
                let batch = onlinePeers[chunkStart..<min(chunkStart + 2, onlinePeers.count)]
                await withTaskGroup(of: Void.self) { group in
                    for peer in batch {
                        let pid = peer.hostId
                        group.addTask { await self.refreshPeerOverview(peerHostId: pid) }
                    }
                }
            }
        } catch {}
    }

    func hasPeer(_ peer: String) -> Bool {
        meshPeers.contains { $0.hostId == peer && $0.revoked != true }
    }

    func pruneRemovedPeerCaches() {
        let valid = Set(meshPeers.filter { $0.revoked != true }.map(\.hostId))
        var cached = Set(peerSchedules.keys).union(peerScheduleRevisions.keys).union(peerDetails.keys)
        cached.formUnion(peerSessions.keys)
        cached.formUnion(peerFiles.keys)
        cached.formUnion(peerAgents.keys)
        cached.formUnion(peerBots.keys)
        cached.formUnion(store.reducers.keys.compactMap { $0 })
        for key in cached.subtracting(valid) {
            store.reset(peer: key)
            detailCache.drop(hub: id, peer: key)
            peerSchedules[key] = nil
            peerScheduleRevisions[key] = nil
            peerSessions[key] = nil
            peerFiles[key] = nil
            peerAgents[key] = nil
            peerBots[key] = nil
            projectRevisions[key] = nil
        }
        catalogRequests.cancel { peer in peer.map { !valid.contains($0) } ?? false }
        func removed(_ key: String) -> Bool { !valid.contains(String(key.prefix { $0 != ":" })) }
        for key in peerSessionErrors.keys.filter(removed) { peerSessionErrors[key] = nil }
        for key in peerLoadingSessions.filter(removed) { peerLoadingSessions.remove(key) }
    }

    func callPeer<T: Decodable>(_ peerHostId: String, method: String, params: [String: JSONValue] = [:], as type: T.Type, timeout: Double = 35) async throws -> T {
        try await connection.call("mobile.peers.call", [
            "hostId": .string(peerHostId),
            "method": .string(method),
            "params": .object(params),
            "timeoutMs": .number(timeout * 1000),
        ], as: type, timeout: timeout + 5)
    }

    @discardableResult
    func callPeerRaw(_ peerHostId: String, method: String, params: [String: JSONValue] = [:], timeout: Double = 35) async throws -> JSONValue {
        try await connection.call("mobile.peers.call", [
            "hostId": .string(peerHostId),
            "method": .string(method),
            "params": .object(params),
            "timeoutMs": .number(timeout * 1000),
        ], timeout: timeout + 5)
    }

    func refreshPeerOverview(peerHostId: String) async {
        guard isUsable else { return }
        async let s: Void = refreshPeerSessions(peerHostId: peerHostId)
        async let f: Void = refreshPeerFiles(peerHostId: peerHostId, force: false)
        async let b: Void = refreshPeerBots(peerHostId: peerHostId)
        async let sc = refreshPeerSchedules(peerHostId: peerHostId)
        _ = await (s, f, b, sc)
    }

    func refreshPeerSessions(peerHostId: String) async {
        guard isUsable, hasPeer(peerHostId) else { return }
        let ticket = store.readBarrier(peerHostId)
        if let res = try? await callPeer(peerHostId, method: "mobile.sessions", as: MobileSessionsResponse.self, timeout: 25) {
            mergeSessions(res, peer: peerHostId, since: ticket)
        }
    }

    func refreshPeerAgents(peerHostId: String) async {
        guard isUsable else { return }
        if let res = try? await callPeer(peerHostId, method: "acp.agents", as: AgentsResponse.self, timeout: 45) {
            guard hasPeer(peerHostId) else { return }
            peerAgents[peerHostId] = res
        }
    }

    func refreshPeerBots(peerHostId: String) async {
        guard isUsable else { return }
        if let res = try? await callPeer(peerHostId, method: "bots.list", as: BotsSnapshot.self, timeout: 20) {
            guard hasPeer(peerHostId) else { return }
            peerBots[peerHostId] = res
        }
    }

    @discardableResult
    func refreshPeerSchedules(peerHostId: String) async -> SchedulesSnapshot? {
        guard isUsable else { return nil }
        if let res = try? await callPeer(peerHostId, method: "schedules.list", params: ["expectedHostId": .string(peerHostId)], as: SchedulesSnapshot.self, timeout: 20) {
            applyPeerSchedulesSnapshot(peerHostId: peerHostId, res)
            return res
        }
        return nil
    }

    func loadPeerSession(peerHostId: String, sessionId: String) async {
        guard hasPeer(peerHostId) else { return }
        let key = "\(peerHostId):\(sessionId)"
        peerLoadingSessions.insert(key)
        defer { peerLoadingSessions.remove(key) }
        let ticket = store.readBarrier(peerHostId)
        do {
            let res = try await callPeer(peerHostId, method: "acp.getSession", params: ["sessionId": .string(sessionId)], as: SessionResponse.self, timeout: 30)
            guard store.reducers[peerHostId]?.current(ticket, id: sessionId) == true else { return }
            if res.session == nil { peerSessionErrors[key] = "找不到该对话，可能已在远端电脑删除" }
            applySessionResponse(res, peer: peerHostId, id: sessionId, since: ticket)
        } catch {
            if store.reducers[peerHostId]?.current(ticket, id: sessionId) == true { peerSessionErrors[key] = error.localizedDescription }
        }
    }

    func subscribePeer(peerHostId: String, sessionId: String?) async {
        await setSubscription(peer: peerHostId, session: sessionId)?.value
    }

    func loadSession(_ sessionId: String) async {
        loadingSessionIds.insert(sessionId)
        defer { loadingSessionIds.remove(sessionId) }
        let ticket = store.readBarrier(nil)
        do {
            let res = try await connection.call("acp.getSession", ["sessionId": .string(sessionId)], as: SessionResponse.self)
            guard store.reducers[nil]?.current(ticket, id: sessionId) == true else { return }
            if res.session == nil { sessionErrors[sessionId] = "找不到该对话，可能已在电脑端删除" }
            applySessionResponse(res, peer: nil, id: sessionId, since: ticket)
        } catch {
            if store.reducers[nil]?.current(ticket, id: sessionId) == true { sessionErrors[sessionId] = error.localizedDescription }
        }
    }

    func subscribe(_ sessionId: String?) async {
        await setSubscription(peer: nil, session: sessionId)?.value
    }

    func unsubscribe(ifCurrent sessionId: String) async {
        guard subscribedSessionId == sessionId else { return }
        await subscribe(nil)
    }

    func agent(_ id: String) -> AgentInfo? { agents?.agents.first { $0.id == id } }

    func modelName(agentId: String, modelId: String) -> String {
        agent(agentId)?.models.first { $0.id == modelId }?.name ?? modelId
    }

    func peerModelName(peerHostId: String, agentId: String, modelId: String) -> String {
        peerAgents[peerHostId]?.agents.first(where: { $0.id == agentId })?.models.first(where: { $0.id == modelId })?.name ?? (modelId.isEmpty ? "默认" : modelId)
    }

    private func handleEvent(_ event: JSONValue) {
        switch event["channel"]?.string {
        case "transfers:changed":
            inboxRevision &+= 1
            Task { await self.refreshInbox(notifyNew: event["added"]?.bool == true) }
        case "projects:changed":
            invalidateFiles?(id)
            projectRevisions[id, default: 0] &+= 1
            Task { await self.refreshFiles(force: true) }
        case "acp:session", "acp:session:digest", "acp:session:deleted":
            handleLegacyPush(event, peer: nil)
        case "agents:changed":
            Task { await self.refreshAgents() }
        case "bots:updated":
            if let snap = try? event.decode(BotsSnapshot.self) {
                botsSnapshot = snap
                botsError = nil
            }
        case "schedules:updated":
            if let snap = try? event.decode(SchedulesSnapshot.self) {
                applySchedulesSnapshot(snap)
            }
        case "schedule:attention", "schedule:runFinished":
            onScheduleNotice?(id, event["channel"]?.string ?? "", event)
        case "peer:grant:updated":
            grant = event["grant"]?.string ?? "readonly"
        case "peer:remote:updated":
            remoteControl = event["remoteControl"]?.bool == true
        case "peers:status":
            if let peers = try? event["peers"]?.decode([MeshPeerInfo].self) {
                let prevOnline = Set(meshPeers.filter(\.online).map(\.hostId))
                allowPeerMesh = true
                meshPeers = peers.filter { $0.revoked != true }
                onPeersChanged?()
                let newlyOnline = meshPeers.filter { $0.online && !prevOnline.contains($0.hostId) }
                if !newlyOnline.isEmpty {
                    Task {
                        for chunkStart in stride(from: 0, to: newlyOnline.count, by: 2) {
                            let batch = newlyOnline[chunkStart..<min(chunkStart + 2, newlyOnline.count)]
                            await withTaskGroup(of: Void.self) { group in
                                for p in batch {
                                    let pid = p.hostId
                                    group.addTask { await self.refreshPeerOverview(peerHostId: pid) }
                                }
                            }
                        }
                    }
                }
            }
        case "peer:event":
            guard let peerHostId = event["hostId"]?.string, let inner = event["event"] else { return }
            handlePeerEvent(peerHostId: peerHostId, event: inner)
        default:
            break
        }
    }

    private func handlePeerEvent(peerHostId: String, event: JSONValue) {
        guard hasPeer(peerHostId) else { return }
        switch event["channel"]?.string {
        case "peer:grant:updated":
            invalidateFiles?(peerHostId)
        case "projects:changed":
            guard meshPeers.contains(where: { $0.hostId == peerHostId && $0.revoked != true }) else { return }
            invalidateFiles?(peerHostId)
            projectRevisions[peerHostId, default: 0] &+= 1
            Task { await self.refreshPeerFiles(peerHostId: peerHostId, force: true) }
        case "acp:session", "acp:session:digest", "acp:session:deleted":
            handleLegacyPush(event, peer: peerHostId)
        case "agents:changed":
            // 没打开过的设备不用预读，进入时会读取。
            if peerAgents[peerHostId] != nil { Task { await self.refreshPeerAgents(peerHostId: peerHostId) } }
        case "bots:updated":
            if let snap = try? event.decode(BotsSnapshot.self) {
                peerBots[peerHostId] = snap
            }
        case "schedules:updated":
            if let snap = try? event.decode(SchedulesSnapshot.self) {
                applyPeerSchedulesSnapshot(peerHostId: peerHostId, snap)
            }
        case "schedule:attention", "schedule:runFinished":
            guard meshPeers.contains(where: { $0.hostId == peerHostId && $0.revoked != true }) else { return }
            onScheduleNotice?(peerHostId, event["channel"]?.string ?? "", event)
        case "dashboard:updated":
            Task { await self.refreshPeerFiles(peerHostId: peerHostId, force: true) }
        default:
            break
        }
    }

    // Legacy callers & `mobile.resume` replay can inject dynamic events cleanly through `handlePush`.
    func handleLegacyPush(_ event: JSONValue, peer: String?) {
        if let push = legacyPush(event, peer: peer) { handlePush(push) }
    }

    func legacyPush(_ event: JSONValue, peer: String?) -> SessionPush? {
        let projection: SessionPush.Projection
        switch event["channel"]?.string {
        case "acp:session":
            guard let detail = try? event["session"]?.decode(SessionDetail.self),
                  event["sessionId"]?.string == detail.id else { return nil }
            projection = .detail(detail, running: event["running"]?.bool == true)
        case "acp:session:digest":
            guard let digest = try? event["session"]?.decode(SessionDigest.self) else { return nil }
            projection = .digest(digest)
        case "acp:session:deleted":
            guard let id = event["sessionId"]?.string else { return nil }
            projection = .deleted(id)
        default: return nil
        }
        return SessionPush(peer: peer, epoch: event["epoch"]?.string, seq: event["seq"]?.double.flatMap(Int.init(exactly:)), projection: projection)
    }

    func makeDigest(from detail: SessionDetail, running: Bool) -> SessionDigest {
        let pending = detail.pendingPermissions.map {
            PendingPermission(id: $0.id, command: $0.command ?? "", at: $0.at,
                              destructive: Self.looksDestructive($0.command ?? ""), onceOnly: $0.onceOnly)
        }
        let questions = detail.pendingQuestions.count
        let toolCount = detail.entries.lazy.filter { $0.kind == .tool }.count
        let lastTool = detail.entries.last { $0.kind == .tool }
        let lastText = detail.entries.reversed().first { $0.kind == .assistant || $0.kind == .error }
        let activeCollab = running ? detail.activeCollab : nil
        let tone: SessionTone
        let line: String
        if let first = pending.first {
            tone = .waiting
            line = first.command
        } else if questions > 0 {
            tone = .waiting
            line = "等你回答"
        } else if running, let retry = detail.retry {
            tone = .running
            line = retry.label
        } else if running, let activeCollab {
            tone = .running
            line = activeCollab.liveLine
        } else if running {
            tone = .running
            line = (lastTool?.status == "running" ? (lastTool?.title ?? lastTool?.command) : nil) ?? "正在执行…"
        } else if lastText?.kind == .error || lastTool?.status == "error" {
            tone = .failed
            line = lastText?.text ?? lastTool?.title ?? "执行失败"
        } else {
            tone = .idle
            line = String((lastText?.text ?? "").prefix(80)).replacingOccurrences(of: "\n", with: " ")
        }
        return SessionDigest(
            id: detail.id, title: detail.title, agentId: detail.agentId, modelId: detail.modelId,
            effort: detail.effort, permissionMode: detail.permissionMode,
            projectId: detail.projectId, projectName: detail.projectName, createdAt: detail.createdAt,
            updatedAt: detail.updatedAt, entryCount: Double(detail.entries.count), running: running,
            tone: tone, line: line, toolCount: Double(toolCount), pending: pending, questionCount: questions,
            origin: detail.origin, scheduleId: detail.scheduleId, scheduleName: detail.scheduleName,
            plan: running ? detail.plan : nil,
            parentSessionId: detail.parentSessionId, delegateRole: detail.delegateRole,
            remoteOrigin: detail.remoteOrigin, activeCollab: activeCollab,
            archived: detail.archived, failed: detail.entries.last?.kind == .error,
            worktreePath: detail.worktreePath, worktreeBranch: detail.worktreeBranch, worktreeRemoved: detail.worktreeRemoved
        )
    }

    func syncDigest(from detail: SessionDetail, running: Bool) {
        upsert(makeDigest(from: detail, running: running), peer: nil)
    }

    func syncPeerDigest(peerHostId: String, from detail: SessionDetail, running: Bool) {
        upsert(makeDigest(from: detail, running: running), peer: peerHostId)
    }

    private static func looksDestructive(_ cmd: String) -> Bool {
        let lower = cmd.lowercased()
        return ["publish", "post", "delete", "remove", "send", "comment", "reply", "follow", "dm", "upload", "pay", "transfer"]
            .contains { lower.contains($0) }
    }
}
