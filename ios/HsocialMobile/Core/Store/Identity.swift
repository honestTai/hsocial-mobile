import CryptoKit
import Foundation
import Security
import UIKit

/// Keychain 读写封装（仅本机、首次解锁后可用、不同步 iCloud），严格区分「不存在」与临时读取错误。
enum Keychain {
    private static let service = "app.hsocial.mobile"

    enum ReadResult {
        case found(Data)
        case notFound
        case error(OSStatus)
    }

    static func readResult(_ account: String) -> ReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data { return .found(data) }
        if status == errSecItemNotFound { return .notFound }
        return .error(status)
    }

    /// 优先原子更新（SecItemUpdate），不存在时再添加，避免先删后写导致密钥丢失（P1-08）。
    @discardableResult
    static func write(_ account: String, _ data: Data) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecSuccess { return errSecSuccess }
        if updateStatus == errSecItemNotFound {
            var addItem = query
            addItem[kSecValueData as String] = data
            addItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addItem as CFDictionary, nil)
        }
        return updateStatus
    }
}

/// 本机长期身份：Curve25519 静态私钥（存 Keychain），deviceId = hex(SHA-256(staticPub)[:16])。
struct DeviceIdentity {
    let staticKey: Curve25519.KeyAgreement.PrivateKey
    let deviceId: String
    /// 非空表示 Keychain 读取异常，当前仅使用临时密钥且未覆盖原条目，避免静默变更设备身份。
    let keychainError: OSStatus?

    static func loadOrCreate() -> DeviceIdentity {
        let account = "device.static.v2"
        switch Keychain.readResult(account) {
        case .found(let raw):
            if let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw) {
                return DeviceIdentity(staticKey: key, deviceId: NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation), keychainError: nil)
            }
            // Keychain 内容损坏时才重建
            let key = Curve25519.KeyAgreement.PrivateKey()
            let st = Keychain.write(account, key.rawRepresentation)
            return DeviceIdentity(staticKey: key, deviceId: NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation), keychainError: st == errSecSuccess ? nil : st)
        case .notFound:
            let key = Curve25519.KeyAgreement.PrivateKey()
            let st = Keychain.write(account, key.rawRepresentation)
            return DeviceIdentity(staticKey: key, deviceId: NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation), keychainError: st == errSecSuccess ? nil : st)
        case .error(let status):
            // 临时读取失败（例如锁屏/系统忙）：绝不覆盖原 Keychain 条目，返回诊断状态（P1-08）
            let temp = Curve25519.KeyAgreement.PrivateKey()
            return DeviceIdentity(staticKey: temp, deviceId: NoiseHandshake.deviceId(for: temp.publicKey.rawRepresentation), keychainError: status)
        }
    }

    static var deviceName: String {
        let saved = UserDefaults.standard.string(forKey: "device.name")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let saved, !saved.isEmpty { return saved }
        return UIDevice.current.name
    }

    static var modelIdentifier: String {
        var info = utsname()
        uname(&info)
        let id = Mirror(reflecting: info.machine).children.reduce(into: "") { acc, el in
            if let v = el.value as? Int8, v != 0 { acc.append(Character(UnicodeScalar(UInt8(v)))) }
        }
        return id.isEmpty ? "iPhone" : id
    }

    static var osDescription: String {
        "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }
}

// MARK: - Pairing Link & Short Code

/// 一次性配对载荷（二进制，放在 hsocial://pair#<base64url> 之后；兼容 v1 仅中继与 v2 局域网+可选自建中继）。
struct PairingLink: Equatable {
    let hostStatic: Data      // 32B X25519 pub
    let psk: Data             // 32B Noise IKpsk1 secret
    let hostId: String        // 26-char lowercase base32
    let expiresAt: Date
    let relays: [String]      // 0...4 个客户自建中继 origin
    let addresses: [String]   // 0...8 个局域网直连 host:port
    let hostName: String

    enum ParseError: LocalizedError {
        case notPairing, unsupportedVersion, invalid, expired

        var errorDescription: String? {
            switch self {
            case .notPairing: return "这不是 hsocial 配对二维码或链接"
            case .unsupportedVersion: return "配对链接版本不兼容，请更新 App"
            case .invalid: return "配对信息不完整，请在电脑上重新生成"
            case .expired: return "配对码已过期，请在电脑上重新生成"
            }
        }
    }

    static func parse(_ text: String, allowExpired: Bool = false) throws -> PairingLink {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fragment: String
        if let hashIdx = trimmed.firstIndex(of: "#") {
            let prefix = trimmed[..<hashIdx].lowercased()
            guard prefix.hasPrefix("hsocial://pair") || prefix.hasSuffix("/pair") else { throw ParseError.notPairing }
            fragment = String(trimmed[trimmed.index(after: hashIdx)...])
        } else {
            throw ParseError.notPairing
        }
        guard let buf = Data(base64URL: fragment) else { throw ParseError.invalid }
        var off = 0
        func need(_ n: Int) throws -> Data {
            guard off + n <= buf.count else { throw ParseError.invalid }
            let slice = buf.subdata(in: off..<(off + n))
            off += n
            return slice
        }
        let ver = try need(1)[0]
        guard ver == 1 || ver == 2 else { throw ParseError.unsupportedVersion }
        let hostStatic = try need(32)
        let psk = try need(32)
        let hostId = Base32.encode(try need(16))
        let expBytes = try need(4)
        let expSec = expBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(expSec))
        let nRelays = Int(try need(1)[0])
        guard nRelays <= 4, (ver == 2 || nRelays >= 1) else { throw ParseError.invalid }
        var relays: [String] = []
        for _ in 0..<nRelays {
            let len = Int(try need(1)[0])
            guard let rawOrigin = String(data: try need(len), encoding: .ascii),
                  let origin = ShortPairingCode.normalizedRelayOrigin(rawOrigin) else { throw ParseError.invalid }
            relays.append(origin)
        }
        var addresses: [String] = []
        if ver == 2 {
            let nAddrs = Int(try need(1)[0])
            guard nAddrs <= 8 else { throw ParseError.invalid }
            for _ in 0..<nAddrs {
                let len = Int(try need(1)[0])
                guard let rawAddr = String(data: try need(len), encoding: .ascii),
                      let parsed = LanAddress.parse(rawAddr) else { throw ParseError.invalid }
                addresses.append(parsed.raw)
            }
            guard !relays.isEmpty || !addresses.isEmpty else { throw ParseError.invalid }
        }
        let nameLen = Int(try need(1)[0])
        let hostName = String(data: try need(nameLen), encoding: .utf8) ?? "我的电脑"
        if !allowExpired && expiresAt <= Date() { throw ParseError.expired }
        return PairingLink(
            hostStatic: hostStatic, psk: psk, hostId: hostId, expiresAt: expiresAt,
            relays: relays, addresses: addresses, hostName: hostName.isEmpty ? "我的电脑" : hostName
        )
    }
}

enum ShortPairingCode {
    static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    static let defaultRelay = ""
    private static let defaultRelayDefaultsKey = "pairing.relay"

    static func normalize(_ raw: String) -> String {
        raw.uppercased().filter { ch in
            !ch.isWhitespace && !["-", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}"].contains(ch)
        }
    }

    static func isValid(_ raw: String) -> Bool {
        let s = normalize(raw)
        return s.count == 8 && s.allSatisfy { alphabet.contains($0) }
    }

    static func formatted(_ raw: String) -> String {
        let s = String(normalize(raw).prefix(8))
        return s.count > 4 ? "\(s.prefix(4))-\(s.dropFirst(4))" : s
    }

    enum RedeemError: LocalizedError {
        case invalid, notFound, rateLimited, network(String)
        var errorDescription: String? {
            switch self {
            case .invalid: return "请输入 8 位配对码（如 K7M9-P4X2）"
            case .notFound: return "配对码无效或已过期，请在电脑上重新生成"
            case .rateLimited: return "尝试过于频繁，请稍后再试"
            case .network(let m): return m
            }
        }
    }

    struct RelayProbeResult: Equatable, Sendable {
        let ok: Bool
        let origin: String
        let latencyMs: Int?
        let detail: String
    }

    /// 严格校验并规范化公开中继 origin（仅允许 http/https scheme://host[:port]，拒绝 # 密钥片段、query、userinfo 和子路径）。
    static func normalizedRelayOrigin(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("#"),
              !trimmed.contains("?"),
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return nil
        }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              comps.user == nil, comps.password == nil,
              comps.percentEncodedQuery == nil,
              comps.fragment == nil,
              let encodedHost = comps.percentEncodedHost, !encodedHost.isEmpty else {
            return nil
        }
        let path = comps.path
        guard path.isEmpty || path == "/" else { return nil }
        var out = URLComponents()
        out.scheme = scheme
        out.percentEncodedHost = encodedHost.lowercased()
        out.port = comps.port
        guard let result = out.string, URL(string: result) != nil else { return nil }
        return result
    }

    // Only short-code discovery uses the catalog. Never add these origins to KnownHost.effectiveRelays.
    struct Routes {
        let catalog: Set<String>
        let active: [String]
        let custom: [String]
        var candidates: [String] { custom + active }

        init(known: [String], official: [OfficialRelayInfo]) {
            var seen = Set<String>()
            active = official.compactMap { relay in
                guard relay.status == "active", let origin = normalizedRelayOrigin(relay.url),
                      origin.hasPrefix("https://"), seen.insert(origin).inserted else { return nil }
                return origin
            }
            catalog = Set(official.compactMap { normalizedRelayOrigin($0.url) })
            seen = catalog
            custom = known.compactMap(normalizedRelayOrigin).filter { seen.insert($0).inserted }
        }

        // Only automatic discovery may expand to the official pool.
        func attempts(from raw: String) -> [String] {
            if raw.isEmpty { return candidates }
            guard let origin = normalizedRelayOrigin(raw) else { return [] }
            if catalog.contains(origin) {
                return custom.isEmpty && origin == active.first ? active : []
            }
            return [origin]
        }
    }

    @MainActor static var routes: () -> Routes = { Routes(known: [savedPrivateRelay(catalog: [])], official: []) }

    // Route construction supplies its own catalog to avoid reading routes recursively.
    @MainActor static func isOfficialRelay(_ origin: String, catalog: Set<String>? = nil) -> Bool {
        guard let clean = normalizedRelayOrigin(origin), let url = URL(string: clean) else { return false }
        // Hide the built-in endpoint even before the first catalog fetch.
        if url.host == "relay.hsocial.app" { return true }
        let origins = catalog ?? routes().catalog
        if origins.contains(clean) { return true }
        guard url.scheme == "https" else { return false }
        if url.port == 443 { return origins.contains(String(clean.dropLast(4))) }
        return url.port == nil && origins.contains(clean + ":443")
    }

    @MainActor static func savedDefaultRelay() -> String {
        routes().candidates.first ?? defaultRelay
    }

    /// 读取并清洗本机默认中继配置；若发现旧版本遗留的非法或含敏感 fragment 记录，立即清除并迁移。
    @MainActor static func savedPrivateRelay(catalog: Set<String>? = nil) -> String {
        guard let raw = UserDefaults.standard.string(forKey: defaultRelayDefaultsKey) else {
            return defaultRelay
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if !raw.isEmpty { UserDefaults.standard.removeObject(forKey: defaultRelayDefaultsKey) }
            return ""
        }
        if let clean = normalizedRelayOrigin(trimmed), !isOfficialRelay(clean, catalog: catalog) {
            if clean != raw {
                UserDefaults.standard.set(clean, forKey: defaultRelayDefaultsKey)
            }
            return clean
        }
        UserDefaults.standard.removeObject(forKey: defaultRelayDefaultsKey)
        return ""
    }

    /// 仅持久化经过严格规范化的公开中继 origin；空串表示清空，非法输入返回 nil 且不写入 UserDefaults。
    @discardableResult
    @MainActor static func saveDefaultRelay(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.set("", forKey: defaultRelayDefaultsKey)
            return ""
        }
        guard let clean = normalizedRelayOrigin(trimmed), !isOfficialRelay(clean) else { return nil }
        UserDefaults.standard.set(clean, forKey: defaultRelayDefaultsKey)
        return clean
    }

    static func probeRelay(_ rawOrigin: String) async -> RelayProbeResult {
        guard let origin = normalizedRelayOrigin(rawOrigin),
              let pingUrl = URL(string: "\(origin)/v1/ping"),
              let infoUrl = URL(string: "\(origin)/v1") else {
            return RelayProbeResult(
                ok: false,
                origin: "",
                latencyMs: nil,
                detail: "地址格式无效，请仅输入公开域名（如 https://relay.example.com），不要携带 # 密钥或路径"
            )
        }
        let t0 = Date()
        var pingReq = URLRequest(url: pingUrl, timeoutInterval: 5)
        pingReq.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        do {
            let (_, resp) = try await URLSession.shared.data(for: pingReq)
            try Task.checkCancellation()
            let ms = max(1, Int(Date().timeIntervalSince(t0) * 1000))
            guard let http = resp as? HTTPURLResponse, http.statusCode == 204 || (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return RelayProbeResult(ok: false, origin: origin, latencyMs: ms, detail: "中继响应异常（HTTP \(code)）")
            }
            // 强制校验 /v1 协议标识，避免误将任意 HTTP 200 站点识别为有效中继
            var infoReq = URLRequest(url: infoUrl, timeoutInterval: 4)
            infoReq.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            let (data, infoResp) = try await URLSession.shared.data(for: infoReq)
            try Task.checkCancellation()
            guard let infoHttp = infoResp as? HTTPURLResponse, infoHttp.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["relay"] as? String == "hsocial",
                  let proto = obj["protocol"] as? Int, proto == 1 else {
                return RelayProbeResult(ok: false, origin: origin, latencyMs: ms, detail: "该地址不是兼容的零知识中继（/v1 协议校验未通过）")
            }
            return RelayProbeResult(ok: true, origin: origin, latencyMs: ms, detail: "零知识中继可达（协议 v\(proto) · \(ms) ms）")
        } catch is CancellationError {
            return RelayProbeResult(ok: false, origin: origin, latencyMs: nil, detail: "测速已取消")
        } catch {
            return RelayProbeResult(ok: false, origin: origin, latencyMs: nil, detail: "无法连接该中继，请检查域名、HTTPS 证书或网络")
        }
    }

    private static let redeemSession = URLSession(configuration: .ephemeral, delegate: NoRelayRedirects(), delegateQueue: nil)

    @MainActor static func redeem(_ code: String, relayOrigin: String = "",
                                  session: URLSession = redeemSession) async throws -> PairingLink {
        guard isValid(code) else { throw RedeemError.invalid }
        let norm = normalize(code)
        let candidates = routes().attempts(from: relayOrigin)
        var lastError: Error = RedeemError.notFound
        for origin in candidates {
            try Task.checkCancellation()
            do { return try await redeemOnce(norm, relayOrigin: origin, session: session) }
            catch RedeemError.rateLimited { throw RedeemError.rateLimited }
            catch is CancellationError { throw CancellationError() }
            catch { lastError = error }
        }
        throw lastError
    }

    private static func redeemOnce(_ norm: String, relayOrigin: String, session: URLSession) async throws -> PairingLink {
        guard let base = normalizedRelayOrigin(relayOrigin),
              let url = URL(string: "\(base)/v1/pair-codes/redeem") else {
            throw RedeemError.network("请先填写有效的自建中继服务器地址（如 https://你的域名）")
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["code": norm])
        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw RedeemError.network("无法连接中继服务器")
        }
        guard let http = resp as? HTTPURLResponse else { throw RedeemError.network("中继返回异常") }
        switch http.statusCode {
        case 200:
            struct Body: Decodable { let link: String }
            let body = try JSONDecoder().decode(Body.self, from: data)
            return try PairingLink.parse(body.link)
        case 404: throw RedeemError.notFound
        case 429: throw RedeemError.rateLimited
        default: throw RedeemError.invalid
        }
    }
}

// MARK: - Known Hosts (File-Protected Application Support)

struct KnownHost: Codable, Identifiable, Hashable {
    enum RelayPolicy: String, Codable, Hashable, CaseIterable {
        case followHost
        case lanOnly
        case custom
        case relayOnly

        var label: String {
            switch self {
            case .followHost: return "跟随主机"
            case .lanOnly: return "仅局域网"
            case .custom: return "自定义中继"
            case .relayOnly: return "仅中继"
            }
        }
    }

    var id: String { hostId }
    let hostId: String          // 26-char base32 host id
    let hostStatic: Data        // 32B X25519 static public key
    var relays: [String]        // 主机广播的可选私有中继（已规范化，可为空）
    var relayPolicy: RelayPolicy
    var customRelayOrigin: String?
    var addresses: [String]     // 局域网直连地址列表 host:port
    var name: String
    var platform: String
    var version: String
    var headless: Bool
    let pairedAt: Date
    var lastConnectedAt: Date?
    var wasRemoved: Bool
    /// 由哪台已配对的电脑自动互联而来。手动配对的为 nil。
    var introducedBy: String? = nil

    var effectiveRelays: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in relays {
            guard let clean = ShortPairingCode.normalizedRelayOrigin(raw), seen.insert(clean).inserted else { continue }
            out.append(clean)
        }
        if let custom = customRelayOrigin, let clean = ShortPairingCode.normalizedRelayOrigin(custom), seen.insert(clean).inserted {
            out.append(clean)
        }
        return out
    }

    var isLinuxNode: Bool {
        platform.lowercased() == "linux"
    }

    var platformDisplayName: String {
        switch platform.lowercased() {
        case "darwin", "macos": return "macOS"
        case "win32", "windows": return "Windows"
        case "linux": return headless ? "Linux 无头节点" : "Linux"
        default: return platform.isEmpty ? "未知系统" : platform
        }
    }

    init(hostId: String, hostStatic: Data, relays: [String], addresses: [String] = [], name: String, platform: String = "darwin",
         version: String = "", headless: Bool = false, pairedAt: Date = Date(), lastConnectedAt: Date? = nil, wasRemoved: Bool = false,
         relayPolicy: RelayPolicy = .followHost, customRelayOrigin: String? = nil) {
        self.hostId = hostId
        self.hostStatic = hostStatic
        self.relays = relays.compactMap { ShortPairingCode.normalizedRelayOrigin($0) }
        let cleanedCustom = customRelayOrigin.flatMap { ShortPairingCode.normalizedRelayOrigin($0) }
        // 统一按自动路由处理：保留已有自定义中继作为候选项，忽略旧手动策略。
        self.relayPolicy = .followHost
        self.customRelayOrigin = cleanedCustom
        self.addresses = addresses
        self.name = name
        self.platform = platform
        self.version = version
        self.headless = headless || platform.lowercased() == "linux"
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
        self.wasRemoved = wasRemoved
    }

    private enum CodingKeys: String, CodingKey {
        case hostId, hostStatic, relays, relayPolicy, customRelayOrigin, addresses, name, platform, version, headless, pairedAt, lastConnectedAt, wasRemoved, introducedBy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hostId = try c.decode(String.self, forKey: .hostId)
        hostStatic = try c.decode(Data.self, forKey: .hostStatic)
        let rawRelays = try c.decodeIfPresent([String].self, forKey: .relays) ?? []
        relays = rawRelays.compactMap { ShortPairingCode.normalizedRelayOrigin($0) }
        _ = try c.decodeIfPresent(RelayPolicy.self, forKey: .relayPolicy)
        let decodedCustom = (try c.decodeIfPresent(String.self, forKey: .customRelayOrigin))
            .flatMap { ShortPairingCode.normalizedRelayOrigin($0) }
        relayPolicy = .followHost
        customRelayOrigin = decodedCustom
        addresses = try c.decodeIfPresent([String].self, forKey: .addresses) ?? []
        name = try c.decode(String.self, forKey: .name)
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? "darwin"
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        headless = (try c.decodeIfPresent(Bool.self, forKey: .headless) ?? false) || platform.lowercased() == "linux"
        pairedAt = try c.decodeIfPresent(Date.self, forKey: .pairedAt) ?? Date()
        lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
        wasRemoved = try c.decodeIfPresent(Bool.self, forKey: .wasRemoved) ?? false
        introducedBy = try c.decodeIfPresent(String.self, forKey: .introducedBy)
    }

    /// 已配对的电脑带来的新设备：手机可以直接连接，不再经它转发。已经认识的不变。
    static func introduced(by hub: KnownHost, peers: [MeshPeerInfo], known: Set<String>) -> [KnownHost] {
        guard hub.introducedBy == nil, !hub.wasRemoved else { return [] }
        return peers.compactMap { peer in
            guard peer.revoked != true, !known.contains(peer.hostId), let route = peer.direct,
                  let key = Data(base64URL: route.hostStatic), key.count == 32 else { return nil }
            var host = KnownHost(hostId: peer.hostId, hostStatic: key, relays: route.relays ?? [],
                                 addresses: (route.addresses ?? []).compactMap { LanAddress.parse($0)?.raw },
                                 name: peer.name, platform: peer.safePlatform, version: peer.version ?? "", headless: peer.headless ?? false)
            host.introducedBy = hub.hostId
            return host
        }
    }
}

enum KnownHostStore {
    private struct Envelope: Codable {
        let version: Int
        let hosts: [KnownHost]
    }

    private struct RawRelayProbeEnvelope: Decodable {
        struct RawHost: Decodable {
            let relays: [String]?
            let relayPolicy: String?
            let customRelayOrigin: String?
        }
        let hosts: [RawHost]
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hsocial", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("known-hosts.json")
    }

    static func load() -> [KnownHost] {
        guard let data = try? Data(contentsOf: fileURL),
              let env = try? JSONDecoder().decode(Envelope.self, from: data) else { return [] }
        // 若旧版磁盘记录中含有未规范化或敏感的中继字段，在加载时自动落盘清洗迁移
        if let rawEnv = try? JSONDecoder().decode(RawRelayProbeEnvelope.self, from: data),
           rawEnv.hosts.count == env.hosts.count {
            let needsMigration = zip(rawEnv.hosts, env.hosts).contains { raw, clean in
                (raw.relays ?? []) != clean.relays
                    || raw.customRelayOrigin != clean.customRelayOrigin
                    || (raw.relayPolicy != nil && raw.relayPolicy != clean.relayPolicy.rawValue)
            }
            if needsMigration {
                try? save(env.hosts)
            }
        }
        return env.hosts
    }

    static func save(_ hosts: [KnownHost]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Envelope(version: 1, hosts: hosts))
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
