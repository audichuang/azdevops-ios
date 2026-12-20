import Foundation

public struct CodeRepository: Identifiable, Decodable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let project: Repository.ProjectRef
    public let defaultBranch: String?
    public let lastUpdateTime: Date?
    public let size: Int64?
    public let webUrl: URL

    public var defaultName: String? {
        defaultBranch.map { String($0.trimmingPrefix("refs/heads/")) }
    }

    public func link(path: String, ref: GitRef) -> URL {
        let version = (ref.isTag ? "GT" : "GB") + ref.shortName
        var parts = URLComponents(url: webUrl, resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "path", value: path), .init(name: "version", value: version)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url ?? webUrl
    }
}

public struct GitRef: Identifiable, Decodable, Hashable, Sendable {
    public let name: String
    public let objectId: String
    public var id: String { name }
    public var isTag: Bool { name.hasPrefix("refs/tags/") }
    public var shortName: String { String(name.trimmingPrefix(isTag ? "refs/tags/" : "refs/heads/")) }
    var versionType: String { isTag ? "tag" : "branch" }
}

public struct BranchStats: Identifiable, Decodable, Sendable {
    public let name: String
    public let aheadCount: Int
    public let behindCount: Int
    public let commit: GitCommit
    public var id: String { name }
}

public struct GitItem: Identifiable, Decodable, Hashable, Sendable {
    public let path: String
    public let objectId: String
    public let gitObjectType: String
    public internal(set) var size: Int64?
    public var id: String { path }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? "/" }
    public var isFolder: Bool { gitObjectType == "tree" }
}

public struct GitBlobMetadata: Decodable, Hashable, Sendable {
    public let objectId: String
    public let size: Int64
}

struct GitTree: Decodable {
    struct Entry: Decodable {
        let objectId: String
        let size: Int64?
    }
    let treeEntries: [Entry]
}

struct CommitChanges: Decodable {
    let changes: [ChangeEntry]

    // Azure emits both sides of a rename and all enclosing directories.
    var files: [ChangeEntry] {
        changes.filter {
            $0.item.isFolder != true && $0.item.path != nil && !$0.changeType.localizedCaseInsensitiveContains("sourceRename")
        }
    }
}

public struct BranchUpdateError: LocalizedError, Sendable {
    public let status: String
    let message: String?

    public var errorDescription: String? {
        switch status {
        case "staleOldObjectId": "分支已存在或最新提交已變更，請重新整理後再試。"
        case "invalidRefName", "refNameConflict": "分支名稱無效或與現有分支衝突。"
        case "locked": "這個分支已鎖定。"
        case "forcePushRequired", "writePermissionRequired", "createBranchPermissionRequired": "沒有變更這個分支的權限。"
        default: message ?? "無法變更分支（\(status)）。"
        }
    }
}
