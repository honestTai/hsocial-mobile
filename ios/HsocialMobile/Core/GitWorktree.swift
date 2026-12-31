import Foundation

struct GitWorktreeInfo: Codable, Sendable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let branch, head: String?
    let isMain, isManaged, dirty: Bool
}
struct GitWorktreesResp: Codable, Sendable, Equatable {
    let projectId: String
    let isGit: Bool
    let worktrees: [GitWorktreeInfo]
}
struct GitCreateWorktreeResp: Codable, Sendable, Equatable {
    let projectId, worktreePath, branch: String
    let head, baseBranch: String?
}
struct GitRemoveWorktreeResp: Codable, Sendable, Equatable {
    let ok: Bool
    let removedPath, deletedBranch: String?
}
struct GitChangedFile: Codable, Sendable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let oldPath: String?
    let code: String
    let staged, unstaged, untracked: Bool
}
struct GitStatusResp: Codable, Sendable, Equatable {
    let projectId: String
    let projectName: String?
    let isGit: Bool
    let branch, head: String?
    let changedFiles: [GitChangedFile]
    let totalChangedCount: Int
    let truncated: Bool
}
struct GitDiffResp: Codable, Sendable, Equatable {
    let projectId, relPath: String
    let staged: Bool
    let diff: String
    let truncated: Bool
}
struct GitCommitResp: Codable, Sendable, Equatable {
    let ok: Bool
    let sha, branch: String?
    let summary: String
    var commitHash: String? { sha }
    var hash: String? { sha }

    private enum CodingKeys: CodingKey { case ok, sha, branch, summary }
    private enum Legacy: CodingKey { case commitHash, hash }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: Legacy.self)
        ok = try values.decode(Bool.self, forKey: .ok)
        sha = (try? values.decode(String.self, forKey: .sha)) ?? (try? legacy.decode(String.self, forKey: .commitHash))
            ?? (try? legacy.decode(String.self, forKey: .hash))
        branch = try? values.decode(String.self, forKey: .branch)
        summary = (try? values.decode(String.self, forKey: .summary)) ?? ""
    }
}
struct GitPushResp: Codable, Sendable, Equatable {
    let ok: Bool
    let branch: String?
    let remote: String
    let compareUrl: String?
}
struct GitCreatePrResp: Codable, Sendable, Equatable {
    let ok, usedGh: Bool
    let url, fallbackUrl, message: String?
}

@MainActor struct GitWorktreeClient {
    let rpc: TargetRPC
    init(rpc: TargetRPC) { self.rpc = rpc }
    init(model: AppModel, hostId: String, viaHostId: String? = nil) {
        rpc = TargetRPC(model: model, hostId: hostId, viaHostId: viaHostId)
    }

    func listWorktrees(projectId: String) async throws -> GitWorktreesResp {
        try await rpc.call("projects.worktrees", ["projectId": .string(projectId)])
    }
    func createWorktree(projectId: String, branch: String? = nil, baseBranch: String? = nil,
                        sessionTitle: String? = nil) async throws -> GitCreateWorktreeResp {
        try await rpc.call("projects.createWorktree", ["projectId": .string(projectId), "branch": branch.map(JSONValue.string),
            "baseBranch": baseBranch.map(JSONValue.string), "sessionTitle": sessionTitle.map(JSONValue.string)])
    }
    func removeWorktree(projectId: String, worktreePath: String, deleteBranch: Bool = false, force: Bool = false,
                        confirmDeliverablesLoss: Bool = false, confirmed: Bool) async throws -> GitRemoveWorktreeResp {
        try TargetRPC.requireConfirmation(confirmed)
        return try await rpc.call("projects.removeWorktree", ["projectId": .string(projectId), "worktreePath": .string(worktreePath),
            "deleteBranch": .bool(deleteBranch), "force": .bool(force), "confirmDeliverablesLoss": .bool(confirmDeliverablesLoss), "confirmed": true])
    }
    func gitStatus(projectId: String, worktreePath: String? = nil) async throws -> GitStatusResp {
        try await rpc.call("projects.gitStatus", ["projectId": .string(projectId), "worktreePath": worktreePath.map(JSONValue.string)])
    }
    func gitDiff(projectId: String, worktreePath: String? = nil, relPath: String? = nil, staged: Bool = false) async throws -> GitDiffResp {
        try await rpc.call("projects.gitDiff", ["projectId": .string(projectId), "worktreePath": worktreePath.map(JSONValue.string),
            "relPath": relPath.map(JSONValue.string), "staged": .bool(staged)])
    }
    func gitStage(projectId: String, worktreePath: String? = nil, paths: [String] = [], all: Bool = false) async throws -> OkResponse {
        try await rpc.call("projects.gitStage", ["projectId": .string(projectId), "worktreePath": worktreePath.map(JSONValue.string),
            "paths": .from(paths), "all": .bool(all)])
    }
    func gitUnstage(projectId: String, worktreePath: String? = nil, paths: [String] = [], all: Bool = false) async throws -> OkResponse {
        try await rpc.call("projects.gitUnstage", ["projectId": .string(projectId), "worktreePath": worktreePath.map(JSONValue.string),
            "paths": .from(paths), "all": .bool(all)])
    }

    // An explicit null protects detached HEAD and unborn branches against a concurrent checkout or commit.
    private func approved(_ projectId: String, _ tree: String?, _ branch: String?, _ head: String?,
                          _ confirmed: Bool) throws -> [String: JSONValue?] {
        try TargetRPC.requireConfirmation(confirmed)
        return ["projectId": .string(projectId), "worktreePath": tree.map(JSONValue.string),
                "expectedBranch": branch.json, "expectedHead": head.json, "confirmed": true]
    }
    func gitCommit(projectId: String, worktreePath: String? = nil, message: String, expectedBranch: String?,
                   expectedHead: String?, confirmed: Bool) async throws -> GitCommitResp {
        var args = try approved(projectId, worktreePath, expectedBranch, expectedHead, confirmed)
        args["message"] = .string(message)
        return try await rpc.call("projects.gitCommit", args)
    }
    func gitPush(projectId: String, worktreePath: String? = nil, setUpstream: Bool = true, expectedBranch: String?,
                 expectedHead: String?, confirmed: Bool) async throws -> GitPushResp {
        var args = try approved(projectId, worktreePath, expectedBranch, expectedHead, confirmed)
        args["setUpstream"] = .bool(setUpstream)
        return try await rpc.call("projects.gitPush", args, timeout: 180)
    }
    func gitCreatePr(projectId: String, worktreePath: String? = nil, title: String, body: String = "",
                     baseBranch: String? = nil, draft: Bool = false, expectedBranch: String?, expectedHead: String?,
                     confirmed: Bool) async throws -> GitCreatePrResp {
        var args = try approved(projectId, worktreePath, expectedBranch, expectedHead, confirmed)
        args["title"] = .string(title)
        args["body"] = .string(body)
        if let baseBranch { args["baseBranch"] = .string(baseBranch) }
        args["draft"] = .bool(draft)
        return try await rpc.call("projects.gitCreatePr", args, timeout: 180)
    }
}
