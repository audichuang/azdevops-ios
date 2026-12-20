import SwiftUI
import AzDevOpsKit

/// iPad (regular width): a single 2-column NavigationSplitView. The sidebar is a disclosure tree; each leaf fills the detail column,
/// which owns its own NavigationStack so tapping a row pushes the item there with a back button.
struct SidebarShell: View {
    enum RepoDetailState {
        case loading
        case failed(Error)
        case found(CodeRepository)
        case missing(empty: Bool)
    }

    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var repos: Loadable<[CodeRepository]> = .loading

    static func repoDetailState(id: String, repos: Loadable<[CodeRepository]>) -> RepoDetailState {
        switch repos {
        case .loading: .loading
        case let .failed(error): .failed(error)
        case let .loaded(all):
            if let repo = all.first(where: { $0.id == id }) { .found(repo) }
            else { .missing(empty: all.isEmpty) }
        }
    }

    var body: some View {
        @Bindable var router = router
        NavigationSplitView {
            SidebarView(repos: repos) { Task { await loadRepos() } }
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 340)
        } detail: {
            detail
                .id(router.selection)
        }
        .navigationSplitViewStyle(.balanced)
        .task(id: session.organization) { await loadRepos() }
        .task(id: session.projects.count) { resolveLaunchProject() }
        .onChange(of: router.selection) { _, new in
            if router.sidebarFileTree?.ownerSelection != new {
                router.sidebarFileTree = nil
            }
        }
    }

    @ViewBuilder private var detail: some View {
        @Bindable var router = router
        switch router.selection {
        case .inbox: InboxScreen()
        case let .pr(scope): PullRequestsScreen(fixedScope: scope)
        case let .work(mode): WorkScreen(fixed: mode)
        case let .repo(id, section):
            switch Self.repoDetailState(id: id, repos: repos) {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ErrorBanner(error: error) { Task { await loadRepos() } }
            case let .found(repo):
                RepoScreen(repo: repo, section: section)
            case let .missing(empty):
                ContentUnavailableView(empty ? "沒有存放庫" : "找不到存放庫", systemImage: "books.vertical")
            }
        case let .project(id):
            if let project = session.projects.first(where: { $0.id == id }) { ProjectScreen(project: project) }
            else { ContentUnavailableView("選一個專案", systemImage: "square.stack.3d.up") }
        case .search: SearchScreen()
        case nil: ContentUnavailableView("Bluedeck", systemImage: "arrow.triangle.pull")
        }
    }

    private func loadRepos() async {
        guard let client = session.client else { return }
        repos = .loading
        do {
            let all = try await client.repositories()
            guard !Task.isCancelled else { return }
            repos = .loaded(all)
            // Launch hooks (-tab code / -openRepo) name a repository before the list exists.
            if case .repo(let id, let section) = router.selection, id.isEmpty {
                let visible = CodeRepository.groups(all, projects: session.visibleProjects, search: "").flatMap(\.1)
                let pick = router.pendingRepoName.flatMap { name in visible.first { $0.name == name } } ?? visible.first
                if let pick { router.selection = .repo(pick.id, section); router.expanded.insert("repo-" + pick.id) }
            }
        } catch {
            if !Task.isCancelled && (error as? URLError)?.code != .cancelled {
                repos = .failed(error)
            }
        }
    }

    private func resolveLaunchProject() {
        guard case .project(let id) = router.selection, id.isEmpty else { return }
        let args = ProcessInfo.processInfo.arguments
        let name = args.firstIndex(of: "-openProject").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        if let project = session.projects.first(where: { $0.name == name }) ?? session.projects.first {
            router.selection = .project(project.id)
        }
    }
}

private struct SidebarView: View {
    let repos: Loadable<[CodeRepository]>
    let onRetryRepos: () -> Void
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router

    private func expanded(_ key: String) -> Binding<Bool> {
        Binding(get: { router.expanded.contains(key) },
                set: { if $0 { router.expanded.insert(key) } else { router.expanded.remove(key) } })
    }

    private var visibleRepos: [CodeRepository] {
        CodeRepository.groups(repos.value ?? [], projects: session.visibleProjects, search: "").flatMap(\.1)
    }

    var body: some View {
        @Bindable var router = router
        List(selection: $router.selection) {
            Label("收件匣", systemImage: "tray.full").tag(SidebarItem.inbox)
            inlineFileTree(for: .inbox)

            DisclosureGroup(isExpanded: expanded("pr")) {
                ForEach(PullRequestsScreen.Scope.allCases) { scope in
                    Label(scope.rawValue, systemImage: "line.3.horizontal.decrease.circle").tag(SidebarItem.pr(scope))
                    inlineFileTree(for: .pr(scope))
                }
            } label: { Label("Pull Requests", systemImage: "arrow.triangle.pull") }

            DisclosureGroup(isExpanded: expanded("work")) {
                ForEach(WorkMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.symbol).tag(SidebarItem.work(mode))
                }
            } label: { Label("工作", systemImage: "rectangle.split.3x1") }

            DisclosureGroup(isExpanded: expanded("code")) {
                switch repos {
                case .loading:
                    ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                case let .failed(error):
                    ErrorBanner(error: error, retry: onRetryRepos)
                case .loaded:
                    if visibleRepos.isEmpty { Text("沒有存放庫").foregroundStyle(.secondary) }
                    ForEach(visibleRepos) { repo in
                        DisclosureGroup(isExpanded: expanded("repo-" + repo.id)) {
                            ForEach(RepoSection.allCases) { section in
                                Label(section.rawValue, systemImage: section.symbol).tag(SidebarItem.repo(repo.id, section))
                                inlineFileTree(for: .repo(repo.id, section))
                            }
                        } label: { Label(repo.name, systemImage: "books.vertical") }
                    }
                }
            } label: { Label("程式碼", systemImage: "chevron.left.forwardslash.chevron.right") }

            DisclosureGroup(isExpanded: expanded("projects")) {
                // Switching the scope and reading a project's details are separate: the row switches, the (i) opens details.
                Button { session.selectedProjectIds = [] } label: {
                    HStack {
                        Label("全部專案", systemImage: "square.stack.3d.up.fill")
                        Spacer()
                        if session.selectedProjectIds.isEmpty { Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("目前範圍") }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                ForEach(session.projects) { project in
                    HStack {
                        Button { session.selectedProjectIds = [project.id] } label: {
                            HStack {
                                Label(project.name, systemImage: "folder")
                                Spacer(minLength: 4)
                                if session.selectedProjectIds == [project.id] { Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("目前範圍") }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Button { router.selection = .project(project.id) } label: { Image(systemName: "info.circle").frame(width: 36, height: 36).contentShape(.rect) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(project.name) 專案詳情")
                    }
                    .listRowBackground(router.selection == .project(project.id) ? Color.accentColor.opacity(0.18) : nil)
                    inlineFileTree(for: .project(project.id))
                }
            } label: { Label("專案 · \(session.currentProjectLabel)", systemImage: "square.stack.3d.up") }

            Label("搜尋", systemImage: "magnifyingglass").tag(SidebarItem.search)
            inlineFileTree(for: .search)
        }
        .listStyle(.sidebar)
        .navigationTitle("Bluedeck")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button { router.showSettings = true } label: {
                HStack(spacing: 10) {
                    Avatar(identity: session.meIdentity, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.profile?.displayName ?? "設定").font(.subheadline.weight(.semibold))
                        Text(session.organization ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "gearshape").foregroundStyle(.secondary)
                }
                .padding(12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .background(.bar)
        }
    }

    @ViewBuilder
    private func inlineFileTree(for item: SidebarItem) -> some View {
        if let active = router.sidebarFileTree, active.ownerSelection == item {
            SidebarInlineFileTree(active: active)
        }
    }
}

/// Renders the active PR or commit file tree directly inside the single fixed iPad sidebar under the current node.
private struct SidebarInlineFileTree: View {
    let active: SidebarFileTreeActive
    @State private var collapsedFolders: Set<String> = []

    var body: some View {
        switch active {
        case let .pullRequest(state):
            prTree(state)
        case let .commit(state):
            commitTree(state)
        }
    }

    @ViewBuilder
    private func prTree(_ state: PRSidebarFilesState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("!\(state.prId) · 變更檔案")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)

            PRFilesTreeHeader(model: state.model)
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .listRowSeparator(.hidden)

        if state.model.loadingChanges {
            ProgressView("載入變更中…")
                .font(.caption)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 8))
                .listRowSeparator(.hidden)
        } else if state.model.orderedFiles.isEmpty {
            Text("沒有檔案變更")
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 8))
                .listRowSeparator(.hidden)
        } else {
            let rows = PRFileTreeBuilder.visibleRows(
                from: state.model.fileTreeNodes,
                collapsedFolders: collapsedFolders,
                viewedPaths: state.model.viewedPaths
            )
            ForEach(rows) { row in
                Group {
                    switch row {
                    case let .folder(id, name, depth, fileCount, viewedCount, isCollapsed):
                        PRFolderRow(
                            name: name,
                            depth: depth,
                            indentStep: 8,
                            fileCount: fileCount,
                            viewedCount: viewedCount,
                            isCollapsed: isCollapsed
                        ) {
                            withAnimation(.snappy(duration: 0.18)) {
                                if isCollapsed { collapsedFolders.remove(id) }
                                else { collapsedFolders.insert(id) }
                            }
                        }
                    case let .file(change, depth):
                        ChangeFileRow(
                            change: change,
                            showFullPath: false,
                            depth: depth,
                            indentStep: 8,
                            isSelected: state.selectedFilePath == change.displayPath,
                            isViewed: state.model.isViewed(change.displayPath),
                            commentCount: state.model.commentCount(for: change),
                            onToggleViewed: { state.model.toggleViewed(change.displayPath) },
                            onSelect: { state.selectedFilePath = change.displayPath }
                        )
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder
    private func commitTree(_ state: CommitSidebarFilesState) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("提交 \(state.commitId.prefix(8)) · 檔案（\(state.changes.count)）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 8))
        .listRowSeparator(.hidden)

        if state.changes.isEmpty {
            Text("沒有檔案變更")
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 8))
                .listRowSeparator(.hidden)
        } else {
            ForEach(state.changes, id: \.self) { change in
                ChangeFileRow(
                    change: change,
                    showFullPath: true,
                    isSelected: state.selectedChange == change,
                    onSelect: { state.selectedChange = change }
                )
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowSeparator(.hidden)
            }
        }
    }
}
