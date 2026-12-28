import CoreGraphics
import CryptoKit
import ReplayKit
import UIKit
import XCTest
@testable import hsocial

/// 模拟器没有 H.264 编码器：这里只测连接和收发；编码器在真机上测（也可用 Mac 上的 VideoToolbox 直接跑 ScreenEncoder.swift）。
final class ScreenShareTests: XCTestCase {
    private final class FakeEncoder: ScreenEncoding {
        var started: String?
        var stopped = 0
        var ops: [String] = []
        private var send: ((Data) -> Void)?
        private var seq: UInt32 = 0
        func start(quality: String?, send: @escaping (Data) -> Void) { started = quality ?? "auto"; self.send = send; frame(key: true) }
        func stop() { stopped += 1; send = nil }
        func frame(key: Bool) {
            seq += 1
            // [类型 1][关键帧][序号][宽 8][高 8][avcC 长度][avcC：两段 NAL][AVCC：一段 NAL]
            let cfg: [UInt8] = [1, 0x64, 0x00, 0x20, 0xff, 0xe1, 0x00, 0x02, 0x67, 0x00, 0x00, 0x02, 0x68, 0x00]
            var d = Data([1, key ? 1 : 0, 0, 0, UInt8(seq >> 8), UInt8(seq & 255), 0, 8, 0, 8, UInt8(cfg.count >> 8), UInt8(cfg.count & 255)])
            if key { d.append(contentsOf: cfg) }
            d.append(contentsOf: [0, 0, 0, 1, 0x41])
            send?(d)
        }
        func handle(op: String, seq: UInt32, quality: String?) { ops.append(op + (quality.map { ":" + $0 } ?? "")) }
    }

    func testTicketReachesTheExtensionOnce() throws {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let host = KnownHost(hostId: "pc", hostStatic: Data(repeating: 1, count: 32), relays: [], name: "PC")
        XCTAssertTrue(ScreenShareTicket(key: key.rawRepresentation, host: host).save())
        let ticket = try XCTUnwrap(ScreenShareTicket.take())
        XCTAssertEqual(ticket.identity?.deviceId, NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation))
        XCTAssertEqual(ticket.host.hostId, "pc")
        XCTAssertNil(ScreenShareTicket.take(), "used once")
        XCTAssertTrue(ScreenShareTicket(key: key.rawRepresentation, host: host, at: Date(timeIntervalSinceNow: -700)).save())
        XCTAssertNil(ScreenShareTicket.take(), "too old")
    }

    @MainActor
    func testBroadcastPickerControllerFindsAndTriggersSystemButton() {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        picker.preferredExtension = "app.hsocial.mobile.broadcast"
        picker.showsMicrophoneButton = false
        picker.alpha = 0.01
        picker.isUserInteractionEnabled = false

        let button = BroadcastPickerController.findButton(in: picker)
        XCTAssertNotNil(button, "RPSystemBroadcastPickerView should expose an internal UIButton")

        final class Spy: NSObject {
            var count = 0
            @objc func fired() { count += 1 }
        }
        let spy = Spy()
        button?.addTarget(spy, action: #selector(Spy.fired), for: .touchUpInside)

        let controller = BroadcastPickerController()
        controller.picker = picker
        XCTAssertTrue(controller.present())
        XCTAssertEqual(spy.count, 1, "present() must trigger .touchUpInside on the system broadcast picker button")

        let detached = BroadcastPickerController()
        XCTAssertFalse(detached.present())
    }

    /// 与真实的电脑端进程联调；没有启动它时跳过。
    @MainActor
    func testLiveScreenShareIfPresent() async throws {
        guard let raw = try? String(contentsOfFile: "/tmp/hsocial-swift-screen-pair.txt", encoding: .utf8) else { throw XCTSkip("No live host running") }
        let link = try PairingLink.parse(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        let key = Curve25519.KeyAgreement.PrivateKey()
        let identity = DeviceIdentity(staticKey: key, deviceId: NoiseHandshake.deviceId(for: key.publicKey.rawRepresentation), keychainError: nil)
        let host = KnownHost(hostId: link.hostId, hostStatic: link.hostStatic, relays: link.relays, addresses: link.addresses, name: link.hostName)
        let app = HostConnection(host: host, identity: identity, pairing: link)
        app.start()
        for _ in 0..<200 where !app.state.isConnected { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(app.state.isConnected, "paired: \(app.state)")
        XCTAssertEqual(app.welcome?.screenShare, true)

        let encoder = FakeEncoder()
        var ended: String?
        let share = ScreenShareLink(host: app.host, identity: identity, encoder: encoder) { ended = $0 }
        share.start()
        // The host opens the window, acknowledges, asks for a key frame, then the viewer closes it.
        for _ in 0..<400 where ended == nil { encoder.frame(key: false); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(ended, "电脑上已关闭画面，投屏结束。")
        XCTAssertEqual(encoder.started, "auto")
        XCTAssertTrue(encoder.ops.contains("ack"), "\(encoder.ops.prefix(5))")
        XCTAssertTrue(encoder.ops.contains("keyframe"))
        XCTAssertGreaterThan(encoder.stopped, 0)
        XCTAssertTrue(app.state.isConnected, "the app's own connection is untouched")
        app.suspend()
    }

    #if !targetEnvironment(simulator)
    /// 一张竖屏画面：上半红、下半蓝，中间有一条随 step 移动的白带。
    private func picture(_ step: Int, width: Int = 1180, height: Int = 2556) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: height / 4 + (step * 16) % (height / 2), width: width, height: 60))
        return buffer
    }

    func testEncoderSendsOnlyWhileWatchedAndWaitsForTheViewer() async throws {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [Data] = []
            func add(_ d: Data) { lock.withLock { items.append(d) } }
            var all: [Data] { lock.withLock { items } }
            var video: [DesktopVideoPacket] { all.compactMap { DesktopVideoPacket($0) } }
        }
        let encoder = ScreenEncoder(), sent = Box()
        encoder.push(try picture(0), rotation: 90)
        encoder.start(quality: "smooth") { sent.add($0) }
        for _ in 0..<200 where sent.video.count < 1 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(sent.video.count, 1, "the still picture arrives at once")
        let info = try JSONDecoder().decode(JSONValue.self, from: try XCTUnwrap(sent.all.first).dropFirst())
        XCTAssertEqual(info["rotation"]?.double, 90)
        let first = try XCTUnwrap(sent.video.first)
        XCTAssertTrue(first.key)
        XCTAssertEqual(first.config.first, 1)
        XCTAssertEqual([first.width, first.height], [498, 1080])

        for i in 1...12 { encoder.push(try picture(i), rotation: 90) }
        for _ in 0..<200 where sent.video.count < 5 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(sent.video.count, 5, "no more until the viewer has shown some")
        encoder.handle(op: "ack", seq: 5, quality: nil)
        for _ in 0..<200 where sent.video.count < 6 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(sent.video.map(\.key), [true, false, false, false, false, false])
        encoder.handle(op: "keyframe", seq: 0, quality: nil)
        for _ in 0..<200 where sent.video.last?.key != true { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(sent.video.last?.key, true)

        encoder.stop()
        try await Task.sleep(for: .milliseconds(100))
        let count = sent.all.count
        encoder.push(try picture(20), rotation: 0)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(sent.all.count, count)
    }
    #endif
}
