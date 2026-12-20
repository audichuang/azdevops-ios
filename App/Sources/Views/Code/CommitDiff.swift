import SwiftUI
import AzDevOpsKit

/// Pure helper resolving which git blob IDs represent the before/after versions of a commit change.
enum CommitDiffBlobResolver {
    private static let zeroObjectId = String(repeating: "0", count: 40)

    private static func normalized(_ id: String?) -> String? {
        guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != zeroObjectId else { return nil }
        return trimmed
    }

    static func blobIds(for change: ChangeEntry) -> (old: String?, new: String?) {
        let origId = normalized(change.item.originalObjectId)
        let currId = normalized(change.item.objectId)

        if change.isAdd {
            return (nil, currId)
        }
        if change.isDelete {
            return (origId ?? currId, nil)
        }
        if change.isRename {
            // Pure renames may omit originalObjectId because the blob SHA did not change.
            let before = origId ?? (change.isEdit ? nil : currId)
            return (before, currId)
        }
        return (origId, currId)
    }
}

/// Pushed commit diff screen used on compact (iPhone) layouts.
struct CommitDiff: View {
    let browser: CodeBrowser
    let change: ChangeEntry
    @Environment(AppRouter.self) private var router
    @State private var diffMode: DiffDisplayMode = PRLaunchConfig.current.diffMode ?? .inline
    @State private var scrollAnchor: DiffScrollAnchor?
    @State private var isFullScreen = false
    @State private var fullScreenExitCount = 0

    var body: some View {
        CommitDiffPane(
            browser: browser,
            change: change,
            diffMode: $diffMode,
            scrollAnchor: $scrollAnchor,
            isAnchorTrackingEnabled: !isFullScreen,
            anchorRestoreTrigger: fullScreenExitCount
        )
        .navigationTitle(change.fileName.isEmpty ? "檔案差異" : change.fileName)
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
        .onAppear { router.enterDiffReader() }
        .onDisappear { router.exitDiffReader() }
        .fullScreenCover(isPresented: $isFullScreen, onDismiss: {
            fullScreenExitCount += 1
        }) {
            NavigationStack {
                CommitDiffPane(
                    browser: browser,
                    change: change,
                    diffMode: $diffMode,
                    scrollAnchor: $scrollAnchor,
                    showHeaderBar: true,
                    showModePickerInHeader: false
                )
                .navigationTitle(change.fileName.isEmpty ? "檔案差異" : change.fileName)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { isFullScreen = false } label: {
                            Label("結束全螢幕", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        .keyboardShortcut(.escape, modifiers: [])
                    }
                    ToolbarItem(placement: .principal) {
                        DiffModePicker(mode: $diffMode)
                            .frame(maxWidth: 260)
                    }
                }
            }
        }
    }
}

/// Loads commit diff text only after checking blob metadata sizes so oversized blobs are never downloaded.
enum CommitDiffLoader {
    enum Content: Equatable, Sendable {
        case text(original: String, modified: String)
        case unavailable(TextFileCheck.UnavailabilityReason)
    }

    static func load(change: ChangeEntry, repository: String, client: AzureClient) async throws -> Content {
        let ids = CommitDiffBlobResolver.blobIds(for: change)

        if let oldId = ids.old, let newId = ids.new, oldId == newId {
            // Pure rename with identical blob SHA: inspect and fetch once.
            let meta = try await client.blobMetadata(repository: repository, objectId: oldId)
            if meta.size > TextFileCheck.maxByteSize {
                return .unavailable(.tooLarge(byteSize: meta.size))
            }
            let decoded = TextFileCheck.decodePlainText(try await client.blob(repository: repository, objectId: oldId))
            switch decoded {
            case let .text(same): return .text(original: same, modified: same)
            case let .unavailable(reason): return .unavailable(reason)
            }
        }

        async let oldMeta: GitBlobMetadata? = {
            guard let id = ids.old else { return nil }
            return try await client.blobMetadata(repository: repository, objectId: id)
        }()
        async let newMeta: GitBlobMetadata? = {
            guard let id = ids.new else { return nil }
            return try await client.blobMetadata(repository: repository, objectId: id)
        }()
        let (oMeta, nMeta) = try await (oldMeta, newMeta)
        let maxSize = max(oMeta?.size ?? 0, nMeta?.size ?? 0)
        if maxSize > TextFileCheck.maxByteSize {
            return .unavailable(.tooLarge(byteSize: maxSize))
        }

        async let before: TextFileCheck.DecodedText? = {
            guard let id = ids.old else { return nil }
            return TextFileCheck.decodePlainText(try await client.blob(repository: repository, objectId: id))
        }()
        async let after: TextFileCheck.DecodedText? = {
            guard let id = ids.new else { return nil }
            return TextFileCheck.decodePlainText(try await client.blob(repository: repository, objectId: id))
        }()
        let (oDecoded, nDecoded) = try await (before, after)

        switch (oDecoded, nDecoded) {
        case let (.unavailable(r1), .unavailable(r2)):
            if case .tooLarge = r1 { return .unavailable(r1) }
            if case .tooLarge = r2 { return .unavailable(r2) }
            return .unavailable(r2.byteSize >= r1.byteSize ? r2 : r1)
        case let (.unavailable(reason), _), let (_, .unavailable(reason)):
            return .unavailable(reason)
        default:
            let oldText: String = if case let .text(s)? = oDecoded { s } else { "" }
            let newText: String = if case let .text(s)? = nDecoded { s } else { "" }
            return .text(original: oldText, modified: newText)
        }
    }
}

/// Reusable async commit diff pane backed by the shared `DiffViewer` (no PR thread adapter).
struct CommitDiffPane<HeaderTrailing: View>: View {
    let browser: CodeBrowser
    let change: ChangeEntry
    @Binding var diffMode: DiffDisplayMode
    var scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil)
    var isAnchorTrackingEnabled: Bool = true
    var anchorRestoreTrigger: Int = 0
    var showHeaderBar: Bool = true
    var showModePickerInHeader: Bool = true
    var onTapFileTitle: (() -> Void)? = nil
    @ViewBuilder var headerTrailing: () -> HeaderTrailing

    @State private var content: Loadable<CommitDiffLoader.Content> = .loading

    init(
        browser: CodeBrowser,
        change: ChangeEntry,
        diffMode: Binding<DiffDisplayMode>,
        scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil),
        isAnchorTrackingEnabled: Bool = true,
        anchorRestoreTrigger: Int = 0,
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true,
        onTapFileTitle: (() -> Void)? = nil,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing
    ) {
        self.browser = browser
        self.change = change
        self._diffMode = diffMode
        self.scrollAnchor = scrollAnchor
        self.isAnchorTrackingEnabled = isAnchorTrackingEnabled
        self.anchorRestoreTrigger = anchorRestoreTrigger
        self.showHeaderBar = showHeaderBar
        self.showModePickerInHeader = showModePickerInHeader
        self.onTapFileTitle = onTapFileTitle
        self.headerTrailing = headerTrailing
    }

    private var loadKey: String {
        "\(browser.repo.id)::\(change.displayPath)::\(change.item.originalObjectId ?? "")::\(change.item.objectId ?? "")::\(change.changeType)"
    }

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView("載入檔案內容…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ErrorBanner(error: error) { Task { await load() } }
            case let .loaded(.unavailable(reason)):
                unavailableView(reason)
            case let .loaded(.text(original, modified)):
                DiffViewer(
                    original: original,
                    modified: modified,
                    path: change.displayPath,
                    changeType: change.changeType,
                    originalPath: change.originalPath,
                    threadAdapter: nil,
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
        .task(id: loadKey) { await load() }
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

            ContentUnavailableView(
                title,
                systemImage: "doc",
                description: Text(descriptionText)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        content = .loading
        do {
            let loaded = try await CommitDiffLoader.load(change: change, repository: browser.repo.id, client: browser.client)
            guard !Task.isCancelled else { return }
            content = .loaded(loaded)
        } catch {
            if !Task.isCancelled { content = .failed(error) }
        }
    }
}

extension CommitDiffPane where HeaderTrailing == EmptyView {
    init(
        browser: CodeBrowser,
        change: ChangeEntry,
        diffMode: Binding<DiffDisplayMode>,
        scrollAnchor: Binding<DiffScrollAnchor?> = .constant(nil),
        isAnchorTrackingEnabled: Bool = true,
        anchorRestoreTrigger: Int = 0,
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true,
        onTapFileTitle: (() -> Void)? = nil
    ) {
        self.init(
            browser: browser,
            change: change,
            diffMode: diffMode,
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
