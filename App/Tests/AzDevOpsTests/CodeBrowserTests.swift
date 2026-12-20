import Foundation
import Testing
import UIKit
import AzDevOpsKit
@testable import AzDevOps

@Suite @MainActor
struct CodeBrowserTests {
    private let demo = AzureClient(organization: DemoTransport.organization, token: "", transport: DemoTransport())

    @Test func filtersProjectsBeforeSearching() async throws {
        let projects = try await demo.projects()
        let repos = try await demo.repositories()
        let visible = CodeRepository.groups(repos, projects: projects, search: " IOS ")
        #expect(visible.map(\.0.name) == ["Contoso App"])
        #expect(visible.first?.1.first?.name == "contoso-ios")
        #expect(CodeRepository.groups(repos, projects: projects.filter { $0.name == "Platform" }, search: "").isEmpty)
        #expect(CodeRepository.groups(repos, projects: projects, search: "app").count == 1)
        #expect(CodeRepository.groups(repos, projects: projects, search: "android").isEmpty)
    }

    @Test func treeAndBreadcrumbs() throws {
        let rows = """
        [
          {"path":"/src/ReadMe.MD","gitObjectType":"blob","objectId":"f1"},
          {"path":"/src/z","gitObjectType":"tree","objectId":"t1"},
          {"path":"/src/2.swift","gitObjectType":"blob","objectId":"f2"},
          {"path":"/src/10.swift","gitObjectType":"blob","objectId":"f3"}
        ]
        """
        let folder = try CodeFolder(JSONDecoder().decode([GitItem].self, from: Data(rows.utf8)))
        #expect(folder.entries.map(\.name) == ["z", "2.swift", "10.swift", "ReadMe.MD"])
        #expect(folder.readme?.markdown == true)
        #expect(folder.entries[1].language == "swift")
        #expect(CodeFolder.ancestors(of: "/src/a b/c") == ["/", "/src", "/src/a b", "/src/a b/c"])
        #expect(CodeFolder.parent(of: "/src") == "/")
        #expect(CodeFolder.parent(of: "/src/a.swift") == "/src")
    }

    @Test func branchAndTagSelectionAndDemoGuard() async throws {
        let repo = try #require(try await demo.repositories().first)
        let model = CodeBrowser(repo: repo, client: demo, openPath: "Sources/App.swift")
        await model.reload()
        #expect(model.current?.shortName == "main")
        #expect(model.folder == "/Sources")
        #expect(model.stats["feature/home"]?.aheadCount == 1)
        for invalid in ["", "bad name", "/x", "x..y", ".x", "a//b", "main", "a/b.lock", "a/"] {
            #expect(model.branchNameIssue(invalid) != nil)
        }
        #expect(model.branchNameIssue("feature/支援") == nil)
        let tag = try #require(model.tags.first)
        model.choose(tag)
        #expect(model.folder == "/" && model.requestedPath == nil)
        #expect(model.current?.isTag == true)
        let rows = try await demo.directory(repository: repo.id, path: "/", ref: tag)
        model.preview = CodeFolder(rows).readme
        model.choose(tag)
        #expect(model.preview?.name == "README.md")
        #expect(repo.link(path: "/README.md", ref: tag).absoluteString.contains("version=GTv2.3"))
        for deleting in [true, false] {
            #expect(await model.updateBranch(name: "tmp", commit: tag.objectId, deleting: deleting) == "示範資料不會送出變更。")
        }
    }

    @Test func pagingAndSearchingAllLoadedMessages() async throws {
        let ref = try #require(try await demo.refs(repository: "r1").first)
        let pages = CommitHistory(pageSize: 2)
        async let first: Void = pages.load(demo, repository: "r1", ref: ref)
        async let duplicate: Void = pages.load(demo, repository: "r1", ref: ref)
        _ = await (first, duplicate)
        #expect(pages.commits.count == 2 && pages.hasMore && !pages.loading)
        #expect(pages.commits.first?.subject == "更新首頁歡迎詞")
        #expect(pages.commits.contains { $0.matches("問候語") })
        #expect(!pages.commits.contains { $0.matches("OMAR") })
        await pages.load(demo, repository: "r1", ref: ref)
        #expect(pages.commits.count == 3 && !pages.hasMore)
        #expect(pages.commits.contains { $0.matches("OMAR") })
        await pages.load(demo, repository: "r1", ref: ref, reset: true)
        #expect(pages.commits.count == 2 && pages.hasMore)
    }

    @Test func fileKindsAndByteLimit() {
        guard case .text = CodeFile.decode(Data(repeating: 65, count: 300_000)) else {
            Issue.record("300 KB is still previewable")
            return
        }
        for bytes in [Data([0, 1, 2]), Data([255, 255]), Data(repeating: 65, count: 300_001)] {
            guard case let .unavailable(size) = CodeFile.decode(bytes) else {
                Issue.record("Expected size-only preview")
                continue
            }
            #expect(size == bytes.count)
        }
        guard case .image = CodeFile.decode(DemoImage.png) else {
            Issue.record("PNG should display as an image")
            return
        }
    }
}
