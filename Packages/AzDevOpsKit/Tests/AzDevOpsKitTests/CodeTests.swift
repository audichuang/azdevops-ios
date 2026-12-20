import Foundation
import Testing
@testable import AzDevOpsKit

private final class FixtureBundle {}

@Suite struct CodeTests {
    @Test func capturedAzureResponses() throws {
        struct Capture: Decodable {
            let repository: CodeRepository
            let ref: GitRef
            let stats: BranchStats
            let items: ValueList<GitItem>
            let tree: GitTree
            let commit, summary: GitCommit
            let changes: CommitChanges
        }
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: FixtureBundle.self)
        #endif
        let url = try #require(bundle.url(forResource: "Code", withExtension: "json"))
        let sample = try AzureJSON.decoder.decode(Capture.self, from: Data(contentsOf: url))
        #expect(sample.repository.defaultName == "main")
        #expect(sample.repository.size == 1407)
        #expect(sample.ref.shortName == sample.stats.name)
        #expect(sample.stats.aheadCount == 1 && sample.stats.behindCount == 2)
        #expect(sample.stats.commit.id == sample.ref.objectId)
        #expect(sample.items.value.filter(\.isFolder).count == 4)
        #expect(sample.tree.treeEntries.first?.size == 160)
        #expect(sample.commit.parents?.count == 1)
        #expect(sample.summary.author?.imageUrl != nil && sample.summary.author?.date != nil)
        #expect(sample.changes.files.map(\.changeType) == ["delete", "edit, rename"])
        #expect(sample.changes.files.last?.originalPath == "/src/Utils.swift")
        let link = sample.repository.link(path: "/a+b & c#1", ref: sample.ref)
        #expect(link.absoluteString.contains("path=/a%2Bb%20%26%20c%231&version=GBfeature/cleanup"))

        let metaURL = try #require(bundle.url(forResource: "blob_metadata", withExtension: "json"))
        let blobMeta = try AzureJSON.decoder.decode(GitBlobMetadata.self, from: Data(contentsOf: metaURL))
        #expect(blobMeta.objectId == "3d4253120bd18ac9eef22aa4e7dada538df74474")
        #expect(blobMeta.size == 262)
    }

    private struct RefTransport: Transport {
        let deleting: Bool
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try #require(request.url)
            #expect(request.httpMethod == "POST" && url.path.hasSuffix("/repos/refs"))
            let body = try JSONDecoder().decode([[String: String]].self, from: #require(request.httpBody))
            let zero = String(repeating: "0", count: 40)
            #expect(body == [["name": "refs/heads/feature/code", "oldObjectId": deleting ? "tip" : zero,
                              "newObjectId": deleting ? zero : "tip"]])
            let result = deleting
                ? #"{"value":[{"success":false,"updateStatus":"staleOldObjectId"}]}"#
                : #"{"value":[{"success":true,"updateStatus":"succeeded"}]}"#
            return (Data(result.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func conditionalRefUpdates() async throws {
        let create = AzureClient(organization: "example", token: "", transport: RefTransport(deleting: false))
        try await create.createBranch(repository: "repos", name: "feature/code", commit: "tip")
        let delete = AzureClient(organization: "example", token: "", transport: RefTransport(deleting: true))
        await #expect(throws: BranchUpdateError.self) {
            try await delete.deleteBranch(repository: "repos", name: "feature/code", expectedCommit: "tip")
        }
    }

    @Test func demoBrowser() async throws {
        let api = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())
        let repo = try #require(try await api.repositories().first)
        let head = try #require(try await api.refs(repository: repo.id).first)
        let tag = try #require(try await api.refs(repository: repo.id, tags: true).first)
        #expect(tag.isTag && tag.shortName == "v2.3")
        #expect(try await api.branchStats(repository: repo.id, relativeTo: repo.defaultName).count >= 2)
        let root = try await api.directory(repository: repo.id, path: "/", ref: head)
        #expect(root.contains { $0.name == "README.md" && $0.size != nil })
        let docs = try await api.directory(repository: repo.id, path: "/Docs", ref: head)
        let icon = try #require(docs.first { $0.name == "AppIcon.png" })
        let image = try await api.blob(repository: repo.id, objectId: icon.objectId)
        #expect(image.starts(with: [0x89, 0x50, 0x4e, 0x47]) && icon.size == Int64(image.count))
        let source = try await api.directory(repository: repo.id, path: "/Sources", ref: head)
        let swift = try #require(source.first { $0.name == "App.swift" })
        let swiftMeta = try await api.blobMetadata(repository: repo.id, objectId: swift.objectId)
        let bytes = try await api.blob(repository: repo.id, objectId: swift.objectId)
        #expect(swiftMeta.size == Int64(bytes.count))
        #expect(String(decoding: bytes, as: UTF8.self).contains("import SwiftUI"))
        let list = try await api.commits(repository: repo.id, ref: head, skip: 0, top: 2)
        #expect(list.count == 2 && list.first?.id == head.objectId)
        #expect(try await api.commit(repository: repo.id, id: head.objectId).parents == [list[1].id])
        #expect(try await api.commitChanges(repository: repo.id, id: head.objectId).count == 1)
    }
}

extension LiveTests {
    @Test func repositoryReads() async throws {
        let repos = try await client.repositories()
        #expect(repos.contains { $0.project.name == "Platform" })
        let repo = try #require(repos.first { $0.name == "Mobile App" })
        let branches = try await client.refs(repository: repo.id)
        let head = try #require(branches.first { $0.name == repo.defaultBranch })
        #expect(try await client.refs(repository: repo.id, tags: true).allSatisfy(\.isTag))
        let latest = try await client.latestDefaultCommit(in: repo)
        #expect(latest?.id == head.objectId && latest?.committer?.date != nil)
        let stats = try await client.branchStats(repository: repo.id, relativeTo: repo.defaultName)
        #expect(stats.contains { $0.name == head.shortName && $0.aheadCount == 0 && $0.behindCount == 0 })
        let root = try await client.directory(repository: repo.id, path: "/", ref: head)
        #expect(root.contains { $0.isFolder && $0.name == "src" })
        let readme = try #require(root.first { $0.name == "README.md" })
        let readmeMeta = try await client.blobMetadata(repository: repo.id, objectId: readme.objectId)
        let bytes = try await client.blob(repository: repo.id, objectId: readme.objectId)
        #expect(readmeMeta.objectId == readme.objectId && readmeMeta.size == Int64(bytes.count))
        #expect(readme.size == Int64(bytes.count) && String(decoding: bytes, as: UTF8.self).contains("Mobile App"))
        let cleanup = try #require(branches.first { $0.shortName == "feature/cleanup" })
        let first = try await client.commits(repository: repo.id, ref: cleanup, skip: 0, top: 1)
        #expect(first.count == 1 && first.first?.id == cleanup.objectId)
        let second = try await client.commits(repository: repo.id, ref: cleanup, skip: 1, top: 1)
        let detail = try await client.commit(repository: repo.id, id: cleanup.objectId)
        #expect(second.count == 1 && detail.parents?.first == second.first?.id)
        let files = try await client.commitChanges(repository: repo.id, id: detail.id)
        #expect(files.contains { $0.originalPath == "/src/Utils.swift" && $0.item.path == "/src/Support/StringHelpers.swift" })
        #expect(files.contains { $0.item.path == "/src/Legacy.swift" && $0.changeType == "delete" })
    }
}
