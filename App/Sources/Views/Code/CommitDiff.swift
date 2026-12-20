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
    @State private var diffMode: DiffDisplayMode = PRLaunchConfig.current.diffMode ?? .inline

    var body: some View {
        CommitDiffPane(browser: browser, change: change, diffMode: $diffMode)
            .navigationTitle(change.fileName.isEmpty ? "檔案差異" : change.fileName)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Reusable async commit diff pane backed by the shared `DiffViewer` (no PR thread adapter).
struct CommitDiffPane<HeaderTrailing: View>: View {
    enum Content: Equatable {
        case text(original: String, modified: String)
        case unavailable
    }

    let browser: CodeBrowser
    let change: ChangeEntry
    @Binding var diffMode: DiffDisplayMode
    var showHeaderBar: Bool = true
    var showModePickerInHeader: Bool = true
    @ViewBuilder var headerTrailing: () -> HeaderTrailing

    @State private var content: Loadable<Content> = .loading

    init(
        browser: CodeBrowser,
        change: ChangeEntry,
        diffMode: Binding<DiffDisplayMode>,
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true,
        @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing
    ) {
        self.browser = browser
        self.change = change
        self._diffMode = diffMode
        self.showHeaderBar = showHeaderBar
        self.showModePickerInHeader = showModePickerInHeader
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
            case .loaded(.unavailable):
                ContentUnavailableView(
                    "沒有可顯示的文字差異",
                    systemImage: "doc",
                    description: Text("檔案超過 300 KB 或是二進位檔。")
                )
            case let .loaded(.text(original, modified)):
                DiffViewer(
                    original: original,
                    modified: modified,
                    path: change.displayPath,
                    changeType: change.changeType,
                    originalPath: change.originalPath,
                    threadAdapter: nil,
                    mode: $diffMode,
                    showHeaderBar: showHeaderBar,
                    showModePickerInHeader: showModePickerInHeader,
                    headerTrailing: headerTrailing
                )
            }
        }
        .task(id: loadKey) { await load() }
    }

    private func load() async {
        content = .loading
        let repo = browser.repo.id
        let client = browser.client
        let ids = CommitDiffBlobResolver.blobIds(for: change)

        @Sendable func text(_ id: String?) async throws -> String? {
            guard let id else { return "" }
            return try await CodeFile.plainText(client.blob(repository: repo, objectId: id))
        }

        do {
            let oldText: String?
            let newText: String?
            if let oldId = ids.old, let newId = ids.new, oldId == newId {
                // Pure rename with identical blob SHA: fetch once.
                let same = try await text(oldId)
                oldText = same
                newText = same
            } else {
                async let before = text(ids.old)
                async let after = text(ids.new)
                oldText = try await before
                newText = try await after
            }
            guard !Task.isCancelled else { return }
            guard let old = oldText, let new = newText else {
                content = .loaded(.unavailable)
                return
            }
            content = .loaded(.text(original: old, modified: new))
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
        showHeaderBar: Bool = true,
        showModePickerInHeader: Bool = true
    ) {
        self.init(
            browser: browser,
            change: change,
            diffMode: diffMode,
            showHeaderBar: showHeaderBar,
            showModePickerInHeader: showModePickerInHeader,
            headerTrailing: { EmptyView() }
        )
    }
}
