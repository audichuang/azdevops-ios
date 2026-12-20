import Foundation
import Observation
import AzDevOpsKit

struct RichTextFieldDescriptor: Identifiable, Hashable {
    let referenceName: String
    let title: String
    var id: String { referenceName }

    static let supported: [RichTextFieldDescriptor] = [
        .init(referenceName: "System.Description", title: "描述"),
        .init(referenceName: "Microsoft.VSTS.Common.AcceptanceCriteria", title: "驗收條件"),
        .init(referenceName: "Microsoft.VSTS.TCM.ReproSteps", title: "重現步驟"),
    ]
}

struct FieldConflictError: LocalizedError, Equatable {
    let latestText: String?
    let latestRev: Int?

    var errorDescription: String? {
        "這個欄位已被其他人更新。你的草稿已保留，不會覆寫對方的修改。"
    }
}

@MainActor @Observable
final class CardDetailModel {
    var item: WorkItem
    var comments: [WorkItemComment] = []
    var commentsError: Error?
    var loadingComments = false
    var states: [WorkItemTypeInfo.StateInfo] = []
    var loading = true
    var hasLoadedFullItem = false
    var error: Error?
    var actionError: String?
    var links: [(kind: LinkKind, item: WorkItem)] = []
    var history: [WorkItemUpdate] = []

    init(item: WorkItem) {
        self.item = item
    }

    var canEditFields: Bool { !loading && error == nil && hasLoadedFullItem }

    var areaPath: String? { item.string("System.AreaPath") }
    var iterationPath: String? { item.string("System.IterationPath") }
    var priority: Int? { item.fields["Microsoft.VSTS.Common.Priority"]?.double.map(Int.init) }
    var effort: Double? {
        item.fields["Microsoft.VSTS.Scheduling.StoryPoints"]?.double
            ?? item.fields["Microsoft.VSTS.Scheduling.Effort"]?.double
    }

    var presentRichTextFields: [(descriptor: RichTextFieldDescriptor, text: String, isMarkdown: Bool)] {
        RichTextFieldDescriptor.supported.compactMap { desc in
            guard let text = item.string(desc.referenceName),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (desc, text, item.isMarkdown(desc.referenceName))
        }
    }

    enum EmptyDescriptionAction: Equatable { case addMarkdown, openInAzure }

    /// An empty field reports no format at all, so only an item whose description is already known to be Markdown can be
    /// written from here. Anything else is left to the web UI: the app never sets /multilineFieldsFormat on an existing item.
    nonisolated static func emptyDescriptionAction(for item: WorkItem) -> EmptyDescriptionAction {
        item.isMarkdown("System.Description") ? .addMarkdown : .openInAzure
    }

    func projectName(fallback: String) -> String {
        let p = item.project
        return p.isEmpty ? fallback : p
    }

    func load(_ client: AzureClient, fallbackProject: String, cachedTypeInfo: WorkItemTypeInfo?) async {
        error = nil
        commentsError = nil
        do {
            let project = projectName(fallback: fallbackProject)
            async let fullItemTask = client.workItem(item.id)
            async let commentsResult: Result<[WorkItemComment], Error> = {
                do { return .success(try await client.comments(workItem: item.id, project: project)) }
                catch { return .failure(error) }
            }()
            let full = try await fullItemTask
            let loadedComments = await commentsResult
            item = full
            hasLoadedFullItem = true
            switch loadedComments {
            case let .success(list):
                comments = list
                commentsError = nil
            case let .failure(err):
                if !(err is CancellationError) { commentsError = err }
            }

            if let cached = cachedTypeInfo?.states, !cached.isEmpty {
                states = cached
            } else {
                let resolvedProject = projectName(fallback: fallbackProject)
                if !resolvedProject.isEmpty, !full.type.isEmpty {
                    let fetched = (try? await client.workItemTypeStates(project: resolvedProject, type: full.type)) ?? []
                    states = fetched
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { self.error = error }
        }
        loading = false
    }

    /// Link rows and history are secondary; a failure leaves them empty instead of failing the card.
    func loadExtras(_ client: AzureClient) async {
        let current = item
        async let linked = try? client.linkedItems(of: current)
        async let updates = try? client.workItemUpdates(current.id)
        links = await linked ?? []
        history = await updates ?? []
    }

    func reloadComments(_ client: AzureClient, fallbackProject: String) async {
        loadingComments = true
        commentsError = nil
        defer { loadingComments = false }
        do {
            let project = projectName(fallback: fallbackProject)
            comments = try await client.comments(workItem: item.id, project: project)
        } catch {
            if !(error is CancellationError) { commentsError = error }
        }
    }

    func toggleCheckbox(field: String, line: Int, checked: Bool, client: AzureClient) async -> WorkItem? {
        guard let current = item.string(field),
              let updatedText = toggleTask(in: current, line: line, checked: checked) else { return nil }
        return await saveMarkdownField(field, text: updatedText, client: client)
    }

    func saveMarkdownField(_ field: String, text: String, client: AzureClient) async -> WorkItem? {
        actionError = nil
        if client.organization == DemoTransport.organization {
            actionError = "示範資料不會送出變更。"
            return nil
        }
        var ops: [PatchOp] = []
        if let rev = item.rev { ops.append(.test(rev: rev)) }
        ops.append(PatchOp("replace", "/fields/\(field)", .string(text)))
        return await patchItem(ops, client: client)
    }

    func saveMarkdownFieldThrowing(_ field: String, text: String, expectedRev: Int?, client: AzureClient) async throws -> WorkItem {
        var ops: [PatchOp] = []
        if let rev = expectedRev { ops.append(.test(rev: rev)) }
        ops.append(PatchOp("replace", "/fields/\(field)", .string(text)))
        do {
            let updated = try await client.updateWorkItem(item.id, ops)
            item = updated
            return updated
        } catch let e as APIError where e.statusCode == 412 {
            if let fresh = try? await client.workItem(item.id) {
                item = fresh
                throw FieldConflictError(latestText: fresh.string(field) ?? "", latestRev: fresh.rev)
            }
            throw FieldConflictError(latestText: nil, latestRev: nil)
        }
    }

    func changeState(to newState: String, client: AzureClient) async -> WorkItem? {
        guard newState != item.state else { return nil }
        actionError = nil
        if client.organization == DemoTransport.organization {
            actionError = "示範資料不會送出變更。"
            return nil
        }
        var ops: [PatchOp] = []
        if let rev = item.rev { ops.append(.test(rev: rev)) }
        ops.append(PatchOp("replace", "/fields/System.State", .string(newState)))
        return await patchItem(ops, client: client)
    }

    func addComment(_ markdown: String, client: AzureClient, fallbackProject: String) async throws {
        let project = projectName(fallback: fallbackProject)
        let created = try await client.addComment(workItem: item.id, project: project, markdown: markdown)
        if !comments.contains(where: { $0.id == created.id }) {
            comments.append(created)
        }
        if let refreshed = try? await client.comments(workItem: item.id, project: project) {
            comments = refreshed
            commentsError = nil
        }
    }

    private func patchItem(_ ops: [PatchOp], client: AzureClient) async -> WorkItem? {
        do {
            let updated = try await client.updateWorkItem(item.id, ops)
            item = updated
            return updated
        } catch let e as APIError where e.typeKey == "RuleValidationException" || e.statusCode == 412 {
            if let fresh = try? await client.workItem(item.id) { item = fresh }
            actionError = e.statusCode == 412
                ? "此工作項目已被別人更新，已重新整理，請再試一次。"
                : e.localizedDescription
            return nil
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }
}
