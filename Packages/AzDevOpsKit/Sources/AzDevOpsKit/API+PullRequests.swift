import Foundation

public enum PullRequestStatusFilter: String, Sendable, CaseIterable { case active, completed, abandoned, all }

extension AzureClient {
    func prBase(_ pr: PullRequest) -> String { "\(pr.repository.project?.id ?? pr.projectName)/_apis/git/repositories/\(pr.repository.id)/pullrequests/\(pr.pullRequestId)" }

    /// Organization-wide list across all projects (one request instead of one per project).
    public func pullRequests(project: String?, status: PullRequestStatusFilter, creatorId: String? = nil, reviewerId: String? = nil, top: Int = 100, skip: Int = 0) async throws -> [PullRequest] {
        let path = project.map { "\($0)/_apis/git/pullrequests" } ?? "_apis/git/pullrequests"
        return try await get(url(base, path, [
            "searchCriteria.status": status.rawValue,
            "searchCriteria.creatorId": creatorId,
            "searchCriteria.reviewerId": reviewerId,
            "$top": String(top), "$skip": String(skip),
        ]), as: ValueList<PullRequest>.self).value
    }

    public func pullRequest(project: String, id: Int) async throws -> PullRequest {
        var pr: PullRequest = try await get(url(base, "\(project)/_apis/git/pullrequests/\(id)"))
        // The single-PR payload omits labels (the list payload has them), so fetch them separately.
        if pr.labels == nil { pr.labels = try await get(url(base, prBase(pr) + "/labels"), as: ValueList<PullRequestLabel>.self).value }
        return pr
    }

    public func policyEvaluations(_ pr: PullRequest) async throws -> [PolicyEvaluation] {
        guard let projectId = pr.repository.project?.id else { return [] }
        let artifact = "vstfs:///CodeReview/CodeReviewId/\(projectId)/\(pr.codeReviewId ?? pr.pullRequestId)"
        return try await get(url(base, "\(projectId)/_apis/policy/evaluations", ["artifactId": artifact], version: "7.1-preview.1"), as: ValueList<PolicyEvaluation>.self).value
    }

    public func iterations(_ pr: PullRequest) async throws -> [Iteration] {
        try await get(url(base, prBase(pr) + "/iterations", ["includeCommits": "true"]), as: ValueList<Iteration>.self).value
    }

    /// Changes of the whole PR: compare the latest iteration against the merge base (iteration 0).
    public func changes(_ pr: PullRequest, iteration: Int, base compareTo: Int = 0) async throws -> [ChangeEntry] {
        var all: [ChangeEntry] = []
        var skip = 0
        while true {
            let page = try await get(url(base, prBase(pr) + "/iterations/\(iteration)/changes", ["$compareTo": String(compareTo), "$top": "2000", "$skip": String(skip)]), as: IterationChanges.self).changeEntries
            all += page
            if page.count < 2000 { return all }
            skip += page.count
        }
    }

    public func threads(_ pr: PullRequest) async throws -> [PRThread] {
        try await get(url(base, prBase(pr) + "/threads"), as: ValueList<PRThread>.self).value
    }

    /// Raw file bytes at a commit, or nil when the file does not exist there.
    public func fileData(repositoryId: String, project: String, path: String, commit: String) async throws -> Data? {
        let u = url(base, "\(project)/_apis/git/repositories/\(repositoryId)/items", [
            "path": path, "versionDescriptor.version": commit, "versionDescriptor.versionType": "commit", "includeContent": "true",
        ])
        do {
            return try await data("GET", u, accept: "application/octet-stream")
        } catch let APIError.http(status, _, _) where status == 404 { return nil }
    }

    /// Decoded plain-text file content at a commit (respecting size and binary checks), or nil on 404.
    public func fileContent(repositoryId: String, project: String, path: String, commit: String) async throws -> TextFileCheck.DecodedText? {
        guard let bytes = try await fileData(repositoryId: repositoryId, project: project, path: path, commit: commit) else { return nil }
        return TextFileCheck.decodePlainText(bytes)
    }

    /// Plain-text file content at a commit, or nil when missing, binary, or over the size limit.
    public func fileText(repositoryId: String, project: String, path: String, commit: String) async throws -> String? {
        guard let bytes = try await fileData(repositoryId: repositoryId, project: project, path: path, commit: commit) else { return nil }
        return TextFileCheck.plainText(bytes)
    }

    @discardableResult
    public func vote(_ pr: PullRequest, reviewerId: String, vote: Vote) async throws -> Reviewer {
        struct Body: Encodable { let vote: Int }
        return try await send("PUT", url(base, prBase(pr) + "/reviewers/\(reviewerId)"), json: Body(vote: vote.rawValue))
    }

    public struct PullRequestUpdate: Encodable, Sendable {
        public var status: String?
        public var isDraft: Bool?
        public var title: String?
        public var description: String?
        public var lastMergeSourceCommit: CommitRefBody?
        public var autoCompleteSetBy: IdBody?
        public var completionOptions: CompletionOptions?
        public struct CommitRefBody: Encodable, Sendable { public let commitId: String }
        public struct IdBody: Encodable, Sendable { public let id: String }
        public init() {}
    }

    @discardableResult
    public func updatePullRequest(_ pr: PullRequest, _ update: PullRequestUpdate) async throws -> PullRequest {
        try await send("PATCH", url(base, prBase(pr)), json: update)
    }

    public func complete(_ pr: PullRequest, lastSourceCommit: String, options: CompletionOptions) async throws -> PullRequest {
        var u = PullRequestUpdate()
        u.status = "completed"
        u.lastMergeSourceCommit = .init(commitId: lastSourceCommit)
        u.completionOptions = options
        return try await updatePullRequest(pr, u)
    }

    // MARK: Threads

    struct NewComment: Encodable { let content: String; let commentType = 1; var parentCommentId: Int? }

    @discardableResult
    public func createThread(_ pr: PullRequest, markdown: String, context: ThreadContext? = nil) async throws -> PRThread {
        struct Body: Encodable { let status = 1; let comments: [NewComment]; let threadContext: ThreadContext? }
        return try await send("POST", url(base, prBase(pr) + "/threads"), json: Body(comments: [NewComment(content: markdown)], threadContext: context))
    }

    @discardableResult
    public func reply(_ pr: PullRequest, thread: Int, parent: Int, markdown: String) async throws -> PRComment {
        try await send("POST", url(base, prBase(pr) + "/threads/\(thread)/comments"), json: NewComment(content: markdown, parentCommentId: parent))
    }

    @discardableResult
    public func editComment(_ pr: PullRequest, thread: Int, comment: Int, markdown: String) async throws -> PRComment {
        struct Body: Encodable { let content: String }
        return try await send("PATCH", url(base, prBase(pr) + "/threads/\(thread)/comments/\(comment)"), json: Body(content: markdown))
    }

    public func deleteComment(_ pr: PullRequest, thread: Int, comment: Int) async throws {
        _ = try await data("DELETE", url(base, prBase(pr) + "/threads/\(thread)/comments/\(comment)"))
    }

    public func setThreadStatus(_ pr: PullRequest, thread: Int, status: ThreadStatus) async throws {
        struct Body: Encodable { let status: Int }
        _ = try await data("PATCH", url(base, prBase(pr) + "/threads/\(thread)"), body: .json(JSONEncoder().encode(Body(status: status.code))))
    }
}
