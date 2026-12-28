import Foundation
import Observation
import SwiftUI
import UIKit

enum IssueFeedbackCategory: String, CaseIterable, Identifiable {
    case bug
    case connection
    case feature

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bug: return "Bug 反馈"
        case .connection: return "连接与配对"
        case .feature: return "功能建议"
        }
    }

    var githubLabel: String {
        switch self {
        case .bug, .connection: return "bug"
        case .feature: return "enhancement"
        }
    }

    var titlePrefix: String {
        switch self {
        case .bug: return "[iOS Bug]"
        case .connection: return "[iOS 连接]"
        case .feature: return "[iOS 建议]"
        }
    }
}

/// 对外公开链接（仅开源仓库、技术支持、隐私政策与 App Store 官方页，不含任何站外付费或测试渠道）。
enum AppExternalLinks {
    static let githubRepoURL = URL(string: "https://github.com/honestTai/hsocial")!
    static let githubQuickStartURL = URL(string: "https://github.com/honestTai/hsocial#readme")!
    static let githubIssuesURL = URL(string: "https://github.com/honestTai/hsocial/issues")!
    static let githubNewIssueURL = URL(string: "https://github.com/honestTai/hsocial/issues/new")!
    static let supportURL = URL(string: "https://hsocial.app/support")!
    static let privacyURL = URL(string: "https://hsocial.app/privacy")!
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id6849531583")!

    /// 生成脱敏环境诊断信息（严禁包含设备指纹、Noise 密钥、主机名、IP、中继 URL、Token 或聊天正文）。
    static func diagnosticSummary(
        appVersion: String,
        osVersion: String,
        deviceModel: String,
        onlineHosts: Int,
        totalHosts: Int,
        transportSummary: String
    ) -> String {
        let cleanVer = String(appVersion.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        let cleanOS = String(osVersion.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        let cleanModel = String(deviceModel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let cleanTransport = String(transportSummary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        return [
            "- 客户端：iOS",
            "- App 版本：\(cleanVer.isEmpty ? "unknown" : cleanVer)",
            "- 系统版本：\(cleanOS.isEmpty ? "iOS" : cleanOS)",
            "- 机型：\(cleanModel.isEmpty ? "iPhone" : cleanModel)",
            "- 设备连接：\(onlineHosts)/\(totalHosts) 台在线（\(cleanTransport.isEmpty ? "未连接" : cleanTransport)）",
        ].joined(separator: "\n")
    }

    /// 生成指向主仓库 `honestTai/hsocial/issues/new` 的预填链接（自动附带 `ios` 标签与脱敏环境信息）。
    static func issueReportURL(
        category: IssueFeedbackCategory,
        title: String,
        description: String,
        diagnostics: String
    ) -> URL {
        let trimmedTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let fullTitle = trimmedTitle.isEmpty ? "\(category.titlePrefix) " : "\(category.titlePrefix) \(trimmedTitle)"
        let trimmedDesc = String(description.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        let bodyDesc = trimmedDesc.isEmpty ? "（请在此描述遇到的问题或建议）" : trimmedDesc
        var sections = ["### 问题描述\n\(bodyDesc)"]
        if category != .feature {
            sections.append("### 复现步骤\n1. \n2. ")
        }
        let cleanDiag = String(diagnostics.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        sections.append("### 环境信息（已脱敏，不含密钥与主机地址）\n\(cleanDiag)")

        var comps = URLComponents(url: githubNewIssueURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "labels", value: "\(category.githubLabel),ios"),
            URLQueryItem(name: "title", value: fullTitle),
            URLQueryItem(name: "body", value: sections.joined(separator: "\n\n")),
        ]
        return comps?.url ?? githubNewIssueURL
    }
}

/// 远端 iOS 版本清单（托管在官方站点 https://hsocial.app/ios/latest.json）。
struct AppUpdateInfo: Codable, Equatable, Sendable {
    let version: String
    let build: Int
    var minBuild: Int? = nil
    var forceUpdate: Bool? = nil
    var notes: String? = nil
    var downloadUrl: String? = nil
    var testflightUrl: String? = nil
    var channel: String? = nil // testflight | appstore
    var publishedAt: String? = nil

    static let defaultFeedURL = URL(string: "https://hsocial.app/ios/latest.json")!
    static let defaultAppStoreURL = AppExternalLinks.appStoreURL
    static let defaultTestFlightWebURL = URL(string: "https://testflight.apple.com/join/FnP6fz5z")!
    static let defaultTestFlightAppURL = URL(string: "itms-beta://beta.itunes.apple.com/v1/app/6849531583")!

    private static let allowedHTTPSHosts: Set<String> = [
        "testflight.apple.com",
        "apps.apple.com",
        "itunes.apple.com",
        "hsocial.app",
        "dl.hsocial.app",
        "github.com",
    ]

    private static let appStoreHTTPSHosts: Set<String> = [
        "apps.apple.com",
        "itunes.apple.com",
    ]

    var versionKey: String { "\(version)#\(build)" }
    var displayVersion: String { "v\(version) (\(build))" }
    var isAppStore: Bool { channel?.lowercased() == "appstore" }
    var actionTitle: String { isAppStore ? "前往 App Store 更新" : "前往 TestFlight 更新" }

    var summaryLine: String {
        let lines = (notes ?? "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return "包含问题修复与体验优化，建议尽快更新" }
        let cleaned = first.replacingOccurrences(of: #"^[-*•#\s]+"#, with: "", options: .regularExpression)
        return cleaned.isEmpty ? "包含问题修复与体验优化，建议尽快更新" : cleaned
    }

    var resolvedDownloadURL: URL {
        if isAppStore {
            return Self.trustedAppStoreURL(downloadUrl) ?? Self.defaultAppStoreURL
        }
        return Self.trustedURL(downloadUrl) ?? Self.defaultTestFlightWebURL
    }

    var resolvedTestFlightAppURL: URL? {
        guard !isAppStore else { return nil }
        return Self.trustedURL(testflightUrl) ?? Self.defaultTestFlightAppURL
    }

    func isNewerThan(version currentVersion: String, build currentBuild: Int) -> Bool {
        let cmp = AppVersionComparator.compare(version, currentVersion)
        if cmp != 0 { return cmp > 0 }
        return build > currentBuild
    }

    func isMandatory(forBuild currentBuild: Int) -> Bool {
        if forceUpdate == true { return true }
        if let minBuild, currentBuild < minBuild { return true }
        return false
    }

    static func trustedAppStoreURL(_ raw: String?) -> URL? {
        guard let url = trustedURL(raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              appStoreHTTPSHosts.contains(host) else {
            return nil
        }
        return url
    }

    static func trustedURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              comps.user == nil, comps.password == nil,
              let host = comps.host?.lowercased(), !host.isEmpty,
              let url = comps.url else {
            return nil
        }
        if scheme == "https" {
            return allowedHTTPSHosts.contains(host) ? url : nil
        }
        if scheme == "itms-beta" {
            return host == "beta.itunes.apple.com" ? url : nil
        }
        return nil
    }
}

/// 语义化版本比较（支持 `0.2.0`、`v0.10.1`，自动忽略 `-beta` / `+meta` 后缀）。
enum AppVersionComparator {
    static func parts(_ raw: String) -> [Int] {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let cut = s.firstIndex(where: { $0 == "-" || $0 == "+" }) {
            s = String(s[..<cut])
        }
        return s.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func compare(_ lhs: String, _ rhs: String) -> Int {
        let a = parts(lhs)
        let b = parts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}

/// 应用内版本更新检查器：后台静默检查 + 手动检查 + TestFlight / App Store 一键跳转。
@MainActor
@Observable
final class AppUpdateChecker {
    static let shared = AppUpdateChecker()

    enum ManualCheckOutcome: Equatable {
        case updateAvailable(AppUpdateInfo)
        case upToDate
        case failed(String)
    }

    private static let skippedDefaultsKey = "app.update.skipped"
    private static let throttleInterval: TimeInterval = 30 * 60

    private(set) var available: AppUpdateInfo?
    private(set) var isChecking = false
    private(set) var lastCheckedAt: Date?
    private(set) var lastError: String?

    var skippedKey: String = UserDefaults.standard.string(forKey: AppUpdateChecker.skippedDefaultsKey) ?? "" {
        didSet { UserDefaults.standard.set(skippedKey, forKey: Self.skippedDefaultsKey) }
    }

    @ObservationIgnored private let feedURL: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored let allowTestFlightChannel: Bool

    nonisolated static var defaultAllowTestFlightChannel: Bool {
        #if HSOCIAL_TESTFLIGHT
        return true
        #else
        return false
        #endif
    }

    init(
        feedURL: URL = AppUpdateInfo.defaultFeedURL,
        session: URLSession? = nil,
        allowTestFlightChannel: Bool = AppUpdateChecker.defaultAllowTestFlightChannel
    ) {
        self.feedURL = feedURL
        self.allowTestFlightChannel = allowTestFlightChannel
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 8
            cfg.timeoutIntervalForResource = 10
            cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            cfg.urlCache = nil
            self.session = URLSession(configuration: cfg)
        }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    var currentDisplayVersion: String {
        currentBuild > 0 ? "\(currentVersion) (\(currentBuild))" : currentVersion
    }

    var isMandatory: Bool {
        guard allowTestFlightChannel else { return false }
        return available?.isMandatory(forBuild: currentBuild) == true
    }

    var shouldShowBanner: Bool {
        guard let available else { return false }
        return isMandatory || skippedKey != available.versionKey
    }

    @discardableResult
    func check(force: Bool = false) async -> ManualCheckOutcome {
        if isChecking {
            if let available { return .updateAvailable(available) }
            return .upToDate
        }
        if !force, let lastCheckedAt, Date().timeIntervalSince(lastCheckedAt) < Self.throttleInterval {
            if let available { return .updateAvailable(available) }
            return .upToDate
        }

        isChecking = true
        defer { isChecking = false }

        var req = URLRequest(url: feedURL, timeoutInterval: 8)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        req.setValue("hsocial-ios/\(currentVersion) (\(currentBuild))", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                let msg = "检查更新失败：服务器响应异常"
                lastError = msg
                return .failed(msg)
            }
            if http.statusCode == 404 {
                lastCheckedAt = Date()
                lastError = nil
                available = nil
                return .upToDate
            }
            guard (200..<300).contains(http.statusCode) else {
                let msg = "检查更新失败（HTTP \(http.statusCode)）"
                lastError = msg
                return .failed(msg)
            }
            let info = try JSONDecoder().decode(AppUpdateInfo.self, from: data)
            lastCheckedAt = Date()
            lastError = nil
            // App Store 正式通道严格忽略 TestFlight 清单，避免在商店版或审核环境弹出测试渠道提示。
            guard allowTestFlightChannel || info.isAppStore else {
                available = nil
                return .upToDate
            }
            if info.isNewerThan(version: currentVersion, build: currentBuild) {
                available = info
                return .updateAvailable(info)
            } else {
                available = nil
                return .upToDate
            }
        } catch is CancellationError {
            return available.map(ManualCheckOutcome.updateAvailable) ?? .upToDate
        } catch {
            let msg = "无法连接更新服务器，请检查网络"
            if force { lastError = msg }
            return .failed(msg)
        }
    }

    func skipCurrentUpdate() {
        guard let available, !isMandatory else { return }
        skippedKey = available.versionKey
    }

    /// App Store 正式版只跳转 App Store 官方页面；TestFlight 通道优先拉起 TestFlight App。
    func openDownload(info: AppUpdateInfo? = nil) {
        let target = info ?? available
        if !allowTestFlightChannel {
            let storeURL = target.flatMap { $0.isAppStore ? $0.resolvedDownloadURL : nil } ?? AppUpdateInfo.defaultAppStoreURL
            UIApplication.shared.open(storeURL)
            return
        }
        let fallback = target?.resolvedDownloadURL ?? AppUpdateInfo.defaultTestFlightWebURL
        if let appURL = target?.resolvedTestFlightAppURL ?? (target == nil ? AppUpdateInfo.defaultTestFlightAppURL : nil) {
            UIApplication.shared.open(appURL, options: [:]) { opened in
                if !opened {
                    Task { @MainActor in
                        UIApplication.shared.open(fallback)
                    }
                }
            }
        } else {
            UIApplication.shared.open(fallback)
        }
    }
}

// MARK: - Update Prompt Banner & Detail Sheet

struct AppUpdateBanner: View {
    let info: AppUpdateInfo
    let mandatory: Bool
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 11) {
            Button {
                Haptics.tap()
                onOpen()
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.primaryFill)
                            .frame(width: 34, height: 34)
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.primaryLabel)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("发现新版本 \(info.displayVersion)")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if mandatory {
                                Text("重要更新")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Theme.attentionText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Theme.attentionTint, in: Capsule())
                            }
                        }
                        Text(info.summaryLine)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("更新")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.primaryLabel)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Theme.primaryFill, in: Capsule())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !mandatory {
                Button {
                    Haptics.select()
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.ink3)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("忽略本次更新提示")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
        .accessibilityIdentifier("home.updateBanner")
    }
}

struct AppUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let updater: AppUpdateChecker
    let info: AppUpdateInfo
    var onCopyLink: (() -> Void)? = nil

    private var mandatory: Bool { info.isMandatory(forBuild: updater.currentBuild) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Theme.primaryFill)
                                .frame(width: 52, height: 52)
                            Image(systemName: "arrow.down.app.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(Theme.primaryLabel)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("hsocial \(info.displayVersion)")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("当前版本 \(updater.currentDisplayVersion)")
                                .font(.system(size: 13).monospacedDigit())
                                .foregroundStyle(Theme.ink3)
                        }
                        Spacer(minLength: 0)
                    }
                    .surfaceCard(radius: 18, padding: 14)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("更新内容")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.ink3)
                            .padding(.leading, 4)
                        Text((info.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "包含问题修复与体验优化，推荐更新到最新版本。"
                             : info.notes!.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .surfaceCard(radius: 16, padding: 14)
                    }

                    VStack(spacing: 10) {
                        Button {
                            Haptics.tap()
                            updater.openDownload(info: info)
                        } label: {
                            Label(info.actionTitle, systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SolidPrimaryButtonStyle(height: 48, radius: 14))
                        .accessibilityIdentifier("update.download")

                        HStack(spacing: 10) {
                            Button {
                                Haptics.tap()
                                UIPasteboard.general.string = info.resolvedDownloadURL.absoluteString
                                onCopyLink?()
                            } label: {
                                Label("复制下载链接", systemImage: "doc.on.doc")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(QuietButtonStyle(height: 40, radius: 12))

                            if !mandatory {
                                Button {
                                    Haptics.select()
                                    updater.skipCurrentUpdate()
                                    dismiss()
                                } label: {
                                    Text("暂不更新")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(QuietButtonStyle(height: 40, radius: 12))
                            }
                        }
                    }

                    if !info.isAppStore {
                        Text("点击后会优先跳转 TestFlight 中的 hsocial 页面；若尚未安装 TestFlight，将打开公开邀请页。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(16)
            }
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle(mandatory ? "需要更新" : "发现新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !mandatory {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(mandatory)
        .presentationDetents([.medium, .large])
    }
}
