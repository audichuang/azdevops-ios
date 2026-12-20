import SwiftUI
import AzDevOpsKit

struct BranchSource: Identifiable {
    let id: String
    let title: String

    init(_ branch: GitRef) {
        id = branch.objectId
        title = branch.shortName
    }

    init(commit: GitCommit) {
        id = commit.id
        title = commit.subject
    }
}

extension CodeBrowser {
    func branchNameIssue(_ name: String) -> String? {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.hasPrefix("-"), !name.hasSuffix("."),
              !name.contains(".."), !name.contains("@{"),
              !name.contains(where: { $0.isWhitespace || $0.isNewline || "~^:?*[\\".contains($0) }),
              !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") || $0.hasSuffix(".lock") })
        else { return "請輸入有效的 Git 分支名稱。" }
        if branches.contains(where: { $0.shortName == name }) { return "這個分支已存在。" }
        return nil
    }

    func updateBranch(name: String, commit: String, deleting: Bool) async -> String? {
        guard client.organization != DemoTransport.organization else { return "示範資料不會送出變更。" }
        do {
            if deleting {
                try await client.deleteBranch(repository: repo.id, name: name, expectedCommit: commit)
                if favorites.contains("refs/heads/" + name) { toggleFavorite("refs/heads/" + name) }
            } else {
                try await client.createBranch(repository: repo.id, name: name, commit: commit)
            }
            await reload()
            return nil
        } catch {
            // A dropped response can still mean the server applied the update.
            await reload()
            if error is URLError {
                return "未收到伺服器確認，請先檢查分支清單。"
            }
            return error.localizedDescription
        }
    }
}

struct BranchList: View {
    let browser: CodeBrowser
    @Binding var path: [CodeRoute]
    let wide: Bool
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var search = ""
    @State private var source: BranchSource?
    @State private var pullRequestSource: GitRef?
    @State private var pullRequestOutcome: CreatePullRequestSheet.Outcome?
    @State private var pendingPR: GitRef?
    @State private var removal: GitRef?
    @State private var deleting = false
    @State private var message: String?

    var body: some View {
        List {
            if let error = browser.error {
                Section {
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                    Button("重試") { Task { await browser.reload() } }
                }
            }
            Section {
                let matches = browser.orderedBranches.filter { search.isEmpty || $0.shortName.localizedCaseInsensitiveContains(search) }
                if matches.isEmpty { Text("找不到分支").foregroundStyle(.secondary) }
                ForEach(matches) { branch in
                    row(branch)
                }
            } header: {
                if let base = browser.repo.defaultName { Text("與 \(base) 比較").textCase(nil) }
            }
        }
        .navigationTitle("分支")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "搜尋分支")
        .refreshable { await browser.reload() }
        .toolbar {
            if let branch = browser.branches.first(where: { $0 == browser.current }) ?? browser.orderedBranches.first {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("建立分支", systemImage: "plus") { source = BranchSource(branch) }
                }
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
                router.requestOpenPullRequest(pr, isRegular: horizontalSizeClass == .regular)
            case let .existing(pr):
                router.openPullRequest(pr, isRegular: horizontalSizeClass == .regular)
            }
        }) { branch in
            CreatePullRequestSheet(browser: browser, sourceBranch: branch) { outcome in
                pullRequestOutcome = outcome
            }
        }
        .disabled(deleting)
        .overlay { if deleting { ProgressView("正在刪除分支") } }
        .alert("無法刪除分支", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func row(_ branch: GitRef) -> some View {
        let stats = browser.stats[branch.shortName]
        let favorite = browser.favorites.contains(branch.name)
        let isDefault = branch.name == browser.repo.defaultBranch
        return HStack(alignment: .top, spacing: 8) {
            Button {
                browser.choose(branch)
                path = wide ? [] : [.folder("/")]
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        if favorite { Image(systemName: "star.fill").foregroundStyle(Theme.voteWaiting) }
                        Text(branch.shortName).font(.headline).lineLimit(2).truncationMode(.middle)
                        if isDefault { Pill(text: "預設", tone: .info).fixedSize() }
                        if branch == browser.current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    if let stats {
                        Text(stats.commit.subject).lineLimit(2).font(.subheadline)
                        HStack {
                            Text(stats.commit.authorIdentity.displayName).lineLimit(1)
                            if let date = stats.commit.author?.date { Text(date.relative) }
                        }.font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 16) {
                            Label("領先 \(stats.aheadCount)", systemImage: "arrow.up")
                            Label("落後 \(stats.behindCount)", systemImage: "arrow.down")
                        }
                        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Menu {
                if !isDefault {
                    Button("建立 PR", systemImage: "arrow.triangle.pull") { pullRequestSource = branch }
                }
                Button(favorite ? "取消收藏" : "收藏分支", systemImage: favorite ? "star.slash" : "star") {
                    browser.toggleFavorite(branch.name)
                }
                Button("從這裡建立分支", systemImage: "arrow.triangle.branch") { source = BranchSource(branch) }
                Button("查看最新提交", systemImage: "clock") { path.append(.commit(branch.objectId)) }
                if !isDefault {
                    Button("刪除分支", systemImage: "trash", role: .destructive) { removal = branch }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 38, height: 42)
            }
            .accessibilityLabel("\(branch.shortName) 的操作")
            .confirmationDialog("刪除分支「\(branch.shortName)」？", isPresented: .init(
                get: { removal == branch }, set: { if !$0 { removal = nil } }
            ), titleVisibility: .visible) {
                Button("刪除分支", role: .destructive) {
                    deleting = true
                    Task {
                        message = await browser.updateBranch(name: branch.shortName, commit: branch.objectId, deleting: true)
                        deleting = false
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("將從 \(browser.repo.name) 刪除這個遠端分支。尚未合併的提交可能無法再存取。")
            }
        }
        .padding(.vertical, 5)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isDefault {
                Button("建立 PR", systemImage: "arrow.triangle.pull") {
                    pullRequestSource = branch
                }
                .tint(.accentColor)
            }
        }
        .contextMenu {
            if !isDefault {
                Button("建立 PR", systemImage: "arrow.triangle.pull") { pullRequestSource = branch }
            }
            Button(favorite ? "取消收藏" : "收藏分支", systemImage: favorite ? "star.slash" : "star") {
                browser.toggleFavorite(branch.name)
            }
            Button("從這裡建立分支", systemImage: "arrow.triangle.branch") { source = BranchSource(branch) }
            Button("查看最新提交", systemImage: "clock") { path.append(.commit(branch.objectId)) }
        }
    }
}

struct CreateBranch: View {
    let browser: CodeBrowser
    let source: BranchSource
    /// Offered after creation; the parent opens the PR sheet once this sheet is gone (two sheets cannot stack).
    var onCreatePR: (GitRef) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var created: GitRef?
    @State private var name = ""
    @State private var selected: GitRef?
    @State private var saving = false
    @State private var error: String?

    private var commit: String { selected?.objectId ?? source.id }

    var body: some View {
        NavigationStack {
            if let created { createdForm(created) } else { form }
        }
    }

    private func createdForm(_ branch: GitRef) -> some View {
        Form {
            Section {
                Label("已建立 \(branch.shortName)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.voteApproved)
            }
            Section {
                Button("從此分支建立 PR", systemImage: "arrow.triangle.pull") { onCreatePR(branch); dismiss() }
                Button("完成") { dismiss() }
            } footer: { Text("目前瀏覽的分支不會改變。") }
        }
        .navigationTitle("建立分支")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var form: some View {
            Form {
                Section("新分支名稱") {
                    TextField("例如 feature/login", text: $name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: name) { error = nil }
                    if !name.isEmpty, let issue = browser.branchNameIssue(name) {
                        Text(issue).foregroundStyle(Theme.voteRejected).font(.footnote)
                    }
                }
                // Drawn as a route: where the new branch starts and the commit it starts from.
                Section("起點") {
                    VStack(alignment: .leading, spacing: 0) {
                        Menu {
                            Picker("來源", selection: $selected) {
                                Text(source.title).tag(nil as GitRef?)
                                ForEach(browser.orderedBranches.filter { $0.shortName != source.title }) { branch in
                                    Text(branch.shortName).tag(Optional(branch))
                                }
                            }
                        } label: {
                            RouteNode(name: selected?.shortName ?? source.title, caption: "從", menu: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("來源分支，\(selected?.shortName ?? source.title)")
                        RouteLink {
                            Text("於 \(String(commit.prefix(8)))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        RouteNode(name: name.isEmpty ? "新分支" : name, caption: "建立", filled: true)
                            .foregroundStyle(name.isEmpty ? .secondary : .primary)
                    }
                    .padding(.vertical, 4)
                }
                if let error { Text(error).foregroundStyle(Theme.voteRejected) }
            }
            .navigationTitle("建立分支")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("建立") {
                            saving = true
                            Task {
                                error = await browser.updateBranch(name: name, commit: commit, deleting: false)
                                saving = false
                                if error == nil {
                                    if let ref = browser.branches.first(where: { $0.shortName == name }) { created = ref } else { dismiss() }
                                }
                            }
                        }
                        .disabled(browser.branchNameIssue(name) != nil)
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
    }
}
