import Foundation
import Testing
@testable import AzDevOpsKit

private func fixture<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).json")
    return try AzureJSON.decoder.decode(T.self, from: Data(contentsOf: url))
}

@Suite struct ManagementTests {
    let demo = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())

    @Test func classificationPathsDropStructureSegment() throws {
        let nodes: ValueList<ClassificationNode> = try fixture("classification")
        let area = try #require(nodes.value.first { $0.structureType == "area" })
        let iteration = try #require(nodes.value.first { $0.structureType == "iteration" })
        #expect(area.paths().contains("Mobile App\\iOS") && area.paths().contains("Mobile App\\Android"))
        #expect(iteration.paths().contains("Mobile App\\Iteration 1"))
        #expect(!iteration.paths().contains { $0.contains("\\Iteration\\") })
    }

    @Test func tagsAndQueriesDecode() throws {
        let tags: ValueList<TagInfo> = try fixture("tags")
        #expect(tags.value.count == 3 && !tags.value[0].name.isEmpty)
        let queries: ValueList<SavedQuery> = try fixture("queries")
        #expect(queries.value.map(\.name) == ["My Queries", "Shared Queries"])
        let shared = try #require(queries.value.last)
        #expect(shared.isFolderNode && shared.folderChildren?.count == 2)
        #expect(shared.children?.contains { $0.name == "Open Bugs" && !$0.isFolderNode && $0.folderChildren == nil } == true)
    }

    @Test func iterationsDecodeWithDatesAndFrame() throws {
        let its: ValueList<TeamIteration> = try fixture("iterations")
        let current = try #require(its.value.first { $0.frame == .current })
        #expect(current.attributes.startDate != nil && current.attributes.finishDate != nil)
        #expect(its.value.contains { $0.frame == .past } && its.value.contains { $0.frame == .future })
        let end = try #require(current.attributes.finishDate)
        #expect(current.daysLeft(now: end.addingTimeInterval(-3 * 86_400)) == 3)
        #expect(current.daysLeft(now: end.addingTimeInterval(5 * 86_400)) == 0)
    }

    @Test func updatesHideNoise() throws {
        let updates: ValueList<WorkItemUpdate> = try fixture("updates")
        #expect(updates.value.count == 7)
        let all = updates.value.flatMap(\.visibleChanges).map(\.field)
        #expect(all.contains("System.State") && all.contains("System.IterationPath"))
        #expect(!all.contains("System.Rev") && !all.contains { $0.hasPrefix("WEF_") })
        #expect(updates.value.contains { $0.relations?.added?.isEmpty == false })
    }

    @Test func projectReposAndMembersDecode() throws {
        let project: ProjectInfo = try fixture("project")
        #expect(project.processTemplate == "Agile" && project.description != nil)
        let repos: ValueList<ProjectRepo> = try fixture("repos")
        #expect(repos.value.first?.name == "Mobile App" && repos.value.first?.defaultBranch == "refs/heads/main")
        let members: ValueList<TeamMember> = try fixture("members")
        #expect(members.value.first?.isTeamAdmin == true && members.value.first?.identity.displayName == "Test User")
    }

    @Test func iterationWorkItemRelationsDecode() async throws {
        // The live payload lists parents then their children; every target id must survive.
        struct Resp: Decodable { let workItemRelations: [Rel]; struct Rel: Decodable { let target: Ref?; struct Ref: Decodable { let id: Int } } }
        let r: Resp = try fixture("iteration_workitems")
        #expect(r.workItemRelations.compactMap(\.target?.id).count == 6)
    }

    @Test func wiqlPerScope() {
        #expect(workItemListWIQL(scope: .assignedToMe, projects: []).contains("[System.AssignedTo] = @Me"))
        #expect(workItemListWIQL(scope: .createdByMe, projects: []).contains("[System.CreatedBy] = @Me"))
        #expect(workItemListWIQL(scope: .followed, projects: []).contains("IN (@Follows)"))
        #expect(workItemListWIQL(scope: .recent, projects: []).contains("@Today - 14"))
        let all = workItemListWIQL(scope: .all, projects: ["Mobile App", "Bob's"])
        #expect(all.contains("[System.TeamProject] IN ('Mobile App', 'Bob''s')") && !all.contains("@Me"))
        #expect(!workItemListWIQL(scope: .all, projects: []).contains("WHERE"))
    }

    @Test func demoFlowsDecode() async throws {
        #expect(try await demo.classificationNodes(project: "p1").count == 2)
        #expect(try await demo.tags(project: "p1").count == 6)
        let queries = try await demo.savedQueries(project: "p1")
        #expect(queries.count == 2)
        let flat = try await demo.runQuery(project: "p1", id: "q-bugs")
        #expect(!flat.isHierarchical && flat.ids.count == 7)
        let tree = try await demo.runQuery(project: "p1", id: "q-tree")
        #expect(tree.isHierarchical && tree.ids.count == 4)
        let its = try await demo.teamIterations(project: "p1", team: "t1")
        #expect(its.count == 3)
        let current = try #require(its.first { $0.frame == .current })
        let items = try await demo.iterationWorkItems(project: "p1", team: "t1", iteration: current)
        #expect(items.count == 5 && items.allSatisfy { $0.string("System.IterationPath") == current.path })
        #expect(try await demo.workItemUpdates(1402).count == 3)
        #expect(try await demo.repositories(project: "p1").count == 2)
        #expect(try await demo.projectInfo("p1").processTemplate == "Agile")
        #expect(try await demo.projectMembers(project: "p1").count == 4)
        let parent = try await demo.workItem(1402)
        let links = try await demo.linkedItems(of: parent)
        #expect(links.filter { $0.kind == .child }.count == 2)
        #expect(try await demo.listWorkItems(scope: .all, projects: []).count == 7)
    }

    @Test func createSendsMarkdownFlagOnlyOnCreate() async throws {
        final class Capture: Transport, @unchecked Sendable {
            nonisolated(unsafe) var request: URLRequest?
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                self.request = request
                let json = #"{"id": 99, "rev": 1, "fields": {"System.Title": "t"}}"#
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let capture = Capture()
        let client = AzureClient(organization: "o", token: "t", transport: capture)
        let item = try await client.createWorkItem(project: "My Project", type: "User Story", fields: ["System.Title": "Hello", "System.Tags": ""], markdownDescription: "## hi")
        #expect(item.id == 99)
        let req = try #require(capture.request)
        #expect(req.httpMethod == "POST" && req.url?.path().contains("workitems/$User%20Story") == true)
        let body = try #require(req.httpBody)
        let ops = try #require(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        let paths = ops.compactMap { $0["path"] as? String }
        #expect(paths.contains("/multilineFieldsFormat/System.Description") && paths.contains("/fields/System.Description"))
        #expect(!paths.contains("/fields/System.Tags"), "empty values are dropped")
    }

    @Test func workItemUpdatesPagesWithSkipAndSortsById() async throws {
        final class PagedTransport: Transport, @unchecked Sendable {
            nonisolated(unsafe) var skips: [String?] = []
            nonisolated(unsafe) var tops: [String?] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = try #require(request.url)
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let skip = items.first { $0.name == "$skip" }?.value
                let top = items.first { $0.name == "$top" }?.value
                skips.append(skip)
                tops.append(top)
                let skipInt = skip.flatMap(Int.init) ?? 0
                let rows: [[String: Any]]
                if skipInt == 0 {
                    // Return a full page of 200 updates in reverse order to verify sorting as well.
                    rows = (1...200).reversed().map { ["id": $0, "rev": $0] }
                } else if skipInt == 200 {
                    rows = [["id": 203, "rev": 203], ["id": 201, "rev": 201], ["id": 202, "rev": 202]]
                } else {
                    rows = []
                }
                let data = try JSONSerialization.data(withJSONObject: ["value": rows])
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let transport = PagedTransport()
        let client = AzureClient(organization: "o", token: "t", transport: transport)
        let updates = try await client.workItemUpdates(42)
        #expect(transport.tops == ["200", "200"])
        #expect(transport.skips == ["0", "200"])
        #expect(updates.count == 203)
        #expect(updates.map(\.id) == Array(1...203))
    }

    @Test func workItemUpdatesReturnsPartialSortedOnLaterPageFailureAndThrowsOnFirstPageFailure() async throws {
        final class FailingPageTransport: Transport, @unchecked Sendable {
            let failAtSkip: Int
            init(failAtSkip: Int) { self.failAtSkip = failAtSkip }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = try #require(request.url)
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let skipInt = items.first { $0.name == "$skip" }?.value.flatMap(Int.init) ?? 0
                if skipInt == failAtSkip {
                    return (Data(#"{"message":"Service Unavailable"}"#.utf8),
                            HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!)
                }
                let rows: [[String: Any]] = (1...200).reversed().map { ["id": $0, "rev": $0] }
                let data = try JSONSerialization.data(withJSONObject: ["value": rows])
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        // Page 2 fails with 503: returns sorted partial results from page 1.
        let page2FailingClient = AzureClient(organization: "o", token: "t", transport: FailingPageTransport(failAtSkip: 200))
        let partial = try await page2FailingClient.workItemUpdates(42)
        #expect(partial.count == 200)
        #expect(partial.map(\.id) == Array(1...200))

        // Page 1 fails with 503: still throws.
        let page1FailingClient = AzureClient(organization: "o", token: "t", transport: FailingPageTransport(failAtSkip: 0))
        await #expect(throws: Error.self) {
            _ = try await page1FailingClient.workItemUpdates(42)
        }
    }
}
