import CoreMedia
import CryptoKit
import Foundation
import Security
import VideoToolbox

// 投屏：把手机屏幕发给一台电脑。与桌面端 desktop/bridge/phone-screens.mjs 对齐，数据包格式见 desktop/native/README.md。
// 屏幕由系统交给单独的扩展进程（HsocialBroadcast），它自己连接电脑，所以 App 退到后台也不受影响。

/// App 交给扩展的「投到哪台电脑」。放在两者共享的钥匙串里，用一次即删，十分钟内有效。
struct ScreenShareTicket: Codable {
    let key: Data
    let host: KnownHost
    var at = Date()

    /// App 与投屏扩展共用的钥匙串组。优先使用 Info.plist 展开后的 HScreenKeychainGroup（含 Team 前缀），
    /// 无签名环境再回退到 App Group 本身。
    private static var group: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "HScreenKeychainGroup") as? String,
           !configured.isEmpty, !configured.contains("$(") {
            return configured
        }
        let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String ?? ""
        return prefix + "group.app.hsocial.mobile"
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.hsocial.mobile.screen",
            kSecAttrAccount as String: "ticket",
            kSecAttrAccessGroup as String: group,
        ]
    }

    @discardableResult
    func save() -> Bool {
        saveWithStatus() == errSecSuccess
    }

    func saveWithStatus() -> OSStatus {
        guard let data = try? JSONEncoder().encode(self) else { return errSecParam }
        SecItemDelete(Self.query as CFDictionary)
        var item = Self.query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func take() -> ScreenShareTicket? {
        var find = query
        find[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(find as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        SecItemDelete(query as CFDictionary)
        guard let ticket = try? JSONDecoder().decode(Self.self, from: data), abs(ticket.at.timeIntervalSinceNow) < 600 else { return nil }
        return ticket
    }

    var identity: DeviceIdentity? {
        guard let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: key) else { return nil }
        return DeviceIdentity(staticKey: key, deviceId: NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation), keychainError: nil)
    }
}

/// 往电脑送画面的编码器。真机上是 ScreenEncoder。
protocol ScreenEncoding: AnyObject {
    func start(quality: String?, send: @escaping (Data) -> Void)
    func stop()
    func handle(op: String, seq: UInt32, quality: String?)
}

/// 投屏用的那条连接：连上就交出画面，断了自动重连，电脑关掉窗口就结束。
@MainActor
final class ScreenShareLink {
    private struct Command: Decodable { let op: String; let seq: UInt32?; let quality: String? }

    private let connection: HostConnection
    private let encoder: ScreenEncoding
    private let name: String
    private let onEnd: (String) -> Void
    private var stream: HostStream?
    private var watch: Task<Void, Never>?
    private var ended = false
    private var watched = false

    init(host: KnownHost, identity: DeviceIdentity, encoder: ScreenEncoding, onEnd: @escaping (String) -> Void) {
        connection = HostConnection(host: host, identity: identity, purpose: "screen")
        name = host.name
        self.encoder = encoder
        self.onEnd = onEnd
    }

    func start(patience: Double = 30) {
        connection.onConnected = { [weak self] _ in self?.share() }
        connection.start()
        watch = Task { [weak self] in
            var idle = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if case .closing(_, let message) = connection.state { return end(message) }
                idle = watched ? 0 : idle + 1
                if idle >= patience { return end("连不上「\(name)」，或它没有打开画面。请确认电脑上的 hsocial 已打开。") }
            }
        }
    }

    func stop() {
        ended = true
        watch?.cancel()
        encoder.stop()
        stream?.close()
        connection.suspend()
    }

    private func end(_ message: String) {
        guard !ended else { return }
        stop()
        onEnd(message)
    }

    private func share() {
        guard let opened = connection.openStream(onData: { [weak self] in self?.receive($0) }, onClose: { [weak self] in
            self?.watched = false
            self?.encoder.stop()
        }) else { return }
        stream = opened
        Task {
            do { _ = try await connection.call("screen.share", ["streamId": .number(Double(opened.id))]) } catch let error as RemoteError {
                // 断线由重连处理，只有电脑明确拒绝才结束。
                if ["restricted", "unsupported", "METHOD_NOT_FOUND"].contains(error.code) { end("「\(name)」不能接收投屏，请先更新电脑上的 hsocial。") }
            } catch {}
        }
    }

    private func receive(_ data: Data) {
        guard let command = try? JSONDecoder().decode(Command.self, from: data) else { return }
        switch command.op {
        case "start":
            guard let stream else { return }
            watched = true
            encoder.start(quality: command.quality) { packet in DispatchQueue.main.async { MainActor.assumeIsolated { stream.send(packet) } } }
        case "stop": end("电脑上已关闭画面，投屏结束。")
        default: encoder.handle(op: command.op, seq: command.seq ?? 0, quality: command.quality)
        }
    }
}
