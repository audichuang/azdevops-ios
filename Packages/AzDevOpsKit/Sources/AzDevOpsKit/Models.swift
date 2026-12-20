import Foundation

public struct Profile: Decodable, Sendable, Hashable {
    public let id: String
    public let displayName: String
    public let publicAlias: String
    public let emailAddress: String?
}

public struct Account: Decodable, Sendable, Hashable, Identifiable {
    public let accountId: String
    public let accountName: String
    public var id: String { accountId }
}

public struct Project: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let defaultTeam: TeamRef?
    public struct TeamRef: Decodable, Sendable, Hashable { public let id: String; public let name: String }
}

public struct Team: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let projectId: String?
    public let projectName: String?
}

public struct IdentityRef: Codable, Sendable, Hashable {
    public let id: String
    public let displayName: String
    public let uniqueName: String?
    public let imageUrl: String?
    public let descriptor: String?
    public init(id: String, displayName: String, uniqueName: String? = nil, imageUrl: String? = nil, descriptor: String? = nil) {
        self.id = id; self.displayName = displayName; self.uniqueName = uniqueName; self.imageUrl = imageUrl; self.descriptor = descriptor
    }
}

// MARK: Pull requests

public enum Vote: Int, Sendable, CaseIterable {
    case approved = 10, approvedWithSuggestions = 5, none = 0, waitingForAuthor = -5, rejected = -10
}

public struct Reviewer: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let uniqueName: String?
    public let imageUrl: String?
    public let descriptor: String?
    public var vote: Int
    public let isRequired: Bool?
    public let hasDeclined: Bool?
    public let isFlagged: Bool?
    public let isContainer: Bool?
    public var voteValue: Vote { Vote(rawValue: vote) ?? .none }
}

public struct Repository: Decodable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let project: ProjectRef?
    public struct ProjectRef: Decodable, Sendable, Hashable { public let id: String; public let name: String }
}

public struct CommitRef: Decodable, Sendable, Hashable { public let commitId: String }

public struct PullRequestLabel: Decodable, Sendable, Hashable { public let id: String; public let name: String; public let active: Bool? }

public struct CompletionOptions: Codable, Sendable, Hashable {
    public var deleteSourceBranch: Bool?
    public var mergeCommitMessage: String?
    public var mergeStrategy: String?
    public var transitionWorkItems: Bool?
    public init(deleteSourceBranch: Bool? = nil, mergeCommitMessage: String? = nil, mergeStrategy: MergeStrategy? = nil, transitionWorkItems: Bool? = nil) {
        self.deleteSourceBranch = deleteSourceBranch; self.mergeCommitMessage = mergeCommitMessage
        self.mergeStrategy = mergeStrategy?.rawValue; self.transitionWorkItems = transitionWorkItems
    }
}

public enum MergeStrategy: String, Sendable, CaseIterable, Identifiable {
    case noFastForward, squash, rebase, rebaseMerge
    public var id: String { rawValue }
}

public struct PullRequest: Decodable, Sendable, Hashable, Identifiable {
    public let pullRequestId: Int
    public let codeReviewId: Int?
    public let status: String
    public let createdBy: IdentityRef
    public let creationDate: Date
    public let closedDate: Date?
    public let title: String
    public let description: String?
    public let sourceRefName: String
    public let targetRefName: String
    public let mergeStatus: String?
    public let isDraft: Bool?
    public var reviewers: [Reviewer]?
    public var labels: [PullRequestLabel]?
    public let repository: Repository
    public let lastMergeSourceCommit: CommitRef?
    public let autoCompleteSetBy: IdentityRef?
    public let completionOptions: CompletionOptions?
    public let mergeFailureMessage: String?

    public var id: Int { pullRequestId }
    public var sourceBranch: String { sourceRefName.replacingOccurrences(of: "refs/heads/", with: "") }
    public var targetBranch: String { targetRefName.replacingOccurrences(of: "refs/heads/", with: "") }
    public var projectName: String { repository.project?.name ?? "" }

    /// `reviewer` is appended when the voter was not yet on the PR (a vote adds them server-side).
    public func withVote(_ vote: Vote, for reviewerId: String, reviewer: Reviewer? = nil) -> PullRequest {
        var copy = self
        var list = copy.reviewers ?? []
        if let idx = list.firstIndex(where: { $0.id == reviewerId }) {
            list[idx].vote = vote.rawValue
        } else if var added = reviewer, added.id == reviewerId {
            added.vote = vote.rawValue
            list.append(added)
        } else {
            return copy
        }
        copy.reviewers = list
        return copy
    }
}

public struct PolicyEvaluation: Decodable, Sendable, Hashable, Identifiable {
    public let evaluationId: String
    public let status: String?
    public let configuration: Configuration
    public var id: String { evaluationId }
    public struct Configuration: Decodable, Sendable, Hashable {
        public let isEnabled: Bool?
        public let isBlocking: Bool?
        public let isDeleted: Bool?
        public let type: PolicyType
        public let settings: JSONValue?
    }
    public struct PolicyType: Decodable, Sendable, Hashable { public let id: String; public let displayName: String }
    public static let mergeStrategyTypeId = "fa4e907d-c16b-4a4c-9dfa-4916e5d171ab"
}

public struct Iteration: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let description: String?
    public let author: IdentityRef?
    public let createdDate: Date?
    public let sourceRefCommit: CommitRef?
    public let commonRefCommit: CommitRef?
    public let targetRefCommit: CommitRef?
    public let commits: [GitCommit]?
}

public struct GitCommit: Decodable, Sendable, Hashable, Identifiable {
    public let commitId: String
    public let comment: String?
    public let author: GitUserDate?
    public let committer: GitUserDate?
    public let parents: [String]?
    public var id: String { commitId }
    public struct GitUserDate: Decodable, Sendable, Hashable { public let name: String?; public let email: String?; public let date: Date?; public let imageUrl: String? }
}

public struct ChangeEntry: Decodable, Sendable, Hashable {
    public let changeTrackingId: Int?
    public let changeType: String
    public let item: Item
    public let originalPath: String?
    public struct Item: Decodable, Sendable, Hashable { public let path: String?; public let objectId: String?; public let originalObjectId: String?; public var isFolder: Bool? }

    // A deleted file arrives with `"item": {"path": null}` and only originalPath set; fall back to it so the file is listed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        changeTrackingId = try c.decodeIfPresent(Int.self, forKey: .changeTrackingId)
        changeType = try c.decode(String.self, forKey: .changeType)
        originalPath = try c.decodeIfPresent(String.self, forKey: .originalPath) ?? c.decodeIfPresent(String.self, forKey: .sourceServerItem)
        let raw = try c.decode(Item.self, forKey: .item)
        item = raw.path == nil && originalPath != nil ? Item(path: originalPath, objectId: raw.objectId, originalObjectId: raw.originalObjectId) : raw
    }
    enum CodingKeys: String, CodingKey { case changeTrackingId, changeType, item, originalPath, sourceServerItem }
}

public struct IterationChanges: Decodable, Sendable { public let changeEntries: [ChangeEntry] }

public enum ThreadStatus: String, Sendable, CaseIterable {
    case active, fixed, wontFix, closed, byDesign, pending, unknown
    public var code: Int { switch self { case .active: 1; case .fixed: 2; case .wontFix: 3; case .closed: 4; case .byDesign: 5; case .pending: 6; case .unknown: 0 } }
}

public struct FilePosition: Codable, Sendable, Hashable {
    public let line: Int; public let offset: Int
    public init(line: Int, offset: Int) { self.line = line; self.offset = offset }
}

public struct ThreadContext: Codable, Sendable, Hashable {
    public let filePath: String?
    public let rightFileStart: FilePosition?
    public let rightFileEnd: FilePosition?
    public let leftFileStart: FilePosition?
    public let leftFileEnd: FilePosition?
    public init(filePath: String?, rightFileStart: FilePosition?, rightFileEnd: FilePosition?, leftFileStart: FilePosition?, leftFileEnd: FilePosition?) {
        self.filePath = filePath; self.rightFileStart = rightFileStart; self.rightFileEnd = rightFileEnd; self.leftFileStart = leftFileStart; self.leftFileEnd = leftFileEnd
    }
}

public struct PRComment: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let parentCommentId: Int?
    public let author: IdentityRef
    public let content: String?
    public let publishedDate: Date?
    public let lastUpdatedDate: Date?
    public let commentType: String?
    public let isDeleted: Bool?
}

public struct PRThread: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let publishedDate: Date?
    public let lastUpdatedDate: Date?
    public let status: String?
    public let threadContext: ThreadContext?
    public let comments: [PRComment]
    public let properties: JSONValue?
    public let isDeleted: Bool?

    public var threadStatus: ThreadStatus { status.flatMap(ThreadStatus.init(rawValue:)) ?? .unknown }
    public var kind: String? { properties?["CodeReviewThreadType"]?["$value"]?.string }
    public var isDiscussion: Bool { comments.contains { $0.commentType == "text" && $0.isDeleted != true } }
}

// MARK: Work items

public struct WorkItem: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let rev: Int?
    public let fields: [String: JSONValue]
    public let relations: [Relation]?
    public let multilineFieldsFormat: [String: String]?

    public init(id: Int, rev: Int?, fields: [String: JSONValue], relations: [Relation]? = nil, multilineFieldsFormat: [String: String]? = nil) {
        self.id = id; self.rev = rev; self.fields = fields; self.relations = relations; self.multilineFieldsFormat = multilineFieldsFormat
    }

    public func withFields(_ updates: [String: JSONValue]) -> WorkItem {
        WorkItem(id: id, rev: rev, fields: fields.merging(updates) { _, new in new }, relations: relations, multilineFieldsFormat: multilineFieldsFormat)
    }

    public struct Relation: Decodable, Sendable, Hashable {
        public let rel: String
        public let url: String
        public let attributes: JSONValue?
    }

    public func string(_ ref: String) -> String? { fields[ref]?.string }
    public func identity(_ ref: String) -> IdentityRef? {
        guard case let .object(o)? = fields[ref], let name = o["displayName"]?.string else { return nil }
        return IdentityRef(id: o["id"]?.string ?? "", displayName: name, uniqueName: o["uniqueName"]?.string, imageUrl: o["imageUrl"]?.string, descriptor: o["descriptor"]?.string)
    }
    public var title: String { string("System.Title") ?? "" }
    public var type: String { string("System.WorkItemType") ?? "" }
    public var state: String { string("System.State") ?? "" }
    public var assignedTo: IdentityRef? { identity("System.AssignedTo") }
    public var tags: [String] { (string("System.Tags") ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    public var project: String { string("System.TeamProject") ?? "" }
    public func isMarkdown(_ ref: String) -> Bool { multilineFieldsFormat?[ref]?.lowercased() == "markdown" }

    /// Child work item IDs from `System.LinkTypes.Hierarchy-Forward` relations.
    public var childIds: [Int] {
        (relations ?? []).compactMap { rel in
            guard rel.rel == "System.LinkTypes.Hierarchy-Forward" else { return nil }
            return rel.url.split(separator: "/").last.flatMap { Int($0) }
        }
    }
}

public struct WorkItemComment: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let workItemId: Int?
    public let version: Int?
    public let text: String
    public let format: String?
    public let renderedText: String?
    public let createdBy: IdentityRef
    public let createdDate: Date
    public let modifiedDate: Date?
    public let isDeleted: Bool?
    public var isMarkdown: Bool { format?.lowercased() == "markdown" }
}

public struct WorkItemCommentList: Decodable, Sendable { public let comments: [WorkItemComment]; public let totalCount: Int?; public let continuationToken: String? }

public struct WorkItemTypeInfo: Decodable, Sendable, Hashable, Identifiable {
    public let name: String
    public let referenceName: String?
    public let color: String?
    public let icon: Icon?
    public let states: [StateInfo]?
    public var id: String { name }
    public struct Icon: Decodable, Sendable, Hashable { public let id: String?; public let url: String? }
    public struct StateInfo: Decodable, Sendable, Hashable { public let name: String; public let color: String?; public let category: String? }
}

// MARK: Boards

public struct BacklogLevel: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let rank: Int?
    public let workItemTypes: [NamedRef]?
    public struct NamedRef: Decodable, Sendable, Hashable { public let name: String }
}

public struct BoardRef: Decodable, Sendable, Hashable, Identifiable { public let id: String; public let name: String }

public struct Board: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let columns: [BoardColumn]
    public let rows: [BoardRow]?
    public let fields: Fields
    public struct Fields: Decodable, Sendable, Hashable {
        public let columnField: FieldRef
        public let rowField: FieldRef?
        public let doneField: FieldRef?
    }
    public struct FieldRef: Decodable, Sendable, Hashable { public let referenceName: String }
}

public struct BoardColumn: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let itemLimit: Int?
    public let isSplit: Bool?
    public let stateMappings: [String: String]
    public let columnType: String?
    public let description: String?
}

public struct BoardRow: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let color: String?
}

public struct TeamFieldValues: Decodable, Sendable {
    public let defaultValue: String?
    public let values: [Value]
    public struct Value: Decodable, Sendable { public let value: String; public let includeChildren: Bool }
}
