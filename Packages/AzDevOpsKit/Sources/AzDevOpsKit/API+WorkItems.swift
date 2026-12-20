import Foundation

public struct PatchOp: Encodable, Sendable {
    public let op: String
    public let path: String
    public let value: JSONValue?
    public init(_ op: String, _ path: String, _ value: JSONValue? = nil) { self.op = op; self.path = path; self.value = value }
    public static func set(_ field: String, _ value: String) -> PatchOp { .init("add", "/fields/" + field, .string(value)) }
    public static func remove(_ field: String) -> PatchOp { .init("remove", "/fields/" + field) }
    public static func test(rev: Int) -> PatchOp { .init("test", "/rev", .number(Double(rev))) }
}

extension AzureClient {
    /// Runs WIQL and returns ids in query order (de-duplicated).
    public func wiql(_ query: String, project: String?, team: String? = nil, top: Int = 1000) async throws -> [Int] {
        struct Resp: Decodable { let workItems: [Ref]?; let workItemRelations: [Rel]?
            struct Ref: Decodable { let id: Int }; struct Rel: Decodable { let target: Ref? } }
        let scope = [project, team].compactMap { $0 }
        let path = (scope.isEmpty ? "" : scope.joined(separator: "/") + "/") + "_apis/wit/wiql"
        let r = try await send("POST", url(base, path, ["$top": String(top)]), json: ["query": query], as: Resp.self)
        var seen = Set<Int>()
        let ids = r.workItems?.map(\.id) ?? r.workItemRelations?.compactMap(\.target?.id) ?? []
        return ids.filter { seen.insert($0).inserted }
    }

    /// Batch fetch keeping the input order. The API caps each call at 200 ids.
    public func workItems(ids: [Int], fields: [String]? = nil, expandRelations: Bool = false) async throws -> [WorkItem] {
        guard !ids.isEmpty else { return [] }
        struct Body: Encodable {
            let ids: [Int]; let fields: [String]?; let expand: String?; let errorPolicy = "omit"
            enum CodingKeys: String, CodingKey { case ids, fields, errorPolicy, expand = "$expand" }
        }
        struct Resp: Decodable { let value: [WorkItem?] }
        var byId: [Int: WorkItem] = [:]
        let chunks = stride(from: 0, to: ids.count, by: 200).map { Array(ids[$0..<min($0 + 200, ids.count)]) }
        try await withThrowingTaskGroup(of: [WorkItem].self) { group in
            for chunk in chunks {
                group.addTask {
                    let body = Body(ids: chunk, fields: expandRelations ? nil : fields, expand: expandRelations ? "relations" : nil)
                    return try await self.send("POST", self.url(self.base, "_apis/wit/workitemsbatch"), json: body, as: Resp.self).value.compactMap { $0 }
                }
            }
            for try await items in group { for i in items { byId[i.id] = i } }
        }
        return ids.compactMap { byId[$0] }
    }

    public func workItem(_ id: Int) async throws -> WorkItem {
        // 7.2-preview returns multilineFieldsFormat so Markdown fields can be told apart from HTML.
        try await get(url(base, "_apis/wit/workitems/\(id)", ["$expand": "all"], version: "7.2-preview.3"))
    }

    /// Only the given ops are sent; never touch fields the user did not change (upstream wiped tags on card moves).
    @discardableResult
    public func updateWorkItem(_ id: Int, _ ops: [PatchOp]) async throws -> WorkItem {
        try decode(await data("PATCH", url(base, "_apis/wit/workitems/\(id)", version: "7.2-preview.3"), body: .jsonPatch(JSONEncoder().encode(ops))))
    }

    public func comments(workItem id: Int, project: String) async throws -> [WorkItemComment] {
        var all: [WorkItemComment] = []
        var token: String?
        repeat {
            let page = try await get(url(base, "\(project)/_apis/wit/workItems/\(id)/comments", ["$top": "200", "continuationToken": token, "order": "asc", "$expand": "renderedText"], version: "7.1-preview.4"), as: WorkItemCommentList.self)
            all += page.comments
            token = page.continuationToken
        } while token != nil
        return all.filter { $0.isDeleted != true }
    }

    @discardableResult
    public func addComment(workItem id: Int, project: String, markdown: String) async throws -> WorkItemComment {
        try await send("POST", url(base, "\(project)/_apis/wit/workItems/\(id)/comments", ["format": "markdown"], version: "7.1-preview.4"), json: ["text": markdown])
    }

    @discardableResult
    public func editComment(workItem id: Int, project: String, comment: Int, text: String, markdown: Bool) async throws -> WorkItemComment {
        try await send("PATCH", url(base, "\(project)/_apis/wit/workItems/\(id)/comments/\(comment)", ["format": markdown ? "markdown" : "html"], version: "7.1-preview.4"), json: ["text": text])
    }

    public func deleteComment(workItem id: Int, project: String, comment: Int) async throws {
        _ = try await data("DELETE", url(base, "\(project)/_apis/wit/workItems/\(id)/comments/\(comment)", version: "7.1-preview.4"))
    }

    public func workItemTypes(project: String) async throws -> [WorkItemTypeInfo] {
        try await get(url(base, "\(project)/_apis/wit/workitemtypes"), as: ValueList<WorkItemTypeInfo>.self).value
    }

    public func workItemTypeStates(project: String, type: String) async throws -> [WorkItemTypeInfo.StateInfo] {
        try await get(url(base, "\(project)/_apis/wit/workitemtypes/\(type)/states"), as: ValueList<WorkItemTypeInfo.StateInfo>.self).value
    }

    public func uploadAttachment(project: String, fileName: String, data bytes: Data) async throws -> URL {
        struct Resp: Decodable { let url: URL }
        let d = try await data("POST", url(base, "\(project)/_apis/wit/attachments", ["fileName": fileName, "uploadType": "simple"]), body: .raw(bytes, contentType: "application/octet-stream"))
        let r: Resp = try decode(d)
        return r.url
    }
}
