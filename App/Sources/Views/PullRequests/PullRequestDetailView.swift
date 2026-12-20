import SwiftUI
import AzDevOpsKit

struct PullRequestDetailView: View {
    enum Section: String, CaseIterable, Identifiable { case overview = "概覽", files = "檔案", commits = "提交紀錄"; var id: String { rawValue } }

    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var model: PullRequestDetailModel
    @State private var section: Section
    @State private var selectedFilePath: String?
    @State private var pushedFilePath: String?
    @State private var diffMode: DiffDisplayMode
    @State private var isFullScreen = false
    @State private var scrollAnchors: [String: DiffScrollAnchor] = [:]
    @State private var appliedLaunchHooks = false
    @State private var composer: CommentTarget?
    @State private var showComplete = false
    @State private var showAbandonFeedback = false

    init(pullRequest: PullRequest) {
        let launch = PRLaunchConfig.current
        _model = State(initialValue: PullRequestDetailModel(pr: pullRequest))
        let initialSection: Section = switch launch.prTab {
        case .files: .files
        case .commits: .commits
        case .overview, .none: .overview
        }
        _section = State(initialValue: initialSection)
        _diffMode = State(initialValue: launch.diffMode ?? .inline)
    }

    private var isRegularFilesWorkspace: Bool {
        horizontalSizeClass == .regular && section == .files
    }

    var body: some View {
        Group {
            if isRegularFilesWorkspace {
                regularFilesLayout
            } else {
                scrollableDetailLayout
            }
        }
        .navigationTitle("!\(model.pr.id)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .navigationDestination(item: $pushedFilePath) { filePath in
            PRFileDiffScreen(model: model, initialPath: filePath, diffMode: $diffMode, scrollAnchors: $scrollAnchors)
        }
        .task { await reload() }
        .onChange(of: model.loading) { _, isLoading in
            if !isLoading { applyLaunchHooksIfNeeded() }
        }
        .sheet(item: $composer) { target in
            CommentComposer(target: target, pr: model.pr) { await reload() }
        }
        .sheet(isPresented: $showComplete) { CompletePullRequestSheet(model: model) }
        .alert("操作失敗", isPresented: Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })) {
            Button("好") {}
        } message: { Text(model.actionError ?? "") }
        .overlay(alignment: .bottom) {
            if showAbandonFeedback && model.pr.status == "abandoned" {
                abandonFeedbackBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: showAbandonFeedback)
        .task(id: showAbandonFeedback) {
            guard showAbandonFeedback else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { showAbandonFeedback = false }
        }
    }

    private var abandonFeedbackBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.secondary)
            Text("已放棄 !\(model.pr.id)")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Button("重新啟用") {
                Task { await setStatus("active") }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .capsule)
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .frame(maxWidth: 460)
    }

    // MARK: - Layouts

    private var regularFilesLayout: some View {
        VStack(spacing: 0) {
            compactFilesHeader
            Divider()
            if let error = model.error {
                ErrorBanner(error: error) { Task { await reload() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.loading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PRFilesWorkspaceView(
                    model: model,
                    selectedFilePath: $selectedFilePath,
                    diffMode: $diffMode,
                    isFullScreen: $isFullScreen,
                    scrollAnchors: $scrollAnchors
                )
            }
        }
    }

    private var compactFilesHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    statusPill
                    Text(model.pr.title)
                        .font(.headline)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    BranchChip(name: model.pr.sourceBranch)
                    Image(systemName: "arrow.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    BranchChip(name: model.pr.targetBranch)
                }
            }
            Spacer(minLength: 12)
            Picker("區段", selection: $section) {
                ForEach(Section.allCases) { s in Text(label(s)).tag(s) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var scrollableDetailLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                Picker("區段", selection: $section) {
                    ForEach(Section.allCases) { s in Text(label(s)).tag(s) }
                }
                .pickerStyle(.segmented)

                if let error = model.error { ErrorBanner(error: error) { Task { await reload() } } }
                else if model.loading { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
                else {
                    switch section {
                    case .overview: overview
                    case .files:
                        PRFilesCompactListView(model: model) { filePath in
                            pushedFilePath = filePath
                        }
                    case .commits: commits
                    }
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        // Screenshot/automation hook: -scrollBottom
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-scrollBottom") ? .bottom : .top)
        .refreshable { await reload() }
    }

    private func applyLaunchHooksIfNeeded() {
        guard !appliedLaunchHooks else { return }
        appliedLaunchHooks = true
        let launch = PRLaunchConfig.current
        guard section == .files, !model.orderedFiles.isEmpty else { return }

        let matchedPath = launch.openFile.flatMap { PRFileNavigator.matchPath($0, in: model.orderedFiles) }
        if horizontalSizeClass == .regular {
            selectedFilePath = matchedPath ?? model.orderedFiles.first?.displayPath
            if launch.fullScreen {
                isFullScreen = true
            }
        } else if let matchedPath {
            pushedFilePath = matchedPath
        } else if launch.diffMode != nil || launch.fullScreen {
            pushedFilePath = model.orderedFiles.first?.displayPath
        }
    }

    private func label(_ s: Section) -> String {
        switch s {
        case .overview: s.rawValue
        case .files: model.orderedFiles.isEmpty ? s.rawValue : "\(s.rawValue) \(model.orderedFiles.count)"
        case .commits: s.rawValue
        }
    }

    private func reload() async { if let c = session.client { await model.load(c) } }

    // MARK: Header

    private var header: some View {
        let pr = model.pr
        return VStack(alignment: .leading, spacing: 12) {
            Text(pr.title).font(.title2.bold()).textSelection(.enabled)
            FlowRow {
                statusPill
                if pr.isDraft == true { Pill(text: "草稿", systemImage: "pencil") }
                if pr.mergeStatus == "conflicts" { Pill(text: "合併衝突", systemImage: "exclamationmark.triangle.fill", tone: .warning) }
                if pr.autoCompleteSetBy != nil { Pill(text: "自動完成", systemImage: "bolt.fill", tone: .purple) }
                ForEach(pr.labels ?? [], id: \.id) { Pill(text: $0.name, systemImage: "tag", tone: .info) }
            }
            HStack(spacing: 10) {
                Avatar(identity: pr.createdBy, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pr.createdBy.displayName).font(.subheadline.weight(.semibold))
                    Text("\(pr.repository.name) · 建立於 \(pr.creationDate.relative)").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                BranchChip(name: pr.sourceBranch)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                BranchChip(name: pr.targetBranch)
            }
        }
    }

    private var statusPill: some View {
        switch model.pr.status {
        case "completed": Pill(text: "已完成", systemImage: "checkmark.circle.fill", tone: .purple)
        case "abandoned": Pill(text: "已放棄", systemImage: "xmark.circle.fill", tone: .neutral)
        default: Pill(text: "進行中", systemImage: "circle.fill", tone: .info)
        }
    }

    // MARK: Overview

    private var overview: some View {
        VStack(alignment: .leading, spacing: 20) {
            Card(title: "描述") {
                if let d = model.pr.description, !d.isEmpty { RichTextView(text: d) }
                else { Text("沒有描述").foregroundStyle(.secondary) }
            }
            ReviewersCard(model: model)
            if !model.policies.isEmpty { ChecksCard(policies: model.policies) }
            Card(title: "討論", trailing: model.activeCommentCount > 0 ? "\(model.activeCommentCount) 則未解決" : nil) {
                if model.discussion.isEmpty { Text("還沒有留言").foregroundStyle(.secondary) }
                VStack(spacing: 14) {
                    ForEach(model.discussion) { thread in
                        ThreadView(thread: thread, model: model, session: session) { composer = .reply(thread: thread.id, parent: thread.comments.first?.id ?? 0) }
                    }
                }
                Button { composer = .newThread } label: { Label("新增留言", systemImage: "plus.bubble") }
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
            }
        }
    }

    private var commits: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(model.iterations.sorted { $0.id > $1.id }) { it in
                Card(title: "更新 \(it.id)", trailing: it.createdDate?.relative) {
                    ForEach(it.commits ?? []) { c in
                        HStack(alignment: .top) {
                            Text(String(c.commitId.prefix(7))).font(.caption.monospaced()).foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(c.comment ?? "").font(.subheadline)
                                Text(c.author?.name ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.pr.status == "active" {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    SwiftUI.Section(myVote == .none ? "選擇審查結果" : "目前：\(myVote.label)") {
                        ForEach([Vote.approved, .approvedWithSuggestions, .waitingForAuthor, .rejected], id: \.self) { vote in
                            Button { Task { await cast(vote) } } label: {
                                if vote == myVote {
                                    Label("\(vote.actionLabel)（目前）", systemImage: "checkmark")
                                } else {
                                    Label(vote.actionLabel, systemImage: vote.symbol)
                                }
                            }
                        }
                    }
                    if myVote != .none {
                        Divider()
                        Button { Task { await cast(.none) } } label: {
                            Label(Vote.none.actionLabel, systemImage: Vote.none.symbol)
                        }
                    }
                } label: {
                    Label(myVote == .none ? "審查" : myVote.label, systemImage: myVote.symbol)
                        .foregroundStyle(myVote == .none ? Color.accentColor : myVote.tint)
                }
                .accessibilityLabel(myVote == .none ? "送出審查" : "審查，目前：\(myVote.label)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showComplete = true } label: { Label("完成", systemImage: "arrow.triangle.merge") }
            }
        }
        ToolbarItemGroup(placement: .secondaryAction) {
            if model.pr.status == "active" {
                Button { Task { await setDraft(!(model.pr.isDraft ?? false)) } } label: {
                    Label(model.pr.isDraft == true ? "標為可審查" : "轉成草稿", systemImage: "pencil")
                }
                Button(role: .destructive) { Task { await setStatus("abandoned") } } label: {
                    Label("放棄", systemImage: "xmark.circle")
                }
            } else if model.pr.status == "abandoned" {
                Button { Task { await setStatus("active") } } label: {
                    Label("重新啟用", systemImage: "arrow.uturn.backward")
                }
            }
            if let url = webURL {
                ShareLink(item: url) { Label("分享連結", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private var myVote: Vote {
        model.pr.reviewers?.first { $0.id == session.myIdentityId }?.voteValue ?? .none
    }

    private var webURL: URL? {
        session.client.map { $0.base.appending(path: model.pr.projectName).appending(path: "_git").appending(path: model.pr.repository.name).appending(path: "pullrequest/\(model.pr.id)") }
    }

    private func cast(_ vote: Vote) async {
        guard let client = session.client, let me = session.myIdentityId else { return }
        let prId = model.pr.id
        let repoId = model.pr.repository.id
        await model.perform(client) {
            try await client.vote(model.pr, reviewerId: me, vote: vote)
            router.publishPRMutation(.voted(prId: prId, repositoryId: repoId, reviewerId: me, vote: vote))
        }
        if model.actionError == nil {
            router.publishPRMutation(.updated(model.pr))
        }
    }

    private func setDraft(_ draft: Bool) async {
        guard let client = session.client else { return }
        var u = AzureClient.PullRequestUpdate(); u.isDraft = draft
        if let updated = await model.performPRUpdate(client, { try await client.updatePullRequest(model.pr, u) }, onImmediateUpdate: { pr in
            router.publishPRMutation(.updated(pr))
        }) {
            router.publishPRMutation(.updated(updated))
        }
    }

    /// Reactivating must not send isDraft (Azure returns 400).
    private func setStatus(_ status: String) async {
        guard let client = session.client else { return }
        var u = AzureClient.PullRequestUpdate(); u.status = status
        if let updated = await model.performPRUpdate(client, { try await client.updatePullRequest(model.pr, u) }, onImmediateUpdate: { pr in
            router.publishPRMutation(.updated(pr))
        }) {
            router.publishPRMutation(.updated(updated))
            showAbandonFeedback = (status == "abandoned")
        }
    }
}

enum CommentTarget: Identifiable, Hashable {
    case newThread
    case reply(thread: Int, parent: Int)
    case edit(thread: Int, comment: Int, text: String)
    case fileLine(path: String, line: Int, rightSide: Bool, lineText: String = "")
    var id: String { String(describing: self) }
}

struct Card<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 20))
    }
}

struct BranchChip: View {
    let name: String
    @State private var showFullName = false

    var body: some View {
        Button {
            showFullName = true
        } label: {
            Label(name, systemImage: "arrow.branch")
                .font(.caption.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.fill.tertiary, in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel("分支 \(name)")
        .popover(isPresented: $showFullName) {
            VStack(alignment: .leading, spacing: 10) {
                Text("分支名稱")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    UIPasteboard.general.string = name
                    showFullName = false
                } label: {
                    Label("複製分支名稱", systemImage: "doc.on.doc")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(minWidth: 220, maxWidth: 340, alignment: .leading)
            .presentationCompactAdaptation(.popover)
        }
        .contextMenu {
            Button("複製分支名稱", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = name
            }
        }
    }
}

/// Wrapping horizontal layout for pills.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x)
        }
        return CGSize(width: min(maxX, width), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
