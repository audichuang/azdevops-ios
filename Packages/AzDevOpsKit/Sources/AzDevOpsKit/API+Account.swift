import Foundation

extension AzureClient {
    /// Validates the PAT. An org-scoped PAT cannot call the global profile endpoint, so fall back to the org-scoped one.
    public func profile() async throws -> Profile {
        do { return try await get(url(Self.vssps, "_apis/profile/profiles/me", version: "7.1-preview.3")) }
        catch APIError.unauthorized where !organization.isEmpty {
            return try await get(url(Self.vssps.appending(path: organization), "_apis/profile/profiles/me", version: "7.1-preview.3"))
        }
    }

    /// Needs a PAT created for "All accessible organizations".
    public func accounts(memberId: String) async throws -> [Account] {
        try await get(url(Self.accountsHost, "_apis/accounts", ["memberId": memberId], version: "7.1"), as: ValueList<Account>.self).value
    }

    public func projects() async throws -> [Project] {
        var all: [Project] = []
        var skip = 0
        while true {
            let page = try await get(url(base, "_apis/projects", ["$top": "200", "$skip": String(skip)]), as: ValueList<Project>.self).value
            all += page
            if page.count < 200 { return all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
            skip += page.count
        }
    }

    public func teams(project: String) async throws -> [Team] {
        try await get(url(base, "_apis/projects/\(project)/teams", ["$top": "500"]), as: ValueList<Team>.self).value
    }

    /// Resolves @<GUID> mention tokens to display names.
    public func identityNames(_ ids: [String]) async throws -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        struct Resp: Decodable { let value: [Item]; struct Item: Decodable { let id: String; let providerDisplayName: String?; let customDisplayName: String? } }
        let resp = try await get(url(Self.vssps.appending(path: organization), "_apis/identities", ["identityIds": ids.joined(separator: ","), "queryMembership": "None"]), as: Resp.self)
        return Dictionary(resp.value.map { ($0.id.lowercased(), $0.customDisplayName ?? $0.providerDisplayName ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    /// The identity GUID of the signed-in user (used for votes and auto-complete).
    public func myIdentityId() async throws -> String {
        struct Resp: Decodable { let authenticatedUser: User; struct User: Decodable { let id: String } }
        return try await get(url(base, "_apis/connectionData", version: "7.1-preview"), as: Resp.self).authenticatedUser.id
    }

    /// Avatar bytes; needs auth so the UI cannot use AsyncImage directly.
    public func avatar(descriptorOrId: String) async throws -> Data {
        let path = descriptorOrId.contains(".") ? "_apis/GraphProfile/MemberAvatars/\(descriptorOrId)" : "_api/_common/identityImage"
        let u = descriptorOrId.contains(".")
            ? url(base, path, ["size": "large"], version: "7.1-preview.1")
            : url(base, path, ["id": descriptorOrId, "size": "2"], version: "7.1")
        return try await data("GET", u, accept: "image/*")
    }

    /// Any Azure DevOps URL (images, attachments) fetched with the PAT.
    public static func isAzureHost(_ host: String) -> Bool {
        host == "dev.azure.com" || host.hasSuffix(".dev.azure.com") || host.hasSuffix(".visualstudio.com")
    }

    public func authorizedData(_ url: URL) async throws -> Data {
        // The PAT must only go to Azure DevOps hosts; rich text can point images anywhere.
        guard url.scheme == "https", let host = url.host()?.lowercased(), AzureClient.isAzureHost(host) else { throw APIError.invalidResponse }
        return try await data("GET", url, accept: "*/*")
    }
}
