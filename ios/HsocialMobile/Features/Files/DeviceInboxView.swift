import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

@MainActor @Observable final class FileDraft {
    let purpose: TransferPurpose
    var files: [InboxFile] = []
    var progress: Double?
    var error: String?
    var retry: (() -> Void)?
    var operation: Task<Void, Never>?
    var filePicker = false
    var photoPicker = false
    var inbox = false
    var photo: PhotosPickerItem?
    var route: String?
    var ids: JSONValue { .array(files.map { .string($0.id) }) }
    init(purpose: TransferPurpose = .attachment) {
        self.purpose = purpose
    }
    func reset() {
        operation?.cancel()
        operation = nil
        progress = nil
        retry = nil
        error = nil
        route = nil
        files = []
    }
    func add(_ file: InboxFile, on target: ControlTarget) {
        if route != target.id { reset() }
        route = target.id
        if !files.contains(where: { $0.id == file.id }) && files.count < 6 { files.append(file) }
    }
    func importFile(_ url: URL, model: AppModel, target: ControlTarget, request: String = UUID().uuidString, temporary: Bool = false) {
        guard progress == nil, target.canConfirmWrites, target.usable else {
            if temporary { try? FileManager.default.removeItem(at: url) }
            return
        }
        if route != nil && route != target.id { reset() }
        route = target.id
        progress = 0
        error = nil
        retry = nil
        operation = Task { [self] in
            do {
                let file = try await model.transfers(target).upload(url, requestId: request, purpose: purpose) { if !Task.isCancelled { self.progress = $0 } }
                try Task.checkCancellation()
                add(file, on: target)
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    if !temporary { retry = { [weak self] in self?.importFile(url, model: model, target: target, request: request) } }
                }
            }
            if temporary { try? FileManager.default.removeItem(at: url) }
            if !Task.isCancelled { progress = nil; operation = nil }
        }
    }
    func cancel() { operation?.cancel(); operation = nil; progress = nil; retry = nil }
}

struct AttachedFileNames: View {
    let entry: SessionEntry
    var body: some View {
        ForEach(entry.attachments ?? []) { file in
            Label(file.name, systemImage: "paperclip").font(.caption).foregroundStyle(Theme.ink2).lineLimit(1)
        }
    }
}

struct FileDraftStatus: View {
    @Environment(AppModel.self) private var model
    @Bindable var draft: FileDraft
    let target: ControlTarget
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !draft.files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(draft.files) { file in
                            Button { draft.files.removeAll { $0.id == file.id } } label: {
                                HStack { Text(file.name).lineLimit(1); Image(systemName: "xmark.circle.fill") }
                                    .padding(8).background(Theme.subtle, in: Capsule())
                            }
                        }
                    }
                }
            }
            if let progress = draft.progress {
                HStack {
                    ProgressView(value: progress)
                    Text(progress.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    Button("取消") { draft.cancel() }
                }
            }
            if let issue = draft.error {
                HStack { Text(issue).foregroundStyle(.red); if let retry = draft.retry { Button("重试", action: retry) } }
            }
        }
        .font(.caption)
        .fileImporter(isPresented: $draft.filePicker, allowedContentTypes: [.item]) { result in
            do { draft.importFile(try result.get(), model: model, target: target) }
            catch { draft.error = error.localizedDescription }
        }
        .photosPicker(isPresented: $draft.photoPicker, selection: $draft.photo, matching: .images)
        .onChange(of: draft.photo) { _, item in
            guard let item else { return }
            draft.photo = nil
            draft.operation = Task {
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadUnknown) }
                    try Task.checkCancellation()
                    let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("photo-\(UUID().uuidString).\(ext)")
                    try data.write(to: url, options: .atomic)
                    draft.importFile(url, model: model, target: target, temporary: true)
                } catch { if !Task.isCancelled { draft.error = error.localizedDescription } }
            }
        }
    }
}

struct DeviceInboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ControlTarget
    var choose: ((InboxFile) -> Void)? = nil
    @State private var files: [InboxFile] = []
    @State private var draft = FileDraft(purpose: .inbox)
    @State private var share: SavedFile?
    @State private var removing: InboxFile?
    @State private var loading = false
    @State private var pendingRefresh = false
    @State private var activeDownloadId: String?
    private var inboxRevision: Int { target.viaHostId == nil ? model.runtime(target.hostId)?.inboxRevision ?? 0 : 0 }
    private struct SavedFile: Identifiable { let url: URL; var id: URL { url } }

    private var transferFiles: [InboxFile] { files.filter { !$0.isAttachment } }
    private var attachmentFiles: [InboxFile] { files.filter(\.isAttachment) }

    private var spoolUsageText: String {
        let totalBytes = files.reduce(0) { $0 + $1.size }
        let mib = Double(totalBytes) / (1024.0 * 1024.0)
        let used = totalBytes <= 0 ? "0" : (mib < 0.1 ? "0.1" : (mib >= 100 ? "\(Int(mib.rounded()))" : String(format: "%.1f", mib)))
        return "暂存空间 \(used) / 512 MiB"
    }

    private var statusSummaryText: String? {
        let states = transferFiles.map { model.inboxDeliveryState(hostId: target.hostId, file: $0) }
        var pending = 0
        var verified = 0
        for state in states {
            switch state {
            case .pending, .paused: pending += 1
            case .verified: verified += 1
            case .uploaded, .attachment: break
            }
        }
        var parts: [String] = []
        if pending > 0 { parts.append("待保存 \(pending)") }
        if verified > 0 { parts.append("已保存 \(verified)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if choose == nil, target.canConfirmWrites {
                        Button { draft.filePicker = true } label: { Label("发送文件到此设备", systemImage: "arrow.up.doc") }
                            .disabled(draft.progress != nil)
                    }
                    FileDraftStatus(draft: draft, target: target)
                    if loading { SquareSpinner(size: 18, tint: Theme.ink3) }
                } header: { Text(target.name) } footer: { Text("\(target.routeCaption) · 单文件上限 64 MiB · \(spoolUsageText)") }
                Section {
                    if transferFiles.isEmpty && !loading { Text("暂无互传文件").foregroundStyle(.secondary) }
                    ForEach(transferFiles) { file in
                        inboxRow(file)
                    }
                } header: {
                    HStack {
                        Text("收件箱")
                        Spacer()
                        if choose == nil, let summary = statusSummaryText {
                            Text(summary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }.disabled(draft.progress != nil)
                if !attachmentFiles.isEmpty {
                    Section {
                        ForEach(attachmentFiles) { file in
                            inboxRow(file)
                        }
                    } header: {
                        HStack {
                            Text("聊天附件")
                            Spacer()
                            if choose == nil {
                                Text("不计入互传提醒")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }.disabled(draft.progress != nil)
                }
                if choose == nil, model.allFiles.contains(where: { $0.hostId == target.hostId }) {
                    Section("下载共享原件") {
                        ForEach(model.allFiles.filter { $0.hostId == target.hostId }) { item in
                            Button { download(path: item.file.relPath) } label: {
                                Label(item.file.name + " · " + item.file.sizeText, systemImage: "arrow.down.doc")
                            }
                        }
                    }.disabled(draft.progress != nil)
                }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
            .navigationTitle(choose == nil ? "文件互传" : "添加已有文件").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { draft.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("刷新") { Task { await refresh() } } }
            }
            .task(id: target.id) { await refresh() }
            .onChange(of: inboxRevision) { _, _ in Task { await refresh() } }
            .refreshable { await refresh() }
            .onChange(of: draft.files) { _, new in
                if !new.isEmpty { draft.files = []; Task { await refresh() } }
            }
            .sheet(item: $share) { saved in
                ActivityShareSheet(items: [saved.url]).onDisappear { try? FileManager.default.removeItem(at: saved.url.deletingLastPathComponent()) }
            }
            .confirmationDialog("删除设备上的文件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { item in
                Button("删除 \(item.name)", role: .destructive) {
                    Task {
                        do { try await model.transfers(target).remove(item); await refresh() }
                        catch { draft.error = error.localizedDescription }
                    }
                }
            }
        }.interactiveDismissDisabled(draft.progress != nil)
    }
    @ViewBuilder
    private func inboxRow(_ file: InboxFile) -> some View {
        let delivery = model.inboxDeliveryState(hostId: target.hostId, file: file)
        let isDownloading = activeDownloadId == file.id && draft.progress != nil
        Button {
            if let choose { choose(file); dismiss() } else { download(file: file) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 10) {
                    fileTypeBadge(for: file.name)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(file.name)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(2)
                            if choose == nil {
                                deliveryBadge(delivery: delivery, isDownloading: isDownloading)
                            }
                        }
                        Text(rowSubtitle(file: file, delivery: delivery, isDownloading: isDownloading))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if choose != nil {
                        Image(systemName: "plus")
                            .foregroundStyle(Theme.link)
                    } else if isDownloading {
                        SquareSpinner(size: 13, tint: Theme.ink3)
                    } else if case .paused = delivery {
                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(Theme.orange)
                    } else if case .pending = delivery {
                        Text("保存")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.line, lineWidth: 0.75))
                    } else if case .verified = delivery {
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(Theme.ink3)
                    }
                }
                if choose == nil, case .paused(let downloaded, let total) = delivery, total > 0, !isDownloading {
                    ProgressView(value: Double(downloaded) / Double(total))
                        .tint(Theme.orange)
                }
            }
        }.swipeActions {
            if choose == nil, case .paused = delivery {
                Button("放弃断点", role: .destructive) {
                    model.clearPausedDownload(hostId: target.hostId, file: file)
                }
            }
            if choose == nil, target.canConfirmWrites, file.canRemove == true {
                Button("删除", role: .destructive) { removing = file }
            }
        }
    }

    @ViewBuilder
    private func fileTypeBadge(for name: String) -> some View {
        let ext = (name as NSString).pathExtension.lowercased()
        let spec: (symbol: String?, label: String?, bg: Color) = {
            if ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "svg", "avif"].contains(ext) {
                return ("photo", nil, Color(red: 0.23, green: 0.51, blue: 0.96))
            }
            if ext == "pdf" {
                return (nil, "PDF", Color(red: 0.94, green: 0.27, blue: 0.27))
            }
            if ["xlsx", "xls", "csv", "tsv", "numbers", "ods"].contains(ext) {
                return ("tablecells", nil, Color(red: 0.09, green: 0.64, blue: 0.29))
            }
            if ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg"].contains(ext) {
                return ("doc.zipper", nil, Color(red: 0.44, green: 0.44, blue: 0.48))
            }
            if ["mp4", "mov", "webm", "mkv", "avi", "m4v"].contains(ext) {
                return ("video.fill", nil, Color(red: 0.15, green: 0.39, blue: 0.92))
            }
            if ["mp3", "wav", "m4a", "flac", "ogg", "aac", "opus"].contains(ext) {
                return ("music.note", nil, Color(red: 0.49, green: 0.23, blue: 0.93))
            }
            if ["ts", "tsx", "js", "jsx", "py", "rs", "go", "swift", "kt", "json", "yaml", "yml", "md", "html", "css", "sh"].contains(ext) {
                return ("chevron.left.forwardslash.chevron.right", nil, Color(red: 0.85, green: 0.47, blue: 0.02))
            }
            return ("doc.text", nil, Color(red: 0.39, green: 0.45, blue: 0.55))
        }()
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(spec.bg)
            if let label = spec.label {
                Text(label)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
            } else if let symbol = spec.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 34, height: 34)
    }

    @ViewBuilder
    private func deliveryBadge(delivery: InboxFileDeliveryState, isDownloading: Bool) -> some View {
        if isDownloading {
            let pct = Int(((draft.progress ?? 0) * 100).rounded())
            statusPill("下载中 \(pct)%", fg: Theme.link, bg: Theme.link.opacity(0.12))
        } else {
            switch delivery {
            case .verified:
                statusPill("已保存 · 已校验", fg: Theme.ok, bg: Theme.ok.opacity(0.12))
            case .paused(let downloaded, let total):
                let pct = total > 0 ? Int((Double(downloaded) / Double(total) * 100).rounded()) : 0
                statusPill("断点暂停 · \(pct)%", fg: Theme.orange, bg: Theme.orange.opacity(0.14))
            case .pending:
                statusPill("待保存", fg: Theme.link, bg: Theme.link.opacity(0.12))
            case .attachment:
                statusPill("聊天附件", fg: Theme.ink3, bg: Theme.subtle)
            case .uploaded:
                statusPill("我发送的", fg: Theme.ink3, bg: Theme.subtle)
            }
        }
    }

    private func statusPill(_ text: String, fg: Color, bg: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
            .fixedSize()
    }

    private func rowSubtitle(file: InboxFile, delivery: InboxFileDeliveryState, isDownloading: Bool) -> String {
        if isDownloading {
            let pct = Int(((draft.progress ?? 0) * 100).rounded())
            return "\(file.sizeText) · 正在分块下载并校验 SHA-256（\(pct)%）"
        }
        switch delivery {
        case .verified(let verifiedAt):
            let when = Format.relativeDate(verifiedAt)
            return when.isEmpty ? "\(file.sizeText) · SHA-256 已校验" : "\(file.sizeText) · \(when)已校验"
        case .paused(let downloaded, _):
            let got = ByteCountFormatter.string(fromByteCount: Int64(downloaded), countStyle: .file)
            return "已接收 \(got) / \(file.sizeText) · 点击续传"
        case .pending:
            if let sender = file.sender, !sender.isEmpty {
                return "\(file.sizeText) · 来自 \(sender)"
            }
            return file.sizeText
        case .attachment:
            if let sender = file.sender, !sender.isEmpty {
                return "\(file.sizeText) · \(sender)"
            }
            return file.sizeText
        case .uploaded:
            return file.sizeText
        }
    }

    private func refresh() async {
        guard !loading else { pendingRefresh = true; return }
        loading = true
        defer { loading = false }
        repeat {
            pendingRefresh = false
            do {
                files = try await model.transfers(target).list()
                if target.viaHostId == nil {
                    Task { await model.refreshInbox(for: target.hostId) }
                }
                if draft.retry == nil { draft.error = nil }
            } catch { draft.error = error.localizedDescription }
        } while pendingRefresh && !Task.isCancelled
    }
    private func download(file: InboxFile? = nil, path: String? = nil) {
        draft.progress = 0
        draft.error = nil
        draft.retry = nil
        activeDownloadId = file?.id
        draft.operation = Task {
            let client = model.transfers(target)
            defer {
                if !Task.isCancelled {
                    draft.progress = nil
                    draft.operation = nil
                    activeDownloadId = nil
                }
            }
            do {
                let source: InboxFile
                if let file { source = file } else { source = try await client.original(path ?? "") }
                let url = try await client.download(source, receiptStore: model.transferReceipts) {
                    if !Task.isCancelled { draft.progress = $0 }
                }
                share = SavedFile(url: url)
            } catch {
                if !Task.isCancelled {
                    draft.error = error.localizedDescription
                    draft.retry = { download(file: file, path: path) }
                }
            }
        }
    }
}
