import SwiftUI
import AzDevOpsKit

struct DiffLine: Identifiable, Hashable {
    enum Kind { case context, added, removed, gap }
    let id: Int
    let kind: Kind
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
}

/// Line diff on device (the web UI's diff provider is an internal endpoint). Unchanged runs collapse to gaps.
func computeDiff(old: String, new: String, context: Int = 3) -> [DiffLine] {
    let a = old.isEmpty ? [] : old.components(separatedBy: "\n")
    let b = new.isEmpty ? [] : new.components(separatedBy: "\n")
    let diff = b.difference(from: a)
    var removed = Set<Int>(), inserted = Set<Int>()
    for c in diff {
        switch c { case let .remove(o, _, _): removed.insert(o); case let .insert(o, _, _): inserted.insert(o) }
    }
    var full: [DiffLine] = []
    var i = 0, j = 0, id = 0
    while i < a.count || j < b.count {
        if i < a.count, removed.contains(i) { full.append(.init(id: id, kind: .removed, oldNumber: i + 1, newNumber: nil, text: a[i])); i += 1 }
        else if j < b.count, inserted.contains(j) { full.append(.init(id: id, kind: .added, oldNumber: nil, newNumber: j + 1, text: b[j])); j += 1 }
        else if i < a.count, j < b.count { full.append(.init(id: id, kind: .context, oldNumber: i + 1, newNumber: j + 1, text: b[j])); i += 1; j += 1 }
        else { break }
        id += 1
    }
    let changed = full.indices.filter { full[$0].kind != .context }
    guard !changed.isEmpty else { return [] }
    var keep = Set<Int>()
    for c in changed { for k in max(0, c - context)...min(full.count - 1, c + context) { keep.insert(k) } }
    var out: [DiffLine] = []
    var last = -1
    for k in full.indices where keep.contains(k) {
        if k > last + 1 { out.append(.init(id: -k, kind: .gap, oldNumber: nil, newNumber: nil, text: "⋯ \(k - last - 1) 行未變更")) }
        out.append(full[k]); last = k
    }
    if last < full.count - 1 { out.append(.init(id: -full.count - 1, kind: .gap, oldNumber: nil, newNumber: nil, text: "⋯ \(full.count - 1 - last) 行未變更")) }
    return out
}

struct PullRequestFilesList: View {
    let model: PullRequestDetailModel

    var body: some View {
        let files = model.changes.filter { $0.item.path != nil && !($0.item.path!.hasSuffix("/") ) }
        VStack(alignment: .leading, spacing: 8) {
            if files.isEmpty { Text("沒有檔案變更").foregroundStyle(.secondary) }
            ForEach(files, id: \.self) { change in
                NavigationLink { FileDiffView(model: model, change: change) } label: { FileRow(change: change, comments: comments(for: change)) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func comments(for change: ChangeEntry) -> Int {
        model.discussion.filter { $0.threadContext?.filePath == change.item.path }.count
    }
}

private extension ChangeEntry {
    var changeTypes: Set<String> {
        Set(changeType.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    var isAdd: Bool { changeTypes.contains("add") }
    var isDelete: Bool { changeTypes.contains("delete") }
    var isRename: Bool { changeTypes.contains("rename") }
}

struct FileRow: View {
    let change: ChangeEntry
    let comments: Int
    var body: some View {
        let path = change.item.path ?? ""
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let dir = String(path.dropLast(name.count))
        let subtitle: String = if change.isDelete {
            dir.isEmpty ? "已刪除" : "已刪除 · \(dir)"
        } else if change.isRename, let original = change.originalPath {
            "從 \(original) 改名"
        } else {
            dir
        }
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer()
            if comments > 0 { Label("\(comments)", systemImage: "bubble.left").font(.caption).foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(.background.secondary, in: .rect(cornerRadius: 14))
        .contentShape(.rect)
    }

    private var icon: String {
        if change.isAdd { return "plus.square.fill" }
        if change.isDelete { return "minus.square.fill" }
        if change.isRename { return "arrow.right.square.fill" }
        return "pencil.line"
    }
    private var tint: Color {
        if change.isAdd { return .green }
        if change.isDelete { return .red }
        if change.isRename { return .purple }
        return .orange
    }
}

struct FileDiffView: View {
    let model: PullRequestDetailModel
    let change: ChangeEntry
    @Environment(Session.self) private var session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var lines: Loadable<[DiffLine]> = .loading
    @State private var composer: CommentTarget?
    @State private var viewportWidth: CGFloat = 0

    var body: some View {
        Group {
            switch lines {
            case .loading: ProgressView()
            case let .failed(e): ErrorBanner(error: e)
            case let .loaded(ls) where ls.isEmpty: ContentUnavailableView("沒有文字差異", systemImage: "doc", description: Text("可能是二進位檔或只改了檔名。"))
            case let .loaded(ls): diffList(ls)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .navigationTitle(change.item.path?.split(separator: "/").last.map(String.init) ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $composer) { CommentComposer(target: $0, pr: model.pr) { if let c = session.client { await model.load(c) } } }
    }

    private func diffList(_ ls: [DiffLine]) -> some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(ls) { line in
                    row(line)
                    ForEach(threads(at: line)) { t in
                        ThreadView(thread: t, model: model) { composer = .reply(thread: t.id, parent: t.comments.first?.id ?? 0) }
                            .frame(width: min(max(viewportWidth - 16, 280), 640))
                            .padding(8)
                    }
                }
            }
            .font(.system(size: sizeClass == .regular ? 13 : 11.5, design: .monospaced))
        }
    }

    private func row(_ line: DiffLine) -> some View {
        HStack(spacing: 0) {
            Text(line.oldNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.tertiary)
            Text(line.newNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing).foregroundStyle(.tertiary)
            Text(marker(line.kind)).frame(width: 18).foregroundStyle(color(line.kind))
            Text(line.text.isEmpty ? " " : line.text).fixedSize().foregroundStyle(line.kind == .gap ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1.5)
        .padding(.trailing, 16)
        .frame(minWidth: viewportWidth, alignment: .leading)
        .background(color(line.kind).opacity(line.kind == .context || line.kind == .gap ? 0 : 0.13))
        .contextMenu {
            if line.kind != .gap {
                Button("在這行留言", systemImage: "plus.bubble") {
                    composer = .fileLine(path: change.item.path ?? "", line: line.newNumber ?? line.oldNumber ?? 1, rightSide: line.newNumber != nil)
                }
                Button("複製這行", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
            }
        }
    }

    private func threads(at line: DiffLine) -> [PRThread] {
        guard let n = line.newNumber else { return [] }
        return model.discussion.filter { $0.threadContext?.filePath == change.item.path && $0.threadContext?.rightFileStart?.line == n }
    }

    private func marker(_ k: DiffLine.Kind) -> String { switch k { case .added: "+"; case .removed: "−"; default: "" } }
    private func color(_ k: DiffLine.Kind) -> Color { switch k { case .added: .green; case .removed: .red; case .gap: .secondary; case .context: .primary } }

    private func load() async {
        guard let client = session.client, let path = change.item.path, let last = model.latestIteration else { return }
        let project = model.pr.repository.project?.id ?? model.pr.projectName
        let repo = model.pr.repository.id
        do {
            let newCommit = last.sourceRefCommit?.commitId
            let oldCommit = last.commonRefCommit?.commitId ?? model.iterations.min { $0.id < $1.id }?.commonRefCommit?.commitId
            async let newText = newCommit.asyncMap { try await client.fileText(repositoryId: repo, project: project, path: path, commit: $0) } ?? nil
            async let oldText = oldCommit.asyncMap { try await client.fileText(repositoryId: repo, project: project, path: change.originalPath ?? path, commit: $0) } ?? nil
            let (n, o) = try await (newText, oldText)
            lines = .loaded(computeDiff(old: change.isAdd ? "" : (o ?? ""), new: change.isDelete ? "" : (n ?? "")))
        } catch { lines = .failed(error) }
    }
}

extension Optional {
    func asyncMap<T>(_ f: (Wrapped) async throws -> T) async rethrows -> T? {
        switch self { case let .some(v): try await f(v); case .none: nil }
    }
}
