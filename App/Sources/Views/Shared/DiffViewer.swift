import SwiftUI
import UIKit
import AzDevOpsKit

/// Display modes supported by `DiffViewer`.
enum DiffDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case inline = "行內"
    case split = "並排"
    case full = "全文"

    var id: String { rawValue }

    init?(launchArgument: String) {
        switch launchArgument.lowercased() {
        case "inline", "unified": self = .inline
        case "split", "sidebyside", "side-by-side": self = .split
        case "full", "fullfile", "full-file": self = .full
        default: return nil
        }
    }
}

/// Optional adapter connecting `DiffViewer` to PR comment threads without coupling to PR models.
/// Commit diffs can pass `nil`.
struct DiffThreadAdapter {
    let threads: [PRThread]
    let onReply: (PRThread) -> Void
    let onCommentOnLine: (_ line: Int, _ rightSide: Bool, _ lineText: String) -> Void
    let onSetStatus: (PRThread, ThreadStatus) async -> Void

    func rightThreads(at line: Int) -> [PRThread] {
        threads.filter { $0.threadContext?.rightFileStart?.line == line }
    }

    func leftThreads(at line: Int) -> [PRThread] {
        threads.filter { $0.threadContext?.rightFileStart == nil && $0.threadContext?.leftFileStart?.line == line }
    }

    var fileLevelThreads: [PRThread] {
        threads.filter { $0.threadContext?.rightFileStart == nil && $0.threadContext?.leftFileStart == nil }
    }

    var leftOnlyThreads: [PRThread] {
        threads.filter { $0.threadContext?.rightFileStart == nil && $0.threadContext?.leftFileStart != nil }
    }

    var anchoredRightLines: Set<Int> {
        Set(threads.compactMap { $0.threadContext?.rightFileStart?.line })
    }

    var anchoredLeftLines: Set<Int> {
        Set(threads.compactMap { $0.threadContext?.rightFileStart == nil ? $0.threadContext?.leftFileStart?.line : nil })
    }
}

/// Presentation state derived from `DiffDocument` for the header counts and skipped-diff banner.
struct DiffViewerSummary: Equatable, Sendable {
    static let skippedLineDiffBannerText = "檔案過大，未精確比對，以下顯示整段替換"

    let showsChangeCounts: Bool
    let skippedLineDiffBanner: String?

    init(document: DiffDocument?) {
        guard let document else {
            showsChangeCounts = false
            skippedLineDiffBanner = nil
            return
        }
        showsChangeCounts = document.hasChanges && !document.didSkipLineDiff
        skippedLineDiffBanner = document.didSkipLineDiff ? Self.skippedLineDiffBannerText : nil
    }
}

/// Estimates exact monospaced text widths for two-axis diff scrolling without measuring every line.
enum DiffLineWidthEstimator {
    /// Fast visual column count for selecting candidate longest lines (handles tabs and wide/CJK characters).
    static func visualColumnCount(_ text: String) -> Int {
        var cols = 0
        for scalar in text.unicodeScalars {
            if scalar == "\t" { cols += 4 }
            else if scalar.value > 0x7F { cols += 2 }
            else { cols += 1 }
        }
        return cols
    }

    /// Computes the widest rendered code width in points for a monospaced font of `fontSize`.
    static func maxCodeWidth(lines: [String], fontSize: CGFloat) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        var top: [(Int, String)] = []
        top.reserveCapacity(13)
        var threshold = 0
        for line in lines {
            let cols = visualColumnCount(line)
            if cols <= threshold && top.count >= 12 { continue }
            top.append((cols, line))
            if top.count > 12 {
                top.sort { $0.0 > $1.0 }
                top.removeLast()
                threshold = top.last?.0 ?? 0
            }
        }
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widest: CGFloat = 0
        for (_, line) in top {
            let expanded = line.replacingOccurrences(of: "\t", with: "    ")
            let width = ceil((expanded as NSString).size(withAttributes: attrs).width)
            if width > widest { widest = width }
        }
        return widest
    }
}

/// Stable line-number anchor preserved across diff mode switches and full-screen cover transitions.
struct DiffScrollAnchor: Equatable, Hashable, Sendable {
    let newLine: Int?
    let oldLine: Int?

    var primaryLine: Int? { newLine ?? oldLine }
}

/// Pure resolver mapping a `DiffScrollAnchor` to target row IDs and gaps to expand in each display mode.
enum DiffAnchorResolver {
    struct InlineResolution: Equatable, Sendable {
        let itemId: Int
        let gapToExpand: Int?
        let resolvedLine: Int?
        let isApproximate: Bool
    }

    struct SplitResolution: Equatable, Sendable {
        let rowId: Int
        let gapToExpand: Int?
        let resolvedLine: Int?
        let isApproximate: Bool
    }

    struct FullResolution: Equatable, Sendable {
        let lineNumber: Int
        let isApproximate: Bool
    }

    static func resolveInline(
        anchor: DiffScrollAnchor,
        in doc: DiffDocument,
        expandAll: Bool,
        expandedGapIds: Set<Int>
    ) -> InlineResolution? {
        guard !doc.rawLines.isEmpty else { return nil }
        let matchedIndex: Int?
        if let n = anchor.newLine {
            matchedIndex = doc.rawLines.firstIndex { $0.newNumber == n }
        } else if let o = anchor.oldLine {
            matchedIndex = doc.rawLines.firstIndex { $0.oldNumber == o }
        } else {
            matchedIndex = nil
        }

        let targetIdx: Int
        let approx: Bool
        if let matchedIndex {
            targetIdx = matchedIndex
            approx = false
        } else if let wanted = anchor.primaryLine {
            let best = doc.rawLines.enumerated().min { a, b in
                let da = abs((a.element.newNumber ?? a.element.oldNumber ?? 0) - wanted)
                let db = abs((b.element.newNumber ?? b.element.oldNumber ?? 0) - wanted)
                return da < db
            }
            guard let best else { return nil }
            targetIdx = best.offset
            approx = true
        } else {
            return nil
        }

        let line = doc.rawLines[targetIdx]
        var gapId: Int? = nil
        if !expandAll {
            for item in doc.inlineItems(context: 3, expandAll: false, expandedGapIds: expandedGapIds) {
                if case let .gap(gap) = item, targetIdx >= gap.startIndex && targetIdx < gap.endIndex {
                    gapId = gap.id
                    break
                }
            }
        }
        return InlineResolution(
            itemId: line.id,
            gapToExpand: gapId,
            resolvedLine: line.newNumber ?? line.oldNumber,
            isApproximate: approx
        )
    }

    static func resolveSplit(
        anchor: DiffScrollAnchor,
        in doc: DiffDocument,
        expandAll: Bool,
        expandedGapIds: Set<Int>
    ) -> SplitResolution? {
        guard !doc.splitRows.isEmpty else { return nil }
        let matchedIndex: Int?
        if let n = anchor.newLine {
            matchedIndex = doc.splitRows.firstIndex { $0.right?.newNumber == n }
        } else if let o = anchor.oldLine {
            matchedIndex = doc.splitRows.firstIndex { $0.left?.oldNumber == o }
        } else {
            matchedIndex = nil
        }

        let targetIdx: Int
        let approx: Bool
        if let matchedIndex {
            targetIdx = matchedIndex
            approx = false
        } else if let wanted = anchor.primaryLine {
            let best = doc.splitRows.enumerated().min { a, b in
                let na = a.element.right?.newNumber ?? a.element.left?.oldNumber ?? 0
                let nb = b.element.right?.newNumber ?? b.element.left?.oldNumber ?? 0
                return abs(na - wanted) < abs(nb - wanted)
            }
            guard let best else { return nil }
            targetIdx = best.offset
            approx = true
        } else {
            return nil
        }

        let row = doc.splitRows[targetIdx]
        var gapId: Int? = nil
        if !expandAll {
            for item in doc.splitItems(context: 3, expandAll: false, expandedGapIds: expandedGapIds) {
                if case let .gap(gap) = item, targetIdx >= gap.startIndex && targetIdx < gap.endIndex {
                    gapId = gap.id
                    break
                }
            }
        }
        return SplitResolution(
            rowId: row.id,
            gapToExpand: gapId,
            resolvedLine: row.right?.newNumber ?? row.left?.oldNumber,
            isApproximate: approx
        )
    }

    static func resolveFull(anchor: DiffScrollAnchor, in doc: DiffDocument) -> FullResolution? {
        guard !doc.fullFileLines.isEmpty else { return nil }
        if doc.isDeletedFilePreview {
            if let o = anchor.oldLine, doc.fullFileLines.contains(where: { $0.lineNumber == o }) {
                return FullResolution(lineNumber: o, isApproximate: false)
            }
        } else if let n = anchor.newLine, doc.fullFileLines.contains(where: { $0.lineNumber == n }) {
            return FullResolution(lineNumber: n, isApproximate: false)
        }
        let wanted = anchor.newLine ?? anchor.oldLine ?? 1
        let clamped = min(max(wanted, doc.fullFileLines.first!.lineNumber), doc.fullFileLines.last!.lineNumber)
        return FullResolution(lineNumber: clamped, isApproximate: true)
    }
}

/// Mode picker that stays honest in compact portrait (showing only inline/full as selectable modes,
/// plus a clear "並排需橫向" chip that preserves split preference across rotation).
struct DiffModePicker: View {
    @Binding var mode: DiffDisplayMode
    var onPortraitSplitHint: (() -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompactPortrait: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    var body: some View {
        if isCompactPortrait {
            HStack(spacing: 6) {
                Picker("檢視模式", selection: Binding(
                    get: { mode == .full ? DiffDisplayMode.full : DiffDisplayMode.inline },
                    set: { mode = $0 }
                )) {
                    Text(DiffDisplayMode.inline.rawValue).tag(DiffDisplayMode.inline)
                    Text(DiffDisplayMode.full.rawValue).tag(DiffDisplayMode.full)
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("差異檢視模式")

                Button {
                    mode = (mode == .split) ? .inline : .split
                    if mode == .split { onPortraitSplitHint?() }
                } label: {
                    Label(mode == .split ? "橫向並排" : "並排需橫向", systemImage: "rectangle.split.2x1")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(mode == .split ? Color.accentColor : Color.secondary)
                .background(
                    mode == .split ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.fill.tertiary),
                    in: .rect(cornerRadius: 8)
                )
                .accessibilityLabel(mode == .split ? "已預約橫向並排，目前為行內檢視" : "並排需橫向，點擊預約橫向並排")
            }
        } else {
            Picker("檢視模式", selection: $mode) {
                ForEach(DiffDisplayMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("差異檢視模式")
        }
    }
}

/// Shared multi-mode diff viewer used by PR file reviews and commit diffs.
/// Supports inline (unified), side-by-side (aligned with word-level highlights), and full-file modes.
struct DiffViewer<HeaderTrailing: View>: View {
    let original: String
    let modified: String
    let path: String
    let changeType: String
    var originalPath: String? = nil
    var threadAdapter: DiffThreadAdapter? = nil
    @Binding var mode: DiffDisplayMode
    @Binding var scrollAnchor: DiffScrollAnchor?
    var isAnchorTrackingEnabled: Bool = true
    var anchorRestoreTrigger: Int = 0
    var showHeaderBar: Bool = true
    var showModePickerInHeader: Bool = true
    var onTapFileTitle: (() -> Void)? = nil
    @ViewBuilder var headerTrailing: () -> HeaderTrailing

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .footnote) private var compactScaledCodeSize: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var regularScaledCodeSize: CGFloat = 13

    @State private var document: DiffDocument?
    @State private var expandAllUnchanged = false
    @State private var expandedGapIds: Set<Int> = []
    @State private var viewportWidth: CGFloat = 0
    // Wrap by default so a diff only scrolls vertically; new key so the old "off" default doesn't carry over.
    @AppStorage("diff.wrapLines") private var wordWrap = true
    @State private var inlineMaxCodeWidth: CGFloat = 0
    @State private var fullMaxCodeWidth: CGFloat = 0
    @State private var isRestoringScroll = false
    @State private var anchorNotice: String?

    init(
        original: String,
        modified: String,
        path: String,
        changeType: String,
        originalPath: String? = nil,
        threadAdapter: DiffThreadAdapter? = nil,
        mode: Binding<DiffDisplayMode>,
        scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil),
        isAnchorTrackingEnabled: Bool = true,
        anchorRestoreTrigger: Int = 0,
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true,
        onTapFileTitle: (() -> Void)? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing
    ) {
        self.original = original
        self.modified = modified
        self.path = path
        self.changeType = changeType
        self.originalPath = originalPath
        self.threadAdapter = threadAdapter
        self._mode = mode
        self._scrollAnchor = scrollAnchor
        self.isAnchorTrackingEnabled = isAnchorTrackingEnabled
        self.anchorRestoreTrigger = anchorRestoreTrigger
        self.showHeaderBar = showHeaderBar
        self.showModePickerInHeader = showModePickerInHeader
        self.onTapFileTitle = onTapFileTitle
        self.headerTrailing = headerTrailing
    }

    private struct ComputeKey: Equatable {
        let path: String
        let originalCount: Int
        let modifiedCount: Int
        let originalHash: Int
        let modifiedHash: Int
    }

    private var computeKey: ComputeKey {
        ComputeKey(
            path: path,
            originalCount: original.count,
            modifiedCount: modified.count,
            originalHash: original.hashValue,
            modifiedHash: modified.hashValue
        )
    }

    private var isCompactPortrait: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    private var effectiveMode: DiffDisplayMode {
        if mode == .split && isCompactPortrait { return .inline }
        return mode
    }

    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var codeFontSize: CGFloat {
        let base = isRegular ? regularScaledCodeSize : compactScaledCodeSize
        return min(max(base, 10), 22)
    }
    private var rowHeight: CGFloat { ceil(codeFontSize * 1.65) }

    private var changeTypes: Set<String> {
        Set(changeType.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }

    private var badgeText: String {
        if changeTypes.contains("add") { return "A" }
        if changeTypes.contains("delete") { return "D" }
        if changeTypes.contains("rename") { return "R" }
        return "M"
    }

    private var badgeColor: Color {
        if changeTypes.contains("add") { return Theme.voteApproved }
        if changeTypes.contains("delete") { return Theme.voteRejected }
        if changeTypes.contains("rename") { return Theme.prCompleted }
        return Theme.voteWaiting
    }

    private var gutterDigitsWidth: CGFloat {
        let maxLine = max(document?.oldLineCount ?? 0, document?.newLineCount ?? 0)
        if maxLine >= 1000 { return isRegular ? 46 : 40 }
        return isRegular ? 38 : 34
    }

    private var summary: DiffViewerSummary { DiffViewerSummary(document: document) }

    private var effectiveViewportWidth: CGFloat { max(viewportWidth, 300) }

    private var commentPlusWidth: CGFloat { threadAdapter != nil ? 22 : 0 }

    private var inlineContentWidth: CGFloat {
        if wordWrap { return effectiveViewportWidth }
        let gutterAndPadding = commentPlusWidth + gutterDigitsWidth * 2 + 18 + 32
        return max(effectiveViewportWidth, gutterAndPadding + inlineMaxCodeWidth)
    }

    private var fullContentWidth: CGFloat {
        if wordWrap { return effectiveViewportWidth }
        let gutterAndPadding = 8 + commentPlusWidth + gutterDigitsWidth + 10 + 32
        return max(effectiveViewportWidth, gutterAndPadding + fullMaxCodeWidth)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showHeaderBar {
                diffHeaderBar
                Divider()
            }

            if let banner = summary.skippedLineDiffBanner {
                skippedLineDiffBanner(banner)
                Divider()
            }

            diffContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if let anchorNotice {
                        Text(anchorNotice)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.regularMaterial, in: .capsule)
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                            .padding(.bottom, 12)
                            .transition(.opacity)
                    }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .task(id: anchorNotice) {
            guard anchorNotice != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { withAnimation { anchorNotice = nil } }
        }
        .task(id: computeKey) {
            let oldText = original
            let newText = modified
            expandedGapIds = []
            expandAllUnchanged = false
            let computed = await Task.detached(priority: .userInitiated) {
                DiffDocument(old: oldText, new: newText)
            }.value
            if !Task.isCancelled {
                document = computed
                recomputeLineWidths(for: computed)
            }
        }
        .onChange(of: codeFontSize) { _, _ in
            if let document { recomputeLineWidths(for: document) }
        }
    }

    private func recomputeLineWidths(for doc: DiffDocument) {
        inlineMaxCodeWidth = DiffLineWidthEstimator.maxCodeWidth(
            lines: doc.rawLines.map(\.text),
            fontSize: codeFontSize
        )
        fullMaxCodeWidth = DiffLineWidthEstimator.maxCodeWidth(
            lines: doc.fullFileLines.map(\.text),
            fontSize: codeFontSize
        )
    }

    // MARK: - Header Toolbar

    private var diffHeaderBar: some View {
        ViewThatFits(in: .horizontal) {
            // Single-row layout when width permits (iPad / landscape)
            HStack(spacing: 10) {
                fileSummaryCluster
                Spacer(minLength: 8)
                if showModePickerInHeader {
                    modeSegmentedControl
                        .frame(maxWidth: 210)
                }
                wordWrapToggleButton
                expandToggleButton
                headerTrailing()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Two-row compact layout for narrow widths (iPhone portrait)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    fileSummaryCluster
                    Spacer(minLength: 4)
                    headerTrailing()
                        .fixedSize()
                }
                HStack(spacing: 6) {
                    if showModePickerInHeader {
                        modeSegmentedControl
                    }
                    wordWrapToggleButton
                    expandToggleButton
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var fileSummaryCluster: some View {
        if let onTapFileTitle {
            Button(action: onTapFileTitle) {
                fileSummaryContent(showSwitcherChevron: true)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切換檔案，目前：\(path.split(separator: "/").last.map(String.init) ?? path)")
            .help("開啟檔案選單")
        } else {
            fileSummaryContent(showSwitcherChevron: false)
        }
    }

    private func fileSummaryContent(showSwitcherChevron: Bool) -> some View {
        HStack(spacing: 8) {
            Text(badgeText)
                .font(.caption2.bold().monospaced())
                .foregroundStyle(badgeColor)
                .frame(width: 20, height: 20)
                .background(badgeColor.opacity(0.15), in: .rect(cornerRadius: 5))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(path.split(separator: "/").last.map(String.init) ?? path)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if showSwitcherChevron {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                if changeTypes.contains("rename"), let orig = originalPath {
                    Text("\(orig) → \(path)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    Text(path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            if let doc = document, summary.showsChangeCounts {
                HStack(spacing: 4) {
                    if doc.addedCount > 0 {
                        Text("+\(doc.addedCount)")
                            .foregroundStyle(Theme.voteApproved)
                    }
                    if doc.removedCount > 0 {
                        Text("−\(doc.removedCount)")
                            .foregroundStyle(Theme.voteRejected)
                    }
                }
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: .capsule)
            }
        }
    }

    private var modeSegmentedControl: some View {
        DiffModePicker(mode: $mode) {
            withAnimation { anchorNotice = "並排需橫向：旋轉裝置至橫向時將自動切換為並排" }
        }
    }

    private var wordWrapToggleButton: some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) {
                wordWrap.toggle()
            }
        } label: {
            Label("自動換行", systemImage: "return")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(wordWrap ? Color.white : Color.primary)
        .background(
            wordWrap ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary),
            in: .rect(cornerRadius: 8)
        )
        .accessibilityValue(wordWrap ? "已開啟" : "已關閉")
        .help(wordWrap ? "關閉自動換行" : "開啟自動換行")
    }

    @ViewBuilder
    private var expandToggleButton: some View {
        if effectiveMode != .full, let doc = document, hasCollapsibleUnchangedLines(doc) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    expandAllUnchanged.toggle()
                    if !expandAllUnchanged { expandedGapIds.removeAll() }
                }
            } label: {
                Label(
                    expandAllUnchanged ? "收合" : "展開全部",
                    systemImage: expandAllUnchanged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.and.down.text.horizontal"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(expandAllUnchanged ? "收合未變更的行" : "展開所有未變更的行")
        }
    }

    private var portraitSplitHintBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.split.2x1")
                .foregroundStyle(.secondary)
            Text("直向螢幕已自動切換為行內檢視；旋轉裝置至橫向即可使用並排對照。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
    }

    private func skippedLineDiffBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.1))
    }

    private func hasCollapsibleUnchangedLines(_ doc: DiffDocument) -> Bool {
        guard doc.hasChanges else { return false }
        return doc.inlineItems(context: 3, expandAll: false).contains {
            if case .gap = $0 { return true }
            return false
        }
    }

    // MARK: - Content Dispatch

    @ViewBuilder
    private var diffContent: some View {
        if let doc = document {
            if doc.rawLines.isEmpty && doc.fullFileLines.isEmpty {
                ContentUnavailableView(
                    "沒有文字差異",
                    systemImage: "doc",
                    description: Text("可能是空檔案、二進位檔，或只有更改檔名。")
                )
            } else {
                switch effectiveMode {
                case .inline:
                    inlineDiffView(doc)
                case .split:
                    splitDiffView(doc)
                case .full:
                    fullFileView(doc)
                }
            }
        } else {
            ProgressView("計算差異中…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Mode 1: Inline (Unified)

    private struct RestoreKey: Equatable {
        let mode: DiffDisplayMode
        let docReady: Bool
        let wordWrap: Bool
        let trigger: Int
    }

    @ViewBuilder
    private func inlineDiffView(_ doc: DiffDocument) -> some View {
        let autoExpanded = autoExpandedInlineGapIds(doc)
        let items = doc.inlineItems(
            context: 3,
            expandAll: expandAllUnchanged,
            expandedGapIds: expandedGapIds.union(autoExpanded)
        )
        if items.isEmpty && !doc.hasChanges {
            unchangedContentBanner(doc)
        } else {
            let contentWidth = inlineContentWidth
            ScrollViewReader { proxy in
                ScrollView(wordWrap ? [.vertical] : [.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        fileHeaderThreads
                        ForEach(items) { item in
                            switch item {
                            case let .gap(gap):
                                gapRow(gap, width: contentWidth) {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        _ = expandedGapIds.insert(gap.id)
                                    }
                                }
                                .id(item.id)
                            case let .line(line, segments):
                                inlineLineRow(line, segments: segments, contentWidth: contentWidth)
                                    .id(item.id)
                                let lineThreads = threadsForInlineLine(line)
                                ForEach(lineThreads) { thread in
                                    inlineThreadCard(thread)
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                    .frame(width: contentWidth, alignment: .leading)
                    .font(.system(size: codeFontSize, design: .monospaced))
                }
                .id("inline-scroll-\(wordWrap)")
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { visibleIds in
                    guard isAnchorTrackingEnabled, !isRestoringScroll, !visibleIds.isEmpty else { return }
                    let visibleSet = Set(visibleIds)
                    for item in items where visibleSet.contains(item.id) {
                        switch item {
                        case let .line(line, _):
                            let next = DiffScrollAnchor(newLine: line.newNumber, oldLine: line.oldNumber)
                            if scrollAnchor != next { scrollAnchor = next }
                            return
                        case let .gap(gap):
                            if gap.startIndex < doc.rawLines.count {
                                let line = doc.rawLines[gap.startIndex]
                                let next = DiffScrollAnchor(newLine: line.newNumber, oldLine: line.oldNumber)
                                if scrollAnchor != next { scrollAnchor = next }
                            }
                            return
                        }
                    }
                }
                .task(id: RestoreKey(mode: effectiveMode, docReady: true, wordWrap: wordWrap, trigger: anchorRestoreTrigger)) {
                    await restoreInlineScroll(doc: doc, proxy: proxy)
                }
            }
        }
    }

    private func restoreInlineScroll(doc: DiffDocument, proxy: ScrollViewProxy) async {
        guard let anchor = scrollAnchor, anchor.primaryLine != nil else { return }
        let autoExpanded = autoExpandedInlineGapIds(doc)
        guard let resolved = DiffAnchorResolver.resolveInline(
            anchor: anchor,
            in: doc,
            expandAll: expandAllUnchanged,
            expandedGapIds: expandedGapIds.union(autoExpanded)
        ) else { return }

        isRestoringScroll = true
        defer {
            Task {
                try? await Task.sleep(for: .milliseconds(140))
                isRestoringScroll = false
            }
        }
        if let gapId = resolved.gapToExpand {
            expandedGapIds.insert(gapId)
            try? await Task.sleep(for: .milliseconds(60))
        } else {
            await Task.yield()
        }
        guard !Task.isCancelled else { return }
        proxy.scrollTo(resolved.itemId, anchor: .topLeading)
        if resolved.isApproximate, let line = resolved.resolvedLine {
            withAnimation { anchorNotice = "已定位至最接近的第 \(line) 行" }
        }
    }

    private func commentPlusBadge() -> some View {
        Image(systemName: "plus")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 16, height: 16)
            .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 4))
            .frame(width: commentPlusWidth, alignment: .center)
    }

    private func inlineLineRow(_ line: DiffLine, segments: [DiffWordSegment]?, contentWidth: CGFloat) -> some View {
        let targetLineNum = line.newNumber ?? line.oldNumber ?? 1
        let isRightSide = line.newNumber != nil

        return HStack(alignment: .top, spacing: 0) {
            if let adapter = threadAdapter {
                Button {
                    adapter.onCommentOnLine(targetLineNum, isRightSide, line.text)
                } label: {
                    HStack(spacing: 0) {
                        commentPlusBadge()
                        Text(line.oldNumber.map(String.init) ?? "")
                            .frame(width: gutterDigitsWidth, alignment: .trailing)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                        Text(line.newNumber.map(String.init) ?? "")
                            .frame(width: gutterDigitsWidth, alignment: .trailing)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    .frame(minHeight: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help("在\(isRightSide ? "新版" : "舊版")第 \(targetLineNum) 行留言")
                .accessibilityLabel("在\(isRightSide ? "新版" : "舊版")第 \(targetLineNum) 行留言")
            } else {
                Text(line.oldNumber.map(String.init) ?? "")
                    .frame(width: gutterDigitsWidth, alignment: .trailing)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Text(line.newNumber.map(String.init) ?? "")
                    .frame(width: gutterDigitsWidth, alignment: .trailing)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            Text(lineMarker(line.kind))
                .frame(width: 18)
                .foregroundStyle(lineAccentColor(line.kind))
            Group {
                if wordWrap {
                    highlightedCodeText(line.text, segments: segments, kind: line.kind)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    highlightedCodeText(line.text, segments: segments, kind: line.kind)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(minHeight: rowHeight)
        .padding(.vertical, 1)
        .padding(.trailing, 16)
        .frame(width: contentWidth, alignment: .leading)
        .background(lineBackground(line.kind))
        .contextMenu {
            if let adapter = threadAdapter {
                Button("在這行留言", systemImage: "plus.bubble") {
                    adapter.onCommentOnLine(targetLineNum, isRightSide, line.text)
                }
            }
            Button("複製這行", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = line.text
            }
        }
    }

    // MARK: - Mode 2: Side-by-Side (Aligned, Chunked LazyVStack)

    private enum SplitSection: Identifiable {
        case gap(DiffGap)
        case thread(PRThread, isLeftOnly: Bool)
        case block(id: Int, rows: [SplitDiffRow])

        var id: String {
            switch self {
            case let .gap(g): return "gap-\(g.id)"
            case let .thread(t, _): return "thread-\(t.id)"
            case let .block(id, _): return "block-\(id)"
            }
        }
    }

    private func buildSplitSections(from items: [SplitDiffItem]) -> [SplitSection] {
        var sections: [SplitSection] = []
        var buffer: [SplitDiffRow] = []
        let maxChunkRows = 16

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            let firstId = buffer[0].id
            sections.append(.block(id: firstId, rows: buffer))
            buffer.removeAll(keepingCapacity: true)
        }

        for item in items {
            switch item {
            case let .gap(gap):
                flushBuffer()
                sections.append(.gap(gap))
            case let .row(row):
                buffer.append(row)
                let leftThreads = row.left.flatMap { l in l.oldNumber.map { threadAdapter?.leftThreads(at: $0) ?? [] } } ?? []
                let rightThreads = row.right.flatMap { r in r.newNumber.map { threadAdapter?.rightThreads(at: $0) ?? [] } } ?? []
                if !leftThreads.isEmpty || !rightThreads.isEmpty {
                    flushBuffer()
                    for t in leftThreads { sections.append(.thread(t, isLeftOnly: true)) }
                    for t in rightThreads { sections.append(.thread(t, isLeftOnly: false)) }
                } else if buffer.count >= maxChunkRows {
                    flushBuffer()
                }
            }
        }
        flushBuffer()
        return sections
    }

    @ViewBuilder
    private func splitDiffView(_ doc: DiffDocument) -> some View {
        let autoExpanded = autoExpandedSplitGapIds(doc)
        let items = doc.splitItems(
            context: 3,
            expandAll: expandAllUnchanged,
            expandedGapIds: expandedGapIds.union(autoExpanded)
        )
        if items.isEmpty && !doc.hasChanges {
            unchangedContentBanner(doc)
        } else {
            let halfWidth = max((viewportWidth - 1) / 2, 160)
            let sections = buildSplitSections(from: items)
            VStack(spacing: 0) {
                // Column labels bar
                HStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Text("舊版")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if let orig = originalPath, changeTypes.contains("rename") {
                            Text(orig)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(width: halfWidth)

                    Divider()

                    HStack(spacing: 6) {
                        Text("新版")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(width: halfWidth)
                }
                .frame(height: 26)
                .background(Color(.secondarySystemBackground))

                Divider()

                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            fileHeaderThreads
                            ForEach(sections) { section in
                                switch section {
                                case let .gap(gap):
                                    gapRow(gap, width: effectiveViewportWidth) {
                                        withAnimation(.snappy(duration: 0.2)) {
                                            _ = expandedGapIds.insert(gap.id)
                                        }
                                    }
                                    .id(section.id)
                                case let .thread(thread, isLeftOnly):
                                    splitThreadRow(thread, isLeftOnly: isLeftOnly, halfWidth: halfWidth)
                                        .id(section.id)
                                case let .block(_, rows):
                                    splitBlockView(rows: rows, halfWidth: halfWidth)
                                        .id(section.id)
                                }
                            }
                        }
                        .scrollTargetLayout()
                        .font(.system(size: codeFontSize, design: .monospaced))
                    }
                    .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { visibleIds in
                        guard isAnchorTrackingEnabled, !isRestoringScroll, !visibleIds.isEmpty else { return }
                        let visibleSet = Set(visibleIds)
                        for section in sections where visibleSet.contains(section.id) {
                            switch section {
                            case let .block(_, rows):
                                if let first = rows.first {
                                    let next = DiffScrollAnchor(newLine: first.right?.newNumber, oldLine: first.left?.oldNumber)
                                    if scrollAnchor != next { scrollAnchor = next }
                                }
                                return
                            case let .gap(gap):
                                if gap.startIndex < doc.splitRows.count {
                                    let row = doc.splitRows[gap.startIndex]
                                    let next = DiffScrollAnchor(newLine: row.right?.newNumber, oldLine: row.left?.oldNumber)
                                    if scrollAnchor != next { scrollAnchor = next }
                                }
                                return
                            case .thread:
                                continue
                            }
                        }
                    }
                    .task(id: RestoreKey(mode: effectiveMode, docReady: true, wordWrap: wordWrap, trigger: anchorRestoreTrigger)) {
                        await restoreSplitScroll(doc: doc, proxy: proxy)
                    }
                }
            }
        }
    }

    private func restoreSplitScroll(doc: DiffDocument, proxy: ScrollViewProxy) async {
        guard let anchor = scrollAnchor, anchor.primaryLine != nil else { return }
        let autoExpanded = autoExpandedSplitGapIds(doc)
        guard let resolved = DiffAnchorResolver.resolveSplit(
            anchor: anchor,
            in: doc,
            expandAll: expandAllUnchanged,
            expandedGapIds: expandedGapIds.union(autoExpanded)
        ) else { return }

        isRestoringScroll = true
        defer {
            Task {
                try? await Task.sleep(for: .milliseconds(140))
                isRestoringScroll = false
            }
        }
        if let gapId = resolved.gapToExpand {
            expandedGapIds.insert(gapId)
            try? await Task.sleep(for: .milliseconds(60))
        } else {
            await Task.yield()
        }
        guard !Task.isCancelled else { return }
        proxy.scrollTo("split-row-\(resolved.rowId)", anchor: .topLeading)
        if resolved.isApproximate, let line = resolved.resolvedLine {
            withAnimation { anchorNotice = "已定位至最接近的第 \(line) 行" }
        }
    }

    private func splitBlockView(rows: [SplitDiffRow], halfWidth: CGFloat) -> some View {
        Group {
            if wordWrap {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: 0) {
                            splitCell(
                                line: row.left,
                                segments: row.leftSegments,
                                isRightSide: false
                            )
                            .frame(width: halfWidth, alignment: .leading)

                            Divider()

                            splitCell(
                                line: row.right,
                                segments: row.rightSegments,
                                isRightSide: true
                            )
                            .frame(width: halfWidth, alignment: .leading)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .id("split-row-\(row.id)")
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                splitCell(
                                    line: row.left,
                                    segments: row.leftSegments,
                                    isRightSide: false
                                )
                                .id("split-row-\(row.id)")
                            }
                        }
                        .frame(minWidth: halfWidth, alignment: .leading)
                    }
                    .frame(width: halfWidth)

                    Divider()

                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                splitCell(
                                    line: row.right,
                                    segments: row.rightSegments,
                                    isRightSide: true
                                )
                            }
                        }
                        .frame(minWidth: halfWidth, alignment: .leading)
                    }
                    .frame(width: halfWidth)
                }
            }
        }
    }

    @ViewBuilder
    private func splitCell(
        line: DiffLine?,
        segments: [DiffWordSegment]?,
        isRightSide: Bool
    ) -> some View {
        if let line {
            let commentLineNum: Int? = if isRightSide {
                line.newNumber
            } else if line.kind == .removed {
                line.oldNumber
            } else {
                nil
            }

            HStack(alignment: .top, spacing: 0) {
                if let adapter = threadAdapter, let num = commentLineNum {
                    Button {
                        adapter.onCommentOnLine(num, isRightSide, line.text)
                    } label: {
                        HStack(spacing: 0) {
                            commentPlusBadge()
                            Text("\(num)")
                                .frame(width: gutterDigitsWidth, alignment: .trailing)
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                        .frame(minHeight: rowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .help("在\(isRightSide ? "新版" : "舊版")第 \(num) 行留言")
                    .accessibilityLabel("在\(isRightSide ? "新版" : "舊版")第 \(num) 行留言")
                } else {
                    if threadAdapter != nil {
                        Color.clear.frame(width: commentPlusWidth)
                    }
                    Text((isRightSide ? line.newNumber : line.oldNumber).map(String.init) ?? "")
                        .frame(width: gutterDigitsWidth, alignment: .trailing)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Text(lineMarker(line.kind))
                    .frame(width: 16)
                    .foregroundStyle(lineAccentColor(line.kind))
                if wordWrap {
                    highlightedCodeText(line.text, segments: segments, kind: line.kind)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                } else {
                    highlightedCodeText(line.text, segments: segments, kind: line.kind)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 12)
                }
            }
            .padding(.vertical, wordWrap ? 1 : 0)
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: wordWrap ? .infinity : rowHeight, alignment: .topLeading)
            .background(lineBackground(line.kind))
            .contextMenu {
                if let adapter = threadAdapter {
                    if isRightSide, let num = line.newNumber {
                        Button("在這行留言", systemImage: "plus.bubble") {
                            adapter.onCommentOnLine(num, true, line.text)
                        }
                    } else if !isRightSide, line.kind == .removed, let num = line.oldNumber {
                        Button("在舊版這行留言", systemImage: "plus.bubble") {
                            adapter.onCommentOnLine(num, false, line.text)
                        }
                    }
                }
                Button("複製這行", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = line.text
                }
            }
        } else {
            Color(.tertiarySystemFill).opacity(0.45)
                .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: wordWrap ? .infinity : rowHeight)
        }
    }

    private func splitThreadRow(_ thread: PRThread, isLeftOnly: Bool, halfWidth: CGFloat) -> some View {
        Group {
            if halfWidth >= 360 {
                HStack(spacing: 0) {
                    if isLeftOnly {
                        inlineThreadCard(thread, maxWidth: halfWidth - 24)
                            .frame(width: halfWidth, alignment: .leading)
                        Divider()
                        Color.clear.frame(width: halfWidth, height: 1)
                    } else {
                        Color.clear.frame(width: halfWidth, height: 1)
                        Divider()
                        inlineThreadCard(thread, maxWidth: halfWidth - 24)
                            .frame(width: halfWidth, alignment: .leading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                inlineThreadCard(thread, maxWidth: min(max(viewportWidth - 24, 280), 620))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(.secondarySystemBackground).opacity(0.35))
        .overlay(alignment: .top) { Divider() }
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Mode 3: Full File

    private func fullFileView(_ doc: DiffDocument) -> some View {
        VStack(spacing: 0) {
            if doc.isDeletedFilePreview {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .foregroundStyle(Theme.voteRejected)
                    Text("此檔案已刪除，以下顯示刪除前的完整內容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.diffDelBG)
                Divider()
            }

            let contentWidth = fullContentWidth
            ScrollViewReader { proxy in
                ScrollView(wordWrap ? [.vertical] : [.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        fileHeaderThreads
                        if let adapter = threadAdapter, !doc.isDeletedFilePreview, !adapter.leftOnlyThreads.isEmpty {
                            ForEach(adapter.leftOnlyThreads) { thread in
                                inlineThreadCard(thread)
                            }
                        }
                        ForEach(doc.fullFileLines) { line in
                            fullFileLineRow(line, isDeletedPreview: doc.isDeletedFilePreview, contentWidth: contentWidth)
                                .id(line.lineNumber)
                            if let adapter = threadAdapter {
                                let anchored = doc.isDeletedFilePreview
                                    ? adapter.leftThreads(at: line.lineNumber)
                                    : adapter.rightThreads(at: line.lineNumber)
                                ForEach(anchored) { thread in
                                    inlineThreadCard(thread)
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                    .frame(width: contentWidth, alignment: .leading)
                    .font(.system(size: codeFontSize, design: .monospaced))
                }
                .id("full-scroll-\(wordWrap)")
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { visibleIds in
                    guard isAnchorTrackingEnabled, !isRestoringScroll, let topLine = visibleIds.min() else { return }
                    let next = doc.isDeletedFilePreview
                        ? DiffScrollAnchor(newLine: nil, oldLine: topLine)
                        : DiffScrollAnchor(newLine: topLine, oldLine: nil)
                    if scrollAnchor != next { scrollAnchor = next }
                }
                .task(id: RestoreKey(mode: effectiveMode, docReady: true, wordWrap: wordWrap, trigger: anchorRestoreTrigger)) {
                    await restoreFullScroll(doc: doc, proxy: proxy)
                }
            }
        }
    }

    private func restoreFullScroll(doc: DiffDocument, proxy: ScrollViewProxy) async {
        guard let anchor = scrollAnchor, anchor.primaryLine != nil else { return }
        guard let resolved = DiffAnchorResolver.resolveFull(anchor: anchor, in: doc) else { return }

        isRestoringScroll = true
        defer {
            Task {
                try? await Task.sleep(for: .milliseconds(140))
                isRestoringScroll = false
            }
        }
        await Task.yield()
        guard !Task.isCancelled else { return }
        proxy.scrollTo(resolved.lineNumber, anchor: .topLeading)
        if resolved.isApproximate {
            withAnimation { anchorNotice = "已定位至最接近的第 \(resolved.lineNumber) 行" }
        }
    }

    private func fullFileLineRow(_ line: FullFileLine, isDeletedPreview: Bool, contentWidth: CGFloat) -> some View {
        let isRightSide = !isDeletedPreview
        return HStack(alignment: .top, spacing: 0) {
            Color.clear
                .frame(width: 8)

            if let adapter = threadAdapter {
                Button {
                    adapter.onCommentOnLine(line.lineNumber, isRightSide, line.text)
                } label: {
                    HStack(spacing: 0) {
                        commentPlusBadge()
                        Text("\(line.lineNumber)")
                            .frame(width: gutterDigitsWidth, alignment: .trailing)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    .frame(minHeight: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help("在\(isRightSide ? "新版" : "舊版")第 \(line.lineNumber) 行留言")
                .accessibilityLabel("在\(isRightSide ? "新版" : "舊版")第 \(line.lineNumber) 行留言")
                .padding(.trailing, 10)
            } else {
                Text("\(line.lineNumber)")
                    .frame(width: gutterDigitsWidth, alignment: .trailing)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .padding(.trailing, 10)
            }

            Group {
                if wordWrap {
                    Text(line.text.isEmpty ? " " : line.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(line.text.isEmpty ? " " : line.text)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(minHeight: rowHeight)
        .padding(.vertical, 1)
        .padding(.trailing, 16)
        .frame(width: contentWidth, alignment: .leading)
        .background(fullFileRowBackground(line.status))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(fullFileGutterColor(line.status))
                .frame(width: 4)
        }
        .overlay(alignment: .topLeading) {
            if line.deletedBeforeCount > 0 {
                HStack(spacing: 4) {
                    Rectangle()
                        .fill(Theme.voteRejected)
                        .frame(width: commentPlusWidth + gutterDigitsWidth + 14, height: 2)
                }
            }
        }
        .contextMenu {
            if let adapter = threadAdapter {
                Button("在這行留言", systemImage: "plus.bubble") {
                    adapter.onCommentOnLine(line.lineNumber, isRightSide, line.text)
                }
            }
            Button("複製這行", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = line.text
            }
        }
    }

    // MARK: - Shared Row Components

    private func gapRow(_ gap: DiffGap, width: CGFloat, onExpand: @escaping () -> Void) -> some View {
        Button(action: onExpand) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.and.down.text.horizontal")
                    .font(.caption)
                Text("\(gap.label) — 點擊展開")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(width: width, alignment: .leading)
            .background(Color.accentColor.opacity(0.08))
            .overlay(alignment: .top) { Divider() }
            .overlay(alignment: .bottom) { Divider() }
        }
        .buttonStyle(.plain)
    }

    private func unchangedContentBanner(_ doc: DiffDocument) -> some View {
        VStack(spacing: 12) {
            ContentUnavailableView {
                Label("檔案內容沒有文字變更", systemImage: "doc.plaintext")
            } description: {
                Text(changeTypes.contains("rename") ? "這個檔案只有更改路徑或檔名。" : "沒有行內差異可顯示。")
            } actions: {
                Button("檢視完整檔案") { mode = .full }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var fileHeaderThreads: some View {
        if let adapter = threadAdapter, !adapter.fileLevelThreads.isEmpty {
            ForEach(adapter.fileLevelThreads) { thread in
                inlineThreadCard(thread)
            }
        }
    }

    private func inlineThreadCard(_ thread: PRThread, maxWidth: CGFloat? = nil) -> some View {
        let cardWidth = maxWidth ?? min(max(viewportWidth - 24, 280), 660)
        return ThreadView(
            thread: thread,
            showFileBadge: false,
            onReply: { threadAdapter?.onReply(thread) },
            onSetStatus: { status in await threadAdapter?.onSetStatus(thread, status) }
        )
        .font(.body)
        .frame(width: cardWidth, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func threadsForInlineLine(_ line: DiffLine) -> [PRThread] {
        guard let adapter = threadAdapter else { return [] }
        var out: [PRThread] = []
        if let n = line.newNumber { out += adapter.rightThreads(at: n) }
        if let o = line.oldNumber, line.newNumber == nil { out += adapter.leftThreads(at: o) }
        return out
    }

    private func autoExpandedInlineGapIds(_ doc: DiffDocument) -> Set<Int> {
        guard let adapter = threadAdapter, !adapter.threads.isEmpty else { return [] }
        let rightLines = adapter.anchoredRightLines
        let leftLines = adapter.anchoredLeftLines
        var result: Set<Int> = []
        for item in doc.inlineItems(context: 3, expandAll: false) {
            if case let .gap(gap) = item {
                for idx in gap.startIndex..<gap.endIndex {
                    let line = doc.rawLines[idx]
                    if let n = line.newNumber, rightLines.contains(n) { result.insert(gap.id); break }
                    if let o = line.oldNumber, leftLines.contains(o) { result.insert(gap.id); break }
                }
            }
        }
        return result
    }

    private func autoExpandedSplitGapIds(_ doc: DiffDocument) -> Set<Int> {
        guard let adapter = threadAdapter, !adapter.threads.isEmpty else { return [] }
        let rightLines = adapter.anchoredRightLines
        let leftLines = adapter.anchoredLeftLines
        var result: Set<Int> = []
        for item in doc.splitItems(context: 3, expandAll: false) {
            if case let .gap(gap) = item {
                for idx in gap.startIndex..<gap.endIndex {
                    let row = doc.splitRows[idx]
                    if let n = row.right?.newNumber, rightLines.contains(n) { result.insert(gap.id); break }
                    if let o = row.left?.oldNumber, leftLines.contains(o) { result.insert(gap.id); break }
                }
            }
        }
        return result
    }

    private func highlightedCodeText(_ text: String, segments: [DiffWordSegment]?, kind: DiffLine.Kind) -> Text {
        guard !text.isEmpty else { return Text(" ") }
        guard let segments, !segments.isEmpty, kind == .added || kind == .removed else {
            return Text(text)
        }
        var attr = AttributedString()
        let highlightColor: Color = kind == .added ? Theme.diffAddWord : Theme.diffDelWord
        for seg in segments {
            var part = AttributedString(seg.text)
            if seg.isHighlighted {
                part.backgroundColor = highlightColor
            }
            attr.append(part)
        }
        return Text(attr)
    }

    private func lineMarker(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        default: return ""
        }
    }

    private func lineAccentColor(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return Theme.voteApproved
        case .removed: return Theme.voteRejected
        case .gap: return .secondary
        case .context: return .primary
        }
    }

    private func lineBackground(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return Theme.diffAddBG
        case .removed: return Theme.diffDelBG
        default: return .clear
        }
    }

    private func fullFileGutterColor(_ status: FullFileLine.ChangeStatus) -> Color {
        switch status {
        case .added: return Theme.voteApproved
        case .modified: return Theme.voteWaiting
        case .deleted: return Theme.voteRejected
        case .unchanged: return .clear
        }
    }

    private func fullFileRowBackground(_ status: FullFileLine.ChangeStatus) -> Color {
        switch status {
        case .added: return Theme.diffAddBG
        case .modified: return Theme.voteWaiting.opacity(0.10)
        case .deleted: return Theme.diffDelBG
        case .unchanged: return .clear
        }
    }
}

extension DiffViewer where HeaderTrailing == EmptyView {
    init(
        original: String,
        modified: String,
        path: String,
        changeType: String,
        originalPath: String? = nil,
        threadAdapter: DiffThreadAdapter? = nil,
        mode: Binding<DiffDisplayMode>,
        scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil),
        isAnchorTrackingEnabled: Bool = true,
        anchorRestoreTrigger: Int = 0,
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true,
        onTapFileTitle: (() -> Void)? = nil
    ) {
        self.init(
            original: original,
            modified: modified,
            path: path,
            changeType: changeType,
            originalPath: originalPath,
            threadAdapter: threadAdapter,
            mode: mode,
            scrollAnchor: scrollAnchor,
            isAnchorTrackingEnabled: isAnchorTrackingEnabled,
            anchorRestoreTrigger: anchorRestoreTrigger,
            showHeaderBar: showHeaderBar,
            showModePickerInHeader: showModePickerInHeader,
            onTapFileTitle: onTapFileTitle,
            headerTrailing: { EmptyView() }
        )
    }
}
