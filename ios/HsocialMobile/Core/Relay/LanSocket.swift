import Foundation
import Network

/// 基于 Apple `Network.framework` 的局域网直连 TCP 套接字：
/// - 帧格式：`u16 BE 长度(1..65535)` + Noise 密文消息（零明文、绕过系统 HTTP 代理）
/// - 支持 `NWEndpoint.hostPort` 与 Bonjour `NWEndpoint.service`
/// - 真机兼容：默认不会在 `.waiting` 阶段立刻取消（给用户时间点击 iOS 系统「允许访问本地网络」弹窗）
final class LanSocket: @unchecked Sendable {
    enum SocketError: LocalizedError {
        case timeout(String)
        case closed
        case badFrameLength
        case network(String)

        var errorDescription: String? {
            switch self {
            case .timeout(let target): return "连接 \(target) 超时"
            case .closed: return "局域网连接已关闭"
            case .badFrameLength: return "局域网数据帧长度异常"
            case .network(let msg): return msg
            }
        }
    }

    let endpoint: NWEndpoint
    let displayLabel: String

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "app.hsocial.lan-socket", qos: .userInitiated)
    private let lock = NSLock()
    private var isClosed = false
    private var viabilityLostNotified = false

    init(endpoint: NWEndpoint, displayLabel: String) {
        self.endpoint = endpoint
        self.displayLabel = displayLabel
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        let params = NWParameters(tls: nil, tcp: tcp)
        // 仅对 Bonjour 服务发现开启 PeerToPeer（AWDL），纯 IPv4/IPv6 地址直连避免路由挂起
        if case .service = endpoint {
            params.includePeerToPeer = true
        }
        self.connection = NWConnection(to: endpoint, using: params)
    }

    /// 仅对明确的“端口被拒 / 网络不可达” POSIX 错误快速失败；本地网络权限弹窗导致的 waiting 不提前中断。
    private static func isHardUnreachable(_ err: NWError) -> Bool {
        guard case .posix(let code) = err else { return false }
        switch code {
        case .ECONNREFUSED, .ENETUNREACH, .EHOSTUNREACH, .EHOSTDOWN, .ENETDOWN:
            return true
        default:
            return false
        }
    }

    private static func describe(_ err: NWError) -> String {
        switch err {
        case .posix(let code):
            switch code {
            case .EPERM, .EACCES: return "权限被拒绝（\(code.rawValue)），请开启「本地网络」权限"
            case .ECONNREFUSED: return "端口被拒绝（\(code.rawValue)），请检查电脑端是否开启互联"
            case .EHOSTUNREACH, .ENETUNREACH: return "网络不可达（\(code.rawValue)），请确认同一 Wi-Fi 且未开启 VPN/TUN 拦截"
            case .ETIMEDOUT: return "连接超时（\(code.rawValue)）"
            default: return "\(err.localizedDescription)（POSIX \(code.rawValue)）"
            }
        default:
            return err.localizedDescription
        }
    }

    /// 建立 TCP 连接并返回握手耗时（ms）；在 `timeout` 内未就绪、遇到失败或任务被取消时立即清理并抛错。
    /// - Parameter failFastOnHardWaiting: 仅在存在自建中继兜底时设为 true，以便在 4G/5G 遇到 ECONNREFUSED/ENETUNREACH 时秒切中继。
    func connect(
        timeout: Duration,
        failFastOnHardWaiting: Bool = false,
        onWaiting: (@Sendable (String) -> Void)? = nil
    ) async throws -> Int {
        if Task.isCancelled {
            close()
            throw SocketError.closed
        }
        let start = Date()
        let label = displayLabel
        let gate = OnceGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int, Error>) in
                // 在创建 DispatchSource 之前先检查是否已取消，避免提前返回释放未激活对象。
                if gate.isCancelled || Task.isCancelled {
                    close()
                    cont.resume(throwing: SocketError.closed)
                    return
                }

                let timer = DispatchSource.makeTimerSource(queue: queue)
                let (sec, atto) = timeout.components
                let totalNs: Int64
                if sec >= Int64.max / 1_000_000_000 {
                    totalNs = Int64.max
                } else if sec <= 0 && atto <= 0 {
                    totalNs = 1_000_000
                } else {
                    totalNs = max(1_000_000, sec * 1_000_000_000 + atto / 1_000_000_000)
                }
                timer.schedule(deadline: .now() + .nanoseconds(Int(min(totalNs, Int64(Int.max)))))

                let finish: @Sendable (Result<Int, Error>) -> Void = { result in
                    guard gate.claim() else { return }
                    timer.cancel()
                    gate.clearCancelAction()
                    cont.resume(with: result)
                }

                timer.setEventHandler { [weak self] in
                    self?.close()
                    if let reason = gate.waitingReason {
                        finish(.failure(SocketError.network("\(label)：\(reason)")))
                    } else {
                        finish(.failure(SocketError.timeout(label)))
                    }
                }
                // 必须在任何可能提前 return / cancel 的分支前激活 timer，
                // 否则 libdispatch 会因释放 inactive DispatchSource 触发 SIGTRAP。
                timer.activate()

                let registered = gate.setCancelAction { [weak self] in
                    self?.close()
                    finish(.failure(SocketError.closed))
                }
                if !registered || Task.isCancelled {
                    close()
                    finish(.failure(SocketError.closed))
                    return
                }

                let started = startConnection { [weak self] state in
                    switch state {
                    case .ready:
                        self?.clearStateHandler()
                        let rtt = max(1, Int(Date().timeIntervalSince(start) * 1000))
                        finish(.success(rtt))
                    case .failed(let err):
                        self?.close()
                        finish(.failure(SocketError.network("\(label)：\(Self.describe(err))")))
                    case .waiting(let err):
                        let desc = Self.describe(err)
                        gate.setWaitingReason(desc)
                        onWaiting?(desc)
                        if failFastOnHardWaiting && Self.isHardUnreachable(err) {
                            self?.close()
                            finish(.failure(SocketError.network("\(label)：\(desc)")))
                        }
                    case .cancelled:
                        finish(.failure(SocketError.closed))
                    default:
                        break
                    }
                }
                if !started {
                    finish(.failure(SocketError.closed))
                }
            }
        } onCancel: {
            gate.cancelAndClose(self)
        }
    }

    /// 读取下一条完整 Noise 密文帧（2 字节大端长度 + payload）。
    func receiveFrame() async throws -> Data {
        let header = try await receiveExact(2)
        let length = (Int(header[0]) << 8) | Int(header[1])
        guard length >= 1, length <= 65535 else {
            close()
            throw SocketError.badFrameLength
        }
        return try await receiveExact(length)
    }

    /// 发送一条 Noise 密文帧（自动加 2 字节大端长度前缀）。
    func sendFrame(_ payload: Data, completion: @escaping @Sendable (Error?) -> Void) {
        guard payload.count >= 1, payload.count <= 65535 else {
            completion(SocketError.badFrameLength)
            return
        }
        var framed = Data(capacity: 2 + payload.count)
        framed.append(UInt8((payload.count >> 8) & 0xFF))
        framed.append(UInt8(payload.count & 0xFF))
        framed.append(payload)
        connection.send(content: framed, completion: .contentProcessed { err in
            completion(err)
        })
    }

    private func startConnection(handler: @escaping @Sendable (NWConnection.State) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isClosed { return false }
        connection.stateUpdateHandler = handler
        connection.start(queue: queue)
        return true
    }

    /// 在连接就绪后持续监听路径存活（viability）与异常状态，离开 Wi-Fi 时毫秒级通知上层切线，不等 16–19s 心跳超时。
    func observeViability(_ onLost: @escaping @Sendable () -> Void) {
        lock.lock()
        if isClosed {
            lock.unlock()
            return
        }
        viabilityLostNotified = false
        let fireOnce: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldFire = !self.isClosed && !self.viabilityLostNotified
            if shouldFire { self.viabilityLostNotified = true }
            self.lock.unlock()
            if shouldFire { onLost() }
        }
        connection.viabilityUpdateHandler = { isViable in
            if !isViable { fireOnce() }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                fireOnce()
            default:
                break
            }
        }
        lock.unlock()
    }

    private func clearStateHandler() {
        lock.lock()
        connection.stateUpdateHandler = nil
        lock.unlock()
    }

    func close() {
        lock.lock()
        let already = isClosed
        isClosed = true
        if !already {
            connection.viabilityUpdateHandler = nil
            connection.betterPathUpdateHandler = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        lock.unlock()
    }

    private func receiveExact(_ count: Int) async throws -> Data {
        var acc = Data()
        acc.reserveCapacity(count)
        while acc.count < count {
            let need = count - acc.count
            let chunk: Data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: need) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(throwing: SocketError.closed)
                    } else {
                        cont.resume(throwing: SocketError.closed)
                    }
                }
            }
            acc.append(chunk)
        }
        return acc
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private var cancelled = false
    private var cancelAction: (@Sendable () -> Void)?
    private var _waitingReason: String?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    var waitingReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return _waitingReason
    }

    func setWaitingReason(_ reason: String) {
        lock.lock()
        _waitingReason = reason
        lock.unlock()
    }

    func setCancelAction(_ action: @escaping @Sendable () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled || claimed { return false }
        cancelAction = action
        return true
    }

    func clearCancelAction() {
        lock.lock()
        cancelAction = nil
        lock.unlock()
    }

    func cancelAndClose(_ socket: LanSocket) {
        lock.lock()
        cancelled = true
        let action = cancelAction
        cancelAction = nil
        lock.unlock()
        if let action {
            action()
        } else {
            socket.close()
        }
    }

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
