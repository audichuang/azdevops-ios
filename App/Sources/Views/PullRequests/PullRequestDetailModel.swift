import Foundation
import Observation
import AzDevOpsKit

@MainActor @Observable
final class PullRequestDetailModel {
    struct CachedFilePair: Sendable, Equatable {
        let original: String
        let modified: String
    }

    var pr: PullRequest
    var policies: [PolicyEvaluation] = []
    var iterations: [Iteration] = []
    var changes: [ChangeEntry] = []
    var threads: [PRThread] = []
    var selectedComparison: IterationComparison?
    var loading = true
    var loadingChanges = false
    var error: Error?
    var actionError: String?
    var viewedPaths: Set<String> = []

    private let viewedStore: ViewedFilesStore
    private var organizationKey: String = ""
    private var fileContentCache: [String: CachedFilePair] = [:]

    init(pr: PullRequest, defaults: UserDefaults = .standard) {
        self.pr = pr
        self.viewedStore = ViewedFilesStore(defaults: defaults)
    }

    var discussion: [PRThread] {
        threads.filter { $0.isDeleted != true && $0.isDiscussion }.sorted { ($0.publishedDate ?? .distantPast) < ($1.publishedDate ?? .distantPast) }
    }
    var activeCommentCount: Int { discussion.filter { $0.threadStatus == .active || $0.threadStatus == .pending }.count }
    var latestIteration: Iteration? { iterations.max { $0.id < $1.id } }

    var comparisonOptions: [IterationComparison] {
        IterationComparison.options(for: iterations)
    }

    var activeComparison: IterationComparison? {
        selectedComparison ?? IterationComparison.defaultComparison(for: iterations)
    }

    var activeIterationId: Int {
        activeComparison?.targetIterationId ?? latestIteration?.id ?? 0
    }

    var fileTreeNodes: [PRFileTreeNode] {
        PRFileTreeBuilder.build(from: changes)
    }

    var orderedFiles: [ChangeEntry] {
        PRFileTreeBuilder.flattenFiles(from: fileTreeNodes)
    }

    var viewedFileCount: Int {
        orderedFiles.filter { viewedPaths.contains($0.displayPath) }.count
    }

    func commentCount(for change: ChangeEntry) -> Int {
        threads(for: change).count
    }

    func threads(for change: ChangeEntry) -> [PRThread] {
        let paths = Set([change.item.path, change.originalPath].compactMap { $0 })
        return discussion.filter { t in
            guard let fp = t.threadContext?.filePath else { return false }
            return paths.contains(fp)
        }
    }

    func isViewed(_ path: String) -> Bool {
        viewedPaths.contains(path)
    }

    func toggleViewed(_ path: String) {
        viewedPaths = viewedStore.toggleViewed(
            path: path,
            org: organizationKey,
            repoId: pr.repository.id,
            prId: pr.id,
            iterationId: activeIterationId
        )
    }

    func setViewed(_ viewed: Bool, path: String) {
        viewedPaths = viewedStore.setViewed(
            viewed,
            path: path,
            org: organizationKey,
            repoId: pr.repository.id,
            prId: pr.id,
            iterationId: activeIterationId
        )
    }

    private func reloadViewedState() {
        viewedPaths = viewedStore.viewedPaths(
            org: organizationKey,
            repoId: pr.repository.id,
            prId: pr.id,
            iterationId: activeIterationId
        )
    }

    /// Blocking policies not yet approved; "Require a merge strategy" only configures completion.
    var blockingPolicies: [PolicyEvaluation] {
        policies.filter { $0.configuration.isBlocking == true && $0.configuration.isEnabled != false && $0.configuration.isDeleted != true
            && $0.status != "approved" && $0.status != "notApplicable" && $0.configuration.type.id != PolicyEvaluation.mergeStrategyTypeId }
    }

    var allowedMergeStrategies: [MergeStrategy] {
        guard let s = policies.first(where: { $0.configuration.type.id == PolicyEvaluation.mergeStrategyTypeId && $0.configuration.isEnabled != false && $0.configuration.isDeleted != true })?.configuration.settings else {
            return MergeStrategy.allCases
        }
        var out: [MergeStrategy] = []
        if s["allowNoFastForward"] == .bool(true) { out.append(.noFastForward) }
        if s["allowSquash"] == .bool(true) { out.append(.squash) }
        if s["allowRebase"] == .bool(true) { out.append(.rebase) }
        if s["allowRebaseMerge"] == .bool(true) { out.append(.rebaseMerge) }
        return out.isEmpty ? MergeStrategy.allCases : out
    }

    func load(_ client: AzureClient) async {
        organizationKey = client.organization
        error = nil
        do {
            let current = pr
            async let fresh = client.pullRequest(project: current.repository.project?.id ?? current.projectName, id: current.id)
            async let pol = (try? client.policyEvaluations(current)) ?? []
            async let its = client.iterations(current)
            async let ths = client.threads(current)
            pr = try await fresh
            iterations = try await its
            threads = try await ths
            policies = await pol
            if let selected = selectedComparison, !comparisonOptions.contains(selected) {
                selectedComparison = nil
            }
            if let comp = activeComparison {
                changes = try await client.changes(pr, iteration: comp.targetIterationId, base: comp.baseIterationId)
            }
            reloadViewedState()
        } catch {
            if !(error is CancellationError) { self.error = error }
        }
        loading = false
    }

    func selectComparison(_ comparison: IterationComparison, client: AzureClient) async {
        guard comparison != activeComparison else { return }
        organizationKey = client.organization
        let defaultComp = IterationComparison.defaultComparison(for: iterations)
        selectedComparison = (comparison == defaultComp) ? nil : comparison
        loadingChanges = true
        defer { loadingChanges = false }
        do {
            changes = try await client.changes(pr, iteration: comparison.targetIterationId, base: comparison.baseIterationId)
            reloadViewedState()
        } catch {
            if !(error is CancellationError) {
                actionError = error.localizedDescription
            }
        }
    }

    func cachedFileContents(for change: ChangeEntry) -> CachedFilePair? {
        guard let comp = activeComparison else { return nil }
        return fileContentCache["\(comp.id)::\(change.displayPath)"]
    }

    func loadFileContents(for change: ChangeEntry, client: AzureClient) async throws -> CachedFilePair {
        guard let comp = activeComparison else {
            return CachedFilePair(original: "", modified: "")
        }
        let path = change.displayPath
        let cacheKey = "\(comp.id)::\(path)"
        if let cached = fileContentCache[cacheKey] {
            return cached
        }

        let project = pr.repository.project?.id ?? pr.projectName
        let repo = pr.repository.id
        let (oldCommit, newCommit) = comp.commitPair(in: iterations)

        let fetchNew = !change.isDelete
        let fetchOld = !change.isAdd
        let oldPath = change.originalPath ?? path

        async let newText: String? = fetchNew
            ? try await newCommit.asyncMap { try await client.fileText(repositoryId: repo, project: project, path: path, commit: $0) } ?? nil
            : nil
        async let oldText: String? = fetchOld
            ? try await oldCommit.asyncMap { try await client.fileText(repositoryId: repo, project: project, path: oldPath, commit: $0) } ?? nil
            : nil

        let (n, o) = try await (newText, oldText)
        let pair = CachedFilePair(original: o ?? "", modified: n ?? "")
        fileContentCache[cacheKey] = pair
        return pair
    }

    func perform(_ client: AzureClient, _ action: @escaping () async throws -> Void) async {
        actionError = nil
        if client.organization == DemoTransport.organization { actionError = "示範資料不會送出變更。"; return }
        do {
            try await action()
            await load(client)
        } catch let e as APIError where e.typeKey == "GitPullRequestStaleException" {
            await load(client)
            actionError = "Pull Request 已被別人更新，已重新整理，請再操作一次。"
        } catch {
            actionError = error.localizedDescription
        }
    }
}
