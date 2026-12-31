import SwiftUI
import UIKit
import WebKit

private func escapeHTML(_ text: String) -> String {
    text
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&#39;")
}

/// 通用工作台插件宿主页面：任何符合 manifest v1 规范的 workspace-app 均可免改动运行。
struct PluginAppHostView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let hostId: String
    let pluginId: String
    let initialTitle: String?
    @Binding var path: [AppRoute]

    @State private var client: ManageClient?
    @State private var appDescriptor: WorkspaceAppDescriptor?
    @State private var loading = true
    @State private var loadError: String?
    @State private var reloadNonce = 0
    @State private var badgeCount: Int?
    @State private var confirmQueue: [PendingConfirm] = []

    private struct PendingConfirm: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let onApprove: () -> Void
        let onCancel: () -> Void
    }

    private var activeConfirm: PendingConfirm? { confirmQueue.first }
    private var target: ControlTarget? { model.targetInfo(hostId: hostId, viaHostId: nil) }
    private var navTitle: String { appDescriptor?.displayName ?? initialTitle ?? pluginId }

    var body: some View {
        Group {
            if let target, let client {
                if !target.usable {
                    ContentUnavailableView("\(target.name) 离线", systemImage: "wifi.slash", description: Text("重新连接后可以继续使用插件。"))
                } else if loading && appDescriptor == nil {
                    VStack(spacing: 12) {
                        SquareSpinner(size: 20, tint: Theme.ink3)
                        Text("正在加载「\(navTitle)」…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError, appDescriptor == nil {
                    ContentUnavailableView {
                        Label("无法加载插件", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("重试") { reload() }
                            .buttonStyle(InkButtonStyle())
                    }
                } else if let app = appDescriptor {
                    if !app.enabled {
                        ContentUnavailableView {
                            Label("插件已停用", systemImage: "puzzlepiece.extension")
                        } description: {
                            Text("请先在「市场」中启用「\(app.displayName)」。")
                        } actions: {
                            Button("前往市场") { path.append(.manage(hostId: hostId, page: .market)) }
                                .buttonStyle(InkButtonStyle())
                        }
                    } else if !app.hasUI {
                        ContentUnavailableView("此插件无界面视图", systemImage: "terminal", description: Text("该插件仅提供技能、MCP 或后台能力。"))
                    } else {
                        PluginWKWebView(
                            client: client,
                            app: app,
                            isDark: colorScheme == .dark,
                            reloadNonce: reloadNonce,
                            onSetBadge: { badgeCount = $0 },
                            onToast: { isError, title, detail in
                                let text = (detail?.isEmpty == false) ? "\(title)：\(detail!)" : title
                                model.showToast(
                                    icon: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                                    text: text,
                                    isError: isError
                                )
                            },
                            onOpenAccounts: {
                                path.append(.manage(hostId: hostId, page: .accounts))
                            },
                            onOpenSchedules: {
                                path.append(.schedules(hostId: hostId))
                            },
                            onLaunchAgent: { prompt in
                                path.append(.newSession(hostId: hostId, projectId: nil, projectName: nil, prompt: prompt))
                            },
                            onRequestConfirm: { title, message, approve, cancel in
                                if confirmQueue.count >= 8 {
                                    cancel()
                                    return
                                }
                                confirmQueue.append(PendingConfirm(title: title, message: message, onApprove: approve, onCancel: cancel))
                            },
                            onClearConfirms: {
                                cancelAllConfirms()
                            }
                        )
                        .ignoresSafeArea(edges: .bottom)
                    }
                }
            } else {
                ContentUnavailableView("找不到这台电脑", systemImage: "desktopcomputer")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.desk.ignoresSafeArea())
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let badgeCount, badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.attentionDot, in: Capsule())
                }
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新插件")
                Button {
                    path.append(.manage(hostId: hostId, page: .market))
                } label: {
                    Image(systemName: "square.grid.2x2")
                }
                .accessibilityLabel("插件市场")
            }
        }
        .alert(
            activeConfirm?.title ?? "确认操作",
            isPresented: Binding(
                get: { activeConfirm != nil },
                set: { isPresented in
                    if !isPresented, let first = confirmQueue.first {
                        confirmQueue.removeFirst()
                        first.onCancel()
                    }
                }
            )
        ) {
            Button("取消", role: .cancel) {
                if let first = confirmQueue.first {
                    confirmQueue.removeFirst()
                    first.onCancel()
                }
            }
            Button("确认并执行", role: .destructive) {
                if let first = confirmQueue.first {
                    confirmQueue.removeFirst()
                    first.onApprove()
                }
            }
        } message: {
            Text(activeConfirm?.message ?? "")
        }
        .onAppear {
            if client == nil { client = ManageClient(model: model, hostId: hostId) }
        }
        .onDisappear {
            cancelAllConfirms()
        }
        .task(id: "\(hostId)-\(pluginId)-\(reloadNonce)-\(target?.usable == true)") {
            await loadDescriptor()
        }
    }

    private func cancelAllConfirms() {
        let pending = confirmQueue
        confirmQueue.removeAll()
        for item in pending {
            item.onCancel()
        }
    }

    private func reload() {
        cancelAllConfirms()
        WorkspaceAppAssetCache.shared.invalidate(hostId: hostId, pluginId: pluginId)
        reloadNonce += 1
    }

    private func loadDescriptor() async {
        guard let c = client ?? Optional(ManageClient(model: model, hostId: hostId)) else { return }
        if client == nil { client = c }
        guard c.target?.usable == true else { return }
        loading = true
        loadError = nil
        do {
            let res: WorkspaceAppsListResponse = try await c.call("workspaceApps.list")
            if let found = res.apps.first(where: { $0.id == pluginId }) {
                appDescriptor = found
            } else {
                appDescriptor = nil
                loadError = "这台电脑上未找到工作台插件「\(pluginId)」。"
            }
        } catch {
            if appDescriptor == nil {
                loadError = ManageClient.explain(error)
            }
        }
        loading = false
    }
}

// MARK: - Synchronous WKURLSchemeTask Lifecycle Guard (eliminates start/stop race & identifier leaks)

private final class SchemeTaskRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var active: Set<ObjectIdentifier> = []

    func register(_ key: ObjectIdentifier) {
        lock.lock()
        active.insert(key)
        lock.unlock()
    }

    /// Atomically claim completion/stop ownership; returns true only once per task.
    func take(_ key: ObjectIdentifier) -> Bool {
        lock.lock()
        let removed = active.remove(key) != nil
        lock.unlock()
        return removed
    }

    func clearAll() {
        lock.lock()
        active.removeAll()
        lock.unlock()
    }
}

// MARK: - Sandboxed WKWebView Host with Custom URL Scheme + Native Host SDK Bridge

private struct PluginWKWebView: UIViewRepresentable {
    let client: ManageClient
    let app: WorkspaceAppDescriptor
    let isDark: Bool
    let reloadNonce: Int
    let onSetBadge: (Int?) -> Void
    let onToast: (Bool, String, String?) -> Void
    let onOpenAccounts: () -> Void
    let onOpenSchedules: () -> Void
    let onLaunchAgent: (String) -> Void
    let onRequestConfirm: (String, String, @escaping () -> Void, @escaping () -> Void) -> Void
    let onClearConfirms: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true

        // Inject native postMessage bridge before any plugin script runs (main frame only)
        let bridgeBootstrap = """
        (function(){
          if (typeof window.__hsocialNativePost !== 'function') {
            window.__hsocialNativePost = function(json) {
              try { window.webkit.messageHandlers.hsocial.postMessage(String(json)); } catch (e) {}
            };
          }
        })();
        """
        let userScript = WKUserScript(source: bridgeBootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(WeakScriptMessageHandler(context.coordinator), name: "hsocial")
        config.setURLSchemeHandler(context.coordinator, forURLScheme: WorkspaceAppHostProtocol.scheme)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.keyboardDismissMode = .interactive
        webView.navigationDelegate = context.coordinator

        context.coordinator.webView = webView
        context.coordinator.loadEntry()
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let prev = context.coordinator.parent
        context.coordinator.parent = self
        if prev.app.id != app.id || prev.app.version != app.version || prev.reloadNonce != reloadNonce {
            context.coordinator.loadEntry()
        } else if prev.isDark != isDark {
            context.coordinator.pushTheme()
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelAll()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "hsocial")
        webView.navigationDelegate = nil
    }

    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: Coordinator?
        init(_ target: Coordinator) { self.target = target }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.handleScriptMessage(message)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
        private static let pluginCSP = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; media-src 'self' blob: data:; connect-src 'none'; frame-src 'none'; object-src 'none';"
        private static let errorCSP = "default-src 'none'; style-src 'unsafe-inline';"

        var parent: PluginWKWebView
        weak var webView: WKWebView?
        private let schemeRegistry = SchemeTaskRegistry()
        private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
        private var rpcTasks = Set<Task<Void, Never>>()
        private var docGeneration: Int = 0

        init(parent: PluginWKWebView) {
            self.parent = parent
        }

        func cancelAll() {
            docGeneration += 1
            schemeRegistry.clearAll()
            for task in activeTasks.values { task.cancel() }
            activeTasks.removeAll()
            for task in rpcTasks { task.cancel() }
            rpcTasks.removeAll()
            parent.onClearConfirms()
        }

        func loadEntry() {
            cancelAll()
            guard let webView, let entry = parent.app.ui?.entry,
                  let url = WorkspaceAppHostProtocol.entryURL(pluginId: parent.app.id, entry: entry) else { return }
            webView.load(URLRequest(url: url))
        }

        // MARK: WKURLSchemeHandler (serves plugin HTML/CSS/JS/SDK/images via workspaceApps.readAsset)

        nonisolated func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            let key = ObjectIdentifier(urlSchemeTask as AnyObject)
            schemeRegistry.register(key)
            Task { @MainActor in
                self.startSchemeTask(urlSchemeTask, key: key)
            }
        }

        nonisolated func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
            let key = ObjectIdentifier(urlSchemeTask as AnyObject)
            // Synchronously revoke delivery permission before returning to WebKit.
            _ = schemeRegistry.take(key)
            Task { @MainActor in
                self.activeTasks.removeValue(forKey: key)?.cancel()
            }
        }

        private func startSchemeTask(_ urlSchemeTask: any WKURLSchemeTask, key: ObjectIdentifier) {
            let gen = docGeneration
            guard let reqURL = urlSchemeTask.request.url,
                  let entry = parent.app.ui?.entry,
                  let relPath = WorkspaceAppHostProtocol.normalizeAssetPath(url: reqURL, pluginId: parent.app.id, entry: entry)
            else {
                finish(urlSchemeTask, key: key, statusCode: 404, mimeType: "text/plain; charset=utf-8", data: Data("Not found".utf8), csp: Self.errorCSP)
                return
            }

            let hostId = parent.client.hostId
            let pluginId = parent.app.id
            let version = parent.app.version
            let isEntry = relPath == entry

            if let cached = WorkspaceAppAssetCache.shared.get(hostId: hostId, pluginId: pluginId, version: version, path: relPath) {
                let csp = isEntry || cached.mimeType.hasPrefix("text/html") || cached.mimeType.contains("svg") ? Self.pluginCSP : nil
                finish(urlSchemeTask, key: key, statusCode: 200, mimeType: cached.mimeType, data: cached.data, csp: csp)
                return
            }

            let client = parent.client
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.activeTasks.removeValue(forKey: key) }
                do {
                    let asset: WorkspaceAppAsset = try await client.call(
                        "workspaceApps.readAsset",
                        ["pluginId": .string(pluginId), "path": .string(relPath)],
                        timeout: 25
                    )
                    guard !Task.isCancelled, self.docGeneration == gen else { return }
                    guard let bytes = WorkspaceAppHostProtocol.verifyAsset(
                        asset,
                        expectedPluginId: pluginId,
                        expectedVersion: version,
                        expectedPath: relPath
                    ) else {
                        self.finish(urlSchemeTask, key: key, statusCode: 502, mimeType: "text/plain; charset=utf-8", data: Data("Asset integrity check failed".utf8), csp: Self.errorCSP)
                        return
                    }
                    WorkspaceAppAssetCache.shared.put(hostId: hostId, pluginId: pluginId, version: version, path: relPath, data: bytes, mimeType: asset.mimeType)
                    let csp = isEntry || asset.mimeType.hasPrefix("text/html") || asset.mimeType.contains("svg") ? Self.pluginCSP : nil
                    self.finish(urlSchemeTask, key: key, statusCode: 200, mimeType: asset.mimeType, data: bytes, csp: csp)
                } catch {
                    guard !Task.isCancelled, self.docGeneration == gen else { return }
                    let msg = ManageClient.explain(error)
                    let safeMsg = escapeHTML(msg)
                    let html = """
                    <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
                    <body style="font-family:-apple-system,sans-serif;padding:24px;color:#666;text-align:center">
                    <h3 style="color:#222">插件资源加载失败</h3><p>\(safeMsg)</p></body>
                    """
                    self.finish(
                        urlSchemeTask,
                        key: key,
                        statusCode: 502,
                        mimeType: isEntry ? "text/html; charset=utf-8" : "text/plain; charset=utf-8",
                        data: Data((isEntry ? html : msg).utf8),
                        csp: Self.errorCSP
                    )
                }
            }
            activeTasks[key] = task
        }

        private func finish(_ task: any WKURLSchemeTask, key: ObjectIdentifier, statusCode: Int, mimeType: String, data: Data, csp: String?) {
            guard schemeRegistry.take(key), let url = task.request.url else { return }
            var headers: [String: String] = [
                "Content-Type": mimeType,
                "Content-Length": String(data.count),
                "Cache-Control": "private, no-store",
                "X-Content-Type-Options": "nosniff",
                "Referrer-Policy": "no-referrer",
            ]
            if let csp {
                headers["Content-Security-Policy"] = csp
            }
            if let resp = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers) {
                task.didReceive(resp)
            }
            task.didReceive(data)
            task.didFinish()
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let url = webView.url,
                  url.scheme?.lowercased() == WorkspaceAppHostProtocol.scheme,
                  url.host?.lowercased() == parent.app.id.lowercased()
            else { return }
            pushTheme()
            sendToWeb([
                "jsonrpc": .string("2.0"),
                "method": .string("host:ready"),
                "params": .object([
                    "pluginId": .string(parent.app.id),
                    "version": .string(parent.app.version),
                ]),
            ], generation: docGeneration)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            // Only allow same-plugin virtual scheme navigation in the main frame.
            if navigationAction.targetFrame?.isMainFrame == true,
               scheme == WorkspaceAppHostProtocol.scheme,
               url.host?.lowercased() == parent.app.id.lowercased() {
                decisionHandler(.allow)
                return
            }
            if navigationAction.navigationType == .linkActivated,
               navigationAction.targetFrame?.isMainFrame == true,
               (scheme == "http" || scheme == "https") {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            // Reject all subframes and arbitrary origins to preserve strict sandbox isolation.
            decisionHandler(.cancel)
        }

        // MARK: Native <-> WebView JSON-RPC Bridge

        func pushTheme() {
            let isDark = parent.isDark
            sendToWeb([
                "jsonrpc": .string("2.0"),
                "method": .string("host:theme"),
                "params": .object([
                    "ready": .bool(true),
                    "theme": .string(isDark ? "dark" : "light"),
                    "lang": .string("zh-CN"),
                    "hostPlatform": .string("ios"),
                    "tokens": .object(WorkspaceAppHostProtocol.themeTokens(isDark: isDark)),
                ]),
            ], generation: docGeneration)
        }

        private func sendToWeb(_ payload: [String: JSONValue], generation: Int) {
            guard generation == docGeneration,
                  let webView,
                  let currentURL = webView.url,
                  currentURL.scheme?.lowercased() == WorkspaceAppHostProtocol.scheme,
                  currentURL.host?.lowercased() == parent.app.id.lowercased(),
                  let data = try? JSONEncoder().encode(JSONValue.object(payload)),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            let js = "window.__hsocialHostReceive && window.__hsocialHostReceive(\(json));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        private func replyResult(id: JSONValue?, result: JSONValue, generation: Int) {
            guard let id else { return }
            sendToWeb(["jsonrpc": .string("2.0"), "id": id, "result": result], generation: generation)
        }

        private func replyError(id: JSONValue?, code: String, message: String, generation: Int) {
            guard let id else { return }
            sendToWeb([
                "jsonrpc": .string("2.0"),
                "id": id,
                "error": .object(["code": .string(code), "message": .string(message)]),
            ], generation: generation)
        }

        func handleScriptMessage(_ message: WKScriptMessage) {
            // P0-04: Strictly verify message comes from the active plugin's main frame and virtual origin.
            guard message.frameInfo.isMainFrame,
                  let frameURL = message.frameInfo.request.url,
                  frameURL.scheme?.lowercased() == WorkspaceAppHostProtocol.scheme,
                  frameURL.host?.lowercased() == parent.app.id.lowercased(),
                  let raw = message.body as? String,
                  let req = WorkspaceAppHostProtocol.parsePluginRPC(raw)
            else { return }

            let app = parent.app
            let gen = docGeneration
            if WorkspaceAppHostProtocol.hostUIMethods.contains(req.method) {
                if let perm = WorkspaceAppHostProtocol.uiMethodPermissions[req.method],
                   !WorkspaceAppHostProtocol.hasPermission(app, perm) {
                    replyError(id: req.id, code: "PERMISSION_DENIED", message: "插件「\(app.id)」缺少权限 \(perm)", generation: gen)
                    return
                }
                handleHostUIMethod(req, generation: gen)
                return
            }

            // P0-02: Strip untrusted client-supplied approval fields on the initial call.
            var cleanParams = req.params
            cleanParams.removeValue(forKey: "confirm")
            cleanParams.removeValue(forKey: "confirmToken")
            let cleanReq = ParsedPluginRPC(id: req.id, method: req.method, params: cleanParams)

            let client = parent.client
            let isDark = parent.isDark
            var taskRef: Task<Void, Never>?
            let task = Task { @MainActor [weak self] in
                defer { if let t = taskRef { self?.rpcTasks.remove(t) } }
                guard let self else { return }
                await self.forwardBridgeCall(client: client, app: app, req: cleanReq, isDark: isDark, confirmToken: nil, generation: gen)
            }
            taskRef = task
            rpcTasks.insert(task)
        }

        private func handleHostUIMethod(_ req: ParsedPluginRPC, generation: Int) {
            switch req.method {
            case "ui.setBadge":
                let raw = req.params["value"] ?? req.params["count"]
                if raw == nil || raw == .null {
                    parent.onSetBadge(nil)
                } else if let value = raw?.double, value.isFinite {
                    // P0-05: Clamp in Double domain before Int conversion to prevent overflow traps.
                    let clamped = min(999.0, max(0.0, value.rounded(.down)))
                    let n = Int(clamped)
                    parent.onSetBadge(n > 0 ? n : nil)
                } else {
                    replyError(id: req.id, code: "INVALID_PARAMS", message: "badge value must be a finite number", generation: generation)
                    return
                }
                replyResult(id: req.id, result: .object(["ok": .bool(true)]), generation: generation)

            case "ui.toast":
                let isError = req.params["type"]?.string == "error"
                let title = (req.params["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : String($0.prefix(140)) } ?? parent.app.displayName
                let detail = req.params["detail"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280)
                parent.onToast(isError, title, detail.map(String.init))
                replyResult(id: req.id, result: .object(["ok": .bool(true)]), generation: generation)

            case "platforms.capture":
                parent.onOpenAccounts()
                replyResult(id: req.id, result: .object(["ok": .bool(true)]), generation: generation)

            case "schedules.openInHost":
                parent.onOpenSchedules()
                replyResult(id: req.id, result: .object(["ok": .bool(true)]), generation: generation)

            case "agents.launchSession":
                let prompt = (req.params["prompt"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !prompt.isEmpty else {
                    replyError(id: req.id, code: "INVALID_PARAMS", message: "prompt is required", generation: generation)
                    return
                }
                parent.onLaunchAgent(prompt)
                replyResult(id: req.id, result: .object(["ok": .bool(true)]), generation: generation)

            default:
                replyError(id: req.id, code: "UNSUPPORTED", message: "不支持的方法：\(req.method)", generation: generation)
            }
        }

        private func forwardBridgeCall(
            client: ManageClient,
            app: WorkspaceAppDescriptor,
            req: ParsedPluginRPC,
            isDark: Bool,
            confirmToken: String?,
            generation: Int
        ) async {
            guard generation == docGeneration else { return }
            var callParams = req.params
            if let token = confirmToken {
                callParams["confirm"] = .bool(true)
                if !token.isEmpty { callParams["confirmToken"] = .string(token) }
            }
            do {
                let raw: JSONValue = try await client.call(
                    "workspaceApps.call",
                    [
                        "pluginId": .string(app.id),
                        "method": .string(req.method),
                        "params": .object(callParams),
                    ],
                    timeout: WorkspaceAppHostProtocol.callTimeout(for: req.method)
                )
                guard generation == docGeneration else { return }
                if req.method == "plugin.getRuntime", case .object(var dict) = raw {
                    dict["theme"] = .string(isDark ? "dark" : "light")
                    dict["lang"] = .string("zh-CN")
                    dict["hostPlatform"] = .string("ios")
                    replyResult(id: req.id, result: .object(dict), generation: generation)
                    return
                }
                replyResult(id: req.id, result: raw, generation: generation)
            } catch {
                guard generation == docGeneration else { return }
                if confirmToken == nil && error.remoteCode == "CONFIRM_REQUIRED" {
                    let detail = (error as? RemoteError)?.detail
                    let serverToken = detail?["confirmToken"]?.string ?? ""
                    let serverSummary = detail?["summary"]?.string
                    let fallbackSummary = WorkspaceAppHostProtocol.summarizeConfirmAction(method: req.method, params: req.params)
                    let displaySummary = (serverSummary?.isEmpty == false) ? serverSummary! : fallbackSummary
                    let msg = error.localizedDescription.isEmpty || error.localizedDescription == displaySummary
                        ? displaySummary
                        : "\(displaySummary)\n\(error.localizedDescription)"
                    parent.onRequestConfirm(
                        "确认插件「\(app.displayName)」的写入操作",
                        msg,
                        { [weak self] in
                            guard let self, self.docGeneration == generation else { return }
                            var taskRef: Task<Void, Never>?
                            let task = Task { @MainActor [weak self] in
                                defer { if let t = taskRef { self?.rpcTasks.remove(t) } }
                                guard let self else { return }
                                await self.forwardBridgeCall(client: client, app: app, req: req, isDark: isDark, confirmToken: serverToken, generation: generation)
                            }
                            taskRef = task
                            self.rpcTasks.insert(task)
                        },
                        { [weak self] in
                            self?.replyError(id: req.id, code: "USER_CANCELLED", message: "用户取消了写入操作", generation: generation)
                        }
                    )
                    return
                }
                let code = error.remoteCode.isEmpty ? "RPC_ERROR" : error.remoteCode
                replyError(id: req.id, code: code, message: ManageClient.explain(error), generation: generation)
            }
        }
    }
}
