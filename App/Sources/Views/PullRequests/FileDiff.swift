import SwiftUI
import AzDevOpsKit

// MARK: - iPad Single-Sidebar PR Files Workspace (Diff-Only Content Column)

struct PRFilesWorkspaceView: View {
    let model: PullRequestDetailModel
    @Binding var selectedFilePath: String?
    @Binding var diffMode: DiffDisplayMode
    @Binding var isFullScreen: Bool
    @Binding var scrollAnchors: [String: DiffScrollAnchor]

    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var sidebarState: PRSidebarFilesState?
    @State private var showFileMenu = false
    @State private var composer: CommentTarget?
    @State private var showSubmitReview = false
    @State private var fullScreenExitCount = 0

    private var orderedFiles: [ChangeEntry] { model.orderedFiles }
    private var navigator: PRFileNavigator { PRFileNavigator(orderedFiles: orderedFiles, selectedPath: selectedFilePath) }
    private var selectedChange: ChangeEntry? { navigator.selectedChange ?? orderedFiles.first }

    var body: some View {
        rightDiffPane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if composer == nil && !isFullScreen {
                    keyboardShortcutHooks
                }
            }
            .onAppear {
                ensureSelection()
                publishSidebarTree()
            }
            .onDisappear {
                router.clearSidebarFileTreeIfPR(model.pr.id)
            }
            .onChange(of: orderedFiles.map(\.displayPath)) { _, _ in
                ensureSelection()
                sidebarState?.selectedFilePath = selectedFilePath
            }
            .onChange(of: selectedFilePath) { _, newValue in
                if sidebarState?.selectedFilePath != newValue {
                    sidebarState?.selectedFilePath = newValue
                }
            }
            .onChange(of: sidebarState?.selectedFilePath) { _, newValue in
                if let newValue, newValue != selectedFilePath {
                    selectedFilePath = newValue
                }
            }
            .sheet(item: $composer) { target in
                CommentComposer(target: target, pr: model.pr) {
                    if let c = session.client { await model.load(c) }
                }
            }
            .sheet(isPresented: $showSubmitReview) {
                SubmitReviewSheet(model: model)
            }
            .popover(isPresented: $showFileMenu) {
                PRFilesMenuPopover(
                    model: model,
                    selectedFilePath: selectedChange?.displayPath,
                    onSelect: { path in
                        selectedFilePath = path
                        showFileMenu = false
                    },
                    onDismiss: { showFileMenu = false }
                )
            }
            .fullScreenCover(isPresented: $isFullScreen, onDismiss: {
                fullScreenExitCount += 1
            }) {
                PRFullScreenDiffCover(
                    model: model,
                    selectedFilePath: $selectedFilePath,
                    diffMode: $diffMode,
                    isPresented: $isFullScreen,
                    scrollAnchors: $scrollAnchors
                )
            }
    }

    private func publishSidebarTree() {
        let state = PRSidebarFilesState(
            ownerSelection: router.selection,
            prId: model.pr.id,
            prTitle: model.pr.title,
            model: model,
            selectedFilePath: selectedFilePath ?? orderedFiles.first?.displayPath
        )
        sidebarState = state
        router.sidebarFileTree = .pullRequest(state)
    }

    @ViewBuilder
    private var rightDiffPane: some View {
        if let change = selectedChange {
            PRFileDiffPane(
                model: model,
                change: change,
                diffMode: $diffMode,
                composer: $composer,
                scrollAnchor: anchorBinding(for: change.displayPath),
                isAnchorTrackingEnabled: !isFullScreen,
                anchorRestoreTrigger: fullScreenExitCount,
                showHeaderBar: true,
                showModePickerInHeader: true,
                onTapFileTitle: orderedFiles.isEmpty ? nil : { showFileMenu = true }
            ) {
                HStack(spacing: 4) {
                    viewedButton(for: change)
                    prevNextControls
                    if model.pr.status == "active" {
                        Button {
                            showSubmitReview = true
                        } label: {
                            Label("送出審查", systemImage: "checkmark.seal")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("送出審查")
                    }
                    Button {
                        isFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 10))
                    .accessibilityLabel("全螢幕檢視")
                    .help("全螢幕檢視差異")
                }
            }
            .id(model.diffIdentity(for: change))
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
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(viewed ? Theme.voteApproved : .secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background((viewed ? Theme.voteApproved.opacity(0.14) : Color(.tertiarySystemFill)), in: .rect(cornerRadius: 10))
        .accessibilityLabel(viewed ? "已檢視，點擊取消" : "標記為已檢視")
        .help(viewed ? "已檢視" : "標記為已檢視")
    }

    private var prevNextControls: some View {
        HStack(spacing: 4) {
            Button {
                goPrevious()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            .opacity(navigator.canGoPrevious ? 1 : 0.4)
            .disabled(!navigator.canGoPrevious)
            .keyboardShortcut(.upArrow, modifiers: .command)
            .accessibilityLabel("上一個檔案")
            .help("上一個檔案 (⌘↑ 或 k)")

            if let pos = navigator.positionLabel {
                Text(pos)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .accessibilityLabel(navigator.positionAccessibilityLabel ?? pos)
            }

            Button {
                goNext()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            .opacity(navigator.canGoNext ? 1 : 0.4)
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

    private func anchorBinding(for path: String) -> Binding<DiffScrollAnchor?> {
        Binding(
            get: { scrollAnchors[path] },
            set: { scrollAnchors[path] = $0 }
        )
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

struct PRFullScreenDiffCover: View {
    let model: PullRequestDetailModel
    @Binding var selectedFilePath: String?
    @Binding var diffMode: DiffDisplayMode
    @Binding var isPresented: Bool
    @Binding var scrollAnchors: [String: DiffScrollAnchor]

    @Environment(Session.self) private var session
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var composer: CommentTarget?
    @State private var showSubmitReview = false
    @State private var showFileMenu = false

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
                        scrollAnchor: Binding(
                            get: { scrollAnchors[change.displayPath] },
                            set: { scrollAnchors[change.displayPath] = $0 }
                        ),
                        showHeaderBar: true,
                        showModePickerInHeader: horizontalSizeClass == .compact,
                        onTapFileTitle: orderedFiles.isEmpty ? nil : { showFileMenu = true }
                    ) {
                        EmptyView()
                    }
                    .id(model.diffIdentity(for: change))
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

                if horizontalSizeClass == .regular {
                    ToolbarItem(placement: .principal) {
                        DiffModePicker(mode: $diffMode)
                            .frame(maxWidth: 260)
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.pr.status == "active" {
                        Button {
                            showSubmitReview = true
                        } label: {
                            Label("送出審查", systemImage: "checkmark.seal")
                        }
                    }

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
                        .tint(viewed ? Theme.voteApproved : .secondary)
                    }

                    if let pos = navigator.positionLabel {
                        Text(pos)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(navigator.positionAccessibilityLabel ?? pos)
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
        .sheet(isPresented: $showSubmitReview) {
            SubmitReviewSheet(model: model)
        }
        .popover(isPresented: $showFileMenu) {
            PRFilesMenuPopover(
                model: model,
                selectedFilePath: selectedChange?.displayPath,
                onSelect: { path in
                    selectedFilePath = path
                    showFileMenu = false
                },
                onDismiss: { showFileMenu = false }
            )
        }
    }
}

// MARK: - Temporary File Menu Popover (Narrow Windows / Full-Screen / Compact)

struct PRFilesMenuPopover: View {
    let model: PullRequestDetailModel
    let selectedFilePath: String?
    let onSelect: (String) -> Void
    let onDismiss: () -> Void
    @State private var collapsedFolders: Set<String> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PRFilesTreeHeader(model: model)
                Divider()
                if model.loadingChanges {
                    ProgressView("載入變更中…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.orderedFiles.isEmpty {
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
                                    ChangeFileRow(
                                        change: change,
                                        showFullPath: false,
                                        depth: depth,
                                        isSelected: selectedFilePath == change.displayPath,
                                        isViewed: model.isViewed(change.displayPath),
                                        commentCount: model.commentCount(for: change),
                                        onToggleViewed: { model.toggleViewed(change.displayPath) },
                                        onSelect: { onSelect(change.displayPath) }
                                    )
                                }
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .navigationTitle("切換檔案（\(model.orderedFiles.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { onDismiss() }
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 520)
        .presentationDetents([.medium, .large])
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
                            ChangeFileRow(
                                change: change,
                                showFullPath: false,
                                depth: depth,
                                isSelected: false,
                                isViewed: model.isViewed(change.displayPath),
                                commentCount: model.commentCount(for: change),
                                showChevron: true,
                                onToggleViewed: { model.toggleViewed(change.displayPath) },
                                onSelect: { onOpenFile(change.displayPath) }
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
    @Binding var scrollAnchors: [String: DiffScrollAnchor]

    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var currentPath: String
    @State private var composer: CommentTarget?
    @State private var showSubmitReview = false
    @State private var showFileMenu = false
    @State private var isFullScreen = false
    @State private var fullScreenExitCount = 0

    init(
        model: PullRequestDetailModel,
        initialPath: String,
        diffMode: Binding<DiffDisplayMode>,
        scrollAnchors: Binding<[String: DiffScrollAnchor]> = .constant([:])
    ) {
        self.model = model
        self.initialPath = initialPath
        self._diffMode = diffMode
        self._scrollAnchors = scrollAnchors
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
                    scrollAnchor: Binding(
                        get: { scrollAnchors[change.displayPath] },
                        set: { scrollAnchors[change.displayPath] = $0 }
                    ),
                    isAnchorTrackingEnabled: !isFullScreen,
                    anchorRestoreTrigger: fullScreenExitCount,
                    showHeaderBar: true,
                    showModePickerInHeader: true,
                    onTapFileTitle: orderedFiles.isEmpty ? nil : { showFileMenu = true }
                ) {
                    EmptyView()
                }
                .id(model.diffIdentity(for: change))
            } else {
                ContentUnavailableView("找不到檔案", systemImage: "doc")
            }
        }
        .navigationTitle(currentChange?.fileName ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isFullScreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("全螢幕檢視")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            compactBottomBar
        }
        .onAppear { router.enterDiffReader() }
        .onDisappear { router.exitDiffReader() }
        .sheet(item: $composer) { target in
            CommentComposer(target: target, pr: model.pr) {
                if let c = session.client { await model.load(c) }
            }
        }
        .sheet(isPresented: $showSubmitReview) {
            SubmitReviewSheet(model: model)
        }
        .sheet(isPresented: $showFileMenu) {
            PRFilesMenuPopover(
                model: model,
                selectedFilePath: currentChange?.displayPath,
                onSelect: { path in
                    currentPath = path
                    showFileMenu = false
                },
                onDismiss: { showFileMenu = false }
            )
        }
        .fullScreenCover(isPresented: $isFullScreen, onDismiss: {
            fullScreenExitCount += 1
        }) {
            PRFullScreenDiffCover(
                model: model,
                selectedFilePath: Binding(
                    get: { currentPath },
                    set: { if let v = $0 { currentPath = v } }
                ),
                diffMode: $diffMode,
                isPresented: $isFullScreen,
                scrollAnchors: $scrollAnchors
            )
        }
    }

    private var compactBottomBar: some View {
        HStack(spacing: 4) {
            Button {
                if let prev = navigator.previousPath { currentPath = prev }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(navigator.canGoPrevious ? 1 : 0.35)
            .disabled(!navigator.canGoPrevious)
            .accessibilityLabel("上一個檔案")

            if let pos = navigator.positionLabel {
                Button {
                    showFileMenu = true
                } label: {
                    Text(pos)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(navigator.positionAccessibilityLabel ?? pos)，點擊開啟檔案選單")
            }

            Button {
                if let next = navigator.nextPath { currentPath = next }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(navigator.canGoNext ? 1 : 0.35)
            .disabled(!navigator.canGoNext)
            .accessibilityLabel("下一個檔案")

            if let change = currentChange {
                let viewed = model.isViewed(change.displayPath)
                Button {
                    model.toggleViewed(change.displayPath)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewed ? "checkmark.circle.fill" : "circle")
                        Text("已檢視")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(viewed ? Theme.voteApproved : .secondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(viewed ? "已檢視，點擊取消" : "標記為已檢視")
            }

            Spacer(minLength: 4)

            if model.pr.status == "active" {
                Button {
                    showSubmitReview = true
                } label: {
                    Label("送出審查", systemImage: "checkmark.seal")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityLabel("送出審查")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Shared Async File Diff Pane

private struct PRFileDiffPane<HeaderTrailing: View>: View {
    let model: PullRequestDetailModel
    let change: ChangeEntry
    @Binding var diffMode: DiffDisplayMode
    @Binding var composer: CommentTarget?
    var scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil)
    var isAnchorTrackingEnabled: Bool = true
    var anchorRestoreTrigger: Int = 0
    var showHeaderBar: Bool = true
    var showModePickerInHeader: Bool = true
    var onTapFileTitle: (() -> Void)? = nil
    @ViewBuilder var headerTrailing: () -> HeaderTrailing

    @Environment(Session.self) private var session
    @State private var contents: Loadable<PullRequestDetailModel.CachedFileContent> = .loading

    var body: some View {
        VStack(spacing: 0) {
            if !model.isLatestAllChangesComparison {
                olderComparisonBanner
                Divider()
            }
            Group {
                switch contents {
                case .loading:
                    ProgressView("載入檔案內容…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case let .failed(error):
                    ErrorBanner(error: error) {
                        Task { await load(force: true) }
                    }
                case let .loaded(.unavailable(reason)):
                    unavailableView(reason)
                case let .loaded(.text(original, modified)):
                    DiffViewer(
                        original: original,
                        modified: modified,
                        path: change.displayPath,
                        changeType: change.changeType,
                        originalPath: change.originalPath,
                        threadAdapter: threadAdapter,
                        mode: $diffMode,
                        scrollAnchor: scrollAnchor,
                        isAnchorTrackingEnabled: isAnchorTrackingEnabled,
                        anchorRestoreTrigger: anchorRestoreTrigger,
                        showHeaderBar: showHeaderBar,
                        showModePickerInHeader: showModePickerInHeader,
                        onTapFileTitle: onTapFileTitle,
                        headerTrailing: headerTrailing
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: model.diffIdentity(for: change)) {
            await load(force: false)
        }
    }

    private func unavailableView(_ reason: TextFileCheck.UnavailabilityReason) -> some View {
        VStack(spacing: 0) {
            if showHeaderBar {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(change.fileName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(change.displayPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    headerTrailing()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
                Divider()
            }

            let title: String = switch reason {
            case .tooLarge: "檔案超過 300 KB"
            case .binary: "無法預覽二進位檔"
            }
            let formattedSize = ByteCountFormatter.string(fromByteCount: reason.byteSize, countStyle: .file)
            let descriptionText: String = switch reason {
            case .tooLarge: "檔案大小 \(formattedSize)，無法顯示文字差異。"
            case .binary: "二進位檔（\(formattedSize)），無法顯示文字差異。"
            }

            ContentUnavailableView {
                Label(title, systemImage: "doc")
            } description: {
                Text(descriptionText)
            } actions: {
                if let client = session.client {
                    Link("在瀏覽器開啟", destination: model.fileWebURL(for: change, base: client.base))
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var olderComparisonBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(Theme.voteWaiting)
            Text("舊版本比較不顯示行內留言")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("切換回全部變更") {
                guard let client = session.client else { return }
                Task { await model.switchToLatestAllChanges(client: client) }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.voteWaiting.opacity(0.1))
    }

    private var threadAdapter: DiffThreadAdapter? {
        guard model.isLatestAllChangesComparison else { return nil }
        return DiffThreadAdapter(
            threads: model.inlineThreads(for: change),
            onReply: { thread in
                composer = .reply(thread: thread.id, parent: thread.comments.first?.id ?? 0)
            },
            onCommentOnLine: { line, rightSide, lineText in
                let targetPath = rightSide ? change.displayPath : (change.originalPath ?? change.displayPath)
                composer = .fileLine(path: targetPath, line: line, rightSide: rightSide, lineText: lineText)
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

struct PRFilesTreeHeader: View {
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
                    .foregroundStyle(viewed == total && total > 0 ? Theme.voteApproved : .secondary)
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
                    .tint(viewed == total ? Theme.voteApproved : .accentColor)
            }
        }
        .padding(compactCardStyle ? 12 : 10)
        .background(compactCardStyle ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 14))
    }
}

struct PRFolderRow: View {
    let name: String
    let depth: Int
    var indentStep: CGFloat = 14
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
                    .foregroundStyle(viewedCount == fileCount && fileCount > 0 ? Theme.voteApproved : Color(.tertiaryLabel))
            }
            .padding(.leading, CGFloat(depth) * indentStep + 6)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        switch self { case let .some(v): try await f(v); case .none: nil }
    }
}
