import AVFoundation
import SwiftUI
import UIKit

/// 配对流程（全屏覆盖）：扫码 / 8位短码 / 粘贴链接 → 6 位确认码核对 → 已添加确认页。
/// 支持 Windows / macOS 桌面端与 Linux 7×24 无头服务器，支持一键识别剪贴板链接与中继测速。
struct PairingFlowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let initial: PairingLink?
    var initialMode: InputMode? = nil

    enum InputMode: String, CaseIterable { case scan = "扫码", code = "8 位配对码", link = "配对链接" }

    @State private var inputMode: InputMode = QRScannerView.isAvailable ? .scan : .link
    @State private var shortCode = ""
    @State private var relayOrigin = ShortPairingCode.savedPrivateRelay()
    @State private var showRelayField = false
    @State private var linkText = ""
    @State private var redeeming = false
    @State private var probingRelay = false
    @State private var relayProbeResult: ShortPairingCode.RelayProbeResult?
    @State private var probeTask: Task<Void, Never>?
    @State private var probeGen = 0
    @State private var redeemTask: Task<Void, Never>?
    @State private var attemptToken = UUID()
    @State private var inputError: String?
    @State private var persistError: String?
    @State private var cameraDenied = false

    @State private var activeLink: PairingLink?
    @State private var connection: HostConnection?
    @State private var pairedSuccess = false
    @State private var editedDeviceName = DeviceIdentity.deviceName

    var body: some View {
        NavigationStack {
            Group {
                if let persistError {
                    failureView(title: "未能保存设备", detail: persistError)
                } else if pairedSuccess, let conn = connection {
                    addedView(conn)
                } else if let conn = connection, let link = activeLink {
                    connectingOrConfirmingView(conn, link: link)
                } else {
                    inputView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.desk.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !pairedSuccess {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            cancelAndDismiss()
                        }
                    }
                }
            }
        }
        .onAppear {
            if let initialMode {
                inputMode = initialMode == .scan && !QRScannerView.isAvailable ? .link : initialMode
            }
            if let initial, connection == nil {
                beginPairing(initial)
            }
        }
        .onChange(of: inputMode) { _, _ in
            cancelInFlightRedeem()
            cancelInFlightProbe()
            inputError = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && !pairedSuccess {
                cancelInFlightRedeem()
                cancelInFlightProbe()
                // 仅在尚未进入连接/确认阶段时清理；若用户切去「设置」打开本地网络权限再切回，保留本次连接尝试
                if connection == nil {
                    activeLink = nil
                }
            }
        }
        .onDisappear {
            cancelInFlightRedeem()
            cancelInFlightProbe()
            if !pairedSuccess {
                connection?.suspend()
                connection = nil
            }
        }
    }

    // MARK: - Step 1: Scan / Short Code / Link

    private var inputView: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text("添加电脑或 Linux 服务器")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    Text("在桌面左侧「设备与 Agent」→「配对与管理设备」生成二维码。Linux 服务器支持配对链接或自建中继的 8 位短码。")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.ink2)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)

                Picker("配对方式", selection: $inputMode) {
                    ForEach(InputMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                switch inputMode {
                case .scan: scanCard
                case .code: shortCodeCard
                case .link: linkCard
                }

                if let inputError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                        Text(inputError).font(.system(size: 13.5)).foregroundStyle(Theme.dangerText)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.dangerTint, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(20)
        }
    }

    private var scanCard: some View {
        VStack(spacing: 12) {
            ZStack {
                if QRScannerView.isAvailable && !cameraDenied {
                    QRScannerView { code in handleScanned(code) } onDenied: { cameraDenied = true }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "camera.metering.unknown").font(.system(size: 32, weight: .light))
                        Text(cameraDenied ? "未获得相机权限，可切到「8 位配对码」或「配对链接」" : "当前模拟器无相机，请切到「8 位配对码」或「配对链接」")
                            .font(.system(size: 13.5))
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(Theme.ink2)
                    .padding(24)
                }
                if QRScannerView.isAvailable && !cameraDenied {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.9), lineWidth: 2)
                        .frame(width: 210, height: 210)
                }
            }
            .frame(height: 300)
            .frame(maxWidth: .infinity)
            .background(QRScannerView.isAvailable && !cameraDenied ? Color.black : Theme.subtle)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            Text("对准电脑或终端上的二维码，自动识别")
                .font(.system(size: 13))
                .foregroundStyle(Theme.ink3)
        }
    }

    private var knownRelays: [String] {
        var seen = Set<String>()
        var out: [String] = []
        let saved = ShortPairingCode.savedPrivateRelay()
        if !saved.isEmpty, seen.insert(saved).inserted {
            out.append(saved)
        }
        for host in model.hosts {
            for origin in host.effectiveRelays where seen.insert(origin).inserted {
                out.append(origin)
            }
        }
        for origin in model.shortCodeRelayOrigins where seen.insert(origin).inserted {
            out.append(origin)
        }
        return out
    }

    private var needsRelayInput: Bool {
        showRelayField || (knownRelays.isEmpty && !ShortPairingCode.normalize(shortCode).isEmpty)
    }

    private var shortCodeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("8 位配对码").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
                TextField("K7M9-P4X2", text: $shortCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(size: 24, weight: .semibold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 14)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onChange(of: shortCode) { _, val in
                        let fmt = ShortPairingCode.formatted(val)
                        if fmt != val { shortCode = fmt }
                    }
                    .accessibilityIdentifier("pairing.shortCode")
            }

            if needsRelayInput {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("中继地址").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.ink3)
                        Spacer()
                        Button {
                            Haptics.tap()
                            probeRelay()
                        } label: {
                            HStack(spacing: 4) {
                                if probingRelay {
                                    SquareSpinner(size: 11, tint: Theme.ink2)
                                } else {
                                    Image(systemName: "bolt.horizontal")
                                        .font(.system(size: 11))
                                }
                                Text(probingRelay ? "测速中…" : "测试连通性")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundStyle(Theme.ink)
                        }
                        .disabled(probingRelay || relayOrigin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    TextField("https://relay.example.com", text: $relayOrigin)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.system(size: 13.5, design: .monospaced))
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .onChange(of: relayOrigin) { _, newVal in
                            if relayProbeResult?.ok == true && relayProbeResult?.origin == newVal {
                                return
                            }
                            cancelInFlightProbe()
                            relayProbeResult = nil
                        }

                    if let probe = relayProbeResult {
                        HStack(spacing: 6) {
                            Image(systemName: probe.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(probe.ok ? Theme.ok : Theme.danger)
                            Text(probe.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(probe.ok ? Theme.successText : Theme.dangerText)
                        }
                    } else {
                        Text("请输入生成该 8 位配对码所用的中继地址；同局域网可直接扫码。")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                    }
                }
            }

            Button {
                redeemShortCode()
            } label: {
                if redeeming {
                    SquareSpinner(size: 18, tint: Theme.ink2).frame(maxWidth: .infinity)
                } else {
                    Text("继续").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(SolidPrimaryButtonStyle(height: 48, radius: 15))
            .disabled(!ShortPairingCode.isValid(shortCode) || (needsRelayInput && relayOrigin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || redeeming)
            .accessibilityIdentifier("pairing.redeem")
        }
        .surfaceCard(radius: 18, padding: 16)
    }

    private var linkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("配对链接").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink3)
            TextField("hsocial://pair#…", text: $linkText, axis: .vertical)
                .lineLimit(2...5)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 13, design: .monospaced))
                .padding(12)
                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("pairing.manual")

            HStack(spacing: 10) {
                Button {
                    if let s = UIPasteboard.general.string {
                        linkText = s
                        _ = handleScanned(s)
                    }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard").frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondaryRingButtonStyle(height: 44, radius: 13))

                Button {
                    _ = handleScanned(linkText)
                } label: {
                    Text("连接").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 44, radius: 13))
                .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("pairing.connect")
            }
        }
        .surfaceCard(radius: 18, padding: 16)
    }

    // MARK: - Step 2: Connecting / Confirm 6-Digit Code / Failure

    @ViewBuilder
    private func connectingOrConfirmingView(_ conn: HostConnection, link: PairingLink) -> some View {
        if case .closing(_, let msg) = conn.state {
            failureView(title: "未能完成配对", detail: msg)
        } else if case .unreachable(let msg) = conn.state {
            failureView(title: "无法连接目标设备", detail: msg, showLanTips: true)
        } else if case .hostOffline = conn.state {
            failureView(
                title: "目标设备当前离线",
                detail: "无法连接到 \(link.hostName)，请确认设备与手机在同一 Wi-Fi / Tailscale，且目标主机已开启设备互联。",
                showLanTips: true
            )
        } else {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 20) {
                        ZStack {
                            Circle().fill(Theme.subtle).frame(width: 60, height: 60)
                            HostGlyph(platform: conn.host.platform, size: 26)
                                .foregroundStyle(Theme.ink)
                        }
                        .padding(.top, 20)

                        VStack(spacing: 6) {
                            Text(confirmCode(conn) != nil ? "在目标主机上核对并允许" : "正在连接 \(link.hostName)…")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                            Text("只有当电脑弹窗或 Linux 终端中的 6 位数字与这里完全一致时，才放行配对。")
                                .font(.system(size: 14.5))
                                .foregroundStyle(Theme.ink2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                        }

                        PairCodeDigits(code: confirmCode(conn))

                        HStack(spacing: 8) {
                            SquareSpinner(size: 13, tint: Theme.ink2)
                            Text(confirmCode(conn) != nil ? "等待 \(link.hostName) 确认…" : "正在进行 Noise 端到端握手…")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.ink2)
                        }

                        if confirmCode(conn) == nil, let waiting = conn.waitingHint, !waiting.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "network.badge.shield.half.filled")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.ink)
                                Text("等待局域网就绪：\(waiting)")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.ink2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.controlTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        // 连接事实卡
                        VStack(spacing: 0) {
                            factRow("这台设备", DeviceIdentity.deviceName)
                            Divider().padding(.leading, 14)
                            factRow("连接方式", pairingRouteDescription(conn, link: link))
                            Divider().padding(.leading, 14)
                            factRow("端到端加密", "Noise IKpsk1 · ChaChaPoly")
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                    }
                    .padding(20)
                }

                Button("取消") { cancelAndDismiss() }
                    .buttonStyle(SecondaryRingButtonStyle(height: 48, radius: 15))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            }
            .onChange(of: conn.state) { _, newState in
                if newState.isConnected {
                    do {
                        try model.adoptPaired(conn)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        withAnimation(.snappy) { pairedSuccess = true }
                    } catch {
                        conn.suspend()
                        persistError = "本机保存设备记录失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    // MARK: - Step 3: Added Host Confirmation Screen

    private func addedView(_ conn: HostConnection) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 18) {
                    ZStack {
                        Circle().fill(Theme.subtle).frame(width: 64, height: 64)
                        HostGlyph(platform: conn.host.platform, size: 28).foregroundStyle(Theme.ink)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.ok)
                            .background(Circle().fill(Theme.desk).padding(1))
                            .offset(x: 4, y: 4)
                    }
                    .padding(.top, 28)

                    VStack(spacing: 6) {
                        Text("\(conn.host.name) 已添加")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(Theme.ink)
                        Text("\(conn.host.platformDisplayName) · \(conn.host.version.isEmpty ? "已就绪" : "v\(conn.host.version)") · 端到端加密")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }

                    // 蓝色说明横幅
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.ink)
                        Text("单向授权连接：同局域网 / Tailscale 优先 Noise 端到端加密直连，离开局域网自动切换至你的私有中继（如已配置）；手机端最高锁定「写入确认」权限。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink2)
                            .lineSpacing(2)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.controlTint, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("在目标主机上显示的本机名称")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                        TextField("iPhone", text: $editedDeviceName)
                            .font(.system(size: 15.5))
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(20)
            }

            Button {
                if editedDeviceName.trimmingCharacters(in: .whitespacesAndNewlines) != DeviceIdentity.deviceName {
                    model.renameThisDevice(editedDeviceName)
                }
                dismiss()
            } label: {
                Text("开始使用").frame(maxWidth: .infinity)
            }
            .buttonStyle(SolidPrimaryButtonStyle(height: 50, radius: 16))
            .padding(20)
            .accessibilityIdentifier("pairing.done")
        }
    }

    private func failureView(title: String, detail: String, showLanTips: Bool = false) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle().fill(Theme.dangerTint).frame(width: 60, height: 60)
                Image(systemName: "xmark.octagon").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.danger)
            }
            Text(title).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.ink)
            Text(detail)
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.ink2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            if showLanTips {
                VStack(alignment: .leading, spacing: 6) {
                    Text("快速排查建议").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.ink2)
                    Text("• 确认 iOS「设置 → 隐私与安全性 → 本地网络」已放行本 App")
                    Text("• Windows 公用 Wi-Fi 需在桌面端「设备互联 → 连通性诊断」放行 18642 端口")
                    Text("• 若开启 Clash / Mihomo TUN，请绕过局域网网段")
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surfaceCard(radius: 14, padding: 12)
                .padding(.horizontal, 20)
            }

            Spacer()
            VStack(spacing: 10) {
                if let link = activeLink, persistError == nil {
                    Button {
                        beginPairing(link)
                    } label: {
                        Text("重试连接").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SolidPrimaryButtonStyle(height: 48, radius: 15))
                }

                Button {
                    cancelInFlightRedeem()
                    connection?.suspend()
                    connection = nil
                    activeLink = nil
                    persistError = nil
                } label: {
                    Text("重新扫码或输入").frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryTintButtonStyle(height: 48, radius: 15))

                Button("关闭") { cancelAndDismiss() }
                    .buttonStyle(SecondaryRingButtonStyle(height: 46, radius: 15))
                    .frame(maxWidth: .infinity)
            }
            .padding(20)
        }
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.system(size: 14)).foregroundStyle(Theme.ink3)
            Spacer()
            Text(value).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private func pairingRouteDescription(_ conn: HostConnection, link: PairingLink) -> String {
        switch conn.activeTransport {
        case .lan(let label): return "局域网直连（\(label)）"
        case .relay(let origin):
            if let official = model.officialRelayInfo(forOrigin: origin) {
                return "官方免费中继 · \(official.name)（仅转发密文）"
            }
            if ShortPairingCode.isOfficialRelay(origin) {
                return "官方免费中继（仅转发密文）"
            }
            return "私有中继（仅转发密文）"
        case nil:
            if let hint = conn.dialingHint, !hint.isEmpty {
                if let official = model.officialRelayInfo(forOrigin: hint) {
                    return "正在尝试官方免费中继 · \(official.name)"
                }
                if ShortPairingCode.isOfficialRelay(hint) {
                    return "正在尝试官方免费中继"
                }
                return "正在尝试 \(hint)"
            }
            if let addr = link.addresses.first { return "局域网直连（\(addr)）" }
            if link.relays.contains(where: { model.officialRelayInfo(forOrigin: $0) != nil || ShortPairingCode.isOfficialRelay($0) }) {
                return "官方免费中继（仅转发密文）"
            }
            return "私有中继（仅转发密文）"
        }
    }

    private func confirmCode(_ conn: HostConnection) -> String? {
        if case .confirming(let code, _) = conn.state { return code }
        return nil
    }

    private func cancelInFlightProbe() {
        probeGen += 1
        probeTask?.cancel()
        probeTask = nil
        probingRelay = false
    }

    private func probeRelay() {
        cancelInFlightProbe()
        guard let origin = ShortPairingCode.normalizedRelayOrigin(relayOrigin) else {
            relayProbeResult = ShortPairingCode.RelayProbeResult(
                ok: false,
                origin: "",
                latencyMs: nil,
                detail: "地址格式无效，请仅输入公开域名（如 https://relay.example.com），不要携带 # 密钥或路径"
            )
            return
        }
        let gen = probeGen
        probingRelay = true
        relayProbeResult = nil
        probeTask = Task {
            let res = await ShortPairingCode.probeRelay(origin)
            guard !Task.isCancelled, probeGen == gen else { return }
            probingRelay = false
            probeTask = nil
            relayProbeResult = res
            if res.ok, model.officialRelayInfo(forOrigin: res.origin) == nil,
               !ShortPairingCode.isOfficialRelay(res.origin),
               let saved = ShortPairingCode.saveDefaultRelay(res.origin) {
                relayOrigin = saved
            }
        }
    }

    @discardableResult
    private func handleScanned(_ text: String) -> Bool {
        guard connection == nil else { return false }
        cancelInFlightRedeem()
        cancelInFlightProbe()
        do {
            let link = try PairingLink.parse(text)
            beginPairing(link)
            return true
        } catch {
            inputError = error.localizedDescription
            return false
        }
    }

    private func cancelInFlightRedeem() {
        attemptToken = UUID()
        redeemTask?.cancel()
        redeemTask = nil
        redeeming = false
    }

    private func redeemShortCode() {
        cancelInFlightRedeem()
        cancelInFlightProbe()
        inputError = nil

        let candidates: [String]
        if needsRelayInput {
            guard let origin = ShortPairingCode.normalizedRelayOrigin(relayOrigin) else {
                inputError = "中继地址格式无效，请仅输入公开域名（如 https://relay.example.com），不要携带 # 密钥或路径"
                return
            }
            if !ShortPairingCode.isOfficialRelay(origin) {
                _ = ShortPairingCode.saveDefaultRelay(origin)
                relayOrigin = origin
            }
            candidates = [origin]
        } else {
            candidates = knownRelays
            if candidates.isEmpty {
                showRelayField = true
                return
            }
        }

        redeeming = true
        let token = attemptToken
        let code = shortCode
        redeemTask = Task {
            defer {
                if attemptToken == token {
                    redeeming = false
                    redeemTask = nil
                }
            }
            var lastError: Error?
            for origin in candidates {
                do {
                    let link = try await ShortPairingCode.redeem(code, relayOrigin: origin)
                    guard !Task.isCancelled, attemptToken == token, connection == nil else { return }
                    if model.officialRelayInfo(forOrigin: origin) == nil, !ShortPairingCode.isOfficialRelay(origin) {
                        _ = ShortPairingCode.saveDefaultRelay(origin)
                        relayOrigin = origin
                    }
                    beginPairing(link)
                    return
                } catch is CancellationError {
                    return
                } catch {
                    lastError = error
                    if case ShortPairingCode.RedeemError.rateLimited = error { break }
                }
            }
            guard !Task.isCancelled, attemptToken == token else { return }
            if !needsRelayInput {
                showRelayField = true
            }
            inputError = lastError?.localizedDescription ?? "无法兑换配对码，请检查中继地址"
        }
    }

    private func beginPairing(_ link: PairingLink) {
        inputError = nil
        persistError = nil
        activeLink = link
        let conn = model.makePairingConnection(link)
        connection = conn
        conn.start()
    }

    private func cancelAndDismiss() {
        cancelInFlightRedeem()
        cancelInFlightProbe()
        if !pairedSuccess {
            connection?.suspend()
            connection = nil
        }
        dismiss()
    }
}

/// AVFoundation 二维码扫描视图。
struct QRScannerView: UIViewControllerRepresentable {
    static var isAvailable: Bool { AVCaptureDevice.default(for: .video) != nil }

    /// 返回 true 表示二维码解析有效并锁定扫描；返回 false 表示无效码，短暂冷却后允许继续扫描（P2-07）。
    let onCode: (String) -> Bool
    let onDenied: () -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let vc = ScannerController()
        vc.onCode = onCode
        vc.onDenied = onDenied
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerController, context: Context) {
        uiViewController.onCode = onCode
        uiViewController.onDenied = onDenied
    }

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: ((String) -> Bool)?
        var onDenied: (() -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var delivered = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: configure()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async { granted ? self.configure() : self.onDenied?() }
                }
            default: onDenied?()
            }
        }

        private func configure() {
            let device = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video)
            guard let device,
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning { DispatchQueue.global().async { self.session.stopRunning() } }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !delivered,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue, value.contains("#") else { return }
            delivered = true
            let accepted = onCode?(value) ?? false
            if accepted {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.delivered = false
                }
            }
        }
    }
}
