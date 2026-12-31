import SwiftUI

/// 操作电脑工作台里的网页。
struct RemoteBrowserView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let initialId: String?

    @State private var feed = RemoteFeed()
    @State private var pages: [RemoteBrowserPage]?
    @State private var pageId: String?
    @State private var issue: String?
    @State private var run = 0
    @State private var mode: RemotePointerMode = .direct
    @AppStorage("remote.quality") private var qualityRaw = RemoteQuality.auto.rawValue
    @State private var address = ""
    @State private var text = ""
    @State private var typing = false
    @State private var busy = false
    @State private var queue = RemoteQueue()
    @State private var scrolls = ScrollBuffer()
    @FocusState private var addressFocused: Bool
    @FocusState private var focused: Bool

    private var client: RemoteClient { RemoteClient(model: model, hostId: hostId) }
    private var target: ControlTarget? { client.target }
    private var page: RemoteBrowserPage? { pages?.first { $0.id == pageId } }
    private var held: Bool { feed.frame?.held ?? page?.held ?? false }
    private var writable: Bool { target?.usable == true && (page?.sessionId == nil || held) }
    private var tabs: [RemoteFrame.Tab] { feed.frame?.tabs ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            RemoteTopBar(title: page?.projectName ?? page?.sessionTitle ?? "浏览器", subtitle: subtitle, online: target?.usable == true, onBack: { dismiss() }) {
                if let pages, pages.count > 1 {
                    Menu {
                        ForEach(pages) { p in
                            Button { select(p.id) } label: { Label(p.displayTitle, systemImage: p.id == pageId ? "checkmark" : "globe") }
                        }
                    } label: {
                        Label("\(pages.count)", systemImage: "square.on.square").font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 11).frame(height: 34).background(Theme.subtle, in: Capsule())
                    }.accessibilityLabel("切换网页，共 \(pages.count) 个")
                }
                Menu {
                    Picker("画质", selection: $qualityRaw) { ForEach(RemoteQuality.allCases) { Text($0.rawValue).tag($0.rawValue) } }
                    if pageId != nil {
                        Button(role: .destructive) { close() } label: { Label("关闭网页", systemImage: "xmark.circle") }.disabled(!writable)
                    }
                } label: { Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 40, height: 44) }
                .accessibilityLabel("更多")
            }
            if let page, page.sessionId != nil {
                let name = page.agentId.map { model.agentName(hostId: hostId, viaHostId: target?.viaHostId, agentId: $0) } ?? "智能体"
                RemoteHoldBar(text: held ? "你正在操作 · \(name) 已暂停" : "\(name) 正在使用 · 你在观看", held: held, busy: busy) { hold(!held) }
            }
            addressBar
            if tabs.count > 1 { tabStrip }
            content
            if feed.image != nil { controls }
        }
        .remotePage()
        .task(id: run) { await start() }
    }

    private var subtitle: String {
        guard let target else { return "离线" }
        return [target.name, target.routeCaption, target.latencyMs.map { "\($0) ms" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var addressBar: some View {
        HStack(spacing: 2) {
            icon("chevron.left", "后退") { command("back") }
            icon("chevron.right", "前进") { command("forward") }
            TextField("输入网址", text: $address)
                .font(.system(size: 15))
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                .focused($addressFocused)
                .onSubmit(go)
                .padding(.horizontal, 12).frame(height: 38)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .accessibilityIdentifier("browser.address")
            icon("arrow.clockwise", "刷新") { command("reload") }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
        .onChange(of: feed.frame?.url) { _, url in if !addressFocused { address = url ?? "" } }
        .onChange(of: addressFocused) { _, on in
            if !on { if address.isEmpty { address = feed.frame?.url ?? "" } } else {
                // 和 Safari 一样，点地址栏先全选，直接输入就能替换。
                Task { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }
            }
        }
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 15, weight: .medium)).frame(width: 36, height: 40).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(Theme.ink2).disabled(pageId == nil || !writable).accessibilityLabel(label)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tabs) { t in
                    HStack(spacing: 6) {
                        Button { command("switchTab", ["targetId": .string(t.targetId)]) } label: {
                            Text(t.title.flatMap { $0.isEmpty ? nil : $0 } ?? "空白页").lineLimit(1).frame(maxWidth: 130)
                        }
                        if t.active == true {
                            Button { command("closeTab", ["targetId": .string(t.targetId)]) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 24, height: 30) }
                                .accessibilityLabel("关闭标签页")
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium)).buttonStyle(.plain)
                    .foregroundStyle(t.active == true ? Theme.ink : Theme.ink3)
                    .padding(.leading, 11).padding(.trailing, t.active == true ? 2 : 11).frame(height: 32)
                    .background(t.active == true ? Theme.raised : Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .disabled(!writable)
                }
            }.padding(.horizontal, 10).padding(.bottom, 6)
        }
    }

    @ViewBuilder private var content: some View {
        if target?.usable != true, feed.image == nil {
            RemoteNotice(icon: "wifi.slash", title: "电脑离线", detail: "重新连接后会自动继续。")
        } else if let issue {
            RemoteNotice(icon: "exclamationmark.circle", title: "无法打开浏览器", detail: issue, action: ("重试", { run += 1 }))
        } else if pages != nil, pageId == nil {
            RemoteNotice(icon: "globe", title: "没有打开的网页", detail: "在上面输入网址，会在电脑上打开，不使用你日常浏览器的登录状态。")
        } else if let bad = feed.issue, feed.image == nil || bad.endsRemote {
            RemoteNotice(icon: "exclamationmark.circle", title: "画面已中断", detail: bad.message, action: ("重新读取", { feed.reset(); pageId = nil; run += 1 }))
        } else if feed.image == nil {
            SquareSpinner(size: 22, tint: .white).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            RemoteCanvas(image: feed.image, size: feed.size, mode: mode, enabled: writable, onClick: { p, right, clicks in
                command("click_at", ["x": .number(p.x), "y": .number(p.y), "button": .string(right ? "right" : "left"), "clicks": .number(Double(clicks))])
            }, onScroll: { _, _, dy in
                scrolls.add(0, dy, queue: queue) { _, y in if y != 0 { await perform("scroll", ["delta": .number(Double(y))]) } }
            })
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    RemoteModeMenu(mode: $mode)
                    RemoteKey(label: "键盘", icon: "keyboard", active: typing) { typing.toggle(); Task { focused = typing } }
                    ForEach([("esc", nil, "Escape"), ("tab", nil, "Tab"), ("退格", "delete.left", "Backspace"), ("回车", "return", "Enter"),
                             ("左", "arrow.left", "ArrowLeft"), ("上", "arrow.up", "ArrowUp"), ("下", "arrow.down", "ArrowDown"), ("右", "arrow.right", "ArrowRight"),
                             ("上页", nil, "PageUp"), ("下页", nil, "PageDown")] as [(String, String?, String)], id: \.2) { k in
                        RemoteKey(label: k.0, icon: k.1) { command("key", ["key": .string(k.2)]) }
                    }
                }.padding(.horizontal, 10).padding(.vertical, 8)
            }
            if typing {
                RemoteTextBar(text: $text, focused: $focused, placeholder: "先点网页里的输入框，再在这里输入") { submit in
                    if !text.isEmpty { command("insert", ["text": .string(String(text.prefix(4000)))]) }
                    text = ""
                    if submit { command("key", ["key": "Enter"]) }
                }
            }
        }
        .opacity(writable ? 1 : 0.5).disabled(!writable).background(Theme.desk)
    }

    // MARK: - actions

    private func select(_ id: String) {
        pageId = id
        feed.reset()
        run += 1
    }

    private func go() {
        var url = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        if !url.contains("://") { url = (url.hasPrefix("localhost") || url.hasPrefix("127.") ? "http://" : "https://") + url }
        addressFocused = false
        let params: [String: JSONValue] = ["url": .string(url)]
        if pageId == nil {
            Task {
                do {
                    let ref = try await client.call("remote.browser", "navigate", params, as: RemotePageRef.self, timeout: 40)
                    pageId = ref.id
                    run += 1
                } catch { fail(error) }
            }
        } else { command("navigate", params) }
    }

    private func command(_ action: String, _ params: [String: JSONValue] = [:]) {
        guard writable, pageId != nil else { return }
        queue.add { await perform(action, params) }
    }

    private func perform(_ action: String, _ params: [String: JSONValue]) async {
        guard writable, let id = pageId else { return }
        do {
            let ref = try await client.call("remote.browser", action, params.merging(["id": .string(id)]) { a, _ in a }, as: RemotePageRef.self, timeout: 40)
            // 跨站跳转会换一个页面实例，继续跟着新的编号。
            if let next = ref.id, next != id, pageId == id { pageId = next; run += 1 }
            feed.nudge()
        } catch { fail(error) }
    }

    private func hold(_ on: Bool) {
        guard let id = pageId, !busy else { return }
        busy = true
        Task {
            do {
                try await client.send("remote.browser", on ? "take" : "release", ["id": .string(id)])
                run += 1
            } catch { fail(error) }
            busy = false
        }
    }

    private func close() {
        guard let id = pageId else { return }
        Task {
            do {
                try await client.send("remote.browser", "close", ["id": .string(id)])
                pageId = nil
                address = ""
                feed.reset()
                run += 1
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        if error.endsRemote { feed.issue = error as? RemoteError }
        model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
    }

    private func start() async {
        issue = nil
        while target?.usable != true, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(400)) }
        do {
            let list = try await client.call("remote.browser", "list", as: RemoteBrowserList.self).browsers
            pages = list
            if !list.contains(where: { $0.id == pageId }) { pageId = list.first { $0.id == initialId }?.id ?? list.first?.id }
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
            return
        }
        guard !Task.isCancelled, pageId != nil else { return }
        if address.isEmpty { address = page?.url ?? "" }
        await feed.run(client: client, method: "remote.browser", quality: { RemoteQuality(rawValue: qualityRaw) ?? .auto },
                       params: { pageId.map { ["id": .string($0)] } })
    }
}
