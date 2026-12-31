import SwiftUI

/// 会话顶栏下方的紧凑 Worktree 横幅（对齐桌面端 `WorktreeBanner.tsx`）。
struct WorktreeBanner: View {
    let branch: String?
    var removed: Bool = false
    var canRemove: Bool = false
    var busy: Bool = false
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(removed ? Theme.ink3 : Theme.orange)
            Text(removed ? "Worktree 已移除 · \(branch ?? "isolated")" : "Worktree · \(branch ?? "detached")")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(removed ? Theme.ink3 : Theme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if !removed && canRemove {
                Button {
                    Haptics.tap()
                    onRemove()
                } label: {
                    HStack(spacing: 4) {
                        if busy {
                            SquareSpinner(size: 10, tint: Theme.ink2)
                        } else {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5))
                        }
                        Text("移除")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.card)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.lineSubtle).frame(height: 0.5)
        }
    }
}

/// 远程 Git 完整操作与 Worktree 管理工作台（嵌入 `GitReviewView`，需要设备授予「完全访问」）。
/// 支持单文件/全部 Stage & Unstage、Commit、Push、创建 PR 及 Worktree 列表管理。
struct ProjectGitActionsSheetContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    let target: ControlTarget
    let projectId: String
    let worktreePath: String?
    let onRefreshParent: () -> Void

    private var git: GitWorktreeClient {
        GitWorktreeClient(model: model, hostId: target.hostId, viaHostId: target.viaHostId)
    }

    @State private var status: GitStatusResp? = nil
    @State private var loading = true
    @State private var busyAction: String? = nil
    @State private var error: String? = nil

    @State private var showCommitSheet = false
    @State private var commitMessage = ""

    @State private var showPushConfirm = false
    @State private var showPrSheet = false
    @State private var prTitle = ""
    @State private var prBody = ""
    @State private var prBaseBranch = ""
    @State private var prDraft = false

    @State private var showWorktrees = false
    @State private var lastResultURL: URL? = nil
    @State private var lastResultLabel: String? = nil

    private var stagedFiles: [GitChangedFile] { (status?.changedFiles ?? []).filter(\.staged) }
    private var unstagedFiles: [GitChangedFile] { (status?.changedFiles ?? []).filter { $0.unstaged || $0.untracked } }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if loading && status == nil {
                    VStack(spacing: 12) {
                        SquareSpinner(size: 18, tint: Theme.ink3)
                        Text("正在读取 Git 状态…").font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, status == nil {
                    ContentUnavailableView("无法读取 Git 状态", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if let status {
                    List {
                        if let url = lastResultURL, let label = lastResultLabel {
                            Section {
                                Button {
                                    openURL(url)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.up.right.square.fill").foregroundStyle(Theme.orange)
                                        Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                                        Spacer()
                                        Text("打开").font(.system(size: 13)).foregroundStyle(Theme.link)
                                    }
                                }
                            }
                        }

                        if !stagedFiles.isEmpty {
                            Section {
                                ForEach(stagedFiles) { f in
                                    fileRow(f, isStagedSection: true)
                                }
                            } header: {
                                HStack {
                                    Text("已暂存 (\(stagedFiles.count))")
                                    Spacer()
                                    Button("全部取消暂存") {
                                        Task { await unstage(all: true) }
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                    .disabled(busyAction != nil)
                                }
                            }
                        }

                        Section {
                            if unstagedFiles.isEmpty {
                                Text(stagedFiles.isEmpty ? "工作区干净，无待提交改动" : "所有改动均已暂存")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(Theme.ink3)
                            } else {
                                ForEach(unstagedFiles) { f in
                                    fileRow(f, isStagedSection: false)
                                }
                            }
                        } header: {
                            HStack {
                                Text("未暂存改动 (\(unstagedFiles.count))")
                                Spacer()
                                if !unstagedFiles.isEmpty {
                                    Button("全部暂存") {
                                        Task { await stage(all: true) }
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                    .disabled(busyAction != nil)
                                }
                            }
                        } footer: {
                            Text("\(target.name) · \(status.branch ?? "HEAD")\(worktreePath != nil ? "（独立 Worktree）" : "")")
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.desk)
                }
            }

            if let status, status.isGit {
                footerActionBar(status)
            }
        }
        .task(id: "\(projectId)-\(worktreePath ?? "")") {
            await reloadStatus()
        }
        .sheet(isPresented: $showCommitSheet) {
            NavigationStack {
                Form {
                    Section("提交说明（已暂存 \(stagedFiles.count) 个文件）") {
                        TextField("例如 feat: 完成移动端功能对齐", text: $commitMessage, axis: .vertical)
                            .lineLimit(2...6)
                    }
                }
                .navigationTitle("提交改动 (Commit)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showCommitSheet = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        if busyAction == "commit" {
                            SquareSpinner(size: 14, tint: Theme.ink2)
                        } else {
                            Button("确认提交") { Task { await doCommit() } }
                                .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || stagedFiles.isEmpty)
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .confirmationDialog("推送分支「\(status?.branch ?? "HEAD")」到远端？", isPresented: $showPushConfirm, titleVisibility: .visible) {
            Button("确认推送 (git push)") { Task { await doPush() } }
        } message: {
            Text("将把当前分支最新提交推送到远端 origin（若无上游会自动设置 tracking）。")
        }
        .sheet(isPresented: $showPrSheet) {
            NavigationStack {
                Form {
                    Section("Pull Request 信息") {
                        TextField("PR 标题（必填）", text: $prTitle)
                        TextField("目标基准分支（留空使用默认）", text: $prBaseBranch)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("创建为 Draft PR", isOn: $prDraft)
                    }
                    Section("说明（可选）") {
                        TextEditor(text: $prBody).frame(minHeight: 120)
                    }
                }
                .navigationTitle("创建 Pull Request")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { showPrSheet = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        if busyAction == "pr" {
                            SquareSpinner(size: 14, tint: Theme.ink2)
                        } else {
                            Button("创建 PR") { Task { await doCreatePr() } }
                                .disabled(prTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showWorktrees) {
            WorktreesManageSheet(target: target, projectId: projectId) {
                onRefreshParent()
            }
        }
    }

    private func fileRow(_ f: GitChangedFile, isStagedSection: Bool) -> some View {
        HStack(spacing: 10) {
            NavigationLink {
                GitWorktreePatchView(target: target, projectId: projectId, worktreePath: worktreePath, relPath: f.path, staged: isStagedSection)
            } label: {
                HStack(spacing: 8) {
                    Text(f.code.isEmpty ? "M" : f.code)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(f.untracked ? Theme.orange : isStagedSection ? Theme.online : Theme.ink2)
                        .frame(width: 22, alignment: .leading)
                    Text(f.path)
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Button {
                Haptics.select()
                Task {
                    if isStagedSection { await unstage(paths: [f.path]) }
                    else { await stage(paths: [f.path]) }
                }
            } label: {
                if busyAction == "file-\(f.path)" {
                    SquareSpinner(size: 12, tint: Theme.ink3)
                } else {
                    Image(systemName: isStagedSection ? "minus.circle" : "plus.circle")
                        .font(.system(size: 16))
                        .foregroundStyle(isStagedSection ? Theme.ink3 : Theme.ink)
                }
            }
            .buttonStyle(.plain)
            .disabled(busyAction != nil)
        }
    }

    private func footerActionBar(_ status: GitStatusResp) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.lineSubtle)
            HStack(spacing: 8) {
                Button {
                    Haptics.tap()
                    showCommitSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle").font(.system(size: 12.5, weight: .semibold))
                        Text("Commit (\(stagedFiles.count))").font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .foregroundStyle(stagedFiles.isEmpty ? Theme.ink3 : Theme.onInkFill)
                    .background(stagedFiles.isEmpty ? Theme.subtle : Theme.inkFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(stagedFiles.isEmpty || busyAction != nil)

                Button {
                    Haptics.tap()
                    showPushConfirm = true
                } label: {
                    HStack(spacing: 5) {
                        if busyAction == "push" {
                            SquareSpinner(size: 11, tint: Theme.ink)
                        } else {
                            Image(systemName: "arrow.up.circle").font(.system(size: 12.5, weight: .semibold))
                        }
                        Text("Push").font(.system(size: 12.5, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .foregroundStyle(Theme.ink)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .disabled(busyAction != nil)

                Button {
                    Haptics.tap()
                    if prTitle.isEmpty { prTitle = status.branch ?? "" }
                    showPrSheet = true
                } label: {
                    Text("PR")
                        .font(.system(size: 12.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .foregroundStyle(Theme.ink)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .disabled(busyAction != nil)

                Button {
                    Haptics.tap()
                    showWorktrees = true
                } label: {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .foregroundStyle(Theme.ink2)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Theme.line, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("管理 Worktrees")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.desk)
        }
    }

    // MARK: - Actions

    private func reloadStatus() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            status = try await git.gitStatus(projectId: projectId, worktreePath: worktreePath)
        } catch {
            self.error = ManageClient.explain(error)
        }
    }

    private func stage(paths: [String] = [], all: Bool = false) async {
        busyAction = all ? "stage-all" : "file-\(paths.first ?? "")"
        defer { busyAction = nil }
        do {
            _ = try await git.gitStage(projectId: projectId, worktreePath: worktreePath, paths: paths, all: all)
            await reloadStatus()
            onRefreshParent()
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func unstage(paths: [String] = [], all: Bool = false) async {
        busyAction = all ? "unstage-all" : "file-\(paths.first ?? "")"
        defer { busyAction = nil }
        do {
            _ = try await git.gitUnstage(projectId: projectId, worktreePath: worktreePath, paths: paths, all: all)
            await reloadStatus()
            onRefreshParent()
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func doCommit() async {
        guard let status else { return }
        busyAction = "commit"
        defer { busyAction = nil }
        do {
            let resp = try await git.gitCommit(
                projectId: projectId,
                worktreePath: worktreePath,
                message: commitMessage.trimmingCharacters(in: .whitespacesAndNewlines),
                expectedBranch: status.branch,
                expectedHead: status.head,
                confirmed: true
            )
            commitMessage = ""
            showCommitSheet = false
            model.showToast(icon: "checkmark.circle.fill", text: "已提交 \(resp.sha?.prefix(7) ?? "")")
            await reloadStatus()
            onRefreshParent()
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func doPush() async {
        guard let status else { return }
        busyAction = "push"
        defer { busyAction = nil }
        do {
            let resp = try await git.gitPush(
                projectId: projectId,
                worktreePath: worktreePath,
                setUpstream: true,
                expectedBranch: status.branch,
                expectedHead: status.head,
                confirmed: true
            )
            if let raw = resp.compareUrl, let url = URL(string: raw) {
                lastResultURL = url
                lastResultLabel = "推送成功，查看 Compare 页面"
            }
            model.showToast(icon: "arrow.up.circle.fill", text: "已推送到 \(resp.remote)/\(resp.branch ?? status.branch ?? "")")
            await reloadStatus()
            onRefreshParent()
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }

    private func doCreatePr() async {
        guard let status else { return }
        busyAction = "pr"
        defer { busyAction = nil }
        let base = prBaseBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let resp = try await git.gitCreatePr(
                projectId: projectId,
                worktreePath: worktreePath,
                title: prTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                body: prBody,
                baseBranch: base.isEmpty ? nil : base,
                draft: prDraft,
                expectedBranch: status.branch,
                expectedHead: status.head,
                confirmed: true
            )
            showPrSheet = false
            if let raw = resp.url ?? resp.fallbackUrl, let url = URL(string: raw) {
                lastResultURL = url
                lastResultLabel = resp.usedGh ? "PR 已创建，点击查看" : "前往浏览器手动创建 PR"
            }
            model.showToast(icon: "checkmark.circle.fill", text: resp.usedGh ? "Pull Request 创建成功" : (resp.message ?? "已生成比较链接"))
        } catch {
            model.showToast(icon: "exclamationmark.triangle.fill", text: ManageClient.explain(error), isError: true)
        }
    }
}

private struct GitWorktreePatchView: View {
    @Environment(AppModel.self) private var model
    let target: ControlTarget
    let projectId: String
    let worktreePath: String?
    let relPath: String
    let staged: Bool

    @State private var lines: [String]? = nil
    @State private var error: String? = nil

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("无法读取差异", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if let lines {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { i in
                            let line = lines[i]
                            let color: Color = line.hasPrefix("+") ? .green : line.hasPrefix("-") ? .red : line.hasPrefix("@@") ? .blue : .clear
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 12, design: .monospaced))
                                .padding(.vertical, 2)
                                .padding(.horizontal, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(color.opacity(0.11))
                        }
                    }
                    .textSelection(.enabled)
                }
            } else {
                SquareSpinner(size: 18, tint: Theme.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle((relPath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let git = GitWorktreeClient(model: model, hostId: target.hostId, viaHostId: target.viaHostId)
            do {
                let resp = try await git.gitDiff(projectId: projectId, worktreePath: worktreePath, relPath: relPath, staged: staged)
                if resp.diff.isEmpty {
                    error = "当前区域无文本差异（可能是新文件或二进制文件）。"
                } else {
                    lines = resp.diff.components(separatedBy: "\n") + (resp.truncated ? ["内容过长，完整差异请在执行设备上查看。"] : [])
                }
            } catch {
                self.error = ManageClient.explain(error)
            }
        }
    }
}

// MARK: - Worktrees Manage Sheet

struct WorktreesManageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    let target: ControlTarget
    let projectId: String
    let onChanged: () -> Void

    private var git: GitWorktreeClient {
        GitWorktreeClient(model: model, hostId: target.hostId, viaHostId: target.viaHostId)
    }

    @State private var worktrees: [GitWorktreeInfo] = []
    @State private var loading = true
    @State private var error: String? = nil
    @State private var busyPath: String? = nil
    @State private var pendingRemove: GitWorktreeInfo? = nil
    @State private var removeDeleteBranch = false
    @State private var removeForce = false
    @State private var deliverablesWarning: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if loading && worktrees.isEmpty {
                    SquareSpinner(size: 18, tint: Theme.ink3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, worktrees.isEmpty {
                    ContentUnavailableView("无法读取 Worktrees", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if worktrees.isEmpty {
                    ContentUnavailableView("暂无 Worktree", systemImage: "arrow.triangle.branch")
                } else {
                    List(worktrees) { wt in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(wt.branch ?? "detached")
                                        .font(.system(size: 14.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Theme.ink)
                                    if wt.isMain {
                                        StatusChip(text: "主目录", tone: .good)
                                    }
                                    if wt.dirty {
                                        StatusChip(text: "有改动", tone: .attention)
                                    }
                                }
                                Text(wt.path)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Theme.ink3)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            if !wt.isMain {
                                Button(role: .destructive) {
                                    removeDeleteBranch = false
                                    removeForce = wt.dirty
                                    deliverablesWarning = nil
                                    pendingRemove = wt
                                } label: {
                                    if busyPath == wt.path {
                                        SquareSpinner(size: 13, tint: Theme.danger)
                                    } else {
                                        Image(systemName: "trash")
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(busyPath != nil)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .background(Theme.desk)
                }
            }
            .navigationTitle("Git Worktrees")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task { await reload() }
            .alert(
                deliverablesWarning != nil ? "确认丢弃未跟踪交付物？" : "移除 Worktree「\(pendingRemove?.branch ?? "")」？",
                isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil; deliverablesWarning = nil } })
            ) {
                Button("取消", role: .cancel) { pendingRemove = nil; deliverablesWarning = nil }
                if deliverablesWarning != nil {
                    Button("强制移除并丢弃", role: .destructive) {
                        if let wt = pendingRemove {
                            Task { await performRemove(wt, force: true, confirmDeliverablesLoss: true) }
                        }
                    }
                } else {
                    Button(removeForce ? "强制移除" : "确认移除", role: .destructive) {
                        if let wt = pendingRemove {
                            Task { await performRemove(wt, force: removeForce, confirmDeliverablesLoss: false) }
                        }
                    }
                }
            } message: {
                Text(deliverablesWarning ?? "将从执行设备移除该独立工作树目录（主仓库不受影响）。")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func reload() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            worktrees = try await git.listWorktrees(projectId: projectId).worktrees
        } catch {
            self.error = ManageClient.explain(error)
        }
    }

    private func performRemove(_ wt: GitWorktreeInfo, force: Bool, confirmDeliverablesLoss: Bool) async {
        busyPath = wt.path
        defer { busyPath = nil }
        do {
            _ = try await git.removeWorktree(
                projectId: projectId,
                worktreePath: wt.path,
                deleteBranch: removeDeleteBranch,
                force: force,
                confirmDeliverablesLoss: confirmDeliverablesLoss,
                confirmed: true
            )
            pendingRemove = nil
            deliverablesWarning = nil
            model.showToast(icon: "checkmark.circle.fill", text: "已移除 Worktree")
            await reload()
            onChanged()
        } catch {
            let msg = ManageClient.explain(error)
            if !confirmDeliverablesLoss && msg.contains("confirmDeliverablesLoss") {
                deliverablesWarning = msg
                pendingRemove = wt
            } else {
                pendingRemove = nil
                deliverablesWarning = nil
                model.showToast(icon: "exclamationmark.triangle.fill", text: msg, isError: true)
            }
        }
    }
}
