import Foundation
import Observation
import AzDevOpsKit

@MainActor @Observable
final class PullRequestDetailModel {
    var pr: PullRequest
    var policies: [PolicyEvaluation] = []
    var iterations: [Iteration] = []
    var changes: [ChangeEntry] = []
    var threads: [PRThread] = []
    var loading = true
    var error: Error?
    var actionError: String?

    init(pr: PullRequest) { self.pr = pr }

    var discussion: [PRThread] {
        threads.filter { $0.isDeleted != true && $0.isDiscussion }.sorted { ($0.publishedDate ?? .distantPast) < ($1.publishedDate ?? .distantPast) }
    }
    var activeCommentCount: Int { discussion.filter { $0.threadStatus == .active || $0.threadStatus == .pending }.count }
    var latestIteration: Iteration? { iterations.max { $0.id < $1.id } }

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
            if let last = latestIteration { changes = try await client.changes(pr, iteration: last.id) }
        } catch {
            if !(error is CancellationError) { self.error = error }
        }
        loading = false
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
