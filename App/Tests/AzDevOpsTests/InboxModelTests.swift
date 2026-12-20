import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

@MainActor
struct InboxModelTests {
    private func pr(id: Int = 1, status: String = "active", draft: Bool = false, merge: String? = nil, reviewers: String = "[]") throws -> PullRequest {
        let json = """
        {"pullRequestId": \(id), "status": "\(status)", "isDraft": \(draft), "mergeStatus": \(merge.map { "\"\($0)\"" } ?? "null"),
         "createdBy": {"id": "u1", "displayName": "Ann"}, "creationDate": "2026-01-0\(id)T00:00:00Z", "title": "PR \(id)",
         "sourceRefName": "refs/heads/f", "targetRefName": "refs/heads/main",
         "repository": {"id": "r1", "name": "repo"}, "reviewers": \(reviewers)}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PullRequest.self, from: Data(json.utf8))
    }

    private func reviewer(_ id: String, vote: Int, container: Bool = false) -> String {
        #"{"id": "\#(id)", "displayName": "R\#(id)", "vote": \#(vote), "isContainer": \#(container)}"#
    }

    private func policy(_ status: String, blocking: Bool = true, name: String = "Build") throws -> PolicyEvaluation {
        let json = """
        {"evaluationId": "e-\(name)", "status": "\(status)",
         "configuration": {"isEnabled": true, "isBlocking": \(blocking), "isDeleted": false, "type": {"id": "t-\(name)", "displayName": "\(name)"}}}
        """
        return try JSONDecoder().decode(PolicyEvaluation.self, from: Data(json.utf8))
    }

    @Test func awaitingReviewKeepsOnlyUnvotedActiveNonDraftOldestFirst() throws {
        let mine = "[\(reviewer("me", vote: 0))]"
        let list = [
            try pr(id: 3, reviewers: mine),
            try pr(id: 1, reviewers: mine),
            try pr(id: 4, reviewers: "[\(reviewer("me", vote: 10))]"),       // already approved
            try pr(id: 5, draft: true, reviewers: mine),                     // draft
            try pr(id: 6, status: "completed", reviewers: mine),             // not active
            try pr(id: 7, reviewers: "[\(reviewer("me", vote: 0, container: true))]"), // only via a team
        ]
        #expect(InboxModel.awaitingMyReview(list, me: "me").map(\.id) == [1, 3])
    }

    @Test func myPRReportsConflictsRejectionsAndFailedPolicies() throws {
        let conflicted = try InboxModel.assess(try pr(merge: "conflicts"), policies: [])
        #expect(conflicted?.reasons == [.conflicts])
        let rejected = try InboxModel.assess(try pr(reviewers: "[\(reviewer("a", vote: -10)), \(reviewer("b", vote: -5))]"), policies: [])
        #expect(rejected?.reasons == [.rejected, .waitingForAuthor])
        let failed = try InboxModel.assess(try pr(), policies: [try policy("rejected")])
        #expect(failed?.reasons == [.policyFailed("Build")])
        #expect(try InboxModel.assess(try pr(draft: true, merge: "conflicts"), policies: []) == nil)
    }

    @Test func readyToCompleteNeedsApprovalAndAllBlockingPoliciesPassed() throws {
        let approved = "[\(reviewer("a", vote: 10))]"
        #expect(try InboxModel.assess(try pr(merge: "succeeded", reviewers: approved), policies: [try policy("approved")])?.readyToComplete == true)
        // A pending blocking policy, an optional failing one, or unknown policies must not read as ready.
        #expect(try InboxModel.assess(try pr(merge: "succeeded", reviewers: approved), policies: [try policy("running")]) == nil)
        #expect(try InboxModel.assess(try pr(merge: "succeeded", reviewers: approved), policies: nil) == nil)
        #expect(try InboxModel.assess(try pr(merge: "succeeded", reviewers: approved), policies: [try policy("rejected", blocking: false)])?.readyToComplete == true)
        #expect(try InboxModel.assess(try pr(merge: "succeeded"), policies: [try policy("approved")]) == nil)
    }

    @Test func mergeFailureAndUnfinishedMergeCheckNeverReadAsReady() throws {
        let approved = "[\(reviewer("a", vote: 10))]"
        let policies = [try policy("approved")]
        for blocked in ["failure", "rejectedByPolicy"] {
            let status = try InboxModel.assess(try pr(merge: blocked, reviewers: approved), policies: policies)
            #expect(status?.readyToComplete == false)
            #expect(status?.reasons == [.mergeBlocked])
        }
        // Merge status not computed yet (queued or missing): not ready, and nothing to report either.
        #expect(try InboxModel.assess(try pr(merge: "queued", reviewers: approved), policies: policies) == nil)
        #expect(try InboxModel.assess(try pr(reviewers: approved), policies: policies) == nil)
    }

    @Test func morePRsThanThePolicyLimitStayCheckedLocallyAndBlockAllClear() throws {
        let conflicted = try pr(id: 20, merge: "conflicts")
        let clean = try pr(id: 21, merge: "succeeded")
        // Only PR 21 has fetched policies; 20 (beyond the limit or failed fetch) still reports its conflict.
        let result = InboxModel.statuses(for: [conflicted, clean], policies: [21: []])
        #expect(result.statuses.map(\.pr.id) == [20])
        #expect(result.partial)
        #expect(!InboxModel.statuses(for: [clean], policies: [21: []]).partial)
        let model = InboxModel()
        model.partial = true
        #expect(model.isEmpty && !model.isAllClear)
        #expect(model.summary.contains("基本檢查"))
    }

    @Test func assignedKeepsItemsInAResolvedCategoryStateAndDropsDoneByCategory() throws {
        func item(_ id: Int, state: String) -> WorkItem {
            WorkItem(id: id, rev: 1, fields: ["System.Title": .string("T"), "System.WorkItemType": .string("Task"), "System.State": .string(state), "System.TeamProject": .string("P")])
        }
        let json = #"{"name": "Task", "states": [{"name": "Review", "category": "Resolved"}, {"name": "Shipped", "category": "Completed"}, {"name": "Gone", "category": "Removed"}, {"name": "Doing", "category": "InProgress"}]}"#
        let style = WorkItemStyle(list: [try JSONDecoder().decode(WorkItemTypeInfo.self, from: Data(json.utf8))])
        let kept = InboxModel.openAssigned([item(1, state: "Review"), item(2, state: "Shipped"), item(3, state: "Gone"), item(4, state: "Doing")], styles: ["P": style])
        #expect(Set(kept.map(\.id)) == [1, 4])
        // Without type metadata the common done names still drop out.
        #expect(InboxModel.openAssigned([item(5, state: "Closed"), item(6, state: "Active")], styles: [:]).map(\.id) == [6])
    }

    @Test func demoDataFillsAllThreeSections() async throws {
        let client = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())
        let me = try await client.myIdentityId()
        let model = InboxModel()
        await model.load(client: client, me: me, projects: [nil])
        #expect(!model.awaitingReview.isEmpty)
        #expect(!model.myPRs.isEmpty)
        #expect(!model.assigned.isEmpty)
        #expect(model.assigned.allSatisfy { !(model.styles[$0.project] ?? WorkItemStyle()).isCompleted($0.state, type: $0.type) })
        #expect(!model.summary.isEmpty)
    }

    @Test func launchHooksMapToSidebarSelection() {
        #expect(AppRouter(arguments: ["a", "-tab", "boards"]).selection == .work(.board))
        #expect(AppRouter(arguments: ["a", "-tab", "workitems"]).selection == .work(.assigned))
        #expect(AppRouter(arguments: ["a", "-openPR", "87"]).selection == .pr(.all))
        #expect(AppRouter(arguments: ["a", "-openRepo", "contoso-ios"]).pendingRepoName == "contoso-ios")
        #expect(AppRouter(arguments: ["a", "-openCard", "1401"]).selection == .work(.board))
        #expect(AppRouter(arguments: ["a", "-openWorkItem", "1401"]).selection == .work(.assigned))
        #expect(AppRouter(arguments: ["a", "-openProject", "Platform"]).selection == .project(""))
        #expect(AppRouter(arguments: ["a", "-tab", "settings"]).showSettings)
        #expect(AppRouter(arguments: ["a"]).selection == .inbox)
        #expect(AppRouter(arguments: ["a", "-tab", "code"]).selection?.compactTab == .code)
    }

    @Test func inboxAndPRListApplyMutationsImmediately() throws {
        let unvotedPR = try pr(id: 9, reviewers: "[\(reviewer("me", vote: 0))]")
        let votedPR = try pr(id: 9, reviewers: "[\(reviewer("me", vote: 10))]")
        let abandonedPR = try pr(id: 17, status: "abandoned", draft: true)
        let activeDraftPR = try pr(id: 17, status: "active", draft: true)

        let inbox = InboxModel()
        inbox.awaitingReview = [unvotedPR]
        inbox.applyMutation(PullRequestMutation(sequence: 1, kind: .voted(prId: 9, repositoryId: "r1", reviewerId: "me", vote: .approved)), me: "me")
        #expect(inbox.awaitingReview.isEmpty)

        // Resetting vote via updated PR brings it back.
        inbox.applyMutation(PullRequestMutation(sequence: 2, kind: .updated(unvotedPR)), me: "me")
        #expect(inbox.awaitingReview.map(\.id) == [9])
        inbox.applyMutation(PullRequestMutation(sequence: 3, kind: .updated(votedPR)), me: "me")
        #expect(inbox.awaitingReview.isEmpty)

        // PR list with .active status removes abandoned PR immediately, while .all updates its status in place.
        let afterAbandonActive = PullRequestsScreen.applying(
            PullRequestMutation(sequence: 4, kind: .updated(abandonedPR)),
            to: [activeDraftPR, unvotedPR],
            status: .active,
            scope: .all,
            me: "me"
        )
        #expect(afterAbandonActive.map(\.id) == [9])

        let afterAbandonAll = PullRequestsScreen.applying(
            PullRequestMutation(sequence: 5, kind: .updated(abandonedPR)),
            to: [activeDraftPR, unvotedPR],
            status: .all,
            scope: .all,
            me: "me"
        )
        #expect(afterAbandonAll.first(where: { $0.id == 17 })?.status == "abandoned")

        // A3: PullRequestsScreen.applying must update the reviewer's vote on .voted.
        let afterVote = PullRequestsScreen.applying(
            PullRequestMutation(sequence: 6, kind: .voted(prId: 9, repositoryId: "r1", reviewerId: "me", vote: .approved)),
            to: [unvotedPR],
            status: .active,
            scope: .reviewing,
            me: "me"
        )
        #expect(afterVote.first?.reviewers?.first(where: { $0.id == "me" })?.voteValue == .approved)
    }

    @Test func searchRepoHandoffIsByIdAndCompactOnly() throws {
        let repo = try JSONDecoder().decode(CodeRepository.self, from: Data(#"{"id": "r9", "name": "same", "project": {"id": "p1", "name": "P"}, "webUrl": "https://dev.azure.com/o/P/_git/same"}"#.utf8))
        let router = AppRouter(arguments: ["a"])
        router.requestOpenRepository(repo, isRegular: false)
        #expect(router.pendingRepoId == "r9")
        #expect(router.compactTab == .code)
        #expect(router.pendingRepoName == nil)
        let wide = AppRouter(arguments: ["a"])
        wide.requestOpenRepository(repo, isRegular: true)
        #expect(wide.selection == .repo("r9", .files))
        #expect(wide.pendingRepoId == nil)  // nothing stale left to fire after a later size-class change
    }

    @Test func moveToastNamesTheNewAssignee() throws {
        let me = IdentityRef(id: "me", displayName: "Me", uniqueName: nil, imageUrl: nil, descriptor: nil)
        let ann = IdentityRef(id: "ann", displayName: "Ann", uniqueName: nil, imageUrl: nil, descriptor: nil)
        #expect(BoardsModel.assignmentNote(before: nil, after: me, me: "me") == "已指派給你")
        #expect(BoardsModel.assignmentNote(before: nil, after: ann, me: "me") == "已指派給 Ann")
        #expect(BoardsModel.assignmentNote(before: ann, after: me, me: "me") == nil)
        #expect(BoardsModel.assignmentNote(before: nil, after: nil, me: "me") == nil)
    }

    @Test func editedAssignedItemReplacesOrDropsFromInbox() {
        func item(_ state: String, assignee: String? = "me") -> WorkItem {
            var f: [String: JSONValue] = ["System.Title": .string("T"), "System.WorkItemType": .string("Task"), "System.State": .string(state), "System.TeamProject": .string("P")]
            if let assignee { f["System.AssignedTo"] = .object(["id": .string(assignee), "displayName": .string(assignee)]) }
            return WorkItem(id: 7, rev: 1, fields: f)
        }
        let model = InboxModel()
        model.assigned = [item("Active")]
        model.replaceAssigned(item("Doing"), me: "me")
        #expect(model.assigned.first?.state == "Doing")
        model.replaceAssigned(item("Doing", assignee: "ann"), me: "me")
        #expect(model.assigned.isEmpty)
        model.assigned = [item("Active")]
        model.replaceAssigned(item("Closed"), me: "me")
        #expect(model.assigned.isEmpty)
        model.replaceAssigned(item("Active"), me: "me")  // closed, then reopened
        #expect(model.assigned.map(\.id) == [7])
    }

    @Test func routerPRHandoffAndSidebarFileTreeAndDiffReaderState() throws {
        let created = try pr(id: 18, status: "active", draft: true)
        let router = AppRouter(arguments: ["a"])

        // Regular (iPad) handoff selects .pr(.all), expands "pr", and only .all consumes it once.
        router.requestOpenPullRequest(created, isRegular: true)
        #expect(router.selection == .pr(.all))
        #expect(router.expanded.contains("pr"))
        #expect(router.lastCreatedPullRequest?.id == 18)
        #expect(router.consumePendingPullRequest(for: .reviewing) == nil)
        #expect(router.consumePendingPullRequest(for: .all)?.id == 18)
        #expect(router.consumePendingPullRequest(for: .all) == nil)

        // Compact (iPhone) handoff switches tab to .pullRequests.
        router.requestOpenPullRequest(created, isRegular: false)
        #expect(router.compactTab == .pullRequests)
        #expect(router.consumePendingPullRequest(for: nil)?.id == 18)

        // Diff reader depth counter hides bottom accessory while active and clamps at zero.
        #expect(!router.isReadingDiff)
        router.enterDiffReader()
        #expect(router.isReadingDiff)
        router.exitDiffReader()
        #expect(!router.isReadingDiff)
        router.exitDiffReader()
        #expect(!router.isReadingDiff)

        // Sidebar file tree clear guard only clears matching PR id.
        let model = PullRequestDetailModel(pr: created)
        router.sidebarFileTree = .pullRequest(PRSidebarFilesState(ownerSelection: .pr(.all), prId: 18, prTitle: created.title, model: model, selectedFilePath: nil))
        router.clearSidebarFileTreeIfPR(99)
        #expect(router.sidebarFileTree != nil)
        router.clearSidebarFileTreeIfPR(18)
        #expect(router.sidebarFileTree == nil)

        // A4: lastCreatedPullRequest must stay in sync when a mutation abandons or completes it.
        let abandonedCreated = try pr(id: 18, status: "abandoned", draft: true)
        router.publishPRMutation(.updated(abandonedCreated))
        #expect(router.lastCreatedPullRequest?.status == "abandoned")

        // A4: openPullRequest opens an existing PR without setting lastCreatedPullRequest.
        let freshRouter = AppRouter(arguments: ["a"])
        let existing = try pr(id: 19, status: "active")
        freshRouter.openPullRequest(existing, isRegular: true)
        #expect(freshRouter.lastCreatedPullRequest == nil)
        #expect(freshRouter.selection == .pr(.all))
        #expect(freshRouter.consumePendingPullRequest(for: .all)?.id == 19)

        // A4: inserting into a list checks that the PR status matches the current filter.
        let activePR = try pr(id: 1, status: "active")
        let abandonedPR = try pr(id: 2, status: "abandoned")
        let completedPR = try pr(id: 3, status: "completed")
        #expect(PullRequestsScreen.inserting(abandonedPR, into: [activePR], status: .active).map(\.id) == [1])
        #expect(PullRequestsScreen.inserting(completedPR, into: [activePR], status: .active).map(\.id) == [1])
        #expect(PullRequestsScreen.inserting(abandonedPR, into: [], status: .abandoned).map(\.id) == [2])
        #expect(PullRequestsScreen.inserting(completedPR, into: [activePR], status: .all).map(\.id) == [3, 1])
    }

    @Test func voteWhenFollowUpReloadFailsPublishesVotedWithoutStaleUpdated() async throws {
        let initialPR = try pr(id: 9, reviewers: "[\(reviewer("me", vote: 0))]")
        let freshPRJSON = """
        {"pullRequestId": 9, "status": "active", "isDraft": false, "mergeStatus": "succeeded",
         "createdBy": {"id": "u1", "displayName": "Ann"}, "creationDate": "2026-01-09T00:00:00Z", "title": "PR 9",
         "sourceRefName": "refs/heads/f", "targetRefName": "refs/heads/main",
         "repository": {"id": "r1", "name": "repo"}, "reviewers": [\(reviewer("me", vote: 10))]}
        """

        final class VoteReloadTransport: Transport, @unchecked Sendable {
            let freshPRJSON: String
            nonisolated(unsafe) var failGetPR = true
            init(freshPRJSON: String) { self.freshPRJSON = freshPRJSON }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                if request.httpMethod == "PUT", path.contains("/reviewers/") {
                    return (Data(#"{"id": "me", "displayName": "Rme", "vote": 10}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/pullrequests/9") {
                    if failGetPR {
                        return (Data(#"{"message":"Temporary failure"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
                    }
                    return (Data(freshPRJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = VoteReloadTransport(freshPRJSON: freshPRJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)

        // 1. PUT succeeds, follow-up GET fails: only .voted is published, inbox count does not revert.
        let model = PullRequestDetailModel(pr: initialPR)
        let inbox = InboxModel()
        inbox.awaitingReview = [initialPR]
        var published: [PullRequestMutation.Kind] = []
        let ok = await model.vote(.approved, reviewerId: "me", client: client) { kind in
            published.append(kind)
            inbox.applyMutation(PullRequestMutation(sequence: published.count, kind: kind), me: "me")
        }
        #expect(ok == true)
        #expect(published.count == 1)
        if case let .voted(_, _, reviewerId, vote, reviewer) = published[0] {
            #expect(reviewerId == "me" && vote == .approved && reviewer?.id == "me")
        } else { Issue.record("expected .voted") }
        #expect(inbox.awaitingReview.isEmpty)
        #expect(model.pr.reviewers?.first(where: { $0.id == "me" })?.voteValue == .approved)

        // 2. PUT succeeds, follow-up GET succeeds: both .voted and .updated(freshPR) are published.
        transport.failGetPR = false
        let model2 = PullRequestDetailModel(pr: initialPR)
        var published2: [PullRequestMutation.Kind] = []
        let ok2 = await model2.vote(.approved, reviewerId: "me", client: client) { kind in
            published2.append(kind)
        }
        #expect(ok2 == true)
        #expect(published2.count == 2)
        if case let .voted(_, _, reviewerId, vote, _) = published2[0] {
            #expect(reviewerId == "me" && vote == .approved)
        } else { Issue.record("expected .voted first") }
        if case let .updated(updatedPR) = published2[1] {
            #expect(updatedPR.reviewers?.first(where: { $0.id == "me" })?.voteValue == .approved)
        } else {
            Issue.record("Expected .updated after successful reload")
        }
    }

    @Test func voteByNonReviewerAddsThemEvenWhenFollowUpReloadFails() async throws {
        final class Transport401: Transport, @unchecked Sendable {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                if request.httpMethod == "PUT", url.path().contains("/reviewers/") {
                    return (Data(#"{"id": "me", "displayName": "Rme", "vote": 10}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"message":"down"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            }
        }
        let initialPR = try pr(id: 9, reviewers: "[\(reviewer("other", vote: 0))]")
        let client = AzureClient(organization: "org", token: "t", transport: Transport401())
        let model = PullRequestDetailModel(pr: initialPR)
        var published: [PullRequestMutation.Kind] = []
        let ok = await model.vote(.approved, reviewerId: "me", client: client) { published.append($0) }
        #expect(ok == true)
        #expect(model.pr.reviewers?.first(where: { $0.id == "me" })?.voteValue == .approved)
        #expect(model.pr.reviewers?.count == 2)
        #expect(published.count == 1)
        let list = PullRequestsScreen.applying(
            PullRequestMutation(sequence: 1, kind: published[0]),
            to: [initialPR], status: .active, scope: .all, me: "me"
        )
        #expect(list.first?.reviewers?.first(where: { $0.id == "me" })?.voteValue == .approved)
    }

    @Test func reviewSheetSuppressesParentAlertAndClearsActionErrorOnDismiss() async throws {
        struct FailingVoteTransport: Transport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                (Data(#"{"message":"Vote failed"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            }
        }

        let samplePR = try pr(id: 14, reviewers: "[\(reviewer("me", vote: 0))]")
        let client = AzureClient(organization: "org", token: "t", transport: FailingVoteTransport())
        let model = PullRequestDetailModel(pr: samplePR)

        // 1. Vote failure inside SubmitReviewSheet shows inline actionError, not parent alert.
        model.beginReviewSheet()
        let sheetOK = await model.vote(.approved, reviewerId: "me", client: client) { _ in }
        #expect(sheetOK == false)
        #expect(model.actionError != nil)
        #expect(model.shouldPresentActionErrorAlert == false)

        // 2. Dismissing SubmitReviewSheet clears actionError so parent alert never appears afterwards.
        model.endReviewSheet()
        #expect(model.actionError == nil)
        #expect(model.shouldPresentActionErrorAlert == false)

        // 3. Vote failure outside the sheet (e.g. parent toolbar menu) DOES trigger parent alert.
        let parentOK = await model.vote(.approved, reviewerId: "me", client: client) { _ in }
        #expect(parentOK == false)
        #expect(model.actionError != nil)
        #expect(model.shouldPresentActionErrorAlert == true)
    }
}
