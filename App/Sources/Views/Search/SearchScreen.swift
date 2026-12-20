import SwiftUI
import AzDevOpsKit

/// Global search. Server-backed: work item titles (WIQL CONTAINS) and "#id" / "!id" jumps.
/// Filter-only over loaded data: pull requests (active and recent completed, up to 100 per list) and repositories.
struct SearchScreen: View {
    @Environment(Session.self) private var session
    @State private var query = ""
    @State private var pullRequests: [PullRequest] = []
    @State private var repositories: [CodeRepository] = []
    @State private var workItems: [WorkItem] = []
    @State private var styles: [String: WorkItemStyle] = [:]
    @State private var searching = false

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            List {
                if term.isEmpty {
                    ContentUnavailableView("搜尋 Pull Request、工作項目與存放庫", systemImage: "magnifyingglass",
                                           description: Text("輸入 !87 直接開 PR 87，輸入 #1402 直接開工作項目 1402。"))
                        .listRowBackground(Color.clear)
                } else {
                    if !matchedPRs.isEmpty {
                        Section("Pull Requests") { ForEach(matchedPRs) { pr in NavigationLink(value: pr) { PullRequestRow(pr: pr, me: session.myIdentityId) } } }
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
                                Label(repo.name, systemImage: "books.vertical").badge(repo.project.name)
                            }
                        }
                    }
                    if matchedPRs.isEmpty && workItems.isEmpty && matchedRepos.isEmpty && !searching {
                        ContentUnavailableView.search(text: term).listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("搜尋")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SettingsAvatarButton() }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "標題、!PR、#工作項目、存放庫")
            .navigationDestination(for: PullRequest.self) { PullRequestDetailView(pullRequest: $0).id($0.id) }
            .navigationDestination(for: WorkItemRef.self) { WorkItemLoaderView(ref: $0) }
        }
        .task { await loadLocal() }
        .task(id: term) { await searchWork() }
    }

    private var matchedPRs: [PullRequest] {
        guard !term.isEmpty else { return [] }
        if term.hasPrefix("!"), let id = Int(term.dropFirst()) { return pullRequests.filter { $0.id == id } }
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

    private func searchWork() async {
        guard let client = session.client, !term.isEmpty else { workItems = []; return }
        try? await Task.sleep(for: .milliseconds(300)) // debounce: a new keystroke cancels this task
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            var ids: [Int] = []
            if term.hasPrefix("#"), let id = Int(term.dropFirst()) { ids = [id] }
            else if !term.hasPrefix("!") {
                ids = try await client.wiql("SELECT [System.Id] FROM WorkItems WHERE [System.Title] CONTAINS \(wiqlLiteral(term)) ORDER BY [System.ChangedDate] DESC", project: nil, top: 50)
            }
            let items = try await client.workItems(ids: ids, fields: WorkItem.listFields)
            guard !Task.isCancelled else { return }
            styles = await StyleCache.styles(client, projects: Set(items.map(\.project)).filter { !$0.isEmpty })
            workItems = items
        } catch {
            if !(error is CancellationError) { workItems = [] }
        }
    }
}
