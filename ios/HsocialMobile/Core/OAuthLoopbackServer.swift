import Foundation
import Network

struct OAuthCallbackPayload: Sendable, Equatable {
    let code: String?
    let state: String?
    let error: String?
    let errorDescription: String?
}

/// One instance per browser flow. Only the paired host performs the token exchange.
@MainActor
final class OAuthLoopbackServer {
    enum Failure: Error { case unavailable, timedOut, alreadyUsed, invalidPath, invalidAuthorization }
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var timeoutTask: Task<Void, Never>?
    private var startup: CheckedContinuation<String, Error>?
    private var waiter: CheckedContinuation<OAuthCallbackPayload, Error>?
    private var result: Result<OAuthCallbackPayload, Error>?
    private var consumed = false
    private var path = "/oauth/callback"
    private var expectedState: String?

    nonisolated static func parseOAuthCallbackRequest(_ raw: String, expectedPath: String? = nil) -> OAuthCallbackPayload? {
        guard raw.utf8.count <= 16384, let line = raw.components(separatedBy: .newlines).first else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET", ["HTTP/1.0", "HTTP/1.1"].contains(parts[2]),
              let split = parts[1].firstIndex(of: "?"), !parts[1].contains("#") else { return nil }
        let path = String(parts[1][..<split])
        guard ["/", "/oauth/callback"].contains(path), expectedPath == nil || expectedPath == path else { return nil }
        func decode(_ value: Substring) -> String? {
            guard let text = value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return text
        }
        var fields: [String: String] = [:]
        for pair in parts[1][parts[1].index(after: split)...].split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = decode(kv[0]) else { return nil }
            guard ["code", "state", "error", "error_description"].contains(name) else { continue }
            guard kv.count == 2, fields[name] == nil, let value = decode(kv[1]) else { return nil }
            guard name == "error_description" || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            fields[name] = value
        }
        let code = fields["code"], state = fields["state"], error = fields["error"]
        guard (code == nil) != (error == nil), error != nil || state != nil else { return nil }
        return OAuthCallbackPayload(code: code, state: state, error: error, errorDescription: fields["error_description"])
    }

    // Match peer-oauth.mjs before handing a remote authorization URL to the browser.
    nonisolated static func authorizationState(_ url: URL, redirectUri: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func unique(_ key: String) -> String? {
            let matches = items.filter { $0.name == key }
            return matches.count == 1 ? matches.first?.value : nil
        }
        guard let state = unique("state"), !state.isEmpty, unique("redirect_uri") == redirectUri,
              unique("code_challenge_method") == "S256" else { throw Failure.invalidAuthorization }
        return state
    }

    /// Bind before opening the browser so a stray request cannot consume the callback.
    func bindAuthorizationURL(_ url: URL) throws {
        guard let port = listener?.port, waiter == nil, expectedState == nil else { throw Failure.alreadyUsed }
        let suffix = path == "/" ? "" : path
        expectedState = try Self.authorizationState(url, redirectUri: "http://127.0.0.1:\(port.rawValue)\(suffix)")
    }

    /// Google accepts the bare origin, but sends its HTTP request to `/`.
    func start(path: String = "/oauth/callback", timeout: TimeInterval = 600) async throws -> String {
        guard path == "/" || path == "/oauth/callback" else { throw Failure.invalidPath }
        guard listener == nil, result == nil, !consumed else { throw Failure.alreadyUsed }
        try Task.checkCancellation()
        self.path = path
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let server = try NWListener(using: parameters, on: .any)
        listener = server
        server.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, let server = self.listener else { return }
                switch state {
                case .ready:
                    guard let port = server.port else { self.complete(.failure(Failure.unavailable)); return }
                    let suffix = self.path == "/" ? "" : self.path
                    self.startup?.resume(returning: "http://127.0.0.1:\(port.rawValue)\(suffix)")
                    self.startup = nil
                case .failed, .cancelled: self.complete(.failure(Failure.unavailable))
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.listener != nil, self.connections.count < 16 else { connection.cancel(); return }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receive(connection, Data())
            }
        }
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, timeout))) } catch { return }
            self?.complete(.failure(Failure.timedOut))
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startup = continuation
                server.start(queue: .main)
            }
        } onCancel: { Task { @MainActor in self.cancel() } }
    }

    /// Pass the state from the authorization URL when available. The host verifies it again.
    func waitForCallback(expectedState: String? = nil) async throws -> OAuthCallbackPayload {
        guard !consumed, waiter == nil, listener != nil || result != nil else { throw Failure.alreadyUsed }
        if let expectedState, let bound = self.expectedState, expectedState != bound { throw Failure.invalidAuthorization }
        defer { consumed = true; result = nil; self.expectedState = nil }
        self.expectedState = expectedState ?? self.expectedState
        let payload = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result { continuation.resume(with: result) }
                else { waiter = continuation }
            }
        } onCancel: { Task { @MainActor in self.cancel() } }
        guard self.expectedState == nil || payload.state == self.expectedState else { throw Failure.invalidAuthorization }
        return payload
    }

    func cancel() { complete(.failure(CancellationError())) }

    private func complete(_ outcome: Result<OAuthCallbackPayload, Error>) {
        guard listener != nil else { return }
        listener?.cancel()
        listener = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        if case .failure(let error) = outcome { startup?.resume(throwing: error) }
        startup = nil
        if let waiter { waiter.resume(with: outcome); self.waiter = nil }
        else { result = outcome }
    }

    private func receive(_ connection: NWConnection, _ prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384 - prefix.count) { [weak self] data, _, ended, error in
            MainActor.assumeIsolated {
                let key = ObjectIdentifier(connection)
                guard let self, self.connections[key] != nil else { connection.cancel(); return }
                let request = prefix + (data ?? Data())
                if error == nil, !ended, request.count < 16384, request.range(of: Data("\r\n\r\n".utf8)) == nil {
                    self.receive(connection, request)
                    return
                }
                self.connections.removeValue(forKey: key)
                guard error == nil, let raw = String(data: request, encoding: .utf8), raw.contains("\r\n\r\n") else {
                    connection.cancel(); return
                }
                let payload = Self.parseOAuthCallbackRequest(raw, expectedPath: self.path)
                let accepted = payload != nil && (self.expectedState == nil || payload?.state == self.expectedState)
                let success = accepted && payload?.code != nil
                let message = success ? "已收到授权回调，请返回 hsocial。<br>Authorization received. Return to hsocial."
                    : "授权未完成，请返回 hsocial 重试。<br>Authorization failed. Return to hsocial to retry."
                let html = "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><title>hsocial</title><h1>hsocial</h1><p>\(message)</p>"
                let headers = ["HTTP/1.1 \(success ? "200 OK" : "400 Bad Request")", "Content-Type: text/html; charset=utf-8",
                               "Cache-Control: no-store", "Referrer-Policy: no-referrer", "X-Content-Type-Options: nosniff",
                               "Content-Security-Policy: default-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
                               "Content-Length: \(html.utf8.count)", "Connection: close", "", ""]
                connection.send(content: Data((headers.joined(separator: "\r\n") + html).utf8), completion: .contentProcessed { _ in connection.cancel() })
                // Unrelated requests (e.g. favicon) must not consume the one callback.
                if accepted, let payload { self.complete(.success(payload)) }
            }
        }
    }

    deinit {
        listener?.cancel()
        timeoutTask?.cancel()
        connections.values.forEach { $0.cancel() }
    }
}
