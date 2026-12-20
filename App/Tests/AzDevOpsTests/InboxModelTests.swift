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
        #expect(try InboxModel.assess(try pr(reviewers: approved), policies: [try policy("approved")])?.readyToComplete == true)
        // A pending blocking policy, an optional failing one, or unknown policies must not read as ready.
        #expect(try InboxModel.assess(try pr(reviewers: approved), policies: [try policy("running")]) == nil)
        #expect(try InboxModel.assess(try pr(reviewers: approved), policies: nil) == nil)
        #expect(try InboxModel.assess(try pr(reviewers: approved), policies: [try policy("rejected", blocking: false)])?.readyToComplete == true)
        #expect(try InboxModel.assess(try pr(), policies: [try policy("approved")]) == nil)
    }

    @Test func demoDataFillsAllThreeSections() async throws {
        let client = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())
        let me = try await client.myIdentityId()
        let model = InboxModel()
        await model.load(client: client, me: me, projects: [nil])
        #expect(!model.awaitingReview.isEmpty)
        #expect(!model.myPRs.isEmpty)
        #expect(!model.assigned.isEmpty)
        #expect(model.assigned.allSatisfy { !InboxModel.closedStates.contains($0.state.lowercased()) })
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
}
