import Foundation

extension RemoteFileMeta {
    static func attachmentId(for target: String) -> String? {
        guard target.hasPrefix("attachment/ft_") else { return nil }
        let raw = String(target.dropFirst("attachment/ft_".count))
        guard let uuid = UUID(uuidString: raw), uuid.uuidString.lowercased() == raw else { return nil }
        return "ft_" + raw
    }
}

extension AppModel {
    // MARK: - Remote Files & Reports Preview

    func refreshAllFiles() async {
        await withTaskGroup(of: Void.self) { group in
            for rt in runtimes where rt.isUsable {
                group.addTask { await rt.refreshFiles(force: true) }
                if rt.allowPeerMesh {
                    for peer in rt.meshPeers where peer.online && peer.revoked != true {
                        let pid = peer.hostId
                        group.addTask { await rt.refreshPeerFiles(peerHostId: pid, force: true) }
                    }
                }
            }
        }
    }

    /// Scoped catalogs stay separate from the global list refreshed by HostRuntime.
    func listRemoteFiles(hostId: String, viaHostId: String? = nil, forceRefresh: Bool = false,
                         sessionId: String? = nil, worktreePath: String? = nil, projectId: String? = nil) async throws -> RemoteFilesResponse {
        let via = viaHostId ?? targetInfo(hostId: hostId, viaHostId: nil)?.viaHostId
        var params: [String: JSONValue] = ["expectedHostId": .string(hostId), "forceRefresh": .bool(forceRefresh)]
        params.setFileScope(sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
        return try await callTarget(hostId: hostId, viaHostId: via, method: via == nil ? "mobile.files.list" : "files.list",
                                    params: params, as: RemoteFilesResponse.self, timeout: 25)
    }

    func openExportTransfer(hostId: String, viaHostId: String? = nil, target: String, sessionId: String? = nil,
                            worktreePath: String? = nil, projectId: String? = nil) async throws -> InboxFile {
        let client = try exportClient(hostId: hostId, viaHostId: viaHostId)
        return try await client.original(target, sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
    }

    /// Retain the item and route across retries. Opening the same export again creates a new transfer ID.
    func downloadExportTransfer(hostId: String, viaHostId: String? = nil, item: InboxFile,
                                progress: (Double) -> Void = { _ in }) async throws -> URL {
        try await exportClient(hostId: hostId, viaHostId: viaHostId).download(item, progress: progress)
    }

    private func exportClient(hostId: String, viaHostId: String?) throws -> TransferClient {
        guard let route = targetInfo(hostId: hostId, viaHostId: viaHostId),
              viaHostId == nil || route.viaHostId == viaHostId else {
            throw RemoteError(code: "offline", message: "传输设备已离线或路由已改变")
        }
        return transfers(route)
    }

    func readRemoteFile(hostId: String, viaHostId: String? = nil, target: String, forceRefresh: Bool = false,
                        original: Bool = false, revision: Double? = nil, sessionId: String? = nil,
                        worktreePath: String? = nil, projectId: String? = nil) async throws -> RemoteFilePayload {
        let route = targetInfo(hostId: hostId, viaHostId: viaHostId)
        let via = route == nil ? viaHostId : route?.viaHostId
        let method: String
        var params: [String: JSONValue]
        if target.hasPrefix("attachment/") {
            guard let id = RemoteFileMeta.attachmentId(for: target) else { throw CocoaError(.fileReadInvalidFileName) }
            method = "transfers.preview"
            params = ["id": .string(id), "expectedHostId": .string(hostId)]
        } else {
            method = RemoteFileMeta.isAgentFile(target) ? "files.readAgent" : via == nil ? "mobile.files.read" : "files.read"
            params = ["target": .string(target), "forceRefresh": .bool(forceRefresh), "original": .bool(original), "expectedHostId": .string(hostId)]
        }
        params.setFileScope(sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
        let key = FileRequest(hostId: hostId, viaHostId: via, target: target, original: original,
                              sessionId: sessionId, worktreePath: worktreePath, projectId: projectId)
        return try await fileRepository.read(key, force: forceRefresh, revision: revision) { [self] in
            return try await callTarget(
                hostId: hostId,
                viaHostId: via,
                method: method,
                params: params,
                as: RemoteFilePayload.self,
                timeout: 60
            )
        }
    }
}
