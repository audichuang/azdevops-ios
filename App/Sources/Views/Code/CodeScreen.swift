import SwiftUI
import AzDevOpsKit

struct CodeScreen: View {
    @Environment(Session.self) private var session
    @State private var repositories: Loadable<[CodeRepository]> = .loading
    @State private var refreshError: Error?
    @State private var search = ""
    @State private var browser: CodeBrowser?
    @State private var path: [CodeRoute] = []
    @State private var opened = false
    @Environment(AppRouter.self) private var router

    /// Folders and files always push; on iPad the sidebar replaces the repository list (see RepoScreen).
    private let wide = false
    private var projects: [Project] { session.visibleProjects }
    private var groups: [(Project, [CodeRepository])] {
        CodeRepository.groups(repositories.value ?? [], projects: projects, search: search)
    }

    var body: some View {
        NavigationStack(path: $path) {
            list.navigationDestination(for: CodeRoute.self) { route in
                if let browser { destination(route, browser) }
            }
        }
        .task(id: session.organization) { await load() }
        .task(id: browser.map(ObjectIdentifier.init)) { await browser?.reload() }
        .onChange(of: projects, initial: true) { _, _ in reconcile(projectScopeChanged: true) }
        .onChange(of: router.pendingRepoName) { _, _ in reconcile() }
        .onChange(of: router.pendingRepoId) { _, _ in reconcile() }
    }

    @ViewBuilder private func destination(_ route: CodeRoute, _ browser: CodeBrowser) -> some View {
        switch route {
        case let .folder(folder): FolderView(browser: browser, folder: folder, wide: false, path: $path)
        case let .file(item):
            if let ref = browser.current { CodeFileView(browser: browser, ref: ref, item: item) }
        case .branches: BranchList(browser: browser, path: $path, wide: wide)
        case .commits:
            if let ref = browser.current { CommitList(browser: browser, ref: ref).id(ref) }
        case let .commit(id): CommitDetail(browser: browser, id: id)
        case let .diff(change): CommitDiff(browser: browser, change: change)
        }
    }

    private var list: some View {
        List {
            if let error = refreshError {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(Theme.voteRejected)
            }
            ForEach(groups, id: \.0.id) { project, repos in
                Section(project.name) {
                    ForEach(repos) { repo in
                        Button { select(repo) } label: {
                            HStack {
                                RepositoryRow(repo: repo)
                                if wide && browser?.repo.id == repo.id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("程式碼")
        .toolbar { SettingsAvatarButton() }
        .searchable(text: $search, prompt: "存放庫或專案")
        .refreshable { await load() }
        .overlay {
            switch repositories {
            case .loading: ProgressView()
            case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
            case .loaded where groups.isEmpty:
                ContentUnavailableView(search.isEmpty ? "沒有存放庫" : "找不到存放庫", systemImage: "books.vertical")
            default: EmptyView()
            }
        }
    }

    private func load() async {
        guard let client = session.client else { return }
        do {
            let all = try await client.repositories()
            guard !Task.isCancelled else { return }
            refreshError = nil
            repositories = .loaded(all)
            reconcile()
        } catch {
            guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else { return }
            if repositories.value == nil { repositories = .failed(error) }
            else { refreshError = error }
        }
    }

    private func reconcile(projectScopeChanged: Bool = false) {
        guard let all = repositories.value else { return }
        let visible = CodeRepository.groups(all, projects: projects, search: "").flatMap(\.1)
        if projectScopeChanged, let browser, !visible.contains(where: { $0.id == browser.repo.id }) {
            self.browser = nil
            path = []
        }
        if let id = router.pendingRepoId {
            router.pendingRepoId = nil
            if let repo = all.first(where: { $0.id == id }) {
                opened = true
                select(repo)
                return
            }
        }
        if let name = router.pendingRepoName, let repo = visible.first(where: { $0.name == name }) {
            router.pendingRepoName = nil
            opened = true
            select(repo)
            return
        }
        guard browser == nil, !visible.isEmpty else { return }
        let args = ProcessInfo.processInfo.arguments
        func argument(_ key: String) -> String? {
            guard let index = args.firstIndex(of: key), index + 1 < args.count else { return nil }
            return args[index + 1]
        }
        if !opened, let name = argument("-openRepo"), let repo = visible.first(where: { $0.name == name }) {
            opened = true
            select(repo, openPath: argument("-openPath"), openBranch: argument("-openBranch"))
        } else if !opened, let branch = argument("-openBranch") {
            opened = true
            select(visible[0], openPath: argument("-openPath"), openBranch: branch)
        }
    }

    private func select(_ repo: CodeRepository, openPath: String? = nil, openBranch: String? = nil) {
        guard let client = session.client else { return }
        let model = CodeBrowser(repo: repo, client: client, openPath: openPath, openBranch: openBranch)
        browser = model
        path = CodeFolder.ancestors(of: model.folder).map(CodeRoute.folder)
    }
}

private struct RepositoryRow: View {
    let repo: CodeRepository
    @Environment(Session.self) private var session
    @State private var latestCommit: Date?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical.fill").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 5) {
                Text(repo.name).font(.headline)
                HStack(spacing: 5) {
                    if let branch = repo.defaultName {
                        Image(systemName: "arrow.triangle.branch")
                        Text(branch).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    }
                    if let bytes = repo.size { Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let date = repo.lastUpdateTime {
                    Text("更新於 \(date.relative)").font(.caption).foregroundStyle(.secondary)
                } else if let latestCommit {
                    Text("最新提交 · \(latestCommit.relative)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: repo) {
            // The project timestamp in the repositories response belongs to the whole project.
            guard repo.lastUpdateTime == nil, let client = session.client else { return }
            let last = try? await client.latestDefaultCommit(in: repo)
            if !Task.isCancelled { latestCommit = last?.committer?.date }
        }
    }
}
