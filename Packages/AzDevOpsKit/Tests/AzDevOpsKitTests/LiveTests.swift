import Foundation
import Testing
@testable import AzDevOpsKit

/// Runs against a real organization. Skipped unless AZ_LIVE_ORG and AZ_LIVE_PAT are set.
/// Expects the data created by the seed scripts (projects "Mobile App" and "Platform").
private let env = ProcessInfo.processInfo.environment
private let live = env["AZ_LIVE_ORG"] != nil && env["AZ_LIVE_PAT"] != nil
private let liveWrite = live && env["AZ_LIVE_WRITE_ORG"].map { !$0.isEmpty && $0 == env["AZ_LIVE_ORG"] } == true

@Suite(.serialized, .enabled(if: live)) struct LiveTests {
    let client = AzureClient(organization: env["AZ_LIVE_ORG"] ?? "", token: env["AZ_LIVE_PAT"] ?? "")

    func pr(titled part: String) async throws -> PullRequest {
        try #require(try await client.pullRequests(project: nil, status: .all).first { $0.title.contains(part) })
    }

    @Test func accountAndProjects() async throws {
        let me = try await client.profile()
        #expect(!me.id.isEmpty && !me.displayName.isEmpty)
        let projects = try await client.projects()
        #expect(projects.map(\.name).contains("Mobile App") && projects.map(\.name).contains("Platform"))
        let teams = try await client.teams(project: "Mobile App")
        #expect(!teams.isEmpty)
        let myId = try await client.myIdentityId()
        let names = try await client.identityNames([myId])
        #expect(names[myId.lowercased()]?.isEmpty == false)
    }

    @Test func pullRequestReads() async throws {
        let all = try await client.pullRequests(project: nil, status: .all)
        #expect(all.count >= 9)
        #expect(Set(all.map(\.status)).isSuperset(of: ["active", "completed", "abandoned"]))
        #expect(all.contains { $0.isDraft == true })
        #expect(all.contains { $0.mergeStatus == "conflicts" })
        #expect(Set(all.map(\.projectName)) == ["Mobile App", "Platform"])
        let perProject = try await client.pullRequests(project: "Mobile App", status: .active)
        #expect(!perProject.isEmpty && perProject.allSatisfy { $0.projectName == "Mobile App" && $0.status == "active" })

        let listed = try await pr(titled: "Login revamp")
        let one = try await client.pullRequest(project: listed.projectName, id: listed.pullRequestId)
        #expect(one.description?.contains("Release checklist") == true)
        #expect(one.reviewers?.first?.voteValue == .approved)
        #expect(one.labels?.isEmpty == false)
        // Avatars fetched by descriptor or id must return image bytes, not JSON.
        let desc = try #require(one.createdBy.descriptor)
        let byDesc = try await client.avatar(descriptorOrId: desc)
        #expect(byDesc.starts(with: [0x89, 0x50, 0x4E, 0x47]) || byDesc.starts(with: [0xFF, 0xD8]))
        let byId = try await client.avatar(descriptorOrId: one.createdBy.id)
        #expect(byId.starts(with: [0x89, 0x50, 0x4E, 0x47]) || byId.starts(with: [0xFF, 0xD8]))

        // Evaluations only exist for PRs created after the branch policies, hence a dedicated PR.
        let policies = try await client.policyEvaluations(try await pr(titled: "Policy check"))
        #expect(policies.count >= 2 && policies.contains { $0.configuration.type.id == PolicyEvaluation.mergeStrategyTypeId })
        let iters = try await client.iterations(one)
        #expect(!iters.isEmpty)
        let changes = try await client.changes(one, iteration: iters.last!.id)
        #expect(changes.count >= 2)
        let cleanup = try await pr(titled: "Remove legacy")
        let cIters = try await client.iterations(cleanup)
        let cChanges = try await client.changes(cleanup, iteration: cIters.last!.id)
        let types = Set(cChanges.map(\.changeType))
        #expect(types.contains("delete") && types.contains { $0.contains("rename") }, "got \(types)")
        #expect(cChanges.allSatisfy { $0.item.path != nil }, "deleted entries must keep a path")

        let threads = try await client.threads(one)
        #expect(Set(threads.map(\.threadStatus)).isSuperset(of: [.active, .fixed, .wontFix]))
        #expect(threads.contains { $0.threadContext?.filePath == "/src/Login.swift" && $0.comments.count == 3 })

        let sha = try #require(iters.last?.sourceRefCommit?.commitId)
        let text = try await client.fileText(repositoryId: one.repository.id, project: one.projectName, path: "/src/Keychain.swift", commit: sha)
        #expect(text?.contains("enum Keychain") == true)
        let missing = try await client.fileText(repositoryId: one.repository.id, project: one.projectName, path: "/src/Nope.swift", commit: sha)
        #expect(missing == nil)
    }

    @Test func boardsAndWorkItems() async throws {
        let backlogs = try await client.backlogs(project: "Mobile App", team: "Mobile App Team")
        let stories = try #require(backlogs.first { $0.name == "Stories" })
        let board = try await client.board(project: "Mobile App", team: "Mobile App Team", id: stories.name)
        #expect(board.columns.contains { $0.isSplit == true && $0.itemLimit != nil })
        #expect(board.rows?.contains { $0.name == "Expedite" } == true)
        let areas = try await client.teamFieldValues(project: "Mobile App", team: "Mobile App Team")
        #expect(!areas.values.isEmpty)
        let content = try await client.boardContent(project: "Mobile App", team: "Mobile App Team", backlog: stories)
        #expect(content.items.count >= 8)
        #expect(content.items.contains { board.column(of: $0) == "In Review" })
        #expect(content.items.contains { board.isDone($0) })
        #expect(content.items.contains { board.lane(of: $0) == "Expedite" })
        #expect(content.childItems[1]?.count == 1)
        #expect(content.childItems[2]?.count == 2)

        let item = try await client.workItem(1)
        #expect(item.isMarkdown("System.Description") && item.isMarkdown("Microsoft.VSTS.Common.AcceptanceCriteria"))
        #expect(item.string("System.Description")?.contains("Release checklist") == true)
        let html = try await client.workItem(3)
        #expect(!html.isMarkdown("System.Description"))
        let tree = try await client.workItem(2)
        #expect(tree.relations?.isEmpty == false)
        let batch = try await client.workItems(ids: [1, 2, 3, 14], expandRelations: true)
        #expect(batch.map(\.id) == [1, 2, 3, 14])
        let batchFields = try await client.workItems(ids: [3, 1], fields: ["System.Title"])
        #expect(batchFields.map(\.id) == [3, 1])

        let comments = try await client.comments(workItem: 2, project: "Mobile App")
        #expect(comments.count == 2 && comments.allSatisfy(\.isMarkdown))
        let htmlComments = try await client.comments(workItem: 4, project: "Mobile App")
        #expect(htmlComments.count == 1 && !htmlComments[0].isMarkdown)

        let platform = try await client.teams(project: "Platform")
        let pBacklogs = try await client.backlogs(project: "Platform", team: platform[0].name)
        #expect(!pBacklogs.isEmpty)
        #expect(try await client.workItems(ids: [18, 19]).count == 2)
        let ids = try await client.wiql("SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.Title] = " + wiqlLiteral("It's not there"), project: "Mobile App")
        #expect(ids.isEmpty)
    }

    /// Mutates the org: adds a thread to the "perf" PR and toggles a task in work item 11 (and back).
    @Test(.enabled(if: liveWrite)) func writeRoundTrip() async throws {
        // Verify seed markers before performing any write so a misconfigured org is never mutated.
        let projects = try await client.projects()
        try #require(projects.contains { $0.name == "Mobile App" }, "Seed project 'Mobile App' missing")
        let target = try await pr(titled: "Perf: cache")
        let field = "System.Description"
        let before = try await client.workItem(11)
        try #require(before.isMarkdown(field), "Work item 11 Description must be Markdown")
        let text = try #require(before.string(field))
        try #require(text.contains("- [ ] Build"), "Work item 11 Description missing '- [ ] Build'")

        let stamp = UUID().uuidString.prefix(6)
        let thread = try await client.createThread(target, markdown: "Live test **\(stamp)**")
        let first = try #require(thread.comments.first)
        let edited = try await client.editComment(target, thread: thread.id, comment: first.id, markdown: "Edited \(stamp)\n\n- [ ] a")
        #expect(edited.content?.hasPrefix("Edited") == true)
        let reply = try await client.reply(target, thread: thread.id, parent: first.id, markdown: "reply")
        #expect(reply.parentCommentId == first.id)
        try await client.setThreadStatus(target, thread: thread.id, status: .fixed)
        let after = try #require(try await client.threads(target).first { $0.id == thread.id })
        #expect(after.threadStatus == .fixed && after.comments.count == 2)

        let toggled = try await client.updateWorkItem(11, [.test(rev: try #require(before.rev)), .set(field, text.replacingOccurrences(of: "- [ ] Build", with: "- [x] Build"))])
        #expect(toggled.string(field)?.contains("- [x] Build") == true)
        #expect(toggled.isMarkdown(field), "format must stay markdown")
        // A stale rev must be rejected by the test op.
        await #expect(throws: APIError.self) { _ = try await client.updateWorkItem(11, [.test(rev: try #require(before.rev)), .set(field, text)]) }
        _ = try await client.updateWorkItem(11, [.test(rev: try #require(toggled.rev)), .set(field, text)])

        let c = try await client.addComment(workItem: 11, project: "Mobile App", markdown: "live \(stamp)")
        #expect(c.isMarkdown)
        _ = try await client.editComment(workItem: 11, project: "Mobile App", comment: c.id, text: "live edited", markdown: true)
        try await client.deleteComment(workItem: 11, project: "Mobile App", comment: c.id)
    }
}
