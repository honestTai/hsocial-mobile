import SwiftUI

/// 通用原生移动端文件与报告预览器（插拔式渲染 + 后台单次解码 + 观测隔离）：
/// - 正文视图通过 `PreparedFilePreview` 与 `Equatable` 彻底脱离 `AppModel.controlTargets` 高频观测链；
/// - 全部 Base64 / ImageIO 下采样 / PDFDocument / CSV / HTML 包装均由 `PreviewContentPreparer` 在后台线程一次完成；
/// - 各格式渲染器通过 `PreviewRendererRegistry` 插件化分发，新增格式无需改动本视图。
struct FilePreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let hostId: String
    let viaHostId: String?
    let target: String
    let displayName: String

    private enum LoadState {
        case loading
        case ready(PreparedFilePreview)
        case failed(String)
    }

    @State private var state: LoadState = .loading
    @State private var showRawSource = false
    @State private var selectedSheetIndex = 0
    @State private var shareFileURL: URL?
    @State private var showShareSheet = false
    @State private var downloading = false
    @State private var shareError: String?
    @State private var loadGeneration = 0
    @State private var activeTempURLs: [URL] = []

    private var readyPreview: PreparedFilePreview? {
        if case .ready(let preview) = state { return preview }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            FilePreviewTopBar(
                hostId: hostId,
                viaHostId: viaHostId,
                displayName: readyPreview?.file.name ?? displayName,
                fileMeta: readyPreview?.file,
                canToggleRawSource: readyPreview?.canToggleRawSource == true,
                showRawSource: $showRawSource,
                downloading: downloading,
                shareDisabled: readyPreview == nil || downloading,
                onDismiss: { dismiss() },
                onShare: { prepareShareAndOpen() }
            )

            Group {
                switch state {
                case .loading:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在从「\(model.hostDisplayName(hostId: hostId, viaHostId: viaHostId))」安全读取文件…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .failed(let message):
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(Theme.warning)
                        Text(message)
                            .font(.system(size: 14.5))
                            .foregroundStyle(Theme.ink2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("重试") {
                            Task { await loadFile(forceRefresh: true) }
                        }
                        .buttonStyle(QuietButtonStyle(height: 36, radius: 11))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .ready(let preview):
                    FilePreviewBodyCanvas(
                        preview: preview,
                        showRawSource: showRawSource,
                        selectedSheetIndex: $selectedSheetIndex,
                        onShare: { prepareShareAndOpen() }
                    )
                    .equatable()
                }
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .enableSwipeBack()
        .task(id: "\(hostId)-\(viaHostId ?? "")-\(target)") {
            await loadFile(forceRefresh: false)
        }
        .onDisappear {
            loadGeneration &+= 1
            cleanupAllTempFiles()
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = shareFileURL {
                ActivityShareSheet(items: [url])
            }
        }
        .alert("无法保存原文件", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("关闭", role: .cancel) {}
        } message: { Text(shareError ?? "") }
    }

    // MARK: - Loading & Lifecycle Safety

    private func loadFile(forceRefresh: Bool) async {
        loadGeneration &+= 1
        let gen = loadGeneration
        state = .loading
        selectedSheetIndex = 0
        showRawSource = false

        do {
            let loaded = try await model.readRemoteFile(
                hostId: hostId,
                viaHostId: viaHostId,
                target: target,
                forceRefresh: forceRefresh
            )
            try Task.checkCancellation()
            guard gen == loadGeneration else { return }

            let prepared = try await PreviewContentPreparer.prepare(
                hostId: hostId,
                target: target,
                payload: loaded
            )

            guard !Task.isCancelled, gen == loadGeneration else {
                if let url = prepared.tempFileURL {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
                return
            }

            // 仅在新版本完整就绪后再替换状态并清理旧临时文件，避免预览闪白
            let previousTempURLs = activeTempURLs
            if let nextURL = prepared.tempFileURL {
                activeTempURLs = [nextURL]
                shareFileURL = nextURL
            } else {
                activeTempURLs = []
                shareFileURL = nil
            }
            state = .ready(prepared)

            for old in previousTempURLs where old != prepared.tempFileURL {
                try? FileManager.default.removeItem(at: old.deletingLastPathComponent())
            }
        } catch is CancellationError {
            return
        } catch {
            guard gen == loadGeneration else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func cleanupAllTempFiles() {
        let urls = activeTempURLs
        activeTempURLs.removeAll()
        shareFileURL = nil
        guard !urls.isEmpty else { return }
        // 异步后台清理临时预览目录，避免返回转场首帧主线程同步磁盘 I/O 卡顿
        Task.detached(priority: .utility) {
            for url in urls {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }
    }

    private func prepareShareAndOpen() {
        guard let preview = readyPreview, !downloading else { return }
        if let existing = shareFileURL ?? preview.tempFileURL {
            shareFileURL = existing
            Haptics.tap()
            showShareSheet = true
            return
        }
        downloading = true
        let gen = loadGeneration
        Task {
            defer { downloading = false }
            do {
                let original = try await model.readRemoteFile(
                    hostId: hostId,
                    viaHostId: viaHostId,
                    target: RemoteFileMeta.isAgentFile(target) ? target : preview.file.relPath,
                    forceRefresh: true,
                    original: true
                )
                guard gen == loadGeneration else { return }
                guard let b64 = original.base64, original.file.relPath == preview.file.relPath else {
                    shareError = "请更新执行设备上的工作台以获取原文件。"
                    return
                }
                guard original.file.updatedAt == preview.file.updatedAt else {
                    shareError = "文件已更新，请重新打开后再保存。"
                    return
                }
                let url = try await Task.detached(priority: .userInitiated) {
                    guard let data = Data(base64Encoded: b64), Double(data.count) == original.file.size else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return try PreviewContentPreparer.writeTempFile(fileName: original.file.name, binary: data, text: nil)
                }.value
                guard gen == loadGeneration else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                activeTempURLs.append(url)
                shareFileURL = url
                Haptics.tap()
                showShareSheet = true
            } catch {
                if gen == loadGeneration {
                    shareError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Isolated Top Bar (only observes lightweight hostDisplayName, NEVER controlTargets/sessions!)

private struct FilePreviewTopBar: View {
    @Environment(AppModel.self) private var model
    let hostId: String
    let viaHostId: String?
    let displayName: String
    let fileMeta: RemoteFileMeta?
    let canToggleRawSource: Bool
    @Binding var showRawSource: Bool
    let downloading: Bool
    let shareDisabled: Bool
    let onDismiss: () -> Void
    let onShare: () -> Void

    var body: some View {
        let hostName = model.hostDisplayName(hostId: hostId, viaHostId: viaHostId)
        HStack(spacing: 10) {
            GlassCircleButton(systemName: "chevron.left", size: 42, action: onDismiss)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayName)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(hostName)
                    if let meta = fileMeta {
                        Text("·")
                        Text(meta.kindLabel)
                        Text("·")
                        Text(meta.sizeText)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if canToggleRawSource {
                Button {
                    Haptics.select()
                    showRawSource.toggle()
                } label: {
                    Text(showRawSource ? "预览" : "源码")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .glassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }

            GlassCircleButton(systemName: downloading ? "arrow.down.circle" : "square.and.arrow.up", size: 42, action: onShare)
                .accessibilityLabel(downloading ? "正在下载原文件" : "分享或保存原文件")
                .disabled(shareDisabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

// MARK: - Equatable Body Canvas (completely isolated from AppModel; preserves WebView/PDF state across Source toggles)

private struct FilePreviewBodyCanvas: View, Equatable {
    let preview: PreparedFilePreview
    let showRawSource: Bool
    @Binding var selectedSheetIndex: Int
    let onShare: () -> Void

    static func == (lhs: FilePreviewBodyCanvas, rhs: FilePreviewBodyCanvas) -> Bool {
        lhs.preview == rhs.preview
            && lhs.showRawSource == rhs.showRawSource
            && lhs.selectedSheetIndex == rhs.selectedSheetIndex
    }

    var body: some View {
        let plugin = PreviewRendererRegistry.shared.resolve(for: preview.content)
        ZStack {
            plugin.makeView(
                preview: preview,
                selectedSheetIndex: $selectedSheetIndex,
                onShare: onShare
            )
            .opacity(showRawSource ? 0 : 1)
            .allowsHitTesting(!showRawSource)

            if showRawSource, let raw = preview.rawText {
                RawTextPreviewView(text: raw)
                    .equatable()
            }
        }
    }
}
