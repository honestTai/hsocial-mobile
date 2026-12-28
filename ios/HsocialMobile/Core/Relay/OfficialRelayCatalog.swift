import CryptoKit
import Foundation

struct OfficialRelayInfo: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let enName: String
    let region: String
    let countryCode: String
    var url: String
    let tier: String
    let providerName: String
    let authMode: String
    let status: String
    let isDefault: Bool
    let priority: Int
    let maxHosts: Int
    let maxBpsPerHost: Int
    let allowRemoteDesktop: Bool
    let note: String
    let enNote: String
    let liveHosts: Int
    let loadPercent: Int
    let loadLevel: String
    let healthStatus: String
    var measuredLatencyMs: Int? = nil
}

extension OfficialRelayInfo {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? id
        enName = try values.decodeIfPresent(String.self, forKey: .enName) ?? ""
        region = try values.decodeIfPresent(String.self, forKey: .region) ?? ""
        countryCode = try values.decodeIfPresent(String.self, forKey: .countryCode) ?? ""
        url = try values.decode(String.self, forKey: .url)
        tier = try values.decodeIfPresent(String.self, forKey: .tier) ?? "free"
        providerName = try values.decodeIfPresent(String.self, forKey: .providerName) ?? ""
        authMode = try values.decodeIfPresent(String.self, forKey: .authMode) ?? "ticket"
        status = try values.decode(String.self, forKey: .status)
        isDefault = try values.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        priority = try values.decodeIfPresent(Int.self, forKey: .priority) ?? 100
        maxHosts = try values.decodeIfPresent(Int.self, forKey: .maxHosts) ?? 0
        // Older catalogs and cached rows predate the bandwidth and desktop policy.
        maxBpsPerHost = try values.decodeIfPresent(Int.self, forKey: .maxBpsPerHost) ?? 0
        allowRemoteDesktop = try values.decodeIfPresent(Bool.self, forKey: .allowRemoteDesktop) ?? false
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        enNote = try values.decodeIfPresent(String.self, forKey: .enNote) ?? ""
        liveHosts = try values.decodeIfPresent(Int.self, forKey: .liveHosts) ?? 0
        loadPercent = try values.decodeIfPresent(Int.self, forKey: .loadPercent) ?? 0
        loadLevel = try values.decodeIfPresent(String.self, forKey: .loadLevel) ?? "unknown"
        healthStatus = try values.decodeIfPresent(String.self, forKey: .healthStatus) ?? "unknown"
        measuredLatencyMs = try values.decodeIfPresent(Int.self, forKey: .measuredLatencyMs)
    }
}

/// Do not forward anonymous headers or pairing codes to redirect targets.
final class NoRelayRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class OfficialRelayCatalogClient {
    private static let installKey = "hsocial.anonymous.install_id"
    private static let catalogKey = "hsocial.relay.catalog"
    private static let starsKey = "hsocial.github.stars"
    private static let installLock = NSLock()
    private static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 6
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRelayRedirects(), delegateQueue: nil)
    }()

    private let defaults: UserDefaults
    private let session: URLSession
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, session: URLSession? = nil, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.session = session ?? Self.http
        self.now = now
    }

    var installHash: String {
        Self.installLock.withLock {
            let id: String
            if let saved = defaults.string(forKey: Self.installKey), UUID(uuidString: saved) != nil {
                id = saved
            } else {
                id = UUID().uuidString.lowercased()
                defaults.set(id, forKey: Self.installKey)
            }
            return SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func decodeCatalog(_ data: Data) throws -> [OfficialRelayInfo] {
        struct Row: Decodable {
            let value: OfficialRelayInfo?
            init(from decoder: Decoder) { value = try? OfficialRelayInfo(from: decoder) }
        }
        struct Response: Decodable {
            let ok: Bool
            let relays: [Row]
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.ok else { throw URLError(.badServerResponse) }
        var seen = Set<String>()
        return response.relays.compactMap { row in
            guard let entry = row.value, !entry.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let origin = ShortPairingCode.normalizedRelayOrigin(entry.url), origin.hasPrefix("https://"),
                  seen.insert(origin).inserted else { return nil }
            var relay = entry
            relay.url = origin
            relay.measuredLatencyMs = nil // Local measurement only.
            return relay
        }
    }

    private struct Cached<Value: Codable>: Codable {
        let timestamp: Date
        let value: Value
    }

    private func cached<Value: Codable>(_ key: String) -> Cached<Value>? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Cached<Value>.self, from: $0) }
    }

    var cachedRelays: [OfficialRelayInfo]? { cached(Self.catalogKey)?.value }
    var cachedStarCount: Int? { cached(Self.starsKey)?.value }

    private func refresh<Value: Codable>(_ key: String, force: Bool,
                                         load: () async throws -> Value) async -> Value? {
        let previous: Cached<Value>? = cached(key)
        if !force, let previous, (0..<21_600).contains(now().timeIntervalSince(previous.timestamp)) {
            return previous.value
        }
        do {
            let value = try await load()
            let data = try JSONEncoder().encode(Cached(timestamp: now(), value: value))
            defaults.set(data, forKey: key)
            return value
        } catch { return previous?.value }
    }

    private static func get(_ request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    func fetchCatalog(force: Bool = false, relayMode: String) async -> [OfficialRelayInfo] {
        await refresh(Self.catalogKey, force: force) {
            var request = URLRequest(url: URL(string: "https://hsocial.app/api/relays/catalog")!,
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
            request.setValue(installHash, forHTTPHeaderField: "X-Hsocial-Install")
            request.setValue("ios", forHTTPHeaderField: "X-Hsocial-Platform")
            request.setValue(version, forHTTPHeaderField: "X-Hsocial-Version")
            request.setValue(relayMode, forHTTPHeaderField: "X-Hsocial-Relay-Mode")
            let data = try await Self.get(request, session: session)
            return try Self.decodeCatalog(data)
        } ?? []
    }

    func fetchGithubStarCount(force: Bool = false) async -> Int? {
        struct Response: Decodable {
            struct Stats: Decodable { let stars: Int }
            let ok: Bool
            let data: Stats
        }
        return await refresh(Self.starsKey, force: force) {
            let request = URLRequest(url: URL(string: "https://hsocial.app/api/public/github")!,
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
            let data = try await Self.get(request, session: session)
            let response = try JSONDecoder().decode(Response.self, from: data)
            guard response.ok, response.data.stars >= 0 else { throw URLError(.badServerResponse) }
            return response.data.stars
        }
    }

    func measureLatencies(_ relays: [OfficialRelayInfo], live: [String: Int] = [:]) async -> [OfficialRelayInfo] {
        await withTaskGroup(of: (Int, Int?).self) { group in
            var results = relays
            for (index, relay) in relays.enumerated() {
                if let ms = live[relay.url], ms > 0 {
                    results[index].measuredLatencyMs = ms
                    continue
                }
                group.addTask { [session] in
                    guard let origin = ShortPairingCode.normalizedRelayOrigin(relay.url),
                          origin.hasPrefix("https://"), let base = URL(string: origin) else { return (index, nil) }
                    func timedGet(_ path: String) async -> Int? {
                        let request = URLRequest(url: base.appendingPathComponent(path),
                                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
                        let start = DispatchTime.now().uptimeNanoseconds
                        guard (try? await Self.get(request, session: session)) != nil else { return nil }
                        return max(1, Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
                    }
                    guard let cold = await timedGet("healthz"), !Task.isCancelled else { return (index, nil) }
                    return (index, await timedGet("v1/ping") ?? cold)
                }
            }
            for await (index, latency) in group { results[index].measuredLatencyMs = latency }
            return results
        }
    }
}
