import SwiftUI
import AzDevOpsKit

struct ReviewersCard: View {
    let model: PullRequestDetailModel
    var body: some View {
        let reviewers = (model.pr.reviewers ?? []).sorted { ($0.isRequired == true ? 0 : 1, -abs($0.vote)) < ($1.isRequired == true ? 0 : 1, -abs($1.vote)) }
        Card(title: "審查人", trailing: "\(reviewers.filter { $0.vote > 0 }.count)/\(reviewers.count) 核准") {
            if reviewers.isEmpty { Text("沒有審查人").foregroundStyle(.secondary) }
            ForEach(reviewers) { r in
                HStack(spacing: 10) {
                    ReviewerAvatar(reviewer: r, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.displayName).font(.subheadline.weight(.medium))
                        Text(r.isRequired == true ? "必要 · \(r.voteValue.label)" : r.voteValue.label).font(.caption).foregroundStyle(r.voteValue == .none ? .secondary : r.voteValue.tint)
                    }
                    Spacer()
                    Image(systemName: r.voteValue.symbol).foregroundStyle(r.voteValue.tint)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct ChecksCard: View {
    let policies: [PolicyEvaluation]
    var body: some View {
        let shown = policies.filter { $0.configuration.isDeleted != true && $0.configuration.type.id != PolicyEvaluation.mergeStrategyTypeId }
        let passed = shown.filter { $0.status == "approved" }.count
        Card(title: "檢查", trailing: "\(passed)/\(shown.count) 通過") {
            ForEach(shown) { p in
                HStack(spacing: 10) {
                    icon(p.status).frame(width: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name(p)).font(.subheadline)
                        Text(p.configuration.isBlocking == true ? "必要" : "選用").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(statusText(p.status)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func name(_ p: PolicyEvaluation) -> String {
        p.configuration.settings?["displayName"]?.string.map { "\(p.configuration.type.displayName)：\($0)" } ?? p.configuration.type.displayName
    }

    @ViewBuilder private func icon(_ s: String?) -> some View {
        switch s {
        case "approved": Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.checkPass)
        case "rejected", "broken": Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.checkFail)
        case "running", "queued": ProgressView().controlSize(.small)
        default: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }

    private func statusText(_ s: String?) -> String {
        switch s { case "approved": "通過"; case "rejected": "未通過"; case "running": "執行中"; case "queued": "排隊中"; case "notApplicable": "不適用"; default: s ?? "" }
    }
}

struct ThreadView: View {
    let thread: PRThread
    var showFileBadge: Bool = true
    let onReply: () -> Void
    let onSetStatus: (ThreadStatus) async -> Void

    init(thread: PRThread, showFileBadge: Bool = true, onReply: @escaping () -> Void, onSetStatus: @escaping (ThreadStatus) async -> Void) {
        self.thread = thread
        self.showFileBadge = showFileBadge
        self.onReply = onReply
        self.onSetStatus = onSetStatus
    }

    init(thread: PRThread, model: PullRequestDetailModel, session: Session, showFileBadge: Bool = true, onReply: @escaping () -> Void) {
        self.thread = thread
        self.showFileBadge = showFileBadge
        self.onReply = onReply
        self.onSetStatus = { status in
            guard let client = session.client else { return }
            await model.perform(client) { try await client.setThreadStatus(model.pr, thread: thread.id, status: status) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showFileBadge, let path = thread.threadContext?.filePath {
                let lineSuffix = thread.threadContext?.rightFileStart.map { "  第 \($0.line) 行" }
                    ?? thread.threadContext?.leftFileStart.map { "  舊版第 \($0.line) 行" }
                    ?? ""
                Label((path.split(separator: "/").last.map(String.init) ?? path) + lineSuffix, systemImage: "doc.text")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            ForEach(thread.comments.filter { $0.commentType == "text" && $0.isDeleted != true }) { c in
                HStack(alignment: .top, spacing: 10) {
                    Avatar(identity: c.author, size: c.parentCommentId == nil || c.parentCommentId == 0 ? 28 : 22)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(c.author.displayName).font(.subheadline.weight(.semibold))
                            Text(c.publishedDate?.relative ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        RichTextView(text: c.content ?? "", compact: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, (c.parentCommentId ?? 0) > 0 ? 24 : 0)
            }
            HStack {
                Button("回覆", systemImage: "arrowshape.turn.up.left", action: onReply).font(.subheadline)
                Spacer()
                Menu {
                    ForEach([ThreadStatus.active, .pending, .fixed, .wontFix, .byDesign, .closed], id: \.self) { s in
                        Button(s.label) { Task { await onSetStatus(s) } }
                    }
                } label: { Pill(text: thread.threadStatus.label, systemImage: thread.threadStatus.symbol, tone: thread.threadStatus.tone) }
            }
        }
        .padding(12)
        .background(.fill.quinary, in: .rect(cornerRadius: 14))
    }
}

extension ThreadStatus {
    var label: String {
        switch self { case .active: "進行中"; case .pending: "待處理"; case .fixed: "已解決"; case .wontFix: "不修正"; case .byDesign: "設計如此"; case .closed: "已關閉"; case .unknown: "未知" }
    }
    var symbol: String { self == .active || self == .pending ? "bubble.left.fill" : "checkmark.bubble.fill" }
    var tone: Tone { self == .active || self == .pending ? .info : .success }
}

struct CompletePullRequestSheet: View {
    let model: PullRequestDetailModel
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var strategy: MergeStrategy = .squash
    @State private var message = ""
    @State private var deleteBranch = true
    @State private var transition = true
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if !model.blockingPolicies.isEmpty {
                    Section("尚未通過的必要檢查") {
                        ForEach(model.blockingPolicies) { Label($0.configuration.type.displayName, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.voteWaiting) }
                    }
                }
                Section("合併方式") {
                    // Each option draws the history it leaves on the target branch.
                    ForEach(model.allowedMergeStrategies) { option in
                        let on = option == strategy
                        Button { strategy = option } label: {
                            HStack(spacing: 12) {
                                MergeStrategyGraph(strategy: option)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label).font(.subheadline.weight(.semibold))
                                    Text(option.explanation).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(on ? Theme.accent : Color.secondary.opacity(0.5))
                                    .font(.title3)
                            }
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(on ? Theme.accent.opacity(0.08) : nil)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
                Section("合併訊息") { TextField("合併訊息", text: $message, axis: .vertical).lineLimit(2...6) }
                Section {
                    Toggle("完成後刪除 \(model.pr.sourceBranch)", isOn: $deleteBranch)
                    Toggle("完成關聯的 work item", isOn: $transition)
                }
            }
            .navigationTitle("完成 Pull Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { Task { await complete() } }.disabled(busy || model.latestIteration?.sourceRefCommit == nil)
                }
            }
            .onAppear {
                message = "Merged PR \(model.pr.id): \(model.pr.title)"
                strategy = model.allowedMergeStrategies.contains(.squash) ? .squash : model.allowedMergeStrategies[0]
            }
        }
    }

    private func complete() async {
        guard let client = session.client, let commit = model.latestIteration?.sourceRefCommit?.commitId else { return }
        busy = true
        let options = CompletionOptions(deleteSourceBranch: deleteBranch, mergeCommitMessage: message, mergeStrategy: strategy, transitionWorkItems: transition)
        if let updated = await model.performPRUpdate(client, { try await client.complete(model.pr, lastSourceCommit: commit, options: options) }, onImmediateUpdate: { pr in
            router.publishPRMutation(.updated(pr))
        }) {
            router.publishPRMutation(.updated(updated))
        }
        busy = false
        if model.actionError == nil { dismiss() }
    }
}

extension MergeStrategy {
    var label: String {
        switch self { case .noFastForward: "合併（不快轉）"; case .squash: "Squash 合併"; case .rebase: "Rebase 並快轉"; case .rebaseMerge: "半線性合併" }
    }
    var explanation: String {
        switch self {
        case .noFastForward: "保留每個提交，再加一個合併提交"
        case .squash: "所有提交壓成一個，主線最乾淨"
        case .rebase: "提交依序接到主線後面，不加合併提交"
        case .rebaseMerge: "先 rebase 再加合併提交，線性又看得出分支"
        }
    }
}

/// Tiny commit graph of what the target branch looks like after each strategy: grey = target, accent = this PR.
struct MergeStrategyGraph: View {
    let strategy: MergeStrategy

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, low = size.height * 0.72, high = size.height * 0.28
            let target = Color.secondary, pr = Theme.accent
            func line(_ points: [CGPoint], _ color: Color, dashed: Bool = false) {
                var path = Path(); path.addLines(points)
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dashed ? [2, 3] : []))
            }
            func dot(_ x: CGFloat, _ y: CGFloat, _ color: Color) {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(color))
            }
            line([CGPoint(x: 3, y: low), CGPoint(x: w - 3, y: low)], target.opacity(0.6))
            switch strategy {
            case .noFastForward:
                line([CGPoint(x: w * 0.15, y: low), CGPoint(x: w * 0.32, y: high), CGPoint(x: w * 0.62, y: high), CGPoint(x: w * 0.82, y: low)], pr)
                dot(w * 0.15, low, target); dot(w * 0.36, high, pr); dot(w * 0.58, high, pr); dot(w * 0.82, low, pr)
            case .squash:
                line([CGPoint(x: w * 0.15, y: low), CGPoint(x: w * 0.32, y: high), CGPoint(x: w * 0.58, y: high), CGPoint(x: w * 0.82, y: low)], pr.opacity(0.35), dashed: true)
                dot(w * 0.15, low, target); dot(w * 0.36, high, pr.opacity(0.35)); dot(w * 0.58, high, pr.opacity(0.35)); dot(w * 0.82, low, pr)
            case .rebase:
                dot(w * 0.15, low, target); dot(w * 0.42, low, pr); dot(w * 0.62, low, pr); dot(w * 0.82, low, pr)
            case .rebaseMerge:
                line([CGPoint(x: w * 0.3, y: low), CGPoint(x: w * 0.42, y: high), CGPoint(x: w * 0.66, y: high), CGPoint(x: w * 0.84, y: low)], pr)
                dot(w * 0.12, low, target); dot(w * 0.3, low, target); dot(w * 0.46, high, pr); dot(w * 0.64, high, pr); dot(w * 0.84, low, pr)
            }
        }
        .frame(width: 64, height: 30)
        .accessibilityHidden(true)
    }
}

/// Centralized review submission sheet opened directly from diff views (2-tap vote from diff).
struct SubmitReviewSheet: View {
    let model: PullRequestDetailModel
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var busyVote: Vote?

    private var myVote: Vote {
        model.pr.reviewers?.first { $0.id == session.myIdentityId }?.voteValue ?? .none
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("!\(model.pr.id)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                            if myVote != .none {
                                Pill(text: "目前：\(myVote.label)", systemImage: myVote.symbol, tint: myVote.tint)
                            }
                        }
                        Text(model.pr.title)
                            .font(.headline)
                            .lineLimit(2)
                        HStack(spacing: 12) {
                            Label(
                                model.activeCommentCount > 0 ? "\(model.activeCommentCount) 則未解決討論" : "沒有未解決討論",
                                systemImage: model.activeCommentCount > 0 ? "bubble.left.and.exclamationmark.bubble.right" : "checkmark.bubble"
                            )
                            if !model.orderedFiles.isEmpty {
                                Label(
                                    "已檢視 \(model.viewedFileCount)/\(model.orderedFiles.count)",
                                    systemImage: "checklist"
                                )
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("選擇審查結果") {
                    ForEach([Vote.approved, .approvedWithSuggestions, .waitingForAuthor, .rejected], id: \.self) { vote in
                        voteRow(vote)
                    }
                }

                if myVote != .none {
                    Section {
                        voteRow(.none)
                    }
                }

                if let error = model.actionError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("送出審查")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("關閉", role: .cancel) { dismiss() }
                        .disabled(busyVote != nil)
                }
            }
        }
        .onAppear { model.beginReviewSheet() }
        .onDisappear { model.endReviewSheet() }
        .presentationDetents([.medium, .large])
    }

    private func voteRow(_ vote: Vote) -> some View {
        let isCurrent = vote == myVote && vote != .none
        return Button {
            Task { await submit(vote) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: vote.symbol)
                    .font(.title3)
                    .foregroundStyle(vote == .none ? .secondary : vote.tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(vote.actionLabel)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(vote.actionSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if busyVote == vote {
                    ProgressView().controlSize(.small)
                } else if isCurrent {
                    Text("目前")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(vote.tint)
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(vote.tint)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busyVote != nil)
    }

    private func submit(_ vote: Vote) async {
        guard let client = session.client, let me = session.myIdentityId else { return }
        busyVote = vote
        let ok = await model.vote(vote, reviewerId: me, client: client) {
            router.publishPRMutation($0)
        }
        busyVote = nil
        if ok {
            dismiss()
        }
    }
}
