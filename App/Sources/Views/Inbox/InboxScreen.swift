import SwiftUI
import AzDevOpsKit

/// 收件匣: a computed list of what needs the user, across projects.
struct InboxScreen: View {
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @State private var model = InboxModel()
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("收件匣 · 全部專案")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { SettingsAvatarButton() }
                .navigationDestination(for: PullRequest.self) { PullRequestDetailView(pullRequest: $0).id($0.id) }
                .navigationDestination(for: WorkItemRef.self) { WorkItemLoaderView(ref: $0, onChanged: { model.replaceAssigned($0, me: session.myIdentityId) }) }
        }
        .task(id: session.myIdentityId) { await reload() }
        .onChange(of: router.latestPRMutation) { _, mutation in
            guard let mutation else { return }
            model.applyMutation(mutation, me: session.myIdentityId)
            Task { await reload() }
        }
        .alert("操作失敗", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好") {}
        } message: { Text(actionError ?? "") }
    }

    @ViewBuilder private var content: some View {
        if session.myIdentityId == nil {
            // Session loads identity before the app is ready, so nil here means it failed.
            ContentUnavailableView {
                Label("無法確認你的身分", systemImage: "person.crop.circle.badge.exclamationmark")
            } description: {
                Text("連不上 Azure DevOps，所以還不知道哪些 PR 在等你。")
            } actions: {
                Button("重試") { Task { await session.reloadIdentity() } }.buttonStyle(.borderedProminent)
            }
        } else { loadedContent }
    }

    @ViewBuilder private var loadedContent: some View {
        switch model.state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error): ErrorBanner(error: error) { Task { await reload() } }
        case .loaded:
            if model.isAllClear {
                ContentUnavailableView("都處理完了", systemImage: "checkmark.circle", description: Text("沒有等你審的 PR，也沒有需要處理的工作。"))
            } else { list }
        }
    }

    private var list: some View {
        List {
            Section {
                Text(model.summary).font(Theme.Font.rowMeta).foregroundStyle(.secondary)
                if model.workFailed {
                    Label("工作項目暫時無法取得", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.orangeOnTint)
                    Button("重試") { Task { await reload() } }
                }
                if model.partial {
                    Label("部分 PR 只檢查了衝突與投票，政策狀態沒有全部取得", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.orangeOnTint)
                    Button("重試") { Task { await reload() } }
                }
            }
            if !model.awaitingReview.isEmpty {
                Section("等我審核（\(model.awaitingReview.count)）") {
                    ForEach(model.awaitingReview) { pr in
                        NavigationLink(value: pr) { RepoScoped(project: pr.projectName, repository: pr.repository.name) { PullRequestRow(pr: pr, me: session.myIdentityId) } }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button("核准", systemImage: "checkmark") { Task { await approve(pr) } }.tint(Theme.voteApproved)
                            }
                    }
                }
            }
            if !model.myPRs.isEmpty {
                Section("我的 PR 有動靜（\(model.myPRs.count)）") {
                    ForEach(model.myPRs) { status in
                        NavigationLink(value: status.pr) { MyPRRow(status: status, me: session.myIdentityId) }
                    }
                }
            }
            if !model.assigned.isEmpty {
                Section("指派給我（\(model.assigned.count)）") {
                    ForEach(model.assigned) { item in
                        NavigationLink(value: WorkItemRef(item)) {
                            WorkItemRow(item: item, style: model.styles[item.project] ?? WorkItemStyle(), showsProject: true)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await reload() }
    }

    private func reload() async {
        guard let client = session.client else { return }
        // The inbox is deliberately org-wide: the project switcher does not narrow it.
        await model.load(client: client, me: session.myIdentityId, projects: [nil])
    }

    private func approve(_ pr: PullRequest) async {
        if session.isDemo { actionError = "示範資料不會送出變更。"; return }
        guard let client = session.client, let me = session.myIdentityId else { return }
        do {
            let voted = try await client.vote(pr, reviewerId: me, vote: .approved)
            router.publishPRMutation(.voted(prId: pr.id, repositoryId: pr.repository.id, reviewerId: me, vote: .approved, reviewer: voted))
            await reload()
        } catch { actionError = error.localizedDescription }
    }
}

private struct MyPRRow: View {
    let status: InboxModel.MyPRStatus
    let me: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(status.pr.title).font(Theme.Font.rowTitle).lineLimit(2)
            HStack(spacing: 4) {
                Text("!\(status.pr.id) · \(status.pr.repository.name)").fixedSize()
                Text("·").fixedSize()
                Text(status.pr.sourceBranch).lineLimit(1).truncationMode(.middle)
                Image(systemName: "arrow.right").font(.caption2).fixedSize()
                Text(status.pr.targetBranch).lineLimit(1).truncationMode(.middle)
            }
            .font(Theme.Font.rowMeta).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if status.readyToComplete { Pill(text: "可以完成", systemImage: "checkmark.seal.fill", tone: .success) }
                ForEach(status.reasons, id: \.self) { reason in
                    switch reason {
                    case .conflicts: Pill(text: "合併衝突", systemImage: "exclamationmark.triangle.fill", tone: .warning)
                    case .mergeBlocked: Pill(text: "無法合併", systemImage: "exclamationmark.octagon.fill", tone: .danger)
                    case .rejected: Pill(text: "有人拒絕", systemImage: "xmark.circle.fill", tone: .danger)
                    case .waitingForAuthor: Pill(text: "等待作者", systemImage: "clock.fill", tone: .warning)
                    case let .policyFailed(name): Pill(text: name, systemImage: "shield.slash", tone: .danger)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}
