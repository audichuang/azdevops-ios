import Foundation
import Observation
import AzDevOpsKit

@MainActor @Observable
final class PullRequestDetailModel {
    enum CachedFileContent: Sendable, Equatable {
        case text(original: String, modified: String)
        case unavailable(TextFileCheck.UnavailabilityReason)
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
    var isPresentingReviewSheet = false
    var viewedPaths: Set<String> = []

    var shouldPresentActionErrorAlert: Bool {
        actionError != nil && !isPresentingReviewSheet
    }

    func beginReviewSheet() {
        isPresentingReviewSheet = true
        actionError = nil
    }

    func endReviewSheet() {
        actionError = nil
        isPresentingReviewSheet = false
    }

    private let viewedStore: ViewedFilesStore
    private var organizationKey: String = ""
    private var fileContentCache: [String: CachedFileContent] = [:]
    private var detailGen = 0
    private var changesGen = 0
    private var pendingComparison: IterationComparison?

    init(pr: PullRequest, defaults: UserDefaults = .standard) {
        self.pr = pr
        self.viewedStore = ViewedFilesStore(defaults: defaults)
    }

    func diffIdentity(for change: ChangeEntry) -> String {
        "\(activeComparison?.id ?? "0")::\(change.displayPath)::\(change.changeType)::\(change.originalPath ?? "")"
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

    var isLatestAllChangesComparison: Bool {
        guard let active = activeComparison,
              let latest = IterationComparison.defaultComparison(for: iterations) else {
            return false
        }
        return active == latest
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

    /// Inline threads shown in the diff viewer are limited to the default "latest all changes" comparison.
    func inlineThreads(for change: ChangeEntry) -> [PRThread] {
        isLatestAllChangesComparison ? threads(for: change) : []
    }

    func switchToLatestAllChanges(client: AzureClient) async {
        guard let latest = IterationComparison.defaultComparison(for: iterations) else { return }
        await selectComparison(latest, client: client)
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

    @discardableResult
    func load(_ client: AzureClient) async -> Bool {
        detailGen += 1
        let dGen = detailGen
        changesGen += 1
        let cGen = changesGen
        pendingComparison = nil
        organizationKey = client.organization
        error = nil
        defer {
            if detailGen == dGen {
                loading = false
            }
            if changesGen == cGen {
                loadingChanges = false
            }
        }
        let loadedPR: PullRequest
        let loadedIterations: [Iteration]
        let loadedThreads: [PRThread]
        let loadedPolicies: [PolicyEvaluation]
        do {
            let current = pr
            async let fresh = client.pullRequest(project: current.repository.project?.id ?? current.projectName, id: current.id)
            async let pol = (try? client.policyEvaluations(current)) ?? []
            async let its = client.iterations(current)
            async let ths = client.threads(current)
            loadedPR = try await fresh
            loadedIterations = try await its
            loadedThreads = try await ths
            loadedPolicies = await pol
        } catch {
            if !Task.isCancelled, detailGen == dGen, !(error is CancellationError) { self.error = error }
            return false
        }
        guard !Task.isCancelled, detailGen == dGen else { return false }

        pr = loadedPR
        iterations = loadedIterations
        threads = loadedThreads
        policies = loadedPolicies

        guard changesGen == cGen else { return true }

        let nextOptions = IterationComparison.options(for: loadedIterations)
        let nextSelected: IterationComparison?
        if let selected = selectedComparison, nextOptions.contains(selected) {
            nextSelected = selected
        } else {
            nextSelected = nil
        }
        let nextActive = nextSelected ?? IterationComparison.defaultComparison(for: loadedIterations)
        do {
            let loadedChanges: [ChangeEntry]
            if let comp = nextActive {
                loadedChanges = try await client.changes(loadedPR, iteration: comp.targetIterationId, base: comp.baseIterationId)
            } else {
                loadedChanges = []
            }
            guard !Task.isCancelled, changesGen == cGen else { return true }

            selectedComparison = nextSelected
            changes = loadedChanges
            loadingChanges = false
            reloadViewedState()
            return true
        } catch {
            if !Task.isCancelled, changesGen == cGen, !(error is CancellationError) { self.error = error }
            return true
        }
    }

    func selectComparison(_ comparison: IterationComparison, client: AzureClient) async {
        guard comparison != (pendingComparison ?? activeComparison) else { return }
        if comparison == activeComparison {
            changesGen += 1
            pendingComparison = nil
            loadingChanges = false
            return
        }
        changesGen += 1
        let cGen = changesGen
        pendingComparison = comparison
        organizationKey = client.organization
        loadingChanges = true
        defer {
            if changesGen == cGen {
                pendingComparison = nil
                loadingChanges = false
            }
        }
        do {
            let fetchedChanges = try await client.changes(pr, iteration: comparison.targetIterationId, base: comparison.baseIterationId)
            guard !Task.isCancelled, changesGen == cGen else { return }
            let defaultComp = IterationComparison.defaultComparison(for: iterations)
            selectedComparison = (comparison == defaultComp) ? nil : comparison
            changes = fetchedChanges
            reloadViewedState()
        } catch {
            if !Task.isCancelled, changesGen == cGen, !(error is CancellationError) {
                actionError = error.localizedDescription
            }
        }
    }

    private func fileCacheKey(comparison: IterationComparison, change: ChangeEntry) -> String {
        let commits = comparison.commitPair(in: iterations)
        return [
            comparison.id,
            commits.oldCommit ?? "",
            commits.newCommit ?? "",
            change.displayPath,
            change.changeType,
            change.originalPath ?? "",
            change.item.objectId ?? "",
            change.item.originalObjectId ?? "",
        ].joined(separator: "::")
    }

    func fileWebURL(for change: ChangeEntry, base: URL) -> URL {
        let prURL = base
            .appending(path: pr.projectName)
            .appending(path: "_git")
            .appending(path: pr.repository.name)
            .appending(path: "pullrequest/\(pr.id)")
        var comps = URLComponents(url: prURL, resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "_a", value: "files"),
            URLQueryItem(name: "path", value: change.displayPath),
        ]
        return comps?.url ?? prURL
    }

    func cachedFileContents(for change: ChangeEntry) -> CachedFileContent? {
        guard let comp = activeComparison, changes.contains(change) else { return nil }
        return fileContentCache[fileCacheKey(comparison: comp, change: change)]
    }

    func loadFileContents(for change: ChangeEntry, client: AzureClient) async throws -> CachedFileContent {
        guard let comp = activeComparison else {
            return .text(original: "", modified: "")
        }
        guard changes.contains(change) else {
            throw CancellationError()
        }
        let cacheKey = fileCacheKey(comparison: comp, change: change)
        if let cached = fileContentCache[cacheKey] {
            return cached
        }

        let project = pr.repository.project?.id ?? pr.projectName
        let repo = pr.repository.id
        let (oldCommit, newCommit) = comp.commitPair(in: iterations)

        let path = change.displayPath
        let fetchNew = !change.isDelete
        let fetchOld = !change.isAdd
        let oldPath = change.originalPath ?? path

        async let newDecoded: TextFileCheck.DecodedText? = fetchNew
            ? try await newCommit.asyncMap { try await client.fileContent(repositoryId: repo, project: project, path: path, commit: $0) } ?? nil
            : nil
        async let oldDecoded: TextFileCheck.DecodedText? = fetchOld
            ? try await oldCommit.asyncMap { try await client.fileContent(repositoryId: repo, project: project, path: oldPath, commit: $0) } ?? nil
            : nil

        let (n, o) = try await (newDecoded, oldDecoded)
        let content: CachedFileContent
        switch (o, n) {
        case let (.unavailable(r1), .unavailable(r2)):
            if case .tooLarge = r1 { content = .unavailable(r1) }
            else if case .tooLarge = r2 { content = .unavailable(r2) }
            else { content = .unavailable(r2.byteSize >= r1.byteSize ? r2 : r1) }
        case let (.unavailable(reason), _), let (_, .unavailable(reason)):
            content = .unavailable(reason)
        default:
            let oldText: String = if case let .text(s)? = o { s } else { "" }
            let newText: String = if case let .text(s)? = n { s } else { "" }
            content = .text(original: oldText, modified: newText)
        }
        guard !Task.isCancelled && activeComparison == comp && changes.contains(change) else {
            throw CancellationError()
        }
        fileContentCache[cacheKey] = content
        return content
    }

    @discardableResult
    func vote(
        _ vote: Vote,
        reviewerId: String,
        client: AzureClient,
        onMutation: (PullRequestMutation.Kind) -> Void
    ) async -> Bool {
        actionError = nil
        if client.organization == DemoTransport.organization {
            actionError = "示範資料不會送出變更。"
            return false
        }
        let prId = pr.id
        let repoId = pr.repository.id
        let voted: Reviewer
        do {
            voted = try await client.vote(pr, reviewerId: reviewerId, vote: vote)
        } catch let e as APIError where e.typeKey == "GitPullRequestStaleException" {
            await load(client)
            actionError = "Pull Request 已被別人更新，已重新整理，請再操作一次。"
            return false
        } catch {
            actionError = error.localizedDescription
            return false
        }
        pr = pr.withVote(vote, for: reviewerId, reviewer: voted)
        onMutation(.voted(prId: prId, repositoryId: repoId, reviewerId: reviewerId, vote: vote, reviewer: voted))
        if await load(client) {
            onMutation(.updated(pr))
        }
        return true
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

    @discardableResult
    func performPRUpdate(_ client: AzureClient, _ action: @escaping () async throws -> PullRequest, onImmediateUpdate: ((PullRequest) -> Void)? = nil) async -> PullRequest? {
        actionError = nil
        if client.organization == DemoTransport.organization { actionError = "示範資料不會送出變更。"; return nil }
        do {
            let updated = try await action()
            self.pr = updated
            onImmediateUpdate?(updated)
            await load(client)
            return self.pr
        } catch let e as APIError where e.typeKey == "GitPullRequestStaleException" {
            await load(client)
            actionError = "Pull Request 已被別人更新，已重新整理，請再操作一次。"
            return nil
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }
}
