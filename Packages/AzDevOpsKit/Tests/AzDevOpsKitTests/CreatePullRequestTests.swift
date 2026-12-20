import Foundation
import Testing
@testable import AzDevOpsKit

private final class PRFixtureBundle {}

private func fixtureData(_ name: String) throws -> Data {
    #if SWIFT_PACKAGE
    let bundle = Bundle.module
    #else
    let bundle = Bundle(for: PRFixtureBundle.self)
    #endif
    let url = try #require(bundle.url(forResource: name, withExtension: "json"))
    return try Data(contentsOf: url)
}

@Suite struct CreatePullRequestKitTests {
    private final class RecordingTransport: Transport, @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        let responder: @Sendable (URLRequest) throws -> (Data, Int)

        init(responder: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
            self.responder = responder
        }

        var requests: [URLRequest] { lock.withLock { _requests } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { _requests.append(request) }
            let (data, status) = try responder(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func createPullRequestRequestBodyAndResponseDecoding() async throws {
        let responseFixture = try fixtureData("pr_create_response")
        let transport = RecordingTransport { _ in (responseFixture, 201) }
        let client = AzureClient(organization: "example-org", token: "tok", transport: transport)

        let created = try await client.createPullRequest(
            repository: "11111111-2222-3333-4444-555555555555",
            sourceRef: "feature/draft-prefetch",
            targetRef: "refs/heads/main",
            title: "WIP: prefetch data at launch",
            description: "Draft description",
            isDraft: true,
            reviewerIds: ["rev-1", "rev-2"],
            workItemIds: [12, 34]
        )

        let req = try #require(transport.requests.first)
        let url = try #require(req.url)
        let comps = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(req.httpMethod == "POST")
        #expect(url.path == "/example-org/_apis/git/repositories/11111111-2222-3333-4444-555555555555/pullrequests")
        #expect(comps.queryItems?.first { $0.name == "api-version" }?.value == "7.1")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let bodyData = try #require(req.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["sourceRefName"] as? String == "refs/heads/feature/draft-prefetch")
        #expect(json["targetRefName"] as? String == "refs/heads/main")
        #expect(json["title"] as? String == "WIP: prefetch data at launch")
        #expect(json["description"] as? String == "Draft description")
        #expect(json["isDraft"] as? Bool == true)

        let reviewers = try #require(json["reviewers"] as? [[String: String]])
        #expect(reviewers == [["id": "rev-1"], ["id": "rev-2"]])

        let workItemRefs = try #require(json["workItemRefs"] as? [[String: String]])
        #expect(workItemRefs == [["id": "12"], ["id": "34"]])

        #expect(created.pullRequestId == 42)
        #expect(created.isDraft == true)
        #expect(created.sourceBranch == "feature/draft-prefetch")
        #expect(created.targetBranch == "main")
        #expect(created.reviewers?.count == 1)
    }

    @Test func activePullRequestsQueryParameters() async throws {
        let prFixture = try fixtureData("pr_create_response")
        let wrapped = Data(#"{"value":["# .utf8) + prFixture + Data(#"]}"#.utf8)
        let transport = RecordingTransport { _ in (wrapped, 200) }
        let client = AzureClient(organization: "example-org", token: "tok", transport: transport)

        let active = try await client.activePullRequests(
            repository: "repo-1",
            sourceRef: "feature/draft-prefetch",
            targetRef: "main"
        )
        #expect(active.count == 1)
        #expect(active.first?.pullRequestId == 42)

        let req = try #require(transport.requests.first)
        let reqURL = try #require(req.url)
        let comps = try #require(URLComponents(url: reqURL, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(req.httpMethod == "GET")
        #expect(req.url?.path == "/example-org/_apis/git/repositories/repo-1/pullrequests")
        #expect(query["searchCriteria.sourceRefName"] == "refs/heads/feature/draft-prefetch")
        #expect(query["searchCriteria.targetRefName"] == "refs/heads/main")
        #expect(query["searchCriteria.status"] == "active")
        #expect(query["api-version"] == "7.1")
    }

    @Test func branchDiffSummaryDecodesFixtureAndFiltersFoldersAndSourceRenames() throws {
        let data = try fixtureData("branch_diff_commits")
        let summary = try AzureJSON.decoder.decode(BranchDiffSummary.self, from: data)
        #expect(summary.allChangesIncluded == true)
        #expect(summary.aheadCount == 1)
        #expect(summary.behindCount == 2)
        #expect(summary.changedFileCount == 2)
        #expect(summary.changedFiles.map { $0.item.path } == ["/src/Legacy.swift", "/src/Support/StringHelpers.swift"])
    }

    @Test func demoTransportCreatesFakePRAndSupportsPreviewQueries() async throws {
        let api = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())
        let created = try await api.createPullRequest(
            repository: "r1",
            sourceRef: "refs/heads/feature/home",
            targetRef: "refs/heads/main",
            title: "新增首頁畫面",
            description: "Demo body",
            isDraft: true,
            reviewerIds: [DemoData.people[1].0],
            workItemIds: [1401]
        )
        #expect(created.title == "新增首頁畫面")
        #expect(created.isDraft == true)
        #expect(created.sourceBranch == "feature/home")
        #expect(created.targetBranch == "main")
        #expect(created.status == "active")

        let ahead = try await api.commitsAhead(repository: "r1", sourceBranch: "feature/home", targetBranch: "main")
        #expect(ahead.count == 1)
        #expect(ahead.first?.comment == "新增首頁畫面")

        let diff = try await api.branchDiffSummary(repository: "r1", baseBranch: "main", targetBranch: "feature/home")
        #expect(diff.aheadCount == 1)
        #expect(diff.changedFileCount == 1)

        let existing = try await api.activePullRequests(repository: "r1", sourceRef: "refs/heads/feature/keychain", targetRef: "refs/heads/main")
        #expect(existing.count == 1)
        #expect(existing.first?.pullRequestId == 87)
        let none = try await api.activePullRequests(repository: "r1", sourceRef: "refs/heads/feature/home", targetRef: "refs/heads/main")
        #expect(none.isEmpty)
    }
}

private let env = ProcessInfo.processInfo.environment
private let live = env["AZ_LIVE_ORG"] != nil && env["AZ_LIVE_PAT"] != nil
private let liveWrite = live && env["AZ_LIVE_WRITE_ORG"].map { !$0.isEmpty && $0 == env["AZ_LIVE_ORG"] } == true

extension LiveTests {
    @Test func createPullRequestReadHelpers() async throws {
        let repos = try await client.repositories()
        let repo = try #require(repos.first { $0.name == "Mobile App" })

        let existing = try await client.activePullRequests(
            repository: repo.id,
            sourceRef: "refs/heads/feature/cleanup",
            targetRef: "refs/heads/main"
        )
        #expect(existing.contains { $0.sourceBranch == "feature/cleanup" && $0.status == "active" })

        let commits = try await client.commitsAhead(
            repository: repo.id,
            sourceBranch: "feature/long-file-review",
            targetBranch: "main"
        )
        #expect(commits.count == 3)

        let diff = try await client.branchDiffSummary(
            repository: repo.id,
            baseBranch: "main",
            targetBranch: "feature/cleanup"
        )
        #expect(diff.aheadCount == 1)
        #expect(diff.changedFileCount == 2)
    }

    @Test(.enabled(if: liveWrite)) func createAndAbandonDraftPullRequest() async throws {
        let repos = try await client.repositories()
        let repo = try #require(repos.first { $0.name == "Mobile App" }, "Seed repo 'Mobile App' missing")
        let members = try await client.projectMembers(project: "Mobile App")
        let reviewer = members.first.map { [$0.id] } ?? []

        // Create a temporary branch off main with no existing active PR? Wait: Azure DevOps requires
        // source to have commits or allows a branch that is ahead of main without an active PR.
        // feature/prefetch-experiment is ahead of main and has no active PR (its seed PR was abandoned).
        let sourceRef = "refs/heads/feature/prefetch-experiment"
        let targetRef = "refs/heads/main"
        let prior = try await client.activePullRequests(repository: repo.id, sourceRef: sourceRef, targetRef: targetRef)
        try #require(prior.isEmpty, "Expected no active PR for \(sourceRef) -> \(targetRef)")

        let stamp = UUID().uuidString.prefix(6)
        let created = try await client.createPullRequest(
            repository: repo.id,
            sourceRef: sourceRef,
            targetRef: targetRef,
            title: "T11 live draft \(stamp)",
            description: "Created by automated Kit live test.\n\n- [ ] verify\n- [ ] abandon",
            isDraft: true,
            reviewerIds: reviewer,
            workItemIds: [1]
        )

        var update = AzureClient.PullRequestUpdate()
        update.status = "abandoned"
        let abandonUpdate = update

        do {
            #expect(created.status == "active")
            #expect(created.isDraft == true)
            #expect(created.sourceRefName == sourceRef)
            #expect(created.targetRefName == targetRef)
            #expect(created.title == "T11 live draft \(stamp)")

            let found = try await client.activePullRequests(repository: repo.id, sourceRef: sourceRef, targetRef: targetRef)
            #expect(found.contains { $0.pullRequestId == created.pullRequestId })

            let abandoned = try await client.updatePullRequest(created, abandonUpdate)
            #expect(abandoned.status == "abandoned")
        } catch {
            _ = try? await client.updatePullRequest(created, abandonUpdate)
            throw error
        }
    }
}
