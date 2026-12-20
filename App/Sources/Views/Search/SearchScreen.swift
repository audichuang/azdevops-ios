import SwiftUI
import AzDevOpsKit

/// Global search, always across every project. Server-backed: work item titles (WIQL CONTAINS) and exact "#id" / "!id" lookups.
/// Filter-only over loaded data: pull requests (active and recent completed, up to 100 per list) and repositories.
struct SearchScreen: View {
    @Environment(Session.self) private var session
    @State private var query = ""
    @State private var pullRequests: [PullRequest] = []
    @State private var repositories: [CodeRepository] = []
    @State private var workItems: [WorkItem] = []
    @State private var styles: [String: WorkItemStyle] = [:]
    @State private var searching = false
    @State private var workError: String?
    @State private var path = NavigationPath()
    @State private var lookup: Lookup = .idle
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    enum Lookup: Equatable { case idle, loading(String), notFound(String), failed(String) }

    /// "!9" or "#2" typed in full: opened by exact lookup on submit instead of being filtered from loaded lists.
    enum Reference: Equatable {
        case pullRequest(Int), workItem(Int)

        init?(_ term: String) {
            let t = term.trimmingCharacters(in: .whitespaces)
            guard let first = t.first, "!#".contains(first), let id = Int(t.dropFirst().trimmingCharacters(in: .whitespaces)), id > 0 else { return nil }
            self = first == "!" ? .pullRequest(id) : .workItem(id)
        }

        var label: String {
            switch self {
            case let .pullRequest(id): "!\(id)"
            case let .workItem(id): "#\(id)"
            }
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if term.isEmpty {
                    ContentUnavailableView("搜尋專案內容", systemImage: "magnifyingglass",
                                           description: Text("用 !9 找 PR、用 #2 找工作項目，也可以輸入標題或存放庫名稱。搜尋範圍是全部專案。"))
                        .listRowBackground(Color.clear)
                } else {
                    lookupSection
                    if !matchedPRs.isEmpty {
                        Section("Pull Requests") {
                            ForEach(matchedPRs) { pr in
                                NavigationLink(value: pr) { RepoScoped(project: pr.projectName, repository: pr.repository.name) { PullRequestRow(pr: pr, me: session.myIdentityId) } }
                            }
                        }
                    }
                    if !workItems.isEmpty {
                        Section("工作項目") {
                            ForEach(workItems) { item in
                                NavigationLink(value: WorkItemRef(item)) { WorkItemRow(item: item, style: styles[item.project] ?? WorkItemStyle(), showsProject: true) }
                            }
                        }
                    }
                    if !matchedRepos.isEmpty {
                        Section("存放庫") {
                            ForEach(matchedRepos) { repo in
                                Button { openRepo(repo) } label: { HStack { Label(repo.name, systemImage: "books.vertical"); Spacer(); Text(repo.project.name).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }.contentShape(.rect) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    if let workError {
                        Section {
                            Label("工作項目搜尋失敗：\(workError)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.orangeOnTint)
                            Button("重試") { Task { await searchWork() } }
                        }
                    }
                    if matchedPRs.isEmpty && workItems.isEmpty && matchedRepos.isEmpty && !searching && lookup == .idle && workError == nil {
                        ContentUnavailableView.search(text: term).listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("搜尋 · 全部專案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SettingsAvatarButton() }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "標題、!PR、#工作項目、存放庫")
            .onSubmit(of: .search) { Task { await openExact() } }
            .navigationDestination(for: PullRequest.self) { PullRequestDetailView(pullRequest: $0).id($0.id) }
            .navigationDestination(for: WorkItemRef.self) { WorkItemLoaderView(ref: $0, onChanged: { updated in
                if let i = workItems.firstIndex(where: { $0.id == updated.id }) { workItems[i] = updated }
            }) }
        }
        .task { await loadLocal() }
        .task(id: term) { lookup = .idle; await searchWork() }
    }

    /// Hand the repo to the Code section (tab on iPhone, sidebar on iPad): a nested RepoScreen stack under this one crashed SwiftUI navigation.
    private func openRepo(_ repo: CodeRepository) {
        router.requestOpenRepository(repo, isRegular: sizeClass == .regular)
    }

    @ViewBuilder private var lookupSection: some View {
        switch lookup {
        case .idle: EmptyView()
        case let .loading(label): Section { HStack(spacing: 10) { ProgressView(); Text("正在查詢 \(label)…") } }
        case let .notFound(label): Section { Label("找不到 \(label)。確認編號，或你的帳號可能沒有權限。", systemImage: "questionmark.circle").foregroundStyle(.secondary) }
        case let .failed(message):
            Section {
                Label("查詢失敗：\(message)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.orangeOnTint)
                Button("重試") { Task { await openExact() } }
            }
        }
    }

    private var matchedPRs: [PullRequest] {
        guard !term.isEmpty else { return [] }
        if case let .pullRequest(id)? = Reference(term) { return pullRequests.filter { $0.id == id } }
        if term.hasPrefix("#") { return [] }
        let q = term.lowercased()
        return pullRequests.filter { [$0.title, $0.repository.name, $0.sourceBranch, $0.createdBy.displayName, "!\($0.id)"].contains { $0.lowercased().contains(q) } }
    }

    private var matchedRepos: [CodeRepository] {
        guard !term.isEmpty, !term.hasPrefix("#"), !term.hasPrefix("!") else { return [] }
        return repositories.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    private func loadLocal() async {
        guard let client = session.client else { return }
        async let prs = try? client.pullRequests(project: nil, status: .all)
        async let repos = try? client.repositories()
        pullRequests = await prs ?? []
        repositories = await repos ?? []
    }

    /// Submit on a full "!id" / "#id": open the exact item, even when it is not in the 100 PRs loaded above.
    private func openExact() async {
        guard let client = session.client, let reference = Reference(term) else { return }
        lookup = .loading(reference.label)
        do {
            switch reference {
            case let .pullRequest(id):
                let pr: PullRequest
                if let loaded = pullRequests.first(where: { $0.id == id }) { pr = loaded } else { pr = try await client.pullRequest(id: id) }
                lookup = .idle
                path.append(pr)
            case let .workItem(id):
                guard let item = try await client.workItems(ids: [id], fields: WorkItem.listFields).first else { lookup = .notFound(reference.label); return }
                lookup = .idle
                path.append(WorkItemRef(item))
            }
        } catch let error as APIError where error.statusCode == 404 {
            lookup = .notFound(reference.label)
        } catch {
            if !(error is CancellationError) { lookup = .failed(error.localizedDescription) }
        }
    }

    private func searchWork() async {
        guard let client = session.client, !term.isEmpty else { workItems = []; workError = nil; return }
        try? await Task.sleep(for: .milliseconds(300)) // debounce: a new keystroke cancels this task
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            var ids: [Int] = []
            if case let .workItem(id)? = Reference(term) { ids = [id] }
            else if !term.hasPrefix("!") {
                ids = try await client.wiql("SELECT [System.Id] FROM WorkItems WHERE [System.Title] CONTAINS \(wiqlLiteral(term)) ORDER BY [System.ChangedDate] DESC", project: nil, top: 50)
            }
            let items = try await client.workItems(ids: ids, fields: WorkItem.listFields)
            guard !Task.isCancelled else { return }
            styles = await StyleCache.styles(client, projects: Set(items.map(\.project)).filter { !$0.isEmpty })
            workItems = items
            workError = nil
        } catch {
            if !(error is CancellationError) { workItems = []; workError = error.localizedDescription }
        }
    }
}
