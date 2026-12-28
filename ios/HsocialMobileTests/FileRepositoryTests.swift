import XCTest
@testable import hsocial

extension CoreFixture {
    static func payload(_ text: String) -> RemoteFilePayload {
        let file = RemoteFileMeta(id: text, name: "x", relPath: "exports/x", ext: ".txt", kind: "text", mime: "text/plain", size: 1, updatedAt: text)
        return RemoteFilePayload(slides: nil, totalSlides: nil, file: file, encoding: "utf8", text: text, base64: nil, sheets: nil, truncated: nil)
    }
}

final class FileRepositoryTests: XCTestCase {
    let key = FileRequest(hostId: "p", viaHostId: "hub", target: "exports/x", original: false)

    @MainActor func testSingleFlightForceRefreshAndGrantInvalidation() async throws {
        let model = AppModel(savedHosts: [CoreFixture.host()])
        let rt = try XCTUnwrap(model.runtime("hub"))
        rt.grant = "full"
        let repo = model.fileRepository
        var count = 0
        let fetch: @MainActor () async throws -> RemoteFilePayload = {
            count += 1
            try await Task.sleep(for: .milliseconds(10))
            return CoreFixture.payload(String(count))
        }
        let reads = (0..<12).map { _ in Task { try await repo.read(key, force: false, fetch: fetch) } }
        for read in reads { let value = try await read.value; XCTAssertEqual(value.text, "1") }
        _ = try await repo.read(key, force: true, fetch: fetch)
        let cached = try await repo.read(key, force: false, fetch: fetch)
        XCTAssertEqual(cached.text, "2")
        rt.grant = "readonly"
        _ = try await repo.read(key, force: false, fetch: fetch)
        let original = FileRequest(hostId: "p", viaHostId: "hub", target: key.target, original: true)
        _ = try await repo.read(original, force: false, fetch: fetch)
        model.releaseUnusedMemory()
        _ = try await repo.read(key, force: false, fetch: fetch)
        XCTAssertEqual(count, 5)
    }

    @MainActor func testInvalidationRejectsInFlightResultAndOversizedEntry() async throws {
        let repo = FileRepository(limit: 2, budget: 600)
        let read = Task {
            try await repo.read(key, force: false) {
                repo.invalidate(hostId: "p")
                return CoreFixture.payload("late")
            }
        }
        do { _ = try await read.value; XCTFail("revoked read") } catch is CancellationError {}
        _ = try await repo.read(key, force: false) { CoreFixture.payload(String(repeating: "x", count: 100)) }
        let next = try await repo.read(key, force: false) { CoreFixture.payload("fresh") }
        XCTAssertEqual(next.text, "fresh")
    }

    @MainActor func testRefreshLimiterBoundsConcurrentWork() async throws {
        var active = 0, peak = 0
        let limiter = RequestLimiter(limit: 4)
        let tasks = (0..<20).map { _ in
            Task {
                try await limiter.run {
                    active += 1
                    peak = max(peak, active)
                    try await Task.sleep(for: .milliseconds(10))
                    active -= 1
                }
            }
        }
        for task in tasks { try await task.value }
        XCTAssertEqual(peak, 4)
    }
}
