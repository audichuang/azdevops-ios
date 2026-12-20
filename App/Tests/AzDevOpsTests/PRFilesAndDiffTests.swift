import Foundation
import Testing
@testable import AzDevOps
@testable import AzDevOpsKit

private func decodeChange(_ json: String) throws -> ChangeEntry {
    try JSONDecoder().decode(ChangeEntry.self, from: Data(json.utf8))
}

private func decodeIteration(_ json: String) throws -> Iteration {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Iteration.self, from: Data(json.utf8))
}

@Suite("PR Files tree, viewed state, iteration picker, and navigation")
@MainActor
struct PRFilesAndDiffTests {

    @Test func treeBuilderCompactsSingleChildFoldersSortsAndFiltersFolderEntries() throws {
        let entries = try [
            decodeChange(#"{"changeType":"add","item":{"path":"/Sources/Auth/"}}"#),
            decodeChange(#"{"changeType":"edit","item":{"path":"/Sources/Auth/TokenStore.swift"}}"#),
            decodeChange(#"{"changeType":"add","item":{"path":"/Sources/Auth/Keychain.swift"}}"#),
            decodeChange(#"{"changeType":"delete","originalPath":"/Sources/Auth/CookieStore.swift","item":{"path":null}}"#),
            decodeChange(#"{"changeType":"edit, rename","originalPath":"/Docs/login.md","item":{"path":"/Docs/auth.md"}}"#),
            decodeChange(#"{"changeType":"edit","item":{"path":"/README.md"}}"#),
        ]

        let tree = PRFileTreeBuilder.build(from: entries)
        // Top level: folders sorted alphabetically ("Docs", "Sources/Auth"), then root file "README.md"
        #expect(tree.count == 3)
        guard case let .folder(id0, name0, children0) = tree[0] else {
            Issue.record("Expected Docs folder first")
            return
        }
        #expect(id0 == "/Docs")
        #expect(name0 == "Docs")
        #expect(children0.count == 1)

        guard case let .folder(id1, name1, children1) = tree[1] else {
            Issue.record("Expected compacted Sources/Auth folder second")
            return
        }
        #expect(id1 == "/Sources/Auth")
        #expect(name1 == "Sources/Auth")
        #expect(children1.count == 3)

        guard case let .file(rootFile) = tree[2] else {
            Issue.record("Expected README.md at root third")
            return
        }
        #expect(rootFile.displayPath == "/README.md")

        // Flattened visual DFS order matches tree order
        let ordered = PRFileTreeBuilder.flattenFiles(from: tree)
        #expect(ordered.map(\.displayPath) == [
            "/Docs/auth.md",
            "/Sources/Auth/CookieStore.swift",
            "/Sources/Auth/Keychain.swift",
            "/Sources/Auth/TokenStore.swift",
            "/README.md",
        ])

        // Collapsing /Sources/Auth hides its 3 child files but preserves folder viewed counts
        let visible = PRFileTreeBuilder.visibleRows(
            from: tree,
            collapsedFolders: ["/Sources/Auth"],
            viewedPaths: ["/Sources/Auth/Keychain.swift", "/Sources/Auth/TokenStore.swift"]
        )
        #expect(visible.count == 4) // Docs, auth.md, Sources/Auth (collapsed), README.md
        if case let .folder(id, _, _, fileCount, viewedCount, isCollapsed) = visible[2] {
            #expect(id == "/Sources/Auth")
            #expect(fileCount == 3)
            #expect(viewedCount == 2)
            #expect(isCollapsed == true)
        } else {
            Issue.record("Expected collapsed Sources/Auth folder row")
        }
    }

    @Test func viewedFilesStoreScopesPerOrgRepoPRAndIteration() throws {
        let suite = "PRViewedFilesTest-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ViewedFilesStore(defaults: defaults)
        store.setViewed(true, path: "/Sources/A.swift", org: "org1", repoId: "r1", prId: 11, iterationId: 1)
        store.setViewed(true, path: "/Sources/B.swift", org: "org1", repoId: "r1", prId: 11, iterationId: 2)
        store.setViewed(true, path: "/Sources/C.swift", org: "org1", repoId: "r1", prId: 12, iterationId: 2)

        #expect(store.viewedPaths(org: "org1", repoId: "r1", prId: 11, iterationId: 1) == ["/Sources/A.swift"])
        #expect(store.viewedPaths(org: "org1", repoId: "r1", prId: 11, iterationId: 2) == ["/Sources/B.swift"])
        #expect(store.viewedPaths(org: "org1", repoId: "r1", prId: 12, iterationId: 2) == ["/Sources/C.swift"])

        let afterToggle = store.toggleViewed(path: "/Sources/B.swift", org: "org1", repoId: "r1", prId: 11, iterationId: 2)
        #expect(afterToggle.isEmpty)
        #expect(store.viewedPaths(org: "org1", repoId: "r1", prId: 11, iterationId: 1) == ["/Sources/A.swift"])
    }

    @Test func iterationComparisonOptionsAndCommitResolution() throws {
        let iters = try [
            decodeIteration(#"{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}}"#),
            decodeIteration(#"{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}"#),
            decodeIteration(#"{"id":3,"sourceRefCommit":{"commitId":"src3"},"commonRefCommit":{"commitId":"base0"}}"#),
        ]

        let options = IterationComparison.options(for: iters)
        #expect(options.first == IterationComparison(targetIterationId: 3, baseIterationId: 0))
        #expect(options.contains(IterationComparison(targetIterationId: 3, baseIterationId: 2)))
        #expect(options.contains(IterationComparison(targetIterationId: 3, baseIterationId: 1)))
        #expect(options.contains(IterationComparison(targetIterationId: 2, baseIterationId: 1)))

        let allPair = IterationComparison(targetIterationId: 3, baseIterationId: 0).commitPair(in: iters)
        #expect(allPair.oldCommit == "base0")
        #expect(allPair.newCommit == "src3")

        let incPair = IterationComparison(targetIterationId: 3, baseIterationId: 2).commitPair(in: iters)
        #expect(incPair.oldCommit == "src2")
        #expect(incPair.newCommit == "src3")
    }

    @Test func navigatorPrevNextAndLaunchPathMatching() throws {
        let files = try [
            decodeChange(#"{"changeType":"edit","item":{"path":"/Docs/auth.md"}}"#),
            decodeChange(#"{"changeType":"add","item":{"path":"/Sources/Auth/Keychain.swift"}}"#),
            decodeChange(#"{"changeType":"edit","item":{"path":"/Sources/Auth/TokenStore.swift"}}"#),
        ]

        let firstNav = PRFileNavigator(orderedFiles: files, selectedPath: "/Docs/auth.md")
        #expect(!firstNav.canGoPrevious)
        #expect(firstNav.canGoNext)
        #expect(firstNav.nextPath == "/Sources/Auth/Keychain.swift")
        #expect(firstNav.positionLabel == "1/3")

        let midNav = PRFileNavigator(orderedFiles: files, selectedPath: "/Sources/Auth/Keychain.swift")
        #expect(midNav.canGoPrevious)
        #expect(midNav.canGoNext)
        #expect(midNav.previousPath == "/Docs/auth.md")
        #expect(midNav.nextPath == "/Sources/Auth/TokenStore.swift")
        #expect(midNav.positionLabel == "2/3")

        let lastNav = PRFileNavigator(orderedFiles: files, selectedPath: "/Sources/Auth/TokenStore.swift")
        #expect(lastNav.canGoPrevious)
        #expect(!lastNav.canGoNext)
        #expect(lastNav.positionLabel == "3/3")

        #expect(PRFileNavigator.matchPath("/Sources/Auth/TokenStore.swift", in: files) == "/Sources/Auth/TokenStore.swift")
        #expect(PRFileNavigator.matchPath("Sources/Auth/TokenStore.swift", in: files) == "/Sources/Auth/TokenStore.swift")
        #expect(PRFileNavigator.matchPath("TokenStore.swift", in: files) == "/Sources/Auth/TokenStore.swift")
        #expect(PRFileNavigator.matchPath("missing.swift", in: files) == nil)
    }

    @Test func launchConfigParsesAllScreenshotHooks() {
        let config = PRLaunchConfig(arguments: [
            "AzDevOps",
            "-openPR", "11",
            "-prTab", "files",
            "-openFile", "/Sources/Engine/DiffBenchmarkEngine.swift",
            "-diffMode", "split",
            "-fullscreen",
        ])
        #expect(config.openPRId == 11)
        #expect(config.prTab == .files)
        #expect(config.openFile == "/Sources/Engine/DiffBenchmarkEngine.swift")
        #expect(config.diffMode == .split)
        #expect(config.fullScreen == true)

        let defaults = PRLaunchConfig(arguments: ["AzDevOps"])
        #expect(defaults.openPRId == nil)
        #expect(defaults.prTab == nil)
        #expect(defaults.openFile == nil)
        #expect(defaults.diffMode == nil)
        #expect(defaults.fullScreen == false)
    }

    @Test func commitDiffBlobResolverHandlesAddDeleteEditAndRename() throws {
        let zero = String(repeating: "0", count: 40)

        let added = try decodeChange(#"{"changeType":"add","item":{"path":"/Sources/New.swift","objectId":"aaa111","originalObjectId":""}}"#)
        let addPair = CommitDiffBlobResolver.blobIds(for: added)
        #expect(addPair.old == nil)
        #expect(addPair.new == "aaa111")

        let deleted = try decodeChange(#"{"changeType":"delete","item":{"path":"/Sources/Old.swift","objectId":"","originalObjectId":"bbb222"}}"#)
        let delPair = CommitDiffBlobResolver.blobIds(for: deleted)
        #expect(delPair.old == "bbb222")
        #expect(delPair.new == nil)

        let deletedWithZero = try decodeChange("{\"changeType\":\"delete\",\"item\":{\"path\":\"/Sources/Old2.swift\",\"objectId\":\"\(zero)\",\"originalObjectId\":\"bbb333\"}}")
        let delZeroPair = CommitDiffBlobResolver.blobIds(for: deletedWithZero)
        #expect(delZeroPair.old == "bbb333")
        #expect(delZeroPair.new == nil)

        let edited = try decodeChange(#"{"changeType":"edit","item":{"path":"/Sources/App.swift","objectId":"ccc444","originalObjectId":"ccc333"}}"#)
        let editPair = CommitDiffBlobResolver.blobIds(for: edited)
        #expect(editPair.old == "ccc333")
        #expect(editPair.new == "ccc444")

        let editRename = try decodeChange(#"{"changeType":"edit, rename","sourceServerItem":"/src/Utils.swift","item":{"path":"/src/Support/StringHelpers.swift","objectId":"ddd222","originalObjectId":"ddd111"}}"#)
        let editRenamePair = CommitDiffBlobResolver.blobIds(for: editRename)
        #expect(editRenamePair.old == "ddd111")
        #expect(editRenamePair.new == "ddd222")

        let pureRenameNoOrigId = try decodeChange(#"{"changeType":"rename","sourceServerItem":"/OldName.swift","item":{"path":"/NewName.swift","objectId":"eee111"}}"#)
        let pureRenamePair = CommitDiffBlobResolver.blobIds(for: pureRenameNoOrigId)
        #expect(pureRenamePair.old == "eee111")
        #expect(pureRenamePair.new == "eee111")
    }

    @Test func richTextFallbackPreservesInlineMarkdownText() {
        let rendered = RichTextFallback.attributedString(for: "Nice improvement raising `maxWordHighlightLength` to **500**!")
        let plain = String(rendered.characters)
        #expect(plain.contains("Nice improvement raising"))
        #expect(plain.contains("maxWordHighlightLength"))
        #expect(plain.contains("500"))
        #expect(RichTextFallback.attributedString(for: "   \n ").characters.isEmpty)
    }

    @Test func prLoadKeepsDefaultComparisonNilToFollowNewIterations() async throws {
        let prJSON = """
        {
          "pullRequestId": 10,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 10",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        final class IterTransport: Transport, @unchecked Sendable {
            let prJSON: String
            nonisolated(unsafe) var maxIter = 2
            init(prJSON: String) { self.prJSON = prJSON }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let json: String
                if path.hasSuffix("/pullrequests/10") {
                    json = prJSON
                } else if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    json = #"{"value":[]}"#
                } else if path.hasSuffix("/iterations") {
                    let iters = (1...maxIter).map { i in
                        #"{"id":\#(i),"sourceRefCommit":{"commitId":"src\#(i)"},"commonRefCommit":{"commitId":"base0"}}"#
                    }.joined(separator: ",")
                    json = #"{"value":[\#(iters)]}"#
                } else if path.contains("/iterations/") && path.hasSuffix("/changes") {
                    let iterPart = path.components(separatedBy: "/iterations/").last?.components(separatedBy: "/").first ?? "1"
                    json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"/Sources/Iter\#(iterPart).swift"}}]}"#
                } else {
                    json = "{}"
                }
                return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = IterTransport(prJSON: prJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let suite = "PRFollowLatest-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        #expect(model.selectedComparison == nil, "initial load must keep selectedComparison nil to follow latest")
        #expect(model.activeComparison == IterationComparison(targetIterationId: 2, baseIterationId: 0))
        #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/Iter2.swift"])

        // New iteration 3 pushed: refresh must automatically advance to 0->3.
        transport.maxIter = 3
        await model.load(client)
        #expect(model.selectedComparison == nil)
        #expect(model.activeComparison == IterationComparison(targetIterationId: 3, baseIterationId: 0))
        #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/Iter3.swift"])

        // Explicit non-default comparison survives refresh when it still exists.
        let explicit = IterationComparison(targetIterationId: 2, baseIterationId: 1)
        await model.selectComparison(explicit, client: client)
        #expect(model.selectedComparison == explicit)
        await model.load(client)
        #expect(model.selectedComparison == explicit)
        #expect(model.activeComparison == explicit)

        // Switching explicitly back to latest all-changes resets selectedComparison to nil.
        await model.selectComparison(IterationComparison(targetIterationId: 3, baseIterationId: 0), client: client)
        #expect(model.selectedComparison == nil)
        #expect(model.activeComparison == IterationComparison(targetIterationId: 3, baseIterationId: 0))

        // Stored selection that no longer exists resets to nil on refresh.
        model.selectedComparison = IterationComparison(targetIterationId: 99, baseIterationId: 1)
        await model.load(client)
        #expect(model.selectedComparison == nil)
        #expect(model.activeComparison == IterationComparison(targetIterationId: 3, baseIterationId: 0))
    }
}
