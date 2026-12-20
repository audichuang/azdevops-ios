import SwiftUI
import AzDevOpsKit

struct PullRequestsScreen: View {
    enum Scope: String, CaseIterable, Identifiable { case reviewing = "待我審", mine = "我建立的", all = "全部"; var id: String { rawValue } }

    @Environment(Session.self) private var session
    @State private var scope: Scope = PRLaunchConfig.current.openPRId != nil ? .all : .reviewing
    @State private var status: PullRequestStatusFilter = .active
    @State private var search = ""
    @State private var state: Loadable<[PullRequest]> = .loading
    @State private var selection: PullRequest?
    @State private var detailPath = NavigationPath()

    var body: some View {
        NavigationSplitView {
            list
                .navigationTitle("Pull Requests")
                .searchable(text: $search, prompt: "標題、repo、分支")
                .toolbar { toolbar }
                .toolbar(removing: .sidebarToggle) // the sidebar-adaptable TabView already shows one
                .safeAreaInset(edge: .top) {
                    Picker("範圍", selection: $scope) { ForEach(Scope.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                        .padding(.horizontal).padding(.bottom, 6)
                }
        } detail: {
            NavigationStack(path: $detailPath) {
                if let selection { PullRequestDetailView(pullRequest: selection).id(selection.id) }
                else { ContentUnavailableView("選一個 Pull Request", systemImage: "arrow.triangle.pull") }
            }
        }
        .onChange(of: selection?.id) { _, _ in
            detailPath = NavigationPath()
        }
        .onAppear { consumePendingPullRequest() }
        .onChange(of: session.pendingPullRequest?.id) { _, _ in consumePendingPullRequest() }
        .task(id: TaskKey(scope: scope, status: status, projects: session.visibleProjects.map(\.id), me: session.myIdentityId, refreshToken: session.pullRequestsRefreshToken)) { await load() }
    }

    struct TaskKey: Equatable { let scope: Scope; let status: PullRequestStatusFilter; let projects: [String]; let me: String?; let refreshToken: Int }

    private func consumePendingPullRequest() {
        guard let pr = session.pendingPullRequest else { return }
        session.pendingPullRequest = nil
        if status != .active && status != .all { status = .active }
        if scope == .reviewing { scope = .all }
        selection = pr
    }

    @ViewBuilder private var list: some View {
        switch state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
        case let .loaded(prs):
            let shown = filtered(prs)
            List(selection: $selection) {
                ForEach(groups(shown), id: \.0) { repo, items in
                    Section(repo) {
                        ForEach(items) { pr in PullRequestRow(pr: pr, me: session.myIdentityId).tag(pr) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await load() }
            .overlay {
                if shown.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "沒有 Pull Request" : "找不到符合的 Pull Request", systemImage: "tray")
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("狀態", selection: $status) {
                    Text("進行中").tag(PullRequestStatusFilter.active)
                    Text("已完成").tag(PullRequestStatusFilter.completed)
                    Text("已放棄").tag(PullRequestStatusFilter.abandoned)
                    Text("全部").tag(PullRequestStatusFilter.all)
                }
            } label: { Label("狀態", systemImage: "line.3.horizontal.decrease") }
        }
    }

    private func filtered(_ prs: [PullRequest]) -> [PullRequest] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return prs }
        return prs.filter { [$0.title, $0.repository.name, $0.sourceBranch, $0.targetBranch, $0.createdBy.displayName, "!\($0.id)"].contains { $0.lowercased().contains(q) } }
    }

    private func groups(_ prs: [PullRequest]) -> [(String, [PullRequest])] {
        let projects = Set(prs.map(\.projectName)).count > 1
        let dict = Dictionary(grouping: prs) { projects ? "\($0.projectName) / \($0.repository.name)" : $0.repository.name }
        return dict.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
    }

    private func load() async {
        guard let client = session.client else { return }
        if state.value == nil { state = .loading }
        let me = session.myIdentityId
        // nil = one org-wide request; only fan out when the user filtered projects.
        let projects: [String?] = session.selectedProjectIds.isEmpty ? [nil] : session.visibleProjects.map(\.name)
        do {
            let lists = try await withThrowingTaskGroup(of: [PullRequest].self) { group in
                for p in projects {
                    group.addTask {
                        try await client.pullRequests(project: p, status: status,
                                                      creatorId: scope == .mine ? me : nil,
                                                      reviewerId: scope == .reviewing ? me : nil)
                    }
                }
                var all: [PullRequest] = []
                for try await list in group { all += list }
                return all
            }
            var seen = Set<String>()
            let unique = lists.filter { seen.insert("\($0.repository.id)/\($0.id)").inserted }
            let sorted = unique.sorted { $0.creationDate > $1.creationDate }
            state = .loaded(sorted)
            if let current = selection, let refreshed = sorted.first(where: { $0.id == current.id }) {
                selection = refreshed
            }
            // Screenshot/automation hook: -openPR <id>
            let args = ProcessInfo.processInfo.arguments
            if selection == nil, let i = args.firstIndex(of: "-openPR"), i + 1 < args.count, let id = Int(args[i + 1]) {
                selection = sorted.first { $0.id == id }
            }
        } catch {
            if !(error is CancellationError) { state = .failed(error) }
        }
    }
}

struct PullRequestRow: View {
    let pr: PullRequest
    let me: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(identity: pr.createdBy, size: 34)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(pr.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(pr.creationDate.relative).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text("!\(pr.id)").monospacedDigit()
                    Text("·")
                    Text(pr.sourceBranch).lineLimit(1)
                    Image(systemName: "arrow.right").font(.caption2)
                    Text(pr.targetBranch).lineLimit(1)
                }
                .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    if pr.isDraft == true { Pill(text: "草稿", systemImage: "pencil", tint: .secondary) }
                    if pr.mergeStatus == "conflicts" { Pill(text: "衝突", systemImage: "exclamationmark.triangle.fill", tint: .orange) }
                    if pr.autoCompleteSetBy != nil { Pill(text: "自動完成", systemImage: "bolt.fill", tint: .purple) }
                    if pr.status == "completed" { Pill(text: "已完成", systemImage: "checkmark", tint: .green) }
                    if pr.status == "abandoned" { Pill(text: "已放棄", systemImage: "xmark", tint: .secondary) }
                    Spacer()
                    reviewers
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var reviewers: some View {
        let rs = (pr.reviewers ?? []).filter { $0.isContainer != true }.prefix(4)
        return HStack(spacing: -6) { ForEach(Array(rs)) { ReviewerAvatar(reviewer: $0, size: 22) } }
    }
}
