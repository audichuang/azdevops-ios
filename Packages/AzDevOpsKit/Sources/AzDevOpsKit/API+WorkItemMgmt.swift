import Foundation

public enum WorkItemScope: String, Sendable, CaseIterable, Identifiable {
    case assignedToMe, createdByMe, followed, recent, all
    public var id: String { rawValue }
}

extension WorkItem {
    /// Columns the work item list needs; keeps the batch response small.
    public static let listFields = [
        "System.Id", "System.Title", "System.WorkItemType", "System.State", "System.AssignedTo", "System.ChangedDate",
        "System.AreaPath", "System.IterationPath", "System.Tags", "System.TeamProject", "Microsoft.VSTS.Common.Priority",
        "Microsoft.VSTS.Scheduling.StoryPoints", "Microsoft.VSTS.Scheduling.Effort", "Microsoft.VSTS.Scheduling.Size",
    ]
    public static let effortFields = ["Microsoft.VSTS.Scheduling.StoryPoints", "Microsoft.VSTS.Scheduling.Effort", "Microsoft.VSTS.Scheduling.Size"]
    public var effortField: String? { Self.effortFields.first { fields[$0] != nil } }
    public var effort: Double? { effortField.flatMap { fields[$0]?.double } }
}

/// WIQL for the work item list. Project names go through wiqlLiteral (upstream #69).
public func workItemListWIQL(scope: WorkItemScope, projects: [String]) -> String {
    var clauses: [String] = []
    if !projects.isEmpty { clauses.append("[System.TeamProject] IN (" + projects.map(wiqlLiteral).joined(separator: ", ") + ")") }
    switch scope {
    case .assignedToMe: clauses.append("[System.AssignedTo] = @Me")
    case .createdByMe: clauses.append("[System.CreatedBy] = @Me")
    case .followed: clauses.append("[System.Id] IN (@Follows)")
    case .recent: clauses.append("[System.ChangedDate] >= @Today - 14")
    case .all: break
    }
    let whereClause = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
    return "SELECT [System.Id] FROM WorkItems" + whereClause + " ORDER BY [System.ChangedDate] DESC"
}

extension AzureClient {
    // MARK: Lists

    public func listWorkItems(scope: WorkItemScope, projects: [String], top: Int = 200) async throws -> [WorkItem] {
        let ids = try await wiql(workItemListWIQL(scope: scope, projects: projects), project: nil, top: top)
        return try await workItems(ids: ids, fields: WorkItem.listFields)
    }

    public func workItemsAssigned(to identity: IdentityRef, top: Int = 50) async throws -> [WorkItem] {
        let who = identity.uniqueName ?? identity.displayName
        let query = "SELECT [System.Id] FROM WorkItems WHERE [System.AssignedTo] = \(wiqlLiteral(who)) AND [System.State] NOT IN ('Closed', 'Done', 'Removed', 'Completed') ORDER BY [System.ChangedDate] DESC"
        return try await workItems(ids: try await wiql(query, project: nil, top: top), fields: WorkItem.listFields)
    }

    public func recentWorkItems(project: String, top: Int = 5) async throws -> [WorkItem] {
        let query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = \(wiqlLiteral(project)) ORDER BY [System.ChangedDate] DESC"
        return try await workItems(ids: try await wiql(query, project: nil, top: top), fields: WorkItem.listFields)
    }

    // MARK: Pickers

    public func classificationNodes(project: String) async throws -> [ClassificationNode] {
        try await get(url(base, "\(project)/_apis/wit/classificationnodes", ["$depth": "6"]), as: ValueList<ClassificationNode>.self).value
    }

    public func tags(project: String) async throws -> [TagInfo] {
        try await get(url(base, "\(project)/_apis/wit/tags"), as: ValueList<TagInfo>.self).value
    }

    /// Everyone on any team of the project; used as the assignee list because the identity search API rejects PATs.
    public func projectMembers(project: String) async throws -> [IdentityRef] {
        let teams = try await teams(project: project)
        var seen = Set<String>()
        var people: [IdentityRef] = []
        try await withThrowingTaskGroup(of: [TeamMember].self) { group in
            for team in teams { group.addTask { try await self.teamMembers(project: project, team: team.id) } }
            for try await members in group { for m in members where seen.insert(m.identity.id).inserted { people.append(m.identity) } }
        }
        return people.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    public func teamMembers(project: String, team: String) async throws -> [TeamMember] {
        var all: [TeamMember] = []
        var skip = 0
        while true {
            let page = try await get(url(base, "_apis/projects/\(project)/teams/\(team)/members", ["$top": "100", "$skip": String(skip)]), as: ValueList<TeamMember>.self).value
            all += page
            if page.count < 100 { return all }
            skip += page.count
        }
    }

    // MARK: Saved queries

    public func savedQueries(project: String) async throws -> [SavedQuery] {
        try await get(url(base, "\(project)/_apis/wit/queries", ["$depth": "2"]), as: ValueList<SavedQuery>.self).value
    }

    /// Runs a saved query by id. Tree and one-hop queries come back as links; the targets are returned flattened.
    public func runQuery(project: String, id: String) async throws -> QueryResult {
        struct Resp: Decodable {
            let queryType: String?; let workItems: [Ref]?; let workItemRelations: [Rel]?
            struct Ref: Decodable { let id: Int }; struct Rel: Decodable { let target: Ref? }
        }
        let r = try await get(url(base, "\(project)/_apis/wit/wiql/\(id)", ["$top": "200"]), as: Resp.self)
        var seen = Set<Int>()
        let raw = r.workItems?.map(\.id) ?? r.workItemRelations?.compactMap(\.target?.id) ?? []
        return QueryResult(ids: raw.filter { seen.insert($0).inserted }, isHierarchical: (r.queryType ?? "flat") != "flat")
    }

    // MARK: Sprints

    public func teamIterations(project: String, team: String) async throws -> [TeamIteration] {
        try await get(url(base, "\(project)/\(team)/_apis/work/teamsettings/iterations"), as: ValueList<TeamIteration>.self).value
    }

    /// Items of one iteration. The endpoint also returns linked children from other iterations, so callers filter by path.
    public func iterationWorkItems(project: String, team: String, iteration: TeamIteration) async throws -> [WorkItem] {
        struct Resp: Decodable { let workItemRelations: [Rel]?; struct Rel: Decodable { let target: Ref?; struct Ref: Decodable { let id: Int } } }
        let r = try await get(url(base, "\(project)/\(team)/_apis/work/teamsettings/iterations/\(iteration.id)/workitems"), as: Resp.self)
        var seen = Set<Int>()
        let ids = (r.workItemRelations ?? []).compactMap(\.target?.id).filter { seen.insert($0).inserted }
        return try await workItems(ids: ids, fields: WorkItem.listFields).filter { $0.string("System.IterationPath") == iteration.path }
    }

    // MARK: Item detail

    public func workItemUpdates(_ id: Int) async throws -> [WorkItemUpdate] {
        var all: [WorkItemUpdate] = []
        var skip = 0
        let pageSize = 200
        while true {
            let page: [WorkItemUpdate]
            do {
                page = try await get(
                    url(base, "_apis/wit/workItems/\(id)/updates", ["$top": String(pageSize), "$skip": String(skip)]),
                    as: ValueList<WorkItemUpdate>.self
                ).value
            } catch {
                if all.isEmpty || error is CancellationError { throw error }
                return all.sorted { $0.id < $1.id }
            }
            all += page
            if page.count < pageSize { return all.sorted { $0.id < $1.id } }
            skip += page.count
        }
    }

    /// Titles for parent, child and related items shown as link rows.
    public func linkedItems(of item: WorkItem) async throws -> [(kind: LinkKind, item: WorkItem)] {
        let links = (item.relations ?? []).compactMap { rel -> (LinkKind, Int)? in
            guard let kind = LinkKind(rawValue: rel.rel), let id = rel.url.split(separator: "/").last.flatMap({ Int($0) }) else { return nil }
            return (kind, id)
        }
        let fetched = try await workItems(ids: links.map(\.1), fields: ["System.Id", "System.Title", "System.WorkItemType", "System.State", "System.TeamProject"])
        let byId = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return links.compactMap { kind, id in byId[id].map { (kind, $0) } }
    }

    // MARK: Create

    /// Creates an item. A Markdown description may only be flagged this way on a brand new item (see AGENTS.md).
    public func createWorkItem(project: String, type: String, fields: [String: String], markdownDescription: String? = nil) async throws -> WorkItem {
        var ops = fields.sorted { $0.key < $1.key }.filter { !$0.value.isEmpty }.map { PatchOp.set($0.key, $0.value) }
        if let md = markdownDescription, !md.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ops.append(PatchOp("add", "/multilineFieldsFormat/System.Description", .string("Markdown")))
            ops.append(.set("System.Description", md))
        }
        return try decode(await data("POST", url(base, "\(project)/_apis/wit/workitems/$\(type)", version: "7.2-preview.3"), body: .jsonPatch(JSONEncoder().encode(ops))))
    }

    /// Moves the item to the recycle bin (reversible), never a permanent destroy.
    public func deleteWorkItem(_ id: Int) async throws {
        _ = try await data("DELETE", url(base, "_apis/wit/workitems/\(id)"))
    }

    // MARK: Projects

    public func projectInfo(_ project: String) async throws -> ProjectInfo {
        try await get(url(base, "_apis/projects/\(project)", ["includeCapabilities": "true"]))
    }

    public func repositories(project: String) async throws -> [ProjectRepo] {
        try await get(url(base, "\(project)/_apis/git/repositories"), as: ValueList<ProjectRepo>.self).value
    }
}

public enum LinkKind: String, Sendable {
    case parent = "System.LinkTypes.Hierarchy-Reverse"
    case child = "System.LinkTypes.Hierarchy-Forward"
    case related = "System.LinkTypes.Related"
}
