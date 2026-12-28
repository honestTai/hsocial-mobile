import AVFoundation
import CoreImage
import Observation
import UIKit
import VideoToolbox

// 远程桌面：与桌面端 desktop/bridge/remote-desktop.mjs 对齐。
// 画面是持续的 H.264 视频流，输入按发生顺序直接发出，不等待回应。

struct DesktopDisplay: Decodable, Hashable, Identifiable {
    let id: Int
    let name: String
    let width: Int
    let height: Int
    let main: Bool
}

struct DesktopVideoPacket {
    let key: Bool
    let seq: UInt32
    let width: Int
    let height: Int
    let config: Data
    let data: Data

    /// [类型 1][关键帧][序号 u32][宽 u16][高 u16][avcC 长度 u16][avcC][AVCC 数据]，大端。
    init?(_ raw: Data) {
        let b = Data(raw)
        guard b.count >= 12, b[0] == 1 else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
        let size = u16(10)
        guard b.count >= 12 + size else { return nil }
        key = b[1] == 1
        seq = UInt32(u16(2)) << 16 | UInt32(u16(4))
        width = u16(6)
        height = u16(8)
        config = b.subdata(in: 12..<(12 + size))
        data = b.subdata(in: (12 + size)..<b.count)
    }
}

enum DesktopQuality: String, CaseIterable, Identifiable {
    case auto, sharp, smooth
    var id: String { rawValue }
    var label: String { switch self { case .auto: "自动"; case .sharp: "清晰优先"; case .smooth: "省流量" } }
}

@MainActor @Observable
final class RemoteDesktopStream {
    enum Phase: Equatable { case connecting(String), live, ended(String) }

    private(set) var phase: Phase = .connecting("")
    private(set) var size: CGSize = .zero
    private(set) var displays: [DesktopDisplay] = []
    private(set) var display: Int?
    private(set) var rtt: Int?
    var quality: DesktopQuality = .auto { didSet { if quality != oldValue { tell(["op": "configure", "quality": .string(quality.rawValue)]) } } }

    @ObservationIgnored let layer = AVSampleBufferDisplayLayer()
    @ObservationIgnored var onCursor: ((CGPoint) -> Void)?
    @ObservationIgnored var onClipboard: ((String) -> Void)?
    @ObservationIgnored private var stream: HostStream?
    @ObservationIgnored private var streamGeneration: Int = 0
    @ObservationIgnored private var decoder: VTDecompressionSession?
    @ObservationIgnored private var format: CMVideoFormatDescription?
    @ObservationIgnored private var lastFrame: CVPixelBuffer?
    @ObservationIgnored private var firstFrameRequests = 0
    @ObservationIgnored private var lastKeyframeRequestAt: Date = .distantPast
    @ObservationIgnored private var over = false
    @ObservationIgnored private var lastMessage = ""

    /// 终止码需由用户处理，传输中断和超时仍可自动恢复。
    static let terminalCodes: Set<String> = [
        "replaced", "kicked", "stopped", "remote_disabled", freeRelayDesktopDisabledCode, "host_blocked",
        "restricted", "unsupported", "screen_permission", "input_permission", "encoder", "no_display",
        "invalid_target", "NOT_FOUND", "busy", "viewer_limit", "METHOD_NOT_FOUND", "unknown_method"
    ]

    /// 保持连接直到任务取消；断开后自动重连。
    func run(client: RemoteClient) async {
        over = false
        lastMessage = ""
        phase = .connecting("")
        var failures = 0
        while !Task.isCancelled, !over {
            guard let target = client.target, target.usable, let connection = client.model.runtime(target.viaHostId ?? target.hostId)?.connection else {
                phase = .connecting("电脑离线，正在等待重连")
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            if client.model.isRemoteDesktopBlockedByFreeRelay(hostId: client.hostId) {
                end(code: freeRelayDesktopDisabledCode, message: freeRelayDesktopDisabledMessage)
                break
            }
            let started = Date()
            await session(client: client, connection: connection)
            if Task.isCancelled || over { break }
            failures = Date().timeIntervalSince(started) > 10 ? 0 : failures + 1
            phase = .connecting(lastMessage.isEmpty ? "连接中断，正在重连" : lastMessage)
            try? await Task.sleep(for: .seconds(min(6, 0.4 * pow(2, Double(failures)))))
        }
        close()
    }

    private func session(client: RemoteClient, connection: HostConnection) async {
        streamGeneration += 1
        let gen = streamGeneration
        lastKeyframeRequestAt = .distantPast
        firstFrameRequests = 0
        let (done, finish) = AsyncStream.makeStream(of: Void.self)
        guard let opened = connection.openStream(onData: { [weak self] in self?.receive($0, gen: gen) }, onClose: { finish.finish() }) else { return }
        stream = opened
        var params: [String: JSONValue] = ["streamId": .number(Double(opened.id)), "quality": .string(quality.rawValue)]
        if let display { params["display"] = .number(Double(display)) }
        do {
            _ = try await client.call("remote.desktop", "open", params, as: JSONValue.self)
            // Absolute deadlines from open. Stop as soon as a decoded frame reaches the layer.
            let keyframeWatch = Task { [weak self] in
                let start = ContinuousClock.now
                for deadline in [1200, 2500, 4000, 6000] {
                    do { try await Task.sleep(until: start + .milliseconds(deadline), clock: .continuous) }
                    catch { return }
                    guard let self, self.streamGeneration == gen, self.phase != .live, !self.over else { return }
                    if deadline == 6000 {
                        self.lastMessage = "未收到首帧，正在重连"
                        self.close()
                        return
                    }
                    self.requestKeyframeIfNeeded(gen: gen)
                }
            }
            defer { keyframeWatch.cancel() }
            for await _ in done {}
        } catch {
            if !Task.isCancelled { handleOpenFailure(error) }
        }
        close()
    }

    private func close() {
        streamGeneration += 1
        stream?.send(Data(#"{"op":"stop"}"#.utf8))
        stream?.close()
        stream = nil
        dropDecoder()
    }

    func handleOpenFailure(_ error: Error) {
        end(code: error.remoteCode, message: error.localizedDescription)
    }

    private func end(code: String, message text: String?) {
        guard !over else { return }
        let fallback = code == freeRelayDesktopDisabledCode ? freeRelayDesktopDisabledMessage : "连接已结束"
        let message = text.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        lastMessage = message
        guard Self.terminalCodes.contains(code) else { return }
        over = true
        phase = .ended(["unsupported", "METHOD_NOT_FOUND", "unknown_method"].contains(code) ? "\(message)。如果电脑端不是最新版，请先更新。" : message)
    }

    // MARK: - 发送

    func tell(_ command: [String: JSONValue]) {
        guard let stream, let data = try? JSONEncoder().encode(JSONValue.object(command)) else { return }
        stream.send(data)
    }
    func input(_ events: [JSONValue]) { if phase == .live { tell(["op": "input", "events": .array(events)]) } }
    func select(display id: Int) {
        display = id
        tell(["op": "configure", "display": .number(Double(id))])
    }

    // MARK: - 接收

    private struct Message: Decodable {
        struct Point: Decodable { let x: Double, y: Double }
        let type: String
        let display: Int?
        let width: Double?
        let height: Double?
        let cursor: Point?
        let displays: [DesktopDisplay]?
        let rtt: Int?
        let id: Int?
        let text: String?
        let code: String?
        let message: String?
    }

    private func receive(_ data: Data, gen: Int) {
        guard streamGeneration == gen else { return }
        if let packet = DesktopVideoPacket(data) { return decode(packet, gen: gen) }
        receiveControl(data)
    }

    func receiveControl(_ data: Data) {
        guard data.first == 2, let m = try? JSONDecoder().decode(Message.self, from: data.dropFirst()) else { return }
        switch m.type {
        case "info":
            if let w = m.width, let h = m.height, w > 0, h > 0 { size = CGSize(width: w, height: h) }
            displays = m.displays ?? []
            display = m.display
            if let c = m.cursor { onCursor?(CGPoint(x: c.x * size.width, y: c.y * size.height)) }
        case "stats": rtt = m.rtt.flatMap { $0 > 0 ? $0 : nil }
        case "clipboard": if m.id == 1 { onClipboard?(m.text ?? "") }
        case "ended":
            end(code: m.code ?? "", message: m.message)
            stream?.close()
        default: break
        }
    }

    // MARK: - 解码

    private func dropDecoder() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        format = nil
    }

    private func makeDecoder(_ p: DesktopVideoPacket) {
        dropDecoder()
        let atoms = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: ["avcC": p.config]] as CFDictionary
        var next: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_H264, width: Int32(p.width), height: Int32(p.height),
                                       extensions: atoms, formatDescriptionOut: &next)
        guard let next else { return }
        let output = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: next, decoderSpecification: nil, imageBufferAttributes: output,
                                     outputCallback: nil, decompressionSessionOut: &session)
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = next
        decoder = session
    }

    private func ack(_ seq: UInt32) { tell(["op": "ack", "seq": .number(Double(seq))]) }

    private func requestKeyframeIfNeeded(gen: Int) {
        guard streamGeneration == gen else { return }
        let now = Date()
        guard now.timeIntervalSince(lastKeyframeRequestAt) >= 1.0 else { return }
        if phase != .live {
            guard firstFrameRequests < 3 else { return }
            firstFrameRequests += 1
        }
        lastKeyframeRequestAt = now
        tell(["op": "keyframe"])
    }

    private func decode(_ p: DesktopVideoPacket, gen: Int) {
        guard streamGeneration == gen else { return }
        if p.key { makeDecoder(p) }
        // 没有解码器时仍需确认防编码端阻塞，同时节流主动申请新的 IDR 关键帧
        guard let decoder, let format, let sample = Self.sample(p.data, format) else {
            ack(p.seq)
            requestKeyframeIfNeeded(gen: gen)
            return
        }
        let seq = p.seq
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.streamGeneration == gen, !self.over else { return }
                self.ack(seq)
                guard status == noErr, let image else { return self.recover(gen: gen) }
                self.show(image)
            }
        }
        if status != noErr {
            ack(seq)
            recover(gen: gen)
        }
    }

    /// 切到后台会让系统收回解码器，回来后从新的关键帧开始。
    private func recover(gen: Int) {
        guard streamGeneration == gen, decoder != nil else { return }
        dropDecoder()
        requestKeyframeIfNeeded(gen: gen)
    }

    private func show(_ image: CVPixelBuffer) {
        lastFrame = image
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sample)
        if phase != .live { phase = .live }
    }

    private static func sample(_ data: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        guard !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = data.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var length = data.count
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &length, sampleBufferOut: &sample)
        return sample
    }

    func snapshot() -> UIImage? {
        guard let lastFrame else { return nil }
        let image = CIImage(cvPixelBuffer: lastFrame)
        return CIContext().createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
    }
}

// MARK: - 按键

enum DesktopKeys {
    static func event(_ code: String, _ down: Bool) -> JSONValue { .object(["t": "key", "code": .string(code), "down": .bool(down)]) }
    static func chord(_ codes: [String]) -> [JSONValue] { codes.map { event($0, true) } + codes.reversed().map { event($0, false) } }

    private static let symbols: [Character: String] = [
        " ": "Space", "\n": "Enter", "-": "Minus", "=": "Equal", "[": "BracketLeft", "]": "BracketRight", ";": "Semicolon", "'": "Quote",
        ",": "Comma", ".": "Period", "/": "Slash", "\\": "Backslash", "`": "Backquote",
    ]
    /// 组成快捷键时，字符对应的按键位置。
    static func code(for ch: Character) -> String? {
        if let s = symbols[ch] { return s }
        guard ch.isASCII else { return nil }
        if ch.isLetter { return "Key" + ch.uppercased() }
        return ch.isNumber ? "Digit\(ch)" : nil
    }
}

/// 两次点按靠得够近才算双击。第一下立即发出，不等待判断。
struct ClickCounter {
    private var last: (at: TimeInterval, point: CGPoint, count: Int)?
    mutating func tap(at point: CGPoint, time: TimeInterval) -> Int {
        var count = 1
        if let last, time - last.at < 0.4, hypot(point.x - last.point.x, point.y - last.point.y) < 28 { count = last.count % 3 + 1 }
        last = (time, point, count)
        return count
    }
}
