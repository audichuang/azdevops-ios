import SwiftUI
import AzDevOpsKit

struct CommitList: View {
    let browser: CodeBrowser
    let ref: GitRef
    @State private var history = CommitHistory()
    @State private var search = ""

    var body: some View {
        List {
            Section {
                let matches = history.commits.filter { $0.matches(search) }
                ForEach(matches) { commit in
                    NavigationLink(value: CodeRoute.commit(commit.id)) {
                        HStack(alignment: .top, spacing: 12) {
                            Avatar(identity: commit.authorIdentity, size: 32)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(commit.subject).font(.headline).lineLimit(2)
                                HStack {
                                    Text(commit.authorIdentity.displayName).lineLimit(1)
                                    if let date = commit.author?.date { Text(date.relative) }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                Text(commit.id.prefix(8)).font(.caption.monospaced()).foregroundStyle(.tint)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
                if matches.isEmpty && !history.loading && history.error == nil {
                    Text(search.isEmpty ? "沒有提交紀錄" : "已載入的提交中沒有符合的結果").foregroundStyle(.secondary)
                }
            } header: {
                Label(ref.shortName, systemImage: ref.isTag ? "tag" : "arrow.triangle.branch").textCase(nil)
            }
            if history.loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if let error = history.error {
                ErrorBanner(error: error) { Task { await load(reset: !history.hasMore) } }
            } else if history.hasMore {
                Button("載入更多提交") { Task { await load() } }
            }
        }
        .navigationTitle("提交紀錄")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜尋已載入的訊息或作者")
        .task { if history.commits.isEmpty { await load() } }
        .refreshable { await load(reset: true) }
    }

    private func load(reset: Bool = false) async {
        await history.load(browser.client, repository: browser.repo.id, ref: ref, reset: reset)
    }
}

struct CommitDetail: View {
    let browser: CodeBrowser
    let id: String
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var state: Loadable<(GitCommit, [ChangeEntry])> = .loading
    @Environment(Session.self) private var session
    @State private var source: BranchSource?
    @State private var pullRequestSource: GitRef?
    @State private var pendingPR: GitRef?
    @State private var pullRequestOutcome: CreatePullRequestSheet.Outcome?
    @State private var selectedChange: ChangeEntry?
    @State private var diffMode: DiffDisplayMode = PRLaunchConfig.current.diffMode ?? .inline
    @State private var sidebarState: CommitSidebarFilesState?
    @State private var showFileMenu = false
    @State private var isFullScreen = false
    @State private var scrollAnchors: [String: DiffScrollAnchor] = [:]
    @State private var fullScreenExitCount = 0

    private var isRegular: Bool { horizontalSizeClass == .regular }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ErrorBanner(error: error) { Task { await load() } }
            case let .loaded((commit, changes)):
                if isRegular {
                    regularWorkspace(commit: commit, changes: changes)
                } else {
                    compactLayout(commit: commit, changes: changes)
                }
            }
        }
        .navigationTitle("提交 \(id.prefix(8))")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await load() }
        .onDisappear { router.clearSidebarFileTreeIfCommit(id) }
        .onChange(of: selectedChange) { _, newValue in
            if sidebarState?.selectedChange != newValue {
                sidebarState?.selectedChange = newValue
            }
        }
        .onChange(of: sidebarState?.selectedChange) { _, newValue in
            if let newValue, newValue != selectedChange {
                selectedChange = newValue
            }
        }
        .sheet(item: $source, onDismiss: { pullRequestSource = pendingPR; pendingPR = nil }) { source in
            CreateBranch(browser: browser, source: source) { pendingPR = $0 }
        }
        .sheet(item: $pullRequestSource, onDismiss: {
            guard let outcome = pullRequestOutcome else { return }
            pullRequestOutcome = nil
            switch outcome {
            case let .created(pr):
                session.pullRequestsRefreshToken += 1
                router.requestOpenPullRequest(pr, isRegular: isRegular)
            case let .existing(pr):
                router.openPullRequest(pr, isRegular: isRegular)
            }
        }) { branch in
            CreatePullRequestSheet(browser: browser, sourceBranch: branch) { outcome in pullRequestOutcome = outcome }
        }
    }

    // MARK: - iPhone Compact Layout

    private func compactLayout(commit: GitCommit, changes: [ChangeEntry]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(commit.comment ?? commit.subject).font(.headline).textSelection(.enabled)
                HStack(spacing: 10) {
                    Avatar(identity: commit.authorIdentity, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(commit.authorIdentity.displayName).font(.subheadline.weight(.semibold))
                        if let date = commit.author?.date {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text(id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                ForEach(commit.parents ?? [], id: \.self) { parent in
                    NavigationLink(value: CodeRoute.commit(parent)) {
                        Label("父提交 \(parent.prefix(8))", systemImage: "arrow.turn.up.left")
                    }
                }
                Button("從此提交建立分支", systemImage: "arrow.triangle.branch") { source = BranchSource(commit: commit) }
                    .buttonStyle(.bordered)
                Divider()
                Text("變更的檔案（\(changes.count)）").font(.headline)
                if changes.isEmpty {
                    Text("沒有檔案變更").foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(changes, id: \.self) { change in
                            NavigationLink(value: CodeRoute.diff(change)) {
                                ChangeFileRow(change: change, showFullPath: true, showChevron: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
    }

    // MARK: - iPad Regular Single-Sidebar Workspace (Diff-Only Content Column)

    private func regularWorkspace(commit: GitCommit, changes: [ChangeEntry]) -> some View {
        let activeChange = selectedChange.flatMap { sel in changes.first { $0 == sel } } ?? changes.first
        let activeIndex = activeChange.flatMap { changes.firstIndex(of: $0) }

        return VStack(spacing: 0) {
            compactCommitHeader(commit: commit)
            Divider()
            Group {
                if let activeChange {
                    CommitDiffPane(
                        browser: browser,
                        change: activeChange,
                        diffMode: $diffMode,
                        scrollAnchor: Binding(
                            get: { scrollAnchors[activeChange.displayPath] },
                            set: { scrollAnchors[activeChange.displayPath] = $0 }
                        ),
                        isAnchorTrackingEnabled: !isFullScreen,
                        anchorRestoreTrigger: fullScreenExitCount,
                        onTapFileTitle: changes.isEmpty ? nil : { showFileMenu = true }
                    ) {
                        HStack(spacing: 4) {
                            prevNextControls(changes: changes, activeIndex: activeIndex)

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
                    .id("\(id)::\(activeChange.displayPath)::\(activeChange.changeType)")
                } else {
                    ContentUnavailableView("沒有檔案變更", systemImage: "doc")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { publishSidebarFiles(commit: commit, changes: changes, active: activeChange) }
        .popover(isPresented: $showFileMenu) {
            CommitFilesMenuPopover(
                commit: commit,
                changes: changes,
                selectedChange: activeChange,
                onSelect: { change in
                    selectedChange = change
                    showFileMenu = false
                },
                onDismiss: { showFileMenu = false }
            )
        }
        .fullScreenCover(isPresented: $isFullScreen, onDismiss: {
            fullScreenExitCount += 1
        }) {
            CommitFullScreenDiffCover(
                browser: browser,
                commitId: id,
                commit: commit,
                changes: changes,
                selectedChange: $selectedChange,
                diffMode: $diffMode,
                isPresented: $isFullScreen,
                scrollAnchors: $scrollAnchors
            )
        }
    }

    private func publishSidebarFiles(commit: GitCommit, changes: [ChangeEntry], active: ChangeEntry?) {
        let state = CommitSidebarFilesState(
            ownerSelection: router.selection,
            commitId: id,
            commitSubject: commit.subject,
            fullComment: commit.comment,
            changes: changes,
            selectedChange: active
        )
        sidebarState = state
        router.sidebarFileTree = .commit(state)
    }

    private func compactCommitHeader(commit: GitCommit) -> some View {
        HStack(spacing: 12) {
            Avatar(identity: commit.authorIdentity, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(commit.subject)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(commit.authorIdentity.displayName)
                    if let date = commit.author?.date {
                        Text("·")
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                    Text("·")
                    Text(id.prefix(8)).monospaced()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let parents = commit.parents, !parents.isEmpty {
                if parents.count == 1, let parent = parents.first {
                    NavigationLink(value: CodeRoute.commit(parent)) {
                        Label("父提交 \(parent.prefix(7))", systemImage: "arrow.turn.up.left")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Menu {
                        ForEach(parents, id: \.self) { parent in
                            NavigationLink(value: CodeRoute.commit(parent)) {
                                Label("父提交 \(parent.prefix(8))", systemImage: "arrow.turn.up.left")
                            }
                        }
                    } label: {
                        Label("父提交", systemImage: "arrow.turn.up.left")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            Button {
                source = BranchSource(commit: commit)
            } label: {
                Label("建立分支", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func prevNextControls(changes: [ChangeEntry], activeIndex: Int?) -> some View {
        let canPrev = (activeIndex ?? 0) > 0
        let canNext = activeIndex.map { $0 + 1 < changes.count } ?? false

        return HStack(spacing: 4) {
            Button {
                if let idx = activeIndex, idx > 0 { selectedChange = changes[idx - 1] }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            .opacity(canPrev ? 1 : 0.4)
            .disabled(!canPrev)
            .accessibilityLabel("上一個檔案")

            if let idx = activeIndex, !changes.isEmpty {
                Text("\(idx + 1)/\(changes.count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .accessibilityLabel("第 \(idx + 1) 個，共 \(changes.count) 個")
            }

            Button {
                if let idx = activeIndex, idx + 1 < changes.count { selectedChange = changes[idx + 1] }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(.fill.tertiary, in: .rect(cornerRadius: 10))
            .opacity(canNext ? 1 : 0.4)
            .disabled(!canNext)
            .accessibilityLabel("下一個檔案")
        }
    }

    private func load() async {
        do {
            async let detail = browser.client.commit(repository: browser.repo.id, id: id)
            async let files = browser.client.commitChanges(repository: browser.repo.id, id: id)
            let result = try await (detail, files)
            if !Task.isCancelled {
                state = .loaded(result)
                if selectedChange == nil || !result.1.contains(where: { $0 == selectedChange }) {
                    selectedChange = result.1.first
                }
                if isRegular {
                    publishSidebarFiles(commit: result.0, changes: result.1, active: selectedChange)
                }
            }
        } catch {
            if !Task.isCancelled { state = .failed(error) }
        }
    }
}

private struct CommitFilesMenuPopover: View {
    let commit: GitCommit
    let changes: [ChangeEntry]
    let selectedChange: ChangeEntry?
    let onSelect: (ChangeEntry) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let fullComment = commit.comment, fullComment.contains("\n") {
                        Text(fullComment)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        Divider().padding(.bottom, 4)
                    }
                    ForEach(changes, id: \.self) { change in
                        ChangeFileRow(
                            change: change,
                            showFullPath: true,
                            isSelected: selectedChange == change,
                            onSelect: { onSelect(change) }
                        )
                    }
                }
                .padding(8)
            }
            .navigationTitle("變更的檔案（\(changes.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉") { onDismiss() }
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 340, idealHeight: 480)
        .presentationDetents([.medium, .large])
    }
}

private struct CommitFullScreenDiffCover: View {
    let browser: CodeBrowser
    let commitId: String
    let commit: GitCommit
    let changes: [ChangeEntry]
    @Binding var selectedChange: ChangeEntry?
    @Binding var diffMode: DiffDisplayMode
    @Binding var isPresented: Bool
    @Binding var scrollAnchors: [String: DiffScrollAnchor]
    @State private var showFileMenu = false

    private var activeChange: ChangeEntry? {
        selectedChange.flatMap { sel in changes.first { $0 == sel } } ?? changes.first
    }

    private var activeIndex: Int? {
        activeChange.flatMap { changes.firstIndex(of: $0) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let activeChange {
                    CommitDiffPane(
                        browser: browser,
                        change: activeChange,
                        diffMode: $diffMode,
                        scrollAnchor: Binding(
                            get: { scrollAnchors[activeChange.displayPath] },
                            set: { scrollAnchors[activeChange.displayPath] = $0 }
                        ),
                        showHeaderBar: true,
                        showModePickerInHeader: false,
                        onTapFileTitle: changes.isEmpty ? nil : { showFileMenu = true }
                    )
                    .id("\(commitId)::\(activeChange.displayPath)::\(activeChange.changeType)")
                } else {
                    ContentUnavailableView("沒有檔案變更", systemImage: "doc")
                }
            }
            .popover(isPresented: $showFileMenu) {
                CommitFilesMenuPopover(
                    commit: commit,
                    changes: changes,
                    selectedChange: activeChange,
                    onSelect: { change in
                        selectedChange = change
                        showFileMenu = false
                    },
                    onDismiss: { showFileMenu = false }
                )
            }
            .navigationTitle(activeChange?.fileName ?? "檔案差異")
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
                    DiffModePicker(mode: $diffMode)
                        .frame(maxWidth: 260)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let idx = activeIndex, !changes.isEmpty {
                        Text("\(idx + 1)/\(changes.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("第 \(idx + 1) 個，共 \(changes.count) 個")
                    }

                    Button {
                        if let idx = activeIndex, idx > 0 { selectedChange = changes[idx - 1] }
                    } label: {
                        Label("上一個檔案", systemImage: "chevron.up")
                    }
                    .disabled((activeIndex ?? 0) <= 0)

                    Button {
                        if let idx = activeIndex, idx + 1 < changes.count { selectedChange = changes[idx + 1] }
                    } label: {
                        Label("下一個檔案", systemImage: "chevron.down")
                    }
                    .disabled(activeIndex.map { $0 + 1 >= changes.count } ?? true)
                }
            }
        }
    }
}
