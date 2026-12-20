import Foundation
import Observation
import AzDevOpsKit

@MainActor @Observable
final class CreatePullRequestModel {
    let repo: CodeRepository
    let sourceBranch: GitRef
    let availableTargets: [GitRef]
    private let client: AzureClient
    private let fallbackStats: BranchStats?

    var targetBranch: GitRef?
    var title: String
    var userEditedTitle = false
    var description = ""
    var isDraft = false

    var members: [IdentityRef] = []
    var loadingMembers = false
    var selectedReviewerIds: Set<String> = []

    var linkedWorkItems: [WorkItem] = []
    var workItemQuery = ""
    var addingWorkItem = false
    var workItemError: String?

    var loadingComparison = false
    var comparisonError: String?
    var existingPR: PullRequest?
    var commitsAhead: [GitCommit] = []
    var diffSummary: BranchDiffSummary?

    var saving = false
    var submitError: String?
    var needsVerificationBeforeRetry = false
    var verifying = false
    var toastMessage: String?

    private var comparisonGen = 0

    init(
        repo: CodeRepository,
        sourceBranch: GitRef,
        branches: [GitRef],
        stats: BranchStats?,
        client: AzureClient
    ) {
        self.repo = repo
        self.sourceBranch = sourceBranch
        self.fallbackStats = stats
        self.client = client

        let targets = branches.filter { $0.name != sourceBranch.name }
        self.availableTargets = targets
        self.targetBranch = targets.first { $0.name == repo.defaultBranch } ?? targets.first
        self.title = Self.suggestedTitle(
            sourceBranch: sourceBranch.shortName,
            commitsAhead: [],
            fallbackAheadCount: stats?.aheadCount,
            fallbackCommitSubject: stats?.commit.subject
        )
    }

    /// Prefills from the last commit subject when ahead by exactly one commit; otherwise uses the branch short name.
    static func suggestedTitle(
        sourceBranch: String,
        commitsAhead: [GitCommit],
        fallbackAheadCount: Int? = nil,
        fallbackCommitSubject: String? = nil
    ) -> String {
        let shortName = String(sourceBranch.trimmingPrefix("refs/heads/"))
        if commitsAhead.count == 1,
           let raw = commitsAhead[0].comment,
           let firstLine = raw.split(whereSeparator: \.isNewline).first.map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) }),
           !firstLine.isEmpty {
            return firstLine
        }
        if commitsAhead.isEmpty,
           fallbackAheadCount == 1,
           let subject = fallbackCommitSubject?.trimmingCharacters(in: .whitespacesAndNewlines),
           !subject.isEmpty,
           subject != "無提交訊息" {
            return subject
        }
        return shortName
    }

    var selectedReviewers: [IdentityRef] {
        members.filter { selectedReviewerIds.contains($0.id) }
    }

    var canSubmit: Bool {
        !saving
            && !verifying
            && !addingWorkItem
            && !needsVerificationBeforeRetry
            && existingPR == nil
            && targetBranch != nil
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasUnsavedInput: Bool {
        userEditedTitle
            || !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedReviewerIds.isEmpty
            || !linkedWorkItems.isEmpty
    }

    func updateTitleFromUser(_ value: String) {
        title = value
        userEditedTitle = true
        submitError = nil
    }

    func toggleReviewer(_ id: String) {
        if !selectedReviewerIds.insert(id).inserted {
            selectedReviewerIds.remove(id)
        }
    }

    func loadMembers() async {
        guard members.isEmpty, !loadingMembers else { return }
        loadingMembers = true
        defer { loadingMembers = false }
        if let fetched = try? await client.projectMembers(project: repo.project.name), !Task.isCancelled {
            members = fetched
        }
    }

    func loadComparison() async {
        comparisonGen += 1
        let gen = comparisonGen
        guard let target = targetBranch else {
            existingPR = nil
            commitsAhead = []
            diffSummary = nil
            loadingComparison = false
            return
        }

        loadingComparison = true
        comparisonError = nil
        existingPR = nil
        submitError = nil
        needsVerificationBeforeRetry = false
        defer { if comparisonGen == gen { loadingComparison = false } }

        async let existingTask: Result<[PullRequest], Error> = {
            do { return .success(try await client.activePullRequests(repository: repo.id, sourceRef: sourceBranch.name, targetRef: target.name)) }
            catch { return .failure(error) }
        }()
        async let commitsTask: Result<[GitCommit], Error> = {
            do { return .success(try await client.commitsAhead(repository: repo.id, sourceBranch: sourceBranch.shortName, targetBranch: target.shortName)) }
            catch { return .failure(error) }
        }()
        async let diffTask: Result<BranchDiffSummary, Error> = {
            do { return .success(try await client.branchDiffSummary(repository: repo.id, baseBranch: target.shortName, targetBranch: sourceBranch.shortName)) }
            catch { return .failure(error) }
        }()

        let (existingResult, commitsResult, diffResult) = await (existingTask, commitsTask, diffTask)
        guard !Task.isCancelled, comparisonGen == gen else { return }

        if case let .success(active) = existingResult {
            existingPR = active.first {
                $0.sourceRefName.caseInsensitiveCompare(sourceBranch.name) == .orderedSame
                    && $0.targetRefName.caseInsensitiveCompare(target.name) == .orderedSame
            } ?? active.first
        }

        switch commitsResult {
        case let .success(commits):
            commitsAhead = commits
            if !userEditedTitle {
                title = Self.suggestedTitle(sourceBranch: sourceBranch.shortName, commitsAhead: commits)
            }
        case let .failure(error):
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                commitsAhead = []
                comparisonError = error.localizedDescription
            }
        }

        switch diffResult {
        case let .success(summary):
            diffSummary = summary
        case let .failure(error):
            diffSummary = nil
            if comparisonError == nil && !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                comparisonError = error.localizedDescription
            }
        }
    }

    func addWorkItem() async {
        guard !addingWorkItem else { return }
        workItemError = nil
        let raw = workItemQuery.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("#")
        guard let id = Int(raw), id > 0 else {
            workItemError = "請輸入有效的工作項目編號。"
            return
        }
        if linkedWorkItems.contains(where: { $0.id == id }) {
            workItemError = "工作項目 #\(id) 已在清單中。"
            return
        }
        addingWorkItem = true
        defer { addingWorkItem = false }
        do {
            let item = try await client.workItem(id)
            if !linkedWorkItems.contains(where: { $0.id == item.id }) {
                linkedWorkItems.append(item)
            }
            workItemQuery = ""
        } catch let e as APIError where e.statusCode == 404 {
            workItemError = "找不到工作項目 #\(id)。"
        } catch {
            workItemError = error.localizedDescription
        }
    }

    func removeWorkItem(_ id: Int) {
        linkedWorkItems.removeAll { $0.id == id }
    }

    func submit(isDemo: Bool) async -> PullRequest? {
        if isDemo || client.organization == DemoTransport.organization {
            toastMessage = "示範模式不會建立"
            return nil
        }
        guard canSubmit, let target = targetBranch else { return nil }
        saving = true
        submitError = nil
        defer { saving = false }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created = try await client.createPullRequest(
                repository: repo.id,
                sourceRef: sourceBranch.name,
                targetRef: target.name,
                title: trimmedTitle,
                description: trimmedDescription.isEmpty ? nil : trimmedDescription,
                isDraft: isDraft,
                reviewerIds: selectedReviewers.map(\.id),
                workItemIds: linkedWorkItems.map(\.id)
            )
            return created
        } catch {
            if Self.isUnknownOutcome(error) || (error as? APIError)?.statusCode == 409 {
                await requeryActivePR(target: target, originalError: error)
            } else {
                submitError = error.localizedDescription
            }
            return nil
        }
    }

    func verifyAfterUnknownResult() async {
        guard let target = targetBranch else { return }
        verifying = true
        defer { verifying = false }
        do {
            let active = try await client.activePullRequests(repository: repo.id, sourceRef: sourceBranch.name, targetRef: target.name)
            if let match = active.first {
                existingPR = match
                needsVerificationBeforeRetry = false
                submitError = nil
            } else {
                needsVerificationBeforeRetry = false
                submitError = nil
            }
        } catch {
            needsVerificationBeforeRetry = true
            submitError = "仍無法連線檢查現有 PR，請稍後再試。"
        }
    }

    private func requeryActivePR(target: GitRef, originalError: Error) async {
        do {
            let active = try await client.activePullRequests(repository: repo.id, sourceRef: sourceBranch.name, targetRef: target.name)
            if let match = active.first {
                existingPR = match
                needsVerificationBeforeRetry = false
                submitError = nil
            } else {
                needsVerificationBeforeRetry = false
                submitError = originalError.localizedDescription
            }
        } catch {
            needsVerificationBeforeRetry = true
            submitError = "無法確認伺服器是否已建立 PR，請檢查網路並先重新檢查再重試。"
        }
    }

    private static func isUnknownOutcome(_ error: Error) -> Bool {
        if error is URLError { return true }
        if case let APIError.http(status, _, _) = error {
            return status == 408 || (500...599).contains(status)
        }
        return false
    }
}
