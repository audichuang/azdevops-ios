import Foundation
import Observation
import AzDevOpsKit

/// What needs the signed-in user's attention, computed from the REST APIs the app already uses (no push, no read state).
@MainActor @Observable
final class InboxModel {
    struct MyPRStatus: Identifiable, Hashable {
        enum Reason: Hashable { case conflicts, rejected, waitingForAuthor, policyFailed(String) }
        let pr: PullRequest
        let reasons: [Reason]
        let readyToComplete: Bool
        var id: Int { pr.id }
    }

    var awaitingReview: [PullRequest] = []
    var myPRs: [MyPRStatus] = []
    var assigned: [WorkItem] = []
    var styles: [String: WorkItemStyle] = [:]
    var state: Loadable<Void> = .loading
    /// Work items failed to load: the empty list must not be read as "nothing assigned".
    var workFailed = false

    var isEmpty: Bool { awaitingReview.isEmpty && myPRs.isEmpty && assigned.isEmpty }

    /// Only claim "all done" when every source answered.
    var isAllClear: Bool { isEmpty && !workFailed }

    var summary: String {
        var parts: [String] = []
        if !awaitingReview.isEmpty { parts.append("\(awaitingReview.count) 個 PR 等你審") }
        let ready = myPRs.filter(\.readyToComplete).count
        if ready > 0 { parts.append("\(ready) 個可以合併") }
        let needAttention = myPRs.count - ready
        if needAttention > 0 { parts.append("\(needAttention) 個你的 PR 有狀況") }
        if !assigned.isEmpty { parts.append("\(assigned.count) 張卡在你身上") }
        if workFailed { parts.append("工作項目暫時無法取得") }
        return parts.joined(separator: " · ")
    }

    // MARK: Rules (pure, unit tested)

    /// Active, non-draft PRs where the user is a direct reviewer who has not voted. Oldest first.
    nonisolated static func awaitingMyReview(_ prs: [PullRequest], me: String) -> [PullRequest] {
        prs.filter { pr in
            pr.status == "active" && pr.isDraft != true
                && (pr.reviewers ?? []).contains { $0.id == me && $0.isContainer != true && $0.voteValue == .none }
        }
        .sorted { $0.creationDate < $1.creationDate }
    }

    /// nil when there is nothing to report. policies == nil means they could not be loaded: never claim "ready" then.
    nonisolated static func assess(_ pr: PullRequest, policies: [PolicyEvaluation]?) -> MyPRStatus? {
        guard pr.status == "active", pr.isDraft != true else { return nil }
        let people = (pr.reviewers ?? []).filter { $0.isContainer != true }
        var reasons: [MyPRStatus.Reason] = []
        if pr.mergeStatus == "conflicts" { reasons.append(.conflicts) }
        if people.contains(where: { $0.voteValue == .rejected }) { reasons.append(.rejected) }
        if people.contains(where: { $0.voteValue == .waitingForAuthor }) { reasons.append(.waitingForAuthor) }
        var pending = false
        for policy in policies ?? [] where isBlocking(policy) {
            switch policy.status {
            case "rejected", "broken": reasons.append(.policyFailed(policy.configuration.type.displayName))
            case "approved", "notApplicable": break
            default: pending = true
            }
        }
        let approved = people.contains { $0.voteValue == .approved || $0.voteValue == .approvedWithSuggestions }
        let ready = reasons.isEmpty && !pending && policies != nil && approved
        return reasons.isEmpty && !ready ? nil : MyPRStatus(pr: pr, reasons: reasons, readyToComplete: ready)
    }

    nonisolated private static func isBlocking(_ p: PolicyEvaluation) -> Bool {
        p.configuration.isBlocking == true && p.configuration.isEnabled != false && p.configuration.isDeleted != true
            && p.configuration.type.id != PolicyEvaluation.mergeStrategyTypeId
    }

    nonisolated static let closedStates: Set<String> = ["closed", "done", "removed", "completed", "resolved"]

    /// Open work items assigned to the user, most recently changed first.
    nonisolated static func openAssigned(_ items: [WorkItem]) -> [WorkItem] {
        items.filter { !closedStates.contains($0.state.lowercased()) }
            .sorted { changed($0) > changed($1) }
    }

    nonisolated private static func changed(_ item: WorkItem) -> Date {
        item.fields["System.ChangedDate"]?.string.flatMap(AzureJSONDate.parse) ?? .distantPast
    }

    // MARK: Immediate local updates

    /// Applies a PR write mutation immediately so returning to the inbox reflects the new vote/status before network reload finishes.
    func applyMutation(_ mutation: PullRequestMutation, me: String?) {
        switch mutation.kind {
        case let .voted(prId, repoId, reviewerId, vote):
            if let me, reviewerId == me, vote != .none {
                awaitingReview.removeAll { $0.id == prId && $0.repository.id == repoId }
            }
        case let .updated(pr):
            let samePR: (PullRequest) -> Bool = { $0.id == pr.id && $0.repository.id == pr.repository.id }
            let stillAwaiting = me.map { !Self.awaitingMyReview([pr], me: $0).isEmpty } ?? false
            if stillAwaiting {
                if let idx = awaitingReview.firstIndex(where: samePR) {
                    awaitingReview[idx] = pr
                } else {
                    awaitingReview.append(pr)
                    awaitingReview.sort { $0.creationDate < $1.creationDate }
                }
            } else {
                awaitingReview.removeAll(where: samePR)
            }

            if pr.status != "active" || pr.isDraft == true {
                myPRs.removeAll { samePR($0.pr) }
            } else if let idx = myPRs.firstIndex(where: { samePR($0.pr) }) {
                let existing = myPRs[idx]
                myPRs[idx] = MyPRStatus(pr: pr, reasons: existing.reasons, readyToComplete: existing.readyToComplete)
            }
        }
    }

    // MARK: Loading

    func load(client: AzureClient, me: String?, projects: [String?]) async {
        // Unknown identity is not "nothing to do": InboxScreen shows a loading or retry state until Session has one.
        guard let me else { return }
        if state.value == nil { state = .loading }
        do {
            async let reviewing = Self.fetch(client, projects, reviewer: me, creator: nil)
            async let mine = Self.fetch(client, projects, reviewer: nil, creator: me)
            let projectNames = projects.compactMap { $0 }
            async let work: Result<[WorkItem], Error> = {
                do { return .success(try await client.listWorkItems(scope: .assignedToMe, projects: projectNames)) }
                catch { return .failure(error) }
            }()
            let (reviewList, mineList) = try await (reviewing, mine)
            awaitingReview = Self.awaitingMyReview(reviewList, me: me)
            // Policies cost one request per PR, so only the user's own (usually a handful) active PRs get them.
            let candidates = Array(mineList.filter { $0.status == "active" && $0.isDraft != true }.prefix(12))
            let policies = await withTaskGroup(of: (Int, [PolicyEvaluation]?).self) { group in
                for pr in candidates { group.addTask { (pr.id, try? await client.policyEvaluations(pr)) } }
                var out: [Int: [PolicyEvaluation]?] = [:]
                for await (id, p) in group { out[id] = .some(p) }
                return out
            }
            myPRs = candidates.compactMap { Self.assess($0, policies: policies[$0.id] ?? nil) }
            switch await work {
            case let .success(items): assigned = Self.openAssigned(items); workFailed = false
            case let .failure(error): if !(error is CancellationError) { assigned = []; workFailed = true }
            }
            styles = await StyleCache.styles(client, projects: Set(assigned.map(\.project)).filter { !$0.isEmpty })
            state = .loaded(())
        } catch {
            if !(error is CancellationError) { state = .failed(error) }
        }
    }

    private static func fetch(_ client: AzureClient, _ projects: [String?], reviewer: String?, creator: String?) async throws -> [PullRequest] {
        try await withThrowingTaskGroup(of: [PullRequest].self) { group in
            for p in projects { group.addTask { try await client.pullRequests(project: p, status: .active, creatorId: creator, reviewerId: reviewer) } }
            var all: [PullRequest] = []
            for try await list in group { all += list }
            var seen = Set<String>()
            return all.filter { seen.insert("\($0.repository.id)/\($0.id)").inserted }
        }
    }
}
