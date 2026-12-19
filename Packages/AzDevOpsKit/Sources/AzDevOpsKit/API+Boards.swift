import Foundation

public struct BoardContent: Sendable {
    public let board: Board
    public let items: [WorkItem]
    public let backlog: BacklogLevel
    public init(board: Board, items: [WorkItem], backlog: BacklogLevel) {
        self.board = board; self.items = items; self.backlog = backlog
    }
}

extension AzureClient {
    public func backlogs(project: String, team: String) async throws -> [BacklogLevel] {
        try await get(url(base, "\(project)/\(team)/_apis/work/backlogs"), as: ValueList<BacklogLevel>.self).value
            .sorted { ($0.rank ?? 0) > ($1.rank ?? 0) }
    }

    public func board(project: String, team: String, id: String) async throws -> Board {
        try await get(url(base, "\(project)/\(team)/_apis/work/boards/\(id)"))
    }

    public func teamFieldValues(project: String, team: String) async throws -> TeamFieldValues {
        try await get(url(base, "\(project)/\(team)/_apis/work/teamsettings/teamfieldvalues"))
    }

    /// Board cards from public APIs only. The web UI's kanban data provider rejects PATs (upstream #73).
    public func boardContent(project: String, team: String, backlog: BacklogLevel) async throws -> BoardContent {
        async let boardTask = board(project: project, team: team, id: backlog.name)
        async let areasTask = teamFieldValues(project: project, team: team)
        let (board, areas) = try await (boardTask, areasTask)
        let types = Set(board.columns.flatMap { $0.stateMappings.keys })
        let states = Set(board.columns.flatMap { $0.stateMappings.values })
        let areaClause = areas.values.map { "[System.AreaPath] " + ($0.includeChildren ? "UNDER " : "= ") + wiqlLiteral($0.value) }.joined(separator: " OR ")
        var query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project"
        query += " AND [System.WorkItemType] IN (" + types.sorted().map(wiqlLiteral).joined(separator: ", ") + ")"
        query += " AND [System.State] IN (" + states.sorted().map(wiqlLiteral).joined(separator: ", ") + ")"
        if !areaClause.isEmpty { query += " AND (" + areaClause + ")" }
        query += " ORDER BY [Microsoft.VSTS.Common.StackRank] ASC, [System.Id] ASC"
        let ids = try await wiql(query, project: project, team: team, top: 2000)
        var fields = ["System.Id", "System.Title", "System.WorkItemType", "System.State", "System.AssignedTo", "System.Tags",
                      "System.BoardColumn", "System.BoardColumnDone", "System.BoardLane", "System.CommentCount", "System.TeamProject",
                      "Microsoft.VSTS.Common.Priority", "Microsoft.VSTS.Scheduling.StoryPoints", "Microsoft.VSTS.Scheduling.Effort", "System.ChangedDate"]
        fields += [board.fields.columnField.referenceName, board.fields.rowField?.referenceName, board.fields.doneField?.referenceName].compactMap { $0 }
        let items = try await workItems(ids: ids, fields: Array(Set(fields)))
        return BoardContent(board: board, items: items, backlog: backlog)
    }

    /// Moves a card by writing only the board column (and done/lane) fields.
    @discardableResult
    public func moveCard(_ item: WorkItem, board: Board, to column: BoardColumn, done: Bool = false, lane: BoardRow? = nil) async throws -> WorkItem {
        var ops: [PatchOp] = []
        if let rev = item.rev { ops.append(.test(rev: rev)) }
        ops.append(.set(board.fields.columnField.referenceName, column.name))
        if let doneField = board.fields.doneField?.referenceName, column.isSplit == true {
            ops.append(.init("add", "/fields/" + doneField, .bool(done)))
        }
        if let lane, let rowField = board.fields.rowField?.referenceName { ops.append(.set(rowField, lane.name ?? "")) }
        return try await updateWorkItem(item.id, ops)
    }
}

extension Board {
    public func column(of item: WorkItem) -> String? { item.string(fields.columnField.referenceName) ?? item.string("System.BoardColumn") }
    public func isDone(_ item: WorkItem) -> Bool { fields.doneField.flatMap { item.fields[$0.referenceName] } == .bool(true) }
    public func lane(of item: WorkItem) -> String? { fields.rowField.flatMap { item.string($0.referenceName) } }
}

extension WorkItem {
    /// Local optimistic representation of moving a card on a board.
    public func moved(on board: Board, to column: BoardColumn, done: Bool = false, lane: BoardRow? = nil) -> WorkItem {
        var updates: [String: JSONValue] = [
            board.fields.columnField.referenceName: .string(column.name),
            "System.BoardColumn": .string(column.name),
        ]
        if let doneField = board.fields.doneField?.referenceName {
            updates[doneField] = .bool(column.isSplit == true ? done : false)
        }
        if let lane, let rowField = board.fields.rowField?.referenceName {
            updates[rowField] = .string(lane.name ?? "")
        }
        if let mappedState = column.stateMappings[type] {
            updates["System.State"] = .string(mappedState)
        }
        return withFields(updates)
    }
}
