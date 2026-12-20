import SwiftUI
import AzDevOpsKit

// MARK: - iPad Split-Pane PR Files Workspace

struct PRFilesWorkspaceView: View {
    let model: PullRequestDetailModel
    @Binding var selectedFilePath: String?
    @Binding var diffMode: DiffDisplayMode
    @Binding var isFullScreen: Bool

    @Environment(Session.self) private var session
    @State private var collapsedFolders: Set<String> = []
    @State private var showFileTree = true
    @State private var composer: CommentTarget?

    private var orderedFiles: [ChangeEntry] { model.orderedFiles }
    private var navigator: PRFileNavigator { PRFileNavigator(orderedFiles: orderedFiles, selectedPath: selectedFilePath) }
    private var selectedChange: ChangeEntry? { navigator.selectedChange ?? orderedFiles.first }

    var body: some View {
        HStack(spacing: 0) {
            if showFileTree {
                fileTreeSidebar
                    .frame(width: 248)
                    .background(Color(.secondarySystemBackground).opacity(0.55))

                Divider()
            }

            rightDiffPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            if composer == nil && !isFullScreen {
                keyboardShortcutHooks
            }
        }
        .onAppear { ensureSelection() }
        .onChange(of: orderedFiles.map(\.displayPath)) { _, _ in ensureSelection() }
        .sheet(item: $composer) { target in
            CommentComposer(target: target, pr: model.pr) {
                if let c = session.client { await model.load(c) }
            }
        }
        .fullScreenCover(isPresented: $isFullScreen) {
            PRFullScreenDiffCover(
                model: model,
                selectedFilePath: $selectedFilePath,
                diffMode: $diffMode,
                isPresented: $isFullScreen
            )
        }
    }

    private var fileTreeSidebar: some View {
        VStack(spacing: 0) {
            PRFilesTreeHeader(model: model)
            Divider()
            if model.loadingChanges {
                ProgressView("載入變更中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if orderedFiles.isEmpty {
                ContentUnavailableView("沒有檔案變更", systemImage: "doc")
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        let rows = PRFileTreeBuilder.visibleRows(
                            from: model.fileTreeNodes,
                            collapsedFolders: collapsedFolders,
                            viewedPaths: model.viewedPaths
                        )
                        ForEach(rows) { row in
                            switch row {
                            case let .folder(id, name, depth, fileCount, viewedCount, isCollapsed):
                                PRFolderRow(
                                    name: name,
                                    depth: depth,
                                    fileCount: fileCount,
                                    viewedCount: viewedCount,
                                    isCollapsed: isCollapsed
                                ) {
                                    withAnimation(.snappy(duration: 0.18)) {
                                        if isCollapsed { collapsedFolders.remove(id) }
                                        else { collapsedFolders.insert(id) }
                                    }
                                }
                            case let .file(change, depth):
                                PRTreeFileRow(
                                    change: change,
                                    depth: depth,
                                    isSelected: selectedChange?.displayPath == change.displayPath,
                                    isViewed: model.isViewed(change.displayPath),
                                    commentCount: model.commentCount(for: change),
                                    onSelect: { selectedFilePath = change.displayPath },
                                    onToggleViewed: { model.toggleViewed(change.displayPath) }
                                )
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    @ViewBuilder
    private var rightDiffPane: some View {
        if let change = selectedChange {
            PRFileDiffPane(
                model: model,
                change: change,
                diffMode: $diffMode,
                composer: $composer,
                showHeaderBar: true,
                showModePickerInHeader: true
            ) {
                HStack(spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showFileTree.toggle() }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(showFileTree ? "隱藏檔案樹" : "顯示檔案樹")
                    .help(showFileTree ? "隱藏檔案樹" : "顯示檔案樹")

                    viewedButton(for: change)
                    prevNextControls
                    Button {
                        isFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("全螢幕檢視")
                    .help("全螢幕檢視差異")
                }
            }
            .id("\(model.activeComparison?.id ?? "0")::\(change.displayPath)")
        } else {
            ContentUnavailableView("選一個檔案檢視差異", systemImage: "doc.text.magnifyingglass")
        }
    }

    private func viewedButton(for change: ChangeEntry) -> some View {
        let viewed = model.isViewed(change.displayPath)
        return Button {
            model.toggleViewed(change.displayPath)
        } label: {
            Image(systemName: viewed ? "checkmark.circle.fill" : "circle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(viewed ? .green : .secondary)
        .controlSize(.small)
        .accessibilityLabel(viewed ? "已檢視，點擊取消" : "標記為已檢視")
        .help(viewed ? "已檢視" : "標記為已檢視")
    }

    private var prevNextControls: some View {
        HStack(spacing: 2) {
            Button {
                goPrevious()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!navigator.canGoPrevious)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .accessibilityLabel("上一個檔案")
            .help("上一個檔案 (⌘↑ 或 k)")

            if let pos = navigator.positionLabel {
                Text(pos)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
            }

            Button {
                goNext()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!navigator.canGoNext)
            .keyboardShortcut(.downArrow, modifiers: .command)
            .accessibilityLabel("下一個檔案")
            .help("下一個檔案 (⌘↓ 或 j)")
        }
    }

    private var keyboardShortcutHooks: some View {
        ZStack {
            Button("下一個檔案") { goNext() }
                .keyboardShortcut("j", modifiers: [])
            Button("上一個檔案") { goPrevious() }
                .keyboardShortcut("k", modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func goPrevious() {
        if let prev = navigator.previousPath { selectedFilePath = prev }
    }

    private func goNext() {
        if let next = navigator.nextPath { selectedFilePath = next }
    }

    private func ensureSelection() {
        guard !orderedFiles.isEmpty else {
            selectedFilePath = nil
            return
        }
        if let current = selectedFilePath, orderedFiles.contains(where: { $0.displayPath == current }) {
            return
        }
        selectedFilePath = orderedFiles.first?.displayPath
    }
}

// MARK: - Full-Screen Diff Cover

private struct PRFullScreenDiffCover: View {
    let model: PullRequestDetailModel
    @Binding var selectedFilePath: String?
    @Binding var diffMode: DiffDisplayMode
    @Binding var isPresented: Bool

    @Environment(Session.self) private var session
    @State private var composer: CommentTarget?

    private var orderedFiles: [ChangeEntry] { model.orderedFiles }
    private var navigator: PRFileNavigator { PRFileNavigator(orderedFiles: orderedFiles, selectedPath: selectedFilePath) }
    private var selectedChange: ChangeEntry? { navigator.selectedChange ?? orderedFiles.first }

    var body: some View {
        NavigationStack {
            Group {
                if let change = selectedChange {
                    PRFileDiffPane(
                        model: model,
                        change: change,
                        diffMode: $diffMode,
                        composer: $composer,
                        showHeaderBar: true,
                        showModePickerInHeader: false
                    ) {
                        EmptyView()
                    }
                    .id("\(model.activeComparison?.id ?? "0")::\(change.displayPath)")
                } else {
                    ContentUnavailableView("沒有檔案變更", systemImage: "doc")
                }
            }
            .navigationTitle(selectedChange?.fileName ?? "檔案差異")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        isPresented = false
                    } label: {
                        Label("結束全螢幕", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                }

                ToolbarItem(placement: .principal) {
                    Picker("檢視模式", selection: $diffMode) {
                        ForEach(DiffDisplayMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let change = selectedChange {
                        let viewed = model.isViewed(change.displayPath)
                        Button {
                            model.toggleViewed(change.displayPath)
                        } label: {
                            Label(
                                viewed ? "已檢視" : "標記已檢視",
                                systemImage: viewed ? "checkmark.circle.fill" : "circle"
                            )
                        }
                        .tint(viewed ? .green : .secondary)
                    }

                    if let pos = navigator.positionLabel {
                        Text(pos)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        if let prev = navigator.previousPath { selectedFilePath = prev }
                    } label: {
                        Label("上一個檔案", systemImage: "chevron.up")
                    }
                    .disabled(!navigator.canGoPrevious)
                    .keyboardShortcut(.upArrow, modifiers: .command)

                    Button {
                        if let next = navigator.nextPath { selectedFilePath = next }
                    } label: {
                        Label("下一個檔案", systemImage: "chevron.down")
                    }
                    .disabled(!navigator.canGoNext)
                    .keyboardShortcut(.downArrow, modifiers: .command)
                }
            }
            .background {
                if composer == nil {
                    ZStack {
                        Button("下一個檔案") { if let next = navigator.nextPath { selectedFilePath = next } }
                            .keyboardShortcut("j", modifiers: [])
                        Button("上一個檔案") { if let prev = navigator.previousPath { selectedFilePath = prev } }
                            .keyboardShortcut("k", modifiers: [])
                    }
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .sheet(item: $composer) { target in
            CommentComposer(target: target, pr: model.pr) {
                if let c = session.client { await model.load(c) }
            }
        }
    }
}

// MARK: - iPhone Compact File Tree List + Pushed Diff Screen

struct PRFilesCompactListView: View {
    let model: PullRequestDetailModel
    let onOpenFile: (String) -> Void

    @State private var collapsedFolders: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PRFilesTreeHeader(model: model, compactCardStyle: true)

            if model.loadingChanges {
                ProgressView("載入變更中…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            } else if model.orderedFiles.isEmpty {
                Text("沒有檔案變更")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                let rows = PRFileTreeBuilder.visibleRows(
                    from: model.fileTreeNodes,
                    collapsedFolders: collapsedFolders,
                    viewedPaths: model.viewedPaths
                )
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { row in
                        switch row {
                        case let .folder(id, name, depth, fileCount, viewedCount, isCollapsed):
                            PRFolderRow(
                                name: name,
                                depth: depth,
                                fileCount: fileCount,
                                viewedCount: viewedCount,
                                isCollapsed: isCollapsed
                            ) {
                                withAnimation(.snappy(duration: 0.18)) {
                                    if isCollapsed { collapsedFolders.remove(id) }
                                    else { collapsedFolders.insert(id) }
                                }
                            }
                        case let .file(change, depth):
                            PRTreeFileRow(
                                change: change,
                                depth: depth,
                                isSelected: false,
                                isViewed: model.isViewed(change.displayPath),
                                commentCount: model.commentCount(for: change),
                                showChevron: true,
                                onSelect: { onOpenFile(change.displayPath) },
                                onToggleViewed: { model.toggleViewed(change.displayPath) }
                            )
                        }
                    }
                }
            }
        }
    }
}

struct PRFileDiffScreen: View {
    let model: PullRequestDetailModel
    let initialPath: String
    @Binding var diffMode: DiffDisplayMode

    @Environment(Session.self) private var session
    @State private var currentPath: String
    @State private var composer: CommentTarget?

    init(model: PullRequestDetailModel, initialPath: String, diffMode: Binding<DiffDisplayMode>) {
        self.model = model
        self.initialPath = initialPath
        self._diffMode = diffMode
        _currentPath = State(initialValue: initialPath)
    }

    private var orderedFiles: [ChangeEntry] { model.orderedFiles }
    private var navigator: PRFileNavigator { PRFileNavigator(orderedFiles: orderedFiles, selectedPath: currentPath) }
    private var currentChange: ChangeEntry? { navigator.selectedChange ?? orderedFiles.first }

    var body: some View {
        Group {
            if let change = currentChange {
                PRFileDiffPane(
                    model: model,
                    change: change,
                    diffMode: $diffMode,
                    composer: $composer,
                    showHeaderBar: true,
                    showModePickerInHeader: true
                ) {
                    EmptyView()
                }
                .id("\(model.activeComparison?.id ?? "0")::\(change.displayPath)")
            } else {
                ContentUnavailableView("找不到檔案", systemImage: "doc")
            }
        }
        .navigationTitle(currentChange?.fileName ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let change = currentChange {
                    let viewed = model.isViewed(change.displayPath)
                    Button {
                        model.toggleViewed(change.displayPath)
                    } label: {
                        Image(systemName: viewed ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(viewed ? .green : .secondary)
                    }
                    .accessibilityLabel(viewed ? "已檢視" : "標記已檢視")
                }

                Button {
                    if let prev = navigator.previousPath { currentPath = prev }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(!navigator.canGoPrevious)
                .accessibilityLabel("上一個檔案")

                Button {
                    if let next = navigator.nextPath { currentPath = next }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(!navigator.canGoNext)
                .accessibilityLabel("下一個檔案")
            }
        }
        .sheet(item: $composer) { target in
            CommentComposer(target: target, pr: model.pr) {
                if let c = session.client { await model.load(c) }
            }
        }
    }
}

// MARK: - Shared Async File Diff Pane

private struct PRFileDiffPane<HeaderTrailing: View>: View {
    let model: PullRequestDetailModel
    let change: ChangeEntry
    @Binding var diffMode: DiffDisplayMode
    @Binding var composer: CommentTarget?
    var showHeaderBar: Bool = true
    var showModePickerInHeader: Bool = true
    @ViewBuilder var headerTrailing: () -> HeaderTrailing

    @Environment(Session.self) private var session
    @State private var contents: Loadable<PullRequestDetailModel.CachedFilePair> = .loading

    var body: some View {
        Group {
            switch contents {
            case .loading:
                ProgressView("載入檔案內容…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ErrorBanner(error: error) {
                    Task { await load(force: true) }
                }
            case let .loaded(pair):
                DiffViewer(
                    original: pair.original,
                    modified: pair.modified,
                    path: change.displayPath,
                    changeType: change.changeType,
                    originalPath: change.originalPath,
                    threadAdapter: threadAdapter,
                    mode: $diffMode,
                    showHeaderBar: showHeaderBar,
                    showModePickerInHeader: showModePickerInHeader,
                    headerTrailing: headerTrailing
                )
            }
        }
        .task(id: "\(model.activeComparison?.id ?? "0")::\(change.displayPath)") {
            await load(force: false)
        }
    }

    private var threadAdapter: DiffThreadAdapter {
        DiffThreadAdapter(
            threads: model.threads(for: change),
            onReply: { thread in
                composer = .reply(thread: thread.id, parent: thread.comments.first?.id ?? 0)
            },
            onCommentOnLine: { line, rightSide in
                let targetPath = rightSide ? change.displayPath : (change.originalPath ?? change.displayPath)
                composer = .fileLine(path: targetPath, line: line, rightSide: rightSide)
            },
            onSetStatus: { thread, status in
                guard let client = session.client else { return }
                await model.perform(client) {
                    try await client.setThreadStatus(model.pr, thread: thread.id, status: status)
                }
            }
        )
    }

    private func load(force: Bool) async {
        if !force, let cached = model.cachedFileContents(for: change) {
            contents = .loaded(cached)
            return
        }
        guard let client = session.client else { return }
        contents = .loading
        do {
            let pair = try await model.loadFileContents(for: change, client: client)
            if !Task.isCancelled {
                contents = .loaded(pair)
            }
        } catch {
            if !(error is CancellationError) {
                contents = .failed(error)
            }
        }
    }
}

// MARK: - File Tree Header & Rows

private struct PRFilesTreeHeader: View {
    let model: PullRequestDetailModel
    var compactCardStyle: Bool = false
    @Environment(Session.self) private var session

    var body: some View {
        let total = model.orderedFiles.count
        let viewed = model.viewedFileCount
        let options = model.comparisonOptions
        let latestId = model.latestIteration?.id ?? 0

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("已檢視 \(viewed) / \(total)", systemImage: viewed == total && total > 0 ? "checkmark.circle.fill" : "checklist")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(viewed == total && total > 0 ? .green : .secondary)
                    .monospacedDigit()

                Spacer(minLength: 4)

                if options.count >= 2, let active = model.activeComparison {
                    Menu {
                        ForEach(options) { opt in
                            Button {
                                guard let client = session.client else { return }
                                Task { await model.selectComparison(opt, client: client) }
                            } label: {
                                if opt == active {
                                    Label(opt.label(latestId: latestId), systemImage: "checkmark")
                                } else {
                                    Text(opt.label(latestId: latestId))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2)
                            Text(active.shortLabel(latestId: latestId))
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.fill.tertiary, in: .capsule)
                    }
                    .accessibilityLabel("選擇比較版本")
                }
            }

            if total > 0 {
                ProgressView(value: Double(viewed), total: Double(total))
                    .tint(viewed == total ? .green : .accentColor)
            }
        }
        .padding(compactCardStyle ? 12 : 10)
        .background(compactCardStyle ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 14))
    }
}

private struct PRFolderRow: View {
    let name: String
    let depth: Int
    let fileCount: Int
    let viewedCount: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Image(systemName: isCollapsed ? "folder.fill" : "folder.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(viewedCount)/\(fileCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(viewedCount == fileCount && fileCount > 0 ? Color.green : Color(.tertiaryLabel))
            }
            .padding(.leading, CGFloat(depth) * 14 + 6)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct PRTreeFileRow: View {
    let change: ChangeEntry
    let depth: Int
    let isSelected: Bool
    let isViewed: Bool
    let commentCount: Int
    var showChevron: Bool = false
    let onSelect: () -> Void
    let onToggleViewed: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleViewed) {
                Image(systemName: isViewed ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline)
                    .foregroundStyle(isViewed ? Color.green : Color(.tertiaryLabel))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isViewed ? "取消已檢視 \(change.fileName)" : "標記已檢視 \(change.fileName)")

            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Text(change.changeBadge)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(badgeTint)
                        .frame(width: 18, height: 18)
                        .background(badgeTint.opacity(0.15), in: .rect(cornerRadius: 4))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(change.fileName)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isViewed && !isSelected ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if change.isRename, let original = change.originalPath {
                            Text("← \(original.split(separator: "/").last.map(String.init) ?? original)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    if commentCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left.fill")
                                .font(.system(size: 9))
                            Text("\(commentCount)")
                                .font(.caption2.monospacedDigit())
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.fill.tertiary, in: .capsule)
                    }

                    if showChevron {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, CGFloat(depth) * 14 + 8)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(
            isSelected
                ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                : (showChevron ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear)),
            in: .rect(cornerRadius: 10)
        )
    }

    private var badgeTint: Color {
        if change.isAdd { return .green }
        if change.isDelete { return .red }
        if change.isRename { return .purple }
        return .orange
    }
}

extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        switch self { case let .some(v): try await f(v); case .none: nil }
    }
}
