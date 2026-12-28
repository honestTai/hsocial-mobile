import AppIntents

/// 锁屏实况与灵动岛上的「允许 / 拒绝」。系统在主 App 进程里执行，主 App 启动时注册处理方法。
enum LiveApproval {
    struct Request: Sendable {
        let hostId, sessionId, permissionId: String
        let allow: Bool
    }
    @MainActor static var handler: ((Request) async -> Void)?
}

struct AllowOnceIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "允许本次操作"
    static let isDiscoverable = false
    /// 批准写入前先确认是机主本人。
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "电脑") var hostId: String
    @Parameter(title: "对话") var sessionId: String
    @Parameter(title: "审批") var permissionId: String

    init() {}
    init(hostId: String, sessionId: String, permissionId: String) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.permissionId = permissionId
    }

    func perform() async throws -> some IntentResult {
        await LiveApproval.handler?(.init(hostId: hostId, sessionId: sessionId, permissionId: permissionId, allow: true))
        return .result()
    }
}

struct RejectIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "拒绝操作"
    static let isDiscoverable = false

    @Parameter(title: "电脑") var hostId: String
    @Parameter(title: "对话") var sessionId: String
    @Parameter(title: "审批") var permissionId: String

    init() {}
    init(hostId: String, sessionId: String, permissionId: String) {
        self.hostId = hostId
        self.sessionId = sessionId
        self.permissionId = permissionId
    }

    func perform() async throws -> some IntentResult {
        await LiveApproval.handler?(.init(hostId: hostId, sessionId: sessionId, permissionId: permissionId, allow: false))
        return .result()
    }
}
