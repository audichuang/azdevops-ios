import SwiftUI
import Observation
import AzDevOpsKit

struct MoveToast: Identifiable, Equatable {
    let id = UUID()
    let cardId: Int
    let columnId: String
    let text: String
}

@MainActor @Observable
final class BoardsModel {
    var projects: [Project] = []
    var teams: [Team] = []
    var backlogs: [BacklogLevel] = []

    var selectedProject: Project?
    var selectedTeam: Team?
    var selectedBacklog: BacklogLevel?

    var boardState: Loadable<BoardContent> = .loading
    var workItemTypes: [String: WorkItemTypeInfo] = [:]
    var selectedCard: WorkItem?
    var moveError: String?
    var demoNotice: String?
    /// Shown after a successful card move so the card that left this column is not just "gone".
    var moveToast: MoveToast?
    private var toastTask: Task<Void, Never>?
    var filter = BoardFilter()
    var iterations: [TeamIteration] = []

    private var didHandleLaunchCard = false
    private var noticeTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?
    private var loadGeneration = 0
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ suffix: String, org: String) -> String { "boards.\(org).\(suffix)" }

    private func beginLoad() -> Int {
        loadGeneration += 1
        return loadGeneration
    }

    private func isCurrent(_ generation: Int) -> Bool {
        generation == loadGeneration && !Task.isCancelled
    }

    /// Runs a picker-driven selection change, cancelling any prior in-flight picker task.
    func runSelection(_ operation: @escaping @MainActor () async -> Void) {
        selectionTask?.cancel()
        selectionTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    func bootstrap(client: AzureClient, visibleProjectIds: Set<String>) async {
        guard !Task.isCancelled else { return }
        selectionTask?.cancel()
        let gen = beginLoad()
        boardState = .loading
        do {
            let fetched = try await client.projects()
            guard isCurrent(gen) else { return }
            let filtered = visibleProjectIds.isEmpty ? fetched : fetched.filter { visibleProjectIds.contains($0.id) }
            projects = filtered.isEmpty ? fetched : filtered
            guard !projects.isEmpty else {
                teams = []; backlogs = []; selectedProject = nil; selectedTeam = nil; selectedBacklog = nil
                return
            }
            let savedId = defaults.string(forKey: key("projectId", org: client.organization))
            let project = projects.first { $0.id == savedId } ?? projects[0]
            await selectProject(project, client: client, initial: true, generation: gen)
        } catch {
            if isCurrent(gen), !(error is CancellationError) { boardState = .failed(error) }
        }
    }

    func selectProject(_ project: Project, client: AzureClient, initial: Bool = false) async {
        await selectProject(project, client: client, initial: initial, generation: nil)
    }

    private func selectProject(_ project: Project, client: AzureClient, initial: Bool, generation: Int?) async {
        guard !Task.isCancelled else { return }
        let gen: Int
        if let generation {
            guard isCurrent(generation) else { return }
            gen = generation
        } else {
            gen = beginLoad()
        }
        selectedProject = project
        defaults.set(project.id, forKey: key("projectId", org: client.organization))
        teams = []; backlogs = []; selectedTeam = nil; selectedBacklog = nil
        iterations = []; filter = BoardFilter()
        boardState = .loading
        do {
            async let fetchedTeams = client.teams(project: project.id)
            async let fetchedTypes = try? client.workItemTypes(project: project.id)
            let teamList = try await fetchedTeams.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let typeList = await fetchedTypes ?? []
            guard isCurrent(gen) else { return }
            teams = teamList
            workItemTypes = Dictionary(typeList.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })

            guard !teams.isEmpty else { return }
            let savedId = initial ? defaults.string(forKey: key("teamId", org: client.organization)) : nil
            let team = teams.first { $0.id == savedId }
                ?? teams.first { $0.id == project.defaultTeam?.id }
                ?? teams[0]
            await selectTeam(team, client: client, initial: initial, generation: gen)
        } catch {
            if isCurrent(gen), !(error is CancellationError) { boardState = .failed(error) }
        }
    }

    func selectTeam(_ team: Team, client: AzureClient, initial: Bool = false) async {
        await selectTeam(team, client: client, initial: initial, generation: nil)
    }

    private func selectTeam(_ team: Team, client: AzureClient, initial: Bool, generation: Int?) async {
        guard !Task.isCancelled, let project = selectedProject else { return }
        let gen: Int
        if let generation {
            guard isCurrent(generation) else { return }
            gen = generation
        } else {
            gen = beginLoad()
        }
        selectedTeam = team
        defaults.set(team.id, forKey: key("teamId", org: client.organization))
        backlogs = []; selectedBacklog = nil
        iterations = []; filter = BoardFilter()
        boardState = .loading
        do {
            async let fetchedIterations = try? client.teamIterations(project: project.id, team: team.id)
            let fetchedBacklogs = try await client.backlogs(project: project.id, team: team.id)
            let teamIterations = await fetchedIterations ?? []
            guard isCurrent(gen) else { return }
            backlogs = fetchedBacklogs
            iterations = teamIterations
            guard !backlogs.isEmpty else { return }
            let savedId = initial ? defaults.string(forKey: key("backlogId", org: client.organization)) : nil
            let backlog = backlogs.first { $0.id == savedId }
                ?? backlogs.first { $0.id == "Microsoft.RequirementCategory" }
                ?? backlogs.last!
            await selectBacklog(backlog, client: client, generation: gen)
        } catch {
            if isCurrent(gen), !(error is CancellationError) { boardState = .failed(error) }
        }
    }

    func selectBacklog(_ backlog: BacklogLevel, client: AzureClient) async {
        await selectBacklog(backlog, client: client, generation: nil)
    }

    private func selectBacklog(_ backlog: BacklogLevel, client: AzureClient, generation: Int?) async {
        guard !Task.isCancelled else { return }
        let gen: Int
        if let generation {
            guard isCurrent(generation) else { return }
            gen = generation
        } else {
            gen = beginLoad()
        }
        selectedBacklog = backlog
        defaults.set(backlog.id, forKey: key("backlogId", org: client.organization))
        await loadBoard(client: client, resetToLoading: true, generation: gen)
    }

    func loadBoard(client: AzureClient, resetToLoading: Bool = false) async {
        await loadBoard(client: client, resetToLoading: resetToLoading, generation: nil)
    }

    private func loadBoard(client: AzureClient, resetToLoading: Bool, generation: Int?) async {
        guard !Task.isCancelled, let project = selectedProject, let team = selectedTeam, let backlog = selectedBacklog else { return }
        let gen: Int
        if let generation {
            guard isCurrent(generation) else { return }
            gen = generation
        } else {
            selectionTask?.cancel()
            gen = beginLoad()
        }
        if resetToLoading || boardState.value == nil { boardState = .loading }
        do {
            let content = try await client.boardContent(project: project.id, team: team.id, backlog: backlog)
            guard isCurrent(gen) else { return }
            boardState = .loaded(content)
            if let current = selectedCard, let refreshed = content.items.first(where: { $0.id == current.id }) {
                selectedCard = refreshed
            }
            handleLaunchCardIfNeeded(in: content.items)
        } catch {
            if isCurrent(gen), !(error is CancellationError) { boardState = .failed(error) }
        }
    }

    private func handleLaunchCardIfNeeded(in items: [WorkItem]) {
        guard !didHandleLaunchCard else { return }
        didHandleLaunchCard = true
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-openCard"), i + 1 < args.count, let id = Int(args[i + 1]) {
            selectedCard = items.first { $0.id == id }
        }
    }

    // MARK: Grouping & filtering

    var content: BoardContent? { boardState.value }

    var hasSwimlanes: Bool {
        guard let rows = content?.board.rows else { return false }
        return rows.count > 1
    }

    var swimlanes: [BoardRow] {
        guard let rows = content?.board.rows, rows.count > 1 else { return [] }
        return rows
    }

    func laneDisplayName(_ row: BoardRow) -> String {
        let trimmed = row.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "預設" : trimmed
    }

    func columnName(of item: WorkItem, on board: Board) -> String {
        if let col = board.column(of: item), board.columns.contains(where: { $0.name == col }) { return col }
        if let col = board.columns.first(where: { $0.stateMappings[item.type] == item.state }) { return col.name }
        return board.columns.first?.name ?? ""
    }

    func matchesLane(_ item: WorkItem, row: BoardRow, on board: Board) -> Bool {
        let itemLane = board.lane(of: item) ?? ""
        let rowLane = row.name ?? ""
        if itemLane == rowLane { return true }
        if rowLane.isEmpty {
            let knownNames = Set((board.rows ?? []).compactMap(\.name).filter { !$0.isEmpty })
            return !knownNames.contains(itemLane)
        }
        return false
    }

    func filteredItems(search: String) -> [WorkItem] {
        guard let all = content?.items else { return [] }
        let items = filter.isActive ? all.filter(filter.matches) : all
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.title.lowercased().contains(q)
                || "#\(item.id)".contains(q)
                || item.tags.contains { $0.lowercased().contains(q) }
                || (item.assignedTo?.displayName.lowercased().contains(q) ?? false)
                || item.type.lowercased().contains(q)
        }
    }

    func cards(in column: BoardColumn, done: Bool? = nil, lane: BoardRow? = nil, search: String) -> [WorkItem] {
        guard let board = content?.board else { return [] }
        return filteredItems(search: search).filter { item in
            guard columnName(of: item, on: board) == column.name else { return false }
            if let done, column.isSplit == true, board.isDone(item) != done { return false }
            if let lane, hasSwimlanes, !matchesLane(item, row: lane, on: board) { return false }
            return true
        }
    }

    func totalCount(in column: BoardColumn) -> Int {
        guard let content else { return 0 }
        return content.items.filter { columnName(of: $0, on: content.board) == column.name }.count
    }

    func totalCount(in lane: BoardRow, search: String) -> Int {
        guard let board = content?.board else { return 0 }
        return filteredItems(search: search).filter { matchesLane($0, row: lane, on: board) }.count
    }

    func isOverLimit(_ column: BoardColumn) -> Bool {
        guard let limit = column.itemLimit, limit > 0 else { return false }
        return totalCount(in: column) > limit
    }

    func childProgress(for item: WorkItem) -> ChildProgress? {
        guard let children = content?.childItems[item.id], !children.isEmpty else { return nil }
        let active = children.filter { !isRemovedState($0.state, type: $0.type) }
        guard !active.isEmpty else { return nil }
        let done = active.filter { isCompletedState($0.state, type: $0.type) }.count
        return ChildProgress(done: done, total: active.count)
    }

    private func stateCategory(for stateName: String, type typeName: String) -> String? {
        typeInfo(for: typeName)?.states?.first(where: { $0.name.caseInsensitiveCompare(stateName) == .orderedSame })?.category?.lowercased()
    }

    private func isCompletedState(_ stateName: String, type typeName: String) -> Bool {
        if let cat = stateCategory(for: stateName, type: typeName) { return cat == "completed" }
        return ["closed", "done", "completed"].contains(stateName.lowercased())
    }

    private func isRemovedState(_ stateName: String, type typeName: String) -> Bool {
        if let cat = stateCategory(for: stateName, type: typeName) { return cat == "removed" }
        return stateName.lowercased() == "removed"
    }

    // MARK: Work item type styling

    var style: WorkItemStyle { WorkItemStyle(types: workItemTypes) }
    func typeInfo(for typeName: String) -> WorkItemTypeInfo? { style.typeInfo(for: typeName) }
    func typeColor(for typeName: String) -> Color { style.typeColor(for: typeName) }
    func typeSymbol(for typeName: String) -> String { style.typeSymbol(for: typeName) }
    func stateColor(for stateName: String, type typeName: String) -> Color { style.stateColor(for: stateName, type: typeName) }

    // MARK: Optimistic moves & local updates

    func move(cardId: Int, to column: BoardColumn, done: Bool = false, lane: BoardRow? = nil, client: AzureClient, me: String? = nil) async {
        guard let previous = content, let index = previous.items.firstIndex(where: { $0.id == cardId }) else { return }
        let item = previous.items[index]
        let board = previous.board

        let currentCol = columnName(of: item, on: board)
        let currentDone = board.isDone(item)
        let targetDone = column.isSplit == true ? done : false
        let currentLane = board.lane(of: item) ?? ""
        let targetLane = lane.map { $0.name ?? "" } ?? currentLane

        if currentCol == column.name && currentDone == targetDone && currentLane == targetLane {
            return
        }

        let optimistic = item.moved(on: board, to: column, done: targetDone, lane: lane)
        replaceItem(optimistic)

        if client.organization == DemoTransport.organization {
            showMoveToast(cardId: cardId, column: column, done: targetDone, note: "示範資料不會送出變更")
            return
        }

        do {
            let serverItem = try await client.moveCard(item, board: board, to: column, done: targetDone, lane: lane)
            replaceItem(serverItem)
            // Azure DevOps assigns an unassigned card to whoever moves it; say so instead of letting it happen silently.
            showMoveToast(cardId: cardId, column: column, done: targetDone, note: Self.assignmentNote(before: item.assignedTo, after: serverItem.assignedTo, me: me))
        } catch let e as APIError where e.statusCode == 412 {
            if let fresh = try? await client.workItem(item.id) {
                if content?.items.first(where: { $0.id == item.id }) == optimistic {
                    replaceItem(fresh)
                }
            } else if content?.items.first(where: { $0.id == item.id }) == optimistic {
                replaceItem(item)
            }
            moveError = "卡片已被別人更新，已重新整理，請再試一次。"
        } catch {
            if content?.items.first(where: { $0.id == item.id }) == optimistic {
                replaceItem(item)
            }
            moveError = error.localizedDescription
        }
    }

    /// Names who the move auto-assigned the card to: "你" only when the new assignee is the signed-in user.
    static func assignmentNote(before: IdentityRef?, after: IdentityRef?, me: String?) -> String? {
        guard before == nil, let after else { return nil }
        return after.id == me ? "已指派給你" : "已指派給 \(after.displayName)"
    }

    // MARK: Quick create and filter options

    /// Types a card may be created as in this column: backlog types that the column maps to a state.
    func creatableTypes(in column: BoardColumn) -> [String] {
        let mapped = Set(column.stateMappings.keys)
        let backlogTypes = (selectedBacklog?.workItemTypes ?? []).map(\.name)
        let allowed = backlogTypes.filter(mapped.contains)
        return allowed.isEmpty ? column.stateMappings.keys.sorted() : allowed
    }

    /// Creates a card straight into a column: the state comes from the column's mapping for the type.
    /// Returns false (after a notice) in demo mode, where nothing is sent.
    func quickCreate(title: String, type: String, column: BoardColumn, client: AzureClient) async throws {
        guard let project = selectedProject, let team = selectedTeam, let board = content?.board else { return }
        if client.organization == DemoTransport.organization { showDemoNotice("示範資料不會送出變更。"); return }
        let area = try? await client.teamFieldValues(project: project.id, team: team.id).defaultValue
        var fields = ["System.Title": title.trimmingCharacters(in: .whitespacesAndNewlines), board.fields.columnField.referenceName: column.name]
        if let state = column.stateMappings[type] { fields["System.State"] = state }
        if let area { fields["System.AreaPath"] = area }
        if let path = filter.iterationPath { fields["System.IterationPath"] = path }
        _ = try await client.createWorkItem(project: project.id, type: type, fields: fields)
        await loadBoard(client: client)
    }

    func filterOptions(_ key: (WorkItem) -> String?) -> [String] {
        Array(Set((content?.items ?? []).compactMap(key))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filterTags: [String] { Array(Set((content?.items ?? []).flatMap(\.tags))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func replaceItem(_ updated: WorkItem) {
        guard let current = content, let idx = current.items.firstIndex(where: { $0.id == updated.id }) else { return }
        var items = current.items
        items[idx] = updated
        boardState = .loaded(BoardContent(board: current.board, items: items, backlog: current.backlog, childItems: current.childItems))
        if selectedCard?.id == updated.id { selectedCard = updated }
    }

    func showMoveToast(cardId: Int, column: BoardColumn, done: Bool, note: String?) {
        let text = Self.moveToastText(cardId: cardId, column: column.name, split: column.isSplit == true, done: done, note: note)
        moveToast = MoveToast(cardId: cardId, columnId: column.id, text: text)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { moveToast = nil }
        }
    }

    nonisolated static func moveToastText(cardId: Int, column: String, split: Bool, done: Bool, note: String?) -> String {
        var text = "#\(cardId) → \(column)"
        if split { text += done ? "（已完成）" : "（進行中）" }
        if let note { text += " · \(note)" }
        return text
    }

    /// Cards in the column that the active filter or search hides (the WIP badge counts them, the list does not).
    func hiddenCount(in column: BoardColumn, search: String) -> Int {
        totalCount(in: column) - cards(in: column, search: search).count
    }

    nonisolated static func emptyColumnTitle(filterActive: Bool, search: String) -> String {
        let searching = !search.trimmingCharacters(in: .whitespaces).isEmpty
        if filterActive || searching { return "沒有符合條件的卡片" }
        return "此欄位沒有卡片"
    }

    private func showDemoNotice(_ message: String) {
        demoNotice = message
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled { demoNotice = nil }
        }
    }
}
