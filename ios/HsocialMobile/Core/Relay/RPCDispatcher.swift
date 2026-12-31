import Foundation

typealias RPCError = RemoteError
typealias BridgeRPCError = RemoteError

private let confirmationFields: Set<String> = ["platform", "resource", "action", "summary", "confirmToken"]

/// Only concrete, value-type responses cross the receive actor. Dynamic callers
/// (including legacy RPCs) still receive the original JSONValue.
enum RPCProjection: Sendable {
    case sessions, session, file, files, raw

    init<T>(_ type: T.Type) {
        switch type {
        case is SessionResponse.Type: self = .session
        case is MobileSessionsResponse.Type: self = .sessions
        case is RemoteFilePayload.Type: self = .file
        case is RemoteFilesResponse.Type: self = .files
        default: self = .raw
        }
    }
}

struct SessionPush: Sendable {
    enum Projection: Sendable {
        case detail(SessionDetail, running: Bool)
        case digest(SessionDigest)
        case deleted(String)
    }
    let peer: String?
    let epoch: String?
    let seq: Int?
    let projection: Projection

    private enum Key: CodingKey { case channel, hostId, event, epoch, seq, session, running, sessionId }

    static func decode(from decoder: Decoder) throws -> Self? {
        var event = try decoder.container(keyedBy: Key.self)
        var peer: String?
        if try event.decode(String.self, forKey: .channel) == "peer:event" {
            peer = try event.decode(String.self, forKey: .hostId)
            event = try event.nestedContainer(keyedBy: Key.self, forKey: .event)
        }
        let projection: Projection
        switch try event.decode(String.self, forKey: .channel) {
        case "acp:session":
            let detail = try event.decode(SessionDetail.self, forKey: .session)
            if let id = try event.decodeIfPresent(String.self, forKey: .sessionId), id != detail.id { return nil }
            projection = .detail(detail, running: try event.decodeIfPresent(Bool.self, forKey: .running) == true)
        case "acp:session:digest": projection = .digest(try event.decode(SessionDigest.self, forKey: .session))
        case "acp:session:deleted": projection = .deleted(try event.decode(String.self, forKey: .sessionId))
        default: return nil
        }
        return Self(peer: peer, epoch: try event.decodeIfPresent(String.self, forKey: .epoch),
                    seq: try event.decodeIfPresent(Int.self, forKey: .seq), projection: projection)
    }
}

enum IncomingMessage: Decodable, Sendable {
    case control(JSONValue), event(SessionPush), bytes(UInt32, Data)
    case reply(Int, Result<any Sendable, Error>)
    case ignored

    private enum Key: CodingKey { case type, id, result, error, event }
    private static let projections = CodingUserInfoKey(rawValue: "rpc.projections")!
    private static let typedEvents = CodingUserInfoKey(rawValue: "rpc.events")!

    static func decode(_ data: Data, projections: [Int: RPCProjection], typedEvents: Bool) throws -> Self {
        let decoder = JSONDecoder()
        decoder.userInfo[Self.projections] = projections
        decoder.userInfo[Self.typedEvents] = typedEvents
        return try decoder.decode(Self.self, from: data)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let type = try c.decodeIfPresent(String.self, forKey: .type)
        if type == "event", decoder.userInfo[Self.typedEvents] as? Bool == true,
           let push = try? SessionPush.decode(from: c.superDecoder(forKey: .event)) {
            self = .event(push)
        } else if type == "response" || type == "error" {
            guard let id = (try? c.decode(Int.self, forKey: .id)) ?? (try? c.decode(String.self, forKey: .id)).flatMap(Int.init),
                  let projection = (decoder.userInfo[Self.projections] as? [Int: RPCProjection])?[id] else {
                self = .ignored
                return
            }
            // A malformed result fails just this RPC, never the whole connection.
            self = .reply(id, Result {
                if type == "error" {
                    let error = try? c.decode(JSONValue.self, forKey: .error)
                    let code = error?["code"]?.string ?? "error"
                    let message = error?["message"]?.string ?? "请求失败"
                    var detail = error?["detail"]
                    if code == "too_large" {
                        detail = FilePreviewTooLargeInfo(detail: detail)?.safeDetail
                    } else if code == "CONFIRM_REQUIRED" {
                        let fields = detail?.object?.filter { key, value in
                            guard confirmationFields.contains(key), case .string = value else { return false }
                            return true
                        }
                        detail = fields.flatMap { $0.isEmpty ? nil : .object($0) }
                    }
                    throw RPCError(code: code, message: message, detail: detail == .null ? nil : detail)
                }
                switch projection {
                case .session: return try c.decode(SessionResponse.self, forKey: .result)
                case .sessions: return try c.decode(MobileSessionsResponse.self, forKey: .result)
                case .file: return try c.decode(RemoteFilePayload.self, forKey: .result)
                case .files: return try c.decode(RemoteFilesResponse.self, forKey: .result)
                case .raw: return try c.decodeIfPresent(JSONValue.self, forKey: .result) ?? JSONValue.null
                }
            })
        } else {
            self = .control(try JSONValue(from: decoder))
        }
    }
}

actor FrameReceiver {
    private let receiver: SecureChannel.Receiver
    init(_ receiver: SecureChannel.Receiver) { self.receiver = receiver }

    func receive(_ frame: Data, projections: [Int: RPCProjection], typedEvents: Bool) throws -> IncomingMessage? {
        switch try receiver.open(frame) {
        case .bytes(let id, let data): return .bytes(id, data)
        case .json(let data): return try IncomingMessage.decode(data, projections: projections, typedEvents: typedEvents)
        case nil: return nil
        }
    }
}

@MainActor final class RPCDispatcher {
    private struct PendingRequest {
        let continuation: CheckedContinuation<any Sendable, Error>
        let timer: Task<Void, Never>
    }
    private var pending: [Int: PendingRequest] = [:]
    private(set) var projections: [Int: RPCProjection] = [:]
    var isEmpty: Bool { pending.isEmpty }
    func timer(for id: Int) -> Task<Void, Never>? { pending[id]?.timer }

    func wait(id: Int, projection: RPCProjection, timeout: Double) async throws -> any Sendable {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    self?.finish(id, .failure(RemoteError(code: "timeout", message: "电脑响应超时")))
                }
                pending[id] = PendingRequest(continuation: continuation, timer: timer)
                projections[id] = projection
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
        }
    }

    func finish(_ id: Int, _ result: Result<any Sendable, Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        projections[id] = nil
        request.timer.cancel()
        request.continuation.resume(with: result)
    }

    func failAll(_ error: Error) {
        for id in Array(pending.keys) { finish(id, .failure(error)) }
    }
}
