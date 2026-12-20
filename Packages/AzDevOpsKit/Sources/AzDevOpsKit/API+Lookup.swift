import Foundation

extension AzureClient {
    /// Organization-level lookup for "!id": the PR is found without knowing its project.
    public func pullRequest(id: Int) async throws -> PullRequest {
        try await get(url(base, "_apis/git/pullrequests/\(id)"))
    }
}
