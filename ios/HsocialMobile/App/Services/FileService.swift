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

    func readRemoteFile(hostId: String, viaHostId: String? = nil, target: String, forceRefresh: Bool = false, original: Bool = false, revision: Double? = nil) async throws -> RemoteFilePayload {
        let route = targetInfo(hostId: hostId, viaHostId: viaHostId)
        let via = route == nil ? viaHostId : route?.viaHostId
        let method: String
        let params: [String: JSONValue]
        if target.hasPrefix("attachment/") {
            guard let id = RemoteFileMeta.attachmentId(for: target) else { throw CocoaError(.fileReadInvalidFileName) }
            method = "transfers.preview"
            params = ["id": .string(id), "expectedHostId": .string(hostId)]
        } else {
            method = RemoteFileMeta.isAgentFile(target) ? "files.readAgent" : via == nil ? "mobile.files.read" : "files.read"
            params = ["target": .string(target), "forceRefresh": .bool(forceRefresh), "original": .bool(original), "expectedHostId": .string(hostId)]
        }
        let key = FileRequest(hostId: hostId, viaHostId: via, target: target, original: original)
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
