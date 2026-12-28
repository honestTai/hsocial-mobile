import CryptoKit
import XCTest
@testable import hsocial

final class RPCDispatcherTests: XCTestCase {
    private let session = #"{"id":"s","title":"T","agentId":"a","modelId":"m","createdAt":"0","updatedAt":"1","entries":[],"artifacts":[{"id":"1","title":"x","kind":"csv","relPath":"exports/x"}]}"#

    func testTypedEnvelopeAndCompatibility() throws {
        func decode(_ json: String, _ projection: RPCProjection) throws -> any Sendable {
            let data = Data("{\"type\":\"response\",\"id\":42,\"result\":\(json)}".utf8)
            guard case .reply(42, let value) = try IncomingMessage.decode(data, projections: [42: projection], typedEvents: true) else {
                throw CancellationError()
            }
            return try value.get()
        }
        let detail = try decode("{\"session\":\(session)}", .session) as? SessionResponse
        XCTAssertEqual(detail?.session?.artifacts?.first?.relPath, "exports/x")
        XCTAssertNil(try CoreFixture.detail("x").artifacts)
        XCTAssertTrue(try decode(#"{"sessions":[]}"#, .sessions) is MobileSessionsResponse)
        XCTAssertTrue(try decode("null", .raw) is JSONValue)
        let json = String(decoding: try JSONEncoder().encode(CoreFixture.payload("body")), as: UTF8.self)
        XCTAssertEqual((try decode(json, .file) as? RemoteFilePayload)?.text, "body")
        XCTAssertThrowsError(try decode("{}", .file))
        let event = #"{"type":"event","event":{"channel":"peer:event","hostId":"p","event":{"channel":"acp:session","seq":8,"session":\#(session)}}}"#
        guard case .event(let push) = try IncomingMessage.decode(Data(event.utf8), projections: [:], typedEvents: true) else { return XCTFail() }
        XCTAssertEqual(push.peer, "p")
        XCTAssertEqual(push.seq, 8)
        guard case .control = try IncomingMessage.decode(Data(event.utf8), projections: [:], typedEvents: false) else { return XCTFail() }
    }

    func testSerialReceiverHandlesDeflateThenFragmentedStream() async throws {
        let key = SymmetricKey(size: .bits256)
        let tx = SecureChannel(send: .init(key: key), recv: .init())
        let rx = FrameReceiver(SecureChannel.Receiver(.init(key: key)))
        let data = Data(repeating: 123, count: 140_000)
        let digest = #"{"id":"s","title":"T","agentId":"a","modelId":"m","createdAt":"0","updatedAt":"1","running":true,"tone":"running","line":"\#(String(repeating: "a", count: 5000))","pending":[]}"#
        let event = #"{"type":"event","event":{"channel":"acp:session:digest","session":\#(digest)}}"#
        let frames = try tx.sealJSON(JSONDecoder().decode(JSONValue.self, from: Data(event.utf8))) + tx.sealBytes(stream: 7, data)
        var received: [String] = []
        for frame in frames {
            switch try await rx.receive(frame, projections: [:], typedEvents: true) {
            case .event(let push):
                guard case .digest(let summary) = push.projection else { return XCTFail() }
                received.append(summary.id)
            case .bytes(let id, let body): XCTAssertEqual(body, data); received.append(String(id))
            case nil: break
            default: XCTFail()
            }
        }
        XCTAssertEqual(received, ["s", "7"])
    }

    @MainActor func testTimeoutTasksCancelledOnAllTerminalPaths() async throws {
        let dispatcher = RPCDispatcher()
        for id in 1...4 {
            let call = Task { try await dispatcher.wait(id: id, projection: .raw, timeout: 60) }
            while dispatcher.isEmpty { await Task.yield() }
            let timer = try XCTUnwrap(dispatcher.timer(for: id))
            switch id {
            case 1: dispatcher.finish(id, .success(JSONValue.null))
            case 2: dispatcher.finish(id, .failure(CancellationError()))
            case 3: dispatcher.failAll(CancellationError())
            default: call.cancel()
            }
            _ = await call.result
            XCTAssertTrue(timer.isCancelled)
            XCTAssertTrue(dispatcher.isEmpty && dispatcher.projections.isEmpty)
        }
        do { _ = try await dispatcher.wait(id: 5, projection: .raw, timeout: 0.01); XCTFail() }
        catch { XCTAssertEqual((error as? RemoteError)?.code, "timeout") }
    }

    func testNumberStringConversionAtInt64Bounds() {
        XCTAssertEqual(JSONValue.number(Double(Int64.min)).string, String(Int64.min))
        XCTAssertEqual(JSONValue.number(Double(Int64.max).nextDown).string, "9223372036854774784")
        for number in [Double(Int64.max), Double(Int64.min).nextDown, .greatestFiniteMagnitude, .infinity, -.infinity, .nan, 0.25] {
            XCTAssertEqual(JSONValue.number(number).string, String(number))
        }
    }

    func testConfirmationDetailIsWhitelisted() throws {
        let body = #"{"type":"error","id":3,"error":{"code":"CONFIRM_REQUIRED","message":"confirm","detail":{"platform":"x","resource":"post","action":"add","summary":"publish","confirmToken":"fixture","private":"ignored"}}}"#
        guard case .reply(3, .failure(let failure)) = try IncomingMessage.decode(Data(body.utf8), projections: [3: .raw], typedEvents: false)
        else { return XCTFail("expected RPC error") }
        let error = try XCTUnwrap(failure as? BridgeRPCError)
        XCTAssertEqual(error.remoteCode, "CONFIRM_REQUIRED")
        XCTAssertEqual(error.localizedDescription, "confirm")
        XCTAssertFalse(String(reflecting: error).contains("fixture"))
        XCTAssertEqual(error.detail, ["platform": "x", "resource": "post", "action": "add", "summary": "publish", "confirmToken": "fixture"])
        XCTAssertNil(RPCError(code: "timeout", message: "timeout").detail)
    }
}
