import SwiftUI
import AzDevOpsKit

enum CodeRoute: Hashable {
    case folder(String), file(GitItem), branches, commits, commit(String), diff(ChangeEntry)
}

struct CodeFolder {
    let entries: [GitItem]
    let readme: GitItem?

    init(_ items: [GitItem]) {
        entries = items.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        readme = entries.first { !$0.isFolder && ["readme.md", "readme.markdown", "readme"].contains($0.name.lowercased()) }
    }

    static func ancestors(of folder: String) -> [String] {
        folder.split(separator: "/").reduce(into: ["/"]) { paths, part in
            let prefix = paths.count == 1 ? "" : paths.last!
            paths.append(prefix + "/" + part)
        }
    }

    static func parent(of path: String) -> String {
        "/" + path.split(separator: "/").dropLast().joined(separator: "/")
    }
}

extension GitCommit {
    var subject: String { comment?.split(whereSeparator: \.isNewline).first.map(String.init) ?? "無提交訊息" }
    var authorIdentity: IdentityRef {
        IdentityRef(id: "", displayName: author?.name ?? "未知作者", imageUrl: author?.imageUrl)
    }

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [comment, author?.name, author?.email, id].contains {
            $0?.localizedCaseInsensitiveContains(term) == true
        }
    }
}

extension CodeRepository {
    static func groups(_ repos: [CodeRepository], projects: [Project], search: String) -> [(Project, [CodeRepository])] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = repos.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.project.name.localizedCaseInsensitiveContains(query)
        }
        let byProject = Dictionary(grouping: visible, by: \.project.id)
        return projects.compactMap { project in
            guard let matches = byProject[project.id] else { return nil }
            return (project, matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }
    }
}

@MainActor @Observable
final class CodeBrowser {
    let repo: CodeRepository
    let client: AzureClient
    private(set) var branches: [GitRef] = []
    private(set) var tags: [GitRef] = []
    private(set) var stats: [String: BranchStats] = [:]
    private(set) var loaded = false
    private(set) var error: Error?
    private(set) var favorites: Set<String>
    private let favoritesKey: String
    private var generation = 0

    var selection: String?
    var folder = "/"
    var preview: GitItem?
    var requestedPath: String?

    init(repo: CodeRepository, client: AzureClient, openPath: String? = nil, openBranch: String? = nil) {
        self.repo = repo
        self.client = client
        favoritesKey = "code.favorites.\(client.organization).\(repo.id)"
        favorites = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        if let openBranch, !openBranch.isEmpty {
            selection = openBranch.hasPrefix("refs/") ? openBranch : "refs/heads/\(openBranch)"
        }
        if let openPath, openPath != "/" {
            let path = "/" + openPath.split(separator: "/").joined(separator: "/")
            requestedPath = path
            folder = CodeFolder.parent(of: path)
        }
    }

    var current: GitRef? {
        branches.first { $0.name == selection } ?? tags.first { $0.name == selection }
            ?? branches.first { $0.name == repo.defaultBranch } ?? branches.first ?? tags.first
    }

    func toggleFavorite(_ branch: String) {
        if !favorites.insert(branch).inserted { favorites.remove(branch) }
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }

    var orderedBranches: [GitRef] {
        branches.sorted {
            let left = favorites.contains($0.name), right = favorites.contains($1.name)
            if left != right { return left }
            if $0.name == repo.defaultBranch { return $1.name != repo.defaultBranch }
            if $1.name == repo.defaultBranch { return false }
            return $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
        }
    }

    /// keepingFolder: switching branch stays in the same relative folder (and keeps the preview, which the listing re-resolves by path).
    func choose(_ ref: GitRef, keepingFolder: Bool = false) {
        if !keepingFolder, ref != current || folder != "/" { preview = nil }
        selection = ref.name
        if !keepingFolder { folder = "/" }
        requestedPath = nil
    }

    func reload() async {
        generation += 1
        let request = generation
        do {
            async let heads = client.refs(repository: repo.id)
            async let labels = client.refs(repository: repo.id, tags: true)
            let result = try await (heads, labels)
            guard request == generation, !Task.isCancelled else { return }
            branches = result.0
            tags = result.1
            loaded = true
            error = nil
            if let selection, current?.name != selection, let fallback = current { choose(fallback) }
            if !branches.isEmpty {
                let rows = try await client.branchStats(repository: repo.id, relativeTo: repo.defaultName)
                guard request == generation, !Task.isCancelled else { return }
                stats = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })
            }
        } catch {
            if request == generation && !Task.isCancelled && (error as? URLError)?.code != .cancelled {
                self.error = error
            }
        }
    }
}

@MainActor @Observable
final class CommitHistory {
    private(set) var commits: [GitCommit] = []
    private(set) var loading = false
    private(set) var hasMore = true
    private(set) var error: Error?
    private var offset = 0
    private let pageSize: Int

    init(pageSize: Int = 30) { self.pageSize = pageSize }

    func load(_ client: AzureClient, repository: String, ref: GitRef, reset: Bool = false) async {
        guard !loading, reset || hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.commits(repository: repository, ref: ref, skip: reset ? 0 : offset, top: pageSize)
            try Task.checkCancellation()
            if reset { commits.removeAll(); offset = 0 }
            var seen = Set(commits.map(\.id))
            commits += page.filter { seen.insert($0.id).inserted }
            offset += page.count
            hasMore = page.count == pageSize
            error = nil
        } catch {
            if !Task.isCancelled && (error as? URLError)?.code != .cancelled { self.error = error }
        }
    }
}
