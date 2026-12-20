import SwiftUI
import AzDevOpsKit

struct PullRequestsScreen: View {
    enum Scope: String, CaseIterable, Identifiable { case reviewing = "待我審", mine = "我建立的", all = "全部"; var id: String { rawValue } }

    /// iPad: the sidebar picks the scope. iPhone: nil, and a segmented control in the screen does.
    var fixedScope: Scope? = nil
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var pickedScope: Scope = PRLaunchConfig.current.openPRId != nil ? .all : .reviewing
    @State private var status: PullRequestStatusFilter = .active
    @State private var search = ""
    @State private var state: Loadable<[PullRequest]> = .loading
    @State private var pushedPR: PullRequest?
    @State private var openedLaunchPR = false

    private var scope: Scope { fixedScope ?? pickedScope }

    var body: some View {
        NavigationStack {
            Group { list }
                .navigationTitle(fixedScope?.rawValue ?? "Pull Requests")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $search, prompt: "標題、repo、分支")
                .toolbar { SettingsAvatarButton() }
                .toolbar { toolbar }
                .safeAreaInset(edge: .top) {
                    if fixedScope == nil {
                        Picker("範圍", selection: $pickedScope) { ForEach(Scope.allCases) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented)
                            .padding(.horizontal).padding(.bottom, 6)
                    }
                }
                .navigationDestination(item: $pushedPR) { PullRequestDetailView(pullRequest: $0).id($0.id) }
        }
        .task(id: router.pendingPullRequestToOpen?.id) {
            guard router.pendingPullRequestToOpen != nil else { return }
            if state.value != nil {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                consumePendingPullRequest()
            }
        }
        .onChange(of: router.latestPRMutation) { _, mutation in
            guard let mutation else { return }
            if case let .loaded(prs) = state {
                state = .loaded(Self.applying(mutation, to: prs, status: status, scope: scope, me: session.myIdentityId))
            }
            Task { await load() }
        }
        .task(id: TaskKey(scope: scope, status: status, projects: session.visibleProjects.map(\.id), me: session.myIdentityId, refreshToken: session.pullRequestsRefreshToken)) { await load() }
    }

    struct TaskKey: Equatable { let scope: Scope; let status: PullRequestStatusFilter; let projects: [String]; let me: String?; let refreshToken: Int }

    private func consumePendingPullRequest() {
        guard let pr = router.consumePendingPullRequest(for: fixedScope) else { return }
        let switchedStatus = pr.status == PullRequestStatusFilter.active.rawValue && status != .active && status != .all
        if switchedStatus { status = .active }
        if fixedScope == nil { pickedScope = .all }
        if !switchedStatus, case let .loaded(prs) = state {
            state = .loaded(Self.inserting(pr, into: prs, status: status))
        }
        if pushedPR?.id != pr.id {
            pushedPR = pr
        }
    }

    @ViewBuilder private var list: some View {
        switch state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
        case let .loaded(prs):
            let shown = filtered(prs)
            List {
                ForEach(groups(shown), id: \.0) { repo, items in
                    Section(repo) {
                        ForEach(items) { pr in
                            NavigationLink {
                                PullRequestDetailView(pullRequest: pr).id(pr.id)
                            } label: {
                                PullRequestRow(pr: pr, me: session.myIdentityId)
                            }
                            .contextMenu {
                                Button("複製來源分支名", systemImage: "doc.on.doc") { UIPasteboard.general.string = pr.sourceBranch }
                                Button("複製編號", systemImage: "number") { UIPasteboard.general.string = "!\(pr.id)" }
                            }
                            .hoverEffect(.highlight)
                        }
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

    nonisolated static func inserting(
        _ pr: PullRequest,
        into prs: [PullRequest],
        status: PullRequestStatusFilter
    ) -> [PullRequest] {
        guard status == .all || pr.status == status.rawValue else { return prs }
        guard !prs.contains(where: { $0.id == pr.id && $0.repository.id == pr.repository.id }) else { return prs }
        return ([pr] + prs).sorted { $0.creationDate > $1.creationDate }
    }

    nonisolated static func applying(
        _ mutation: PullRequestMutation,
        to prs: [PullRequest],
        status: PullRequestStatusFilter,
        scope: Scope,
        me: String?
    ) -> [PullRequest] {
        switch mutation.kind {
        case let .voted(prId, repositoryId, reviewerId, vote, reviewer):
            return prs.map { pr in
                guard pr.id == prId && pr.repository.id == repositoryId else { return pr }
                return pr.withVote(vote, for: reviewerId, reviewer: reviewer)
            }
        case let .updated(updated):
            var next = prs
            let samePR: (PullRequest) -> Bool = { $0.id == updated.id && $0.repository.id == updated.repository.id }
            let statusMatches = status == .all || updated.status == status.rawValue
            let scopeMatches: Bool = switch scope {
            case .all: true
            case .mine: me != nil && updated.createdBy.id == me
            case .reviewing: me != nil && (updated.reviewers ?? []).contains { $0.id == me }
            }
            if statusMatches && scopeMatches {
                if let idx = next.firstIndex(where: samePR) {
                    next[idx] = updated
                } else {
                    next.append(updated)
                    next.sort { $0.creationDate > $1.creationDate }
                }
            } else {
                next.removeAll(where: samePR)
            }
            return next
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
        let scope = scope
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
            if router.pendingPullRequestToOpen != nil {
                consumePendingPullRequest()
            }
            // Screenshot/automation hook: -openPR <id>
            let args = ProcessInfo.processInfo.arguments
            if pushedPR == nil, !openedLaunchPR, let i = args.firstIndex(of: "-openPR"), i + 1 < args.count, let id = Int(args[i + 1]),
               let pr = unique.first(where: { $0.id == id }) {
                openedLaunchPR = true
                pushedPR = pr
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
            Avatar(identity: pr.createdBy, size: Theme.Size.avatarRow)
            VStack(alignment: .leading, spacing: 4) {
                Text(pr.title)
                    .font(Theme.Font.rowTitle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text("!\(pr.id)").monospacedDigit().fixedSize()
                    Text("·").fixedSize()
                    Text(pr.sourceBranch).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "arrow.right").font(.caption2).fixedSize()
                    Text(pr.targetBranch).lineLimit(1).truncationMode(.middle)
                }
                .font(Theme.Font.rowMeta).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(pr.creationDate.relative)
                        .font(Theme.Font.rowCaption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if pr.isDraft == true { Pill(text: "草稿", systemImage: "pencil", tone: .neutral) }
                    if pr.mergeStatus == "conflicts" { Pill(text: "衝突", systemImage: "exclamationmark.triangle.fill", tone: .warning) }
                    if pr.autoCompleteSetBy != nil { Pill(text: "自動完成", systemImage: "bolt.fill", tone: .purple) }
                    if pr.status == "completed" { Pill(text: "已完成", systemImage: "checkmark", tone: .purple) }
                    if pr.status == "abandoned" { Pill(text: "已放棄", systemImage: "xmark", tone: .neutral) }
                    Spacer(minLength: 4)
                    reviewers
                }
            }
        }
        .padding(.vertical, 2)
        .frame(minHeight: Theme.Size.rowMinHeight)
        .accessibilityElement(children: .combine)
    }

    private var reviewers: some View {
        let rs = (pr.reviewers ?? []).filter { $0.isContainer != true }.prefix(4)
        return HStack(spacing: -6) { ForEach(Array(rs)) { ReviewerAvatar(reviewer: $0, size: Theme.Size.avatarStack) } }
    }
}
