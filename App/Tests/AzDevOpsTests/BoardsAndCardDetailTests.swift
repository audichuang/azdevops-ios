import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

private final class StubTransport: Transport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let handler: Handler
    private let lock = NSLock()
    private var _requests: [URLRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.withLock { _requests }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        return try await handler(request)
    }
}

private func httpResponse(_ req: URLRequest, status: Int, json: String = "{}") -> (Data, HTTPURLResponse) {
    let resp = HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    return (Data(json.utf8), resp)
}

private func decodeJSON<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(T.self, from: Data(json.utf8))
}

private func makeBoard(id: String = "board-1", name: String = "Stories") throws -> Board {
    try decodeJSON("""
    {
      "id": "\(id)",
      "name": "\(name)",
      "columns": [
        {"id": "c-new", "name": "New", "stateMappings": {"User Story": "New"}},
        {"id": "c-active", "name": "Active", "stateMappings": {"User Story": "Active"}},
        {"id": "c-closed", "name": "Closed", "stateMappings": {"User Story": "Closed"}}
      ],
      "fields": {
        "columnField": {"referenceName": "WEF_TEST_Kanban.Column"},
        "doneField": {"referenceName": "WEF_TEST_Kanban.Column.Done"},
        "rowField": {"referenceName": "WEF_TEST_Kanban.Lane"}
      }
    }
    """)
}

private func makeBacklog(id: String = "Microsoft.RequirementCategory", name: String = "Stories") throws -> BacklogLevel {
    try decodeJSON("""
    {"id": "\(id)", "name": "\(name)", "rank": 1}
    """)
}

private func makeWorkItem(id: Int, rev: Int, column: String = "New", state: String = "New", description: String = "initial") -> WorkItem {
    WorkItem(
        id: id,
        rev: rev,
        fields: [
            "System.Title": .string("Card \(id)"),
            "System.WorkItemType": .string("User Story"),
            "System.State": .string(state),
            "System.TeamProject": .string("ProjA"),
            "System.Description": .string(description),
            "WEF_TEST_Kanban.Column": .string(column),
            "System.BoardColumn": .string(column),
        ],
        multilineFieldsFormat: ["System.Description": "Markdown"]
    )
}

private func workItemJSON(id: Int, rev: Int, column: String, state: String, description: String = "initial") -> String {
    """
    {
      "id": \(id),
      "rev": \(rev),
      "fields": {
        "System.Title": "Card \(id)",
        "System.WorkItemType": "User Story",
        "System.State": "\(state)",
        "System.TeamProject": "ProjA",
        "System.Description": "\(description)",
        "WEF_TEST_Kanban.Column": "\(column)",
        "System.BoardColumn": "\(column)"
      },
      "multilineFieldsFormat": {"System.Description": "Markdown"}
    }
    """
}

private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        if opened { return }
        await withCheckedContinuation { cont in
            if opened {
                cont.resume()
            } else {
                continuation = cont
            }
        }
    }

    func open() {
        opened = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite("Boards and CardDetail bug fixes")
@MainActor
struct BoardsAndCardDetailTests {

    // MARK: - A: single-card rollback & 412 handling

    @Test func moveFailureRollsBackOnlyFailedCardAndKeepsConcurrentMove() async throws {
        let board = try makeBoard()
        let backlog = try makeBacklog()
        let card1 = makeWorkItem(id: 1, rev: 1, column: "New", state: "New")
        let card2 = makeWorkItem(id: 2, rev: 1, column: "New", state: "New")

        let card1Gate = Gate()
        let card1Started = Gate()
        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "PATCH", path.hasSuffix("/workitems/1") {
                await card1Started.open()
                await card1Gate.wait()
                return httpResponse(req, status: 500, json: #"{"message":"Server error"}"#)
            }
            if req.httpMethod == "PATCH", path.hasSuffix("/workitems/2") {
                return httpResponse(req, status: 200, json: workItemJSON(id: 2, rev: 2, column: "Active", state: "Active"))
            }
            return httpResponse(req, status: 404)
        }
        let client = AzureClient(organization: "testorg", token: "pat", transport: transport)
        let model = BoardsModel()
        model.boardState = .loaded(BoardContent(board: board, items: [card1, card2], backlog: backlog))

        let activeCol = board.columns[1]
        let move1 = Task { await model.move(cardId: 1, to: activeCol, client: client) }
        await card1Started.wait()

        // While card 1's move is in flight, card 2 moves and succeeds.
        await model.move(cardId: 2, to: activeCol, client: client)
        #expect(model.content?.items.first(where: { $0.id == 2 })?.rev == 2)
        #expect(model.content?.items.first(where: { $0.id == 2 })?.state == "Active")

        // Now let card 1's move fail.
        await card1Gate.open()
        await move1.value

        let after1 = try #require(model.content?.items.first(where: { $0.id == 1 }))
        let after2 = try #require(model.content?.items.first(where: { $0.id == 2 }))
        #expect(after1.state == "New")
        #expect(after1.rev == 1)
        #expect(after2.state == "Active")
        #expect(after2.rev == 2)
        #expect(model.moveError != nil)
    }

    @Test func move412RefetchesOnlyStaleCardAndUpdatesSelectedCard() async throws {
        let board = try makeBoard()
        let backlog = try makeBacklog()
        let card1 = makeWorkItem(id: 1, rev: 3, column: "New", state: "New")
        let card2 = makeWorkItem(id: 2, rev: 5, column: "Active", state: "Active")

        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "PATCH", path.hasSuffix("/workitems/1") {
                return httpResponse(req, status: 412, json: #"{"message":"Precondition failed"}"#)
            }
            if req.httpMethod == "GET", path.hasSuffix("/workitems/1") {
                return httpResponse(req, status: 200, json: workItemJSON(id: 1, rev: 8, column: "Closed", state: "Closed"))
            }
            return httpResponse(req, status: 404)
        }
        let client = AzureClient(organization: "testorg", token: "pat", transport: transport)
        let model = BoardsModel()
        model.boardState = .loaded(BoardContent(board: board, items: [card1, card2], backlog: backlog))
        model.selectedCard = card1

        await model.move(cardId: 1, to: board.columns[1], client: client)

        let refreshed1 = try #require(model.content?.items.first(where: { $0.id == 1 }))
        let untouched2 = try #require(model.content?.items.first(where: { $0.id == 2 }))
        #expect(refreshed1.rev == 8)
        #expect(refreshed1.state == "Closed")
        #expect(model.selectedCard?.rev == 8)
        #expect(model.selectedCard?.state == "Closed")
        #expect(untouched2.rev == 5)
        #expect(model.moveError == "卡片已被別人更新，已重新整理，請再試一次。")
    }

    @Test func failedMoveDoesNotRollbackIfCardChangedMeanwhile() async throws {
        let board = try makeBoard()
        let backlog = try makeBacklog()
        let card1 = makeWorkItem(id: 1, rev: 1, column: "New", state: "New")

        let firstStarted = Gate()
        let firstGate = Gate()
        let callCount = LockedFlag(false)

        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "PATCH", path.hasSuffix("/workitems/1") {
                if !callCount.get() {
                    callCount.set(true)
                    await firstStarted.open()
                    await firstGate.wait()
                    return httpResponse(req, status: 500, json: #"{"message":"Server error"}"#)
                }
                return httpResponse(req, status: 200, json: workItemJSON(id: 1, rev: 2, column: "Closed", state: "Closed"))
            }
            return httpResponse(req, status: 404)
        }

        let client = AzureClient(organization: "testorg", token: "pat", transport: transport)
        let model = BoardsModel()
        model.boardState = .loaded(BoardContent(board: board, items: [card1], backlog: backlog))

        let move1 = Task { await model.move(cardId: 1, to: board.columns[1], client: client) }
        await firstStarted.wait()

        // Second move succeeds to Closed (rev 2) before first move fails.
        await model.move(cardId: 1, to: board.columns[2], client: client)
        #expect(model.content?.items.first?.rev == 2)
        #expect(model.content?.items.first?.state == "Closed")

        // First move fails now — must NOT roll back over the newer rev 2 Closed card!
        await firstGate.open()
        await move1.value

        let finalCard = try #require(model.content?.items.first)
        #expect(finalCard.rev == 2)
        #expect(finalCard.state == "Closed")
    }

    // MARK: - B: board picker race protection

    @Test func staleProjectSelectionDoesNotOverwriteNewerSelectionOrDefaults() async throws {
        let suiteName = "BoardsRaceTest-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let projA: Project = try decodeJSON(#"{"id":"pA","name":"Project A"}"#)
        let projB: Project = try decodeJSON(#"{"id":"pB","name":"Project B"}"#)

        let projATeamsStarted = Gate()
        let projATeamsGate = Gate()

        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if path.contains("/projects/pA/teams") {
                await projATeamsStarted.open()
                await projATeamsGate.wait()
                return httpResponse(req, status: 200, json: #"{"value":[{"id":"tA","name":"Team A"}]}"#)
            }
            if path.contains("/projects/pB/teams") {
                return httpResponse(req, status: 200, json: #"{"value":[{"id":"tB","name":"Team B"}]}"#)
            }
            if path.contains("/workitemtypes") {
                return httpResponse(req, status: 200, json: #"{"value":[]}"#)
            }
            if path.contains("/pA/tA/_apis/work/backlogs") {
                return httpResponse(req, status: 200, json: #"{"value":[{"id":"bA","name":"StoriesA","rank":1}]}"#)
            }
            if path.contains("/pB/tB/_apis/work/backlogs") {
                return httpResponse(req, status: 200, json: #"{"value":[{"id":"bB","name":"StoriesB","rank":1}]}"#)
            }
            if path.contains("/_apis/work/boards/StoriesA") {
                return httpResponse(req, status: 200, json: #"{"id":"board-A","name":"StoriesA","columns":[{"id":"c1","name":"New","stateMappings":{"User Story":"New"}}],"fields":{"columnField":{"referenceName":"System.BoardColumn"}}}"#)
            }
            if path.contains("/_apis/work/boards/StoriesB") {
                return httpResponse(req, status: 200, json: #"{"id":"board-B","name":"StoriesB","columns":[{"id":"c1","name":"New","stateMappings":{"User Story":"New"}}],"fields":{"columnField":{"referenceName":"System.BoardColumn"}}}"#)
            }
            if path.contains("/teamfieldvalues") {
                return httpResponse(req, status: 200, json: #"{"values":[]}"#)
            }
            if path.contains("/_apis/wit/wiql") {
                return httpResponse(req, status: 200, json: #"{"workItems":[]}"#)
            }
            return httpResponse(req, status: 404)
        }

        let client = AzureClient(organization: "raceorg", token: "pat", transport: transport)
        let model = BoardsModel(defaults: defaults)

        let taskA = Task { await model.selectProject(projA, client: client) }
        await projATeamsStarted.wait()

        // User switches to Project B while Project A is still awaiting teams.
        await model.selectProject(projB, client: client)
        #expect(model.selectedProject?.id == "pB")
        #expect(model.selectedTeam?.id == "tB")
        #expect(model.selectedBacklog?.id == "bB")
        #expect(model.content?.board.id == "board-B")

        // Now Project A's slow response finally arrives.
        await projATeamsGate.open()
        await taskA.value

        #expect(model.selectedProject?.id == "pB")
        #expect(model.selectedTeam?.id == "tB")
        #expect(model.selectedBacklog?.id == "bB")
        #expect(model.content?.board.id == "board-B")
        #expect(defaults.string(forKey: "boards.raceorg.projectId") == "pB")
        #expect(defaults.string(forKey: "boards.raceorg.teamId") == "tB")
        #expect(defaults.string(forKey: "boards.raceorg.backlogId") == "bB")
    }

    @Test func runSelectionCancelsPreviousPickerTask() async {
        let model = BoardsModel()
        let started = Gate()
        let cancelled = LockedFlag(false)
        let firstFinished = Gate()
        let secondFinished = Gate()

        model.runSelection {
            await started.open()
            try? await Task.sleep(for: .seconds(10))
            cancelled.set(Task.isCancelled)
            await firstFinished.open()
        }
        await started.wait()

        model.runSelection {
            await secondFinished.open()
        }

        await firstFinished.wait()
        await secondFinished.wait()
        #expect(cancelled.get() == true)
    }

    // MARK: - C: 412 conflict keeps starting rev & never silently overwrites

    @Test func saveAfter412StillTestsStartingRevAndNeverSilentlyOverwrites() async throws {
        let initial = makeWorkItem(id: 42, rev: 5, description: "original")
        let serverState = LockedBox(rev: 6, description: "someone else edited this")

        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "PATCH", path.hasSuffix("/workitems/42") {
                let body = req.httpBody ?? Data()
                let ops = try JSONSerialization.jsonObject(with: body) as? [[String: Any]] ?? []
                let testedRev = ops.first(where: { ($0["op"] as? String) == "test" && ($0["path"] as? String) == "/rev" })?["value"] as? Double
                let newText = ops.first(where: { ($0["path"] as? String) == "/fields/System.Description" })?["value"] as? String ?? ""
                let current = serverState.get()
                if testedRev != Double(current.rev) {
                    return httpResponse(req, status: 412, json: #"{"message":"Precondition failed"}"#)
                }
                let nextRev = current.rev + 1
                serverState.set(rev: nextRev, description: newText)
                return httpResponse(req, status: 200, json: workItemJSON(id: 42, rev: nextRev, column: "New", state: "New", description: newText))
            }
            if req.httpMethod == "GET", path.hasSuffix("/workitems/42") {
                let current = serverState.get()
                return httpResponse(req, status: 200, json: workItemJSON(id: 42, rev: current.rev, column: "New", state: "New", description: current.description))
            }
            return httpResponse(req, status: 404)
        }

        let client = AzureClient(organization: "testorg", token: "pat", transport: transport)
        let model = CardDetailModel(item: initial)
        let editorStartRev = initial.rev // 5

        // First save with starting rev 5 hits 412; model refetches rev 6, but error carries latestText & latestRev.
        do {
            _ = try await model.saveMarkdownFieldThrowing("System.Description", text: "my draft", expectedRev: editorStartRev, client: client)
            Issue.record("Expected FieldConflictError on first save")
        } catch let conflict as FieldConflictError {
            #expect(conflict.latestText == "someone else edited this")
            #expect(conflict.latestRev == 6)
        }
        #expect(model.item.rev == 6)
        #expect(serverState.get().description == "someone else edited this")

        // Second save STILL passes editorStartRev (5), so it MUST fail with 412 again and never overwrite!
        do {
            _ = try await model.saveMarkdownFieldThrowing("System.Description", text: "my draft", expectedRev: editorStartRev, client: client)
            Issue.record("Expected FieldConflictError on second save with stale starting rev")
        } catch let conflict as FieldConflictError {
            #expect(conflict.latestText == "someone else edited this")
            #expect(conflict.latestRev == 6)
        }
        #expect(serverState.get().description == "someone else edited this")

        // Only after explicit reload adopting latestRev (6) can a save succeed.
        let saved = try await model.saveMarkdownFieldThrowing("System.Description", text: "merged text", expectedRev: 6, client: client)
        #expect(saved.rev == 7)
        #expect(serverState.get().description == "merged text")
    }

    // MARK: - F: addComment appends locally & initial comments load error

    @Test func addCommentAppendsLocallyWhenRefreshFailsAndInitialLoadSurfacesCommentsError() async throws {
        let initial = makeWorkItem(id: 7, rev: 1)
        let failCommentsGet = LockedFlag(true)

        let transport = StubTransport { req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "GET", path.hasSuffix("/workitems/7") {
                return httpResponse(req, status: 200, json: workItemJSON(id: 7, rev: 1, column: "New", state: "New"))
            }
            if req.httpMethod == "GET", path.contains("/workItems/7/comments") {
                if failCommentsGet.get() {
                    return httpResponse(req, status: 500, json: #"{"message":"Comments unavailable"}"#)
                }
                return httpResponse(req, status: 200, json: #"{"comments":[{"id":99,"text":"Posted once","format":"markdown","createdBy":{"id":"u1","displayName":"Audi"},"createdDate":"2026-01-01T00:00:00Z"}]}"#)
            }
            if req.httpMethod == "POST", path.contains("/workItems/7/comments") {
                return httpResponse(req, status: 200, json: #"{"id":99,"text":"Posted once","format":"markdown","createdBy":{"id":"u1","displayName":"Audi"},"createdDate":"2026-01-01T00:00:00Z"}"#)
            }
            if path.contains("/states") {
                return httpResponse(req, status: 200, json: #"{"value":[]}"#)
            }
            return httpResponse(req, status: 404)
        }

        let client = AzureClient(organization: "testorg", token: "pat", transport: transport)
        let model = CardDetailModel(item: initial)

        // Initial load: work item succeeds, comments GET fails -> commentsError is set (not treated as empty list).
        await model.load(client, fallbackProject: "ProjA", cachedTypeInfo: nil)
        #expect(model.error == nil)
        #expect(model.comments.isEmpty)
        #expect(model.commentsError != nil)

        // POST comment succeeds while follow-up GET still fails -> no error thrown, comment appended locally.
        try await model.addComment("Posted once", client: client, fallbackProject: "ProjA")
        #expect(model.comments.map(\.id) == [99])
        #expect(model.comments.first?.text == "Posted once")

        // Retry comments load when server recovers -> commentsError clears.
        failCommentsGet.set(false)
        await model.reloadComments(client, fallbackProject: "ProjA")
        #expect(model.commentsError == nil)
        #expect(model.comments.map(\.id) == [99])
    }
}

private final class LockedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var rev: Int
    private var description: String
    init(rev: Int, description: String) { self.rev = rev; self.description = description }
    func get() -> (rev: Int, description: String) { lock.withLock { (rev, description) } }
    func set(rev: Int, description: String) { lock.withLock { self.rev = rev; self.description = description } }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ value: Bool) { lock.withLock { self.value = value } }
}
