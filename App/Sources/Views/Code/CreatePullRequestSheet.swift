import SwiftUI
import AzDevOpsKit

struct CreatePullRequestSheet: View {
    enum Outcome {
        case created(PullRequest)
        case existing(PullRequest)
    }

    let onComplete: (Outcome) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var model: CreatePullRequestModel
    @State private var showAllCommits = false

    init(browser: CodeBrowser, sourceBranch: GitRef, onComplete: @escaping (Outcome) -> Void) {
        self.onComplete = onComplete
        _model = State(initialValue: CreatePullRequestModel(
            repo: browser.repo,
            sourceBranch: sourceBranch,
            branches: browser.orderedBranches,
            stats: browser.stats[sourceBranch.shortName],
            client: browser.client
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let existing = model.existingPR {
                    existingPRSection(existing)
                }

                if model.needsVerificationBeforeRetry {
                    verificationSection
                }

                branchesSection
                detailsSection
                reviewersSection
                workItemsSection
                previewSection

                if let error = model.submitError, !model.needsVerificationBeforeRetry {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .disabled(model.saving)
            .navigationTitle("建立 Pull Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                        .disabled(model.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.saving {
                        ProgressView()
                    } else {
                        Button("建立") {
                            Task {
                                if let created = await model.submit(isDemo: session.isDemo) {
                                    onComplete(.created(created))
                                    dismiss()
                                }
                            }
                        }
                        .disabled(!model.canSubmit)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toastMessage {
                    toastView(toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 16)
                }
            }
            .animation(.snappy, value: model.toastMessage)
            .task { await model.loadMembers() }
            .task(id: model.targetBranch?.name) { await model.loadComparison() }
            .task(id: model.toastMessage) {
                guard model.toastMessage != nil else { return }
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { model.toastMessage = nil }
            }
        }
        .interactiveDismissDisabled(model.saving || model.hasUnsavedInput)
    }

    // MARK: - Sections

    private func existingPRSection(_ pr: PullRequest) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.pull")
                        .foregroundStyle(.blue)
                        .font(.headline)
                    Text("已有進行中的 Pull Request")
                        .font(.headline)
                    Spacer()
                    if pr.isDraft == true {
                        Pill(text: "草稿", systemImage: "pencil", tint: .secondary)
                    }
                }
                Text("!\(pr.pullRequestId) · \(pr.title)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button {
                    onComplete(.existing(pr))
                    dismiss()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square")
                        Text("開啟現有 PR")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.vertical, 4)
        }
    }

    private var verificationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(model.submitError ?? "無法確認伺服器是否已建立 PR。", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .font(.subheadline)
                Button {
                    Task { await model.verifyAfterUnknownResult() }
                } label: {
                    if model.verifying {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text("重新檢查現有 PR")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.verifying)
            }
            .padding(.vertical, 4)
        }
    }

    // Drawn as a route (source → target) rather than two form rows, so the direction of the merge reads at a glance.
    private var branchesSection: some View {
        Section("分支") {
            VStack(alignment: .leading, spacing: 0) {
                branchNode(model.sourceBranch.shortName, caption: "從", filled: false)
                HStack(spacing: 12) {
                    VStack(spacing: 0) {
                        Rectangle().fill(Theme.accent.opacity(0.45)).frame(width: 2)
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Theme.accent)
                    }
                    .frame(width: 22)
                    flowSummary
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                if model.availableTargets.isEmpty {
                    branchNode("沒有其他分支", caption: "合併到", filled: true)
                        .foregroundStyle(.secondary)
                } else {
                    Menu {
                        Picker("目標分支", selection: $model.targetBranch) {
                            ForEach(model.availableTargets) { branch in
                                let suffix = branch.name == model.repo.defaultBranch ? "（預設）" : ""
                                Text(branch.shortName + suffix).tag(Optional(branch))
                            }
                        }
                    } label: {
                        branchNode(model.targetBranch?.shortName ?? "選擇目標分支", caption: "合併到", filled: true, menu: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("目標分支，\(model.targetBranch?.shortName ?? "未選擇")")
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func branchNode(_ name: String, caption: String, filled: Bool, menu: Bool = false) -> some View {
        HStack(spacing: 12) {
            Group {
                if filled { Circle().fill(Theme.accent) }
                else { Circle().strokeBorder(Theme.accent, lineWidth: 2.5) }
            }
            .frame(width: 16, height: 16)
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text(name)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if menu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }

    /// What travels along the route: commits ahead and files changed.
    @ViewBuilder private var flowSummary: some View {
        if model.loadingComparison {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("比對中…")
            }
            .font(.caption).foregroundStyle(.secondary)
        } else {
            let commits = model.commitsAhead.count
            HStack(spacing: 4) {
                Text("\(commits) 個提交")
                if let diff = model.diffSummary {
                    Text("·")
                    Text("\(diff.changedFileCount)\(diff.allChangesIncluded ? "" : "+") 個檔案")
                }
            }
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(commits == 0 ? Color.secondary : Theme.accent)
        }
    }

    private var detailsSection: some View {
        Section("內容") {
            TextField(
                "標題",
                text: Binding(
                    get: { model.title },
                    set: { model.updateTitleFromUser($0) }
                ),
                axis: .vertical
            )
            .lineLimit(1...3)

            Toggle("建立為草稿", isOn: $model.isDraft)

            NavigationLink {
                MarkdownEditor(text: $model.description, placeholder: "用 Markdown 撰寫 PR 描述…")
                    .padding()
                    .navigationTitle("描述")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("描述")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(model.description.isEmpty ? "新增描述（選填，支援 Markdown）" : model.description)
                        .lineLimit(3)
                        .foregroundStyle(model.description.isEmpty ? .tertiary : .primary)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var reviewersSection: some View {
        Section("審查者（選填）") {
            NavigationLink {
                ReviewerPickerView(
                    members: model.members,
                    loading: model.loadingMembers,
                    selectedIds: $model.selectedReviewerIds
                )
            } label: {
                LabeledContent("選擇審查者") {
                    if model.loadingMembers && model.members.isEmpty {
                        ProgressView().controlSize(.small)
                    } else if model.selectedReviewers.isEmpty {
                        Text("未選擇").foregroundStyle(.secondary)
                    } else {
                        Text("\(model.selectedReviewers.count) 位").foregroundStyle(.secondary)
                    }
                }
            }

            if !model.selectedReviewers.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(model.selectedReviewers, id: \.id) { member in
                        Button {
                            model.toggleReviewer(member.id)
                        } label: {
                            HStack(spacing: 5) {
                                Avatar(identity: member, size: 18)
                                Text(member.displayName).lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.fill.tertiary, in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("移除審查者 \(member.displayName)")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var workItemsSection: some View {
        Section("關聯工作項目（選填）") {
            HStack(spacing: 8) {
                TextField("輸入工作項目 ID（例如 12）", text: $model.workItemQuery)
                    .keyboardType(.numberPad)
                    .submitLabel(.search)
                    .onSubmit { if !model.addingWorkItem { Task { await model.addWorkItem() } } }
                    .onChange(of: model.workItemQuery) { model.workItemError = nil }

                if model.addingWorkItem {
                    ProgressView().controlSize(.small)
                } else {
                    Button("加入") {
                        Task { await model.addWorkItem() }
                    }
                    .disabled(model.workItemQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if let error = model.workItemError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }

            ForEach(model.linkedWorkItems) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("#\(item.id)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                            if !item.type.isEmpty {
                                Pill(text: item.type, tint: .blue)
                            }
                        }
                        Text(item.title)
                            .font(.subheadline)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 6)
                    Button {
                        model.removeWorkItem(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除工作項目 #\(item.id)")
                }
            }
        }
    }

    private var previewSection: some View {
        Section("變更預覽") {
            if model.loadingComparison {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在載入領先提交與變更檔案…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                if let error = model.comparisonError {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                } else if model.commitsAhead.isEmpty {
                    Text("來源分支目前沒有領先目標分支的提交。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    let visible = showAllCommits ? model.commitsAhead : Array(model.commitsAhead.prefix(5))
                    ForEach(visible) { commit in
                        HStack(alignment: .top, spacing: 8) {
                            Text(String(commit.commitId.prefix(7)))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(commit.subject)
                                    .font(.subheadline)
                                    .lineLimit(2)
                                HStack(spacing: 6) {
                                    Text(commit.authorIdentity.displayName)
                                    if let date = commit.author?.date {
                                        Text("·")
                                        Text(date.relative)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if model.commitsAhead.count > 5 {
                        Button(showAllCommits ? "收合提交清單" : "顯示全部 \(model.commitsAhead.count) 個提交") {
                            showAllCommits.toggle()
                        }
                        .font(.footnote)
                    }
                }
            }
        }
    }

    private func toastView(_ message: String) -> some View {
        Label(message, systemImage: "info.circle.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.82), in: .capsule)
            .shadow(radius: 8, y: 4)
            .onTapGesture { model.toastMessage = nil }
    }
}

private struct ReviewerPickerView: View {
    let members: [IdentityRef]
    let loading: Bool
    @Binding var selectedIds: Set<String>
    @State private var search = ""

    private var filtered: [IdentityRef] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return members }
        return members.filter {
            $0.displayName.lowercased().contains(q)
                || ($0.uniqueName ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            if loading && members.isEmpty {
                ProgressView().frame(maxWidth: .infinity)
            } else if filtered.isEmpty {
                Text(search.isEmpty ? "沒有可用的專案成員" : "找不到符合的成員")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filtered, id: \.id) { member in
                    Button {
                        if !selectedIds.insert(member.id).inserted {
                            selectedIds.remove(member.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Avatar(identity: member, size: 30)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(member.displayName)
                                if let email = member.uniqueName {
                                    Text(email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if selectedIds.contains(member.id) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .fontWeight(.semibold)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .searchable(text: $search, prompt: "搜尋姓名或 Email")
        .navigationTitle("選擇審查者")
        .navigationBarTitleDisplayMode(.inline)
    }
}
