import Compression
import CryptoKit
import Foundation

/// Noise Protocol Framework (rev 34) — IK / IKpsk1 with 25519 + ChaChaPoly + SHA256，
/// 以及分桶填充、分片、raw-deflate 与自动 Rekey 的加密传输通道。
enum NoiseError: LocalizedError {
    case badKey
    case invalidDH
    case shortMessage
    case nonceExhausted
    case outOfOrder
    case badFrame
    case messageTooLarge
    case compressionFailed

    var errorDescription: String? {
        switch self {
        case .badKey: return "密钥长度无效"
        case .invalidDH: return "密钥协商失败"
        case .shortMessage: return "收到的加密消息不完整"
        case .nonceExhausted: return "加密计数器已耗尽，请重连"
        case .outOfOrder: return "握手顺序错误"
        case .badFrame: return "数据帧校验失败"
        case .messageTooLarge: return "消息超过体积限制"
        case .compressionFailed: return "消息解压失败"
        }
    }
}

extension Data {
    init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem == 1 { return nil }
        if rem > 0 { s.append(String(repeating: "=", count: 4 - rem)) }
        self.init(base64Encoded: s)
    }

    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    var hexLower: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(b)
        }
        self = out
    }
}

enum Base32 {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")

    static func encode(_ data: Data) -> String {
        var bits = 0
        var value = 0
        var out = ""
        for byte in data {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }
}

// MARK: - CipherState

final class NoiseCipherState {
    private var key: SymmetricKey?
    private var n: UInt64 = 0

    init(key: SymmetricKey? = nil) {
        self.key = key
    }

    var hasKey: Bool { key != nil }

    private static func nonce(_ n: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        var le = n.littleEndian
        withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    func encrypt(ad: Data, plaintext: Data) throws -> Data {
        guard let key else { return Data(plaintext) }
        guard n < UInt64.max else { throw NoiseError.nonceExhausted }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: Self.nonce(n), authenticating: ad)
        n += 1
        var out = Data(capacity: box.ciphertext.count + box.tag.count)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    /// 解密失败同样递增 nonce，调用方必须立即断开（fail closed）。
    func decrypt(ad: Data, ciphertext: Data) throws -> Data {
        guard let key else { return ciphertext }
        guard n < UInt64.max else { throw NoiseError.nonceExhausted }
        guard ciphertext.count >= 16 else { throw NoiseError.shortMessage }
        let cur = n
        n += 1
        let bytes = Data(ciphertext)
        let box = try ChaChaPoly.SealedBox(
            nonce: Self.nonce(cur),
            ciphertext: bytes.prefix(bytes.count - 16),
            tag: bytes.suffix(16)
        )
        return try ChaChaPoly.open(box, using: key, authenticating: ad)
    }

    func rekey() throws {
        guard let key else { return }
        let box = try ChaChaPoly.seal(Data(count: 32), using: key, nonce: Self.nonce(UInt64.max), authenticating: Data())
        self.key = SymmetricKey(data: Data(box.ciphertext.prefix(32)))
    }
}

// MARK: - SymmetricState

private final class NoiseSymmetricState {
    private(set) var h: Data
    private var ck: Data
    private(set) var cipher = NoiseCipherState()

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        if name.count <= 32 {
            h = name + Data(count: 32 - name.count)
        } else {
            h = Data(SHA256.hash(data: name))
        }
        ck = h
    }

    private static func hmac(_ key: Data, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    private static func hkdf(_ ck: Data, _ ikm: Data, count: Int) -> [Data] {
        let temp = hmac(ck, ikm)
        let o1 = hmac(temp, Data([1]))
        let o2 = hmac(temp, o1 + Data([2]))
        if count == 2 { return [o1, o2] }
        return [o1, o2, hmac(temp, o2 + Data([3]))]
    }

    func mixKey(_ ikm: Data) {
        let out = Self.hkdf(ck, ikm, count: 2)
        ck = out[0]
        cipher = NoiseCipherState(key: SymmetricKey(data: out[1]))
    }

    func mixHash(_ data: Data) {
        h = Data(SHA256.hash(data: h + data))
    }

    func mixKeyAndHash(_ ikm: Data) {
        let out = Self.hkdf(ck, ikm, count: 3)
        ck = out[0]
        mixHash(out[1])
        cipher = NoiseCipherState(key: SymmetricKey(data: out[2]))
    }

    func encryptAndHash(_ plaintext: Data) throws -> Data {
        let ct = try cipher.encrypt(ad: h, plaintext: plaintext)
        mixHash(ct)
        return ct
    }

    func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let pt = try cipher.decrypt(ad: h, ciphertext: ciphertext)
        mixHash(ciphertext)
        return pt
    }

    func split() -> (NoiseCipherState, NoiseCipherState) {
        let out = Self.hkdf(ck, Data(), count: 2)
        return (NoiseCipherState(key: SymmetricKey(data: out[0])), NoiseCipherState(key: SymmetricKey(data: out[1])))
    }
}

// MARK: - Handshake (IK / IKpsk1 initiator & responder)

final class NoiseHandshake {
    static let defaultPrologue = Data("hsocial-channel/1".utf8)
    static let pairCodeLabel = Data("hsocial-pair-code/1".utf8)

    let initiator: Bool
    let s: Curve25519.KeyAgreement.PrivateKey
    private(set) var rs: Data?
    let psk: Data?
    private let fixedE: Curve25519.KeyAgreement.PrivateKey?
    private var e: Curve25519.KeyAgreement.PrivateKey?
    private var re: Data?
    private let ss: NoiseSymmetricState
    private var step = 0

    init(
        initiator: Bool,
        s: Curve25519.KeyAgreement.PrivateKey,
        rs: Data? = nil,
        psk: Data? = nil,
        prologue: Data = NoiseHandshake.defaultPrologue,
        fixedE: Curve25519.KeyAgreement.PrivateKey? = nil
    ) throws {
        if let psk, psk.count != 32 { throw NoiseError.badKey }
        if initiator, (rs?.count ?? 0) != 32 { throw NoiseError.badKey }
        self.initiator = initiator
        self.s = s
        self.rs = rs
        self.psk = psk
        self.fixedE = fixedE
        let name = psk == nil ? "Noise_IK_25519_ChaChaPoly_SHA256" : "Noise_IKpsk1_25519_ChaChaPoly_SHA256"
        self.ss = NoiseSymmetricState(protocolName: name)
        ss.mixHash(prologue)
        ss.mixHash(initiator ? rs! : s.publicKey.rawRepresentation)
    }

    var handshakeHash: Data { ss.h }

    private static func dh(_ priv: Curve25519.KeyAgreement.PrivateKey, _ pubRaw: Data) throws -> Data {
        guard pubRaw.count == 32 else { throw NoiseError.badKey }
        let pub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: pubRaw)
        let secret = try priv.sharedSecretFromKeyAgreement(with: pub)
        let bytes = secret.withUnsafeBytes { Data($0) }
        guard bytes.contains(where: { $0 != 0 }) else { throw NoiseError.invalidDH }
        return bytes
    }

    private func genE() -> Data {
        let key = fixedE ?? Curve25519.KeyAgreement.PrivateKey()
        e = key
        let pub = key.publicKey.rawRepresentation
        ss.mixHash(pub)
        if psk != nil { ss.mixKey(pub) }
        return pub
    }

    private func readE(_ buf: Data, at offset: Int) throws -> Int {
        guard buf.count >= offset + 32 else { throw NoiseError.shortMessage }
        let pub = buf.subdata(in: offset..<(offset + 32))
        re = pub
        ss.mixHash(pub)
        if psk != nil { ss.mixKey(pub) }
        return offset + 32
    }

    func writeMessage1(payload: Data = Data()) throws -> Data {
        guard initiator, step == 0, let rs else { throw NoiseError.outOfOrder }
        var out = genE()
        try ss.mixKey(Self.dh(e!, rs))
        out.append(try ss.encryptAndHash(s.publicKey.rawRepresentation))
        try ss.mixKey(Self.dh(s, rs))
        if let psk { ss.mixKeyAndHash(psk) }
        out.append(try ss.encryptAndHash(payload))
        step = 1
        return out
    }

    func readMessage1(_ message: Data) throws -> Data {
        guard !initiator, step == 0 else { throw NoiseError.outOfOrder }
        let buf = Data(message)
        var off = try readE(buf, at: 0)
        try ss.mixKey(Self.dh(s, re!))
        let sLen = 32 + (ss.cipher.hasKey ? 16 : 0)
        guard buf.count >= off + sLen else { throw NoiseError.shortMessage }
        let remoteS = try ss.decryptAndHash(buf.subdata(in: off..<(off + sLen)))
        rs = remoteS
        off += sLen
        try ss.mixKey(Self.dh(s, remoteS))
        if let psk { ss.mixKeyAndHash(psk) }
        let payload = try ss.decryptAndHash(buf.subdata(in: off..<buf.count))
        step = 1
        return payload
    }

    func writeMessage2(payload: Data = Data()) throws -> (message: Data, send: NoiseCipherState, recv: NoiseCipherState) {
        guard !initiator, step == 1, let re, let rs else { throw NoiseError.outOfOrder }
        var out = genE()
        try ss.mixKey(Self.dh(e!, re))
        try ss.mixKey(Self.dh(e!, rs))
        out.append(try ss.encryptAndHash(payload))
        let (c1, c2) = ss.split()
        step = 2
        return (out, c2, c1)
    }

    func readMessage2(_ message: Data) throws -> (payload: Data, send: NoiseCipherState, recv: NoiseCipherState) {
        guard initiator, step == 1, let e else { throw NoiseError.outOfOrder }
        let buf = Data(message)
        let off = try readE(buf, at: 0)
        try ss.mixKey(Self.dh(e, re!))
        try ss.mixKey(Self.dh(s, re!))
        let payload = try ss.decryptAndHash(buf.subdata(in: off..<buf.count))
        let (c1, c2) = ss.split()
        step = 2
        return (payload, c1, c2)
    }

    /// 6 位配对确认码：SHA-256("hsocial-pair-code/1" || h) 前 4 字节大端 mod 1_000_000。
    static func pairingCode(handshakeHash: Data) -> String {
        let digest = Data(SHA256.hash(data: pairCodeLabel + handshakeHash))
        let value = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%06u", value % 1_000_000)
    }

    static func deviceId(for x25519Pub: Data) -> String {
        Data(SHA256.hash(data: x25519Pub)).prefix(16).hexLower
    }
}

// MARK: - Framed SecureChannel (buckets, fragmentation, raw deflate, rekey)

final class SecureChannel {
    static let maxFrame = 65535 - 16
    static let maxPayload = maxFrame - 3
    static let maxMessage = 32 * 1024 * 1024
    private static let kindJSON: UInt8 = 0
    private static let kindDeflate: UInt8 = 1
    private static let kindBytes: UInt8 = 2
    private static let flagRekey: UInt8 = 0x40
    private static let flagMore: UInt8 = 0x80
    private static let deflateOver = 1024
    private static let rekeyBytes = 1024 * 1024 * 1024
    private static let rekeyInterval: TimeInterval = 3600

    private let sendCs: NoiseCipherState
    let receiver: Receiver
    private var sentBytes = 0
    private var keyAt = Date()
    /// 收到一段二进制数据流（远程桌面画面）。
    var onBytes: ((UInt32, Data) -> Void)?

    init(send: NoiseCipherState, recv: NoiseCipherState) {
        self.sendCs = send
        self.receiver = Receiver(recv)
    }

    private static func bucket(_ size: Int) -> Int {
        var b = 256
        while b < size { b *= 2 }
        return min(b, maxFrame)
    }

    func sealJSON(_ value: JSONValue) throws -> [Data] {
        let raw = try JSONEncoder().encode(value)
        if raw.count > Self.deflateOver, let deflated = Self.deflateRaw(raw), deflated.count < raw.count {
            return try sealBody(kind: Self.kindDeflate, body: deflated)
        }
        return try sealBody(kind: Self.kindJSON, body: raw)
    }

    func sealBytes(stream id: UInt32, _ data: Data) throws -> [Data] {
        var body = withUnsafeBytes(of: id.bigEndian) { Data($0) }
        body.append(data)
        return try sealBody(kind: Self.kindBytes, body: body)
    }

    private func sealBody(kind: UInt8, body: Data) throws -> [Data] {
        guard body.count <= Self.maxMessage else { throw NoiseError.messageTooLarge }
        if body.isEmpty { return [try sealFrame(kind: kind, payload: body, last: true)] }
        var frames: [Data] = []
        var off = 0
        while off < body.count {
            let end = min(body.count, off + Self.maxPayload)
            frames.append(try sealFrame(kind: kind, payload: body.subdata(in: off..<end), last: end >= body.count))
            off = end
        }
        return frames
    }

    private func sealFrame(kind: UInt8, payload: Data, last: Bool) throws -> Data {
        var flags = kind | (last ? 0 : Self.flagMore)
        let rekeyDue = last && (sentBytes >= Self.rekeyBytes || Date().timeIntervalSince(keyAt) >= Self.rekeyInterval)
        if rekeyDue { flags |= Self.flagRekey }
        let total = Self.bucket(payload.count + 3)
        var frame = Data(count: total)
        frame[0] = flags
        frame[1] = UInt8((payload.count >> 8) & 0xFF)
        frame[2] = UInt8(payload.count & 0xFF)
        frame.replaceSubrange(3..<(3 + payload.count), with: payload)
        let ct = try sendCs.encrypt(ad: Data(), plaintext: frame)
        sentBytes += ct.count
        if rekeyDue {
            try sendCs.rekey()
            sentBytes = 0
            keyAt = Date()
        }
        return ct
    }

    /// 接收一条 Noise 密文帧；完整消息返回解析后的 JSONValue，分片中返回 nil。
    func receive(_ ciphertext: Data) throws -> JSONValue? {
        switch try receiver.open(ciphertext) {
        case .bytes(let id, let data): onBytes?(id, data); return nil
        case .json(let data): return try JSONDecoder().decode(JSONValue.self, from: data)
        case nil: return nil
        }
    }

    // The socket hands only the inbound cipher and fragment buffer to its worker.
    final class Receiver {
        enum Body { case json(Data), bytes(UInt32, Data) }
        private let recvCs: NoiseCipherState
        private var pending = Data()
        private var pendingKind: UInt8?

        init(_ cipher: NoiseCipherState) { recvCs = cipher }

        func open(_ ciphertext: Data) throws -> Body? {
            let frame = try recvCs.decrypt(ad: Data(), ciphertext: ciphertext)
            guard frame.count >= 3 else { throw NoiseError.badFrame }
            let flags = frame[0]
            guard (flags & ~(0x03 | SecureChannel.flagRekey | SecureChannel.flagMore)) == 0 else { throw NoiseError.badFrame }
            let kind = flags & 0x03
            guard kind != 3 else { throw NoiseError.badFrame }
            let len = (Int(frame[1]) << 8) | Int(frame[2])
            guard 3 + len <= frame.count else { throw NoiseError.badFrame }
            for i in (3 + len)..<frame.count where frame[i] != 0 { throw NoiseError.badFrame }
            if (flags & SecureChannel.flagRekey) != 0 { try recvCs.rekey() }
            if let pendingKind, pendingKind != kind { throw NoiseError.badFrame }
            pendingKind = kind
            guard pending.count + len <= SecureChannel.maxMessage else { throw NoiseError.messageTooLarge }
            pending.append(frame.subdata(in: 3..<(3 + len)))
            if (flags & SecureChannel.flagMore) != 0 { return nil }
            let body = pending
            pending = Data()
            pendingKind = nil
            if kind == SecureChannel.kindBytes {
                guard body.count >= 4 else { throw NoiseError.badFrame }
                return .bytes(body.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }, body.subdata(in: 4..<body.count))
            }
            let jsonData: Data
            if kind == SecureChannel.kindDeflate {
                guard let inflated = SecureChannel.inflateRaw(body, maxOutput: SecureChannel.maxMessage) else { throw NoiseError.compressionFailed }
                jsonData = inflated
            } else {
                jsonData = body
            }
            return .json(jsonData)
        }
    }

    // MARK: - raw deflate / inflate (RFC 1951, Apple COMPRESSION_ZLIB)

    static func deflateRaw(_ input: Data) -> Data? {
        transform(input, operation: COMPRESSION_STREAM_ENCODE, maxOutput: input.count + 64)
    }

    static func inflateRaw(_ input: Data, maxOutput: Int) -> Data? {
        transform(input, operation: COMPRESSION_STREAM_DECODE, maxOutput: maxOutput)
    }

    private static func transform(_ input: Data, operation: compression_stream_operation, maxOutput: Int) -> Data? {
        if input.isEmpty { return Data() }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, operation, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(stream) }
        let chunkSize = 16 * 1024
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuf.deallocate() }
        var output = Data()
        return input.withUnsafeBytes { raw -> Data? in
            stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
            stream.pointee.src_size = input.count
            while true {
                stream.pointee.dst_ptr = dstBuf
                stream.pointee.dst_size = chunkSize
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.pointee.dst_size
                if produced > 0 {
                    if output.count + produced > maxOutput { return nil }
                    output.append(dstBuf, count: produced)
                }
                if status == COMPRESSION_STATUS_END { return output }
                if status != COMPRESSION_STATUS_OK { return nil }
            }
        }
    }
}
