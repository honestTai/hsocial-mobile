import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// 编码并按对方的接收速度发送。没有人看时只记住最后一帧。
final class ScreenEncoder: ScreenEncoding, @unchecked Sendable {
    private struct Limits { let size: Int; let bitrate: Int }
    /// 扩展进程只有约 50 MB 内存，尺寸不宜再大。
    private static let limits: [String: Limits] = [
        "auto": .init(size: 1600, bitrate: 6_000_000),
        "sharp": .init(size: 1920, bitrate: 12_000_000),
        "smooth": .init(size: 1080, bitrate: 1_800_000),
    ]
    private static let window: UInt32 = 5

    private let queue = DispatchQueue(label: "app.hsocial.screen", qos: .userInteractive)
    private var send: ((Data) -> Void)?
    private var session: VTCompressionSession?
    private var scaler: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var sessionSize = (0, 0)
    private var last: CVPixelBuffer?
    private var rotation = 0
    private var unsent = false
    private var needKey = true
    private var seq: UInt32 = 0
    private var acked: UInt32 = 0
    private var sentAt: [UInt32: TimeInterval] = [:]
    private var quality = "auto"
    private var bitrate = 6_000_000
    private var changedAt: TimeInterval = 0

    /// 有人开始看。
    func start(quality: String?, send: @escaping (Data) -> Void) {
        queue.async { [self] in
            self.send = send
            apply(quality ?? "auto")
            acked = seq
            sentAt = [:]
            needKey = true
            sendInfo()
            encodeLast()
        }
    }

    func stop() {
        queue.async { [self] in
            send = nil
            reset()
        }
    }

    func push(_ buffer: CVPixelBuffer, rotation next: Int) {
        // 等编码器收下再返回，系统就不会堆积画面。
        queue.sync {
            last = buffer
            unsent = true
            let turned = next != rotation
            rotation = next
            guard send != nil else { return }
            if turned { sendInfo() }
            encodeLast()
        }
    }

    func handle(op: String, seq value: UInt32, quality next: String?) {
        queue.async { [self] in
            switch op {
            case "ack": ack(value)
            case "keyframe":
                needKey = true
                acked = seq
                encodeLast()
            case "configure":
                guard let next, next != quality else { return }
                apply(next)
                encodeLast()
            default: break
            }
        }
    }

    private func apply(_ next: String) {
        quality = Self.limits[next] == nil ? "auto" : next
        bitrate = Self.limits[quality]!.bitrate
        reset()
    }

    private func reset() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        if let scaler { VTPixelTransferSessionInvalidate(scaler) }
        scaler = nil
        pool = nil
        needKey = true
    }

    private func sendInfo() {
        guard let last else { return }
        let info: [String: Any] = ["type": "info", "display": 1, "width": CVPixelBufferGetWidth(last), "height": CVPixelBufferGetHeight(last),
                                   "displays": [Any](), "rotation": rotation]
        guard let json = try? JSONSerialization.data(withJSONObject: info) else { return }
        send?(Data([2]) + json)
    }

    private func ack(_ value: UInt32) {
        guard value > acked, value <= seq else { return }
        acked = value
        let now = ProcessInfo.processInfo.systemUptime
        if let sent = sentAt[value] { adapt(delay: now - sent, now: now) }
        sentAt = sentAt.filter { $0.key > value }
        if unsent { encodeLast() }
    }

    /// 送达变慢就降码率，恢复后慢慢升回去。
    private func adapt(delay: TimeInterval, now: TimeInterval) {
        let top = Self.limits[quality]!.bitrate
        var next = bitrate
        if delay > 0.4, now - changedAt > 1 { next = max(600_000, bitrate * 7 / 10) }
        else if delay < 0.15, now - changedAt > 3 { next = min(top, bitrate * 12 / 10) }
        guard next != bitrate else { return }
        bitrate = next
        changedAt = now
        applyBitrate()
    }

    private func applyBitrate() {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate / 8 * 3 / 2, 1] as CFArray)
    }

    private func prepare(_ buffer: CVPixelBuffer) -> VTCompressionSession? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let scale = min(1, Double(Self.limits[quality]!.size) / Double(max(w, h, 1)))
        let size = (max(2, Int(Double(w) * scale) & ~1), max(2, Int(Double(h) * scale) & ~1))
        if let session, size == sessionSize { return session }
        reset()
        var made: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(size.0), height: Int32(size.1), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &made) == noErr, let made else { return nil }
        for (key, value) in [
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue as CFTypeRef),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse as CFTypeRef),
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel as CFTypeRef),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000 as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber),
        ] { VTSessionSetProperty(made, key: key, value: value) }
        // 画面比编码尺寸大时先缩放：编码器只收和自己一样大的画面。
        if size != (w, h) {
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &scaler) == noErr,
                  let pool = Self.makePool(size) else { return nil }
            self.pool = pool
        }
        session = made
        sessionSize = size
        applyBitrate()
        return made
    }

    private static func makePool(_ size: (Int, Int)) -> CVPixelBufferPool? {
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: size.0, kCVPixelBufferHeightKey as String: size.1,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == noErr else { return nil }
        return pool
    }

    private func scaled(_ buffer: CVPixelBuffer) -> CVPixelBuffer? {
        guard let scaler, let pool else { return buffer }
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == noErr, let made else { return nil }
        return VTPixelTransferSessionTransferImage(scaler, from: buffer, to: made) == noErr ? made : nil
    }

    private func encodeLast() {
        guard send != nil, let last, seq - acked < Self.window, let session = prepare(last), let picture = scaled(last) else { return }
        unsent = false
        seq += 1
        let number = seq, size = sessionSize, key = needKey
        needKey = false
        let now = ProcessInfo.processInfo.systemUptime
        sentAt[number] = now
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: picture, presentationTimeStamp: CMTime(seconds: now, preferredTimescale: 90_000), duration: .invalid,
            frameProperties: key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil
        ) { [weak self] status, _, sample in
            let packet = status == noErr ? sample.flatMap { Self.packet($0, seq: number, size: size) } : nil
            self?.queue.async {
                guard let self else { return }
                if let packet { self.send?(packet) } else { self.ack(number) }
            }
        }
        // 编码器会在锁屏等情况下失效，下一帧重新建立。
        if status != noErr {
            reset()
            acked = seq
        }
    }

    static func packet(_ sample: CMSampleBuffer, seq: UInt32, size: (Int, Int)) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
        let key = info?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        var config = Data()
        if key {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                  let avcC = atoms["avcC"] as? Data else { return nil }
            config = avcC
        }
        let length = CMBlockBufferGetDataLength(block)
        var out = Data([1, key ? 1 : 0])
        withUnsafeBytes(of: seq.bigEndian) { out.append(contentsOf: $0) }
        for v in [size.0, size.1, config.count] { withUnsafeBytes(of: UInt16(v).bigEndian) { out.append(contentsOf: $0) } }
        out.append(config)
        let head = out.count
        out.count += length
        let copied = out.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress! + head) }
        return copied == noErr ? out : nil
    }
}
