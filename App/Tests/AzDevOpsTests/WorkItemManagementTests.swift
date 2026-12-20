import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

private func item(_ id: Int, type: String = "User Story", state: String = "Active", assignee: String? = nil, tags: String = "", iteration: String = "P\\Sprint 1",
                  points: Double? = nil, rev: Int = 4, title: String? = nil, effortField: String = "Microsoft.VSTS.Scheduling.StoryPoints") -> WorkItem {
    var fields: [String: JSONValue] = [
        "System.Title": .string(title ?? "Item \(id)"), "System.WorkItemType": .string(type), "System.State": .string(state),
        "System.Tags": .string(tags), "System.IterationPath": .string(iteration), "System.AreaPath": .string("P"), "System.TeamProject": .string("P"),
    ]
    if let assignee { fields["System.AssignedTo"] = .object(["id": .string(assignee), "displayName": .string(assignee), "uniqueName": .string(assignee + "@x.com")]) }
    if let points { fields[effortField] = .number(points) }
    return WorkItem(id: id, rev: rev, fields: fields)
}

private let storyTypes = WorkItemStyle(list: [
    WorkItemTypeInfo(name: "User Story", states: ["New": "Proposed", "Active": "InProgress", "Resolved": "Resolved", "Closed": "Completed", "Removed": "Removed"]),
])

private extension WorkItemTypeInfo {
    init(name: String, states: [String: String]) {
        let json = #"{"name": "\#(name)", "states": [\#(states.map { #"{"name": "\#($0.key)", "category": "\#($0.value)"}"# }.joined(separator: ","))]}"#
        self = try! JSONDecoder().decode(WorkItemTypeInfo.self, from: Data(json.utf8))
    }
}

@Suite struct WorkItemEditingTests {
    @Test func unchangedDraftSendsNothing() {
        let wi = item(1, assignee: "ann", tags: "a; b", points: 3)
        #expect(WorkItemDraft(item: wi).patchOps(from: wi).isEmpty)
    }

    @Test func onlyChangedFieldsAreSentAndRevIsTestedFirst() throws {
        let wi = item(1, assignee: "ann", tags: "a; b", points: 3)
        var draft = WorkItemDraft(item: wi)
        draft.title = "  New title "
        draft.tags = ["a", "c"]
        draft.priority = 2
        let ops = draft.patchOps(from: wi)
        #expect(ops.map(\.path) == ["/rev", "/fields/System.Title", "/fields/Microsoft.VSTS.Common.Priority", "/fields/System.Tags"])
        #expect(ops[0].op == "test" && ops[0].value == .number(4))
        #expect(ops[1].value == .string("New title") && ops[3].value == .string("a; c"))
        #expect(!ops.contains { $0.path.contains("multilineFieldsFormat") || $0.path.contains("Description") })
    }

    @Test func unassigningWritesEmptyAndReassigningUsesUniqueName() {
        let wi = item(1, assignee: "ann")
        var draft = WorkItemDraft(item: wi)
        draft.assignee = nil
        #expect(draft.patchOps(from: wi).last?.value == .string(""))
        draft.assignee = IdentityRef(id: "bob", displayName: "Bob", uniqueName: "bob@x.com")
        #expect(draft.patchOps(from: wi).last?.value == .string("bob@x.com"))
    }

    @Test func effortGoesToTheFieldTheItemAlreadyHas() {
        let scrum = item(2, points: 5, effortField: "Microsoft.VSTS.Scheduling.Effort")
        var draft = WorkItemDraft(item: scrum)
        draft.effort = 8
        #expect(draft.patchOps(from: scrum).last?.path == "/fields/Microsoft.VSTS.Scheduling.Effort")
    }

    @Test func clearingPriorityAndEffortEmitsRemoveOpsWithRevTestFirst() throws {
        var fields: [String: JSONValue] = [
            "System.Title": .string("Item 10"), "System.WorkItemType": .string("User Story"), "System.State": .string("Active"),
            "System.Tags": .string(""), "System.IterationPath": .string("P\\Sprint 1"), "System.AreaPath": .string("P"), "System.TeamProject": .string("P"),
            "Microsoft.VSTS.Common.Priority": .number(2),
            "Microsoft.VSTS.Scheduling.Effort": .number(5),
        ]
        let wi = WorkItem(id: 10, rev: 7, fields: fields)
        var draft = WorkItemDraft(item: wi)
        draft.priority = nil
        draft.effort = nil

        let ops = draft.patchOps(from: wi)
        try #require(ops.count == 3)
        #expect(ops[0].op == "test" && ops[0].path == "/rev" && ops[0].value == .number(7))
        #expect(ops[1].op == "remove" && ops[1].path == "/fields/Microsoft.VSTS.Common.Priority" && ops[1].value == nil)
        #expect(ops[2].op == "remove" && ops[2].path == "/fields/Microsoft.VSTS.Scheduling.Effort" && ops[2].value == nil)

        // Verify JSON encoding omits value on remove ops
        let encoded = try JSONEncoder().encode(ops)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        #expect(json[1]["op"] as? String == "remove")
        #expect(json[1]["path"] as? String == "/fields/Microsoft.VSTS.Common.Priority")
        #expect(json[1]["value"] == nil)

        // Clearing StoryPoints when StoryPoints is the effort field
        fields.removeValue(forKey: "Microsoft.VSTS.Scheduling.Effort")
        fields["Microsoft.VSTS.Scheduling.StoryPoints"] = .number(3)
        let agile = WorkItem(id: 11, rev: 2, fields: fields)
        var agileDraft = WorkItemDraft(item: agile)
        agileDraft.effort = nil
        let agileOps = agileDraft.patchOps(from: agile)
        try #require(agileOps.count == 2)
        #expect(agileOps[0].op == "test" && agileOps[0].path == "/rev" && agileOps[0].value == .number(2))
        #expect(agileOps[1].op == "remove" && agileOps[1].path == "/fields/Microsoft.VSTS.Scheduling.StoryPoints" && agileOps[1].value == nil)
    }

    @MainActor
    @Test func invalidEffortTextBlocksSaveAndEmitsNoRemoveOp() async throws {
        final class RecordingTransport: Transport, @unchecked Sendable {
            nonisolated(unsafe) var callCount = 0
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                callCount += 1
                return (Data(#"{"id":10,"rev":8,"fields":{}}"#.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let wi = item(10, points: 5, rev: 7)
        let editModel = WorkItemEditModel(item: wi)
        #expect(editModel.draft.effortText == "5")
        #expect(editModel.draft.isEffortValid)
        #expect(editModel.effortError == nil)

        // Unparseable "." must produce no remove op and block Save.
        editModel.draft.effortText = "."
        #expect(!editModel.draft.isEffortValid)
        #expect(editModel.effortError != nil)
        #expect(editModel.ops.isEmpty)
        #expect(!editModel.canSave)

        // Even with another valid change (title), invalid effort still blocks Save and never sends remove.
        editModel.draft.title = "Updated title"
        #expect(!editModel.ops.contains { $0.op == "remove" && $0.path.contains("StoryPoints") })
        #expect(!editModel.canSave)

        let transport = RecordingTransport()
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let saved = await editModel.save(client: client, isDemo: false)
        #expect(saved == nil)
        #expect(transport.callCount == 0)

        // Non-numeric text also blocks Save.
        editModel.draft.effortText = "abc"
        #expect(!editModel.draft.isEffortValid)
        #expect(!editModel.canSave)

        // Empty string explicitly removes StoryPoints and re-enables Save.
        editModel.draft.effortText = ""
        #expect(editModel.draft.isEffortValid)
        #expect(editModel.effortError == nil)
        #expect(editModel.ops.contains { $0.op == "remove" && $0.path == "/fields/Microsoft.VSTS.Scheduling.StoryPoints" })
        #expect(editModel.canSave)
    }

    @Test func tagsAreTrimmedDeduplicatedAndSemicolonFree() {
        #expect(WorkItemDraft.adding(tag: "  ios ", to: ["a"]) == ["a", "ios"])
        #expect(WorkItemDraft.adding(tag: "IOS", to: ["ios"]) == ["ios"])
        #expect(WorkItemDraft.adding(tag: "a;b", to: []) == ["a b"])
        #expect(WorkItemDraft.adding(tag: "   ", to: ["x"]) == ["x"])
    }

    @Test func creatableTypesHideTestArtifacts() {
        var meta = ProjectMetadata()
        meta.types = ["Bug", "Test Plan", "User Story", "Shared Steps"].map { WorkItemTypeInfo(name: $0, states: [:]) }
        #expect(meta.creatableTypes.map(\.name) == ["Bug", "User Story"])
        #expect(meta.defaultType == "User Story")
    }

    @MainActor
    @Test func editModelDiffsAgainstCapturedBaseRevAndKeepsDraftOn412() async throws {
        final class ConflictTransport: Transport, @unchecked Sendable {
            nonisolated(unsafe) var capturedOps: [[String: Any]] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                if let body = request.httpBody,
                   let ops = try? JSONSerialization.jsonObject(with: body) as? [[String: Any]] {
                    capturedOps = ops
                }
                return (Data(#"{"message":"Revision mismatch"}"#.utf8),
                        HTTPURLResponse(url: request.url!, statusCode: 412, httpVersion: nil, headerFields: nil)!)
            }
        }
        let base = item(42, assignee: "ann", tags: "ios; v1", rev: 4, title: "Original")
        let editModel = WorkItemEditModel(item: base)
        editModel.draft.title = "Edited locally"

        // Ops must test the captured base rev (4) and touch only the changed title.
        let ops = editModel.ops
        try #require(ops.count == 2)
        #expect(ops[0].op == "test" && ops[0].path == "/rev" && ops[0].value == .number(4))
        #expect(ops[1].path == "/fields/System.Title" && ops[1].value == .string("Edited locally"))

        let transport = ConflictTransport()
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let saved = await editModel.save(client: client, isDemo: false)
        #expect(saved == nil)
        #expect(editModel.draft.title == "Edited locally", "draft must be preserved on 412")
        #expect(editModel.draft.tags == ["ios", "v1"])
        #expect(editModel.error?.contains("已被別人更新") == true)
        #expect(transport.capturedOps.first?["path"] as? String == "/rev")
        #expect(transport.capturedOps.first?["value"] as? Int == 4)
    }

    @MainActor
    @Test func cardDetailDisablesEditingUntilFullItemLoads() async throws {
        final class PartialThenFullTransport: Transport, @unchecked Sendable {
            let shouldFail: Bool
            init(shouldFail: Bool) { self.shouldFail = shouldFail }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                if path.hasSuffix("/workitems/7") {
                    if shouldFail {
                        return (Data(#"{"message":"boom"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
                    }
                    let json = #"{"id":7,"rev":5,"fields":{"System.Title":"Full","System.WorkItemType":"User Story","System.State":"Active","System.Tags":"keep-me","System.TeamProject":"P"}}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/comments") {
                    return (Data(#"{"comments":[],"totalCount":0}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let cardStub = item(7, tags: "", rev: 4, title: "Partial card")
        let failingModel = CardDetailModel(item: cardStub)
        #expect(!failingModel.canEditFields)
        await failingModel.load(AzureClient(organization: "org", token: "t", transport: PartialThenFullTransport(shouldFail: true)), fallbackProject: "P", cachedTypeInfo: nil)
        #expect(!failingModel.canEditFields, "editing stays disabled when full item load fails")

        let okModel = CardDetailModel(item: cardStub)
        #expect(!okModel.canEditFields)
        await okModel.load(AzureClient(organization: "org", token: "t", transport: PartialThenFullTransport(shouldFail: false)), fallbackProject: "P", cachedTypeInfo: nil)
        #expect(okModel.canEditFields)
        #expect(okModel.item.rev == 5 && okModel.item.tags == ["keep-me"])
    }

    @MainActor
    @Test func newWorkItemKeepsFirstLoadTagsClearsOnProjectSwitchAndIgnoresStaleLoad() async throws {
        actor Gate {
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
        final class ProjectMetaTransport: Transport, @unchecked Sendable {
            let projAGate = Gate()
            let projAStarted = Gate()
            let projBGate = Gate()
            let projBStarted = Gate()
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                if path.contains("/ProjA/") && path.hasSuffix("/workitemtypes") {
                    await projAStarted.open()
                    await projAGate.wait()
                    return (Data(#"{"value":[{"name":"User Story"}]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/ProjB/") && path.hasSuffix("/workitemtypes") {
                    await projBStarted.open()
                    await projBGate.wait()
                    return (Data(#"{"value":[{"name":"Product Backlog Item"}]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = ProjectMetaTransport()
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let form = NewWorkItemModel()
        form.project = "ProjA"
        form.title = "My new item"
        form.tags = ["typed-early"]

        // First load starts: cannot create yet, user tags stay intact.
        let loadA = Task { await form.loadMeta(client: client) }
        await transport.projAStarted.wait()
        #expect(!form.canCreate, "cannot create while initial metadata is loading")
        await transport.projAGate.open()
        await loadA.value
        #expect(form.type == "User Story")
        #expect(form.tags == ["typed-early"], "first load must not wipe user-entered tags")
        #expect(form.canCreate)

        // Populate project-dependent fields, then switch to ProjB.
        form.assignee = IdentityRef(id: "u1", displayName: "Ann")
        form.area = "ProjA\\iOS"
        form.iteration = "ProjA\\Sprint 1"

        form.project = "ProjB"
        let loadB = Task { await form.loadMeta(client: client) }
        await transport.projBStarted.wait()
        #expect(form.type.isEmpty, "stale type must be cleared immediately on project switch")
        #expect(form.assignee == nil && form.area.isEmpty && form.iteration.isEmpty && form.tags.isEmpty)
        #expect(!form.canCreate, "create must stay disabled until ProjB metadata finishes")

        // Also test a stale load race: start a slow load for ProjB (already in flight), then switch back to ProjA which completes immediately.
        let freshTransport = ProjectMetaTransport()
        await freshTransport.projAGate.open() // ProjA finishes immediately
        let raceClient = AzureClient(organization: "org", token: "t", transport: freshTransport)
        let raceForm = NewWorkItemModel()
        raceForm.project = "ProjB"
        raceForm.title = "Race test"
        let slowB = Task { await raceForm.loadMeta(client: raceClient) }
        await freshTransport.projBStarted.wait()

        // Switch to ProjA while ProjB is still in flight.
        raceForm.project = "ProjA"
        await raceForm.loadMeta(client: raceClient)
        #expect(raceForm.type == "User Story")
        #expect(raceForm.canCreate)

        // Now release slow ProjB; its stale result must be ignored.
        await freshTransport.projBGate.open()
        await slowB.value
        #expect(raceForm.project == "ProjA")
        #expect(raceForm.type == "User Story")
        #expect(raceForm.canCreate)

        // Clean up first loadB task.
        await transport.projBGate.open()
        await loadB.value
        #expect(form.type == "Product Backlog Item")
        #expect(form.canCreate)
    }
}

@Suite struct WorkItemListTests {
    let items = [item(1, type: "Bug", assignee: "ann"), item(2, state: "New"), item(3, type: "Bug", state: "New", assignee: "bob", title: "Crash on launch")]

    @Test func filtersCombineAndSearchMatchesTitleAndId() {
        var f = WorkItemListFilter()
        f.type = "Bug"
        #expect(f.apply(items).map(\.id) == [1, 3])
        f.state = "New"
        #expect(f.apply(items).map(\.id) == [3])
        f = WorkItemListFilter(assignee: WorkItemListFilter.unassigned)
        #expect(f.apply(items).map(\.id) == [2])
        f = WorkItemListFilter(search: "crash")
        #expect(f.apply(items).map(\.id) == [3])
        f = WorkItemListFilter(search: "#2")
        #expect(f.apply(items).map(\.id) == [2])
        #expect(WorkItemListFilter(type: "Bug").isActive && !WorkItemListFilter(search: "x").isActive)
    }

    @Test func optionsAreUniqueAndSorted() {
        #expect(WorkItemListFilter.options(items) { $0.type } == ["Bug", "User Story"])
        #expect(WorkItemListFilter.options(items) { $0.assignedTo?.displayName } == ["ann", "bob"])
    }

    @Test func queryFoldersFlattenWithPathCaption() throws {
        let json = #"{"id":"r","name":"Shared","isFolder":true,"children":[{"id":"q1","name":"A","isFolder":false,"queryType":"flat"},{"id":"f","name":"Sub","isFolder":true,"children":[{"id":"q2","name":"B","isFolder":false,"queryType":"tree"}]}]}"#
        let root = try JSONDecoder().decode(SavedQuery.self, from: Data(json.utf8))
        let leaves = QueriesSidebar.leaves(of: root)
        #expect(leaves.map(\.query.name) == ["A", "B"] && leaves.map(\.folder) == ["", "Sub"])
    }
}

@Suite struct SprintAndHistoryTests {
    @Test func progressCountsCompletedAndSkipsRemoved() {
        let items = [
            item(1, state: "Closed", points: 5), item(2, state: "Active", points: 3), item(3, state: "New", points: 2),
            item(4, state: "Removed", points: 8), item(5, state: "Closed"),
        ]
        let s = SprintSummary(items: items, style: storyTypes)
        #expect(s.total == 4 && s.done == 2)
        #expect(s.totalPoints == 10 && s.donePoints == 5)
        #expect(abs(s.fraction - 0.5) < 0.001 && abs(s.pointsFraction - 0.5) < 0.001)
        #expect(s.groups.map(\.state) == ["New", "Active", "Closed", "Removed"], "ordered by state category")
    }

    @Test func emptySprintHasZeroProgress() {
        let s = SprintSummary(items: [], style: storyTypes)
        #expect(s.total == 0 && s.fraction == 0 && s.pointsFraction == 0 && s.groups.isEmpty)
    }

    @Test func historyLinesShowChangesAndHideNoise() throws {
        let json = #"""
        {"id": 3, "rev": 3, "fields": {"System.State": {"oldValue": "New", "newValue": "Active"}, "System.Rev": {"newValue": 3},
         "System.AssignedTo": {"newValue": {"displayName": "Ann", "id": "a"}}, "System.Tags": {"oldValue": "x", "newValue": ""},
         "WEF_ABC_Kanban.Column": {"newValue": "Active"}}, "relations": {"added": [{"rel": "System.LinkTypes.Related", "url": "https://x/1"}]}}
        """#
        let update = try AzureJSON.decoder.decode(WorkItemUpdate.self, from: Data(json.utf8))
        let lines = HistoryFormat.lines(for: update)
        #expect(lines.contains("狀態：New → Active") && lines.contains("負責人：Ann") && lines.contains("標籤：x → （清空）") && lines.contains("新增連結"))
        #expect(lines.count == 4)
    }

    @MainActor
    @Test func switchingTeamClearsSelectedSprintAndDetailKeyIncludesTeamId() throws {
        let project = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"p1","name":"P"}"#.utf8))
        let teamA = try JSONDecoder().decode(Team.self, from: Data(#"{"id":"tA","name":"Team A"}"#.utf8))
        let teamB = try JSONDecoder().decode(Team.self, from: Data(#"{"id":"tB","name":"Team B"}"#.utf8))
        let sprint = try JSONDecoder().decode(TeamIteration.self, from: Data(#"{"id":"iter-1","name":"Sprint 1","path":"P\\Sprint 1","attributes":{"timeFrame":"current"}}"#.utf8))

        let model = WorkItemsModel()
        model.updateSprintContext(project: project, team: teamA)
        model.selectedSprint = sprint
        // Refreshing the same team preserves the selected sprint.
        model.updateSprintContext(project: project, team: teamA)
        #expect(model.selectedSprint?.id == "iter-1")

        // Switching team within the same project clears selectedSprint.
        model.updateSprintContext(project: project, team: teamB)
        #expect(model.selectedSprint == nil)
        #expect(model.sprintContext?.team.id == "tB")

        // Detail keys for the same iteration under different teams must be distinct.
        let keyA = SprintDetailKey(teamId: teamA.id, sprintId: sprint.id)
        let keyB = SprintDetailKey(teamId: teamB.id, sprintId: sprint.id)
        #expect(keyA != keyB)
    }

    @MainActor
    @Test func staleLoadIterationsResponseDoesNotOverwriteNewlySelectedTeam() async throws {
        actor Gate {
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

        final class SprintRaceTransport: Transport, @unchecked Sendable {
            var teamAStarted = Gate()
            var teamAGate = Gate()
            nonisolated(unsafe) var failTeamA = false

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                if path.contains("/tA/") {
                    await teamAStarted.open()
                    await teamAGate.wait()
                    if failTeamA {
                        return (Data(#"{"message":"Team A error"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
                    }
                    let json = #"{"value":[{"id":"iter-A","name":"Sprint A","path":"P\\Sprint A","attributes":{"timeFrame":"current"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                let json = #"{"value":[{"id":"iter-B","name":"Sprint B","path":"P\\Sprint B","attributes":{"timeFrame":"current"}}]}"#
                return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let project = try JSONDecoder().decode(Project.self, from: Data(#"{"id":"p1","name":"P"}"#.utf8))
        let teamA = try JSONDecoder().decode(Team.self, from: Data(#"{"id":"tA","name":"Team A"}"#.utf8))
        let teamB = try JSONDecoder().decode(Team.self, from: Data(#"{"id":"tB","name":"Team B"}"#.utf8))

        // 1. Stale success response from Team A must not overwrite Team B.
        do {
            let transport = SprintRaceTransport()
            let client = AzureClient(organization: "org", token: "t", transport: transport)
            let workItems = WorkItemsModel()
            let sidebar = SprintsSidebarModel()
            sidebar.project = project
            sidebar.team = teamA

            let staleRefresh = Task { await sidebar.loadIterations(client: client, workItems: workItems) }
            await transport.teamAStarted.wait()

            sidebar.team = teamB
            await sidebar.loadIterations(client: client, workItems: workItems)
            #expect(sidebar.iterations.value?.map(\.id) == ["iter-B"])
            #expect(workItems.sprintContext?.team.id == "tB")

            await transport.teamAGate.open()
            await staleRefresh.value
            #expect(sidebar.iterations.value?.map(\.id) == ["iter-B"], "stale success must not overwrite newly selected team")
            #expect(workItems.sprintContext?.team.id == "tB")
        }

        // 2. Stale failure response from Team A must not overwrite Team B with .failed.
        do {
            let transport = SprintRaceTransport()
            transport.failTeamA = true
            let client = AzureClient(organization: "org", token: "t", transport: transport)
            let workItems = WorkItemsModel()
            let sidebar = SprintsSidebarModel()
            sidebar.project = project
            sidebar.team = teamA

            let staleRefresh = Task { await sidebar.loadIterations(client: client, workItems: workItems) }
            await transport.teamAStarted.wait()

            sidebar.team = teamB
            await sidebar.loadIterations(client: client, workItems: workItems)
            #expect(sidebar.iterations.value?.map(\.id) == ["iter-B"])

            await transport.teamAGate.open()
            await staleRefresh.value
            #expect(sidebar.iterations.value?.map(\.id) == ["iter-B"], "stale failure must not overwrite newly selected team")
            #expect(workItems.sprintContext?.team.id == "tB")
        }
    }
}

@MainActor @Suite struct BoardManagementTests {
    func model() throws -> BoardsModel {
        let boardJSON = #"""
        {"id": "b", "name": "Stories", "columns": [
          {"id": "c1", "name": "New", "stateMappings": {"User Story": "New", "Bug": "New"}},
          {"id": "c2", "name": "Doing", "stateMappings": {"User Story": "Active"}}],
         "fields": {"columnField": {"referenceName": "WEF_X_Kanban.Column"}}}
        """#
        let board = try JSONDecoder().decode(Board.self, from: Data(boardJSON.utf8))
        let backlog = try JSONDecoder().decode(BacklogLevel.self, from: Data(#"{"id": "r", "name": "Stories", "workItemTypes": [{"name": "User Story"}, {"name": "Bug"}, {"name": "Epic"}]}"#.utf8))
        let m = BoardsModel(defaults: UserDefaults(suiteName: "board-mgmt-\(UUID())")!)
        m.selectedBacklog = backlog
        m.boardState = .loaded(BoardContent(board: board, items: [
            item(1, assignee: "ann", tags: "ios; ui", iteration: "P\\Sprint 1"), item(2, type: "Bug", tags: "crash", iteration: "P\\Sprint 2"),
            item(3, assignee: "bob", tags: "ios", title: "Alpha"),
        ], backlog: backlog))
        return m
    }

    @Test func filterNarrowsBoardInPlaceAndComposesWithKeyword() throws {
        let m = try model()
        #expect(m.filteredItems(search: "").count == 3)
        m.filter.tag = "ios"
        #expect(m.filteredItems(search: "").map(\.id) == [1, 3])
        m.filter.assignee = "bob"
        #expect(m.filteredItems(search: "").map(\.id) == [3])
        m.filter = BoardFilter(iterationPath: "P\\Sprint 2")
        #expect(m.filteredItems(search: "").map(\.id) == [2])
        m.filter = BoardFilter(type: "Bug", tag: "ios")
        #expect(m.filteredItems(search: "").isEmpty)
        m.filter = BoardFilter(assignee: BoardFilter.unassigned)
        #expect(m.filteredItems(search: "").map(\.id) == [2])
        m.filter = BoardFilter(tag: "ios")
        #expect(m.filteredItems(search: "alpha").map(\.id) == [3])
        #expect(m.filter.activeCount == 1)
    }

    @Test func quickCreateTypesFollowBacklogAndColumnMapping() throws {
        let m = try model()
        let columns = try #require(m.content?.board.columns)
        #expect(m.creatableTypes(in: columns[0]) == ["User Story", "Bug"], "Epic is in the backlog but the column has no state for it")
        #expect(m.creatableTypes(in: columns[1]) == ["User Story"])
    }

    @Test func quickCreateSendsStateFromColumnMappingAndColumnField() async throws {
        final class Capture: Transport, @unchecked Sendable {
            nonisolated(unsafe) var bodies: [[[String: Any]]] = []
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let path = request.url!.path()
                var json = "{}"
                if request.httpMethod == "POST", path.contains("/workitems/") {
                    bodies.append((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [[String: Any]]) ?? [])
                    json = #"{"id": 50, "rev": 1, "fields": {}}"#
                } else if path.hasSuffix("/teamfieldvalues") { json = #"{"defaultValue": "P\\Team", "values": []}"# }
                else if path.hasSuffix("/wiql") { json = #"{"workItems": []}"# }
                else if path.contains("/work/boards/") { json = #"{"id": "b", "name": "Stories", "columns": [], "fields": {"columnField": {"referenceName": "WEF_X_Kanban.Column"}}}"# }
                else if path.hasSuffix("/workitemsbatch") { json = #"{"value": []}"# }
                return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let capture = Capture()
        let client = AzureClient(organization: "org", token: "t", transport: capture)
        let m = try model()
        m.selectedProject = try JSONDecoder().decode(Project.self, from: Data(#"{"id": "p", "name": "P"}"#.utf8))
        m.selectedTeam = try JSONDecoder().decode(Team.self, from: Data(#"{"id": "t", "name": "T"}"#.utf8))
        let doing = try #require(m.content?.board.columns.last)
        try await m.quickCreate(title: " New card ", type: "User Story", column: doing, client: client)
        let ops = try #require(capture.bodies.first)
        func value(_ path: String) -> String? { ops.first { $0["path"] as? String == path }?["value"] as? String }
        #expect(value("/fields/System.Title") == "New card" && value("/fields/System.State") == "Active")
        #expect(value("/fields/WEF_X_Kanban.Column") == "Doing" && value("/fields/System.AreaPath") == "P\\Team")
    }
}
