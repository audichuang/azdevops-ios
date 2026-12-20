import Foundation
import Testing
import AzDevOpsKit
@testable import AzDevOps

private actor Gate {
    private var conts: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    func wait() async {
        if opened { return }
        await withCheckedContinuation { c in
            if opened { c.resume() } else { conts.append(c) }
        }
    }
    func open() {
        opened = true
        let list = conts; conts = []
        list.forEach { $0.resume() }
    }
}

@Suite @MainActor
struct CreatePullRequestAppTests {
    private static func makeRepo() throws -> CodeRepository {
        let json = """
        {
          "id": "r1",
          "name": "Mobile App",
          "project": { "id": "p1", "name": "Mobile App" },
          "defaultBranch": "refs/heads/main",
          "webUrl": "https://dev.azure.com/example/Mobile%20App/_git/Mobile%20App"
        }
        """
        return try JSONDecoder().decode(CodeRepository.self, from: Data(json.utf8))
    }

    private static func makeRef(_ name: String, oid: String = "abc1234") throws -> GitRef {
        let full = name.hasPrefix("refs/") ? name : "refs/heads/\(name)"
        let json = #"{"name":"\#(full)","objectId":"\#(oid)"}"#
        return try JSONDecoder().decode(GitRef.self, from: Data(json.utf8))
    }

    private static func makeCommit(id: String, comment: String?) throws -> GitCommit {
        let escaped = comment.map { "\"\($0.replacingOccurrences(of: "\n", with: "\\n"))\"" } ?? "null"
        let json = #"{"commitId":"\#(id)","comment":\#(escaped)}"#
        return try JSONDecoder().decode(GitCommit.self, from: Data(json.utf8))
    }

    private static func makePRJSON(id: Int, title: String, source: String, target: String, isDraft: Bool = false) -> Data {
        let json = """
        {
          "pullRequestId": \(id),
          "codeReviewId": \(id),
          "status": "active",
          "createdBy": { "id": "u1", "displayName": "Mei Lin" },
          "creationDate": "2026-12-20T00:00:00Z",
          "title": "\(title)",
          "sourceRefName": "\(source)",
          "targetRefName": "\(target)",
          "isDraft": \(isDraft ? "true" : "false"),
          "repository": { "id": "r1", "name": "Mobile App", "project": { "id": "p1", "name": "Mobile App" } }
        }
        """
        return Data(json.utf8)
    }

    private final class ScriptedTransport: Transport, @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        let handler: @Sendable (URLRequest) async throws -> (Data, Int)

        init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) {
            self.handler = handler
        }

        var requests: [URLRequest] { lock.withLock { _requests } }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { _requests.append(request) }
            let (data, code) = try await handler(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func titlePrefillLogic() throws {
        let single = [try Self.makeCommit(id: "c1", comment: "Fix token refresh\n\nAdds retry logic.")]
        #expect(CreatePullRequestModel.suggestedTitle(sourceBranch: "feature/token-fix", commitsAhead: single) == "Fix token refresh")

        let multiple = [
            try Self.makeCommit(id: "c2", comment: "Second commit"),
            try Self.makeCommit(id: "c1", comment: "First commit"),
        ]
        #expect(CreatePullRequestModel.suggestedTitle(sourceBranch: "feature/token-fix", commitsAhead: multiple) == "feature/token-fix")

        #expect(CreatePullRequestModel.suggestedTitle(sourceBranch: "refs/heads/feature/empty", commitsAhead: []) == "feature/empty")

        let blankComment = [try Self.makeCommit(id: "c3", comment: "   \n  ")]
        #expect(CreatePullRequestModel.suggestedTitle(sourceBranch: "feature/blank-msg", commitsAhead: blankComment) == "feature/blank-msg")

        #expect(
            CreatePullRequestModel.suggestedTitle(
                sourceBranch: "feature/one-fallback",
                commitsAhead: [],
                fallbackAheadCount: 1,
                fallbackCommitSubject: "Initial single commit"
            ) == "Initial single commit"
        )
    }

    @Test func detectsExistingActivePRAndPrefillsTitle() async throws {
        let repo = try Self.makeRepo()
        let mainRef = try Self.makeRef("main")
        let featureRef = try Self.makeRef("feature/existing")

        let prData = Self.makePRJSON(id: 99, title: "Existing PR", source: "refs/heads/feature/existing", target: "refs/heads/main", isDraft: true)
        let transport = ScriptedTransport { req in
            let path = req.url?.path ?? ""
            if path.hasSuffix("/pullrequests") {
                return (Data(#"{"value":["# .utf8) + prData + Data(#"]}"#.utf8), 200)
            }
            if path.hasSuffix("/diffs/commits") {
                return (Data(#"{"allChangesIncluded":true,"aheadCount":1,"behindCount":0,"changes":[{"changeType":"edit","item":{"path":"/Sources/A.swift"}}]}"#.utf8), 200)
            }
            if path.hasSuffix("/commits") {
                return (Data(#"{"value":[{"commitId":"c1","comment":"Single commit subject\n\nBody"}]}"#.utf8), 200)
            }
            return (Data(#"{"value":[]}"#.utf8), 200)
        }
        let client = AzureClient(organization: "example", token: "t", transport: transport)
        let model = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)

        await model.loadComparison()

        #expect(model.existingPR?.pullRequestId == 99)
        #expect(model.title == "Single commit subject")
        #expect(model.commitsAhead.count == 1)
        #expect(model.diffSummary?.changedFileCount == 1)
        #expect(model.canSubmit == false)
    }

    @Test func unknownResultRequeriesActivePRBeforeOfferingRetry() async throws {
        let repo = try Self.makeRepo()
        let mainRef = try Self.makeRef("main")
        let featureRef = try Self.makeRef("feature/flaky")
        let createdPR = Self.makePRJSON(id: 105, title: "Flaky PR", source: "refs/heads/feature/flaky", target: "refs/heads/main", isDraft: true)

        final class Box: @unchecked Sendable {
            var postFailed = false
            var activePRVisible = false
            var requeryFails = false
        }
        let box = Box()

        let transport = ScriptedTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "POST", path.hasSuffix("/pullrequests") {
                box.postFailed = true
                throw URLError(.networkConnectionLost)
            }
            if req.httpMethod == "GET", path.hasSuffix("/pullrequests") {
                if box.requeryFails { throw URLError(.notConnectedToInternet) }
                if box.activePRVisible {
                    return (Data(#"{"value":["# .utf8) + createdPR + Data(#"]}"#.utf8), 200)
                }
                return (Data(#"{"value":[]}"#.utf8), 200)
            }
            return (Data(#"{"value":[]}"#.utf8), 200)
        }

        let client = AzureClient(organization: "example", token: "t", transport: transport)
        let model = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)
        model.title = "Flaky PR"
        model.isDraft = true

        // Case 1: Network drops after server actually created the PR -> re-query finds it, blocks retry, exposes existingPR.
        box.activePRVisible = true
        let result1 = await model.submit(isDemo: false)
        #expect(result1 == nil)
        #expect(model.existingPR?.pullRequestId == 105)
        #expect(model.needsVerificationBeforeRetry == false)
        #expect(model.canSubmit == false)

        // Case 2: Network drops and re-query ALSO fails -> blocks retry until user explicitly re-verifies.
        let model2 = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)
        model2.title = "Flaky PR"
        box.activePRVisible = false
        box.requeryFails = true
        let result2 = await model2.submit(isDemo: false)
        #expect(result2 == nil)
        #expect(model2.existingPR == nil)
        #expect(model2.needsVerificationBeforeRetry == true)
        #expect(model2.canSubmit == false)

        // Once network returns and verification finds no PR, retry is re-enabled.
        box.requeryFails = false
        await model2.verifyAfterUnknownResult()
        #expect(model2.needsVerificationBeforeRetry == false)
        #expect(model2.existingPR == nil)
        #expect(model2.canSubmit == true)
    }

    @Test func demoModeSendsNoWritesAndShowsToast() async throws {
        let repo = try Self.makeRepo()
        let mainRef = try Self.makeRef("main")
        let featureRef = try Self.makeRef("feature/home")
        let transport = ScriptedTransport { _ in
            Issue.record("Demo mode must not send any write request")
            return (Data("{}".utf8), 200)
        }
        let client = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: transport)
        let model = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)
        model.title = "Test PR"

        let result = await model.submit(isDemo: true)
        #expect(result == nil)
        #expect(model.toastMessage == "示範模式不會建立")
        #expect(transport.requests.isEmpty)
    }

    @Test func canSubmitIsDisabledWhileAddingWorkItemIsInFlight() async throws {
        let repo = try Self.makeRepo()
        let mainRef = try Self.makeRef("main")
        let featureRef = try Self.makeRef("feature/wi-link")
        let started = Gate()
        let release = Gate()

        let transport = ScriptedTransport { req in
            let path = req.url?.path ?? ""
            if path.contains("/wit/workitems/42") {
                await started.open()
                await release.wait()
                let wi = #"{"id":42,"rev":1,"fields":{"System.Title":"Fix link","System.WorkItemType":"Task","System.State":"Active"}}"#
                return (Data(wi.utf8), 200)
            }
            if req.httpMethod == "POST", path.hasSuffix("/pullrequests") {
                Issue.record("submit must not fire while addingWorkItem is in flight")
            }
            return (Data(#"{"value":[]}"#.utf8), 200)
        }

        let client = AzureClient(organization: "example", token: "t", transport: transport)
        let model = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)
        model.title = "Link work item"
        model.workItemQuery = "42"
        #expect(model.canSubmit == true)

        let addTask = Task { await model.addWorkItem() }
        await started.wait()
        #expect(model.addingWorkItem == true)
        #expect(model.canSubmit == false)
        #expect(await model.submit(isDemo: false) == nil)

        await release.open()
        await addTask.value
        #expect(model.addingWorkItem == false)
        #expect(model.linkedWorkItems.map(\.id) == [42])
        #expect(model.canSubmit == true)
    }

    @Test func overlappingWorkItemAddsKeepInFlightFlag() async throws {
        let repo = try Self.makeRepo()
        let mainRef = try Self.makeRef("main")
        let featureRef = try Self.makeRef("feature/link")
        let started = Gate()
        let release = Gate()
        let transport = ScriptedTransport { req in
            let path = req.url?.path ?? ""
            if path.contains("/wit/workitems/42") {
                await started.open()
                await release.wait()
            }
            let id = path.contains("/workitems/43") ? 43 : 42
            let wi = #"{"id":\#(id),"rev":1,"fields":{"System.Title":"T","System.WorkItemType":"Task","System.State":"Active"}}"#
            return (Data(wi.utf8), 200)
        }
        let client = AzureClient(organization: "example", token: "t", transport: transport)
        let model = CreatePullRequestModel(repo: repo, sourceBranch: featureRef, branches: [mainRef, featureRef], stats: nil, client: client)
        model.title = "Overlap"
        model.workItemQuery = "42"
        let first = Task { await model.addWorkItem() }
        await started.wait()
        model.workItemQuery = "43"
        await model.addWorkItem()
        #expect(model.addingWorkItem == true)
        #expect(model.canSubmit == false)
        #expect(model.linkedWorkItems.isEmpty)

        await release.open()
        await first.value
        #expect(model.addingWorkItem == false)
        #expect(model.linkedWorkItems.map(\.id) == [42])
    }
}
