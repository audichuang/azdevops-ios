import Testing
@testable import AzDevOpsKit

@Suite struct DiffTests {
    @Test func deletedFileWithTrailingNewlineHasNoExtraEmptyLine() {
        let old = "// Deprecated\nenum Legacy {\n    static var cookie: String?\n}\n"
        let diff = computeDiff(old: old, new: "")
        #expect(diff.count == 4)
        #expect(diff.allSatisfy { $0.kind == .removed })
        #expect(diff.map(\.oldNumber) == [1, 2, 3, 4])
        #expect(diff.last?.text == "}")
    }

    @Test func addedFileWithTrailingNewlineHasNoExtraEmptyLine() {
        let new = "let a = 1\nlet b = 2\n"
        let diff = computeDiff(old: "", new: new)
        #expect(diff.count == 2)
        #expect(diff.allSatisfy { $0.kind == .added })
        #expect(diff.map(\.newNumber) == [1, 2])
        #expect(diff.last?.text == "let b = 2")
    }

    @Test func crlfAndIntentionalBlankLineHandled() {
        let crlf = computeDiff(old: "one\r\ntwo\r\n", new: "")
        #expect(crlf.map(\.text) == ["one", "two"])

        let blankAtEnd = computeDiff(old: "one\n\n", new: "")
        #expect(blankAtEnd.map(\.text) == ["one", ""])
    }

    @Test func identicalFilesAndGapCollapse() {
        #expect(computeDiff(old: "a\nb\n", new: "a\nb\n").isEmpty)
        let old = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let new = (1...10).map { $0 == 5 ? "changed 5" : "line \($0)" }.joined(separator: "\n") + "\n"
        let diff = computeDiff(old: old, new: new, context: 1)
        #expect(diff.first?.kind == .gap)
        #expect(diff.last?.kind == .gap)
        #expect(diff.contains { $0.kind == .removed && $0.text == "line 5" && $0.oldNumber == 5 })
        #expect(diff.contains { $0.kind == .added && $0.text == "changed 5" && $0.newNumber == 5 })
    }
}
