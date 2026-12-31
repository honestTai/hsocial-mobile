import CryptoKit
import Foundation
import Network
import Observation

struct RemoteError: LocalizedError, CustomStringConvertible, CustomDebugStringConvertible {
    let code: String
    let message: String
    let detail: JSONValue?

    init(code: String, message: String, detail: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.detail = detail
    }

    var errorDescription: String? { message }
    // Keep the single-use confirmation detail out of diagnostic strings.
    var description: String { "\(code): \(message)" }
    var debugDescription: String { description }
}

/// Mirrors bridge/file-preview-error.mjs. A general size error (for example an
/// oversized upload) does not automatically grant a downloadable file target.
struct FilePreviewTooLargeInfo: Equatable, Sendable {
    let downloadTarget, name, relPath, ext, kind, mime: String
    let size: Int

    init?(detail: JSONValue?) {
        guard case .string(let target) = detail?["downloadTarget"], target.utf16.count <= 2048,
              let file = detail?["file"], file["id"] == nil || file["id"] == .string(target),
              case .string(let name) = file["name"], case .string(let relPath) = file["relPath"],
              case .string(let ext) = file["ext"], case .string(let kind) = file["kind"],
              case .string(let mime) = file["mime"], case .number(let bytes) = file["size"],
              let size = Int(exactly: bytes), size > 8 * 1024 * 1024, size <= 9_007_199_254_740_991,
              target.range(of: #"^(?:session-files/[A-Za-z0-9_-]{1,80}|project-exports/prj_[A-Za-z0-9_-]+|home-exports|workspace)/"#, options: .regularExpression) != nil,
              target.range(of: #"[\\:\p{Cc}\p{Cf}]"#, options: .regularExpression) == nil,
              ext.range(of: #"^(?:\.[A-Za-z0-9_-]{1,24})?\z"#, options: .regularExpression) != nil,
              kind.range(of: #"^[A-Za-z0-9_-]{1,32}\z"#, options: .regularExpression) != nil,
              mime.range(of: #"^[A-Za-z0-9_.+-]{1,40}/[A-Za-z0-9_.+-]{1,100}\z"#, options: .regularExpression) != nil else { return nil }
        let parts = target.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.last == Substring(name), parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
              relPath == (target.hasPrefix("session-files/") ? parts.dropFirst(2).joined(separator: "/") : target) else { return nil }
        self.downloadTarget = target
        self.name = name
        self.relPath = relPath
        self.ext = ext
        self.kind = kind
        self.mime = mime
        self.size = size
    }

    var safeDetail: JSONValue {
        ["downloadTarget": .string(downloadTarget), "file": ["id": .string(downloadTarget), "name": .string(name),
            "relPath": .string(relPath), "ext": .string(ext), "kind": .string(kind), "mime": .string(mime), "size": .from(size)]]
    }
}

extension RemoteError {
    var tooLargeInfo: FilePreviewTooLargeInfo? {
        code == "too_large" ? FilePreviewTooLargeInfo(detail: detail) : nil
    }
}

/// 一轮中继连接尝试队列（自建优先，同类按延迟排序）。
struct RelayRound: Equatable, Sendable {
    private(set) var remaining: [String]

    init(candidates: [String], probes: [String: Int?], droppedOrigin: String? = nil, officialOrigins: Set<String> = []) {
        let ranked = RelaySelector.rank(candidates: candidates, probes: probes, officialOrigins: officialOrigins)
        self.remaining = RelaySelector.prioritizedAfterDrop(ranked: ranked, droppedOrigin: droppedOrigin, officialOrigins: officialOrigins)
    }

    mutating func next() -> String? {
        guard !remaining.isEmpty else { return nil }
        return remaining.removeFirst()
    }
}

/// 纯函数式多中继排序与切换判定，便于单元测试。
enum RelaySelector {
    /// 自建优先，同类按延迟升序，不可达排同类最后，同延迟保持原顺序。
    static func rank(candidates: [String], probes: [String: Int?], officialOrigins: Set<String> = []) -> [String] {
        var seen = Set<String>()
        let unique = candidates.compactMap { raw -> String? in
            guard let clean = ShortPairingCode.normalizedRelayOrigin(raw), seen.insert(clean).inserted else { return nil }
            return clean
        }
        return unique.enumerated().sorted { lhs, rhs in
            let official = officialOrigins.contains(lhs.element)
            if official != officialOrigins.contains(rhs.element) { return !official }
            let lMs = probes[lhs.element] ?? nil
            let rMs = probes[rhs.element] ?? nil
            switch (lMs, rMs) {
            case let (a?, b?):
                return a == b ? lhs.offset < rhs.offset : a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// 排在前面的中继掉线后，同类中优先尝试其它中继。
    static func prioritizedAfterDrop(ranked: [String], droppedOrigin: String?, officialOrigins: Set<String> = []) -> [String] {
        guard let droppedOrigin, ranked.count > 1 else { return ranked }
        guard ranked.contains(droppedOrigin) else { return ranked }
        var others = ranked.filter { $0 != droppedOrigin }
        let index = officialOrigins.contains(droppedOrigin) ? others.endIndex : others.firstIndex(where: officialOrigins.contains) ?? others.endIndex
        others.insert(droppedOrigin, at: index)
        return others
    }

    /// 只有新中继比当前中继至少快 30 ms 且快至少 30% 时才切换，避免来回抖动。
    static func shouldSwitchToFasterRelay(
        currentOrigin: String,
        currentLatencyMs: Int?,
        candidateOrigin: String,
        candidateLatencyMs: Int?
    ) -> Bool {
        guard candidateOrigin != currentOrigin,
              let current = currentLatencyMs, current > 0,
              let candidate = candidateLatencyMs, candidate > 0 else {
            return false
        }
        let saved = current - candidate
        return saved >= 30 && saved * 100 >= current * 30
    }

    @MainActor static func displayName(for origin: String) -> String {
        if ShortPairingCode.isOfficialRelay(origin) { return "官方免费中继" }
        let host = URL(string: origin)?.host?.lowercased() ?? origin
        let firstLabel = host.split(separator: ".").first.map(String.init) ?? host
        if firstLabel == "hk" || firstLabel.hasPrefix("hk-") || firstLabel.hasPrefix("hongkong") {
            return "香港中继"
        }
        if firstLabel == "sg" || firstLabel.hasPrefix("sg-") || firstLabel.hasPrefix("singapore") {
            return "新加坡中继"
        }
        if firstLabel == "jp" || firstLabel.hasPrefix("jp-") || firstLabel.hasPrefix("tokyo") {
            return "日本中继"
        }
        if firstLabel == "us" || firstLabel.hasPrefix("us-") {
            return "美国中继"
        }
        if firstLabel == "eu" || firstLabel.hasPrefix("eu-") {
            return "欧洲中继"
        }
        return host
    }
}

/// 当前实际生效的传输通道（局域网直连优先，不通时回落最快可达中继）。
enum ActiveTransport: Equatable {
    case lan(label: String)
    case relay(origin: String)

    var isLan: Bool {
        if case .lan = self { return true }
        return false
    }

    var relayOrigin: String? {
        if case .relay(let origin) = self { return origin }
        return nil
    }

    @MainActor var relayHost: String? {
        guard let origin = relayOrigin else { return nil }
        return ShortPairingCode.isOfficialRelay(origin) ? "官方免费中继" : URL(string: origin)?.host ?? origin
    }

    @MainActor var displayLabel: String {
        switch self {
        case .lan: return "局域网"
        case .relay(let origin): return RelaySelector.displayName(for: origin)
        }
    }

    @MainActor var shortLabel: String {
        switch self {
        case .lan: return "局域网直连"
        case .relay(let origin): return RelaySelector.displayName(for: origin)
        }
    }

    var compactBadgeLabel: String {
        switch self {
        case .lan: return "局域网"
        case .relay: return "中继"
        }
    }

    @MainActor var routeLabel: String {
        switch self {
        case .lan(let label): return label
        case .relay(let origin): return RelaySelector.displayName(for: origin)
        }
    }
}

/// 一台电脑的连接状态（五态连接模型 + 配对确认态）。
enum ConnectionState: Equatable {
    case idle
    case connecting
    case confirming(code: String, expiresAt: Date)
    case connected
    case reconnecting
    case hostOffline(since: Date?)
    case unreachable(String)
    case closing(code: String, message: String)

    var isConnected: Bool { self == .connected }

    var isTerminal: Bool {
        if case .closing = self { return true }
        return false
    }

    var shortLabel: String {
        switch self {
        case .idle: return "未连接"
        case .connecting: return "连接中…"
        case .confirming: return "等待电脑确认"
        case .connected: return "在线"
        case .reconnecting: return "重连中…"
        case .hostOffline: return "离线"
        case .unreachable: return "无法连接"
        case .closing(let code, _):
            if code == "removed" { return "已移除" }
            if code == "superseded" { return "已由新连接接管" }
            if code == "incompatible" { return "版本不兼容" }
            return "已拒绝"
        }
    }

    @MainActor var detailLabel: String {
        detailLabel(transport: nil)
    }

    @MainActor func detailLabel(transport: ActiveTransport?) -> String {
        switch self {
        case .idle: return "未连接"
        case .connecting: return "正在寻找电脑（局域网直连优先）…"
        case .confirming: return "请在电脑上核对 6 位数字并点允许"
        case .connected:
            if let transport {
                return "\(transport.shortLabel) · 端到端加密"
            }
            return "在线 · 端到端加密"
        case .reconnecting: return "连接中断，正在重连…"
        case .hostOffline(let since?):
            return "离线 · 上次在线 \(since.formatted(date: .omitted, time: .shortened))"
        case .hostOffline(nil): return "电脑离线"
        case .unreachable(let msg): return msg
        case .closing(_, let msg): return msg
        }
    }
}

/// 与一次性请求并行的双向数据流，由手机发起。绑定连接代际防止旧流回调误触新连接。
@MainActor
final class HostStream {
    let id: UInt32
    fileprivate let generation: Int
    fileprivate let onData: (Data) -> Void
    fileprivate var onClose: (() -> Void)?
    fileprivate weak var connection: HostConnection?

    fileprivate init(id: UInt32, generation: Int, connection: HostConnection, onData: @escaping (Data) -> Void, onClose: @escaping () -> Void) {
        self.id = id
        self.generation = generation
        self.connection = connection
        self.onData = onData
        self.onClose = onClose
    }
    func send(_ data: Data) { if onClose != nil { connection?.sendStream(id, data, gen: generation) } }
    func close() {
        guard let done = onClose else { return }
        onClose = nil
        connection?.forgetStream(id, gen: generation)
        done()
    }
}

/// 单台电脑的传输层：局域网直连 TCP（Bonjour + IPv4，优先）+ 可选客户自建中继 WebSocket 兜底 + Noise IK / IKpsk1 + 独立心跳 + 自动重连。
@MainActor
@Observable
final class HostConnection {
    private enum ActiveSocket {
        case lan(LanSocket)
        case relay(URLSessionWebSocketTask)

        var isLan: Bool {
            if case .lan = self { return true }
            return false
        }
    }

    private(set) var state: ConnectionState = .idle { didSet { if oldValue != state { onRouteChanged?() } } }
    private(set) var host: KnownHost
    private(set) var activeTransport: ActiveTransport? { didSet { if oldValue != activeTransport { onRouteChanged?() } } }
    private(set) var dialingHint: String?
    private(set) var waitingHint: String?
    private(set) var latencyMs: Int? { didSet { if oldValue != latencyMs { onLatencyChanged?() } } }
    private(set) var welcome: WelcomePayload?

    #if targetEnvironment(simulator)
    /// Exercise the normal route observers in offline tests without opening a socket.
    func simulateConnectedRoute(_ transport: ActiveTransport, latencyMs: Int? = nil, state: ConnectionState = .connected) {
        activeTransport = transport
        self.latencyMs = latencyMs
        self.state = state
    }
    #endif

    /// 兼容属性别名。
    var relayLatencyMs: Int? { latencyMs }

    var detailStatusLabel: String {
        state.detailLabel(transport: activeTransport)
    }

    @ObservationIgnored var lanEndpointProvider: (() -> NWEndpoint?)?
    @ObservationIgnored var isOnWiFiProvider: (() -> Bool?)?
    @ObservationIgnored var networkGenerationProvider: (() -> Int)?
    @ObservationIgnored var onRouteChanged: (() -> Void)?
    @ObservationIgnored var onLatencyChanged: (() -> Void)?
    @ObservationIgnored var onSessionPush: ((SessionPush) -> Void)?
    @ObservationIgnored var onEvent: ((JSONValue) -> Void)?
    @ObservationIgnored var onConnected: ((WelcomePayload) -> Void)?
    @ObservationIgnored var onRemoved: (() -> Void)?
    @ObservationIgnored var onRenamed: ((String) -> Void)?

    private struct RelayProbeCache {
        let probedAt: Date
        let networkGeneration: Int
        let latencies: [String: Int?]
    }

    private static let relayProbeCacheTTL: TimeInterval = 60
    private static let lanHeadStartWithRelayMs: Int = 350
    nonisolated private static let relayProbeGraceMs: Int = 150
    private static let foregroundProbeDeadlineMs: Int = 1500
    private static let pingIdleSec: TimeInterval = 8
    private static let outboundKeepaliveSec: TimeInterval = 12
    private static let pongTimeoutSec: TimeInterval = 4

    @ObservationIgnored private let identity: DeviceIdentity
    @ObservationIgnored private let purpose: String?
    @ObservationIgnored private var pairing: PairingLink?
    @ObservationIgnored private let urlSession = URLSession(configuration: .default)
    @ObservationIgnored private let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 2
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()
    @ObservationIgnored private var activeSocket: ActiveSocket?
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var didFallbackToRelay = false
    @ObservationIgnored private var relayRound: RelayRound?
    @ObservationIgnored private var relayProbeCache: RelayProbeCache?
    @ObservationIgnored private var lastDroppedRelayOrigin: String?
    @ObservationIgnored private var handshake: NoiseHandshake?
    @ObservationIgnored private var channel: SecureChannel?
    @ObservationIgnored private var receiver: FrameReceiver?
    private let pending = RPCDispatcher()
    @ObservationIgnored private var assetPolicy = WorkspaceAssetPolicy()
    @ObservationIgnored private var nextId = 1
    @ObservationIgnored private var streams: [UInt32: HostStream] = [:]
    @ObservationIgnored private var nextStream: UInt32 = 1
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var dialTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var roundTask: Task<Void, Never>?
    @ObservationIgnored private var keepaliveTask: Task<Void, Never>?
    @ObservationIgnored private var healthProbeTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectingTimer: Task<Void, Never>?
    @ObservationIgnored private var lastInboundAt = Date()
    @ObservationIgnored private var lastOutboundAt = Date()
    @ObservationIgnored private var pingSentAt: Date?
    @ObservationIgnored private var latencyProbeSentAt: Date?
    @ObservationIgnored private var latencyWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var wantsConnection = false
    @ObservationIgnored private var wasEverConnected = false
    @ObservationIgnored private var upgradeTask: Task<Void, Never>?
    /// 换回直连失败（例如旧地址已属于别的设备）后逐步拉长间隔，避免来回切线。
    @ObservationIgnored private var upgradeDelay: Double = 15

    /// `purpose` 为 "screen" 时，这条连接只用来投屏。
    init(host: KnownHost, identity: DeviceIdentity, pairing: PairingLink? = nil, purpose: String? = nil) {
        self.purpose = purpose
        self.host = host
        self.identity = identity
        self.pairing = pairing
        if host.wasRemoved {
            self.state = .closing(code: "removed", message: "这台手机已被电脑移除")
        }
    }

    // MARK: - lifecycle

    func start() {
        guard !host.wasRemoved, !state.isTerminal else { return }
        wantsConnection = true
        if activeSocket == nil && dialTask == nil { open() }
    }

    func suspend() {
        wantsConnection = false
        cancelTimers()
        closeSocket(reason: "已进入后台")
        if !state.isTerminal { state = .idle }
    }

    func reconnectNow() {
        guard !host.wasRemoved else { return }
        if state.isTerminal && pairing == nil { return }
        failures = 0
        cancelTimers()
        closeSocket(reason: "正在重新连接")
        wantsConnection = true
        open()
    }

    /// App 切回前台时调用：若已有 socket（例如后台 <20s 保活窗口），立即做 1.5s 有截止健康探活，杜绝复用僵尸连接。
    func handleForegroundResume() {
        guard !host.wasRemoved, !state.isTerminal else { return }
        wantsConnection = true
        if activeSocket == nil && dialTask == nil {
            failures = 0
            open()
            return
        }
        if state.isConnected, channel != nil {
            if activeTransport?.isLan == true && isOnWiFiProvider?() == false {
                reconnectNow()
                return
            }
            probeHealthOrReconnect(deadlineMs: Self.foregroundProbeDeadlineMs)
        }
    }

    /// 系统网络路径变化联动：离开 Wi-Fi 时立即淘汰失效 LAN 并切中继；无网时暂停无效重拨；恢复网络时清零退避秒连。
    func handleNetworkChanged(hasNetwork: Bool, isOnWiFi: Bool, firstReport: Bool = false) {
        invalidateRelayProbeCache()
        guard !host.wasRemoved, !state.isTerminal else { return }
        if !hasNetwork {
            if wantsConnection {
                cancelTimers()
                if activeSocket != nil || dialTask != nil {
                    closeSocket(reason: "当前无网络连接")
                }
                state = .unreachable("当前无网络连接")
            }
            return
        }
        guard wantsConnection else { return }
        if case .confirming = state { return }
        if firstReport, activeSocket != nil || dialTask != nil {
            // A first Wi-Fi report confirms the current dial. Only a newly known cellular path
            // with a usable relay should interrupt an in-flight LAN attempt.
            guard !isOnWiFi, !host.effectiveRelays.isEmpty, activeTransport?.isLan != false else { return }
        }
        if activeTransport?.isLan == true && !isOnWiFi {
            reconnectNow()
            return
        }
        if state.isConnected, channel != nil {
            // Relay 走蜂窝/Wi-Fi 切换时 NAT 映射可能已失效：做一次 1.5s 快速探活，不通立刻切换
            probeHealthOrReconnect(deadlineMs: Self.foregroundProbeDeadlineMs)
            return
        }
        failures = 0
        reconnectNow()
    }

    /// 立即发一条加密 ping 并在限定毫秒内等待任意入站帧或 pong，超时则立刻判定断线并触发秒切。
    private func probeHealthOrReconnect(deadlineMs: Int) {
        guard state.isConnected, channel != nil else { return }
        let gen = generation
        let baselineInbound = lastInboundAt
        healthProbeTask?.cancel()
        let sentAt = Date()
        pingSentAt = sentAt
        try? sendEncrypted(.object(["type": "ping"]), gen: gen)
        healthProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(deadlineMs))
            guard !Task.isCancelled, let self, self.generation == gen, self.state.isConnected else { return }
            if self.lastInboundAt <= baselineInbound && self.pingSentAt != nil {
                self.handleDrop(code: 4408, error: nil, gen: gen)
            }
        }
    }

    private func handleLanPathLost(gen: Int) {
        guard generation == gen, activeTransport?.isLan == true else { return }
        handleDrop(code: 4408, error: LanSocket.SocketError.network("局域网路径失效"), gen: gen)
    }

    /// Bonjour 新发现设备时唤醒重连，但绝不打断正在进行中的 TCP 握手或等待确认会话。
    func nudgeForLanDiscovery() {
        guard !host.wasRemoved, !state.isTerminal, !state.isConnected else { return }
        if case .confirming = state { return }
        if activeSocket != nil || dialTask != nil { return }
        reconnectNow()
    }

    func invalidateRelayProbeCache() {
        relayProbeCache = nil
        lastDroppedRelayOrigin = nil
    }

    func updateHostInfo(_ next: KnownHost) {
        host.name = next.name
        host.addresses = next.addresses
        host.relays = next.relays
    }

    private func currentNetworkGeneration() -> Int {
        networkGenerationProvider?() ?? 0
    }

    private func cachedRelayProbes(for candidates: [String]) -> [String: Int?]? {
        guard let cache = relayProbeCache,
              cache.networkGeneration == currentNetworkGeneration(),
              Date().timeIntervalSince(cache.probedAt) < Self.relayProbeCacheTTL else {
            return nil
        }
        guard candidates.allSatisfy({ cache.latencies.keys.contains($0) }) else {
            return nil
        }
        return cache.latencies
    }

    private nonisolated static func probeSingleRelay(_ origin: String, session: URLSession) async -> Int? {
        guard let url = URL(string: "\(origin)/v1/ping") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 2)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let t0 = Date()
        do {
            let (_, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 204 else { return nil }
            return max(1, Int(Date().timeIntervalSince(t0) * 1000))
        } catch {
            return nil
        }
    }

    /// 首个可达节点返回后仅宽限 `graceMs` 毫秒收集其他快节点，绝不被不可达的 2s 死节点拖住。
    private nonisolated static func probeRelays(_ origins: [String], session: URLSession, graceMs: Int = HostConnection.relayProbeGraceMs) async -> [String: Int?] {
        let probeGate = ProbeRaceCollector(total: origins.count)
        return await withCheckedContinuation { cont in
            let tasks = origins.map { origin in
                Task {
                    let ms = await Self.probeSingleRelay(origin, session: session)
                    if let done = probeGate.record(origin: origin, latency: ms) {
                        cont.resume(returning: done)
                    } else if ms != nil && probeGate.armGrace() {
                        Task {
                            try? await Task.sleep(for: .milliseconds(graceMs))
                            if let done = probeGate.forceFinish() {
                                cont.resume(returning: done)
                            }
                        }
                    }
                }
            }
            probeGate.setOnFinish {
                for t in tasks { t.cancel() }
            }
        }
    }

    private func lanCandidates() -> [(endpoint: NWEndpoint, label: String)] {
        var out: [(NWEndpoint, String)] = []
        if let bonjour = lanEndpointProvider?() {
            out.append((bonjour, "Bonjour 局域网"))
        }
        var seen = Set<String>()
        for raw in host.addresses {
            guard let parsed = LanAddress.parse(raw), seen.insert(parsed.raw).inserted else { continue }
            out.append((parsed.endpoint, parsed.raw))
            if out.count >= 5 { break }
        }
        return out
    }

    /// 测量端到端往返延迟（在线时走加密通道 ping/pong；离线且有中继时并发探测 /v1/ping）。
    func measureLatency() async {
        if state.isConnected, channel != nil {
            let gen = generation
            latencyProbeSentAt = Date()
            try? sendEncrypted(.object(["type": "ping"]), gen: gen)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                latencyWaiter?.resume()
                latencyWaiter = cont
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    guard let self else { return }
                    if let waiter = self.latencyWaiter {
                        self.latencyWaiter = nil
                        self.latencyProbeSentAt = nil
                        waiter.resume()
                    }
                }
            }
            return
        }
        let candidates = host.effectiveRelays
        let netGen = currentNetworkGeneration()
        let gen = generation
        guard !candidates.isEmpty else { return }
        if candidates.count == 1 {
            if let ms = await Self.probeSingleRelay(candidates[0], session: probeSession),
               !Task.isCancelled, netGen == currentNetworkGeneration(), generation == gen, !state.isConnected {
                latencyMs = ms
            }
            return
        }
        let probes = await Self.probeRelays(candidates, session: probeSession)
        guard !Task.isCancelled, generation == gen, !state.isConnected, netGen == currentNetworkGeneration() else { return }
        relayProbeCache = RelayProbeCache(probedAt: Date(), networkGeneration: netGen, latencies: probes)
        if let best = RelaySelector.rank(candidates: candidates, probes: probes, officialOrigins: officialOrigins)
            .compactMap({ probes[$0] ?? nil }).first {
            latencyMs = best
        }
    }

    // MARK: - LAN-first dialer with fastest-relay fallback

    private func open() {
        dialTask?.cancel()
        generation += 1
        let gen = generation
        handshake = nil
        receiver = nil
        channel = nil
        activeTransport = nil
        didFallbackToRelay = false
        relayRound = nil
        pingSentAt = nil
        lastInboundAt = Date()
        lastOutboundAt = Date()
        if !wasEverConnected { state = .connecting } else if state != .reconnecting { state = .reconnecting }

        let relayCandidates = host.effectiveRelays
        let hasRelay = !relayCandidates.isEmpty
        let isPairing = pairing != nil
        // 蜂窝网络下且已配置中继：0ms 直接跳过历史 LAN 拨号，避免被运营商/TUN 黑洞拖住 2 秒
        let skipLanOnCellular = hasRelay && (isOnWiFiProvider?() == false)
        let lanList = skipLanOnCellular ? [] : lanCandidates()

        if lanList.isEmpty && relayCandidates.isEmpty {
            state = .unreachable("未检测到局域网地址，且未配置中继")
            scheduleRetry()
            return
        }

        if lanList.isEmpty {
            didFallbackToRelay = true
            startRelayRound(candidates: relayCandidates, gen: gen)
            return
        }

        // 阶段 1：并发探测局域网候选地址（Bonjour + 已知 IPv4）。
        // 首次配对且无中继时给 20s（留足点击 iOS「本地网络」权限弹窗的时间）；有中继兜底时仅给 350ms 局域网抢跑窗口即秒切中继。
        let lanTimeout: Duration = hasRelay ? .milliseconds(Self.lanHeadStartWithRelayMs) : (isPairing ? .seconds(20) : .seconds(5))
        let targetSummary = lanList.map(\.label).prefix(2).joined(separator: " / ")
        dialingHint = targetSummary
        waitingHint = nil
        dialTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await Self.raceLanCandidates(
                lanList,
                timeout: lanTimeout,
                failFastOnHardWaiting: hasRelay,
                onWaiting: { [weak self] reason in
                    Task { @MainActor in
                        guard let self, self.generation == gen else { return }
                        self.waitingHint = reason
                    }
                }
            )
            guard !Task.isCancelled, self.generation == gen, self.wantsConnection else {
                outcome.winner?.0.close()
                return
            }
            self.dialTask = nil
            self.waitingHint = nil
            if let (sock, rttMs) = outcome.winner {
                self.dialingHint = sock.displayLabel
                self.attachLanSocket(sock, rttMs: rttMs, gen: gen)
            } else if !self.host.effectiveRelays.isEmpty {
                self.didFallbackToRelay = true
                self.startRelayRound(candidates: self.host.effectiveRelays, gen: gen)
            } else {
                let err = outcome.lastError ?? LanSocket.SocketError.timeout(targetSummary)
                self.handleDrop(code: 4404, error: err, gen: gen)
            }
        }
    }

    /// 单个中继直接连（不额外探测）；多个中继并发 GET /v1/ping 测速后按最快顺序依次尝试。
    private func startRelayRound(candidates: [String], gen: Int) {
        guard generation == gen, !candidates.isEmpty else { return }
        if candidates.count == 1 {
            relayRound = nil
            lastDroppedRelayOrigin = nil
            openRelay(origin: candidates[0], gen: gen)
            return
        }

        if let cached = cachedRelayProbes(for: candidates) {
            beginRankedRelays(candidates: candidates, probes: cached, gen: gen)
            return
        }

        dialingHint = "正在选择中继…"
        let session = probeSession
        dialTask = Task { [weak self] in
            guard let self else { return }
            let netGen = self.currentNetworkGeneration()
            let probes = await Self.probeRelays(candidates, session: session)
            guard !Task.isCancelled, self.generation == gen, self.wantsConnection else { return }
            self.dialTask = nil
            guard netGen == self.currentNetworkGeneration() else { return self.startRelayRound(candidates: self.host.effectiveRelays, gen: gen) }
            self.relayProbeCache = RelayProbeCache(probedAt: Date(), networkGeneration: netGen, latencies: probes)
            self.beginRankedRelays(candidates: candidates, probes: probes, gen: gen)
        }
    }

    private var officialOrigins: Set<String> { ShortPairingCode.routes().catalog }

    private func beginRankedRelays(candidates: [String], probes: [String: Int?], gen: Int) {
        guard generation == gen else { return }
        var round = RelayRound(candidates: candidates, probes: probes, droppedOrigin: lastDroppedRelayOrigin, officialOrigins: officialOrigins)
        lastDroppedRelayOrigin = nil
        guard let first = round.next() else {
            relayRound = nil
            handleDrop(code: 4404, error: nil, gen: gen)
            return
        }
        relayRound = round
        openRelay(origin: first, gen: gen, probedMs: probes[first] ?? nil)
    }

    private func switchToRelay(_ origin: String) {
        guard !host.wasRemoved, !state.isTerminal else { return }
        failures = 0
        cancelTimers()
        closeSocket(reason: "正在切换中继")
        wantsConnection = true
        generation += 1
        let gen = generation
        state = .reconnecting
        didFallbackToRelay = true
        let others = host.effectiveRelays.filter { $0 != origin }
        relayRound = RelayRound(candidates: others, probes: relayProbeCache?.latencies ?? [:], officialOrigins: officialOrigins)
        openRelay(origin: origin, gen: gen, probedMs: relayProbeCache?.latencies[origin] ?? nil)
    }

    /// 走中继时在后台探测局域网以及明显更快的中继（至少快 30ms 且快 30%），仅在无请求且无活跃视频流时切换，绝不打断正在看的 4K 远程桌面。
    private func scheduleLanUpgrade(gen: Int) {
        upgradeTask?.cancel()
        guard activeTransport?.isLan == false else { upgradeDelay = 15; return }
        upgradeTask = Task { [weak self] in
            while let wait = self?.upgradeDelay {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, self.generation == gen, self.state.isConnected else { return }
                // 活跃远程桌面/数据流期间禁止为了降延迟主动断开健康连接
                guard self.streams.isEmpty else { continue }

                // 1. 仅在 Wi-Fi/有线环境下探测局域网直连
                if self.isOnWiFiProvider?() != false {
                    let lanList = self.lanCandidates()
                    if !lanList.isEmpty {
                        let netGen = self.currentNetworkGeneration()
                        let found = await Self.raceLanCandidates(lanList, timeout: .milliseconds(Self.lanHeadStartWithRelayMs), failFastOnHardWaiting: true)
                        if let (socket, rtt) = found.winner {
                            guard !Task.isCancelled, self.generation == gen, self.state.isConnected,
                                  self.currentNetworkGeneration() == netGen, self.isOnWiFiProvider?() != false,
                                  self.pending.isEmpty, self.streams.isEmpty else { socket.close(); continue }
                            // Reuse the proven socket. A second LAN race could drop a healthy relay for nothing.
                            self.upgradeDelay = min(600, self.upgradeDelay * 2)
                            self.cancelTimers()
                            self.closeSocket(reason: "正在切换到局域网")
                            self.state = .reconnecting
                            self.didFallbackToRelay = false
                            self.attachLanSocket(socket, rttMs: rtt, gen: self.generation)
                            return
                        }
                    }
                }

                // 2. 局域网不可达时，若有多个中继则探测是否有明显更快的节点
                guard let currentOrigin = self.activeTransport?.relayOrigin else { continue }
                let candidates = self.host.effectiveRelays
                guard candidates.count > 1 else { continue }
                let netGen = self.currentNetworkGeneration()
                let probes = await Self.probeRelays(candidates, session: self.probeSession)
                guard !Task.isCancelled, self.generation == gen, self.state.isConnected else { return }
                guard self.currentNetworkGeneration() == netGen else { continue }
                self.relayProbeCache = RelayProbeCache(probedAt: Date(), networkGeneration: netGen, latencies: probes)

                let official = self.officialOrigins
                let ranked = RelaySelector.rank(candidates: candidates, probes: probes, officialOrigins: official)
                guard let bestOrigin = ranked.first(where: { (probes[$0] ?? nil) != nil }),
                      let bestMs = probes[bestOrigin] ?? nil else { continue }
                let currentMs = (probes[currentOrigin] ?? nil) ?? self.latencyMs
                guard official.contains(currentOrigin) || !official.contains(bestOrigin) else { continue }
                let preferPrivate = official.contains(currentOrigin) && !official.contains(bestOrigin)
                guard preferPrivate || RelaySelector.shouldSwitchToFasterRelay(
                    currentOrigin: currentOrigin,
                    currentLatencyMs: currentMs,
                    candidateOrigin: bestOrigin,
                    candidateLatencyMs: bestMs
                ) else { continue }

                for _ in 0..<100 where !self.pending.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled, self.generation == gen, self.currentNetworkGeneration() == netGen, self.state.isConnected, self.pending.isEmpty, self.streams.isEmpty else { continue }
                self.upgradeDelay = min(600, self.upgradeDelay * 2)
                self.switchToRelay(bestOrigin)
                return
            }
        }
    }

    private struct LanRaceOutcome {
        let winner: (LanSocket, Int)?
        let lastError: Error?
    }

    private nonisolated static func raceLanCandidates(
        _ candidates: [(endpoint: NWEndpoint, label: String)],
        timeout: Duration,
        failFastOnHardWaiting: Bool,
        onWaiting: (@Sendable (String) -> Void)? = nil
    ) async -> LanRaceOutcome {
        await withTaskGroup(of: Result<(LanSocket, Int), Error>.self) { group in
            for item in candidates {
                group.addTask {
                    let sock = LanSocket(endpoint: item.endpoint, displayLabel: item.label)
                    do {
                        let rtt = try await sock.connect(
                            timeout: timeout,
                            failFastOnHardWaiting: failFastOnHardWaiting,
                            onWaiting: onWaiting
                        )
                        return .success((sock, rtt))
                    } catch {
                        sock.close()
                        return .failure(error)
                    }
                }
            }
            var winner: (LanSocket, Int)?
            var lastError: Error?
            while let res = await group.next() {
                switch res {
                case .success(let hit):
                    winner = hit
                    group.cancelAll()
                    break
                case .failure(let err):
                    lastError = err
                }
                if winner != nil { break }
            }
            // 排干并关闭任何迟到的获胜探测，防止文件描述符泄漏
            while let late = await group.next() {
                if case .success(let hit) = late { hit.0.close() }
            }
            return LanRaceOutcome(winner: winner, lastError: lastError)
        }
    }

    private func attachLanSocket(_ sock: LanSocket, rttMs: Int, gen: Int) {
        guard generation == gen else {
            sock.close()
            return
        }
        activeSocket = .lan(sock)
        activeTransport = .lan(label: sock.displayLabel)
        latencyMs = rttMs
        lastInboundAt = Date()
        lastOutboundAt = Date()
        sock.observeViability { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleLanPathLost(gen: gen)
            }
        }
        startRoundTimeout(gen: gen)
        Task { await self.receiveLoopLan(sock, gen) }
        // 局域网直连无需中继握手，立刻发出 Noise msg1
        startNoiseHandshake(gen: gen)
    }

    private func openRelay(origin: String, gen: Int, probedMs: Int? = nil) {
        guard generation == gen else { return }
        dialingHint = RelaySelector.displayName(for: origin)
        latencyMs = probedMs
        let wsOrigin = origin.hasPrefix("https://")
            ? "wss://" + origin.dropFirst("https://".count)
            : origin.hasPrefix("http://")
                ? "ws://" + origin.dropFirst("http://".count)
                : origin
        guard let url = URL(string: "\(wsOrigin)/v1/hosts/\(host.hostId)/connect") else {
            state = .unreachable("自建中继地址无效")
            return
        }
        activeTransport = .relay(origin: origin)
        lastInboundAt = Date()

        let task = urlSession.webSocketTask(with: url)
        task.maximumMessageSize = 65536
        activeSocket = .relay(task)
        task.resume()

        let connectFrame = #"{"type":"connect","features":["drain"]}"#
        task.send(.string(connectFrame)) { [weak self] err in
            guard let err else { return }
            Task { @MainActor [weak self] in
                self?.handleDrop(code: 0, error: err, gen: gen)
            }
        }

        startRoundTimeout(gen: gen)
        Task { await self.receiveLoopRelay(task, gen) }
    }

    private func startRoundTimeout(gen: Int) {
        roundTask?.cancel()
        roundTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.generation == gen else { return }
            if case .confirming = self.state { return }
            if !self.state.isConnected {
                self.handleDrop(code: 4408, error: nil, gen: gen)
            }
        }
    }

    private func cancelTimers() {
        dialTask?.cancel()
        dialTask = nil
        retryTask?.cancel()
        roundTask?.cancel()
        keepaliveTask?.cancel()
        healthProbeTask?.cancel()
        healthProbeTask = nil
        reconnectingTimer?.cancel()
        upgradeTask?.cancel()
        if let waiter = latencyWaiter {
            latencyWaiter = nil
            latencyProbeSentAt = nil
            waiter.resume()
        }
    }

    private func closeAllStreams() {
        let active = Array(streams.values)
        streams.removeAll()
        for s in active { s.close() }
    }

    private func closeSocket(reason: String) {
        generation += 1
        dialTask?.cancel()
        dialTask = nil
        switch activeSocket {
        case .lan(let sock): sock.close()
        case .relay(let task): task.cancel(with: .normalClosure, reason: nil)
        case nil: break
        }
        activeSocket = nil
        activeTransport = nil
        relayRound = nil
        handshake = nil
        receiver = nil
        channel = nil
        pingSentAt = nil
        closeAllStreams()
        failPending(RemoteError(code: "offline", message: reason))
    }

    private func failPending(_ error: Error) {
        pending.failAll(error)
    }

    // MARK: - receive loops (LAN TCP & Relay WebSocket)

    private func receiveLoopLan(_ sock: LanSocket, _ gen: Int) async {
        while generation == gen {
            do {
                let frame = try await sock.receiveFrame()
                guard generation == gen else { return }
                lastInboundAt = Date()
                await handleBinary(frame, gen: gen)
            } catch {
                guard generation == gen else { return }
                handleDrop(code: 1000, error: error, gen: gen)
                return
            }
        }
    }

    private func receiveLoopRelay(_ task: URLSessionWebSocketTask, _ gen: Int) async {
        while generation == gen {
            do {
                let message = try await task.receive()
                guard generation == gen else { return }
                lastInboundAt = Date()
                switch message {
                case .string(let text): handleRelayText(text, gen: gen)
                case .data(let data): await handleBinary(data, gen: gen)
                @unknown default: break
                }
            } catch {
                guard generation == gen else { return }
                handleDrop(code: task.closeCode.rawValue, error: error, gen: gen)
                return
            }
        }
    }

    private func handleRelayText(_ text: String, gen: Int) {
        if text == "pong" { return }
        if text == "ping" {
            if case .relay(let task) = activeSocket {
                task.send(.string("pong")) { [weak self] err in
                    guard let err else { return }
                    Task { @MainActor [weak self] in self?.handleDrop(code: 0, error: err, gen: gen) }
                }
            }
            return
        }
        guard let data = text.data(using: .utf8),
              let msg = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        switch msg["type"]?.string {
        case "joined":
            startNoiseHandshake(gen: gen)
        case "drain":
            handleDrop(code: 1001, error: nil, gen: gen)
        default:
            break
        }
    }

    // MARK: - Noise IK / IKpsk1 & RPC framing

    private func startNoiseHandshake(gen: Int) {
        do {
            let hs = try NoiseHandshake(initiator: true, s: identity.staticKey, rs: host.hostStatic, psk: pairing?.psk)
            let msg1 = try hs.writeMessage1()
            handshake = hs
            sendBinary(msg1, gen: gen)
        } catch {
            handleDrop(code: 0, error: error, gen: gen)
        }
    }

    private func handleBinary(_ data: Data, gen: Int) async {
        if channel == nil {
            guard let hs = handshake else { return }
            do {
                let res = try hs.readMessage2(data)
                let ch = SecureChannel(send: res.send, recv: res.recv)
                receiver = FrameReceiver(ch.receiver)
                channel = ch
                handshake = nil
                let code = NoiseHandshake.pairingCode(handshakeHash: hs.handshakeHash)
                var hello: [String: JSONValue] = [
                    "type": "hello",
                    "v": 1,
                    "device": .object([
                        "name": .string(DeviceIdentity.deviceName),
                        "model": .string(DeviceIdentity.modelIdentifier),
                        "os": .string(DeviceIdentity.osDescription),
                    ]),
                ]
                if let purpose { hello["purpose"] = .string(purpose) }
                try sendEncrypted(.object(hello), gen: gen)
                // 通道建立后立刻开启心跳（包含 confirming 120s 人工核对窗口，P1-01）
                startKeepalive(gen: gen)
                if pairing != nil {
                    roundTask?.cancel()
                    state = .confirming(code: code, expiresAt: Date().addingTimeInterval(120))
                }
            } catch {
                handleDrop(code: 0, error: error, gen: gen)
            }
            return
        }

        do {
            // Both receive loops await each frame. A reconnect can interleave at
            // this suspension point, so gate binary streams as well as JSON.
            guard let receiver,
                  let message = try await receiver.receive(data, projections: pending.projections, typedEvents: onSessionPush != nil),
                  generation == gen, self.receiver === receiver else { return }
            switch message {
            case .bytes(let id, let data): streams[id]?.onData(data)
            case .control(let msg): handleChannelMessage(msg, gen: gen)
            case .event(let push): onSessionPush?(push)
            case .reply(let id, let result): pending.finish(id, result)
            case .ignored: break
            }
        } catch {
            handleDrop(code: 0, error: error, gen: gen)
        }
    }

    private func handleChannelMessage(_ msg: JSONValue, gen: Int) {
        switch msg["type"]?.string {
        case "confirming":
            if case .confirming(let code, _) = state, let ms = msg["expiresAt"]?.double {
                state = .confirming(code: code, expiresAt: Date(timeIntervalSince1970: ms / 1000))
            }
        case "welcome":
            roundTask?.cancel()
            reconnectingTimer?.cancel()
            do {
                let payload = try msg.decode(WelcomePayload.self)
                if let ver = payload.protocolVersion, ver != 1 {
                    failTerminal(code: "incompatible", message: "桌面端协议版本（v\(ver)）不兼容，请更新 App 或桌面端")
                    return
                }
                failures = 0
                wasEverConnected = true
                pairing = nil
                relayRound = nil
                welcome = payload
                host.name = payload.host.name
                host.platform = payload.host.platform
                host.version = payload.host.version
                host.headless = payload.host.headless == true || payload.host.platform.lowercased() == "linux"
                if let addrs = payload.addresses {
                    host.addresses = addrs.compactMap { LanAddress.parse($0)?.raw }
                }
                if let relays = payload.relays {
                    // 仅同步主机广播的中继列表，保留用户本地覆盖策略（relayPolicy / customRelayOrigin）
                    host.relays = relays.compactMap { ShortPairingCode.normalizedRelayOrigin($0) }
                }
                host.lastConnectedAt = Date()
                host.wasRemoved = false
                state = .connected
                onConnected?(payload)
                scheduleLanUpgrade(gen: gen)
                Task { await self.measureLatency() }
            } catch {
                failTerminal(code: "incompatible", message: "桌面端握手响应格式异常，请升级桌面端后再试")
            }
        case "closing":
            let reason = msg["reason"]?.string ?? "closed"
            if reason == "removed" {
                host.wasRemoved = true
                failTerminal(code: "removed", message: "这台手机已被电脑移除，需要重新扫码配对")
                onRemoved?()
            } else if reason == "superseded" {
                failTerminal(code: reason, message: "此设备已通过新连接接管")
            } else if reason == "rejected" || reason == "expired" || reason == "limit" {
                let text = reason == "rejected" ? "电脑拒绝了这次配对请求"
                    : reason == "expired" ? "电脑端确认已超时，请重新配对"
                    : "电脑已达最大配对数量，请先移除不用的设备"
                failTerminal(code: reason, message: text)
            } else {
                handleDrop(code: 1000, error: nil, gen: gen)
            }
        case "renamed":
            if let newName = msg["name"]?.string, !newName.isEmpty {
                UserDefaults.standard.set(newName, forKey: "device.name")
                onRenamed?(newName)
            }
        case "ping":
            try? sendEncrypted(.object(["type": "pong"]), gen: gen)
        case "pong":
            if let sent = latencyProbeSentAt ?? pingSentAt {
                latencyMs = max(1, Int(Date().timeIntervalSince(sent) * 1000))
            }
            pingSentAt = nil
            latencyProbeSentAt = nil
            if let waiter = latencyWaiter {
                latencyWaiter = nil
                waiter.resume()
            }
        case "event":
            if let event = msg["event"] { onEvent?(event) }
        default:
            break
        }
    }

    private func failTerminal(code: String, message: String) {
        wantsConnection = false
        state = .closing(code: code, message: message)
        cancelTimers()
        closeSocket(reason: message)
    }

    private func handleDrop(code: Int, error: Error?, gen: Int) {
        guard generation == gen else { return }
        generation += 1
        let nextGen = generation
        roundTask?.cancel()
        keepaliveTask?.cancel()
        healthProbeTask?.cancel()
        healthProbeTask = nil
        let wasLan = activeSocket?.isLan == true
        let droppedRelayOrigin = activeTransport?.relayOrigin
        let wasRelay = droppedRelayOrigin != nil
        switch activeSocket {
        case .lan(let sock): sock.close()
        case .relay(let task): task.cancel(with: .normalClosure, reason: nil)
        case nil: break
        }
        activeSocket = nil
        let hadChannel = channel != nil
        let wasPairing = pairing != nil
        handshake = nil
        receiver = nil
        channel = nil
        pingSentAt = nil
        // P0 修复：意外断线必须关闭所有旧 HostStream，否则远程桌面会永远卡在旧流 onClose 无法重开
        closeAllStreams()
        if let waiter = latencyWaiter {
            latencyWaiter = nil
            latencyProbeSentAt = nil
            waiter.resume()
        }

        // 局域网握手阶段就断开（例如旧 IP 已被路由器分给其它设备）且有中继：同轮立刻回落到最快中继
        if wasLan && !hadChannel && !didFallbackToRelay && wantsConnection && !state.isTerminal,
           !host.effectiveRelays.isEmpty {
            didFallbackToRelay = true
            startRelayRound(candidates: host.effectiveRelays, gen: nextGen)
            return
        }

        // 中继连接失败（例如 4404 主机不在此中继或超时）：同轮立刻顺延尝试下一个最快中继
        if wasRelay && !hadChannel && wantsConnection && !state.isTerminal,
           let nextOrigin = relayRound?.next() {
            openRelay(origin: nextOrigin, gen: nextGen, probedMs: relayProbeCache?.latencies[nextOrigin] ?? nil)
            return
        }

        // 已连通的中继突然中断：记录该节点，立即重连时优先换用其它中继
        if wasRelay && hadChannel {
            lastDroppedRelayOrigin = droppedRelayOrigin
        }

        activeTransport = nil
        failPending(RemoteError(code: "offline", message: code == 4404 ? "电脑离线" : "连接已中断"))
        if state.isTerminal { return }

        // 配对阶段任何连接失败都必须明确告知原因，绝不静默卡在「正在连接…」死循环
        if wasPairing && !hadChannel && (code == 1000 || code == 4408) {
            wantsConnection = false
            state = .closing(code: "codeNotValid", message: "配对码无效、已过期或握手超时，请在电脑上重新生成二维码")
            return
        }
        if wasPairing && hadChannel {
            wantsConnection = false
            state = .closing(code: "dropped", message: "等待电脑确认时连接断开，请重新配对")
            return
        }
        if wasPairing {
            wantsConnection = false
            let tried = droppedRelayOrigin.map { RelaySelector.displayName(for: $0) }
                ?? dialingHint ?? host.addresses.first
                ?? host.effectiveRelays.first.map { RelaySelector.displayName(for: $0) } ?? "未知地址"
            let msg: String
            if host.effectiveRelays.isEmpty {
                let extra = (error?.localizedDescription).map { "（\($0)）" } ?? ""
                msg = "无法局域网直连 \(tried)\(extra)。请确认：\n1. 手机与电脑在同一 Wi-Fi；\n2. iPhone「设置 → hsocial → 本地网络」已开启；\n3. Windows 防火墙已放行 TCP 端口 18642。"
            } else {
                // URLSession errors can include the full WebSocket endpoint.
                msg = "无法连接电脑（已尝试 \(tried)），请确认桌面端「手机端」已开启且网络可达。"
            }
            state = .closing(code: code == 4404 ? "offline" : "unreachable", message: msg)
            return
        }

        let targetState: ConnectionState
        if host.effectiveRelays.isEmpty {
            targetState = wasEverConnected
                ? .hostOffline(since: host.lastConnectedAt)
                : .unreachable("未在局域网找到电脑")
        } else if code == 4404 {
            targetState = .hostOffline(since: host.lastConnectedAt)
        } else if code == 4429 {
            targetState = .unreachable("自建中继限流，稍后重试")
        } else if let ns = error as NSError?, ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNotConnectedToInternet: targetState = .unreachable("当前无网络连接")
            case NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost: targetState = .unreachable("无法连接自建中继服务器")
            case NSURLErrorTimedOut: targetState = .unreachable("连接自建中继超时")
            default: targetState = .hostOffline(since: host.lastConnectedAt)
            }
        } else {
            targetState = .hostOffline(since: host.lastConnectedAt)
        }

        // 活跃连接断线时先进入 5 秒 reconnecting 保留界面，再切到 hostOffline / unreachable
        if wasEverConnected && hadChannel {
            state = .reconnecting
            reconnectingTimer?.cancel()
            reconnectingTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.state == .reconnecting else { return }
                self.state = targetState
            }
            failures = 0
            if wantsConnection { open() }
            return
        }

        state = targetState
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wantsConnection else { return }
        failures += 1
        let delay = min(15.0, 0.5 * pow(2.0, Double(max(0, failures - 1))))
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.wantsConnection, self.activeSocket == nil, self.dialTask == nil, !self.state.isTerminal else { return }
            self.open()
        }
    }

    /// 双向心跳：入站 8s 静默或出站 12s 静默（如持续单向推 Agent 日志）均发 ping，4s 内未回 pong 即判失效；覆盖 confirming 阶段。
    private func startKeepalive(gen: Int) {
        keepaliveTask?.cancel()
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.generation == gen, self.channel != nil else { return }
                let now = Date()
                if let sent = self.pingSentAt {
                    if now.timeIntervalSince(sent) >= Self.pongTimeoutSec {
                        self.handleDrop(code: 4408, error: nil, gen: gen)
                        return
                    }
                } else if now.timeIntervalSince(self.lastInboundAt) >= Self.pingIdleSec ||
                            now.timeIntervalSince(self.lastOutboundAt) >= Self.outboundKeepaliveSec {
                    self.pingSentAt = now
                    try? self.sendEncrypted(.object(["type": "ping"]), gen: gen)
                }
            }
        }
    }

    private func sendBinary(_ data: Data, gen: Int) {
        guard generation == gen else { return }
        lastOutboundAt = Date()
        switch activeSocket {
        case .lan(let sock):
            sock.sendFrame(data) { [weak self] err in
                guard let err else { return }
                Task { @MainActor [weak self] in
                    self?.handleDrop(code: 0, error: err, gen: gen)
                }
            }
        case .relay(let task):
            task.send(.data(data)) { [weak self] err in
                guard let err else { return }
                Task { @MainActor [weak self] in
                    self?.handleDrop(code: 0, error: err, gen: gen)
                }
            }
        case nil:
            break
        }
    }

    private func sendEncrypted(_ msg: JSONValue, gen: Int) throws {
        guard let channel else { throw RemoteError(code: "offline", message: "尚未建立加密连接") }
        for frame in try channel.sealJSON(msg) { sendBinary(frame, gen: gen) }
    }

    // MARK: - 数据流

    func openStream(onData: @escaping (Data) -> Void, onClose: @escaping () -> Void) -> HostStream? {
        guard state.isConnected, channel != nil else { return nil }
        let stream = HostStream(id: nextStream, generation: generation, connection: self, onData: onData, onClose: onClose)
        nextStream += 1
        streams[stream.id] = stream
        return stream
    }
    fileprivate func forgetStream(_ id: UInt32, gen: Int) {
        guard streams[id]?.generation == gen else { return }
        streams[id] = nil
    }
    /// 最高位标明方向，与桌面端 stream-mux.mjs 一致。
    fileprivate func sendStream(_ id: UInt32, _ data: Data, gen: Int) {
        guard generation == gen, streams[id]?.generation == gen else { return }
        guard let frames = try? channel?.sealBytes(stream: id | 0x8000_0000, data) else { return }
        for frame in frames { sendBinary(frame, gen: gen) }
    }

    // MARK: - RPC

    func call(_ method: String, _ params: [String: JSONValue] = [:], timeout: Double = 45) async throws -> JSONValue {
        try await call(method, params, as: JSONValue.self, timeout: timeout)
    }

    func call<T: Decodable>(_ method: String, _ params: [String: JSONValue] = [:], as type: T.Type, timeout: Double = 45) async throws -> T {
        try Task.checkCancellation()
        guard state.isConnected, channel != nil else {
            throw RemoteError(code: "offline", message: detailStatusLabel)
        }
        let gen = generation
        let id = nextId
        nextId += 1
        let req: JSONValue = .object(["type": "request", "id": .number(Double(id)), "method": .string(method), "params": .object(params)])
        try sendEncrypted(req, gen: gen)
        let response = try await pending.wait(id: id, projection: RPCProjection(type), timeout: timeout)
        if let result = response as? T { return result }
        if let raw = response as? JSONValue {
            let result = try raw.decode(type)
            try assetPolicy.check(result, method: method, params: params, hostId: host.hostId)
            return result
        }
        throw RemoteError(code: "response", message: "响应类型与请求不符")
    }

    func renameThisDevice(_ name: String) {
        let gen = generation
        try? sendEncrypted(.object(["type": "rename", "name": .string(name)]), gen: gen)
    }
}

/// 线程安全的多中继宽限竞速收集器：首个可达节点到达后开启短宽限窗，避免单个死节点拖住整轮连接。
private final class ProbeRaceCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private var results: [String: Int?] = [:]
    private var finished = false
    private var graceArmed = false
    private var onFinish: (@Sendable () -> Void)?

    init(total: Int) {
        self.total = total
    }

    func setOnFinish(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        let already = finished
        if !already { onFinish = action }
        lock.unlock()
        if already { action() }
    }

    func record(origin: String, latency: Int?) -> [String: Int?]? {
        lock.lock()
        if finished {
            lock.unlock()
            return nil
        }
        results[origin] = latency
        if results.count >= total {
            finished = true
            let snapshot = results
            let finishCb = onFinish
            onFinish = nil
            lock.unlock()
            finishCb?()
            return snapshot
        }
        lock.unlock()
        return nil
    }

    func armGrace() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished || graceArmed { return false }
        graceArmed = true
        return true
    }

    func forceFinish() -> [String: Int?]? {
        lock.lock()
        if finished {
            lock.unlock()
            return nil
        }
        finished = true
        let snapshot = results
        let finishCb = onFinish
        onFinish = nil
        lock.unlock()
        finishCb?()
        return snapshot
    }
}
