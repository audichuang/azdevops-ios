import SwiftUI
import AzDevOpsKit

/// One repository section (files, branches or commits) for the iPad sidebar leaf. Folders, files and commits push in this column.
struct RepoScreen: View {
    enum CommitsRootState {
        case loading
        case failed(Error)
        case empty
        case ready(GitRef)
    }

    let repo: CodeRepository
    let section: RepoSection
    @Environment(Session.self) private var session
    @State private var browser: CodeBrowser?
    @State private var codePath: [CodeRoute] = []
    @State private var navPath = NavigationPath()

    static func commitsState(for browser: CodeBrowser) -> CommitsRootState {
        if let error = browser.error, !browser.loaded { return .failed(error) }
        if let ref = browser.current { return .ready(ref) }
        if browser.loaded { return .empty }
        return .loading
    }

    static func normalizedPath(_ routes: [CodeRoute], for section: RepoSection) -> [CodeRoute] {
        section == .files ? routes.filter { $0 != .folder("/") } : routes
    }

    private var pathBinding: Binding<[CodeRoute]> {
        Binding(
            get: { codePath },
            set: { newValue in
                let filtered = Self.normalizedPath(newValue, for: section)
                codePath = filtered
                navPath = NavigationPath(filtered)
            }
        )
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if let browser { root(browser) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .toolbar { SettingsAvatarButton() }
            .navigationDestination(for: CodeRoute.self) { route in
                if let browser { destination(route, browser) }
            }
        }
        .onChange(of: navPath.count) { _, newCount in
            if newCount < codePath.count {
                codePath = Array(codePath.prefix(newCount))
            }
        }
        .task(id: repo.id) { open() }
        .task(id: browser.map(ObjectIdentifier.init)) { await browser?.reload() }
    }

    @ViewBuilder private func root(_ browser: CodeBrowser) -> some View {
        switch section {
        case .files: FolderView(browser: browser, folder: browser.folder, wide: false, path: pathBinding).id(browser.repo.id)
        case .branches: BranchList(browser: browser, path: pathBinding, wide: false)
        case .commits:
            switch Self.commitsState(for: browser) {
            case let .failed(error):
                ErrorBanner(error: error) { Task { await browser.reload() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle("提交紀錄")
                    .navigationBarTitleDisplayMode(.inline)
            case let .ready(ref):
                CommitList(browser: browser, ref: ref).id(ref)
            case .empty:
                ContentUnavailableView("存放庫是空的", systemImage: "tray")
                    .navigationTitle("提交紀錄")
                    .navigationBarTitleDisplayMode(.inline)
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle("提交紀錄")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @ViewBuilder private func destination(_ route: CodeRoute, _ browser: CodeBrowser) -> some View {
        switch route {
        case let .folder(folder): FolderView(browser: browser, folder: folder, wide: false, path: pathBinding)
        case let .file(item):
            if let ref = browser.current { CodeFileView(browser: browser, ref: ref, item: item) }
        case .branches: BranchList(browser: browser, path: pathBinding, wide: false)
        case .commits:
            if let ref = browser.current { CommitList(browser: browser, ref: ref).id(ref) }
        case let .commit(id): CommitDetail(browser: browser, id: id)
        case let .diff(change): CommitDiff(browser: browser, change: change)
        }
    }

    private func open() {
        guard let client = session.client else { return }
        let args = ProcessInfo.processInfo.arguments
        let openPath = args.firstIndex(of: "-openRepo").flatMap { _ in args.firstIndex(of: "-openPath").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let model = CodeBrowser(repo: repo, client: client, openPath: section == .files ? openPath : nil)
        browser = model
        // The root already shows "/", so the stack starts below it.
        let initial = section == .files ? CodeFolder.ancestors(of: model.folder).dropFirst().map(CodeRoute.folder) : []
        codePath = initial
        navPath = NavigationPath(initial)
    }
}
