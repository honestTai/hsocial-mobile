import Foundation

/// 全局导航目标（统一在外层 NavigationStack 中，push 后自动隐藏 Tab Bar）。
enum AppRoute: Hashable {
    case session(hostId: String, viaHostId: String?, sessionId: String)
    case bot(hostId: String, viaHostId: String?, botId: String)
    case file(hostId: String, viaHostId: String?, target: String, name: String)
    case scopedFile(hostId: String, viaHostId: String?, target: String, name: String, sessionId: String?, worktreePath: String?, projectId: String?)
    case newSession(hostId: String, projectId: String?, projectName: String?, prompt: String)
    case inbox
    case computers
    case manage(hostId: String, page: ManagePage)
    case pluginApp(hostId: String, pluginId: String, title: String)
    case schedules(hostId: String)
    case files(hostId: String?)
    case remoteScreen(hostId: String)
    case remoteTerminal(hostId: String, terminalId: String?)
    case remoteBrowser(hostId: String, browserId: String?)
}
