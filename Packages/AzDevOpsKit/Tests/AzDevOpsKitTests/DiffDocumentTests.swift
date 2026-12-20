import Foundation
import Testing
@testable import AzDevOpsKit

@Suite("DiffDocument and PR file model tests")
struct DiffDocumentTests {
    @Test func addedAndDeletedFilesFastPath() {
        let added = DiffDocument(old: "", new: "line 1\nline 2\nline 3\n")
        #expect(added.addedCount == 3)
        #expect(added.removedCount == 0)
        #expect(added.hasChanges)
        #expect(!added.isDeletedFilePreview)
        #expect(added.splitRows.count == 3)
        #expect(added.splitRows.allSatisfy { $0.left == nil && $0.right?.kind == .added })
        #expect(added.fullFileLines.map(\.status) == [.added, .added, .added])

        let deleted = DiffDocument(old: "a\nb\n", new: "")
        #expect(deleted.addedCount == 0)
        #expect(deleted.removedCount == 2)
        #expect(deleted.isDeletedFilePreview)
        #expect(deleted.splitRows.allSatisfy { $0.left?.kind == .removed && $0.right == nil })
        #expect(deleted.fullFileLines.map(\.status) == [.deleted, .deleted])
        #expect(deleted.fullFileLines.map(\.text) == ["a", "b"])
    }

    @Test func identicalFilesHaveNoHunksButKeepFullFile() {
        let doc = DiffDocument(old: "alpha\nbeta\ngamma\n", new: "alpha\nbeta\ngamma\n")
        #expect(!doc.hasChanges)
        #expect(doc.inlineItems().isEmpty)
        #expect(doc.splitItems().isEmpty)
        #expect(doc.inlineItems(expandAll: true).count == 3)
        #expect(doc.splitItems(expandAll: true).count == 3)
        #expect(doc.fullFileLines.count == 3)
        #expect(doc.fullFileLines.allSatisfy { $0.status == .unchanged })
    }

    @Test func gapCollapseSingleExpandAndExpandAll() {
        let old = (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let new = (1...30).map { i -> String in
            if i == 15 { return "changed 15" }
            return "line \(i)"
        }.joined(separator: "\n") + "\n"

        let doc = DiffDocument(old: old, new: new)
        let collapsed = doc.inlineItems(context: 2)
        let gaps = collapsed.compactMap { item -> DiffGap? in
            if case let .gap(g) = item { return g }
            return nil
        }
        #expect(gaps.count == 2)
        #expect(gaps[0].lineCount == 12) // lines 1..12 hidden before context lines 13, 14
        #expect(gaps[1].lineCount == 13) // lines 18..30 hidden after context lines 16, 17

        // Expand only the first gap.
        let halfExpanded = doc.inlineItems(context: 2, expandedGapIds: [gaps[0].id])
        let remainingGaps = halfExpanded.compactMap { item -> DiffGap? in
            if case let .gap(g) = item { return g }
            return nil
        }
        #expect(remainingGaps.count == 1)
        #expect(remainingGaps[0].id == gaps[1].id)

        // Expand all returns every raw line with zero gaps.
        let allInline = doc.inlineItems(context: 2, expandAll: true)
        #expect(allInline.count == doc.rawLines.count)
        #expect(allInline.allSatisfy { if case .gap = $0 { return false }; return true })

        // Split mode gap expansion works symmetrically.
        let splitCollapsed = doc.splitItems(context: 2)
        let splitGaps = splitCollapsed.compactMap { item -> DiffGap? in
            if case let .gap(g) = item { return g }
            return nil
        }
        #expect(splitGaps.count == 2)
        let splitAll = doc.splitItems(context: 2, expandAll: true)
        #expect(splitAll.count == 30)
    }

    @Test func sideBySidePairingAndWordLevelHighlights() {
        let old = """
        let timeout = 10
        let retries = 2
        let legacy = true
        """
        let new = """
        let timeout = 30
        let retries = 5
        """
        let doc = DiffDocument(old: old, new: new)
        #expect(doc.splitRows.count == 3)
        // Row 0: modified pair with word highlights on "10" vs "30"
        let r0 = doc.splitRows[0]
        #expect(r0.left?.text == "let timeout = 10")
        #expect(r0.right?.text == "let timeout = 30")
        let leftHi = r0.leftSegments?.filter(\.isHighlighted).map(\.text)
        let rightHi = r0.rightSegments?.filter(\.isHighlighted).map(\.text)
        #expect(leftHi == ["10"])
        #expect(rightHi == ["30"])

        // Row 2: extra removed line with nil right side
        let r2 = doc.splitRows[2]
        #expect(r2.left?.text == "let legacy = true")
        #expect(r2.right == nil)
    }

    @Test func wordHighlightsRespectLengthCap() {
        let longOld = String(repeating: "a ", count: 300) + "old"
        let longNew = String(repeating: "a ", count: 300) + "new"
        let doc = DiffDocument(old: longOld, new: longNew, maxWordDiffLength: 200)
        #expect(doc.splitRows.count == 1)
        #expect(doc.splitRows[0].leftSegments == nil)
        #expect(doc.splitRows[0].rightSegments == nil)
    }

    @Test func fullFileTracksAddedModifiedAndDeletedBeforeCount() {
        let old = "a\nb\nc\nd\ne\n"
        let new = "a\nB\ne\nf\n"
        let doc = DiffDocument(old: old, new: new)
        // b->B (modified), c & d deleted before e, f added after e
        #expect(doc.fullFileLines.count == 4)
        #expect(doc.fullFileLines[0].status == .unchanged)
        #expect(doc.fullFileLines[1].status == .modified)
        #expect(doc.fullFileLines[1].text == "B")
        #expect(doc.fullFileLines[2].text == "e")
        #expect(doc.fullFileLines[2].status == .unchanged)
        #expect(doc.fullFileLines[2].deletedBeforeCount == 2)
        #expect(doc.fullFileLines[3].text == "f")
        #expect(doc.fullFileLines[3].status == .added)
    }

    @Test func large3200LineFileWithMultipleHunksDiffsAccurately() {
        var oldLines = (1...3200).map { "func step\($0)() -> Int { return \($0) }" }
        var newLines = oldLines
        let edits = [10, 500, 1200, 1900, 2600, 3150]
        for idx in edits {
            newLines[idx] = "func step\(idx + 1)() -> Int { return \(idx + 1) * 2 }"
        }
        newLines.insert("// inserted helper", at: 1202)
        oldLines.insert("// removed legacy", at: 2605)

        let doc = DiffDocument(old: oldLines.joined(separator: "\n"), new: newLines.joined(separator: "\n"))
        #expect(doc.addedCount == 7)
        #expect(doc.removedCount == 7)
        #expect(doc.fullFileLines.count == newLines.count)

        let collapsedSplit = doc.splitItems(context: 3)
        // Much smaller than 3200 rows when collapsed
        #expect(collapsedSplit.count < 120)
        let expandedSplit = doc.splitItems(context: 3, expandAll: true)
        #expect(expandedSplit.count >= 3200)
    }

    @Test func fileTextRejectsBinaryAndOversizedBytes() async throws {
        struct BytesTransport: Transport {
            let bytes: Data
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                (bytes, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let pngClient = AzureClient(organization: "o", token: "t", transport: BytesTransport(bytes: png))
        let pngText = try await pngClient.fileText(repositoryId: "r", project: "p", path: "/logo.png", commit: "c1")
        #expect(pngText == nil, "binary PNG must not decode as UTF-8 text")

        let huge = Data(repeating: 65, count: 300_001)
        let hugeClient = AzureClient(organization: "o", token: "t", transport: BytesTransport(bytes: huge))
        let hugeText = try await hugeClient.fileText(repositoryId: "r", project: "p", path: "/big.txt", commit: "c1")
        #expect(hugeText == nil, "files over 300 KB must be rejected")

        let pngDecoded = try await pngClient.fileContent(repositoryId: "r", project: "p", path: "/logo.png", commit: "c1")
        #expect(pngDecoded == .unavailable(.binary(byteSize: Int64(png.count))))
        let hugeDecoded = try await hugeClient.fileContent(repositoryId: "r", project: "p", path: "/big.txt", commit: "c1")
        #expect(hugeDecoded == .unavailable(.tooLarge(byteSize: 300_001)))
    }

    @Test func textFileCheckAppliesSizeAndBinaryRules() {
        let exactLimit = Data(repeating: 65, count: Int(TextFileCheck.maxByteSize))
        #expect(TextFileCheck.plainText(exactLimit)?.count == Int(TextFileCheck.maxByteSize))

        let overLimit = Data(repeating: 65, count: Int(TextFileCheck.maxByteSize) + 1)
        #expect(TextFileCheck.decodePlainText(overLimit) == .unavailable(.tooLarge(byteSize: TextFileCheck.maxByteSize + 1)))

        let withNul = Data([65, 66, 0, 67])
        #expect(TextFileCheck.decodePlainText(withNul) == .unavailable(.binary(byteSize: 4)))

        let invalidUTF8 = Data([0xFF, 0xFE, 0xFD])
        #expect(TextFileCheck.decodePlainText(invalidUTF8) == .unavailable(.binary(byteSize: 3)))
    }

    @Test func diffDocumentSkipsMyersWhenLineOrProductCapExceeded() {
        // 1. Custom small line cap with common prefix and suffix preserved.
        let old = "head\na1\na2\na3\ntail\n"
        let new = "head\nb1\nb2\nb3\ntail\n"
        let cappedByLines = DiffDocument(old: old, new: new, maxDiffLines: 5, maxDiffProduct: 1_000_000)
        #expect(cappedByLines.didSkipLineDiff)
        #expect(cappedByLines.removedCount == 3 && cappedByLines.addedCount == 3)
        #expect(cappedByLines.rawLines.map(\.kind) == [.context, .removed, .removed, .removed, .added, .added, .added, .context])
        #expect(cappedByLines.inlineSegmentsByLineId.isEmpty, "word highlights skipped when Myers is skipped")

        // 2. Product cap triggers fallback even when combined lines are under line cap.
        let cappedByProduct = DiffDocument(old: old, new: new, maxDiffLines: 100, maxDiffProduct: 8)
        #expect(cappedByProduct.didSkipLineDiff)
        #expect(cappedByProduct.removedCount == 3 && cappedByProduct.addedCount == 3)

        // 3. Default cap handles >20k combined middle lines quickly without running Myers.
        let bigOld = (["prefix"] + (1...10_005).map { "old-\($0)" } + ["suffix"]).joined(separator: "\n")
        let bigNew = (["prefix"] + (1...10_005).map { "new-\($0)" } + ["suffix"]).joined(separator: "\n")
        let bigDoc = DiffDocument(old: bigOld, new: bigNew)
        #expect(bigDoc.didSkipLineDiff)
        #expect(bigDoc.removedCount == 10_005 && bigDoc.addedCount == 10_005)
        #expect(bigDoc.rawLines.first?.kind == .context && bigDoc.rawLines.last?.kind == .context)
    }
}
