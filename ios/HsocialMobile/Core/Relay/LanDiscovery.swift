import Foundation
import Network
import Observation

/// 解析与校验局域网直连地址 `host:port`（支持 IPv4、[IPv6]:port、.local 主机名）。
struct LanAddress: Hashable, Sendable {
    let raw: String
    let host: String
    let port: UInt16

    static func parse(_ input: String) -> LanAddress? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 255 else { return nil }
        let hostPart: String
        let portPart: String
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]"),
                  trimmed.index(after: closeIdx) < trimmed.endIndex,
                  trimmed[trimmed.index(after: closeIdx)] == ":" else { return nil }
            hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx]).lowercased()
            portPart = String(trimmed[trimmed.index(closeIdx, offsetBy: 2)...])
        } else {
            guard let colon = trimmed.lastIndex(of: ":"),
                  trimmed.firstIndex(of: ":") == colon else { return nil }
            hostPart = String(trimmed[..<colon]).lowercased()
            portPart = String(trimmed[trimmed.index(after: colon)...])
        }
        guard !hostPart.isEmpty,
              let portNum = UInt16(portPart), portNum >= 1 else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.:_-")
        guard hostPart.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let normalized = hostPart.contains(":") ? "[\(hostPart)]:\(portNum)" : "\(hostPart):\(portNum)"
        return LanAddress(raw: normalized, host: hostPart, port: portNum)
    }

    var endpoint: NWEndpoint {
        NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )
    }
}

/// 局域网 Bonjour 自动发现（`_hsocial._tcp`）与网络切换监听。
/// 当路由器 DHCP 更换电脑 IP 时，手机按 TXT 中的 `id=<hostId>` 自动解析新地址并即时唤醒重连。
@MainActor
@Observable
final class LanDiscovery {
    private(set) var endpoints: [String: NWEndpoint] = [:]
    private(set) var isOnWiFi: Bool = false
    private(set) var hasNetwork: Bool = true
    private(set) var isPathKnown: Bool = false
    private(set) var networkGeneration: Int = 0

    @ObservationIgnored var onHostDiscovered: ((String) -> Void)?
    @ObservationIgnored var onNetworkChanged: ((Bool) -> Void)?
    @ObservationIgnored var onNetworkPathChanged: ((_ hasNetwork: Bool, _ isOnWiFi: Bool, _ generation: Int, _ firstReport: Bool) -> Void)?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private let queue = DispatchQueue(label: "app.hsocial.lan-discovery", qos: .utility)
    @ObservationIgnored private var started = false
    @ObservationIgnored private var monitorGeneration = 0
    @ObservationIgnored private var lastPathSignature: String?

    func endpoint(for hostId: String) -> NWEndpoint? {
        endpoints[hostId]
    }

    func start() {
        guard !started else { return }
        started = true
        monitorGeneration += 1
        networkGeneration += 1
        startBrowser()
        startPathMonitor()
    }

    func stop() {
        started = false
        browser?.cancel()
        browser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        endpoints.removeAll()
        isPathKnown = false
        lastPathSignature = nil
    }

    private func startBrowser() {
        let monitorID = monitorGeneration
        let params = NWParameters()
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_hsocial._tcp", domain: "local.")
        let b = NWBrowser(for: descriptor, using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var next: [String: NWEndpoint] = [:]
            for result in results {
                if case .bonjour(let txt) = result.metadata,
                   let hostId = txt["id"], !hostId.isEmpty {
                    next[hostId] = result.endpoint
                }
            }
            Task { @MainActor [weak self] in
                guard let self, self.started, self.monitorGeneration == monitorID else { return }
                let previous = self.endpoints
                self.endpoints = next
                for (hostId, endpoint) in next {
                    if previous[hostId] != endpoint {
                        self.onHostDiscovered?(hostId)
                    }
                }
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in
                    guard let self, self.started, self.monitorGeneration == monitorID else { return }
                    self.browser?.cancel()
                    self.browser = nil
                }
            }
        }
        browser = b
        b.start(queue: queue)
    }

    private func startPathMonitor() {
        let monitorID = monitorGeneration
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifi = satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            let cellular = path.usesInterfaceType(.cellular)
            let other = path.usesInterfaceType(.other)
            let sig = "\(satisfied)-\(wifi)-\(cellular)-\(other)"
            Task { @MainActor [weak self] in
                guard let self, self.started, self.monitorGeneration == monitorID else { return }
                let hadPrevious = self.lastPathSignature != nil
                let changed = self.lastPathSignature != sig
                self.isPathKnown = true
                self.hasNetwork = satisfied
                self.isOnWiFi = wifi
                if !wifi && !self.endpoints.isEmpty {
                    // 离开 Wi-Fi/有线局域网时立刻清空陈旧 Bonjour endpoint，避免重连继续盲拨旧局域网地址
                    self.endpoints.removeAll()
                }
                self.lastPathSignature = sig
                if changed {
                    if hadPrevious { self.networkGeneration += 1 }
                    self.onNetworkPathChanged?(satisfied, wifi, self.networkGeneration, !hadPrevious)
                    if satisfied {
                        self.onNetworkChanged?(wifi)
                    }
                }
            }
        }
        pathMonitor = monitor
        monitor.start(queue: queue)
    }
}
