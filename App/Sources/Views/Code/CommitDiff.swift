import SwiftUI
import AzDevOpsKit

// TODO(diffviewer): Use the shared DiffViewer once the PR viewer is integrated.
struct CommitDiff: View {
    let browser: CodeBrowser
    let change: ChangeEntry
    @State private var lines: Loadable<[DiffLine]> = .loading

    var body: some View {
        Group {
            switch lines {
            case .loading: ProgressView()
            case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
            case let .loaded(rows) where rows.isEmpty:
                ContentUnavailableView("沒有可顯示的文字差異", systemImage: "doc",
                                       description: Text("檔案可能只改了名稱、超過 300 KB 或是二進位檔。"))
            case let .loaded(rows):
                GeometryReader { geometry in
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { line in
                                let tint: Color = line.kind == .added ? .green : line.kind == .removed ? .red : .clear
                                HStack(spacing: 8) {
                                    Text(line.oldNumber.map(String.init) ?? "").frame(width: 32, alignment: .trailing)
                                    Text(line.newNumber.map(String.init) ?? "").frame(width: 32, alignment: .trailing)
                                    Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").foregroundStyle(tint)
                                    Text(verbatim: line.text).fixedSize().foregroundStyle(Color.primary)
                                }
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 3)
                                .padding(.trailing)
                                .frame(minWidth: geometry.size.width, alignment: .leading)
                                .background(tint.opacity(0.13))
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                    }
                }
            }
        }
        .navigationTitle(change.item.path?.split(separator: "/").last.map(String.init) ?? "檔案差異")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        let repo = browser.repo.id
        let client = browser.client
        @Sendable func text(_ id: String?) async throws -> String? {
            guard let id, !id.isEmpty else { return "" }
            return try await CodeFile.plainText(client.blob(repository: repo, objectId: id))
        }
        do {
            // These blob IDs are the parent and result versions, even for a rename.
            async let before = text(change.item.originalObjectId)
            async let after = text(change.item.objectId)
            guard let old = try await before, let new = try await after else { lines = .loaded([]); return }
            let diff = await Task.detached { computeDiff(old: old, new: new) }.value
            if !Task.isCancelled { lines = .loaded(diff) }
        } catch {
            if !Task.isCancelled { lines = .failed(error) }
        }
    }
}
