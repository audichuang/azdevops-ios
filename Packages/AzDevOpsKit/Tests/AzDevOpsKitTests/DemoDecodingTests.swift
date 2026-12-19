import Testing
@testable import AzDevOpsKit

@Suite struct DemoDecodingTests {
    let client = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())

    @Test func pullRequestFlowDecodes() async throws {
        let prs = try await client.pullRequests(project: nil, status: .all)
        #expect(prs.count == 6)
        let pr = try #require(prs.first)
        #expect(try await client.policyEvaluations(pr).count == 4)
        let iters = try await client.iterations(pr)
        #expect(try await client.changes(pr, iteration: iters.last!.id).count == 4)
        #expect(try await client.threads(pr).count == 3)
        #expect(try await client.fileText(repositoryId: "r1", project: "p1", path: "/Sources/Auth/TokenStore.swift", commit: "c2")?.contains("keychain") == true)
    }

    @Test func boardFlowDecodes() async throws {
        let backlogs = try await client.backlogs(project: "p1", team: "t1")
        let content = try await client.boardContent(project: "p1", team: "t1", backlog: backlogs.last!)
        #expect(content.board.columns.count == 4)
        #expect(content.items.count == 7)
        let item = try await client.workItem(1402)
        #expect(item.isMarkdown("System.Description"))
        #expect(try await client.comments(workItem: 1402, project: "p1").count == 2)

        let types = try await client.workItemTypes(project: "p1")
        #expect(types.count == 3)
        let states = try await client.workItemTypeStates(project: "p1", type: "User Story")
        #expect(states.map(\.name) == ["New", "Active", "Resolved", "Closed"])

        let active = try #require(content.board.columns.first { $0.name == "Active" })
        let expedite = try #require(content.board.rows?.first { $0.name == "Expedite" })
        let moved = item.moved(on: content.board, to: active, done: true, lane: expedite)
        #expect(content.board.column(of: moved) == "Active")
        #expect(content.board.isDone(moved))
        #expect(content.board.lane(of: moved) == "Expedite")
        #expect(moved.isMarkdown("System.Description"))
    }
}
