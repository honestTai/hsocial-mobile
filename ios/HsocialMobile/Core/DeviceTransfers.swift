import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

enum TransferPurpose: String, Codable, Equatable {
    case inbox
    case attachment
}

struct InboxFile: Decodable, Identifiable, Equatable {
    let id, name, sha256: String
    let size: Int
    let sender: String?
    let canRemove: Bool?
    var incoming: Bool? = nil
    var purpose: String? = nil
    var createdAt: String? = nil
    var isAttachment: Bool { purpose == TransferPurpose.attachment.rawValue }
    var isIncoming: Bool { !isAttachment && (incoming ?? (canRemove == false)) }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

struct VerifiedDownloadReceipt: Codable, Equatable {
    let hostId, fileId, sha256: String
    let size: Int
    let verifiedAt: Date
}

enum InboxFileDeliveryState: Equatable {
    case verified(verifiedAt: Date)
    case paused(downloadedBytes: Int, totalBytes: Int)
    case pending, uploaded, attachment
}

private let retryableTransfers = ["offline", "timeout", "disconnected", "network"]

/// Keep receipts outside the evictable cache. Serialize claims and notifications on the main actor.
@MainActor @Observable final class TransferReceiptStore {
    static let shared = TransferReceiptStore()
    private(set) var revision = 0
    private static let limit = 500
    private static let ttl: TimeInterval = 30 * 60
    private struct Snapshot: Codable {
        var verified: [VerifiedDownloadReceipt] = []
        var seenIncomingIds: [String: [String]] = [:]
    }
    private struct ReceiptKey: Hashable {
        let hostId, fileId, sha256: String
    }
    private let manifest: URL
    private let partials: URL
    @ObservationIgnored private var verifiedIndex: [ReceiptKey: VerifiedDownloadReceipt] = [:]
    @ObservationIgnored private var snapshot = Snapshot() {
        didSet {
            verifiedIndex = Dictionary(snapshot.verified.map {
                (ReceiptKey(hostId: $0.hostId, fileId: $0.fileId, sha256: $0.sha256), $0)
            }, uniquingKeysWith: { _, latest in latest })
        }
    }
    @ObservationIgnored private var active: Set<URL> = []

    init(directory: URL? = nil, cacheDirectory: URL? = nil) {
        manifest = (directory ?? .applicationSupportDirectory).appendingPathComponent("transfer-receipts.json")
        partials = (cacheDirectory ?? directory ?? .cachesDirectory).appendingPathComponent("transfer-partials", isDirectory: true)
        load()
        sweep()
    }

    private func load() {
        if Self.isDirectory(manifest.deletingLastPathComponent()), let info = Self.statFile(manifest), Self.regular(info) {
            let fd = open(manifest.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            if fd >= 0 {
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .millisecondsSince1970
                if let data = try? handle.readToEnd(), let saved = try? decoder.decode(Snapshot.self, from: data) {
                    snapshot = saved
                }
            }
        }
    }

    private static func statFile(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }
    private static func regular(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1
    }
    private static func isDirectory(_ url: URL) -> Bool {
        guard let info = statFile(url) else { return false }
        return (info.st_mode & S_IFMT) == S_IFDIR
    }
    private static func prepare(_ url: URL) throws {
        if statFile(url) == nil {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        guard isDirectory(url) else { throw CocoaError(.fileWriteNoPermission) }
    }
    private func save(_ next: Snapshot) throws {
        try Self.prepare(manifest.deletingLastPathComponent())
        if let info = Self.statFile(manifest), !Self.regular(info) { throw CocoaError(.fileWriteNoPermission) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(next).write(to: manifest, options: [.atomic, .completeFileProtection])
        snapshot = next
        revision &+= 1
    }

    private func receipt(_ hostId: String, _ file: InboxFile) -> VerifiedDownloadReceipt? {
        let entry = verifiedIndex[ReceiptKey(hostId: hostId, fileId: file.id, sha256: file.sha256)]
        return entry?.size == file.size ? entry : nil
    }
    func isVerified(hostId: String, file: InboxFile) -> Bool {
        _ = revision
        return receipt(hostId, file) != nil
    }
    func markVerified(hostId: String, file: InboxFile) throws {
        var next = snapshot
        next.verified.removeAll { $0.hostId == hostId && $0.fileId == file.id && $0.sha256 == file.sha256 }
        next.verified.append(.init(hostId: hostId, fileId: file.id, sha256: file.sha256, size: file.size, verifiedAt: Date()))
        next.verified = Array(next.verified.suffix(Self.limit))
        try save(next)
    }

    /// Only consume IDs when a notification is requested. The bridge lists newest first.
    func takeNewIncoming(hostId: String, files: [InboxFile]) -> Int {
        let previous = snapshot.seenIncomingIds[hostId] ?? []
        var seen = Set(previous)
        let ids = files.compactMap { file -> String? in
            guard file.isIncoming, receipt(hostId, file) == nil, seen.insert(file.id).inserted else { return nil }
            return file.id
        }
        guard !ids.isEmpty else { return 0 }
        var next = snapshot
        next.seenIncomingIds[hostId] = Array((previous + ids.reversed()).suffix(Self.limit))
        do { try save(next) } catch { return 0 }
        return ids.count
    }

    func partialURL(hostId: String, file: InboxFile) -> URL {
        let key = SHA256.hash(data: Data("\(hostId):\(file.id):\(file.sha256)".utf8)).map { String(format: "%02x", $0) }.joined()
        return partials.appendingPathComponent(key + ".part")
    }
    private func validSize(_ url: URL, limit: Int) -> Int {
        guard let info = Self.statFile(url) else { return 0 }
        let modified = TimeInterval(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        guard Self.regular(info), info.st_size > 0, info.st_size <= limit,
              Date().timeIntervalSince1970 - modified < Self.ttl else {
            // Remove an invalid entry without traversing a link or a directory tree.
            if (info.st_mode & S_IFMT) == S_IFDIR { rmdir(url.path) } else { unlink(url.path) }
            return 0
        }
        return Int(info.st_size)
    }
    private var hasCache: Bool {
        Self.isDirectory(partials.deletingLastPathComponent()) && Self.isDirectory(partials)
    }
    private func sweep() {
        guard hasCache, let urls = try? FileManager.default.contentsOfDirectory(at: partials, includingPropertiesForKeys: nil) else { return }
        for url in urls where url.pathExtension == "part" && !active.contains(url) {
            _ = validSize(url, limit: TransferClient.maxSize)
        }
    }
    func partialBytes(hostId: String, file: InboxFile) -> Int {
        _ = revision
        let url = partialURL(hostId: hostId, file: file)
        guard !active.contains(url), hasCache else { return 0 }
        let size = validSize(url, limit: file.size)
        return size < file.size ? size : 0
    }
    func clearPartial(hostId: String, file: InboxFile) {
        let url = partialURL(hostId: hostId, file: file)
        guard !active.contains(url), hasCache else { return }
        if unlink(url.path) == 0 { revision &+= 1 }
    }
    func deliveryState(hostId: String, file: InboxFile) -> InboxFileDeliveryState {
        _ = revision
        if let saved = receipt(hostId, file) { return .verified(verifiedAt: saved.verifiedAt) }
        let bytes = partialBytes(hostId: hostId, file: file)
        if bytes > 0 { return .paused(downloadedBytes: bytes, totalBytes: file.size) }
        if file.isAttachment { return .attachment }
        return file.isIncoming ? .pending : .uploaded
    }

    fileprivate func begin(_ hostId: String, _ file: InboxFile) throws -> (URL, Int) {
        try Self.prepare(partials.deletingLastPathComponent())
        try Self.prepare(partials)
        let url = partialURL(hostId: hostId, file: file)
        guard active.insert(url).inserted else { throw RemoteError(code: "busy", message: "文件正在下载") }
        sweep()
        let size = validSize(url, limit: file.size)
        revision &+= 1
        return (url, size)
    }
    fileprivate func end(_ url: URL, pause: Bool) {
        active.remove(url)
        if hasCache {
            if pause, let info = Self.statFile(url), Self.regular(info), info.st_size > 0 {
                utimensat(AT_FDCWD, url.path, nil, AT_SYMLINK_NOFOLLOW)
            } else { unlink(url.path) }
        }
        revision &+= 1
    }
}

/// A transfer keeps its route, even if a different hub starts advertising this host.
@MainActor struct TransferClient {
    let hostId: String
    let invoke: (String, [String: JSONValue]) async throws -> JSONValue
    nonisolated static let chunkSize = 65536
    nonisolated static let maxSize = 64 * 1024 * 1024
    fileprivate func call(_ operation: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
        var params = args
        params["expectedHostId"] = .string(hostId)
        return try await invoke("transfers." + operation, params)
    }
    func list() async throws -> [InboxFile] {
        let response = try await call("list")
        guard response["version"]?.double == 1, response["hash"]?.string == "sha256",
              response["chunkBytes"]?.double == Double(Self.chunkSize), let files = response["files"] else {
            throw RemoteError(code: "unsupported", message: "设备的传输协议不兼容，请更新客户端")
        }
        return try files.decode([InboxFile].self)
    }
    func remove(_ file: InboxFile) async throws {
        _ = try await call("remove", ["id": .string(file.id), "confirmed": .bool(true)])
    }
    func original(_ target: String, sessionId: String? = nil, worktreePath: String? = nil,
                  projectId: String? = nil) async throws -> InboxFile {
        var args: [String: JSONValue] = ["target": .string(target)]
        args.setFileScope(sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
        return try await call("openExport", args).decode(InboxFile.self)
    }
    func upload(_ url: URL, requestId: String, purpose: TransferPurpose = .inbox, progress: (Double) -> Void) async throws -> InboxFile {
        try await TransferWorker(client: self).upload(url, requestId: requestId, purpose: purpose, progress: progress)
    }

    func download(_ file: InboxFile, receiptStore: TransferReceiptStore? = nil, progress: (Double) -> Void = { _ in }) async throws -> URL {
        try await TransferWorker(client: self).download(file, store: receiptStore ?? .shared, progress: progress)
    }
}

/// Each transfer owns its file handle, hash state and retry position. Only the
/// transport and the throttled UI callback hop back to the main actor.
private actor TransferWorker {
    let client: TransferClient
    init(client: TransferClient) { self.client = client }

    private static let chunkSize = TransferClient.chunkSize
    private static let maxSize = TransferClient.maxSize
    private var invalid: RemoteError { RemoteError(code: "transfer", message: "文件校验失败，请重新传输") }
    private func call(_ operation: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        try await client.call(operation, args)
    }

    private var lastProgress: ContinuousClock.Instant?
    private func report(_ position: Int, total: Int, to progress: @MainActor (Double) -> Void) async {
        let now = ContinuousClock.now
        if total > 3 * Self.chunkSize, position < total, let lastProgress,
           now - lastProgress < .milliseconds(60) { return }
        lastProgress = now
        await progress(Double(position) / Double(total))
    }

    // Retry a read at the same offset, or an upload from begin. A lost write
    // acknowledgement does not tell us whether the receiver saved the chunk.
    private func withReconnect<T>(_ perform: () async throws -> T) async throws -> T {
        var retries = 0
        while true {
            try Task.checkCancellation()
            do { return try await perform() }
            catch let error as RemoteError where retries < 2 &&
                retryableTransfers.contains(error.code.lowercased()) {
                retries += 1
                try await Task.sleep(for: .milliseconds(800 * retries))
            }
        }
    }
    private static func hex(_ hash: SHA256.Digest) -> String { hash.map { String(format: "%02x", $0) }.joined() }

    func upload(_ url: URL, requestId: String, purpose: TransferPurpose = .inbox, progress: @MainActor (Double) -> Void) async throws -> InboxFile {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size <= Self.maxSize else { throw RemoteError(code: "too_large", message: "单个文件上限 64 MiB") }
        try handle.seek(toOffset: 0)
        var digest = SHA256()
        while let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
            await Task.yield()
        }
        let sha = Self.hex(digest.finalize())
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let metadata: [String: JSONValue] = ["name": .string(url.lastPathComponent), "size": .number(Double(size)),
            "mime": .string(mime), "sha256": .string(sha), "requestId": .string(requestId), "purpose": .string(purpose.rawValue)]
        var pendingId: String?
        do {
            return try await withReconnect {
                let begin = try await call("begin", metadata)
                guard let id = begin["id"]?.string, let start = begin["offset"]?.double, start >= 0, start <= Double(size),
                      start.rounded() == start, begin["chunkBytes"]?.double == Double(Self.chunkSize) else { throw invalid }
                pendingId = id
                var pos = UInt64(start)
                try handle.seek(toOffset: pos)
                while pos < size {
                    try Task.checkCancellation()
                    guard let chunk = try handle.read(upToCount: Self.chunkSize), !chunk.isEmpty else { throw invalid }
                    let ack = try await call("write", ["id": .string(id), "offset": .number(Double(pos)), "data": .string(chunk.base64EncodedString())])
                    pos += UInt64(chunk.count)
                    guard ack["offset"]?.double == Double(pos), pos <= size else { throw invalid }
                    await report(Int(pos), total: Int(size), to: progress)
                }
                try Task.checkCancellation()
                let file = try await call("finish", ["id": .string(id)]).decode(InboxFile.self)
                guard file.id == id, file.size == size, file.sha256 == sha else { throw invalid }
                return file
            }
        } catch {
            if Task.isCancelled, let id = pendingId { Task { _ = try? await call("cancel", ["id": .string(id)]) } }
            throw error
        }
    }

    func download(_ file: InboxFile, store: TransferReceiptStore, progress: @MainActor (Double) -> Void) async throws -> URL {
        let (part, start) = try await store.begin(client.hostId, file)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var created = false
        do {
            try Task.checkCancellation()
            let name = file.name
            guard (0...Self.maxSize).contains(file.size), ![".", "..", "", ".part"].contains(name.lowercased()),
                  !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { throw invalid }
            let fd = open(part.path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | (start == 0 ? O_CREAT | O_EXCL : 0), 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
                  info.st_size == start else { throw invalid }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: part.path)
            try handle.seek(toOffset: UInt64(start))
            var pos = start
            if pos > 0 { await report(pos, total: file.size, to: progress) }
            while pos < file.size {
                let chunk = try await withReconnect {
                    try await call("read", ["id": .string(file.id), "offset": .number(Double(pos))])
                }
                try Task.checkCancellation()
                guard let raw = chunk["data"]?.string, raw.utf8.count <= 87384, let data = Data(base64Encoded: raw),
                      (1...Self.chunkSize).contains(data.count), chunk["offset"]?.double == Double(pos + data.count),
                      pos + data.count <= file.size, chunk["eof"] == nil || chunk["eof"]?.bool == (pos + data.count == file.size) else { throw invalid }
                try handle.write(contentsOf: data)
                pos += data.count
                await report(pos, total: file.size, to: progress)
            }
            // Re-read even a complete cache hit. The prefix may have changed while offline.
            try handle.seek(toOffset: 0)
            var digest = SHA256()
            var length = 0
            while let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty {
                try Task.checkCancellation()
                length += data.count
                guard length <= file.size else { throw invalid }
                digest.update(data: data)
            }
            guard length == file.size, Self.hex(digest.finalize()) == file.sha256 else { throw invalid }
            try handle.synchronize()
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            created = true
            let dest = dir.appendingPathComponent(name)
            var current = stat()
            guard lstat(part.path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  current.st_nlink == 1, rename(part.path, dest.path) == 0 else { throw invalid }
            try await store.markVerified(hostId: client.hostId, file: file)
            await store.end(part, pause: false)
            return dest
        } catch {
            if created { try? FileManager.default.removeItem(at: dir) }
            let pause = !Task.isCancelled && retryableTransfers.contains((error as? RemoteError)?.code.lowercased() ?? "")
            await store.end(part, pause: pause)
            throw error
        }
    }
}
