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

    @Test func switchingBranchKeepsFolderOnlyWhenAsked() async throws {
        let repo = try #require(try await demo.repositories().first)
        let model = CodeBrowser(repo: repo, client: demo, openPath: "Sources/App.swift")
        await model.reload()
        let other = try #require(model.branches.first { $0.shortName == "feature/home" })
        model.choose(other, keepingFolder: true)
        #expect(model.folder == "/Sources")
        #expect(model.current?.shortName == "feature/home")
        model.choose(other)
        #expect(model.folder == "/")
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

    @Test func commitDiffChecksBlobSizeBeforeDownloadingBlobs() async throws {
        final class RecordingTransport: Transport, @unchecked Sendable {
            private let lock = NSLock()
            private var _requests: [(path: String, accept: String?)] = []
            let sizes: [String: Int64]
            let payloads: [String: Data]

            init(sizes: [String: Int64], payloads: [String: Data] = [:]) {
                self.sizes = sizes
                self.payloads = payloads
            }

            var requests: [(path: String, accept: String?)] {
                lock.withLock { _requests }
            }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let accept = request.value(forHTTPHeaderField: "Accept")
                lock.withLock { _requests.append((url.path(), accept)) }
                let id = url.lastPathComponent
                if accept?.contains("application/json") == true {
                    let size = sizes[id] ?? 0
                    let json = #"{"objectId":"\#(id)","size":\#(size)}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                let data = payloads[id] ?? Data()
                return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        // 1. Oversized new blob: metadata is fetched, raw octet-stream download is skipped for BOTH sides.
        let bigChange = try JSONDecoder().decode(
            ChangeEntry.self,
            from: Data(#"{"changeType":"edit","item":{"path":"/Data/big.txt","objectId":"newBig","originalObjectId":"oldSmall"}}"#.utf8)
        )
        let bigTransport = RecordingTransport(sizes: ["oldSmall": 120, "newBig": 450_000])
        let bigClient = AzureClient(organization: "org", token: "t", transport: bigTransport)
        let bigResult = try await CommitDiffLoader.load(change: bigChange, repository: "r1", client: bigClient)
        #expect(bigResult == .unavailable(.tooLarge(byteSize: 450_000)))
        #expect(bigTransport.requests.allSatisfy { $0.accept == "application/json" }, "must not download raw blob bytes when either side exceeds 300 KB")
        #expect(bigTransport.requests.count == 2)

        // 2. Small text blobs: metadata check passes, then both blobs download and decode.
        let smallChange = try JSONDecoder().decode(
            ChangeEntry.self,
            from: Data(#"{"changeType":"edit","item":{"path":"/Sources/App.swift","objectId":"newOk","originalObjectId":"oldOk"}}"#.utf8)
        )
        let smallTransport = RecordingTransport(
            sizes: ["oldOk": 3, "newOk": 3],
            payloads: ["oldOk": Data("old".utf8), "newOk": Data("new".utf8)]
        )
        let smallClient = AzureClient(organization: "org", token: "t", transport: smallTransport)
        let smallResult = try await CommitDiffLoader.load(change: smallChange, repository: "r1", client: smallClient)
        #expect(smallResult == .text(original: "old", modified: "new"))
        #expect(smallTransport.requests.filter { $0.accept == "application/octet-stream" }.count == 2)
    }

    @Test func sidebarRepoDetailStateHandlesLoadingFailureFoundAndMissing() async throws {
        let repos = try await demo.repositories()
        let repo = try #require(repos.first)

        guard case .loading = SidebarShell.repoDetailState(id: repo.id, repos: .loading) else {
            Issue.record("Expected loading state")
            return
        }
        guard case .failed = SidebarShell.repoDetailState(id: repo.id, repos: .failed(URLError(.notConnectedToInternet))) else {
            Issue.record("Expected failed state")
            return
        }
        guard case let .found(found) = SidebarShell.repoDetailState(id: repo.id, repos: .loaded(repos)), found.id == repo.id else {
            Issue.record("Expected found state")
            return
        }
        guard case .missing(empty: false) = SidebarShell.repoDetailState(id: "missing-id", repos: .loaded(repos)) else {
            Issue.record("Expected missing(empty: false) state")
            return
        }
        guard case .missing(empty: true) = SidebarShell.repoDetailState(id: "", repos: .loaded([])) else {
            Issue.record("Expected missing(empty: true) state")
            return
        }
    }

    @Test func repoScreenCommitsStateHandlesEmptyRepoAndRefsFailure() async throws {
        struct StubTransport: Transport {
            let handler: @Sendable (URLRequest) async throws -> (Data, Int)
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let (data, code) = try await handler(request)
                return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
        }

        let repo = try #require(try await demo.repositories().first)

        // 1. Refs failure -> .failed (not stuck loading).
        let failClient = AzureClient(organization: "org", token: "t", transport: StubTransport { _ in
            throw URLError(.notConnectedToInternet)
        })
        let failingBrowser = CodeBrowser(repo: repo, client: failClient)
        guard case .loading = RepoScreen.commitsState(for: failingBrowser) else {
            Issue.record("Expected loading before reload")
            return
        }
        await failingBrowser.reload()
        guard case .failed = RepoScreen.commitsState(for: failingBrowser) else {
            Issue.record("Expected failed state after refs error")
            return
        }

        // 2. Empty repo (0 branches, 0 tags) -> .empty (not stuck loading).
        let emptyClient = AzureClient(organization: "org", token: "t", transport: StubTransport { _ in
            (Data(#"{"value":[]}"#.utf8), 200)
        })
        let emptyBrowser = CodeBrowser(repo: repo, client: emptyClient)
        await emptyBrowser.reload()
        guard case .empty = RepoScreen.commitsState(for: emptyBrowser) else {
            Issue.record("Expected empty state for repo with no refs")
            return
        }

        // 3. Populated repo -> .ready(ref).
        let okBrowser = CodeBrowser(repo: repo, client: demo)
        await okBrowser.reload()
        guard case let .ready(ref) = RepoScreen.commitsState(for: okBrowser), ref.shortName == "main" else {
            Issue.record("Expected ready state with main ref")
            return
        }
    }

    @Test func codeFileBranchSwitchDistinguishesNetworkErrorFromMissingFile() async throws {
        struct FailingTransport: Transport {
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                throw URLError(.notConnectedToInternet)
            }
        }

        let refs = try await demo.refs(repository: "r1")
        let mainRef = try #require(refs.first { $0.shortName == "main" })
        let featureRef = try #require(refs.first { $0.shortName == "feature/home" })

        // 1. Network error must report .failed, NOT .missing.
        let offlineClient = AzureClient(organization: "org", token: "t", transport: FailingTransport())
        let failedResult = await CodeFileView.resolveBranchSwitch(
            client: offlineClient,
            repository: "r1",
            itemPath: "/Sources/App.swift",
            target: featureRef
        )
        guard case let .failed(message) = failedResult, !message.isEmpty else {
            Issue.record("Expected .failed on network error, got \(failedResult)")
            return
        }

        // 2. Listing succeeds without the file -> .missing.
        let missingResult = await CodeFileView.resolveBranchSwitch(
            client: demo,
            repository: "r1",
            itemPath: "/Sources/Home.swift",
            target: mainRef
        )
        #expect(missingResult == .missing)

        // 3. Listing succeeds with the file -> .found.
        let foundResult = await CodeFileView.resolveBranchSwitch(
            client: demo,
            repository: "r1",
            itemPath: "/Sources/App.swift",
            target: featureRef
        )
        guard case let .found(item) = foundResult, item.path == "/Sources/App.swift" else {
            Issue.record("Expected .found for existing file, got \(foundResult)")
            return
        }
    }

    @Test func repoScreenNormalizedPathFiltersRootFolderOnlyForFilesSection() {
        let rootOnly: [CodeRoute] = [.folder("/")]
        let nested: [CodeRoute] = [.folder("/"), .folder("/Sources"), .folder("/Sources/App")]

        #expect(RepoScreen.normalizedPath(rootOnly, for: .files).isEmpty)
        #expect(RepoScreen.normalizedPath(nested, for: .files) == [.folder("/Sources"), .folder("/Sources/App")])
        #expect(RepoScreen.normalizedPath(rootOnly, for: .branches) == [.folder("/")])
        #expect(RepoScreen.normalizedPath(nested, for: .branches) == nested)
    }
}
