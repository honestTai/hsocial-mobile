import SwiftTerm
import SwiftUI
import UIKit

/// 电脑上的终端。智能体的终端默认只读，接管后才能输入。
struct RemoteTerminalView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let hostId: String
    let initialId: String?

    @State private var terminals: [RemoteTerminal]?
    @State private var selected: String?
    @State private var link: TerminalLink?
    @State private var issue: String?
    @State private var busy = false
    @State private var refresh = 0
    @State private var closing: RemoteTerminal?

    private static let snippets = ["git status", "git diff", "npm test", "npm run build", "ls -la"]

    private var client: RemoteClient { RemoteClient(model: model, hostId: hostId) }
    private var target: ControlTarget? { client.target }
    private var current: RemoteTerminal? { terminals?.first { $0.id == selected } }
    private var held: Bool { link?.held ?? current?.held ?? false }
    private var writable: Bool { target?.usable == true && link?.writable == true }

    var body: some View {
        VStack(spacing: 0) {
            RemoteTopBar(title: "终端", subtitle: subtitle, online: target?.usable == true, onBack: { dismiss() }) {
                Menu {
                    ForEach(model.projects[hostId]?.filter { $0.exists != false } ?? []) { p in
                        Button { open(p.id) } label: { Label(p.name, systemImage: "folder") }
                    }
                    Button { open(nil) } label: { Label("默认目录", systemImage: "house") }
                } label: { Image(systemName: "plus").font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44) }
                .disabled(busy || target?.usable != true)
                .accessibilityLabel("新建终端").accessibilityIdentifier("terminal.new")
            }
            if let terminals, !terminals.isEmpty { tabStrip(terminals) }
            if let current, current.agent {
                RemoteHoldBar(text: hint(current), held: held, busy: busy || current.exitCode != nil) { hold(current, !held) }
            }
            content
            if let link, writable { keys(link) }
        }
        .remotePage()
        .task(id: refresh) { await poll() }
        .onChange(of: selected) { _, _ in attach() }
        .onDisappear { link?.stop() }
        .confirmationDialog("关闭这个终端？", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), titleVisibility: .visible) {
            Button("关闭并结束其中的程序", role: .destructive) { if let t = closing { close(t) } }
        }
    }

    private var subtitle: String {
        guard let target else { return "离线" }
        return [target.name, current?.projectName, target.routeCaption, target.latencyMs.map { "\($0) ms" }].compactMap { $0 }.joined(separator: " · ")
    }
    private func hint(_ t: RemoteTerminal) -> String {
        let name = t.agentId.map { model.agentName(hostId: hostId, viaHostId: target?.viaHostId, agentId: $0) } ?? "智能体"
        if t.exitCode != nil { return "\(name) 的命令已结束" }
        return held ? "你正在操作 · \(name) 已停止读写" : "\(name) 正在使用 · 你在只读观看"
    }

    private func tabStrip(_ list: [RemoteTerminal]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(list) { t in
                    let on = t.id == selected
                    HStack(spacing: 5) {
                        Button { selected = t.id } label: {
                            HStack(spacing: 5) {
                                if t.agent {
                                    AgentMark(agentId: t.agentId ?? "", size: 13)
                                    if !t.held, t.exitCode == nil { Image(systemName: "lock.fill").font(.system(size: 9)) }
                                }
                                Text(t.agent ? (t.sessionTitle ?? "智能体") : (t.projectName.map { "\(t.name) · \($0)" } ?? t.name)).lineLimit(1).frame(maxWidth: 140)
                                if t.exitCode != nil { Text("已结束").foregroundStyle(Theme.faint) }
                            }.frame(height: 34).contentShape(Rectangle())
                        }
                        if on, !t.agent || t.held || t.exitCode != nil {
                            Button { if t.exitCode == nil { closing = t } else { close(t) } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 26, height: 34) }
                                .accessibilityLabel("关闭终端")
                        }
                    }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(on ? Theme.ink : Theme.ink3)
                    .padding(.leading, 11).padding(.trailing, 8)
                    .background(on ? Theme.raised : Theme.subtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }.padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    @ViewBuilder private var content: some View {
        if target?.usable != true, link == nil {
            RemoteNotice(icon: "wifi.slash", title: "电脑离线", detail: "重新连接后会自动继续。")
        } else if let issue {
            RemoteNotice(icon: "exclamationmark.circle", title: "无法读取终端", detail: issue, action: ("重试", { self.issue = nil; refresh += 1 }))
        } else if let link {
            TerminalSurface(link: link)
                .id(link.id)
                .padding(.horizontal, 6)
                .overlay(alignment: .top) {
                    if let note = target?.usable != true ? "连接中断，正在重连…" : link.issue {
                        Text(note).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 7).background(.black.opacity(0.8), in: Capsule()).padding(.top, 8)
                    }
                }
                .accessibilityIdentifier("terminal.surface")
        } else if terminals != nil {
            RemoteNotice(icon: "terminal", title: "没有打开的终端", detail: "在电脑上新开一个，断开手机后它会继续运行。", action: ("新建终端", { open(nil) }))
        } else {
            SquareSpinner(size: 22, tint: .white).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func keys(_ link: TerminalLink) -> some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Self.snippets, id: \.self) { s in
                        Button { Haptics.select(); link.type(s) } label: {
                            Text(s).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Theme.ink2)
                                .padding(.horizontal, 11).frame(height: 32).background(Theme.subtle, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                    Button { if let s = UIPasteboard.general.string { link.type(s) } } label: {
                        Label("粘贴", systemImage: "doc.on.clipboard").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 11).frame(height: 32).background(Theme.subtle, in: Capsule())
                    }.buttonStyle(.plain)
                }.padding(.horizontal, 10)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    RemoteKey(label: "键盘", icon: "keyboard") { link.toggleKeyboard() }
                    RemoteKey(label: "⌃C") { link.send("\u{3}") }
                    RemoteKey(label: "esc") { link.send("\u{1b}") }
                    RemoteKey(label: "tab") { link.send("\t") }
                    RemoteKey(label: "ctrl", active: link.control) { link.toggleControl() }
                    RemoteKey(label: "上", icon: "arrow.up") { link.arrow("A") }
                    RemoteKey(label: "下", icon: "arrow.down") { link.arrow("B") }
                    RemoteKey(label: "左", icon: "arrow.left") { link.arrow("D") }
                    RemoteKey(label: "右", icon: "arrow.right") { link.arrow("C") }
                    ForEach(["|", "~", "/", "-"], id: \.self) { c in RemoteKey(label: c) { link.send(c) } }
                    RemoteKey(label: "回车", icon: "return") { link.send("\r") }
                }.padding(.horizontal, 10)
            }
        }
        .padding(.vertical, 8).background(Theme.desk)
    }

    // MARK: - actions

    private func attach() {
        link?.stop()
        guard let t = current else { link = nil; return }
        link = TerminalLink(terminal: t, client: client)
    }

    private func open(_ projectId: String?) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let t = try await client.call("remote.terminal", "run", ["projectId": projectId.json, "cols": 52, "rows": 30], as: RemoteTerminal.self)
                terminals = (terminals ?? []) + [t]
                selected = t.id
                Task { try? await Task.sleep(for: .milliseconds(400)); link?.focus() }
            } catch { toast(error) }
        }
    }

    private func hold(_ t: RemoteTerminal, _ on: Bool) {
        guard !busy else { return }
        busy = true
        Haptics.tap()
        Task {
            defer { busy = false }
            do {
                let next = try await client.call("remote.terminal", on ? "take" : "release", ["id": .string(t.id)], as: RemoteTerminal.self)
                replace(next)
                link?.update(next)
            } catch { toast(error) }
        }
    }

    private func close(_ t: RemoteTerminal) {
        Task {
            do { try await client.send("remote.terminal", "close", ["id": .string(t.id)]) } catch {
                if error.remoteCode != "not_found" { return toast(error) }
            }
            terminals?.removeAll { $0.id == t.id }
            if selected == t.id { selected = terminals?.first?.id }
        }
    }

    private func replace(_ t: RemoteTerminal) {
        if let i = terminals?.firstIndex(where: { $0.id == t.id }) { terminals?[i] = t }
    }
    private func toast(_ error: Error) { model.showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true) }

    private func poll() async {
        if let target, target.usable, model.projects[hostId] == nil { Task { try? await model.loadProjects(target) } }
        while !Task.isCancelled {
            if target?.usable == true {
                do {
                    let list = try await client.call("remote.terminal", "list", as: RemoteTerminalList.self).terminals
                    guard !Task.isCancelled else { return }
                    if list != terminals { terminals = list }
                    if let now = current { link?.update(now) }
                    if !list.contains(where: { $0.id == selected }) { selected = list.first { $0.id == initialId }?.id ?? list.first?.id }
                } catch {
                    guard !Task.isCancelled else { return }
                    if error.endsRemote || terminals == nil {
                        issue = error.localizedDescription
                        link?.stop()
                        return
                    }
                }
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

/// 一个终端的输出流与输入。
@MainActor @Observable
final class TerminalLink {
    let id: String
    private(set) var held: Bool
    private(set) var writable: Bool
    private(set) var control = false
    private(set) var issue: String?

    @ObservationIgnored let view: TerminalView
    @ObservationIgnored private let client: RemoteClient
    @ObservationIgnored private var proxy: Proxy?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var resizer: Task<Void, Never>?
    @ObservationIgnored private var outbox = ""
    @ObservationIgnored private var flushing = false
    /// 重放历史输出时，终端会自动应答其中的查询序列，不能把应答再发给电脑。
    @ObservationIgnored private var replaying = true
    @ObservationIgnored private var size: (cols: Int, rows: Int)?
    @ObservationIgnored private var observer: NSObjectProtocol?

    init(terminal: RemoteTerminal, client: RemoteClient) {
        id = terminal.id
        held = terminal.held
        writable = terminal.writable
        self.client = client
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 380, height: 480), font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.nativeBackgroundColor = UIColor(red: 0x14 / 255, green: 0x14 / 255, blue: 0x16 / 255, alpha: 1)
        view.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
        view.caretColor = UIColor(red: 0xF2 / 255, green: 0x58 / 255, blue: 0x1B / 255, alpha: 1)
        view.inputAccessoryView = nil
        view.allowMouseReporting = false
        view.keyboardAppearance = .dark
        let proxy = Proxy(self)
        self.proxy = proxy
        view.terminalDelegate = proxy
        observer = NotificationCenter.default.addObserver(forName: .terminalViewControlModifierReset, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.control = false }
        }
        reader = Task { [weak self] in await self?.read() }
    }

    func stop() {
        reader?.cancel()
        resizer?.cancel()
        _ = view.resignFirstResponder()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    func update(_ t: RemoteTerminal) {
        guard t.id == id else { return }
        let was = writable
        if held != t.held { held = t.held }
        if writable != t.writable { writable = t.writable }
        if writable, !was { pushSize() }
        if !writable { _ = view.resignFirstResponder() }
    }

    private func read() async {
        var cursor = 0
        while !Task.isCancelled {
            guard client.target?.usable == true else {
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            do {
                let r = try await client.call("remote.terminal", "read", ["id": .string(id), "cursor": .number(Double(cursor)), "waitMs": 5000],
                                              as: RemoteOutput.self, timeout: 20)
                guard !Task.isCancelled else { return }
                if r.reset {
                    replaying = true
                    view.getTerminal().resetToInitialState()
                }
                if !r.output.isEmpty { view.feed(text: r.output) }
                cursor = r.cursor
                if !r.more { replaying = false }
                if held != r.held { held = r.held }
                let can = r.exitCode == nil && (!r.agent || r.held)
                if writable != can { writable = can; if can { pushSize() } }
                if issue != nil { issue = nil }
                if r.exitCode != nil, !r.more { return }
            } catch {
                guard !Task.isCancelled else { return }
                if error.endsRemote { issue = error.localizedDescription; writable = false; return }
                issue = "暂时读不到输出，正在重试…"
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func send(_ text: String) {
        guard writable, !replaying, !text.isEmpty else { return }
        outbox += text
        guard !flushing else { return }
        flushing = true
        Task {
            while !outbox.isEmpty, writable {
                let chunk = String(outbox.prefix(8000))
                outbox.removeFirst(chunk.count)
                do { try await client.send("remote.terminal", "input", ["id": .string(id), "data": .string(chunk)]) } catch {
                    // 不确定电脑是否收到，不重发，避免命令执行两次。
                    outbox = ""
                    client.model.showToast(icon: "exclamationmark.triangle.fill", text: "输入没有确认送达：\(error.localizedDescription)", isError: true)
                }
            }
            outbox = ""
            flushing = false
        }
    }
    /// 填入文字但不回车；多行内容按粘贴处理，不会逐行执行。
    func type(_ s: String) {
        let body = s.replacingOccurrences(of: "\r\n", with: "\n")
        if view.getTerminal().bracketedPasteMode { send("\u{1b}[200~" + body.replacingOccurrences(of: "\u{1b}", with: "") + "\u{1b}[201~") }
        else { send(body.replacingOccurrences(of: "\n", with: " ")) }
    }
    func arrow(_ code: String) { send((view.getTerminal().applicationCursor ? "\u{1b}O" : "\u{1b}[") + code) }
    func toggleControl() {
        view.controlModifier.toggle()
        control = view.controlModifier
        if control { focus() }
    }
    func focus() { if writable { _ = view.becomeFirstResponder() } }
    func toggleKeyboard() { if view.isFirstResponder { _ = view.resignFirstResponder() } else { focus() } }

    fileprivate func resized(_ cols: Int, _ rows: Int) {
        guard cols > 1, rows > 1 else { return }
        size = (cols, rows)
        pushSize()
    }
    private func pushSize() {
        guard writable, size != nil else { return }
        resizer?.cancel()
        resizer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.writable, let size = self.size else { return }
            try? await self.client.send("remote.terminal", "resize", ["id": .string(self.id), "cols": .number(Double(size.cols)), "rows": .number(Double(size.rows))])
        }
    }

    private final class Proxy: TerminalViewDelegate {
        weak var link: TerminalLink?
        init(_ link: TerminalLink) { self.link = link }
        private func main(_ work: @escaping @MainActor (TerminalLink) -> Void) {
            // SwiftTerm 都在主线程回调；重放期间要在 feed 返回前判断，所以同步执行。
            MainActor.assumeIsolated { if let link { work(link) } }
        }
        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let text = String(decoding: data, as: UTF8.self)
            main { $0.send(text) }
        }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { main { $0.resized(newCols, newRows) } }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            main { _ in UIApplication.shared.open(url) }
        }
        func bell(source: TerminalView) {}
        // 终端里的程序不能改写手机剪贴板。
        func clipboardCopy(source: TerminalView, content: Data) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

private struct TerminalSurface: UIViewRepresentable {
    let link: TerminalLink
    func makeUIView(context: Context) -> TerminalView { link.view }
    func updateUIView(_ view: TerminalView, context: Context) {}
}
