import Foundation

extension AzureClient {
    static func fullBranchRef(_ ref: String) -> String {
        ref.hasPrefix("refs/") ? ref : "refs/heads/\(ref)"
    }

    /// Creates a pull request (normal or draft) in a repository.
    @discardableResult
    public func createPullRequest(
        repository: String,
        sourceRef: String,
        targetRef: String,
        title: String,
        description: String? = nil,
        isDraft: Bool = false,
        reviewerIds: [String] = [],
        workItemIds: [Int] = []
    ) async throws -> PullRequest {
        let body = CreatePullRequestBody(
            sourceRefName: Self.fullBranchRef(sourceRef),
            targetRefName: Self.fullBranchRef(targetRef),
            title: title,
            description: description,
            isDraft: isDraft,
            reviewers: reviewerIds.map { .init(id: $0) },
            workItemRefs: workItemIds.map { .init(id: String($0)) }
        )
        return try await send("POST", url(base, "_apis/git/repositories/\(repository)/pullrequests"), json: body)
    }

    /// Queries active pull requests in a repository for a given source (and optional target) branch.
    public func activePullRequests(
        repository: String,
        sourceRef: String,
        targetRef: String? = nil
    ) async throws -> [PullRequest] {
        let endpoint = url(base, "_apis/git/repositories/\(repository)/pullrequests", [
            "searchCriteria.sourceRefName": Self.fullBranchRef(sourceRef),
            "searchCriteria.targetRefName": targetRef.map(Self.fullBranchRef),
            "searchCriteria.status": PullRequestStatusFilter.active.rawValue,
        ])
        return try await get(endpoint, as: ValueList<PullRequest>.self).value
    }

    /// Lists commits on `sourceBranch` that are not yet reachable from `targetBranch`.
    public func commitsAhead(
        repository: String,
        sourceBranch: String,
        targetBranch: String,
        top: Int = 50
    ) async throws -> [GitCommit] {
        let baseName = String(targetBranch.trimmingPrefix("refs/heads/"))
        let compareName = String(sourceBranch.trimmingPrefix("refs/heads/"))
        let endpoint = url(base, "_apis/git/repositories/\(repository)/commits", [
            "searchCriteria.itemVersion.version": baseName,
            "searchCriteria.itemVersion.versionType": "branch",
            "searchCriteria.compareVersion.version": compareName,
            "searchCriteria.compareVersion.versionType": "branch",
            "searchCriteria.includeUserImageUrl": "true",
            "$top": String(top),
        ])
        return try await get(endpoint, as: ValueList<GitCommit>.self).value
    }

    /// Returns ahead/behind counts and changed file entries between `baseBranch` and `targetBranch` (merge-base diff).
    public func branchDiffSummary(
        repository: String,
        baseBranch: String,
        targetBranch: String,
        top: Int = 1000
    ) async throws -> BranchDiffSummary {
        let baseName = String(baseBranch.trimmingPrefix("refs/heads/"))
        let targetName = String(targetBranch.trimmingPrefix("refs/heads/"))
        let endpoint = url(base, "_apis/git/repositories/\(repository)/diffs/commits", [
            "baseVersion": baseName,
            "baseVersionType": "branch",
            "targetVersion": targetName,
            "targetVersionType": "branch",
            "diffCommonCommit": "true",
            "$top": String(top),
        ])
        return try await get(endpoint)
    }
}
