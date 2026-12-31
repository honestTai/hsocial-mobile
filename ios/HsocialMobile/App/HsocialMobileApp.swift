import SwiftUI
import UIKit

/// 只有遥控页面可以横屏，其余页面固定竖屏；同时在内存警告时释放 UI 侧文本与生成物提取缓存。
final class OrientationGate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppModel.shared.darkPages > 0 ? .allButUpsideDown : .portrait
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        MarkdownCache.clear()
        ArtifactLinkExtractor.clearCache()
        BotPresentationCache.clear()
    }

    @MainActor static func refresh() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            if AppModel.shared.darkPages == 0 { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in } }
            for window in scene.windows {
                var vc = window.rootViewController
                while let next = vc { next.setNeedsUpdateOfSupportedInterfaceOrientations(); vc = next.presentedViewController }
            }
        }
    }
}

@main
struct HsocialMobileApp: App {
    @UIApplicationDelegateAdaptor(OrientationGate.self) private var orientationGate
    @State private var model = AppModel.shared
    @State private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @State private var pendingLink: PairingLink?
    @State private var linkError: String?
    @AppStorage("appearance.mode") private var appearanceMode = 0 // 0=system, 1=light, 2=dark
    @Environment(\.scenePhase) private var scenePhase

    init() {
        LiveApproval.handler = { request in
            await AppModel.shared.respondFromLiveActivity(hostId: request.hostId, sessionId: request.sessionId,
                                                          permissionId: request.permissionId, decision: request.allow ? "allow_once" : "reject")
            // 只为这次提交在后台连上电脑，完成后断开，回到前台时重新连接。
            if UIApplication.shared.applicationState == .background { AppModel.shared.suspendAll() }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootContainer(pendingLink: $pendingLink)
                .environment(model)
                .tint(Theme.ink)
                .preferredColorScheme(model.darkPages > 0 ? .dark : appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
                .onOpenURL { url in
                    if url.scheme?.lowercased() == "hsocial", url.host?.lowercased() == "live" {
                        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        let hostId = comps?.queryItems?.first(where: { $0.name == "hostId" })?.value
                        let sessionId = comps?.queryItems?.first(where: { $0.name == "sessionId" })?.value
                        let tab = comps?.queryItems?.first(where: { $0.name == "tab" })?.value
                        if let hostId, let sessionId, !hostId.isEmpty, !sessionId.isEmpty {
                            NotificationManager.shared.onOpenTarget?(.session(hostId: hostId, sessionId: sessionId))
                        } else if tab == "schedules", let hostId, !hostId.isEmpty {
                            NotificationManager.shared.onOpenTarget?(.schedules(hostId: hostId))
                        } else {
                            NotificationManager.shared.onOpenTarget?(.inbox)
                        }
                        return
                    }
                    do {
                        pendingLink = try PairingLink.parse(url.absoluteString)
                    } catch {
                        linkError = error.localizedDescription
                    }
                }
                .alert("无法配对", isPresented: Binding(get: { linkError != nil }, set: { if !$0 { linkError = nil } })) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(linkError ?? "")
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                endBackgroundTask()
                model.handleForegroundActive()
                Task { await AppUpdateChecker.shared.check() }
            case .background: lingerThenSuspend()
            default: break
            }
        }
    }

    /// 刚离开 App 时多连一会儿，让锁屏实况和通知能反映最新状态。
    private func lingerThenSuspend() {
        endBackgroundTask()
        let id = UIApplication.shared.beginBackgroundTask {
            model.suspendAll()
            endBackgroundTask()
        }
        guard id != .invalid else { return model.suspendAll() }
        backgroundTask = id
        Task {
            try? await Task.sleep(for: .seconds(20))
            guard backgroundTask == id else { return }
            model.suspendAll()
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

private struct PairingLaunchRequest: Identifiable {
    let id = UUID()
    let mode: PairingFlowView.InputMode?
}

private struct RootContainer: View {
    @Environment(AppModel.self) private var model
    @Binding var pendingLink: PairingLink?

    var body: some View {
        ZStack(alignment: .top) {
            MainShellView()
            if let toast = model.toast {
                ToastBanner(toast: toast)
                    .padding(.top, 58)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }
        }
        .fullScreenCover(item: Binding(get: { pendingLink.map(PairingLinkBox.init) }, set: { pendingLink = $0?.link })) { box in
            PairingFlowView(initial: box.link)
        }
        .onAppear {
            model.connectAll()
            Task { await AppUpdateChecker.shared.check() }
        }
    }
}

struct PairingLinkBox: Identifiable {
    let link: PairingLink
    var id: String { "\(link.hostId)-\(link.expiresAt.timeIntervalSince1970)" }
}

/// 未配对任何设备时的引导页：
/// 支持「电脑局域网直连」与「Linux 7×24 服务器 / 私有中继」双模式切换引导，以及一键扫码 / 短码 / 剪贴板直连。
struct WelcomeView: View {
    let onStartPairing: (PairingFlowView.InputMode?) -> Void
    let onQuickLink: (PairingLink) -> Void

    enum GuideScenario: Int, CaseIterable {
        case desktop = 0
        case linux = 1

        var title: String {
            switch self {
            case .desktop: return "Windows / Mac"
            case .linux: return "Linux 服务器"
            }
        }

        var icon: String {
            switch self {
            case .desktop: return "laptopcomputer"
            case .linux: return "server.rack"
            }
        }
    }

    @State private var scenario: GuideScenario = .desktop

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(Theme.subtle)
                                .frame(width: 72, height: 72)
                            Image(systemName: scenario == .desktop ? "laptopcomputer.and.iphone" : "server.rack")
                                .font(.system(size: 30, weight: .light))
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.top, 36)

                        Text("hsocial 设备互联")
                            .font(.system(size: 27, weight: .semibold))
                            .foregroundStyle(Theme.ink)

                        Text("远程连接你的电脑或 7×24 Linux 无头服务器：实时跟进智能体对话、一键审批写入操作、随时预览产出文档。")
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.ink2)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .padding(.horizontal, 12)

                        HStack(spacing: 6) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.ok)
                            Text("Noise 端到端加密 · 局域网零配置直连 · 私有中继可选")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.ink3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Theme.subtle, in: Capsule())
                    }

                    // 分段场景引导切换
                    HStack(spacing: 6) {
                        ForEach(GuideScenario.allCases, id: \.self) { item in
                            let active = scenario == item
                            Button {
                                Haptics.select()
                                withAnimation(.snappy(duration: 0.18)) { scenario = item }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: item.icon)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(item.title)
                                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? Theme.ink : Theme.ink3)
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(active ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(active ? Theme.line : Color.clear, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 13, style: .continuous))

                    VStack(alignment: .leading, spacing: 13) {
                        if scenario == .desktop {
                            step(1, "在电脑左侧点「设备与 Agent」→「配对与管理设备」，开启连接并生成配对码")
                            step(2, "确认手机与电脑在同一 Wi-Fi 或 Tailscale（无需任何中继）")
                            step(3, "点击下方扫码，在电脑弹窗核对 6 位数字并点「允许」")
                        } else {
                            step(1, "在 Linux 服务器启动无头节点（可选开启内置私有零知识中继）")
                            step(2, "运行 pair 命令获取配对链接或 8 位短码")
                            step(3, "在下方扫码、输入 8 位短码或粘贴链接，核对 6 位码放行")
                        }
                    }
                    .surfaceCard(radius: 18, padding: 16)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }

            // 底部一键操作区（扫码 + 8 位码 + 剪贴板粘贴）
            VStack(spacing: 10) {
                Button {
                    Haptics.tap()
                    onStartPairing(.scan)
                } label: {
                    Label(scenario == .desktop ? "扫码添加电脑" : "扫码添加 Linux 服务器", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidPrimaryButtonStyle(height: 50, radius: 16))
                .accessibilityIdentifier("welcome.pair")

                HStack(spacing: 10) {
                    Button {
                        Haptics.tap()
                        onStartPairing(.code)
                    } label: {
                        Label("8 位短码", systemImage: "number.square")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryRingButtonStyle(height: 44, radius: 14))

                    Button {
                        Haptics.tap()
                        if let text = UIPasteboard.general.string,
                           let parsed = try? PairingLink.parse(text) {
                            onQuickLink(parsed)
                        } else {
                            onStartPairing(.link)
                        }
                    } label: {
                        Label("粘贴链接", systemImage: "link")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondaryRingButtonStyle(height: 44, radius: 14))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 22)
        }
        .background(Theme.desk.ignoresSafeArea())
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Text("\(n)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.primaryLabel)
                .frame(width: 22, height: 22)
                .background(Theme.primaryFill, in: Circle())
            Text(text)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
