import Foundation
import Testing
@testable import AzDevOpsKit

@Suite("PR files captured JSON fixture decoding tests")
struct PRFilesFixtureTests {
    private func decodeFixture<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            let f1 = ISO8601DateFormatter()
            f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f1.date(from: s) { return d }
            let f2 = ISO8601DateFormatter()
            f2.formatOptions = [.withInternetDateTime]
            if let d = f2.date(from: s) { return d }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "Invalid date: \(s)"))
        }
        return try decoder.decode(T.self, from: data)
    }

    @Test func multiIterationFixtureDecodes() throws {
        let list = try decodeFixture("pr_iterations_multi", as: ValueList<Iteration>.self)
        #expect(list.value.count == 2)
        #expect(list.value[0].id == 1)
        #expect(list.value[1].id == 2)
        #expect(list.value[0].sourceRefCommit?.commitId.isEmpty == false)
        #expect(list.value[1].commonRefCommit?.commitId.isEmpty == false)
        #expect(list.value[1].commits?.isEmpty == false)
    }

    @Test func allAndIncrementalChangesFixturesDecode() throws {
        let all = try decodeFixture("pr_changes_all", as: IterationChanges.self).changeEntries
        let files = all.filter { !$0.isFolderEntry }
        #expect(files.count == 5)
        #expect(files.contains { $0.displayPath == "/Sources/Engine/DiffBenchmarkEngine.swift" && $0.isEdit })
        #expect(files.contains { $0.displayPath == "/Sources/Models/DiffCache.swift" && $0.isAdd && $0.changeBadge == "A" })
        #expect(files.contains { $0.displayPath == "/Sources/Models/LegacyReviewState.swift" && $0.isDelete && $0.changeBadge == "D" })

        let inc = try decodeFixture("pr_changes_incremental", as: IterationChanges.self).changeEntries
        let incFiles = inc.filter { !$0.isFolderEntry }
        #expect(incFiles.count == 2)
        #expect(Set(incFiles.map(\.displayPath)) == ["/Sources/Engine/DiffBenchmarkEngine.swift", "/Docs/DiffGuide.md"])
    }

    @Test func deleteAndRenameFixtureDecodes() throws {
        let entries = try decodeFixture("pr_changes_delete_rename", as: IterationChanges.self).changeEntries
        #expect(entries.count == 2)
        let deleted = try #require(entries.first { $0.isDelete })
        #expect(deleted.displayPath == "/src/Legacy.swift")
        #expect(deleted.fileName == "Legacy.swift")
        #expect(deleted.changeBadge == "D")

        let renamed = try #require(entries.first { $0.isRename })
        #expect(renamed.displayPath == "/src/Support/StringHelpers.swift")
        #expect(renamed.originalPath == "/src/Utils.swift")
        #expect(renamed.isEdit)
        #expect(renamed.changeBadge == "R")
    }
}

private let prLiveEnv = ProcessInfo.processInfo.environment
private let prLiveEnabled = prLiveEnv["AZ_LIVE_ORG"] != nil && prLiveEnv["AZ_LIVE_PAT"] != nil

@Suite(.serialized, .enabled(if: prLiveEnabled))
struct PRFilesLiveTests {
    let client = AzureClient(organization: prLiveEnv["AZ_LIVE_ORG"] ?? "", token: prLiveEnv["AZ_LIVE_PAT"] ?? "")

    @Test func longFilePRAndIncrementalIterationComparison() async throws {
        let prs = try await client.pullRequests(project: "Mobile App", status: .active)
        let longPR = try #require(prs.first { $0.title.contains("Long file diff") })

        let iters = try await client.iterations(longPR)
        #expect(iters.count >= 2)
        let latest = try #require(iters.max { $0.id < $1.id })
        let first = try #require(iters.min { $0.id < $1.id })

        // Compare latest against base (0)
        let allChanges = try await client.changes(longPR, iteration: latest.id, base: 0).filter { !$0.isFolderEntry }
        #expect(allChanges.count >= 5)

        // Compare latest against iteration 1 (incremental)
        let incChanges = try await client.changes(longPR, iteration: latest.id, base: first.id).filter { !$0.isFolderEntry }
        #expect(incChanges.count >= 2)
        #expect(incChanges.count < allChanges.count)

        // Fetch the 2,200+ line file at base and latest commits and build DiffDocument
        let oldSha = try #require(latest.commonRefCommit?.commitId ?? first.commonRefCommit?.commitId)
        let newSha = try #require(latest.sourceRefCommit?.commitId)
        let path = "/Sources/Engine/DiffBenchmarkEngine.swift"
        async let oldText = client.fileText(repositoryId: longPR.repository.id, project: longPR.projectName, path: path, commit: oldSha)
        async let newText = client.fileText(repositoryId: longPR.repository.id, project: longPR.projectName, path: path, commit: newSha)
        let doc = DiffDocument(old: try await oldText ?? "", new: try await newText ?? "")

        #expect(doc.oldLineCount >= 2000)
        #expect(doc.newLineCount >= 2000)
        #expect(doc.hasChanges)
        let gaps = doc.splitItems(context: 3).compactMap { item -> DiffGap? in
            if case let .gap(g) = item { return g }
            return nil
        }
        #expect(gaps.count >= 5)
    }
}
