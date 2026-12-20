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
    @State private var state: Loadable<(GitCommit, [ChangeEntry])> = .loading
    @State private var source: BranchSource?

    var body: some View {
        Group {
            switch state {
            case .loading: ProgressView()
            case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
            case let .loaded((commit, changes)):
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
                        ForEach(changes, id: \.self) { change in
                            NavigationLink(value: CodeRoute.diff(change)) {
                                FileRow(change: change, comments: 0)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
        }
        .navigationTitle("提交 \(id.prefix(8))")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) { await load() }
        .sheet(item: $source) { CreateBranch(browser: browser, source: $0) }
    }

    private func load() async {
        do {
            async let detail = browser.client.commit(repository: browser.repo.id, id: id)
            async let files = browser.client.commitChanges(repository: browser.repo.id, id: id)
            let result = try await (detail, files)
            if !Task.isCancelled { state = .loaded(result) }
        } catch {
            if !Task.isCancelled { state = .failed(error) }
        }
    }
}
