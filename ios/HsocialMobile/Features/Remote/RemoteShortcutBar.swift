import SwiftUI

/// 4K 远程桌面底部可自定义悬浮快捷指令栏：
/// - 竖屏/横屏通用，支持一键折叠成角落胶囊，不遮挡 4K 画面；
/// - 内置 ^C / Esc / Tab / ⌘K / 切窗 / 回车 / 退格 + 本机语音转文字 + 修饰键/方向键抽屉 + 自定义排序增删。
struct RemoteFloatingShortcutBar: View {
    let hostId: String
    let platform: String
    let compact: Bool
    @Binding var profile: RemoteShortcutProfile
    @Binding var onceModifiers: Set<RemoteScreenView.Modifier>
    @Binding var lockedModifiers: Set<RemoteScreenView.Modifier>
    var voice: RemoteVoiceInput
    var onRunAction: (RemoteShortcutAction) -> Void
    var onCycleModifier: (RemoteScreenView.Modifier) -> Void
    var onSendKey: (String) -> Void
    var onSendText: (String, Bool) -> Void
    var onOpenCustomize: () -> Void

    @State private var showFullKeys = false

    private var activeMods: Set<RemoteScreenView.Modifier> {
        onceModifiers.union(lockedModifiers)
    }

    var body: some View {
        VStack(spacing: 8) {
            // 本地语音转文字预览条（确认后再发送，默认不自动回车以防终端误执行）
            if voice.isActive || !voice.transcript.isEmpty || voice.errorMessage != nil {
                voicePreviewBanner
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // 展开修饰键 & 方向键抽屉（保留原有全部粘滞/锁定修饰键与方向键能力）
            if !profile.collapsed && showFullKeys {
                modifierAndArrowDrawer
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if profile.collapsed {
                HStack {
                    Spacer()
                    Button {
                        Haptics.select()
                        withAnimation(.snappy(duration: 0.2)) {
                            profile.collapsed = false
                            RemoteShortcutStore.save(profile, hostId: hostId)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "command")
                                .font(.system(size: 12, weight: .semibold))
                            Text("快捷栏")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("展开快捷指令栏")
                }
            } else {
                floatingPill
            }
        }
        .padding(.horizontal, compact ? 12 : 10)
        .padding(.bottom, compact ? 6 : 8)
        .animation(.snappy(duration: 0.2), value: profile.collapsed)
        .animation(.snappy(duration: 0.2), value: showFullKeys)
        .animation(.snappy(duration: 0.2), value: voice.isListening)
    }

    private var floatingPill: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(profile.resolvedPinned) { action in
                        shortcutKey(action)
                    }
                }
                .padding(.vertical, 2)
            }

            Rectangle()
                .fill(.white.opacity(0.16))
                .frame(width: 1, height: 22)

            // 本地语音转文字按钮
            Button {
                Haptics.select()
                voice.toggle()
            } label: {
                Image(systemName: voice.isListening ? "waveform.circle.fill" : voice.isAuthorizing ? "ellipsis.circle" : "mic.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(voice.isListening ? .red : .white)
                    .frame(width: 34, height: 34)
                    .background(
                        voice.isListening ? Color.red.opacity(0.22) : Color.white.opacity(0.12),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.isActive ? "停止语音识别" : "本机离线语音输入")

            // 展开修饰键 & 方向键
            Button {
                Haptics.select()
                showFullKeys.toggle()
            } label: {
                Image(systemName: showFullKeys ? "chevron.down" : "slider.horizontal.3")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(showFullKeys || !activeMods.isEmpty ? Theme.orange : .white.opacity(0.88))
                    .frame(width: 32, height: 34)
                    .background(Color.white.opacity(showFullKeys ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showFullKeys ? "收起修饰键与方向键" : "展开修饰键与方向键")

            // 自定义快捷指令栏
            Button {
                Haptics.select()
                onOpenCustomize()
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("自定义快捷指令栏")

            // 折叠按钮（横屏看 4K 画面时一键收纳）
            Button {
                Haptics.select()
                showFullKeys = false
                profile.collapsed = true
                RemoteShortcutStore.save(profile, hostId: hostId)
            } label: {
                Image(systemName: "chevron.compact.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 24, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("折叠快捷栏")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial.opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }

    private func shortcutKey(_ action: RemoteShortcutAction) -> some View {
        let label = action.badge(for: platform)
        let isInterrupt = action.id == "interrupt"
        return Button {
            Haptics.select()
            onRunAction(action)
        } label: {
            Group {
                if let icon = action.icon, label == "⇄" || label == "↵" || label == "⌫" {
                    Image(systemName: icon)
                        .font(.system(size: 13.5, weight: .semibold))
                } else {
                    Text(label)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                }
            }
            .foregroundStyle(isInterrupt ? Color(red: 1.0, green: 0.56, blue: 0.48) : .white)
            .frame(minWidth: 36, minHeight: 34)
            .padding(.horizontal, label.count > 2 ? 7 : 4)
            .background(
                isInterrupt ? Color.red.opacity(0.22) : Color.white.opacity(0.12),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(isInterrupt ? Color.red.opacity(0.35) : Color.white.opacity(0.1), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
    }

    private var modifierAndArrowDrawer: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(RemoteScreenView.Modifier.allCases) { mod in
                    RemoteKey(
                        label: RemoteModifierPresentation.label(code: mod.code, platform: platform),
                        active: activeMods.contains(mod),
                        locked: lockedModifiers.contains(mod)
                    ) { onCycleModifier(mod) }
                    .accessibilityLabel(RemoteModifierPresentation.spoken(code: mod.code, platform: platform))
                    .accessibilityValue(lockedModifiers.contains(mod) ? "已锁定" : onceModifiers.contains(mod) ? "下一次按键生效" : "")
                }
                Rectangle().fill(.white.opacity(0.16)).frame(width: 1, height: 22).padding(.horizontal, 2)
                RemoteKey(label: "左", icon: "arrow.left") { onSendKey("ArrowLeft") }
                RemoteKey(label: "上", icon: "arrow.up") { onSendKey("ArrowUp") }
                RemoteKey(label: "下", icon: "arrow.down") { onSendKey("ArrowDown") }
                RemoteKey(label: "右", icon: "arrow.right") { onSendKey("ArrowRight") }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.14), lineWidth: 0.75)
        )
    }

    private var voicePreviewBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(voice.errorMessage != nil ? Color.orange : voice.isListening ? Color.red : voice.isAuthorizing ? Color.yellow : Color.green)
                    .frame(width: 8, height: 8)
                Text(
                    voice.errorMessage
                        ?? (voice.transcript.isEmpty
                            ? (voice.isAuthorizing ? "正在请求麦克风与本机语音权限…" : voice.isListening ? "本机离线语音识别中，请开始说话…" : "识别完成")
                            : voice.transcript)
                )
                .font(.system(size: 13))
                .foregroundStyle(voice.errorMessage != nil ? Color(red: 1.0, green: 0.65, blue: 0.55) : .white)
                .lineLimit(3)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button("取消") {
                    voice.cancel()
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.white.opacity(0.1), in: Capsule())

                Spacer(minLength: 0)

                if voice.canSendTranscript {
                    Button("仅填入") {
                        let text = voice.transcript
                        voice.cancel()
                        onSendText(text, false)
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.18), in: Capsule())

                    Button("填入并回车") {
                        let text = voice.transcript
                        voice.cancel()
                        onSendText(text, true)
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(.white, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 0.75)
        )
    }
}

/// 自定义悬浮快捷指令栏配置页：支持启用/停用、上下调序、添加自定义组合键、按主机持久化与恢复默认。
struct RemoteShortcutCustomizeSheet: View {
    let hostId: String
    let hostName: String
    let platform: String
    @Binding var profile: RemoteShortcutProfile
    @Environment(\.dismiss) private var dismiss

    @State private var customLabel = ""
    @State private var customKey = "KeyK"
    @State private var useMeta = true
    @State private var useCtrl = false
    @State private var useAlt = false
    @State private var useShift = false

    private static let customKeyOptions: [(label: String, code: String)] = [
        ("A", "KeyA"), ("C", "KeyC"), ("D", "KeyD"), ("F", "KeyF"), ("K", "KeyK"),
        ("L", "KeyL"), ("P", "KeyP"), ("R", "KeyR"), ("S", "KeyS"), ("T", "KeyT"),
        ("V", "KeyV"), ("W", "KeyW"), ("Z", "KeyZ"),
        ("Tab", "Tab"), ("Esc", "Escape"), ("Space", "Space"), ("Enter", "Enter"), ("`", "Backquote"),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(profile.resolvedPinned) { action in
                        HStack {
                            Text(action.badge(for: platform))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(action.title)
                                .font(.system(size: 14))
                            Spacer()
                            if profile.pinnedIds.count > 1 {
                                Button(role: .destructive) {
                                    removePinned(action.id)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .onMove { from, to in
                        profile.pinnedIds.move(fromOffsets: from, toOffset: to)
                        save()
                    }
                } header: {
                    Text("已固定在「\(hostName)」悬浮栏（拖动排序）")
                }

                Section("可添加的快捷指令") {
                    let pinnedSet = Set(profile.pinnedIds)
                    ForEach(profile.allActions.filter { !pinnedSet.contains($0.id) }) { action in
                        HStack {
                            Text(action.badge(for: platform))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(action.title)
                                .font(.system(size: 14))
                            Spacer()
                            Button {
                                profile.pinnedIds.append(action.id)
                                save()
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Theme.orange)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("新建自定义组合键") {
                    TextField("按键简称（如 ⌘⇧P）", text: $customLabel)
                    HStack(spacing: 12) {
                        Toggle(RemoteShortcutAction.isWindows(platform) ? "Ctrl" : "⌘", isOn: $useMeta).toggleStyle(.button)
                        Toggle(RemoteShortcutAction.isWindows(platform) ? "Win" : "⌃", isOn: $useCtrl).toggleStyle(.button)
                        Toggle(RemoteShortcutAction.isWindows(platform) ? "Alt" : "⌥", isOn: $useAlt).toggleStyle(.button)
                        Toggle("⇧", isOn: $useShift).toggleStyle(.button)
                    }
                    Picker("主键", selection: $customKey) {
                        ForEach(Self.customKeyOptions, id: \.code) { opt in
                            Text(opt.label).tag(opt.code)
                        }
                    }
                    Button("添加到悬浮栏") {
                        addCustomShortcut()
                    }
                    .disabled(customLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section {
                    Button("恢复默认快捷指令栏", role: .destructive) {
                        profile = .default
                        save()
                    }
                }
            }
            .navigationTitle("自定义快捷指令栏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } }
            }
        }
    }

    private func removePinned(_ id: String) {
        profile.pinnedIds.removeAll { $0 == id }
        save()
    }

    private func addCustomShortcut() {
        let badge = String(customLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8))
        guard !badge.isEmpty else { return }
        var codes: [String] = []
        if useCtrl { codes.append("ControlLeft") }
        if useAlt { codes.append("AltLeft") }
        if useShift { codes.append("ShiftLeft") }
        if useMeta { codes.append("MetaLeft") }
        codes.append(customKey)
        let action = RemoteShortcutAction(
            id: "custom.\(UUID().uuidString.prefix(8))",
            title: "自定义 \(badge)",
            macBadge: badge,
            winBadge: badge,
            icon: nil,
            macCodes: codes,
            winCodes: codes,
            isCustom: true
        )
        profile.customActions.append(action)
        profile.pinnedIds.append(action.id)
        customLabel = ""
        save()
    }

    private func save() {
        RemoteShortcutStore.save(profile, hostId: hostId)
    }
}
