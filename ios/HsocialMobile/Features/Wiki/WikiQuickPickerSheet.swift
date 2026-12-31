import SwiftUI

/// 对话输入框 `@wiki` 快捷引用选择器（对齐桌面端 `WikiQuickPicker.tsx`）：
/// - 空查询展示最近词条，有查询调用 `wiki.search`
/// - 选中词条后读取全文并通过 `WikiReferenceFormatter.formatReference` 格式化插入草稿
struct WikiQuickPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    let hostId: String
    let viaHostId: String?
    var projectId: String? = nil
    var initialQuery: String = ""
    let onPick: (_ reference: String, _ title: String) -> Void

    private var wiki: WikiClient {
        WikiClient(model: model, hostId: hostId, viaHostId: viaHostId)
    }

    @State private var vaults: [WikiVaultSummary] = []
    @State private var selectedVaultId: String? = nil
    @State private var query: String
    @State private var recentPages: [WikiPageSummary] = []
    @State private var searchResults: [WikiSearchResult] = []
    @State private var loading = true
    @State private var pickingId: String? = nil
    @State private var error: String? = nil

    init(hostId: String, viaHostId: String?, projectId: String? = nil, initialQuery: String = "",
         onPick: @escaping (_ reference: String, _ title: String) -> Void) {
        self.hostId = hostId
        self.viaHostId = viaHostId
        self.projectId = projectId
        self.initialQuery = initialQuery
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
    }

    private var activeVaultId: String {
        selectedVaultId ?? vaults.first(where: { $0.projectId == projectId })?.id ?? vaults.first?.id ?? "global"
    }

    private var activeVaultName: String {
        vaults.first { $0.id == activeVaultId }?.name ?? (activeVaultId == "global" ? "全局库" : "知识库")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink3)
                    TextField("搜索 Wiki 词条…", text: $query)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.ink)
                        .submitLabel(.search)
                        .onSubmit { Task { await refreshList() } }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            Task { await refreshList() }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.faint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                .padding(.horizontal, 16)

                if vaults.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(vaults) { v in
                                let active = v.id == activeVaultId
                                Button {
                                    Haptics.select()
                                    selectedVaultId = v.id
                                    Task { await refreshList() }
                                } label: {
                                    Text(v.name)
                                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                                        .padding(.horizontal, 11)
                                        .frame(height: 30)
                                        .background(active ? Theme.inkFill : Theme.card, in: Capsule())
                                        .overlay(Capsule().stroke(active ? Color.clear : Theme.lineSubtle, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                Group {
                    if loading {
                        VStack(spacing: 10) {
                            SquareSpinner(size: 18, tint: Theme.ink3)
                            Text("正在查询知识库…").font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let error {
                        ContentUnavailableView("无法读取知识库", systemImage: "exclamationmark.triangle", description: Text(error))
                    } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if searchResults.isEmpty {
                            ContentUnavailableView("未找到相关词条", systemImage: "books.vertical")
                        } else {
                            List(searchResults) { hit in
                                Button {
                                    Task { await pick(vaultId: hit.vaultId, vaultName: hit.vaultName, slug: hit.slug, title: hit.title, fallbackBody: hit.snippet) }
                                } label: {
                                    row(title: hit.title, subtitle: hit.snippet, badge: hit.vaultName, busy: pickingId == hit.id)
                                }
                                .disabled(pickingId != nil)
                            }
                            .listStyle(.insetGrouped)
                            .scrollContentBackground(.hidden)
                        }
                    } else if recentPages.isEmpty {
                        ContentUnavailableView("知识库暂无词条", systemImage: "books.vertical")
                    } else {
                        List(recentPages) { page in
                            Button {
                                Task { await pick(vaultId: activeVaultId, vaultName: activeVaultName, slug: page.slug, title: page.title, fallbackBody: page.excerpt) }
                            } label: {
                                row(title: page.title, subtitle: page.excerpt, badge: page.tags.first.map { "#\($0)" }, busy: pickingId == "\(activeVaultId)/\(page.slug)")
                            }
                            .disabled(pickingId != nil)
                        }
                        .listStyle(.insetGrouped)
                        .scrollContentBackground(.hidden)
                    }
                }
            }
            .padding(.top, 8)
            .background(Theme.desk.ignoresSafeArea())
            .navigationTitle("引用 Wiki 词条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                await loadInitial()
            }
            .task(id: query) {
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                await refreshList()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(title: String, subtitle: String, badge: String?, busy: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.subtle, in: Capsule())
                    }
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if busy {
                SquareSpinner(size: 14, tint: Theme.orange)
            } else {
                Image(systemName: "plus.circle")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.ink3)
            }
        }
        .padding(.vertical, 2)
    }

    private func loadInitial() async {
        loading = true
        error = nil
        do {
            let resp = try await wiki.listVaults()
            guard !Task.isCancelled else { return }
            vaults = resp.vaults
            if selectedVaultId == nil {
                selectedVaultId = resp.vaults.first(where: { $0.projectId == projectId })?.id ?? resp.vaults.first?.id
            }
            await refreshList()
        } catch {
            if !Task.isCancelled {
                loading = false
                self.error = ManageClient.explain(error)
            }
        }
    }

    private func refreshList() async {
        loading = true
        error = nil
        defer { loading = false }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if q.isEmpty {
                let resp = try await wiki.listPages(vaultId: activeVaultId)
                if !Task.isCancelled {
                    recentPages = resp.pages
                    searchResults = []
                }
            } else {
                let resp = try await wiki.search(query: q, vaultId: selectedVaultId, limit: 25)
                if !Task.isCancelled {
                    searchResults = resp.results
                }
            }
        } catch {
            if !Task.isCancelled { self.error = ManageClient.explain(error) }
        }
    }

    private func pick(vaultId: String, vaultName: String, slug: String, title: String, fallbackBody: String) async {
        let key = "\(vaultId)/\(slug)"
        pickingId = key
        defer { pickingId = nil }
        let body: String
        if let full = try? await wiki.readPage(vaultId: vaultId, slug: slug).page {
            body = full.body.isEmpty ? fallbackBody : full.body
        } else {
            body = fallbackBody
        }
        let ref = WikiReferenceFormatter.formatReference(
            vaultId: vaultId,
            slug: slug,
            title: title,
            excerptOrBody: body,
            vaultName: vaultName
        )
        Haptics.tap()
        onPick(ref, title)
        dismiss()
    }
}
