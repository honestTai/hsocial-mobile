import SwiftUI
import UIKit

/// 操作电脑的整个桌面。
struct RemoteScreenView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var scenePhase
    let hostId: String

    enum Modifier: String, CaseIterable, Identifiable {
        case cmd = "⌘", alt = "⌥", ctrl = "⌃", shift = "⇧"
        var id: String { rawValue }
        var code: String { switch self { case .cmd: "MetaLeft"; case .alt: "AltLeft"; case .ctrl: "ControlLeft"; case .shift: "ShiftLeft" } }
        var spoken: String { switch self { case .cmd: "Command"; case .alt: "Option"; case .ctrl: "Control"; case .shift: "Shift" } }
    }

    @State private var stream = RemoteDesktopStream()
    @State private var run = 0
    @AppStorage("remote.desktop.mode") private var modeRaw = RemotePointerMode.trackpad.rawValue
    @AppStorage("remote.desktop.quality") private var qualityRaw = DesktopQuality.auto.rawValue
    @State private var typing = false
    @State private var once: Set<Modifier> = []
    @State private var locked: Set<Modifier> = []
    @State private var shortcutProfile: RemoteShortcutProfile = .default
    @State private var showCustomizeShortcuts = false
    @State private var voiceInput = RemoteVoiceInput()

    private var client: RemoteClient { RemoteClient(model: model, hostId: hostId) }
    private var target: ControlTarget? { client.target }
    private var flat: Bool { vertical == .compact }
    private var live: Bool { stream.phase == .live }
    /// 单指滚动在「直接点按」里已经有了，这里只留两种方式。
    private var mode: RemotePointerMode { modeRaw == RemotePointerMode.direct.rawValue ? .direct : .trackpad }

    var body: some View {
        VStack(spacing: 0) {
            if !flat {
                RemoteTopBar(title: target?.name ?? "桌面", subtitle: subtitle, online: target?.usable == true, onBack: { dismiss() }) {
                    keyboardButton
                    menu
                }
            }
            ZStack {
                DesktopCanvas(stream: stream, mode: mode, typing: $typing, shortcut: !mods.isEmpty, onText: typed)
                    .opacity(live ? 1 : 0.35)
                    .allowsHitTesting(live)
                overlay
            }
            .overlay(alignment: .topTrailing) {
                if flat {
                    HStack(spacing: 0) {
                        Button { dismiss() } label: { Image(systemName: "chevron.left").frame(width: 40, height: 40) }.accessibilityLabel("返回")
                        keyboardButton
                        menu
                    }
                    .foregroundStyle(.white).background(.black.opacity(0.55), in: Capsule()).padding(8)
                }
            }
            .overlay(alignment: .bottom) {
                if live {
                    RemoteFloatingShortcutBar(
                        hostId: hostId,
                        platform: target?.platform ?? "darwin",
                        compact: flat,
                        profile: $shortcutProfile,
                        onceModifiers: $once,
                        lockedModifiers: $locked,
                        voice: voiceInput,
                        onRunAction: runShortcut,
                        onCycleModifier: cycle,
                        onSendKey: key,
                        onSendText: sendVoiceText,
                        onOpenCustomize: { showCustomizeShortcuts = true }
                    )
                }
            }
        }
        .remotePage()
        .statusBarHidden(flat)
        .persistentSystemOverlays(flat ? .hidden : .automatic)
        .task(id: run) {
            stream.quality = DesktopQuality(rawValue: qualityRaw) ?? .auto
            await stream.run(client: client)
        }
        .onAppear {
            shortcutProfile = RemoteShortcutStore.load(hostId: hostId)
            stream.onClipboard = { text in
                guard !text.isEmpty else { return model.showToast(icon: "doc.on.clipboard", text: "电脑剪贴板里没有文字") }
                UIPasteboard.general.string = text
                model.showToast(icon: "doc.on.clipboard.fill", text: "已复制到手机")
            }
        }
        .onChange(of: stream.phase) { _, next in
            if next != .live {
                voiceInput.cancel()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                voiceInput.cancel()
            }
        }
        .onDisappear {
            voiceInput.cancel()
        }
        .sheet(isPresented: $showCustomizeShortcuts) {
            RemoteShortcutCustomizeSheet(
                hostId: hostId,
                hostName: target?.name ?? "远程电脑",
                platform: target?.platform ?? "darwin",
                profile: $shortcutProfile
            )
        }
    }

    private var subtitle: String {
        guard let target else { return "离线" }
        return [target.routeCaption, stream.rtt.map { "\($0) ms" }].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var overlay: some View {
        switch stream.phase {
        case .live: EmptyView()
        case .connecting(let note):
            VStack(spacing: 12) {
                SquareSpinner(size: 22, tint: .white)
                Text(note.isEmpty ? "正在连接…" : note).font(.system(size: 13.5)).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center)
            }
            .padding(24)
        case .ended(let message):
            let blocked = model.isRemoteDesktopBlockedByFreeRelay(hostId: hostId) || message.contains("官方免费中继")
            RemoteNotice(
                icon: blocked ? "network.slash" : "display",
                title: blocked ? "官方免费中继不支持远程桌面" : "远程桌面已结束",
                detail: message,
                action: (blocked ? "重新检测连接" : "重新连接", { run += 1 })
            )
        }
    }

    private var keyboardButton: some View {
        Button { typing.toggle() } label: {
            Image(systemName: typing ? "keyboard.chevron.compact.down" : "keyboard").font(.system(size: 16, weight: .medium)).frame(width: 40, height: 44)
        }
        .disabled(!live).accessibilityLabel(typing ? "收起键盘" : "键盘").accessibilityIdentifier("screen.keyboard")
    }

    private var menu: some View {
        Menu {
            Picker("操作方式", selection: $modeRaw) {
                ForEach([RemotePointerMode.trackpad, .direct]) { Label($0.rawValue, systemImage: $0.icon).tag($0.rawValue) }
            }
            if stream.displays.count > 1 {
                Picker("显示器", selection: Binding(get: { stream.display ?? 0 }, set: { stream.select(display: $0) })) {
                    ForEach(Array(stream.displays.enumerated()), id: \.element.id) { i, d in Text(d.name.isEmpty ? "显示器 \(i + 1)" : d.name).tag(d.id) }
                }
            }
            // Windows 电脑把 Meta 当 Ctrl、Control 当 Win 键（见桌面端 native/README.md）。
            if target?.platform.lowercased() == "win32" {
                Menu("快捷操作") {
                    Button("切换窗口 Alt+Tab") { press("AltLeft", "Tab") }
                    Button("开始菜单") { press("ControlLeft") }
                    Button("任务视图 Win+Tab") { press("ControlLeft", "Tab") }
                    Button("显示桌面 Win+D") { press("ControlLeft", "KeyD") }
                    Button("切换输入法 Win+空格") { press("ControlLeft", "Space") }
                    Button("全选 Ctrl+A") { press("MetaLeft", "KeyA") }
                    Button("撤销 Ctrl+Z") { press("MetaLeft", "KeyZ") }
                    Button("关闭窗口 Alt+F4") { press("AltLeft", "F4") }
                }.disabled(!live)
            } else {
            Menu("快捷操作") {
                Button("切换应用 ⌘⇥") { press("MetaLeft", "Tab") }
                Button("聚焦搜索 ⌘空格") { press("MetaLeft", "Space") }
                Button("调度中心 ⌃↑") { press("ControlLeft", "ArrowUp") }
                Button("切换输入法 ⌃空格") { press("ControlLeft", "Space") }
                Button("全选 ⌘A") { press("MetaLeft", "KeyA") }
                Button("撤销 ⌘Z") { press("MetaLeft", "KeyZ") }
                Button("关闭窗口 ⌘W") { press("MetaLeft", "KeyW") }
                Button("锁定屏幕 ⌃⌘Q") { press("ControlLeft", "MetaLeft", "KeyQ") }
            }.disabled(!live)
            }
            Section {
                Button { copy() } label: { Label("复制选中内容到手机", systemImage: "doc.on.doc") }
                Button { paste() } label: { Label("粘贴手机剪贴板", systemImage: "doc.on.clipboard") }
                Button(action: saveShot) { Label("存截图", systemImage: "square.and.arrow.down") }
            }.disabled(!live)
            Picker("画质", selection: $qualityRaw) { ForEach(DesktopQuality.allCases) { Text($0.label).tag($0.rawValue) } }
        } label: { Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium)).frame(width: 40, height: 44) }
        .accessibilityLabel("更多")
        .onChange(of: qualityRaw) { _, next in stream.quality = DesktopQuality(rawValue: next) ?? .auto }
    }

    // MARK: - 操作

    private var mods: Set<Modifier> { once.union(locked) }

    /// 执行悬浮快捷指令栏中的单条组合键（自动兼容 macOS 与 Windows 修饰键映射）。
    private func runShortcut(_ action: RemoteShortcutAction) {
        let codes = action.keyCodes(for: target?.platform ?? "darwin")
        guard !codes.isEmpty else { return }
        if !mods.isEmpty && codes.count == 1 {
            key(codes[0])
        } else {
            stream.input(DesktopKeys.chord(codes))
            once.removeAll()
        }
    }

    /// 下发本机语音识别结果：按安全长度分片发送 `text`，默认不自动追加回车，避免终端误执行。
    private func sendVoiceText(_ raw: String, submitEnter: Bool) {
        let chunks = RemoteTextChunker.prepareForRemoteInput(raw, stripNewlines: true)
        guard !chunks.isEmpty else { return }
        for chunk in chunks {
            stream.input([.object(["t": "text", "text": .string(chunk)])])
        }
        if submitEnter {
            stream.input(DesktopKeys.chord(["Enter"]))
        }
    }

    /// 点一次对下一个按键生效，再点一次锁定，第三次取消。
    private func cycle(_ m: Modifier) {
        if locked.remove(m) != nil { return }
        if once.remove(m) != nil { locked.insert(m) } else { once.insert(m) }
    }
    private func press(_ codes: String...) { stream.input(DesktopKeys.chord(codes)) }
    private func key(_ code: String) {
        stream.input(DesktopKeys.chord(Modifier.allCases.filter(mods.contains).map(\.code) + [code]))
        once.removeAll()
    }
    private func typed(_ text: String?) {
        guard let text else { return key("Backspace") }
        if !mods.isEmpty, text.count == 1, let code = DesktopKeys.code(for: text.first!) { return key(code) }
        stream.input([.object(["t": "text", "text": .string(text)])])
    }
    private func copy() {
        press("MetaLeft", "KeyC")
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            stream.tell(["op": "clipboard", "id": 1])
        }
    }
    private func paste() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return model.showToast(icon: "doc.on.clipboard", text: "剪贴板里没有文字") }
        guard text.count <= 100_000 else { return model.showToast(icon: "doc.on.clipboard", text: "内容太长，请用「互传」发送文件", isError: true) }
        stream.tell(["op": "clipboard", "id": 0, "text": .string(text)])
        press("MetaLeft", "KeyV")
    }
    private func saveShot() {
        guard let image = stream.snapshot() else { return }
        PhotoSaver.shared.save(image) { ok in
            model.showToast(icon: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            text: ok ? "截图已存到相册" : "没有相册权限，可在系统设置里打开", isError: !ok)
        }
    }
}

final class PhotoSaver: NSObject {
    static let shared = PhotoSaver()
    private var done: ((Bool) -> Void)?
    func save(_ image: UIImage, done: @escaping (Bool) -> Void) {
        self.done = done
        UIImageWriteToSavedPhotosAlbum(image, self, #selector(finish(_:error:context:)), nil)
    }
    @objc private func finish(_ image: UIImage, error: Error?, context: UnsafeRawPointer?) {
        let call = done
        done = nil
        DispatchQueue.main.async { call?(error == nil) }
    }
}
