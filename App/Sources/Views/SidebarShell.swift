import SwiftUI
import AzDevOpsKit

/// iPad (regular width): a single 2-column NavigationSplitView. The sidebar is a disclosure tree; each leaf fills the detail column,
/// which owns its own NavigationStack so tapping a row pushes the item there with a back button.
struct SidebarShell: View {
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var repos: [CodeRepository] = []

    var body: some View {
        @Bindable var router = router
        NavigationSplitView {
            SidebarView(repos: repos)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 340)
        } detail: {
            detail
                .id(router.selection)
        }
        .navigationSplitViewStyle(.balanced)
        .task(id: session.organization) { await loadRepos() }
        .task(id: session.projects.count) { resolveLaunchProject() }
        .onChange(of: router.selection) { _, new in
            if case let .project(id) = new, !id.isEmpty { session.selectedProjectIds = [id] }
        }
    }

    @ViewBuilder private var detail: some View {
        @Bindable var router = router
        switch router.selection {
        case .inbox: InboxScreen()
        case let .pr(scope): PullRequestsScreen(fixedScope: scope)
        case let .work(mode): WorkScreen(fixed: mode)
        case let .repo(id, section):
            if let repo = repos.first(where: { $0.id == id }) { RepoScreen(repo: repo, section: section) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        case let .project(id):
            if let project = session.projects.first(where: { $0.id == id }) { ProjectScreen(project: project) }
            else { ContentUnavailableView("選一個專案", systemImage: "square.stack.3d.up") }
        case .search: SearchScreen()
        case nil: ContentUnavailableView("Bluedeck", systemImage: "arrow.triangle.pull")
        }
    }

    private func loadRepos() async {
        guard let client = session.client, let all = try? await client.repositories() else { return }
        repos = all
        // Launch hooks (-tab code / -openRepo) name a repository before the list exists.
        if case .repo(let id, let section) = router.selection, id.isEmpty {
            let visible = CodeRepository.groups(all, projects: session.visibleProjects, search: "").flatMap(\.1)
            let pick = router.pendingRepoName.flatMap { name in visible.first { $0.name == name } } ?? visible.first
            if let pick { router.selection = .repo(pick.id, section); router.expanded.insert("repo-" + pick.id) }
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
    let repos: [CodeRepository]
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router

    private func expanded(_ key: String) -> Binding<Bool> {
        Binding(get: { router.expanded.contains(key) },
                set: { if $0 { router.expanded.insert(key) } else { router.expanded.remove(key) } })
    }

    private var visibleRepos: [CodeRepository] {
        CodeRepository.groups(repos, projects: session.visibleProjects, search: "").flatMap(\.1)
    }

    var body: some View {
        @Bindable var router = router
        List(selection: $router.selection) {
            Label("收件匣", systemImage: "tray.full").tag(SidebarItem.inbox)

            DisclosureGroup(isExpanded: expanded("pr")) {
                ForEach(PullRequestsScreen.Scope.allCases) { scope in
                    Label(scope.rawValue, systemImage: "line.3.horizontal.decrease.circle").tag(SidebarItem.pr(scope))
                }
            } label: { Label("Pull Requests", systemImage: "arrow.triangle.pull") }

            DisclosureGroup(isExpanded: expanded("work")) {
                ForEach(WorkMode.allCases) { mode in
                    Label(mode.rawValue, systemImage: mode.symbol).tag(SidebarItem.work(mode))
                }
            } label: { Label("工作", systemImage: "rectangle.split.3x1") }

            DisclosureGroup(isExpanded: expanded("code")) {
                if visibleRepos.isEmpty { Text("沒有存放庫").foregroundStyle(.secondary) }
                ForEach(visibleRepos) { repo in
                    DisclosureGroup(isExpanded: expanded("repo-" + repo.id)) {
                        ForEach(RepoSection.allCases) { section in
                            Label(section.rawValue, systemImage: section.symbol).tag(SidebarItem.repo(repo.id, section))
                        }
                    } label: { Label(repo.name, systemImage: "books.vertical") }
                }
            } label: { Label("程式碼", systemImage: "chevron.left.forwardslash.chevron.right") }

            DisclosureGroup(isExpanded: expanded("projects")) {
                ForEach(session.projects) { project in
                    Label(project.name, systemImage: "folder").tag(SidebarItem.project(project.id))
                }
            } label: { Label("專案", systemImage: "square.stack.3d.up") }

            Label("搜尋", systemImage: "magnifyingglass").tag(SidebarItem.search)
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
}
