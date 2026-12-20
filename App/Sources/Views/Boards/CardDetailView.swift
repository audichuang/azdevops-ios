import SwiftUI
import AzDevOpsKit

struct CardDetailView: View {
    let initialItem: WorkItem
    let fallbackProject: String
    let typeInfo: WorkItemTypeInfo?
    let typeColor: Color
    let typeSymbol: String
    let stateColorProvider: (String, String) -> Color
    let onUpdated: (WorkItem, Bool) -> Void
    var isInspector: Bool = false
    var onClose: (() -> Void)? = nil
    /// Opens parent/child/related rows in place; nil pushes a WorkItemRef onto the surrounding NavigationStack.
    var onOpenItem: ((Int) -> Void)? = nil

    @Environment(Session.self) private var session
    @State private var model: CardDetailModel
    @State private var editingField: EditingField?
    @State private var showCommentComposer = false
    @State private var editingItem: WorkItem?
    @State private var showAllHistory = false

    struct ItemTaskKey: Hashable {
        let id: Int
        let rev: Int?
    }

    struct EditingField: Identifiable, Hashable {
        let descriptor: RichTextFieldDescriptor
        let initialText: String
        let initialRev: Int?
        var id: String { descriptor.id }
    }

    init(
        item: WorkItem,
        fallbackProject: String,
        typeInfo: WorkItemTypeInfo?,
        typeColor: Color,
        typeSymbol: String,
        stateColorProvider: @escaping (String, String) -> Color,
        onUpdated: @escaping (WorkItem, Bool) -> Void,
        isInspector: Bool = false,
        onClose: (() -> Void)? = nil,
        onOpenItem: ((Int) -> Void)? = nil
    ) {
        self.onOpenItem = onOpenItem
        self.initialItem = item
        self.fallbackProject = fallbackProject
        self.typeInfo = typeInfo
        self.typeColor = typeColor
        self.typeSymbol = typeSymbol
        self.stateColorProvider = stateColorProvider
        self.onUpdated = onUpdated
        self.isInspector = isInspector
        self.onClose = onClose
        _model = State(initialValue: CardDetailModel(item: item))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                metadataCard

                if let error = model.error {
                    ErrorBanner(error: error) { Task { await reload() } }
                } else if model.loading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                } else {
                    richTextSections
                    linksSection
                    commentsSection
                    historySection
                }
            }
            .padding()
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-scrollBottom") ? .bottom : .top)
        .navigationTitle(Text(verbatim: "#\(model.item.id)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isInspector { toolbar }
        }
        .refreshable { await reload() }
        .task(id: ItemTaskKey(id: initialItem.id, rev: initialItem.rev)) { await reload() }
        .onChange(of: initialItem) { _, updated in
            if updated.rev == model.item.rev, updated.state != model.item.state {
                model.item = model.item.withFields(["System.State": .string(updated.state)])
            }
        }
        .sheet(item: $editingField) { target in
            MarkdownFieldEditorSheet(
                title: target.descriptor.title,
                initialText: target.initialText,
                initialRev: target.initialRev
            ) { newText, expectedRev in
                guard let client = session.client else { return }
                let updated = try await model.saveMarkdownFieldThrowing(
                    target.descriptor.referenceName,
                    text: newText,
                    expectedRev: expectedRev,
                    client: client
                )
                onUpdated(updated, false)
            }
        }
        .sheet(item: $editingItem) { target in
            WorkItemEditSheet(item: target, project: model.projectName(fallback: fallbackProject)) { updated in
                model.item = updated
                onUpdated(updated, false)
                Task { await reload() }
            }
        }
        .sheet(isPresented: $showCommentComposer) {
            WorkItemCommentComposer { markdown in
                guard let client = session.client else { return }
                try await model.addComment(markdown, client: client, fallbackProject: fallbackProject)
            }
        }
        .alert(
            "操作未送出",
            isPresented: Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })
        ) {
            Button("好") {}
        } message: {
            Text(model.actionError ?? "")
        }
    }

    private func reload() async {
        guard let client = session.client else { return }
        await model.load(client, fallbackProject: fallbackProject, cachedTypeInfo: typeInfo)
        await model.loadExtras(client)
    }

    // MARK: Header

    private var headerSection: some View {
        let item = model.item
        return VStack(alignment: .leading, spacing: 12) {
            if isInspector {
                HStack(spacing: 10) {
                    Pill(text: item.type, systemImage: typeSymbol, tint: typeColor)
                    Text(verbatim: "#\(item.id)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let url = webURL {
                        ShareLink(item: url) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline.weight(.medium))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("分享連結")
                    }
                    if let onClose {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("關閉")
                    }
                }
            }

            HStack(spacing: 8) {
                if !isInspector {
                    Pill(text: item.type, systemImage: typeSymbol, tint: typeColor)
                    Text(verbatim: "#\(item.id)")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                stateMenu
                Button { editingItem = model.item } label: { Label("編輯", systemImage: "pencil").font(.caption.weight(.semibold)) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                    .disabled(!model.canEditFields)
                if isInspector { Spacer() }
            }

            stateTrack

            Text(item.title)
                .font(.title2.bold())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if !item.tags.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(item.tags, id: \.self) { tag in
                        Pill(text: tag, systemImage: "tag", tone: .info)
                    }
                }
            }
        }
    }

    private func setState(_ stateName: String) {
        Task {
            guard let client = session.client else { return }
            if let updated = await model.changeState(to: stateName, client: client) {
                onUpdated(updated, true)
            }
        }
    }

    /// The workflow drawn as stops on a line, in the server's state order; tap a stop to move there.
    /// Removed states stay in the menu only. Long workflows (over 5 stops) skip the track, the menu still covers them.
    @ViewBuilder private var stateTrack: some View {
        let flow = model.states.filter { $0.category?.lowercased() != "removed" }
        let currentIndex = flow.firstIndex { $0.name.caseInsensitiveCompare(model.item.state) == .orderedSame }
        if (2...5).contains(flow.count), let currentIndex {
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(flow.enumerated()), id: \.offset) { index, state in
                    let tint = stateColorProvider(state.name, model.item.type)
                    let reached = index <= currentIndex
                    let trail = stateColorProvider(model.item.state, model.item.type)
                    Button { if index != currentIndex { setState(state.name) } } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                HStack(spacing: 0) {
                                    Rectangle().fill(index == 0 ? .clear : (reached ? trail.opacity(0.6) : Color.primary.opacity(0.12)))
                                    Rectangle().fill(index == flow.count - 1 ? .clear : (index < currentIndex ? trail.opacity(0.6) : Color.primary.opacity(0.12)))
                                }
                                .frame(height: 2)
                                if index == currentIndex {
                                    Circle().fill(tint).frame(width: 14, height: 14)
                                        .overlay(Circle().strokeBorder(.background, lineWidth: 2))
                                        .overlay(Circle().strokeBorder(tint.opacity(0.35), lineWidth: 5).padding(-4))
                                } else {
                                    Circle().fill(reached ? trail : Color(.systemBackground)).frame(width: 10, height: 10)
                                        .overlay(Circle().strokeBorder(reached ? trail : Color.primary.opacity(0.25), lineWidth: 1.5))
                                }
                            }
                            .frame(height: 18)
                            Text(state.name)
                                .font(.caption2.weight(index == currentIndex ? .bold : .regular))
                                .foregroundStyle(index == currentIndex ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.name)
                    .accessibilityValue(index == currentIndex ? "目前狀態" : "")
                    .accessibilityHint(index == currentIndex ? "" : "移到這個狀態")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var stateMenu: some View {
        let current = model.item.state
        let tint = stateColorProvider(current, model.item.type)
        let choices = model.states.isEmpty ? [current] : model.states.map(\.name)

        return Menu {
            ForEach(choices, id: \.self) { stateName in
                Button {
                    setState(stateName)
                } label: {
                    if stateName == current {
                        Label(stateName, systemImage: "checkmark")
                    } else {
                        Text(stateName)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(current).font(.caption.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: .capsule)
        }
        .accessibilityLabel("狀態：\(current)")
    }

    // MARK: Metadata

    private var metadataCard: some View {
        Card(title: "資訊") {
            VStack(spacing: 10) {
                metaRow("負責人") {
                    if let assignee = model.item.assignedTo {
                        HStack(spacing: 8) {
                            Avatar(identity: assignee, size: 22)
                            Text(assignee.displayName).font(.subheadline)
                        }
                    } else {
                        Text("未指派").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if let area = model.areaPath, !area.isEmpty {
                    Divider()
                    metaRow("區域") {
                        Text(area).font(.subheadline).multilineTextAlignment(.trailing)
                    }
                }
                if let iteration = model.iterationPath, !iteration.isEmpty {
                    Divider()
                    metaRow("疊代") {
                        Text(iteration).font(.subheadline).multilineTextAlignment(.trailing)
                    }
                }
                if model.priority != nil || model.effort != nil {
                    Divider()
                    metaRow("優先與點數") {
                        HStack(spacing: 6) {
                            if let p = model.priority {
                                Pill(text: "P\(p)", tone: p == 1 ? .danger : (p == 2 ? .warning : .neutral))
                            }
                            if let e = model.effort, e > 0 {
                                let formatted = e.rounded() == e ? "\(Int(e)) 點" : String(format: "%.1f 點", e)
                                Pill(text: formatted, tone: .neutral)
                            }
                        }
                    }
                }
            }
        }
    }

    private func metaRow<V: View>(_ label: String, @ViewBuilder value: () -> V) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value()
        }
    }

    // MARK: Rich text fields

    @ViewBuilder
    private var richTextSections: some View {
        let fields = model.presentRichTextFields
        if fields.isEmpty {
            Card(title: "描述") {
                emptyDescription
            }
        } else {
            ForEach(fields, id: \.descriptor.id) { entry in
                richTextCard(entry.descriptor, text: entry.text, isMarkdown: entry.isMarkdown)
            }
        }
    }

    @ViewBuilder private var emptyDescription: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("沒有描述").foregroundStyle(.secondary)
            switch CardDetailModel.emptyDescriptionAction(for: model.item) {
            case .addMarkdown:
                Button {
                    editingField = EditingField(descriptor: RichTextFieldDescriptor.supported[0], initialText: "", initialRev: model.item.rev)
                } label: { Label("新增描述", systemImage: "square.and.pencil") }
                    .buttonStyle(.bordered)
                    .disabled(!model.canEditFields)
            case .openInAzure:
                Text("這張卡的描述欄位還沒有 Markdown 格式。App 不會更改欄位格式，所以請在 Azure DevOps 網頁版寫第一段描述。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let url = webURL {
                    Link(destination: url) { Label("在 Azure DevOps 開啟", systemImage: "safari") }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func richTextCard(_ descriptor: RichTextFieldDescriptor, text: String, isMarkdown: Bool) -> some View {
        Card(title: descriptor.title) {
            VStack(alignment: .leading, spacing: 10) {
                RichTextView(
                    text: text,
                    format: isMarkdown ? .markdown : .html,
                    onToggleTask: isMarkdown ? { line, checked in
                        Task {
                            guard let client = session.client else { return }
                            if let updated = await model.toggleCheckbox(field: descriptor.referenceName, line: line, checked: checked, client: client) {
                                onUpdated(updated, false)
                            }
                        }
                    } : nil
                )
                if !isMarkdown {
                    Label("HTML 欄位，請在網頁版編輯", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isMarkdown {
                Button {
                    editingField = EditingField(descriptor: descriptor, initialText: text, initialRev: model.item.rev)
                } label: {
                    Label("編輯", systemImage: "pencil")
                        .font(.subheadline.weight(.medium))
                }
                .padding(.top, 15)
                .padding(.trailing, 16)
            }
        }
    }

    // MARK: Comments

    private var commentsSection: some View {
        Card(title: "留言", trailing: model.comments.isEmpty ? nil : "\(model.comments.count) 則") {
            if model.loadingComments && model.comments.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else if let commentsError = model.commentsError {
                VStack(alignment: .leading, spacing: 8) {
                    Label("無法載入留言：\(commentsError.localizedDescription)", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("重試") {
                        Task {
                            guard let client = session.client else { return }
                            await model.reloadComments(client, fallbackProject: fallbackProject)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if model.comments.isEmpty {
                Text("還沒有留言").foregroundStyle(.secondary)
            }

            if !model.comments.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.comments) { comment in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Avatar(identity: comment.createdBy, size: 26)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(comment.createdBy.displayName).font(.subheadline.weight(.semibold))
                                    Text(comment.createdDate.relative).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            RichTextView(
                                text: comment.text,
                                format: comment.isMarkdown ? .markdown : .html,
                                compact: true
                            )
                        }
                        .padding(12)
                        .background(.fill.quinary, in: .rect(cornerRadius: 14))
                    }
                }
            }

            Button {
                showCommentComposer = true
            } label: {
                Label("新增留言", systemImage: "plus.bubble")
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
    }

    // MARK: Links and history

    @ViewBuilder
    private var linksSection: some View {
        if !model.links.isEmpty {
            Card(title: "相關項目", trailing: "\(model.links.count) 項") {
                VStack(spacing: 0) {
                    ForEach(Array(model.links.enumerated()), id: \.offset) { index, link in
                        if index > 0 { Divider() }
                        linkRow(link.kind, link.item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func linkRow(_ kind: LinkKind, _ other: WorkItem) -> some View {
        let style = WorkItemStyle()
        let row = HStack(spacing: 10) {
            Text(kind == .parent ? "上層" : (kind == .child ? "下層" : "相關")).font(.caption).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            RoundedRectangle(cornerRadius: 2).fill(style.typeColor(for: other.type)).frame(width: 4, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(other.title).font(.subheadline).lineLimit(2)
                Text(verbatim: "#\(other.id) · \(other.type)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Pill(text: other.state, tint: stateColorProvider(other.state, other.type))
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
        if let onOpenItem {
            Button { onOpenItem(other.id) } label: { row }.buttonStyle(.plain)
        } else {
            // Every host stack registers a WorkItemRef destination (see WorkItemLoaderView).
            NavigationLink(value: WorkItemRef(id: other.id, project: other.project.isEmpty ? fallbackProject : other.project)) { row }.buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var historySection: some View {
        let entries = model.history.reversed().compactMap { update -> (WorkItemUpdate, [String])? in
            let lines = HistoryFormat.lines(for: update)
            return lines.isEmpty ? nil : (update, lines)
        }
        if !entries.isEmpty {
            let shown = showAllHistory ? entries : Array(entries.prefix(5))
            Card(title: "歷程", trailing: "\(entries.count) 則") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(shown, id: \.0.id) { update, lines in
                        HStack(alignment: .top, spacing: 8) {
                            Avatar(identity: update.revisedBy, size: 22)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(update.revisedBy?.displayName ?? "").font(.footnote.weight(.semibold))
                                    if let date = update.when { Text(date.relative).font(.caption).foregroundStyle(.secondary) }
                                }
                                ForEach(lines, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    if entries.count > 5 {
                        Button(showAllHistory ? "收合" : "顯示全部 \(entries.count) 則") { showAllHistory.toggle() }.font(.footnote)
                    }
                }
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let url = webURL {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: url) {
                    Label("分享連結", systemImage: "square.and.arrow.up")
                }
            }
        }
        if let onClose {
            ToolbarItem(placement: .cancellationAction) {
                Button("關閉", systemImage: "xmark", action: onClose)
            }
        }
    }

    private var webURL: URL? {
        guard let client = session.client else { return nil }
        let project = model.projectName(fallback: fallbackProject)
        guard !project.isEmpty else { return nil }
        return client.base.appending(path: project).appending(path: "_workitems/edit/\(model.item.id)")
    }
}

// MARK: Editors

private struct MarkdownFieldEditorSheet: View {
    let title: String
    let onSave: (String, Int?) async throws -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var baselineText: String
    @State private var baseRev: Int?
    @State private var busy = false
    @State private var error: String?
    @State private var conflict: FieldConflictError?
    @State private var showConflictAlert = false
    @State private var showLatestSheet = false

    init(title: String, initialText: String, initialRev: Int?, onSave: @escaping (String, Int?) async throws -> Void) {
        self.title = title
        self.onSave = onSave
        _text = State(initialValue: initialText)
        _baselineText = State(initialValue: initialText)
        _baseRev = State(initialValue: initialRev)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let conflict {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("這個欄位已被其他人更新，你的草稿已保留。", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.voteWaiting)
                        if conflict.latestText != nil {
                            HStack(spacing: 12) {
                                Button("檢視最新內容") { showLatestSheet = true }
                                    .font(.footnote.weight(.medium))
                                Button("載入最新內容（捨棄草稿）", role: .destructive) { reloadWithLatest() }
                                    .font(.footnote.weight(.medium))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Theme.voteWaiting.opacity(0.12), in: .rect(cornerRadius: 12))
                }
                MarkdownEditor(text: $text)
            }
            .padding()
            .navigationTitle("編輯\(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        Task { await save() }
                    }
                    .disabled(busy || text == baselineText)
                }
            }
            .alert("儲存失敗", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") {}
            } message: {
                Text(error ?? "")
            }
            .alert("欄位已被其他人更新", isPresented: $showConflictAlert) {
                if conflict?.latestText != nil {
                    Button("檢視最新內容") { showLatestSheet = true }
                    Button("載入最新內容（捨棄草稿）", role: .destructive) { reloadWithLatest() }
                }
                Button("保留草稿", role: .cancel) {}
            } message: {
                Text(conflict?.errorDescription ?? "這個欄位已被其他人更新。")
            }
            .sheet(isPresented: $showLatestSheet) {
                NavigationStack {
                    ScrollView {
                        Text(conflict?.latestText ?? "")
                            .font(.body.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding()
                    }
                    .navigationTitle("最新\(title)")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("關閉") { showLatestSheet = false }
                        }
                        if let latest = conflict?.latestText {
                            ToolbarItem(placement: .primaryAction) {
                                Button("複製") { UIPasteboard.general.string = latest }
                            }
                        }
                    }
                }
            }
        }
        .interactiveDismissDisabled(text != baselineText)
    }

    private func reloadWithLatest() {
        guard let latest = conflict?.latestText else { return }
        text = latest
        baselineText = latest
        baseRev = conflict?.latestRev
        conflict = nil
    }

    private func save() async {
        if session.isDemo {
            error = "示範資料不會送出變更。"
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await onSave(text, baseRev)
            dismiss()
        } catch let conflictError as FieldConflictError {
            conflict = conflictError
            showConflictAlert = true
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct WorkItemCommentComposer: View {
    let onSubmit: (String) async throws -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            MarkdownEditor(text: $text, placeholder: "用 Markdown 撰寫留言…")
                .padding()
                .navigationTitle("新增留言")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("送出") {
                            Task { await submit() }
                        }
                        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .alert("送出失敗", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("好") {}
                } message: {
                    Text(error ?? "")
                }
        }
        .interactiveDismissDisabled(!text.isEmpty)
    }

    private func submit() async {
        if session.isDemo {
            error = "示範資料不會送出變更。"
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await onSubmit(text)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
