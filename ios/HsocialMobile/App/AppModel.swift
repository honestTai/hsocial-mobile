import Foundation
import Observation
import SwiftUI

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let icon: String
    let text: String
    let isError: Bool
}

// MARK: - AppModel (Multi-Computer & Digital Bot Coordinator)

@MainActor
@Observable
final class AppModel {
    /// 灵动岛上的按钮会在后台唤起 App，需要拿到同一个实例。
    static let shared: AppModel = {
        let model = AppModel()
        ShortPairingCode.routes = { model.shortCodeRoutes }
        return model
    }()

    let identity = DeviceIdentity.loadOrCreate()
    let lanDiscovery = LanDiscovery()
    private let relayCatalog: OfficialRelayCatalogClient
    private(set) var officialRelays: [OfficialRelayInfo] = []
    private(set) var isRefreshingOfficialRelays = false
    private(set) var githubStarCount: Int?
    @ObservationIgnored private var refreshingStars = false

    private var shortCodeRoutes: ShortPairingCode.Routes {
        let known = [ShortPairingCode.savedPrivateRelay(catalog: directory.officialOrigins)] + hosts.flatMap(\.effectiveRelays)
        return ShortPairingCode.Routes(known: known, official: officialRelays)
    }

    var shortCodeRelayOrigins: [String] { shortCodeRoutes.candidates }

    func officialRelayInfo(forOrigin origin: String) -> OfficialRelayInfo? {
        guard let clean = ShortPairingCode.normalizedRelayOrigin(origin) else { return nil }
        return officialRelays.first { $0.url == clean }
    }

    func isRemoteDesktopBlockedByFreeRelay(hostId: String) -> Bool {
        let viaHostId = targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        return [hostId, viaHostId].compactMap { $0 }.contains { id in
            guard let rt = runtime(id), let origin = rt.connection.activeTransport?.relayOrigin,
                  let relay = officialRelayInfo(forOrigin: origin), !relay.allowRemoteDesktop else { return false }
            // 仅本机手动配置的同源中继例外，主机广播的候选列表也可能包含官方节点。
            return rt.host.customRelayOrigin.flatMap(ShortPairingCode.normalizedRelayOrigin) != relay.url
        }
    }

    func relayLabel(for origin: String) -> (name: String, isOfficial: Bool)? {
        if let relay = officialRelayInfo(forOrigin: origin) { return (relay.name, true) }
        if ShortPairingCode.isOfficialRelay(origin, catalog: directory.officialOrigins) { return ("免费中继", true) }
        guard ShortPairingCode.normalizedRelayOrigin(origin) != nil else { return nil }
        return ("自建中继", false)
    }

    private var relayMode: String {
        let transports = runtimes.compactMap { $0.connection.activeTransport }
        let origins = transports.isEmpty ? hosts.flatMap(\.effectiveRelays) : transports.compactMap(\.relayOrigin)
        let kinds = Set(origins.compactMap { relayLabel(for: $0)?.isOfficial })
        if kinds.count > 1 { return "mixed" }
        if let official = kinds.first { return official ? "official" : "self_hosted" }
        return hosts.isEmpty ? "none" : "lan_only"
    }

    func refreshOfficialRelays(force: Bool = false) async {
        guard !isRefreshingOfficialRelays else { return }
        isRefreshingOfficialRelays = true
        defer { isRefreshingOfficialRelays = false }
        let relays = await relayCatalog.fetchCatalog(force: force, relayMode: relayMode)
        let previous = Dictionary(uniqueKeysWithValues: officialRelays.map { ($0.url, $0) })
        officialRelays = relays.map { relay in
            var updated = relay
            updated.measuredLatencyMs = previous[relay.url]?.measuredLatencyMs
            return updated
        }
        let origins = Set(officialRelays.map(\.url))
        if origins != directory.officialOrigins {
            directory.officialOrigins = origins
            updateSnapshots(.routes, changed: nil)
        }
    }

    func probeOfficialRelays() async {
        guard !isRefreshingOfficialRelays else { return }
        isRefreshingOfficialRelays = true
        defer { isRefreshingOfficialRelays = false }
        var live = [String: Int]()
        for rt in runtimes where rt.isConnected {
            guard let raw = rt.connection.activeTransport?.relayOrigin,
                  let origin = ShortPairingCode.normalizedRelayOrigin(raw),
                  let ms = rt.connection.latencyMs, ms > 0 else { continue }
            live[origin] = min(live[origin] ?? ms, ms)
        }
        officialRelays = await relayCatalog.measureLatencies(officialRelays, live: live)
    }

    func refreshGithubStarCount(force: Bool = false) async {
        guard !refreshingStars else { return }
        refreshingStars = true
        defer { refreshingStars = false }
        githubStarCount = await relayCatalog.fetchGithubStarCount(force: force)
    }

    private func refreshPublicData() {
        Task { await refreshOfficialRelays(force: false) }
        Task { await refreshGithubStarCount(force: false) }
    }

    private(set) var runtimes: [HostRuntime] = [] {
        didSet { updateSnapshots(.routes, changed: nil) }
    }
    let directory = HostDirectory()
    private let targetSnapshot = TargetSnapshot()
    private let catalog = FileCatalogStore()
    private let attention = AttentionStore()
    let subscriptions = SessionSubscriptionCoordinator()
    let detailCache = SessionDetailCache()
    let fileRepository = FileRepository()
    private let catalogLimiter = RequestLimiter(limit: 4)
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    /// nil 表示「全部设备」，非空则全局筛选该设备（支持直连设备或跨机穿透节点）。
    var scopeHostId: String? = UserDefaults.standard.string(forKey: "scope.host") {
        didSet { UserDefaults.standard.set(scopeHostId, forKey: "scope.host") }
    }
    /// 每台执行设备上的文件夹（项目），按 hostId 缓存。
    private(set) var projects: [String: [ExecutionWorkspace.Project]] = [:]
    /// 按 `hostId:sessionId` 隔离存储会话中刚由 AI 创建的轻量定时回执，避免串话与长期泄漏。
    var recentAiScheduleBySession: [String: AiScheduleReceipt] = [:]
    /// 按设备独立维护的轻量定时计数缓存，避免 Tab 徽标与首页标题反复订阅整个会话/路由树（P2-01）。
    private(set) var scheduleCountsByHost: [String: ScheduleCounts] = [:]
    private(set) var totalScheduleAttentionCount: Int = 0
    var answeredItems: [AnsweredItem] = []
    var toast: ToastMessage?
    /// 正在显示的始终深色页面数量，根视图据此切换状态栏和键盘外观。
    var darkPages = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    convenience init() { self.init(savedHosts: KnownHostStore.load()) }

    let transferReceipts: TransferReceiptStore

    init(savedHosts saved: [KnownHost], relayCatalog: OfficialRelayCatalogClient = OfficialRelayCatalogClient(),
         transferReceipts: TransferReceiptStore? = nil) {
        self.transferReceipts = transferReceipts ?? .shared
        self.relayCatalog = relayCatalog
        officialRelays = relayCatalog.cachedRelays ?? []
        directory.officialOrigins = Set(officialRelays.map(\.url))
        githubStarCount = relayCatalog.cachedStarCount
        runtimes = saved.map { makeRuntime(for: $0) }
        updateSnapshots(.routes, changed: nil)
        subscriptions.onChange = { [weak self] old, new in self?.switchSubscription(from: old, to: new) }
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseUnusedMemory() }
        }
        // A saved peer may only become visible once its forwarding host reconnects.
        if saved.isEmpty { scopeHostId = nil }
        lanDiscovery.onHostDiscovered = { [weak self] hostId in
            guard let self, let rt = self.runtime(hostId) else { return }
            rt.connection.nudgeForLanDiscovery()
        }
        lanDiscovery.onNetworkPathChanged = { [weak self] hasNetwork, isOnWiFi, generation, firstReport in
            guard let self, self.lanDiscovery.networkGeneration == generation else { return }
            if hasNetwork && !firstReport { self.refreshPublicData() }
            for rt in self.runtimes {
                rt.connection.handleNetworkChanged(hasNetwork: hasNetwork, isOnWiFi: isOnWiFi, firstReport: firstReport)
            }
        }
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    func releaseUnusedMemory() {
        for rt in runtimes {
            rt.store.discardInactive(direct: rt.subscribedSessionId, peerKey: rt.subscribedPeerKey)
        }
        detailCache.trim(purge: true)
        fileRepository.invalidate()
    }

    private func updateSnapshots(_ change: RuntimeChange, changed: HostRuntime?) {
        let hub = changed?.id
        switch change {
        case .routes:
            let changedRoute = directory.update(runtimes, changed: changed)
            targetSnapshot.update(directory.preferred, runtimes: runtimes)
            guard changedRoute || changed == nil else { return }
            catalog.update(directory.preferred, runtimes: runtimes, changedHub: nil)
            attention.updateBots(directory.preferred, runtimes: runtimes, changedHub: nil)
            attention.updatePending(directory.preferred, runtimes: runtimes, changedHub: nil)
        case .latency:
            targetSnapshot.update(directory.preferred, runtimes: runtimes)
        case .sessions:
            if directory.update(runtimes, changed: changed) {
                targetSnapshot.update(directory.preferred, runtimes: runtimes)
            }
            attention.updatePending(directory.preferred, runtimes: runtimes, changedHub: hub)
        case .bots: attention.updateBots(directory.preferred, runtimes: runtimes, changedHub: hub)
        case .files: catalog.update(directory.preferred, runtimes: runtimes, changedHub: hub)
        }
    }

    var hosts: [KnownHost] { runtimes.map(\.host) }

    var scopedRuntimes: [HostRuntime] {
        if let scopeHostId, let hit = runtimes.first(where: { $0.id == scopeHostId }) {
            return [hit]
        }
        return runtimes
    }

    var scopedHost: KnownHost? {
        scopeHostId.flatMap { id in runtimes.first(where: { $0.id == id })?.host }
    }

    var scopedTargetName: String? {
        guard let scopeHostId else { return nil }
        if let direct = runtimes.first(where: { $0.id == scopeHostId }) { return direct.host.name }
        return controlTargets.first(where: { $0.hostId == scopeHostId })?.name ?? "所选设备离线"
    }

    var anyConnected: Bool { scopedControlTargets.contains(where: \.usable) }
    func pendingInboxCount(for hostId: String) -> Int {
        guard let rt = runtime(hostId) else { return 0 }
        if !rt.inboxLoaded { return max(0, rt.inboxSummary?.incoming ?? 0) }
        return rt.inboxFiles.filter { $0.isIncoming && !transferReceipts.isVerified(hostId: hostId, file: $0) }.count
    }

    var totalPendingInboxCount: Int { runtimes.reduce(0) { $0 + pendingInboxCount(for: $1.id) } }

    func inboxDeliveryState(hostId: String, file: InboxFile) -> InboxFileDeliveryState {
        transferReceipts.deliveryState(hostId: hostId, file: file)
    }

    func refreshInbox(for hostId: String) async { await runtime(hostId)?.refreshInbox() }

    func clearPausedDownload(hostId: String, file: InboxFile) {
        transferReceipts.clearPartial(hostId: hostId, file: file)
    }

    var onlineCount: Int { runtimes.filter(\.isConnected).count }

    /// 所有可控设备（直连设备 + 经由在线 Hub 1 跳跨机穿透的同网电脑，自动去重）。
    var controlTargets: [ControlTarget] { targetSnapshot.targets }

    func hostDisplayName(hostId: String, viaHostId: String?) -> String {
        if let viaHostId, let name = runtime(viaHostId)?.peerNames[hostId] { return name }
        if let direct = runtime(hostId) { return direct.host.name }
        for hub in runtimes {
            if let name = hub.peerNames[hostId] { return name }
        }
        return hostId
    }

    var scopedControlTargets: [ControlTarget] {
        if let scopeHostId {
            return controlTargets.filter { $0.hostId == scopeHostId }
        }
        return controlTargets
    }

    var totalOnlineDevicesCount: Int {
        controlTargets.filter(\.online).count
    }

    /// 全局待你处理列表（按时间倒序，按 hostId:permissionId 去重）。
    var allPendingItems: [NeedsYouItem] { attention.items }

    var scopedPendingItems: [NeedsYouItem] {
        if let scopeHostId {
            return allPendingItems.filter { $0.hostId == scopeHostId }
        }
        return allPendingItems
    }

    /// 能住助理的云服务器（直连或经电脑转发）。
    var assistantServers: [ControlTarget] { controlTargets.filter(\.hostsAssistants) }

    /// 云服务器上的所有个人助理。
    var allBots: [HostedBotItem] { attention.bots }

    var scopedBots: [HostedBotItem] {
        if let scopeHostId { return allBots.filter { $0.hostId == scopeHostId } }
        return allBots
    }

    /// 所有待审批的个人助理草稿。
    var allPendingDrafts: [HostedDraftItem] { attention.drafts }

    var scopedPendingDrafts: [HostedDraftItem] {
        if let scopeHostId { return allPendingDrafts.filter { $0.hostId == scopeHostId } }
        return allPendingDrafts
    }

    var totalAttentionCount: Int {
        allPendingItems.count + allPendingDrafts.count
    }

    var botTemplates: [BotTemplate] {
        for rt in runtimes {
            if let t = rt.botsSnapshot?.templates, !t.isEmpty { return t }
        }
        return Self.fallbackBotTemplates
    }

    /// 所有设备产出的文件与报告（直连 + 跨机穿透，按时间倒序）。
    var allFiles: [AggregatedFileItem] { catalog.all }

    func deviceFiles(hostId: String) -> [AggregatedFileItem] { catalog.files(hostId) }
    func fileCount(hostId: String) -> Int { catalog.files(hostId).count }

    var scopedFiles: [AggregatedFileItem] {
        if let scopeHostId { return deviceFiles(hostId: scopeHostId) }
        return allFiles
    }

    var scopedRunningCount: Int {
        scopedControlTargets.reduce(0) { $0 + $1.runningCount }
    }

    var scopedReadyCount: Int {
        scopedControlTargets.reduce(0) { sum, target in
            let list = sessions(hostId: target.hostId, viaHostId: target.viaHostId)
            return sum + list.filter { !$0.running && !$0.needsYou && $0.tone != .failed }.count
        }
    }

    func otherPendingCount(excludingSessionId: String, hostId: String) -> Int {
        allPendingItems.filter { !($0.hostId == hostId && $0.sessionId == excludingSessionId) }.count
    }

    func runtime(_ hostId: String) -> HostRuntime? {
        runtimes.first { $0.id == hostId }
    }

    func loadProjects(_ target: ControlTarget) async throws {
        let data = try await executionWorkspace(target: target, agentId: "", projectId: nil)
        try Task.checkCancellation()
        projects[target.hostId] = data.projects
    }

    func projectRevision(for target: ControlTarget?) -> Int {
        guard let target else { return 0 }
        return runtime(target.viaHostId ?? target.hostId)?.projectRevisions[target.hostId] ?? 0
    }

    func preferredOnlineRuntime() -> HostRuntime? {
        if let scopeHostId, let rt = runtime(scopeHostId), rt.isUsable { return rt }
        return runtimes.first(where: \.isUsable) ?? runtimes.first(where: \.isConnected) ?? runtimes.first
    }

    /// 优先选择 7×24 云端 Linux 主控节点来承载常驻个人助理，其次选择当前可用电脑。
    func preferredBotHostRuntime() -> HostRuntime? {
        if let scopeHostId, let rt = runtime(scopeHostId), rt.isUsable { return rt }
        if let linux = runtimes.first(where: { $0.isUsable && $0.host.isLinuxNode }) { return linux }
        return preferredOnlineRuntime()
    }

    // MARK: - Unified Direct + Hub-Proxied Accessors

    func targetInfo(hostId: String, viaHostId: String?) -> ControlTarget? {
        if let exact = controlTargets.first(where: { $0.hostId == hostId && $0.viaHostId == viaHostId }) {
            return exact
        }
        return controlTargets.first(where: { $0.hostId == hostId })
    }

    func isTargetUsable(hostId: String, viaHostId: String?) -> Bool {
        if let viaHostId {
            guard let hub = runtime(viaHostId), hub.isUsable else { return false }
            return hub.meshPeers.first(where: { $0.hostId == hostId })?.online == true
        }
        return runtime(hostId)?.isUsable == true
    }

    func sessions(hostId: String, viaHostId: String?) -> [SessionDigest] {
        if let viaHostId {
            return runtime(viaHostId)?.peerSessions[hostId] ?? []
        }
        return runtime(hostId)?.sessions ?? []
    }

    func sessionDetail(hostId: String, viaHostId: String?, sessionId: String) -> SessionDetail? {
        guard let rt = runtime(viaHostId ?? hostId) else { return nil }
        return detailCache.get(rt.detailKey(viaHostId == nil ? nil : hostId, sessionId))
    }

    func sessionDigest(hostId: String, viaHostId: String?, sessionId: String) -> SessionDigest? {
        sessions(hostId: hostId, viaHostId: viaHostId).first { $0.id == sessionId }
    }

    func sessionLoading(hostId: String, viaHostId: String?, sessionId: String) -> Bool {
        if let viaHostId {
            return runtime(viaHostId)?.peerLoadingSessions.contains("\(hostId):\(sessionId)") == true
        }
        return runtime(hostId)?.loadingSessionIds.contains(sessionId) == true
    }

    func sessionError(hostId: String, viaHostId: String?, sessionId: String) -> String? {
        if let viaHostId {
            return runtime(viaHostId)?.peerSessionErrors["\(hostId):\(sessionId)"]
        }
        return runtime(hostId)?.sessionErrors[sessionId]
    }

    func agentsResponse(hostId: String, viaHostId: String?) -> AgentsResponse? {
        if let viaHostId {
            return runtime(viaHostId)?.peerAgents[hostId]
        }
        return runtime(hostId)?.agents
    }

    func modelName(hostId: String, viaHostId: String?, agentId: String, modelId: String) -> String {
        if let viaHostId {
            return runtime(viaHostId)?.peerModelName(peerHostId: hostId, agentId: agentId, modelId: modelId) ?? (modelId.isEmpty ? "默认" : modelId)
        }
        return runtime(hostId)?.modelName(agentId: agentId, modelId: modelId) ?? (modelId.isEmpty ? "默认" : modelId)
    }

    func agentName(hostId: String, viaHostId: String?, agentId: String) -> String {
        if let info = agentsResponse(hostId: hostId, viaHostId: viaHostId)?.agents.first(where: { $0.id == agentId }) {
            return info.name
        }
        return agentId
    }

    /// 上次打开的主助理标识（`hostId:botId`），持久化到 UserDefaults。
    var lastOpenedBotKey: String? = UserDefaults.standard.string(forKey: "assistant.lastKey") {
        didSet { UserDefaults.standard.set(lastOpenedBotKey, forKey: "assistant.lastKey") }
    }

    func rememberOpenedBot(hostId: String, botId: String) {
        let key = "\(hostId):\(botId)"
        if lastOpenedBotKey != key {
            lastOpenedBotKey = key
        }
    }

    /// 按「上次打开 → 在线服务器上的第一个 → 第一个」选择默认主助理。
    var mainAssistant: HostedBotItem? {
        MainAssistantSelector.pick(bots: allBots, lastOpenedKey: lastOpenedBotKey) { item in
            guard let target = targetInfo(hostId: item.hostId, viaHostId: item.viaHostId) else { return false }
            return target.online
        }
    }

    /// 默认助理建在第一台在线、可写的服务器上。
    var preferredAutoCreateBotHost: ControlTarget? {
        assistantServers.first { $0.usable && $0.canConfirmWrites }
    }

    func botsSnapshot(hostId: String, viaHostId: String?) -> BotsSnapshot? {
        if let viaHostId { return runtime(viaHostId)?.peerBots[hostId] }
        return runtime(hostId)?.botsSnapshot
    }

    func schedulesSnapshot(hostId: String, viaHostId: String?) -> SchedulesSnapshot? {
        if let viaHostId { return runtime(viaHostId)?.peerSchedules[hostId] }
        return runtime(hostId)?.schedulesSnapshot
    }

    func schedulesSnapshot(for target: ControlTarget) -> SchedulesSnapshot? {
        schedulesSnapshot(hostId: target.hostId, viaHostId: target.viaHostId)
    }

    func scheduleCounts(hostId: String) -> ScheduleCounts? {
        scheduleCountsByHost[hostId]
    }

    func aiScheduleReceipt(hostId: String, sessionId: String) -> AiScheduleReceipt? {
        let key = "\(hostId):\(sessionId)"
        guard let receipt = recentAiScheduleBySession[key] else { return nil }
        if Date().timeIntervalSince(receipt.createdAt) > 3600 { return nil }
        return receipt
    }

    func dismissAiScheduleReceipt(hostId: String, sessionId: String) {
        recentAiScheduleBySession.removeValue(forKey: "\(hostId):\(sessionId)")
    }

    func updateScheduleCounts(hostId: String, counts: ScheduleCounts) {
        guard scheduleCountsByHost[hostId] != counts else { return }
        scheduleCountsByHost[hostId] = counts
        recomputeScheduleAttentionBadge()
    }

    private func recomputeScheduleAttentionBadge() {
        let liveIds = Set(runtimes.map(\.id) + runtimes.flatMap { $0.meshPeers.filter { $0.revoked != true }.map(\.hostId) })
        for key in Array(scheduleCountsByHost.keys) where !liveIds.contains(key) {
            scheduleCountsByHost.removeValue(forKey: key)
        }
        let next = scheduleCountsByHost.values.reduce(0) { $0 + $1.attention }
        if totalScheduleAttentionCount != next {
            totalScheduleAttentionCount = next
        }
    }

    /// 在线服务器的助理列表是否都已拉取完成，避免刚连接还没收到 bots.list 时误自动创建重复助理。
    var allOnlineHostsLoadedBots: Bool {
        let usableTargets = assistantServers.filter(\.usable)
        guard !usableTargets.isEmpty else { return false }
        return usableTargets.allSatisfy { target in
            if let via = target.viaHostId {
                return runtime(via)?.peerBots[target.hostId] != nil
            }
            return runtime(target.hostId)?.botsSnapshot != nil
        }
    }

    func botItem(hostId: String, viaHostId: String?, botId: String) -> HostedBotItem? {
        allBots.first { $0.hostId == hostId && $0.viaHostId == viaHostId && $0.bot.id == botId }
            ?? allBots.first { $0.hostId == hostId && $0.bot.id == botId }
    }

    /// 解析 Bot 工作台账里某次执行所在的实际路由（兼容本机执行与云端 Bot 调度到 Mac/Windows 的跨机执行）。
    func resolveLedgerRoute(botHostId: String, botViaHostId: String?, targetHostId: String) -> (hostId: String, viaHostId: String?) {
        if targetHostId == "local" || targetHostId == botHostId {
            return (botHostId, botViaHostId)
        }
        if let route = controlTargets.first(where: { $0.hostId == targetHostId && $0.usable }) {
            return (route.hostId, route.viaHostId)
        }
        if botViaHostId == nil {
            return (targetHostId, botHostId)
        }
        return (targetHostId, botViaHostId)
    }

    func createSession(hostId: String, viaHostId: String? = nil, params: [String: JSONValue] = [:],
                       useWorktree: Bool? = nil, worktreeBranch: String? = nil) async throws -> SessionDetail {
        let service = SessionService(rpc: TargetRPC(model: self, hostId: hostId, viaHostId: viaHostId))
        return try await service.createSession(params: params, useWorktree: useWorktree, worktreeBranch: worktreeBranch)
    }

    func callTarget<T: Decodable>(
        hostId: String,
        viaHostId: String?,
        method: String,
        params: [String: JSONValue] = [:],
        as type: T.Type,
        timeout: Double = 45
    ) async throws -> T {
        if let viaHostId {
            guard let hub = runtime(viaHostId) else { throw RemoteError(code: "offline", message: "主控节点未连接") }
            return try await hub.callPeer(hostId, method: method, params: params, as: type, timeout: timeout)
        }
        guard let rt = runtime(hostId) else { throw RemoteError(code: "offline", message: "设备未连接") }
        return try await rt.connection.call(method, params, as: type, timeout: timeout)
    }

    @discardableResult
    func callTargetRaw(
        hostId: String,
        viaHostId: String?,
        method: String,
        params: [String: JSONValue] = [:],
        timeout: Double = 45
    ) async throws -> JSONValue {
        if let viaHostId {
            guard let hub = runtime(viaHostId) else { throw RemoteError(code: "offline", message: "主控节点未连接") }
            return try await hub.callPeerRaw(hostId, method: method, params: params, timeout: timeout)
        }
        guard let rt = runtime(hostId) else { throw RemoteError(code: "offline", message: "设备未连接") }
        return try await rt.connection.call(method, params, timeout: timeout)
    }

    // MARK: - lifecycle & hosts

    func connectAll() {
        refreshPublicData()
        lanDiscovery.start()
        for rt in runtimes { rt.connection.start() }
    }

    func handleForegroundActive() {
        refreshPublicData()
        lanDiscovery.start()
        for rt in runtimes { rt.connection.handleForegroundResume() }
    }

    func suspendAll() {
        lanDiscovery.stop()
        for rt in runtimes { rt.connection.suspend() }
    }

    func reconnectAll() {
        for rt in scopedRuntimes { rt.connection.reconnectNow() }
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            for rt in runtimes where rt.isConnected {
                group.addTask { await rt.bootstrap() }
            }
        }
    }

    func makePairingConnection(_ link: PairingLink) -> HostConnection {
        lanDiscovery.start()
        let host = KnownHost(
            hostId: link.hostId,
            hostStatic: link.hostStatic,
            relays: link.relays,
            addresses: link.addresses,
            name: link.hostName
        )
        let conn = HostConnection(host: host, identity: identity, pairing: link)
        let hid = link.hostId
        conn.lanEndpointProvider = { [weak self] in self?.lanDiscovery.endpoint(for: hid) }
        conn.isOnWiFiProvider = { [weak self] in
            guard let self, self.lanDiscovery.isPathKnown else { return nil }
            return self.lanDiscovery.isOnWiFi
        }
        conn.networkGenerationProvider = { [weak self] in self?.lanDiscovery.networkGeneration ?? 0 }
        return conn
    }

    func adoptPaired(_ conn: HostConnection) throws {
        let host = conn.host
        let nextHosts = [host] + runtimes.map(\.host).filter { $0.hostId != host.hostId }
        try KnownHostStore.save(nextHosts)
        if let idx = runtimes.firstIndex(where: { $0.id == host.hostId }) {
            discard(runtimes[idx])
            runtimes[idx].connection.suspend()
            runtimes.remove(at: idx)
        }
        let rt = bindRuntime(host, connection: conn)
        runtimes.insert(rt, at: 0)
        if let active = subscriptions.active, active.viaHostId ?? active.hostId == rt.id {
            switchSubscription(from: nil, to: active)
        }
        Task { await rt.bootstrap() }
    }

    /// 电脑带来的设备由手机自己直接连接，电脑关机也不影响。
    private func adoptIntroduced(by hub: HostRuntime) {
        let fresh = KnownHost.introduced(by: hub.host, peers: hub.meshPeers, known: Set(runtimes.map(\.id)))
        guard !fresh.isEmpty else { return }
        for host in fresh {
            let rt = makeRuntime(for: host)
            runtimes.append(rt)
            rt.connection.start()
        }
        persistHosts()
    }

    @discardableResult
    private func dropHosts(_ gone: (KnownHost) -> Bool) -> Bool {
        do {
            try KnownHostStore.save(runtimes.map(\.host).filter { !gone($0) })
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: "移除失败：\(error.localizedDescription)", isError: true)
            return false
        }
        for rt in runtimes where gone(rt.host) {
            subscriptions.remove(hostId: rt.id)
            discard(rt)
            rt.connection.suspend()
            if scopeHostId == rt.id { scopeHostId = nil }
            scheduleCountsByHost.removeValue(forKey: rt.id)
            recentAiScheduleBySession = recentAiScheduleBySession.filter { $0.value.hostId != rt.id }
        }
        runtimes.removeAll { gone($0.host) }
        recomputeScheduleAttentionBadge()
        return true
    }

    /// 移除一台电脑时，由它自动互联的设备也一起移除。
    func removeHost(_ hostId: String) {
        guard runtimes.contains(where: { $0.id == hostId }) else { return }
        if dropHosts({ $0.hostId == hostId || $0.introducedBy == hostId }) { showToast(icon: "trash", text: "已移除设备") }
    }

    func renameThisDevice(_ newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(clean, forKey: "device.name")
        let effective = DeviceIdentity.deviceName
        for rt in runtimes where rt.isConnected { rt.connection.renameThisDevice(effective) }
    }

    private func discard(_ rt: HostRuntime) {
        rt.changed = nil
        rt.store.reset()
        rt.catalogRequests.cancel { _ in true }
        fileRepository.invalidate(hostId: rt.id)
        detailCache.drop(hub: rt.id)
    }

    private func makeRuntime(for host: KnownHost) -> HostRuntime {
        let conn = HostConnection(host: host, identity: identity)
        let hid = host.hostId
        conn.lanEndpointProvider = { [weak self] in self?.lanDiscovery.endpoint(for: hid) }
        conn.isOnWiFiProvider = { [weak self] in
            guard let self, self.lanDiscovery.isPathKnown else { return nil }
            return self.lanDiscovery.isOnWiFi
        }
        conn.networkGenerationProvider = { [weak self] in self?.lanDiscovery.networkGeneration ?? 0 }
        return bindRuntime(host, connection: conn)
    }

    private func bindRuntime(_ host: KnownHost, connection conn: HostConnection) -> HostRuntime {
        let rt = HostRuntime(host: host, connection: conn, detailCache: detailCache, catalogLimiter: catalogLimiter)
        rt.changed = { [weak self, weak rt] change in
            guard let rt else { return }
            self?.updateSnapshots(change, changed: rt)
        }
        rt.invalidateFiles = { [weak self] id in self?.fileRepository.invalidate(hostId: id) }
        rt.onHostUpdated = { [weak self] _ in self?.persistHosts() }
        rt.onPeersChanged = { [weak self, weak rt] in
            guard let self, let rt else { return }
            self.adoptIntroduced(by: rt)
        }
        rt.onRemovedByHost = { [weak self, weak rt] in
            // 自动互联的设备收回后不留痕迹，手动配对的保留提示。
            guard let self, let rt, rt.host.introducedBy != nil else { return }
            Task { @MainActor in self.dropHosts { $0.hostId == rt.id } }
        }
        rt.onInboxUpdated = { [weak self, weak rt] files, notify in
            guard notify, let self, let rt, self.runtime(rt.id) === rt else { return }
            let count = self.transferReceipts.takeNewIncoming(hostId: rt.id, files: files)
            guard count > 0 else { return }
            self.showToast(icon: "tray.and.arrow.down", text: "「\(rt.host.name)」有 \(count) 个新文件待保存，可在「文件互传」中查看")
        }
        rt.onNotificationEvent = { [weak self, weak rt] prev, next in
            guard let self, let rt else { return }
            self.handleSessionNotification(hostId: rt.id, hostName: rt.host.name, previous: prev, current: next)
        }
        rt.onPeerNotificationEvent = { [weak self, weak rt] peerHostId, prev, next in
            guard let self, let rt else { return }
            guard let route = self.targetInfo(hostId: peerHostId, viaHostId: nil), route.viaHostId == rt.id else { return }
            self.handleSessionNotification(hostId: peerHostId, hostName: route.name, previous: prev, current: next)
        }
        rt.onSessionsSynced = { [weak self] in
            self?.syncLiveActivity()
        }
        rt.onScheduleSnapshot = { [weak self] targetHostId, snap in
            self?.handleScheduleSnapshot(hostId: targetHostId, snap: snap)
        }
        rt.onScheduleNotice = { [weak self] targetHostId, channel, event in
            self?.handleScheduleNotice(hostId: targetHostId, channel: channel, event: event)
        }
        return rt
    }

    private func persistHosts() {
        do {
            try KnownHostStore.save(runtimes.map(\.host))
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: "保存电脑列表失败：\(error.localizedDescription)", isError: true)
        }
    }

    func showToast(icon: String, text: String, isError: Bool = false) {
        toastTask?.cancel()
        withAnimation(.snappy(duration: 0.22)) {
            toast = ToastMessage(icon: icon, text: text, isError: isError)
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { self?.toast = nil }
        }
    }

    private static let fallbackBotTemplates: [BotTemplate] = [
        BotTemplate(
            id: "assistant", handle: "assistant", name: "个人总助理", avatar: "sparkles", accent: "#2563EB",
            description: "日常工作台总管：理解本地项目、整理文档与待办、跨设备派发任务并自动汇总结果。",
            permissionCeiling: "confirm_writes", requireApprovalForWrites: true, targetHostId: "auto",
            allowedPlatforms: [], rateLimits: BotRateLimits(maxActionsPerHour: 30, maxActionsPerDay: 150, cooldownSec: 10), roleMarkdown: ""
        ),
        BotTemplate(
            id: "coder", handle: "coder", name: "代码架构助手", avatar: "bot", accent: "#7C3AED",
            description: "专注代码仓库分析、Git Diff 审查、单测编写与重构建议，遵守写入审批机制。",
            permissionCeiling: "confirm_writes", requireApprovalForWrites: true, targetHostId: "local",
            allowedPlatforms: [], rateLimits: BotRateLimits(maxActionsPerHour: 30, maxActionsPerDay: 150, cooldownSec: 10), roleMarkdown: ""
        ),
        BotTemplate(
            id: "office", handle: "office", name: "文档与汇报助手", avatar: "pen", accent: "#059669",
            description: "输出 Markdown / Word / PPT 大纲、会议纪要与结构化表格，并生成可预览本地文件。",
            permissionCeiling: "confirm_writes", requireApprovalForWrites: true, targetHostId: "auto",
            allowedPlatforms: [], rateLimits: BotRateLimits(maxActionsPerHour: 20, maxActionsPerDay: 100, cooldownSec: 15), roleMarkdown: ""
        ),
    ]
}

/// A single destination for paired management RPCs. Omit absent parameters so the
/// bridge can distinguish undefined from explicit null (notably expectedHead).
@MainActor struct TargetRPC {
    let hostId: String
    let invoke: (String, [String: JSONValue], Double) async throws -> JSONValue

    init(hostId: String, invoke: @escaping (String, [String: JSONValue], Double) async throws -> JSONValue) {
        self.hostId = hostId
        self.invoke = invoke
    }

    init(model: AppModel, hostId: String, viaHostId: String?) {
        self.init(hostId: hostId) { method, params, timeout in
            let via = viaHostId ?? model.targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
            guard model.isTargetUsable(hostId: hostId, viaHostId: via) else {
                throw RemoteError(code: "offline", message: "设备离线，请重连后重试")
            }
            return try await model.callTargetRaw(hostId: hostId, viaHostId: via, method: method, params: params, timeout: timeout)
        }
    }

    func call<T: Decodable>(_ method: String, _ params: [String: JSONValue?] = [:], timeout: Double = 35) async throws -> T {
        var args = params.compactMapValues { $0 }
        args["expectedHostId"] = .string(hostId)
        return try await invoke(method, args, timeout).decode(T.self)
    }

    static func requireConfirmation(_ confirmed: Bool) throws {
        guard confirmed else { throw RemoteError(code: "CONFIRM_REQUIRED", message: "请先确认操作") }
    }
}
