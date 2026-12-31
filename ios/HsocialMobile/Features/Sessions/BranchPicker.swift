import SwiftUI

struct Branches: Decodable {
    let projectId: String
    let isGit: Bool
    let shareGit: Bool?
    let branch: String?
    let head: String?
    let local, remote, occupied: [String]
    var display: String { branch ?? head.map { "HEAD · \($0.prefix(7))" } ?? "HEAD" }
}

struct BranchPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ControlTarget
    let projectId: String
    let projectName: String
    var worktreePath: String? = nil
    let onRefresh: (Branches) -> Void
    @State private var state: Branches?
    @State private var search = ""
    @State private var issue: String?
    @State private var choice: (kind: String, name: String)?
    @State private var busy = false
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ name: String) -> Bool { query.isEmpty || name.localizedCaseInsensitiveContains(query) }
    private var writable: Bool { target.usable && target.canConfirmWrites }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("\(target.name) · \(projectName)").foregroundStyle(.secondary)
                    if !writable { Text("当前设备仅可查看分支").font(.footnote) }
                    if let issue { Text(issue).foregroundStyle(.red) }
                }
                if let state, state.isGit {
                    if writable && !query.isEmpty && !state.local.contains(query) && !state.remote.contains(query) {
                        Button { choice = ("create", query) } label: { Label("新建并切换到 \(query)", systemImage: "plus") }
                    }
                    Section("本地分支") {
                        ForEach(state.local.filter(matches), id: \.self) { name in
                            let taken = state.occupied.contains(name)
                            Button { choice = ("local", name) } label: {
                                HStack {
                                    Text(name)
                                    Spacer()
                                    if taken { Text("其他工作树占用").font(.caption) }
                                    if state.branch == name { Image(systemName: "checkmark").foregroundStyle(Theme.ink) }
                                }
                            }.disabled(!writable || taken || state.branch == name)
                        }
                    }
                    if !state.remote.isEmpty {
                        Section("跟踪远程分支") {
                            ForEach(state.remote.filter(matches), id: \.self) { name in
                                let local = String(name.split(separator: "/", maxSplits: 1).last ?? "")
                                Button(name) { choice = ("remote", name) }.disabled(!writable || state.local.contains(local))
                            }
                        }
                    }
                } else if busy { SquareSpinner(size: 16, tint: Theme.ink3) }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
            .disabled(busy)
            .searchable(text: $search, prompt: "搜索或新建分支")
            .navigationTitle(state?.display ?? "Git 分支").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) { Button("刷新") { Task { await refresh() } }.disabled(busy) }
            }
            .confirmationDialog("切换到 \(choice?.name ?? "")？", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }), titleVisibility: .visible, presenting: choice) { selected in
                Button("确认切换") { Task { await refresh(selected) } }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("会改变 \(target.name) 上 \(projectName) 的工作目录，使用它的其他对话也会受到影响。") }
        }.task { await refresh() }.interactiveDismissDisabled(busy)
    }

    private func refresh(_ selected: (kind: String, name: String)? = nil) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        issue = nil
        do {
            let result: Branches
            if let selected, let state {
                result = try await model.gitSwitch(target: target, state: state, kind: selected.kind, name: selected.name, worktreePath: worktreePath)
            } else { result = try await model.gitBranches(target: target, projectId: projectId, worktreePath: worktreePath) }
            guard !Task.isCancelled, result.projectId == projectId else { return }
            self.state = result
            onRefresh(result)
            if !result.isGit { issue = "此目录没有 Git 仓库" }
            else if selected != nil { dismiss() }
        } catch { issue = error.localizedDescription }
    }
}

struct GitReview: Decodable, Equatable {
    struct File: Decodable, Identifiable, Equatable {
        let path, code: String
        let staged, unstaged: Bool
        var additions: Int? = nil
        var deletions: Int? = nil
        var id: String { path }
    }
    let projectId: String
    let branch: String?
    let changedFiles: [File]
    let limited: Bool
}

struct DiffCount: View {
    let additions, deletions: Int?
    var body: some View {
        if let additions, let deletions {
            HStack(spacing: 5) {
                Text("+\(additions)").foregroundStyle(Theme.successText)
                Text("−\(deletions)").foregroundStyle(Theme.dangerText)
            }.font(.system(size: 12, design: .monospaced)).fixedSize()
        }
    }
}

struct GitReviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ControlTarget
    let projectId: String
    let shared: Bool
    var worktreePath: String? = nil

    private enum Tab: String, CaseIterable {
        case review = "差异审查"
        case actions = "Git 操作"
    }

    @State private var activeTab: Tab
    @State private var changes: GitReview?
    @State private var error: String?
    @State private var generation = 0

    init(target: ControlTarget, projectId: String, shared: Bool, worktreePath: String? = nil) {
        self.target = target
        self.projectId = projectId
        self.shared = shared
        self.worktreePath = worktreePath
        _activeTab = State(initialValue: (target.hasFullAccess && worktreePath != nil) ? .actions : .review)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if target.hasFullAccess {
                    Picker("模式", selection: $activeTab) {
                        ForEach(Tab.allCases, id: \.self) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Theme.desk)
                }

                if activeTab == .actions && target.hasFullAccess {
                    ProjectGitActionsSheetContent(
                        target: target,
                        projectId: projectId,
                        worktreePath: worktreePath
                    ) {
                        generation += 1
                    }
                } else {
                    reviewContent
                }
            }
            .navigationTitle(worktreePath != nil ? "Worktree Git" : "Git 改动").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if (shared && target.canConfirmWrites) || target.hasFullAccess {
                    ToolbarItem(placement: .confirmationAction) { Button("刷新") { generation += 1 } }
                }
            }
            .task(id: generation) {
                guard (shared && target.canConfirmWrites) || (worktreePath != nil && target.hasFullAccess) else { return }
                changes = nil
                error = nil
                do {
                    let data = try await model.reviewChanges(target: target, projectId: projectId, worktreePath: worktreePath, as: GitReview.self)
                    guard !Task.isCancelled, data.projectId == projectId else { return }
                    changes = data
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }

    @ViewBuilder
    private var reviewContent: some View {
        if worktreePath == nil && (!shared || !target.canConfirmWrites) {
            ContentUnavailableView("尚未共享代码差异", systemImage: "lock", description: Text("在执行电脑的「项目」中开启 Git 差异共享。手机需有写入确认权限。"))
        } else if let error {
            ContentUnavailableView("无法读取改动", systemImage: "exclamationmark.circle", description: Text(error))
        } else if let changes {
            List {
                Section {
                    if changes.changedFiles.isEmpty { Text("没有可查看的改动").foregroundStyle(.secondary) }
                    ForEach(changes.changedFiles) { file in
                        NavigationLink {
                            GitPatchView(target: target, projectId: projectId, worktreePath: worktreePath, file: file)
                        } label: {
                            HStack(spacing: 10) {
                                Text(file.code).monospaced().foregroundStyle(Theme.primaryLabel)
                                Text(file.path).font(.subheadline).lineLimit(2).truncationMode(.middle)
                                Spacer(minLength: 4)
                                DiffCount(additions: file.additions, deletions: file.deletions)
                            }
                        }
                    }
                } header: { Text("\(target.name) · \(changes.branch ?? "HEAD")\(worktreePath != nil ? " (Worktree)" : "")") }
                footer: { Text(changes.limited ? "只显示前 200 项中的已跟踪文件。" : "仅显示已跟踪文件的改动。") }
            }
            .scrollContentBackground(.hidden).background(Theme.desk.ignoresSafeArea())
        } else { SquareSpinner(size: 18, tint: Theme.ink3) }
    }
}

private struct GitPatchView: View {
    struct Patch: Decodable {
        let projectId, relPath, diff: String
        let staged, truncated: Bool
    }
    @Environment(AppModel.self) private var model
    let target: ControlTarget
    let projectId: String
    var worktreePath: String? = nil
    let file: GitReview.File
    @State private var cachedOnly = false
    @State private var lines: [String]?
    @State private var issue: String?
    private var staged: Bool { file.staged && (!file.unstaged || cachedOnly) }

    var body: some View {
        VStack(spacing: 12) {
            if file.staged && file.unstaged {
                Picker("版本", selection: $cachedOnly) {
                    Text("工作区").tag(false)
                    Text("已暂存").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal)
            } else { Text(staged ? "已暂存" : "工作区").font(.caption).foregroundStyle(.secondary) }
            if let issue { Text(issue).foregroundStyle(.secondary).padding() }
            else if let lines {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { i in
                            let line = lines[i]
                            let color = line.hasPrefix("+") ? Color.green : line.hasPrefix("-") ? Color.red : line.hasPrefix("@@") ? Color.blue : Color.clear
                            Text(line.isEmpty ? " " : line).font(.system(size: 12, design: .monospaced))
                                .padding(.vertical, 2).padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(color.opacity(0.11))
                        }
                    }.textSelection(.enabled)
                }
            } else { SquareSpinner(size: 18, tint: Theme.ink3) }
            Spacer(minLength: 0)
        }
        .navigationTitle((file.path as NSString).lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .task(id: staged) {
            lines = nil
            issue = nil
            do {
                let result = try await model.reviewChanges(target: target, projectId: projectId, path: file.path, staged: staged, worktreePath: worktreePath, as: Patch.self)
                guard !Task.isCancelled, result.staged == staged, result.relPath == file.path, result.projectId == projectId else { return }
                if result.diff.isEmpty { issue = "差异已变化，请返回并刷新。"; return }
                lines = result.diff.components(separatedBy: "\n") + (result.truncated ? ["内容过长，完整差异请在执行设备上查看。"] : [])
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}
