import Foundation
import Observation
import AzDevOpsKit

/// What needs the signed-in user's attention, computed from the REST APIs the app already uses (no push, no read state).
@MainActor @Observable
final class InboxModel {
    struct MyPRStatus: Identifiable, Hashable {
        enum Reason: Hashable { case conflicts, mergeBlocked, rejected, waitingForAuthor, policyFailed(String) }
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
    /// Some of the user's PRs only got the local conflict/vote checks (more than the policy limit, or a policy fetch failed).
    var partial = false

    var isEmpty: Bool { awaitingReview.isEmpty && myPRs.isEmpty && assigned.isEmpty }

    /// Only claim "all done" when every source answered.
    var isAllClear: Bool { isEmpty && !workFailed && !partial }

    var summary: String {
        var parts: [String] = []
        if !awaitingReview.isEmpty { parts.append("\(awaitingReview.count) 個 PR 等你審") }
        let ready = myPRs.filter(\.readyToComplete).count
        if ready > 0 { parts.append("\(ready) 個可以合併") }
        let needAttention = myPRs.count - ready
        if needAttention > 0 { parts.append("\(needAttention) 個你的 PR 有狀況") }
        if !assigned.isEmpty { parts.append("\(assigned.count) 張卡在你身上") }
        if workFailed { parts.append("工作項目暫時無法取得") }
        if partial { parts.append("部分 PR 只做了基本檢查") }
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
        if pr.mergeStatus == "failure" || pr.mergeStatus == "rejectedByPolicy" { reasons.append(.mergeBlocked) }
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
        let ready = reasons.isEmpty && !pending && policies != nil && approved && pr.mergeStatus == "succeeded"
        return reasons.isEmpty && !ready ? nil : MyPRStatus(pr: pr, reasons: reasons, readyToComplete: ready)
    }

    nonisolated private static func isBlocking(_ p: PolicyEvaluation) -> Bool {
        p.configuration.isBlocking == true && p.configuration.isEnabled != false && p.configuration.isDeleted != true
            && p.configuration.type.id != PolicyEvaluation.mergeStrategyTypeId
    }

    /// Policies cost one request per PR, so only this many of the user's own active PRs get them.
    nonisolated static let policyLimit = 12

    /// Every active PR gets the local checks; `policies` only holds the PRs whose policies were fetched, the rest make the result partial.
    nonisolated static func statuses(for mine: [PullRequest], policies: [Int: [PolicyEvaluation]]) -> (statuses: [MyPRStatus], partial: Bool) {
        let active = mine.filter { $0.status == "active" && $0.isDraft != true }
        return (active.compactMap { assess($0, policies: policies[$0.id]) }, active.contains { policies[$0.id] == nil })
    }

    /// Open work items assigned to the user, most recently changed first. Done/removed comes from the state category, not the name.
    nonisolated static func openAssigned(_ items: [WorkItem], styles: [String: WorkItemStyle]) -> [WorkItem] {
        items.filter { item in
            let style = styles[item.project] ?? WorkItemStyle()
            return !style.isCompleted(item.state, type: item.type) && !style.isRemoved(item.state, type: item.type)
        }
            .sorted { changed($0) > changed($1) }
    }

    nonisolated private static func changed(_ item: WorkItem) -> Date {
        item.fields["System.ChangedDate"]?.string.flatMap(AzureJSONDate.parse) ?? .distantPast
    }

    // MARK: Immediate local updates

    /// A work item edited from its detail page: keep the list in step, dropping it once it is done or unassigned.
    func replaceAssigned(_ updated: WorkItem, me: String?) {
        var rest = assigned.filter { $0.id != updated.id }
        if !Self.openAssigned([updated], styles: styles).isEmpty, let me, updated.assignedTo?.id == me { rest.append(updated) }
        assigned = Self.openAssigned(rest, styles: styles)
    }

    /// Applies a PR write mutation immediately so returning to the inbox reflects the new vote/status before network reload finishes.
    func applyMutation(_ mutation: PullRequestMutation, me: String?) {
        switch mutation.kind {
        case let .voted(prId, repoId, reviewerId, vote, _):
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
            let candidates = Array(mineList.filter { $0.status == "active" && $0.isDraft != true }.prefix(Self.policyLimit))
            let policies = await withTaskGroup(of: (Int, [PolicyEvaluation]?).self) { group in
                for pr in candidates { group.addTask { (pr.id, try? await client.policyEvaluations(pr)) } }
                var out: [Int: [PolicyEvaluation]] = [:]
                for await (id, p) in group { if let p { out[id] = p } }
                return out
            }
            (myPRs, partial) = Self.statuses(for: mineList, policies: policies)
            switch await work {
            case let .success(items):
                styles = await StyleCache.styles(client, projects: Set(items.map(\.project)).filter { !$0.isEmpty })
                assigned = Self.openAssigned(items, styles: styles); workFailed = false
            case let .failure(error): if !(error is CancellationError) { assigned = []; workFailed = true }
            }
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
