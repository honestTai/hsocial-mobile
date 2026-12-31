import SwiftUI

/// 知识库 Wiki 主页（通过「管理工作台 -> 知识库 Wiki」进入，支持多库切换、搜索、标签筛选、词条阅读/编辑/新建/删除、原稿收件箱与实时关系图谱）。
struct WikiHubView: View {
    let client: ManageClient

    private enum Mode: String, CaseIterable {
        case pages = "词条"
        case raw = "原稿"
    }

    private var wiki: WikiClient {
        WikiClient(model: client.model, hostId: client.hostId, viaHostId: client.target?.viaHostId)
    }

    private var canWrite: Bool {
        client.target?.usable == true && client.target?.canConfirmWrites == true
    }

    @State private var vaults: [WikiVaultSummary] = []
    @State private var selectedVaultId: String = "global"
    @State private var mode: Mode = .pages

    @State private var pages: [WikiPageSummary] = []
    @State private var tags: [WikiTagCount] = []
    @State private var selectedTag: String? = nil
    @State private var searchText: String = ""
    @State private var searchResults: [WikiSearchResult]? = nil

    @State private var rawItems: [WikiRawItem] = []

    @State private var loadingVaults = true
    @State private var loadingContent = false
    @State private var loadError: String? = nil

    @State private var showGraph = false
    @State private var showNewPage = false
    @State private var showIngestRaw = false
    @State private var readingRaw: WikiRawItem? = nil
    @State private var openedPageTarget: OpenedPage? = nil

    private struct OpenedPage: Identifiable, Hashable {
        let vaultId: String
        let slug: String
        var id: String { "\(vaultId)/\(slug)" }
    }

    private var selectedVault: WikiVaultSummary? {
        vaults.first { $0.id == selectedVaultId } ?? vaults.first
    }

    var body: some View {
        VStack(spacing: 0) {
            vaultAndModeBar

            Group {
                if loadingVaults && vaults.isEmpty {
                    VStack(spacing: 12) {
                        SquareSpinner(size: 20, tint: Theme.ink3)
                        Text("正在读取知识库…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError, vaults.isEmpty && pages.isEmpty && rawItems.isEmpty {
                    VStack(spacing: 12) {
                        IconTile(systemName: "exclamationmark.triangle", color: Theme.attentionDot, size: 48)
                        Text(loadError)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.ink2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重试") { Task { await loadVaultsAndContent(force: true) } }
                            .buttonStyle(PillButtonStyle(solid: true))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if mode == .pages {
                    pagesContent
                } else {
                    rawContent
                }
            }
        }
        .background(Theme.desk.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.tap()
                    showGraph = true
                } label: {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 15, weight: .medium))
                }
                .disabled(selectedVault == nil)
                .accessibilityLabel("知识关系图谱")

                if canWrite {
                    Menu {
                        Button {
                            Haptics.tap()
                            showNewPage = true
                        } label: {
                            Label("新建词条", systemImage: "doc.badge.plus")
                        }
                        Button {
                            Haptics.tap()
                            showIngestRaw = true
                        } label: {
                            Label("录入原稿", systemImage: "tray.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("新建词条或录入原稿")
                }
            }
        }
        .task(id: client.hostId) {
            await loadVaultsAndContent(force: false)
        }
        .onChange(of: selectedVaultId) { _, _ in
            selectedTag = nil
            searchResults = nil
            Task { await reloadActiveTab() }
        }
        .onChange(of: mode) { _, _ in
            Task { await reloadActiveTab() }
        }
        .onChange(of: selectedTag) { _, _ in
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Task { await loadPages() }
            }
        }
        .sheet(isPresented: $showGraph) {
            WikiLiveGraphSheet(
                wiki: wiki,
                vaultId: selectedVaultId,
                vaultName: selectedVault?.name ?? "知识库",
                activeSlug: openedPageTarget?.slug,
                onOpenPage: { slug in
                    showGraph = false
                    openedPageTarget = OpenedPage(vaultId: selectedVaultId, slug: slug)
                }
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showNewPage) {
            WikiPageEditorSheet(
                wiki: wiki,
                vaultId: selectedVaultId,
                existing: nil
            ) { saved in
                showNewPage = false
                Task { await loadVaultsAndContent(force: true) }
                openedPageTarget = OpenedPage(vaultId: saved.vaultId, slug: saved.slug)
            }
        }
        .sheet(isPresented: $showIngestRaw) {
            WikiIngestRawSheet(wiki: wiki, vaultId: selectedVaultId) { _ in
                showIngestRaw = false
                mode = .raw
                Task { await loadVaultsAndContent(force: true) }
            }
        }
        .sheet(item: $readingRaw) { item in
            WikiRawReaderSheet(wiki: wiki, vaultId: selectedVaultId, item: item)
        }
        .sheet(item: $openedPageTarget) { target in
            NavigationStack {
                WikiPageDetailView(
                    wiki: wiki,
                    vaultId: target.vaultId,
                    slug: target.slug,
                    canWrite: canWrite,
                    onChanged: { Task { await loadVaultsAndContent(force: true) } },
                    onNavigate: { nextSlug in
                        openedPageTarget = OpenedPage(vaultId: target.vaultId, slug: nextSlug)
                    }
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Top Bar

    private var vaultAndModeBar: some View {
        VStack(spacing: 10) {
            if !vaults.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(vaults) { v in
                            let active = v.id == selectedVaultId
                            Button {
                                Haptics.select()
                                selectedVaultId = v.id
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: v.kind == "global" ? "globe" : "folder")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text(v.name)
                                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                    Text("\(v.pageCount)")
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(active ? Theme.onInkFill.opacity(0.82) : Theme.ink3)
                                }
                                .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(active ? Theme.inkFill : Theme.card, in: Capsule())
                                .overlay(Capsule().stroke(active ? Color.clear : Theme.line, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            HStack(spacing: 10) {
                Picker("视图", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in
                        Text(m == .pages ? "词条 (\(selectedVault?.pageCount ?? pages.count))" : "原稿 (\(selectedVault?.rawCount ?? rawItems.count))")
                            .tag(m)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)

            if mode == .pages {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.ink3)
                    TextField("搜索知识库词条、标签或正文…", text: $searchText)
                        .font(.system(size: 14.5))
                        .foregroundStyle(Theme.ink)
                        .submitLabel(.search)
                        .onSubmit { Task { await runSearch() } }
                        .onChange(of: searchText) { _, next in
                            if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                searchResults = nil
                            }
                        }
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                            searchResults = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.faint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 0.5))
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 10)
        .background(Theme.desk)
    }

    // MARK: - Pages Tab

    private var pagesContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !tags.isEmpty && searchResults == nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            tagChip(title: "全部", count: nil, active: selectedTag == nil) {
                                selectedTag = nil
                            }
                            ForEach(tags, id: \.tag) { item in
                                tagChip(title: "#\(item.tag)", count: item.count, active: selectedTag == item.tag) {
                                    selectedTag = selectedTag == item.tag ? nil : item.tag
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                if loadingContent && pages.isEmpty && searchResults == nil {
                    HStack(spacing: 10) {
                        SquareSpinner(size: 16, tint: Theme.ink3)
                        Text("正在加载词条…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if let searchResults {
                    if searchResults.isEmpty {
                        ContentUnavailableView("没有匹配的词条", systemImage: "magnifyingglass",
                                               description: Text("换个关键词试试，或清空搜索查看全部词条。"))
                            .padding(.top, 32)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(searchResults) { hit in
                                Button {
                                    Haptics.tap()
                                    openedPageTarget = OpenedPage(vaultId: hit.vaultId, slug: hit.slug)
                                } label: {
                                    wikiSearchCard(hit)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                } else if pages.isEmpty {
                    ContentUnavailableView(
                        "知识库暂无词条",
                        systemImage: "books.vertical",
                        description: Text(canWrite ? "点击右上角 + 新建第一篇词条，或从对话中沉淀知识。" : "当前知识库还没有任何词条。")
                    )
                    .padding(.top, 36)
                } else {
                    VStack(spacing: 8) {
                        ForEach(pages) { page in
                            Button {
                                Haptics.tap()
                                openedPageTarget = OpenedPage(vaultId: selectedVaultId, slug: page.slug)
                            } label: {
                                wikiPageCard(page)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 32)
        }
        .refreshable {
            await loadVaultsAndContent(force: true)
        }
    }

    private func tagChip(title: String, count: Int?, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.select()
            action()
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(active ? Theme.onInkFill.opacity(0.8) : Theme.ink3)
                }
            }
            .foregroundStyle(active ? Theme.onInkFill : Theme.ink2)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(active ? Theme.inkFill : Theme.card, in: Capsule())
            .overlay(Capsule().stroke(active ? Color.clear : Theme.lineSubtle, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    private func wikiPageCard(_ page: WikiPageSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(page.title.isEmpty ? page.slug : page.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Format.relative(page.updatedAt))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.faint)
            }

            if !page.excerpt.isEmpty {
                Text(page.excerpt)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(2)
                    .lineSpacing(2)
            }

            HStack(spacing: 8) {
                if !page.tags.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(page.tags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Theme.ink3)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Theme.subtle, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: 4)
                if !page.links.isEmpty || page.backlinkCount > 0 {
                    HStack(spacing: 8) {
                        if !page.links.isEmpty {
                            Label("\(page.links.count)", systemImage: "arrow.up.right")
                        }
                        if page.backlinkCount > 0 {
                            Label("\(page.backlinkCount)", systemImage: "arrow.down.left")
                        }
                    }
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.ink3)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
    }

    private func wikiSearchCard(_ hit: WikiSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(hit.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(hit.vaultName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Theme.subtle, in: Capsule())
            }
            if !hit.snippet.isEmpty {
                Text(hit.snippet)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(3)
                    .lineSpacing(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
    }

    // MARK: - Raw Tab

    private var rawContent: some View {
        ScrollView {
            VStack(spacing: 8) {
                if loadingContent && rawItems.isEmpty {
                    HStack(spacing: 10) {
                        SquareSpinner(size: 16, tint: Theme.ink3)
                        Text("正在加载原稿…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if rawItems.isEmpty {
                    ContentUnavailableView(
                        "原稿收件箱为空",
                        systemImage: "tray",
                        description: Text(canWrite ? "可点右上角 + 录入会议纪要、摘录或草稿文本，供 Agent 整理进知识库。" : "当前知识库暂无原稿素材。")
                    )
                    .padding(.top, 36)
                } else {
                    ForEach(rawItems) { item in
                        Button {
                            Haptics.tap()
                            readingRaw = item
                        } label: {
                            HStack(spacing: 12) {
                                IconTile(systemName: "doc.plaintext", color: Theme.ink2, size: 36)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Theme.ink)
                                        .lineLimit(1)
                                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)) · \(Format.relative(item.updatedAt))")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.ink3)
                                }
                                Spacer()
                                Chevron()
                            }
                            .padding(13)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .refreshable {
            await loadVaultsAndContent(force: true)
        }
    }

    // MARK: - Loading

    private func loadVaultsAndContent(force: Bool) async {
        loadingVaults = vaults.isEmpty || force
        loadError = nil
        do {
            let resp = try await wiki.listVaults()
            guard !Task.isCancelled else { return }
            vaults = resp.vaults
            if !vaults.contains(where: { $0.id == selectedVaultId }), let first = vaults.first {
                selectedVaultId = first.id
            }
            loadingVaults = false
            await reloadActiveTab()
        } catch {
            guard !Task.isCancelled else { return }
            loadingVaults = false
            loadError = ManageClient.explain(error)
        }
    }

    private func reloadActiveTab() async {
        if mode == .pages {
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await runSearch()
            } else {
                await loadPages()
            }
        } else {
            await loadRaw()
        }
    }

    private func loadPages() async {
        loadingContent = true
        defer { loadingContent = false }
        do {
            let resp = try await wiki.listPages(vaultId: selectedVaultId, tag: selectedTag)
            guard !Task.isCancelled else { return }
            pages = resp.pages
            if let nextTags = resp.tags { tags = nextTags }
        } catch {
            if !Task.isCancelled { loadError = ManageClient.explain(error) }
        }
    }

    private func runSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = nil; return }
        loadingContent = true
        defer { loadingContent = false }
        do {
            let resp = try await wiki.search(query: q, vaultId: selectedVaultId, limit: 30)
            guard !Task.isCancelled else { return }
            searchResults = resp.results
        } catch {
            if !Task.isCancelled { client.model.showToast(icon: "exclamationmark.triangle", text: ManageClient.explain(error), isError: true) }
        }
    }

    private func loadRaw() async {
        loadingContent = true
        defer { loadingContent = false }
        do {
            let resp = try await wiki.listRaw(vaultId: selectedVaultId)
            guard !Task.isCancelled else { return }
            rawItems = resp.items
        } catch {
            if !Task.isCancelled { loadError = ManageClient.explain(error) }
        }
    }
}

// MARK: - Wiki Page Detail

struct WikiPageDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let wiki: WikiClient
    let vaultId: String
    let slug: String
    let canWrite: Bool
    let onChanged: () -> Void
    let onNavigate: (String) -> Void

    @State private var page: WikiPageDetail? = nil
    @State private var loading = true
    @State private var error: String? = nil
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var deleting = false

    var body: some View {
        Group {
            if loading && page == nil {
                VStack(spacing: 12) {
                    SquareSpinner(size: 20, tint: Theme.ink3)
                    Text("正在读取词条…").font(.system(size: 13.5)).foregroundStyle(Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error, page == nil {
                VStack(spacing: 12) {
                    IconTile(systemName: "doc.questionmark", color: Theme.attentionDot, size: 48)
                    Text(error).font(.system(size: 14)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).padding(.horizontal, 24)
                    if canWrite {
                        Button("创建「\(slug)」词条") { showEditor = true }
                            .buttonStyle(PillButtonStyle(solid: true))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(page.title)
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(Theme.ink)

                            HStack(spacing: 8) {
                                Text(page.slug)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Theme.ink3)
                                Text("·").foregroundStyle(Theme.faint)
                                Text("更新于 \(Format.relative(page.updatedAt))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.ink3)
                            }

                            if !page.tags.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(page.tags, id: \.self) { tag in
                                            Text("#\(tag)")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Theme.ink2)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Theme.subtle, in: Capsule())
                                        }
                                    }
                                }
                            }
                        }

                        Divider().overlay(Theme.lineSubtle)

                        MarkdownText(text: page.body)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !page.links.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("关联词条 (\(page.links.count))")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Theme.ink2)
                                FlowLinkChips(links: page.links) { targetSlug in
                                    Haptics.tap()
                                    onNavigate(targetSlug)
                                }
                            }
                            .padding(.top, 6)
                        }

                        if !page.backlinks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("反向引用 (\(page.backlinks.count))")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(Theme.ink2)
                                ForEach(page.backlinks, id: \.slug) { bl in
                                    Button {
                                        Haptics.tap()
                                        onNavigate(bl.slug)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack {
                                                Text(bl.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(Theme.ink)
                                                Spacer()
                                                Chevron()
                                            }
                                            if !bl.excerpt.isEmpty {
                                                Text(bl.excerpt)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(Theme.ink3)
                                                    .lineLimit(2)
                                            }
                                        }
                                        .padding(12)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.lineSubtle, lineWidth: 0.5))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.top, 4)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(page?.title ?? slug)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
            if canWrite, page != nil {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Haptics.tap()
                        showEditor = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel("编辑词条")

                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        if deleting {
                            SquareSpinner(size: 14, tint: Theme.danger)
                        } else {
                            Image(systemName: "trash")
                        }
                    }
                    .disabled(deleting)
                    .accessibilityLabel("删除词条")
                }
            }
        }
        .task(id: "\(vaultId)/\(slug)") {
            await load()
        }
        .sheet(isPresented: $showEditor) {
            WikiPageEditorSheet(wiki: wiki, vaultId: vaultId, existing: page, prefillSlug: page == nil ? slug : nil) { saved in
                showEditor = false
                page = saved
                error = nil
                onChanged()
            }
        }
        .confirmationDialog("确定删除词条「\(page?.title ?? slug)」？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除词条", role: .destructive) {
                Task { await deletePage() }
            }
        } message: {
            Text("删除后将从执行设备的知识库中移除该 Markdown 文件。")
        }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let resp = try await wiki.readPage(vaultId: vaultId, slug: slug)
            if !Task.isCancelled { page = resp.page }
        } catch {
            if !Task.isCancelled { self.error = ManageClient.explain(error) }
        }
    }

    private func deletePage() async {
        guard let page else { return }
        deleting = true
        defer { deleting = false }
        do {
            _ = try await wiki.deletePage(vaultId: vaultId, slug: page.slug, confirmed: true, expectedVersion: page.version)
            onChanged()
            dismiss()
        } catch {
            self.error = ManageClient.explain(error)
        }
    }
}

private struct FlowLinkChips: View {
    let links: [WikiLinkItem]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(links, id: \.slug) { item in
                    Button {
                        onTap(item.slug)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: item.exists ? "link" : "plus.circle.dashed")
                                .font(.system(size: 11, weight: .medium))
                            Text(item.label.isEmpty ? item.slug : item.label)
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(item.exists ? Theme.orange : Theme.ink3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            (item.exists ? Theme.attentionTint : Theme.subtle),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(item.exists ? Theme.attentionRing : Theme.lineSubtle, lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Create / Edit Page Sheet

struct WikiPageEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let wiki: WikiClient
    let vaultId: String
    let existing: WikiPageDetail?
    var prefillSlug: String? = nil
    let onSaved: (WikiPageDetail) -> Void

    @State private var title: String
    @State private var slug: String
    @State private var tagsText: String
    @State private var bodyText: String
    @State private var saving = false
    @State private var error: String? = nil

    init(wiki: WikiClient, vaultId: String, existing: WikiPageDetail?, prefillSlug: String? = nil, onSaved: @escaping (WikiPageDetail) -> Void) {
        self.wiki = wiki
        self.vaultId = vaultId
        self.existing = existing
        self.prefillSlug = prefillSlug
        self.onSaved = onSaved
        _title = State(initialValue: existing?.title ?? (prefillSlug ?? ""))
        _slug = State(initialValue: existing?.slug ?? (prefillSlug ?? ""))
        _tagsText = State(initialValue: existing?.tags.joined(separator: ", ") ?? "")
        _bodyText = State(initialValue: existing?.body ?? "")
    }

    private var canSave: Bool {
        !saving && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("标题（必填）", text: $title)
                    if existing == nil {
                        TextField("Slug（可选，留空自动生成）", text: $slug)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TextField("标签（逗号分隔，如 architecture, ios）", text: $tagsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("正文（支持 Markdown 与 [[双向链接]]）") {
                    TextEditor(text: $bodyText)
                        .font(.system(size: 14.5, design: .monospaced))
                        .frame(minHeight: 240)
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(Theme.dangerText).font(.footnote)
                    }
                }
            }
            .navigationTitle(existing == nil ? "新建词条" : "编辑词条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        SquareSpinner(size: 15, tint: Theme.ink2)
                    } else {
                        Button("保存") { Task { await save() } }
                            .disabled(!canSave)
                    }
                }
            }
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        let parsedTags = tagsText
            .split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanSlug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let resp = try await wiki.savePage(
                vaultId: vaultId,
                slug: existing?.slug ?? (cleanSlug.isEmpty ? nil : cleanSlug),
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                body: bodyText,
                tags: parsedTags,
                sources: existing?.sources,
                mode: existing == nil ? "create" : "update",
                expectedVersion: existing?.version
            )
            onSaved(resp.page)
        } catch {
            self.error = ManageClient.explain(error)
        }
    }
}

// MARK: - Raw Reader & Text-Only Ingest

struct WikiRawReaderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let wiki: WikiClient
    let vaultId: String
    let item: WikiRawItem

    @State private var data: WikiRawReadResp? = nil
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if let data {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if data.redacted == true {
                                StatusChip(text: "已自动脱敏敏感内容", tone: .attention, icon: "shield.lefthalf.filled")
                            }
                            Text(data.content)
                                .font(.system(size: 13.5, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(16)
                    }
                } else if let error {
                    ContentUnavailableView("无法读取原稿", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    SquareSpinner(size: 20, tint: Theme.ink3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                do {
                    data = try await wiki.readRaw(vaultId: vaultId, name: item.name)
                } catch {
                    self.error = ManageClient.explain(error)
                }
            }
        }
    }
}

struct WikiIngestRawSheet: View {
    @Environment(\.dismiss) private var dismiss
    let wiki: WikiClient
    let vaultId: String
    let onIngested: (WikiRawItem) -> Void

    @State private var name = ""
    @State private var content = ""
    @State private var saving = false
    @State private var error: String? = nil

    private var canSubmit: Bool {
        !saving && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("原稿文件名") {
                    TextField("例如 meeting-notes.md", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("原稿文本（仅传纯文本内容，不会访问本机或主机路径）") {
                    TextEditor(text: $content)
                        .font(.system(size: 14))
                        .frame(minHeight: 200)
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(Theme.dangerText).font(.footnote)
                    }
                }
            }
            .navigationTitle("录入原稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        SquareSpinner(size: 15, tint: Theme.ink2)
                    } else {
                        Button("保存") { Task { await submit() } }.disabled(!canSubmit)
                    }
                }
            }
        }
    }

    private func submit() async {
        saving = true
        error = nil
        defer { saving = false }
        do {
            let resp = try await wiki.ingestRaw(
                vaultId: vaultId,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                content: content
            )
            onIngested(resp.item)
        } catch {
            self.error = ManageClient.explain(error)
        }
    }
}
