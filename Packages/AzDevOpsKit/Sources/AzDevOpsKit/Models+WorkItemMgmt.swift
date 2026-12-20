import Foundation

// MARK: Classification nodes (area / iteration paths)

public struct ClassificationNode: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let identifier: String?
    public let name: String
    public let structureType: String?
    public let hasChildren: Bool?
    public let children: [ClassificationNode]?
    public let attributes: Attributes?
    public struct Attributes: Decodable, Sendable, Hashable { public let startDate: Date?; public let finishDate: Date? }

    /// Work item style paths ("Project\\Child\\Grandchild"). The API path also carries the "Area"/"Iteration" segment, work items do not.
    public func paths(prefix: String? = nil) -> [String] {
        let own = prefix.map { $0 + "\\" + name } ?? name
        return [own] + (children ?? []).flatMap { $0.paths(prefix: own) }
    }
}

public struct TagInfo: Decodable, Sendable, Hashable, Identifiable { public let id: String; public let name: String }

// MARK: Saved queries

public struct SavedQuery: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let path: String?
    public let isFolder: Bool?
    public let hasChildren: Bool?
    public let children: [SavedQuery]?
    public let queryType: String?

    public var isFolderNode: Bool { isFolder == true }
    /// Children for OutlineGroup; nil for leaves.
    public var folderChildren: [SavedQuery]? { isFolderNode ? (children ?? []) : nil }
}

public struct QueryResult: Sendable {
    public let ids: [Int]
    /// True for tree and one-hop queries, which the UI shows as flattened target items.
    public let isHierarchical: Bool
    public init(ids: [Int], isHierarchical: Bool) { self.ids = ids; self.isHierarchical = isHierarchical }
}

// MARK: Sprints

public struct TeamIteration: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let path: String
    public let attributes: Attributes
    public struct Attributes: Decodable, Sendable, Hashable { public let startDate: Date?; public let finishDate: Date?; public let timeFrame: String? }

    public enum Frame: Int, Sendable { case current, future, past }
    public var frame: Frame {
        switch attributes.timeFrame?.lowercased() {
        case "current": .current
        case "future": .future
        case "past": .past
        default: .future
        }
    }

    /// Whole days from today until the sprint ends; nil without dates, 0 once over.
    public func daysLeft(now: Date = .now, calendar: Calendar = .current) -> Int? {
        guard let end = attributes.finishDate else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: end)).day ?? 0
        return max(days, 0)
    }
}

// MARK: History

public struct WorkItemUpdate: Decodable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let rev: Int?
    public let revisedBy: IdentityRef?
    public let revisedDate: Date?
    public let fields: [String: Change]?
    public let relations: Relations?

    /// The newest revision reports a 9999 sentinel as revisedDate; its real time is the ChangedDate change.
    public var when: Date? {
        if let d = revisedDate, d.timeIntervalSinceNow < 86_400 * 365 { return d }
        guard let s = fields?["System.ChangedDate"]?.newValue?.string else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    public struct Change: Decodable, Sendable, Hashable { public let oldValue: JSONValue?; public let newValue: JSONValue? }
    public struct Relations: Decodable, Sendable, Hashable { public let added: [WorkItem.Relation]?; public let removed: [WorkItem.Relation]? }

    /// Fields worth showing in a compact history; the rest (watermarks, revision stamps) is noise.
    public static let noisyFields: Set<String> = [
        "System.Rev", "System.AuthorizedDate", "System.RevisedDate", "System.ChangedDate", "System.Watermark", "System.CommentCount",
        "System.AuthorizedAs", "System.PersonId", "System.IsDeleted", "System.ChangedBy", "System.CreatedBy", "System.CreatedDate",
        "System.AreaId", "System.IterationId", "System.NodeName", "System.AreaLevel1", "System.AreaLevel2", "System.IterationLevel1", "System.IterationLevel2",
        "System.Id", "System.WorkItemType", "System.TeamProject", "System.Reason", "System.BoardColumnDone", "System.History",
        "Microsoft.VSTS.Common.StateChangeDate", "Microsoft.VSTS.Common.ActivatedDate", "Microsoft.VSTS.Common.ActivatedBy",
        "Microsoft.VSTS.Common.ClosedDate", "Microsoft.VSTS.Common.ClosedBy", "Microsoft.VSTS.Common.ResolvedDate", "Microsoft.VSTS.Common.ResolvedBy",
    ]

    public var visibleChanges: [(field: String, change: Change)] {
        (fields ?? [:]).filter { !Self.noisyFields.contains($0.key) && !$0.key.hasPrefix("WEF_") && !$0.key.hasSuffix("Kanban.Column") }
            .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

// MARK: Projects, repos, members

public struct ProjectInfo: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    public let visibility: String?
    public let state: String?
    public let capabilities: Capabilities?
    public struct Capabilities: Decodable, Sendable, Hashable {
        public let processTemplate: ProcessTemplate?
        public struct ProcessTemplate: Decodable, Sendable, Hashable { public let templateName: String? }
    }
    public var processTemplate: String? { capabilities?.processTemplate?.templateName }
}

public struct ProjectRepo: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let defaultBranch: String?
    public let size: Int?
    public let webUrl: String?
    public let isDisabled: Bool?
}

public struct TeamMember: Decodable, Sendable, Hashable, Identifiable {
    public let isTeamAdmin: Bool?
    public let identity: IdentityRef
    public var id: String { identity.id }
}
