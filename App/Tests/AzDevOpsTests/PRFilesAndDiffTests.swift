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

    @Test func selectComparisonFetchesFirstGuardsGenerationAndBlocksStaleCache() async throws {
        actor Gate {
            private var conts: [CheckedContinuation<Void, Never>] = []
            private var opened = false
            func wait() async {
                if opened { return }
                await withCheckedContinuation { c in
                    if opened { c.resume() } else { conts.append(c) }
                }
            }
            func open() {
                opened = true
                let list = conts; conts = []
                list.forEach { $0.resume() }
            }
        }

        let prJSON = """
        {
          "pullRequestId": 12,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 12",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        final class RaceTransport: Transport, @unchecked Sendable {
            let prJSON: String
            let slowIter1Started = Gate()
            let slowIter1Gate = Gate()
            nonisolated(unsafe) var failCompareTo1 = false
            init(prJSON: String) { self.prJSON = prJSON }
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let compareTo = query.first { $0.name == "$compareTo" }?.value ?? "0"

                if path.hasSuffix("/pullrequests/12") {
                    return (Data(prJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}},{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/1/changes") {
                    await slowIter1Started.open()
                    await slowIter1Gate.wait()
                    let json = #"{"changeEntries":[{"changeType":"add","item":{"path":"/Sources/File.swift"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/2/changes") {
                    if compareTo == "1" {
                        if failCompareTo1 {
                            return (Data(#"{"message":"Temporary failure"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
                        }
                        let json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"/Sources/File.swift"}}]}"#
                        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    // 0->2 has File.swift as "add" (so old content is not fetched).
                    let json = #"{"changeEntries":[{"changeType":"add","item":{"path":"/Sources/File.swift"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/items") {
                    let version = query.first { $0.name == "versionDescriptor.version" }?.value ?? ""
                    let body = version == "src1" ? "v1 original" : "v2 modified"
                    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = RaceTransport(prJSON: prJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let suite = "PRSelectComparison-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        let oldAddChange = try #require(model.changes.first)
        #expect(oldAddChange.isAdd)

        // 1. Failed switch must leave selectedComparison, activeComparison, and changes untouched.
        transport.failCompareTo1 = true
        let comp1to2 = IterationComparison(targetIterationId: 2, baseIterationId: 1)
        await model.selectComparison(comp1to2, client: client)
        #expect(model.selectedComparison == nil)
        #expect(model.activeComparison == IterationComparison(targetIterationId: 2, baseIterationId: 0))
        #expect(model.changes == [oldAddChange])
        #expect(model.actionError != nil)

        // 2. While a slow switch (0->1) is in flight, activeComparison must NOT flip prematurely.
        transport.failCompareTo1 = false
        let comp0to1 = IterationComparison(targetIterationId: 1, baseIterationId: 0)
        let slowTask = Task { await model.selectComparison(comp0to1, client: client) }
        await transport.slowIter1Started.wait()
        #expect(model.activeComparison == IterationComparison(targetIterationId: 2, baseIterationId: 0), "activeComparison must not change before new changes return")

        // 3. A newer switch (1->2) completes first; the stale 0->1 completion must be ignored.
        await model.selectComparison(comp1to2, client: client)
        #expect(model.activeComparison == comp1to2)
        let newEditChange = try #require(model.changes.first)
        #expect(newEditChange.isEdit)

        await transport.slowIter1Gate.open()
        await slowTask.value
        #expect(model.activeComparison == comp1to2, "stale comparison response must not overwrite newer selection")
        #expect(model.changes == [newEditChange])

        // 4. Attempting to load contents with the stale `add` change under 1->2 must NOT poison cache for `newEditChange`.
        _ = try? await model.loadFileContents(for: oldAddChange, client: client)
        #expect(model.cachedFileContents(for: newEditChange) == nil)
        let content = try await model.loadFileContents(for: newEditChange, client: client)
        #expect(content == .text(original: "v1 original", modified: "v2 modified"))
    }

    @Test func nonLatestComparisonHidesInlineThreadsButKeepsFileCounts() async throws {
        let client = AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport())
        let pr = try #require(try await client.pullRequests(project: nil, status: .active).first)
        let suite = "PROlderComparisonThreads-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        let tokenStore = try #require(model.orderedFiles.first { $0.displayPath.hasSuffix("TokenStore.swift") })
        let fullCount = model.commentCount(for: tokenStore)
        #expect(fullCount > 0)
        #expect(model.isLatestAllChangesComparison)
        #expect(model.inlineThreads(for: tokenStore).count == fullCount)

        // Switch to incremental comparison (1 -> 2): inline threads hidden, file count preserved.
        let older = try #require(model.comparisonOptions.first { $0 != model.activeComparison })
        await model.selectComparison(older, client: client)
        #expect(!model.isLatestAllChangesComparison)
        let olderTokenStore = try #require(model.orderedFiles.first { $0.displayPath.hasSuffix("TokenStore.swift") })
        #expect(model.inlineThreads(for: olderTokenStore).isEmpty, "older comparison must not show inline threads")
        #expect(model.commentCount(for: olderTokenStore) == fullCount, "file-level thread count must be preserved")

        // Switch back to latest all changes restores inline threads.
        await model.switchToLatestAllChanges(client: client)
        #expect(model.isLatestAllChangesComparison)
        #expect(model.selectedComparison == nil)
        #expect(model.inlineThreads(for: tokenStore).count == fullCount)
    }

    @Test func prFileContentsReportsUnavailableForBinaryAndLargeFiles() async throws {
        let prJSON = """
        {
          "pullRequestId": 15,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 15",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        struct BinaryPRTransport: Transport {
            let prJSON: String
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if path.hasSuffix("/pullrequests/15") {
                    return (Data(prJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/changes") {
                    let json = #"{"changeEntries":[{"changeType":"add","item":{"path":"/Assets/logo.png"}},{"changeType":"add","item":{"path":"/Data/dump.json"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/items") {
                    let itemPath = query.first { $0.name == "path" }?.value ?? ""
                    if itemPath.hasSuffix(".png") {
                        return (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    return (Data(repeating: 65, count: 300_005), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let client = AzureClient(organization: "org", token: "t", transport: BinaryPRTransport(prJSON: prJSON))
        let suite = "PRBinaryTest-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)

        let pngChange = try #require(model.changes.first { $0.displayPath == "/Assets/logo.png" })
        let pngContent = try await model.loadFileContents(for: pngChange, client: client)
        #expect(pngContent == .unavailable(.binary(byteSize: 9)))

        let bigChange = try #require(model.changes.first { $0.displayPath == "/Data/dump.json" })
        let bigContent = try await model.loadFileContents(for: bigChange, client: client)
        #expect(bigContent == .unavailable(.tooLarge(byteSize: 300_005)))

        let webURL = model.fileWebURL(for: pngChange, base: client.base)
        #expect(webURL.absoluteString.contains("pullrequest/15"))
        #expect(webURL.absoluteString.contains("_a=files"))
    }

    @Test func refreshDuringPendingComparisonSwitchClearsLoadingChangesInBothOrders() async throws {
        actor Gate {
            private var conts: [CheckedContinuation<Void, Never>] = []
            private var opened = false
            func wait() async {
                if opened { return }
                await withCheckedContinuation { c in
                    if opened { c.resume() } else { conts.append(c) }
                }
            }
            func open() {
                opened = true
                let list = conts; conts = []
                list.forEach { $0.resume() }
            }
        }

        let prJSON = """
        {
          "pullRequestId": 20,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 20",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        final class OrderTransport: Transport, @unchecked Sendable {
            let prJSON: String
            var switchStarted = Gate()
            var switchGate = Gate()
            var refreshChangesStarted = Gate()
            var refreshChangesGate = Gate()
            nonisolated(unsafe) var holdRefreshChanges = false
            init(prJSON: String) { self.prJSON = prJSON }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let compareTo = query.first { $0.name == "$compareTo" }?.value ?? "0"

                if path.hasSuffix("/pullrequests/20") {
                    return (Data(prJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}},{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/2/changes") {
                    if compareTo == "1" {
                        await switchStarted.open()
                        await switchGate.wait()
                        let json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"/Sources/Inc.swift"}}]}"#
                        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    if holdRefreshChanges {
                        await refreshChangesStarted.open()
                        await refreshChangesGate.wait()
                    }
                    let json = #"{"changeEntries":[{"changeType":"add","item":{"path":"/Sources/All.swift"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let comp1to2 = IterationComparison(targetIterationId: 2, baseIterationId: 1)

        // Order 1: refresh completes BEFORE the pending comparison switch completes.
        do {
            let transport = OrderTransport(prJSON: prJSON)
            let client = AzureClient(organization: "org", token: "t", transport: transport)
            let suite = "PROrder1-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let model = PullRequestDetailModel(pr: pr, defaults: defaults)
            await model.load(client)
            #expect(!model.loadingChanges)

            let switchTask = Task { await model.selectComparison(comp1to2, client: client) }
            await transport.switchStarted.wait()
            #expect(model.loadingChanges)

            await model.load(client)
            #expect(!model.loadingChanges, "load applying changes must clear loadingChanges")
            #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/All.swift"])

            await transport.switchGate.open()
            await switchTask.value
            #expect(!model.loadingChanges)
            #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/All.swift"])
        }

        // Order 2: pending comparison switch completes BEFORE refresh completes.
        do {
            let transport = OrderTransport(prJSON: prJSON)
            let client = AzureClient(organization: "org", token: "t", transport: transport)
            let suite = "PROrder2-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let model = PullRequestDetailModel(pr: pr, defaults: defaults)
            await model.load(client)

            let switchTask = Task { await model.selectComparison(comp1to2, client: client) }
            await transport.switchStarted.wait()
            #expect(model.loadingChanges)

            transport.holdRefreshChanges = true
            let refreshTask = Task { await model.load(client) }
            await transport.refreshChangesStarted.wait()

            await transport.switchGate.open()
            await switchTask.value

            await transport.refreshChangesGate.open()
            await refreshTask.value
            #expect(!model.loadingChanges, "loadingChanges must be false after refresh finishes")
            #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/All.swift"])
        }
    }

    @Test func actionLoadStillAppliesPRStatusWhenComparisonSwitchHappensMeanwhile() async throws {
        actor Gate {
            private var conts: [CheckedContinuation<Void, Never>] = []
            private var opened = false
            func wait() async {
                if opened { return }
                await withCheckedContinuation { c in
                    if opened { c.resume() } else { conts.append(c) }
                }
            }
            func open() {
                opened = true
                let list = conts; conts = []
                list.forEach { $0.resume() }
            }
        }

        let makePRJSON: @Sendable (String) -> String = { status in
            """
            {
              "pullRequestId": 21,
              "status": "\(status)",
              "createdBy": {"id": "u1", "displayName": "Ann"},
              "creationDate": "2026-01-01T00:00:00Z",
              "title": "PR 21",
              "sourceRefName": "refs/heads/feat",
              "targetRefName": "refs/heads/main",
              "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
            }
            """
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(makePRJSON("active").utf8))

        final class AbandonRaceTransport: Transport, @unchecked Sendable {
            let makePRJSON: @Sendable (String) -> String
            let prReloadStarted = Gate()
            let prReloadGate = Gate()
            nonisolated(unsafe) var abandoned = false
            nonisolated(unsafe) var holdNextPRReload = false

            init(makePRJSON: @escaping @Sendable (String) -> String) {
                self.makePRJSON = makePRJSON
            }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let compareTo = query.first { $0.name == "$compareTo" }?.value ?? "0"

                if path.hasSuffix("/pullrequests/21") {
                    if request.httpMethod == "PATCH" {
                        abandoned = true
                        return (Data(makePRJSON("abandoned").utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    if holdNextPRReload {
                        holdNextPRReload = false
                        await prReloadStarted.open()
                        await prReloadGate.wait()
                    }
                    let json = makePRJSON(abandoned ? "abandoned" : "active")
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}},{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/2/changes") {
                    let file = compareTo == "1" ? "/Sources/Inc.swift" : "/Sources/All.swift"
                    let json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"\#(file)"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = AbandonRaceTransport(makePRJSON: makePRJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let suite = "PRAbandonRace-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        #expect(model.pr.status == "active")

        // Trigger abandon action whose post-action load pauses while fetching PR detail.
        transport.holdNextPRReload = true
        let abandonTask = Task {
            await model.perform(client) {
                var update = AzureClient.PullRequestUpdate()
                update.status = "abandoned"
                try await client.updatePullRequest(model.pr, update)
            }
        }
        await transport.prReloadStarted.wait()

        // Meanwhile, switch comparison.
        let comp1to2 = IterationComparison(targetIterationId: 2, baseIterationId: 1)
        await model.selectComparison(comp1to2, client: client)
        #expect(model.activeComparison == comp1to2)
        #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/Inc.swift"])

        // Let the post-action load finish: PR status MUST update to abandoned while keeping the user's comparison switch.
        await transport.prReloadGate.open()
        await abandonTask.value
        #expect(model.pr.status == "abandoned", "comparison switch must not discard PR detail updates from load")
        #expect(model.activeComparison == comp1to2)
        #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/Inc.swift"])
        #expect(!model.loadingChanges)
    }

    @Test func failedComparisonSwitchDoesNotStrandInFlightFileLoad() async throws {
        actor Gate {
            private var conts: [CheckedContinuation<Void, Never>] = []
            private var opened = false
            func wait() async {
                if opened { return }
                await withCheckedContinuation { c in
                    if opened { c.resume() } else { conts.append(c) }
                }
            }
            func open() {
                opened = true
                let list = conts; conts = []
                list.forEach { $0.resume() }
            }
        }

        let prJSON = """
        {
          "pullRequestId": 22,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 22",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        final class FailedSwitchFileTransport: Transport, @unchecked Sendable {
            let prJSON: String
            let itemStarted = Gate()
            let itemGate = Gate()
            init(prJSON: String) { self.prJSON = prJSON }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let compareTo = query.first { $0.name == "$compareTo" }?.value ?? "0"

                if path.hasSuffix("/pullrequests/22") {
                    return (Data(prJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}},{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/2/changes") {
                    if compareTo == "1" {
                        return (Data(#"{"message":"Switch failed"}"#.utf8), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
                    }
                    let json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"/Sources/File.swift"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/items") {
                    await itemStarted.open()
                    await itemGate.wait()
                    let version = query.first { $0.name == "versionDescriptor.version" }?.value ?? ""
                    let body = version == "base0" ? "old text" : "new text"
                    return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = FailedSwitchFileTransport(prJSON: prJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let suite = "PRFailedSwitchFile-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        let change = try #require(model.changes.first)

        let fileTask = Task { try await model.loadFileContents(for: change, client: client) }
        await transport.itemStarted.wait()

        // Trigger a failing comparison switch while the current file is loading.
        await model.selectComparison(IterationComparison(targetIterationId: 2, baseIterationId: 1), client: client)
        #expect(model.actionError != nil)
        #expect(model.activeComparison == IterationComparison(targetIterationId: 2, baseIterationId: 0))

        // Release file fetch: it must complete with the text rather than throwing CancellationError.
        await transport.itemGate.open()
        let content = try await fileTask.value
        #expect(content == .text(original: "old text", modified: "new text"))
        #expect(model.cachedFileContents(for: change) == .text(original: "old text", modified: "new text"))
    }

    @Test func reselectingActiveComparisonCancelsPendingComparisonSwitch() async throws {
        actor Gate {
            private var conts: [CheckedContinuation<Void, Never>] = []
            private var opened = false
            func wait() async {
                if opened { return }
                await withCheckedContinuation { c in
                    if opened { c.resume() } else { conts.append(c) }
                }
            }
            func open() {
                opened = true
                let list = conts; conts = []
                list.forEach { $0.resume() }
            }
        }

        let prJSON = """
        {
          "pullRequestId": 23,
          "status": "active",
          "createdBy": {"id": "u1", "displayName": "Ann"},
          "creationDate": "2026-01-01T00:00:00Z",
          "title": "PR 23",
          "sourceRefName": "refs/heads/feat",
          "targetRefName": "refs/heads/main",
          "repository": {"id": "r1", "name": "repo", "project": {"id": "p1", "name": "Proj"}}
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pr = try decoder.decode(PullRequest.self, from: Data(prJSON.utf8))

        final class PendingSwitchTransport: Transport, @unchecked Sendable {
            let prJSON: String
            let switchStarted = Gate()
            let switchGate = Gate()
            nonisolated(unsafe) var compare1Requests = 0
            init(prJSON: String) { self.prJSON = prJSON }

            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                let path = url.path()
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let compareTo = query.first { $0.name == "$compareTo" }?.value ?? "0"

                if path.hasSuffix("/pullrequests/23") {
                    return (Data(prJSON.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/labels") || path.hasSuffix("/evaluations") || path.hasSuffix("/threads") {
                    return (Data(#"{"value":[]}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.hasSuffix("/iterations") {
                    let json = #"{"value":[{"id":1,"sourceRefCommit":{"commitId":"src1"},"commonRefCommit":{"commitId":"base0"}},{"id":2,"sourceRefCommit":{"commitId":"src2"},"commonRefCommit":{"commitId":"base0"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                if path.contains("/iterations/2/changes") {
                    if compareTo == "1" {
                        compare1Requests += 1
                        if compare1Requests == 1 {
                            await switchStarted.open()
                            await switchGate.wait()
                        }
                        let json = #"{"changeEntries":[{"changeType":"edit","item":{"path":"/Sources/Inc.swift"}}]}"#
                        return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                    }
                    let json = #"{"changeEntries":[{"changeType":"add","item":{"path":"/Sources/All.swift"}}]}"#
                    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                }
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        let transport = PendingSwitchTransport(prJSON: prJSON)
        let client = AzureClient(organization: "org", token: "t", transport: transport)
        let suite = "PRReselectActive-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let model = PullRequestDetailModel(pr: pr, defaults: defaults)
        await model.load(client)
        let comp0to2 = IterationComparison(targetIterationId: 2, baseIterationId: 0)
        let comp1to2 = IterationComparison(targetIterationId: 2, baseIterationId: 1)
        #expect(model.activeComparison == comp0to2)

        // Start switching to 1->2.
        let slowSwitch = Task { await model.selectComparison(comp1to2, client: client) }
        await transport.switchStarted.wait()
        #expect(model.loadingChanges)

        // Re-selecting the same pending 1->2 is a no-op (no duplicate request).
        await model.selectComparison(comp1to2, client: client)
        #expect(transport.compare1Requests == 1)

        // Quickly re-select the active 0->2 comparison: must cancel pending 1->2 and clear loadingChanges.
        await model.selectComparison(comp0to2, client: client)
        #expect(!model.loadingChanges)
        #expect(model.activeComparison == comp0to2)

        // When the earlier 1->2 request finishes, it must NOT override 0->2.
        await transport.switchGate.open()
        await slowSwitch.value
        #expect(model.activeComparison == comp0to2)
        #expect(model.selectedComparison == nil)
        #expect(model.orderedFiles.map(\.displayPath) == ["/Sources/All.swift"])
        #expect(!model.loadingChanges)
    }

    @Test func diffViewerSummaryHidesCountsAndShowsBannerWhenLineDiffSkipped() {
        let normal = DiffDocument(old: "a\nb\n", new: "a\nc\n")
        #expect(!normal.didSkipLineDiff)
        let normalSummary = DiffViewerSummary(document: normal)
        #expect(normalSummary.showsChangeCounts)
        #expect(normalSummary.skippedLineDiffBanner == nil)

        let unchanged = DiffDocument(old: "a\nb\n", new: "a\nb\n")
        let unchangedSummary = DiffViewerSummary(document: unchanged)
        #expect(!unchangedSummary.showsChangeCounts)
        #expect(unchangedSummary.skippedLineDiffBanner == nil)

        let oldBig = (1...20).map { "old \($0)" }.joined(separator: "\n") + "\n"
        let newBig = (1...20).map { "new \($0)" }.joined(separator: "\n") + "\n"
        let skipped = DiffDocument(old: oldBig, new: newBig, maxDiffLines: 10)
        #expect(skipped.didSkipLineDiff)
        #expect(skipped.hasChanges)
        let skippedSummary = DiffViewerSummary(document: skipped)
        #expect(!skippedSummary.showsChangeCounts)
        #expect(skippedSummary.skippedLineDiffBanner == "檔案過大，未精確比對，以下顯示整段替換")
    }

    @Test func diffLineWidthEstimatorMeasuresLongLinesAndVisualColumns() {
        #expect(DiffLineWidthEstimator.visualColumnCount("abc") == 3)
        #expect(DiffLineWidthEstimator.visualColumnCount("\tabc") == 7)
        #expect(DiffLineWidthEstimator.visualColumnCount("中文a") == 5)

        let shortWidth = DiffLineWidthEstimator.maxCodeWidth(lines: ["let x = 1"], fontSize: 12)
        let longLine = "    public init(contextLines: Int = 3, maxWordHighlightLength: Int = 500, collapseThreshold: Int = 12, enableWordDiff: Bool = true)"
        let longWidth = DiffLineWidthEstimator.maxCodeWidth(lines: ["let x = 1", longLine, "return x"], fontSize: 12)
        #expect(shortWidth > 0)
        #expect(longWidth > 800, "Long 130+ char line must measure well beyond iPhone viewport width")
        #expect(DiffLineWidthEstimator.maxCodeWidth(lines: [], fontSize: 12) == 0)
    }

    @Test func diffAnchorResolverPreservesLineAndDetectsCollapsedGaps() {
        var oldLines = (1...50).map { "line \($0)" }
        var newLines = oldLines
        oldLines[1] = "old line 2"
        newLines[1] = "new line 2"
        oldLines[48] = "old line 49"
        newLines[48] = "new line 49"
        let doc = DiffDocument(old: oldLines.joined(separator: "\n"), new: newLines.joined(separator: "\n"))

        // Line 25 is in the middle unchanged gap when collapsed.
        let anchor25 = DiffScrollAnchor(newLine: 25, oldLine: 25)
        let inlineRes = DiffAnchorResolver.resolveInline(anchor: anchor25, in: doc, expandAll: false, expandedGapIds: [])
        #expect(inlineRes != nil)
        #expect(inlineRes?.gapToExpand != nil)
        #expect(inlineRes?.isApproximate == false)
        #expect(inlineRes?.resolvedLine == 25)

        // Once that gap is expanded, gapToExpand becomes nil.
        if let gapId = inlineRes?.gapToExpand {
            let expandedRes = DiffAnchorResolver.resolveInline(anchor: anchor25, in: doc, expandAll: false, expandedGapIds: [gapId])
            #expect(expandedRes?.gapToExpand == nil)
        }

        // Split mode resolution also detects collapsed gap.
        let splitRes = DiffAnchorResolver.resolveSplit(anchor: anchor25, in: doc, expandAll: false, expandedGapIds: [])
        #expect(splitRes?.gapToExpand != nil)
        #expect(splitRes?.resolvedLine == 25)

        // Full file mode resolves exact line.
        let fullRes = DiffAnchorResolver.resolveFull(anchor: anchor25, in: doc)
        #expect(fullRes == DiffAnchorResolver.FullResolution(lineNumber: 25, isApproximate: false))

        // Out-of-range anchor clamps with isApproximate = true.
        let approxFull = DiffAnchorResolver.resolveFull(anchor: DiffScrollAnchor(newLine: 999, oldLine: nil), in: doc)
        #expect(approxFull == DiffAnchorResolver.FullResolution(lineNumber: 50, isApproximate: true))
    }

    @Test func navigatorAccessibilityPositionAndVoteActionLabels() throws {
        let files = try [
            decodeChange(#"{"changeType":"edit","item":{"path":"/A.swift"}}"#),
            decodeChange(#"{"changeType":"edit","item":{"path":"/B.swift"}}"#),
            decodeChange(#"{"changeType":"edit","item":{"path":"/C.swift"}}"#),
        ]
        let nav = PRFileNavigator(orderedFiles: files, selectedPath: "/B.swift")
        #expect(nav.positionLabel == "2/3")
        #expect(nav.positionAccessibilityLabel == "第 2 個，共 3 個")

        #expect(Vote.approved.actionLabel == "核准")
        #expect(Vote.waitingForAuthor.actionLabel == "要求修改")
        #expect(Vote.rejected.actionLabel == "拒絕")
        #expect(Vote.none.actionLabel == "重設投票")
    }
}
