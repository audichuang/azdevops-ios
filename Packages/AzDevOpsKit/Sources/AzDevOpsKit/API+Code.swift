import Foundation

extension AzureClient {
    private func gitURL(_ repo: String, _ path: String, _ query: [String: String?] = [:]) -> URL {
        url(base, "_apis/git/repositories/\(repo)/\(path)", query)
    }

    public func repositories() async throws -> [CodeRepository] {
        try await get(url(base, "_apis/git/repositories"), as: ValueList<CodeRepository>.self).value
    }

    public func refs(repository: String, tags: Bool = false) async throws -> [GitRef] {
        let endpoint = gitURL(repository, "refs", ["filter": tags ? "tags/" : "heads/"])
        return try await get(endpoint, as: ValueList<GitRef>.self).value
    }

    public func branchStats(repository: String, relativeTo branch: String?) async throws -> [BranchStats] {
        let endpoint = gitURL(repository, "stats/branches", [
            "baseVersionDescriptor.versionType": branch == nil ? nil : "branch",
            "baseVersionDescriptor.version": branch,
        ])
        return try await get(endpoint, as: ValueList<BranchStats>.self).value
    }

    public func createBranch(repository: String, name: String, commit: String) async throws {
        try await updateBranch(repository, name: name, from: nil, to: commit)
    }

    public func deleteBranch(repository: String, name: String, expectedCommit: String) async throws {
        try await updateBranch(repository, name: name, from: expectedCommit, to: nil)
    }

    private func updateBranch(_ repo: String, name: String, from: String?, to: String?) async throws {
        struct Update: Encodable { let name, oldObjectId, newObjectId: String }
        struct Result: Decodable { let success: Bool; let updateStatus: String; let customMessage: String? }
        let zero = String(repeating: "0", count: 40)
        let update = Update(name: "refs/heads/" + name, oldObjectId: from ?? zero, newObjectId: to ?? zero)
        let results: ValueList<Result> = try await send("POST", gitURL(repo, "refs"), json: [update])
        // A stale tip or policy denial is reported in the body of an HTTP 200.
        guard let result = results.value.first else { throw APIError.invalidResponse }
        guard result.success else { throw BranchUpdateError(status: result.updateStatus, message: result.customMessage) }
    }

    public func directory(repository: String, path: String, ref: GitRef) async throws -> [GitItem] {
        let endpoint = gitURL(repository, "items", [
            "scopePath": path, "recursionLevel": "OneLevel",
            "versionDescriptor.versionType": ref.versionType, "versionDescriptor.version": ref.shortName,
        ])
        let items = try await get(endpoint, as: ValueList<GitItem>.self).value
        guard let root = items.first(where: { $0.path == path && $0.isFolder }) else { throw APIError.invalidResponse }
        // Items omits byte lengths. Read the matching tree before downloading any file.
        let tree: GitTree = try await get(gitURL(repository, "trees/\(root.objectId)"))
        var sizes = [String: Int64]()
        for entry in tree.treeEntries { sizes[entry.objectId] = entry.size }
        return items.filter { $0.path != path }.map { item in
            var child = item
            if !child.isFolder { child.size = sizes[item.objectId] }
            return child
        }
    }

    public func blobMetadata(repository: String, objectId: String) async throws -> GitBlobMetadata {
        try await get(gitURL(repository, "blobs/\(objectId)"))
    }

    public func blob(repository: String, objectId: String) async throws -> Data {
        try await data("GET", gitURL(repository, "blobs/\(objectId)"), accept: "application/octet-stream")
    }

    public func latestDefaultCommit(in repo: CodeRepository) async throws -> GitCommit? {
        // Without an item version Azure includes other branches, even when a default is configured.
        guard let name = repo.defaultName else { return nil }
        return try await commits(repository: repo.id, version: name, type: "branch", skip: 0, top: 1).first
    }

    public func commits(repository: String, ref: GitRef, skip: Int, top: Int) async throws -> [GitCommit] {
        try await commits(repository: repository, version: ref.shortName, type: ref.versionType, skip: skip, top: top)
    }

    private func commits(repository: String, version: String, type: String, skip: Int, top: Int) async throws -> [GitCommit] {
        let endpoint = gitURL(repository, "commits", [
            "searchCriteria.itemVersion.version": version, "searchCriteria.itemVersion.versionType": type,
            "searchCriteria.includeUserImageUrl": "true", "$top": String(top), "$skip": String(skip),
        ])
        return try await get(endpoint, as: ValueList<GitCommit>.self).value
    }

    public func commit(repository: String, id: String) async throws -> GitCommit {
        try await get(gitURL(repository, "commits/\(id)"))
    }

    public func commitChanges(repository: String, id: String) async throws -> [ChangeEntry] {
        var files = [ChangeEntry]()
        var skip = 0
        let limit = 1000
        while true {
            let page: CommitChanges = try await get(gitURL(repository, "commits/\(id)/changes",
                                                          ["top": String(limit), "skip": String(skip)]))
            files += page.files
            if page.changes.count < limit { return files }
            skip += page.changes.count
        }
    }
}
