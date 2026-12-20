import Foundation

public struct CreatePullRequestBody: Encodable, Sendable, Equatable {
    public let sourceRefName: String
    public let targetRefName: String
    public let title: String
    public let description: String?
    public let isDraft: Bool
    public let reviewers: [IdRef]
    public let workItemRefs: [IdRef]

    public struct IdRef: Codable, Sendable, Equatable {
        public let id: String
        public init(id: String) { self.id = id }
    }

    public init(
        sourceRefName: String,
        targetRefName: String,
        title: String,
        description: String?,
        isDraft: Bool,
        reviewers: [IdRef],
        workItemRefs: [IdRef]
    ) {
        self.sourceRefName = sourceRefName
        self.targetRefName = targetRefName
        self.title = title
        self.description = description
        self.isDraft = isDraft
        self.reviewers = reviewers
        self.workItemRefs = workItemRefs
    }
}

public struct BranchDiffSummary: Decodable, Sendable, Equatable {
    public let allChangesIncluded: Bool
    public let aheadCount: Int
    public let behindCount: Int
    public let changes: [ChangeEntry]

    /// Files changed between the two branches, excluding folder entries and source-side rename duplicates.
    public var changedFiles: [ChangeEntry] {
        changes.filter {
            $0.item.isFolder != true && $0.item.path != nil && !$0.changeType.localizedCaseInsensitiveContains("sourceRename")
        }
    }

    public var changedFileCount: Int { changedFiles.count }

    public init(allChangesIncluded: Bool, aheadCount: Int, behindCount: Int, changes: [ChangeEntry]) {
        self.allChangesIncluded = allChangesIncluded
        self.aheadCount = aheadCount
        self.behindCount = behindCount
        self.changes = changes
    }

    enum CodingKeys: String, CodingKey { case allChangesIncluded, aheadCount, behindCount, changes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allChangesIncluded = try c.decodeIfPresent(Bool.self, forKey: .allChangesIncluded) ?? true
        aheadCount = try c.decodeIfPresent(Int.self, forKey: .aheadCount) ?? 0
        behindCount = try c.decodeIfPresent(Int.self, forKey: .behindCount) ?? 0
        changes = try c.decodeIfPresent([ChangeEntry].self, forKey: .changes) ?? []
    }
}
