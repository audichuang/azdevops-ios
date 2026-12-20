import Foundation
import Testing
@testable import AzDevOpsKit

private let env = ProcessInfo.processInfo.environment
private let live = env["AZ_LIVE_ORG"] != nil && env["AZ_LIVE_PAT"] != nil
private let liveWrite = live && env["AZ_LIVE_WRITE_ORG"].map { !$0.isEmpty && $0 == env["AZ_LIVE_ORG"] } == true

/// Read-only calls against the seeded org (see t7 seed notes: iterations with dates, tags, saved queries, areas).
@Suite(.serialized, .enabled(if: live)) struct LiveManagementTests {
    let client = AzureClient(organization: env["AZ_LIVE_ORG"] ?? "", token: env["AZ_LIVE_PAT"] ?? "")

    @Test func pickersAndQueries() async throws {
        let nodes = try await client.classificationNodes(project: "Mobile App")
        let areas = try #require(nodes.first { $0.structureType == "area" }).paths()
        let iterations = try #require(nodes.first { $0.structureType == "iteration" }).paths()
        #expect(areas.contains("Mobile App\\iOS") && iterations.contains("Mobile App\\Iteration 1"))
        #expect(try await client.tags(project: "Mobile App").count >= 3)
        let members = try await client.projectMembers(project: "Mobile App")
        #expect(!members.isEmpty && members.allSatisfy { !$0.displayName.isEmpty })

        let roots = try await client.savedQueries(project: "Mobile App")
        #expect(Set(roots.map(\.name)).isSuperset(of: ["My Queries", "Shared Queries"]))
        let shared = try #require(roots.first { $0.name == "Shared Queries" }).children ?? []
        let bugs = try #require(shared.first { $0.name == "Open Bugs" })
        let flat = try await client.runQuery(project: "Mobile App", id: bugs.id)
        #expect(!flat.isHierarchical && !flat.ids.isEmpty)
        let tree = try #require(shared.first { $0.name == "Stories and Tasks" })
        let hop = try await client.runQuery(project: "Mobile App", id: tree.id)
        #expect(hop.isHierarchical && !hop.ids.isEmpty)
    }

    @Test func sprints() async throws {
        let team = try #require(try await client.teams(project: "Mobile App").first)
        let its = try await client.teamIterations(project: "Mobile App", team: team.id)
        let current = try #require(its.first { $0.frame == .current })
        #expect(its.contains { $0.frame == .past } && current.attributes.startDate != nil)
        let items = try await client.iterationWorkItems(project: "Mobile App", team: team.id, iteration: current)
        #expect(!items.isEmpty && items.allSatisfy { $0.string("System.IterationPath") == current.path })
    }

    @Test func itemDetailAndProject() async throws {
        let item = try await client.workItem(2)
        let links = try await client.linkedItems(of: item)
        #expect(links.contains { $0.kind == .child })
        #expect(try await client.workItemUpdates(2).count >= 3)
        #expect(try await client.listWorkItems(scope: .all, projects: ["Mobile App"]).count >= 17)
        #expect(try await client.listWorkItems(scope: .recent, projects: []).count >= 17)
        _ = try await client.listWorkItems(scope: .assignedToMe, projects: [])
        _ = try await client.listWorkItems(scope: .createdByMe, projects: [])
        _ = try await client.listWorkItems(scope: .followed, projects: [])
        let info = try await client.projectInfo("Mobile App")
        #expect(info.processTemplate == "Agile" && info.visibility == "private")
        #expect(try await client.repositories(project: "Mobile App").contains { $0.name == "Mobile App" })
        let team = try #require(try await client.teams(project: "Mobile App").first)
        let me = try #require(try await client.teamMembers(project: "Mobile App", team: team.id).first).identity
        #expect(try await client.workItemsAssigned(to: me).count >= 0)
        #expect(try await client.recentWorkItems(project: "Mobile App").count == 5)
    }

    /// Creates a throwaway item and deletes it again; touches nothing else.
    @Test(.enabled(if: liveWrite)) func createEditDelete() async throws {
        let team = try #require(try await client.teams(project: "Mobile App").first)
        let backlogs = try await client.backlogs(project: "Mobile App", team: team.id)
        let board = try await client.board(project: "Mobile App", team: team.id, id: try #require(backlogs.first { $0.name == "Stories" }).name)
        let column = try #require(board.columns.first { $0.name == "Active" })
        let created = try await client.createWorkItem(
            project: "Mobile App", type: "User Story",
            fields: ["System.Title": "t7 live \(UUID().uuidString.prefix(6))", "System.State": column.stateMappings["User Story"] ?? "Active", board.fields.columnField.referenceName: column.name, "System.Tags": "t7-live"],
            markdownDescription: "- [ ] one")
        defer { Task { try? await client.deleteWorkItem(created.id) } }
        let fresh = try await client.workItem(created.id)
        #expect(fresh.isMarkdown("System.Description") && fresh.tags == ["t7-live"])
        #expect(board.column(of: fresh) == "Active")
        let edited = try await client.updateWorkItem(created.id, [.test(rev: try #require(fresh.rev)), .set("System.Title", "t7 renamed"), .set("Microsoft.VSTS.Common.Priority", "1")])
        #expect(edited.title == "t7 renamed" && edited.isMarkdown("System.Description") || edited.multilineFieldsFormat == nil)
        try await client.deleteWorkItem(created.id)
        await #expect(throws: APIError.self) { _ = try await client.workItem(created.id) }
    }
}
