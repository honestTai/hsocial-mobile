import Foundation

/// 4K 远程桌面悬浮快捷指令项，内置 macOS / Windows 跨平台键码映射。
/// 注意：Windows 被控端 (`remote-desktop-win/src/input.rs`) 刻意将 `MetaLeft` 映射为 Ctrl、
/// `ControlLeft` 映射为 Win 键、`AltLeft` 映射为 Alt，因此跨系统组合键必须按平台区分。
struct RemoteShortcutAction: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var macBadge: String
    var winBadge: String
    var icon: String?
    var macCodes: [String]
    var winCodes: [String]
    var isCustom: Bool = false

    func badge(for platform: String) -> String {
        Self.isWindows(platform) ? winBadge : macBadge
    }

    func keyCodes(for platform: String) -> [String] {
        Self.isWindows(platform) ? winCodes : macCodes
    }

    static func isWindows(_ platform: String) -> Bool {
        let lower = platform.lowercased()
        return lower == "win32" || lower == "windows"
    }
}

/// 内置高频终端/IDE 快捷指令目录与按主机持久化的布局管理。
enum RemoteShortcutCatalog {
    static let defaultPinnedIds: [String] = [
        "interrupt",
        "escape",
        "tab",
        "commandK",
        "switchApp",
        "enter",
        "backspace",
    ]

    static let builtins: [RemoteShortcutAction] = [
        RemoteShortcutAction(
            id: "interrupt",
            title: "中断终端 (Ctrl+C)",
            macBadge: "^C",
            winBadge: "^C",
            icon: nil,
            macCodes: ["ControlLeft", "KeyC"],
            winCodes: ["MetaLeft", "KeyC"]
        ),
        RemoteShortcutAction(
            id: "escape",
            title: "Esc 退出 / 取消",
            macBadge: "Esc",
            winBadge: "Esc",
            icon: nil,
            macCodes: ["Escape"],
            winCodes: ["Escape"]
        ),
        RemoteShortcutAction(
            id: "tab",
            title: "Tab 补全 / 缩进",
            macBadge: "Tab",
            winBadge: "Tab",
            icon: nil,
            macCodes: ["Tab"],
            winCodes: ["Tab"]
        ),
        RemoteShortcutAction(
            id: "shiftTab",
            title: "Shift+Tab 反向切换",
            macBadge: "⇧Tab",
            winBadge: "⇧Tab",
            icon: nil,
            macCodes: ["ShiftLeft", "Tab"],
            winCodes: ["ShiftLeft", "Tab"]
        ),
        RemoteShortcutAction(
            id: "commandK",
            title: "命令面板 / AI 改写 (⌘K / ^K)",
            macBadge: "⌘K",
            winBadge: "^K",
            icon: nil,
            macCodes: ["MetaLeft", "KeyK"],
            winCodes: ["MetaLeft", "KeyK"]
        ),
        RemoteShortcutAction(
            id: "switchApp",
            title: "切换应用 (⌘Tab / Alt+Tab)",
            macBadge: "⇄",
            winBadge: "⇄",
            icon: "rectangle.on.rectangle",
            macCodes: ["MetaLeft", "Tab"],
            winCodes: ["AltLeft", "Tab"]
        ),
        RemoteShortcutAction(
            id: "switchWindow",
            title: "切窗 (macOS ⌘` / Win Alt+Esc)",
            macBadge: "⌘`",
            winBadge: "Alt⎋",
            icon: nil,
            macCodes: ["MetaLeft", "Backquote"],
            winCodes: ["AltLeft", "Escape"]
        ),
        RemoteShortcutAction(
            id: "quickOpen",
            title: "快速跳转文件 (⌘P / ^P)",
            macBadge: "⌘P",
            winBadge: "^P",
            icon: nil,
            macCodes: ["MetaLeft", "KeyP"],
            winCodes: ["MetaLeft", "KeyP"]
        ),
        RemoteShortcutAction(
            id: "save",
            title: "保存 (⌘S / ^S)",
            macBadge: "⌘S",
            winBadge: "^S",
            icon: nil,
            macCodes: ["MetaLeft", "KeyS"],
            winCodes: ["MetaLeft", "KeyS"]
        ),
        RemoteShortcutAction(
            id: "undo",
            title: "撤销 (⌘Z / ^Z)",
            macBadge: "⌘Z",
            winBadge: "^Z",
            icon: nil,
            macCodes: ["MetaLeft", "KeyZ"],
            winCodes: ["MetaLeft", "KeyZ"]
        ),
        RemoteShortcutAction(
            id: "clearTerminal",
            title: "清屏 (Ctrl+L)",
            macBadge: "^L",
            winBadge: "^L",
            icon: nil,
            macCodes: ["ControlLeft", "KeyL"],
            winCodes: ["MetaLeft", "KeyL"]
        ),
        RemoteShortcutAction(
            id: "enter",
            title: "回车确认",
            macBadge: "↵",
            winBadge: "↵",
            icon: "return",
            macCodes: ["Enter"],
            winCodes: ["Enter"]
        ),
        RemoteShortcutAction(
            id: "backspace",
            title: "退格删除",
            macBadge: "⌫",
            winBadge: "⌫",
            icon: "delete.left",
            macCodes: ["Backspace"],
            winCodes: ["Backspace"]
        ),
    ]

    static func byId(_ id: String, custom: [RemoteShortcutAction] = []) -> RemoteShortcutAction? {
        if let found = builtins.first(where: { $0.id == id }) { return found }
        return custom.first(where: { $0.id == id })
    }
}

/// 按主机独立保存的悬浮快捷栏配置（置顶顺序 + 自定义组合键 + 折叠状态）。
struct RemoteShortcutProfile: Codable, Equatable {
    var pinnedIds: [String]
    var customActions: [RemoteShortcutAction]
    var collapsed: Bool

    static let `default` = RemoteShortcutProfile(
        pinnedIds: RemoteShortcutCatalog.defaultPinnedIds,
        customActions: [],
        collapsed: false
    )

    var allActions: [RemoteShortcutAction] {
        RemoteShortcutCatalog.builtins + customActions
    }

    var resolvedPinned: [RemoteShortcutAction] {
        var seen = Set<String>()
        var out: [RemoteShortcutAction] = []
        for id in pinnedIds where seen.insert(id).inserted {
            if let action = RemoteShortcutCatalog.byId(id, custom: customActions) {
                out.append(action)
            }
        }
        return out
    }
}

enum RemoteShortcutStore {
    private static func storageKey(hostId: String) -> String {
        let safe = hostId.isEmpty ? "default" : hostId
        return "remote.shortcut.profile.v1.\(safe)"
    }

    static func load(hostId: String, defaults: UserDefaults = .standard) -> RemoteShortcutProfile {
        guard let data = defaults.data(forKey: storageKey(hostId: hostId)),
              let profile = try? JSONDecoder().decode(RemoteShortcutProfile.self, from: data),
              !profile.pinnedIds.isEmpty else {
            return .default
        }
        return profile
    }

    static func save(_ profile: RemoteShortcutProfile, hostId: String, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        defaults.set(data, forKey: storageKey(hostId: hostId))
    }
}

/// 按目标主机平台展示修饰键真实含义（Windows 原生端把 MetaLeft 映射为 Ctrl、ControlLeft 映射为 Win）。
enum RemoteModifierPresentation {
    static func label(code: String, platform: String) -> String {
        let win = RemoteShortcutAction.isWindows(platform)
        switch code {
        case "MetaLeft": return win ? "Ctrl" : "⌘"
        case "AltLeft": return win ? "Alt" : "⌥"
        case "ControlLeft": return win ? "Win" : "⌃"
        case "ShiftLeft": return "⇧"
        default: return code
        }
    }

    static func spoken(code: String, platform: String) -> String {
        let win = RemoteShortcutAction.isWindows(platform)
        switch code {
        case "MetaLeft": return win ? "Control" : "Command"
        case "AltLeft": return win ? "Alt" : "Option"
        case "ControlLeft": return win ? "Windows 键" : "Control"
        case "ShiftLeft": return "Shift"
        default: return code
        }
    }
}

/// 语音转文字安全切片器：
/// 1. 同时遵守 Unicode scalar 上限（对齐 Windows Rust `chars().take(4000)`）与 UTF-8 字节上限，
///    且尽量在完整 Swift `Character` 字素簇边界切片，避免截断组合 Emoji / 音标；
/// 2. 默认去掉换行，防止终端场景语音结果误触发回车执行命令。
enum RemoteTextChunker {
    static func prepareForRemoteInput(
        _ raw: String,
        maxChunkLength: Int,
        stripNewlines: Bool = true
    ) -> [String] {
        prepareForRemoteInput(raw, maxScalars: maxChunkLength, maxUTF8Bytes: max(128, maxChunkLength * 4), stripNewlines: stripNewlines)
    }

    static func prepareForRemoteInput(
        _ raw: String,
        maxScalars: Int = 3600,
        maxUTF8Bytes: Int = 10_800,
        stripNewlines: Bool = true
    ) -> [String] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripNewlines {
            text = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        guard !text.isEmpty else { return [] }
        let scalarLimit = max(32, maxScalars)
        let byteLimit = max(128, maxUTF8Bytes)
        if text.unicodeScalars.count <= scalarLimit && text.utf8.count <= byteLimit {
            return [text]
        }

        var chunks: [String] = []
        var current = ""
        var currentScalars = 0
        var currentBytes = 0

        func flush() {
            if !current.isEmpty {
                chunks.append(current)
                current = ""
                currentScalars = 0
                currentBytes = 0
            }
        }

        for ch in text {
            let chStr = String(ch)
            let sCount = chStr.unicodeScalars.count
            let bCount = chStr.utf8.count
            if sCount > scalarLimit || bCount > byteLimit {
                flush()
                // 极端超长单字素簇兜底按 scalar 切片
                var sub = ""
                var subScalars = 0
                var subBytes = 0
                for scalar in chStr.unicodeScalars {
                    let sb = scalar.utf8.count
                    if subScalars + 1 > scalarLimit || subBytes + sb > byteLimit {
                        if !sub.isEmpty { chunks.append(sub) }
                        sub = String(scalar)
                        subScalars = 1
                        subBytes = sb
                    } else {
                        sub.unicodeScalars.append(scalar)
                        subScalars += 1
                        subBytes += sb
                    }
                }
                if !sub.isEmpty { chunks.append(sub) }
                continue
            }
            if currentScalars + sCount > scalarLimit || currentBytes + bCount > byteLimit {
                flush()
            }
            current.append(ch)
            currentScalars += sCount
            currentBytes += bCount
        }
        flush()
        return chunks
    }
}
