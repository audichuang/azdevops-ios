import Foundation

/// Shared text-file eligibility rules for Code preview, Commit diff, and PR diff:
/// rejects files over 300 KB, files containing NUL bytes, or invalid UTF-8.
public enum TextFileCheck: Sendable {
    public static let maxByteSize: Int64 = 300_000

    public enum UnavailabilityReason: Sendable, Equatable {
        case tooLarge(byteSize: Int64)
        case binary(byteSize: Int64)

        public var byteSize: Int64 {
            switch self {
            case let .tooLarge(size), let .binary(size): return size
            }
        }
    }

    public enum DecodedText: Sendable, Equatable {
        case text(String)
        case unavailable(UnavailabilityReason)
    }

    public static func decodePlainText(_ data: Data) -> DecodedText {
        let size = Int64(data.count)
        guard size <= maxByteSize else { return .unavailable(.tooLarge(byteSize: size)) }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return .unavailable(.binary(byteSize: size))
        }
        return .text(text)
    }

    public static func plainText(_ data: Data) -> String? {
        if case let .text(text) = decodePlainText(data) { return text }
        return nil
    }
}

/// A single styled run within a diff line for inline word-level highlighting.
public struct DiffWordSegment: Sendable, Hashable {
    public let text: String
    public let isHighlighted: Bool

    public init(text: String, isHighlighted: Bool) {
        self.text = text
        self.isHighlighted = isHighlighted
    }
}

/// A collapsible run of unchanged lines in a diff view.
public struct DiffGap: Sendable, Hashable {
    public let id: Int
    public let startIndex: Int
    public let endIndex: Int

    public init(id: Int, startIndex: Int, endIndex: Int) {
        self.id = id
        self.startIndex = startIndex
        self.endIndex = endIndex
    }

    public var lineCount: Int { endIndex - startIndex }
    public var label: String { "⋯ \(lineCount) 行未變更" }
}

/// An item in the inline (unified) diff view: either a code line or a tappable collapsed gap.
public enum InlineDiffItem: Identifiable, Sendable, Hashable {
    case line(DiffLine, segments: [DiffWordSegment]?)
    case gap(DiffGap)

    public var id: Int {
        switch self {
        case let .line(line, _): return line.id
        case let .gap(gap): return -1 - gap.id
        }
    }
}

/// One aligned row in a side-by-side diff view.
public struct SplitDiffRow: Identifiable, Sendable, Hashable {
    public let id: Int
    public let left: DiffLine?
    public let right: DiffLine?
    public let leftSegments: [DiffWordSegment]?
    public let rightSegments: [DiffWordSegment]?

    public init(
        id: Int,
        left: DiffLine?,
        right: DiffLine?,
        leftSegments: [DiffWordSegment]? = nil,
        rightSegments: [DiffWordSegment]? = nil
    ) {
        self.id = id
        self.left = left
        self.right = right
        self.leftSegments = leftSegments
        self.rightSegments = rightSegments
    }

    public var isChanged: Bool {
        (left != nil && left?.kind != .context) || (right != nil && right?.kind != .context)
    }
}

/// An item in the side-by-side diff view: either an aligned pair of lines or a collapsed gap.
public enum SplitDiffItem: Identifiable, Sendable, Hashable {
    case row(SplitDiffRow)
    case gap(DiffGap)

    public var id: Int {
        switch self {
        case let .row(row): return row.id
        case let .gap(gap): return -1 - gap.id
        }
    }
}

/// A line in the full-file diff view with gutter change metadata.
public struct FullFileLine: Identifiable, Sendable, Hashable {
    public enum ChangeStatus: Sendable, Hashable {
        case unchanged
        case added
        case modified
        case deleted
    }

    public let id: Int
    public let lineNumber: Int
    public let text: String
    public let status: ChangeStatus
    /// Number of deleted lines immediately preceding this line in the original file.
    public let deletedBeforeCount: Int

    public init(id: Int, lineNumber: Int, text: String, status: ChangeStatus, deletedBeforeCount: Int = 0) {
        self.id = id
        self.lineNumber = lineNumber
        self.text = text
        self.status = status
        self.deletedBeforeCount = deletedBeforeCount
    }
}

/// Precomputed multi-mode diff representation for inline, side-by-side, and full-file viewing.
public struct DiffDocument: Sendable, Equatable {
    public static let defaultMaxDiffLines = 20_000
    public static let defaultMaxDiffProduct = 25_000_000

    public let rawLines: [DiffLine]
    public let inlineSegmentsByLineId: [Int: [DiffWordSegment]]
    public let splitRows: [SplitDiffRow]
    public let fullFileLines: [FullFileLine]
    public let isDeletedFilePreview: Bool
    public let didSkipLineDiff: Bool
    public let addedCount: Int
    public let removedCount: Int
    public let oldLineCount: Int
    public let newLineCount: Int

    public var hasChanges: Bool { addedCount > 0 || removedCount > 0 }

    public init(
        old: String,
        new: String,
        maxWordDiffLength: Int = 500,
        maxDiffLines: Int = DiffDocument.defaultMaxDiffLines,
        maxDiffProduct: Int = DiffDocument.defaultMaxDiffProduct
    ) {
        let oldLines = Self.splitLines(old)
        let newLines = Self.splitLines(new)
        self.oldLineCount = oldLines.count
        self.newLineCount = newLines.count

        let (raw, skippedMyers) = Self.computeRawLines(
            old: oldLines,
            new: newLines,
            maxDiffLines: maxDiffLines,
            maxDiffProduct: maxDiffProduct
        )
        self.rawLines = raw
        self.didSkipLineDiff = skippedMyers

        var added = 0
        var removed = 0
        for line in raw {
            switch line.kind {
            case .added: added += 1
            case .removed: removed += 1
            default: break
            }
        }
        self.addedCount = added
        self.removedCount = removed

        // Pair contiguous removed/added blocks into aligned side-by-side rows and compute word highlights.
        var split: [SplitDiffRow] = []
        split.reserveCapacity(raw.count)
        var inlineSegs: [Int: [DiffWordSegment]] = [:]
        var idx = 0
        var rowId = 0

        while idx < raw.count {
            if raw[idx].kind == .context {
                let line = raw[idx]
                split.append(SplitDiffRow(id: rowId, left: line, right: line))
                rowId += 1
                idx += 1
                continue
            }

            var removedRun: [DiffLine] = []
            while idx < raw.count && raw[idx].kind == .removed {
                removedRun.append(raw[idx])
                idx += 1
            }
            var addedRun: [DiffLine] = []
            while idx < raw.count && raw[idx].kind == .added {
                addedRun.append(raw[idx])
                idx += 1
            }

            let count = max(removedRun.count, addedRun.count)
            for k in 0..<count {
                let left = k < removedRun.count ? removedRun[k] : nil
                let right = k < addedRun.count ? addedRun[k] : nil
                var leftSegs: [DiffWordSegment]?
                var rightSegs: [DiffWordSegment]?
                if !skippedMyers, let l = left, let r = right {
                    let pair = Self.computeWordHighlights(old: l.text, new: r.text, maxLength: maxWordDiffLength)
                    leftSegs = pair?.0
                    rightSegs = pair?.1
                    if let ls = leftSegs { inlineSegs[l.id] = ls }
                    if let rs = rightSegs { inlineSegs[r.id] = rs }
                }
                split.append(SplitDiffRow(id: rowId, left: left, right: right, leftSegments: leftSegs, rightSegments: rightSegs))
                rowId += 1
            }
        }

        self.splitRows = split
        self.inlineSegmentsByLineId = inlineSegs

        // Build full-file lines.
        if newLines.isEmpty && !oldLines.isEmpty {
            self.isDeletedFilePreview = true
            self.fullFileLines = oldLines.enumerated().map { i, text in
                FullFileLine(id: i + 1, lineNumber: i + 1, text: text, status: .deleted, deletedBeforeCount: 0)
            }
        } else {
            self.isDeletedFilePreview = false
            var full: [FullFileLine] = []
            full.reserveCapacity(newLines.count)
            var pendingDeletes = 0
            for row in split {
                if let right = row.right, let newNum = right.newNumber {
                    let status: FullFileLine.ChangeStatus
                    if right.kind == .context {
                        status = .unchanged
                    } else if row.left != nil {
                        status = .modified
                    } else {
                        status = .added
                    }
                    full.append(FullFileLine(
                        id: newNum,
                        lineNumber: newNum,
                        text: right.text,
                        status: status,
                        deletedBeforeCount: pendingDeletes
                    ))
                    pendingDeletes = 0
                } else if row.left != nil {
                    pendingDeletes += 1
                }
            }
            self.fullFileLines = full
        }
    }

    /// Returns inline diff items with unchanged runs collapsed to tappable gaps unless expanded.
    public func inlineItems(
        context: Int = 3,
        expandAll: Bool = false,
        expandedGapIds: Set<Int> = []
    ) -> [InlineDiffItem] {
        guard !rawLines.isEmpty else { return [] }
        if expandAll {
            return rawLines.map { .line($0, segments: inlineSegmentsByLineId[$0.id]) }
        }
        guard hasChanges else { return [] }

        let keep = Self.visibleIndices(count: rawLines.count, context: context) { rawLines[$0].kind != .context }
        return Self.collapse(
            count: rawLines.count,
            keep: keep,
            expandedGapIds: expandedGapIds,
            makeItem: { .line(rawLines[$0], segments: inlineSegmentsByLineId[rawLines[$0].id]) },
            makeGap: { .gap($0) }
        )
    }

    /// Returns side-by-side diff items with unchanged runs collapsed to tappable gaps unless expanded.
    public func splitItems(
        context: Int = 3,
        expandAll: Bool = false,
        expandedGapIds: Set<Int> = []
    ) -> [SplitDiffItem] {
        guard !splitRows.isEmpty else { return [] }
        if expandAll {
            return splitRows.map { .row($0) }
        }
        guard hasChanges else { return [] }

        let keep = Self.visibleIndices(count: splitRows.count, context: context) { splitRows[$0].isChanged }
        return Self.collapse(
            count: splitRows.count,
            keep: keep,
            expandedGapIds: expandedGapIds,
            makeItem: { .row(splitRows[$0]) },
            makeGap: { .gap($0) }
        )
    }

    // MARK: - Internal helpers

    static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let body = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
        return body.components(separatedBy: "\n")
    }

    private static func computeRawLines(
        old a: [String],
        new b: [String],
        maxDiffLines: Int,
        maxDiffProduct: Int
    ) -> (lines: [DiffLine], skippedMyers: Bool) {
        if a.isEmpty {
            return (b.enumerated().map { DiffLine(id: $0, kind: .added, oldNumber: nil, newNumber: $0 + 1, text: $1) }, false)
        }
        if b.isEmpty {
            return (a.enumerated().map { DiffLine(id: $0, kind: .removed, oldNumber: $0 + 1, newNumber: nil, text: $1) }, false)
        }

        // Trim common prefix and suffix to keep Myers diff fast on large files.
        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        var out: [DiffLine] = []
        out.reserveCapacity(max(a.count, b.count))
        var id = 0
        var skippedMyers = false

        for k in 0..<prefix {
            out.append(DiffLine(id: id, kind: .context, oldNumber: k + 1, newNumber: k + 1, text: a[k]))
            id += 1
        }

        let aMid = Array(a[prefix..<(a.count - suffix)])
        let bMid = Array(b[prefix..<(b.count - suffix)])

        if !aMid.isEmpty || !bMid.isEmpty {
            let combined = aMid.count + bMid.count
            let (product, overflow) = aMid.count.multipliedReportingOverflow(by: bMid.count)
            if combined > maxDiffLines || overflow || product > maxDiffProduct {
                skippedMyers = true
                for i in 0..<aMid.count {
                    out.append(DiffLine(id: id, kind: .removed, oldNumber: prefix + i + 1, newNumber: nil, text: aMid[i]))
                    id += 1
                }
                for j in 0..<bMid.count {
                    out.append(DiffLine(id: id, kind: .added, oldNumber: nil, newNumber: prefix + j + 1, text: bMid[j]))
                    id += 1
                }
            } else {
                let diff = bMid.difference(from: aMid)
                var removed = Set<Int>()
                var inserted = Set<Int>()
                for change in diff {
                    switch change {
                    case let .remove(offset, _, _): removed.insert(offset)
                    case let .insert(offset, _, _): inserted.insert(offset)
                    }
                }
                var i = 0
                var j = 0
                while i < aMid.count || j < bMid.count {
                    if i < aMid.count, removed.contains(i) {
                        out.append(DiffLine(id: id, kind: .removed, oldNumber: prefix + i + 1, newNumber: nil, text: aMid[i]))
                        i += 1
                    } else if j < bMid.count, inserted.contains(j) {
                        out.append(DiffLine(id: id, kind: .added, oldNumber: nil, newNumber: prefix + j + 1, text: bMid[j]))
                        j += 1
                    } else if i < aMid.count, j < bMid.count {
                        out.append(DiffLine(id: id, kind: .context, oldNumber: prefix + i + 1, newNumber: prefix + j + 1, text: bMid[j]))
                        i += 1
                        j += 1
                    } else {
                        break
                    }
                    id += 1
                }
            }
        }

        let aSuffixStart = a.count - suffix
        let bSuffixStart = b.count - suffix
        for k in 0..<suffix {
            out.append(DiffLine(
                id: id,
                kind: .context,
                oldNumber: aSuffixStart + k + 1,
                newNumber: bSuffixStart + k + 1,
                text: a[aSuffixStart + k]
            ))
            id += 1
        }

        return (out, skippedMyers)
    }

    private static func visibleIndices(count: Int, context: Int, isChanged: (Int) -> Bool) -> [Bool] {
        var keep = Array(repeating: false, count: count)
        for i in 0..<count where isChanged(i) {
            let lo = max(0, i - context)
            let hi = min(count - 1, i + context)
            for k in lo...hi { keep[k] = true }
        }
        return keep
    }

    private static func collapse<Item>(
        count: Int,
        keep: [Bool],
        expandedGapIds: Set<Int>,
        makeItem: (Int) -> Item,
        makeGap: (DiffGap) -> Item
    ) -> [Item] {
        var out: [Item] = []
        var i = 0
        while i < count {
            if keep[i] {
                out.append(makeItem(i))
                i += 1
            } else {
                let start = i
                while i < count && !keep[i] { i += 1 }
                let gap = DiffGap(id: start, startIndex: start, endIndex: i)
                if expandedGapIds.contains(gap.id) {
                    for k in start..<i { out.append(makeItem(k)) }
                } else {
                    out.append(makeGap(gap))
                }
            }
        }
        return out
    }

    /// Cheap token-level diff for modified line pairs. Returns nil when lines are too long or identical.
    static func computeWordHighlights(
        old: String,
        new: String,
        maxLength: Int = 500
    ) -> ([DiffWordSegment], [DiffWordSegment])? {
        guard old != new, old.count <= maxLength, new.count <= maxLength else { return nil }
        let oldTokens = tokenize(old)
        let newTokens = tokenize(new)
        guard oldTokens.count + newTokens.count <= 220 else { return nil }

        let diff = newTokens.difference(from: oldTokens)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in diff {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        guard !removed.isEmpty || !inserted.isEmpty else { return nil }

        return (
            mergeSegments(tokens: oldTokens, highlightedIndices: removed),
            mergeSegments(tokens: newTokens, highlightedIndices: inserted)
        )
    }

    private static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        enum Kind { case word, space, other }
        func kind(of c: Character) -> Kind {
            if c.isLetter || c.isNumber || c == "_" { return .word }
            if c.isWhitespace { return .space }
            return .other
        }
        var tokens: [String] = []
        var current = ""
        var currentKind: Kind?
        for c in text {
            let k = kind(of: c)
            if k == .other {
                if !current.isEmpty { tokens.append(current); current = ""; currentKind = nil }
                tokens.append(String(c))
            } else if currentKind == k {
                current.append(c)
            } else {
                if !current.isEmpty { tokens.append(current) }
                current = String(c)
                currentKind = k
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func mergeSegments(tokens: [String], highlightedIndices: Set<Int>) -> [DiffWordSegment] {
        var out: [DiffWordSegment] = []
        for (i, token) in tokens.enumerated() {
            let hi = highlightedIndices.contains(i)
            if let last = out.last, last.isHighlighted == hi {
                out[out.count - 1] = DiffWordSegment(text: last.text + token, isHighlighted: hi)
            } else {
                out.append(DiffWordSegment(text: token, isHighlighted: hi))
            }
        }
        return out
    }
}
