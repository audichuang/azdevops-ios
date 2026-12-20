import SwiftUI
import AzDevOpsKit

/// One repository section (files, branches or commits) for the iPad sidebar leaf. Folders, files and commits push in this column.
struct RepoScreen: View {
    let repo: CodeRepository
    let section: RepoSection
    @Environment(Session.self) private var session
    @State private var browser: CodeBrowser?
    @State private var path: [CodeRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let browser { root(browser) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .toolbar { SettingsAvatarButton() }
            .navigationDestination(for: CodeRoute.self) { route in
                if let browser { destination(route, browser) }
            }
        }
        .task(id: repo.id) { open() }
        .task(id: browser.map(ObjectIdentifier.init)) { await browser?.reload() }
    }

    @ViewBuilder private func root(_ browser: CodeBrowser) -> some View {
        switch section {
        case .files: FolderView(browser: browser, folder: browser.folder, wide: false, path: $path).id(browser.repo.id)
        case .branches: BranchList(browser: browser, path: $path, wide: false)
        case .commits:
            if let ref = browser.current { CommitList(browser: browser, ref: ref).id(ref) }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }

    @ViewBuilder private func destination(_ route: CodeRoute, _ browser: CodeBrowser) -> some View {
        switch route {
        case let .folder(folder): FolderView(browser: browser, folder: folder, wide: false, path: $path)
        case let .file(item):
            if let ref = browser.current { CodeFileView(browser: browser, ref: ref, item: item) }
        case .branches: BranchList(browser: browser, path: $path, wide: false)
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
        path = section == .files ? CodeFolder.ancestors(of: model.folder).dropFirst().map(CodeRoute.folder) : []
    }
}
