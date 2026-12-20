import SwiftUI
import Observation
import AzDevOpsKit

// MARK: Field pickers

struct AssigneeField: View {
    @Binding var assignee: IdentityRef?
    let members: [IdentityRef]

    var body: some View {
        NavigationLink {
            AssigneeList(selection: $assignee, members: members)
        } label: {
            LabeledContent("負責人") {
                if let assignee {
                    HStack(spacing: 6) { Avatar(identity: assignee, size: 20); Text(assignee.displayName) }
                } else {
                    Text("未指派").foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct AssigneeList: View {
    @Binding var selection: IdentityRef?
    let members: [IdentityRef]
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var shown: [IdentityRef] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return members }
        return members.filter { $0.displayName.lowercased().contains(q) || ($0.uniqueName ?? "").lowercased().contains(q) }
    }

    var body: some View {
        List {
            Button { selection = nil; dismiss() } label: {
                HStack { Text("未指派"); Spacer(); if selection == nil { Image(systemName: "checkmark") } }
            }
            ForEach(shown, id: \.id) { member in
                Button { selection = member; dismiss() } label: {
                    HStack(spacing: 10) {
                        Avatar(identity: member, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(member.displayName)
                            if let email = member.uniqueName { Text(email).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if selection?.id == member.id { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
            }
            if shown.isEmpty && !search.isEmpty { Text("找不到符合的成員").foregroundStyle(.secondary) }
        }
        .searchable(text: $search, prompt: "搜尋姓名或 Email")
        .navigationTitle("負責人")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PathPicker: View {
    let title: String
    @Binding var selection: String
    let options: [String]
    var emptyLabel: String? = nil

    var body: some View {
        Picker(title, selection: $selection) {
            if let emptyLabel { Text(emptyLabel).tag("") }
            if !selection.isEmpty, !options.contains(selection) { Text(selection).tag(selection) }
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.menu)
    }
}

struct TagEditor: View {
    @Binding var tags: [String]
    let suggestions: [String]
    @State private var input = ""

    private var matching: [String] {
        let q = input.trimmingCharacters(in: .whitespaces).lowercased()
        return suggestions.filter { s in
            !tags.contains { $0.caseInsensitiveCompare(s) == .orderedSame } && (q.isEmpty || s.lowercased().contains(q))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        Button { tags.removeAll { $0 == tag } } label: {
                            HStack(spacing: 4) { Text(tag); Image(systemName: "xmark.circle.fill") }.font(.caption.weight(.semibold))
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Theme.accent.opacity(0.12), in: .capsule)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                        .accessibilityLabel("移除標籤 \(tag)")
                    }
                }
            }
            HStack {
                TextField("新增標籤", text: $input).onSubmit(add).submitLabel(.done)
                Button("加入", action: add).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !matching.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(matching.prefix(12), id: \.self) { tag in
                            Button { tags = WorkItemDraft.adding(tag: tag, to: tags) } label: { Pill(text: tag, systemImage: "plus", tone: .neutral) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func add() { tags = WorkItemDraft.adding(tag: input, to: tags); input = "" }
}

/// Priority as a strength scale: more bars = more urgent (P1 = 4 bars). Tapping the chosen one clears it.
struct PriorityPicker: View {
    @Binding var priority: Int?

    private static func tone(_ p: Int) -> Tone { p == 1 ? .danger : p == 2 ? .warning : .neutral }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("優先順序")
                Spacer()
                Text(priority.map { "P\($0)" } ?? "未設定").foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(1...4, id: \.self) { p in
                    let on = priority == p
                    let tone = Self.tone(p)
                    Button { priority = on ? nil : p } label: {
                        HStack(spacing: 5) {
                            PriorityBars(level: 5 - p)
                            Text("P\(p)").font(.caption.weight(.semibold)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(on ? tone.text : Color.secondary)
                        .background(on ? tone.fill.opacity(0.14) : Color.clear, in: .capsule)
                        .overlay(Capsule().strokeBorder(on ? tone.fill.opacity(0.5) : Color.primary.opacity(0.12)))
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("優先順序 P\(p)")
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    .accessibilityHint(on ? "再點一次清除" : "")
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Four rising bars, `level` of them filled.
struct PriorityBars: View {
    let level: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= level ? AnyShapeStyle(.foreground) : AnyShapeStyle(.quaternary))
                    .frame(width: 3, height: 3 + CGFloat(i) * 2.5)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: Edit sheet

@MainActor @Observable
final class WorkItemEditModel {
    let baseItem: WorkItem
    var draft: WorkItemDraft
    var meta = ProjectMetadata()
    var loadingMeta = true
    var busy = false
    var error: String?

    init(item: WorkItem) {
        self.baseItem = item
        self.draft = WorkItemDraft(item: item)
    }

    var ops: [PatchOp] { draft.patchOps(from: baseItem) }
    var effortError: String? { draft.isEffortValid ? nil : "請輸入有效的數字" }
    var canSave: Bool { !busy && draft.isEffortValid && !ops.isEmpty && !draft.title.trimmingCharacters(in: .whitespaces).isEmpty }

    func loadMeta(client: AzureClient, project: String) async {
        meta = await ProjectMetadata.load(client, project: project)
        loadingMeta = false
    }

    func save(client: AzureClient, isDemo: Bool) async -> WorkItem? {
        guard draft.isEffortValid else { return nil }
        if isDemo { error = "示範資料不會送出變更。"; return nil }
        let patch = ops
        guard !patch.isEmpty else { return nil }
        busy = true; error = nil
        defer { busy = false }
        do {
            return try await client.updateWorkItem(baseItem.id, patch)
        } catch let e as APIError where e.statusCode == 412 {
            error = "此工作項目已被別人更新，請關閉後重新開啟再編輯，避免覆寫對方的修改。"
            return nil
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}

struct WorkItemEditSheet: View {
    let project: String
    let onSaved: (WorkItem) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var editModel: WorkItemEditModel

    init(item: WorkItem, project: String, onSaved: @escaping (WorkItem) -> Void) {
        self.project = project
        self.onSaved = onSaved
        _editModel = State(initialValue: WorkItemEditModel(item: item))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("標題") { TextField("標題", text: $editModel.draft.title, axis: .vertical) }
                Section("欄位") {
                    AssigneeField(assignee: $editModel.draft.assignee, members: editModel.meta.members)
                    PathPicker(title: "區域", selection: $editModel.draft.area, options: editModel.meta.areas)
                    PathPicker(title: "疊代", selection: $editModel.draft.iteration, options: editModel.meta.iterations)
                    PriorityPicker(priority: $editModel.draft.priority)
                    if editModel.baseItem.effortField != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent("點數") {
                                TextField("未設定", text: $editModel.draft.effortText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            }
                            if let effortError = editModel.effortError {
                                Text(effortError).font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                }
                Section("標籤") { TagEditor(tags: $editModel.draft.tags, suggestions: editModel.meta.tags) }
                if let error = editModel.error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.voteRejected).font(.footnote) } }
            }
            .overlay { if editModel.loadingMeta && editModel.meta.members.isEmpty { ProgressView().controlSize(.small).frame(maxHeight: .infinity, alignment: .top).padding(.top, 4) } }
            .navigationTitle("編輯 #\(editModel.baseItem.id)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { Task { await save() } }.disabled(!editModel.canSave)
                }
            }
            .task {
                guard let client = session.client else { return }
                await editModel.loadMeta(client: client, project: project)
            }
        }
        .interactiveDismissDisabled(!editModel.ops.isEmpty)
    }

    private func save() async {
        guard let client = session.client else { return }
        if let updated = await editModel.save(client: client, isDemo: session.isDemo) {
            onSaved(updated)
            dismiss()
        }
    }
}

// MARK: Create sheet

@MainActor @Observable
final class NewWorkItemModel {
    var project = ""
    var meta = ProjectMetadata()
    var type = ""
    var title = ""
    var description = ""
    var assignee: IdentityRef?
    var area = ""
    var iteration = ""
    var priority: Int?
    var tags: [String] = []
    var loadingMeta = false
    var busy = false
    var error: String?

    private var lastStartedProject: String?
    private var readyProject: String?
    private var metaGeneration = 0

    var canCreate: Bool {
        !busy && !loadingMeta && !project.isEmpty && readyProject == project && !type.isEmpty && !title.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func loadMeta(client: AzureClient) async {
        let targetProject = project
        guard !targetProject.isEmpty else {
            metaGeneration += 1
            meta = ProjectMetadata()
            type = ""
            readyProject = nil
            loadingMeta = false
            return
        }
        metaGeneration += 1
        let gen = metaGeneration
        let isProjectSwitch = lastStartedProject != nil && lastStartedProject != targetProject
        lastStartedProject = targetProject
        readyProject = nil
        loadingMeta = true

        if isProjectSwitch {
            type = ""
            assignee = nil
            area = ""
            iteration = ""
            tags = []
            meta = ProjectMetadata()
        } else if type.isEmpty {
            meta = ProjectMetadata()
        }

        let loaded = await ProjectMetadata.load(client, project: targetProject)
        guard !Task.isCancelled, gen == metaGeneration, project == targetProject else { return }

        meta = loaded
        readyProject = targetProject
        if !loaded.creatableTypes.contains(where: { $0.name == type }) {
            type = loaded.defaultType ?? ""
        }
        loadingMeta = false
    }

    func create(client: AzureClient, isDemo: Bool) async -> WorkItem? {
        if isDemo { error = "示範資料不會送出變更。"; return nil }
        guard canCreate else { return nil }
        busy = true; error = nil
        defer { busy = false }
        let fields: [String: String] = [
            "System.Title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "System.AssignedTo": assignee.map { $0.uniqueName ?? $0.displayName } ?? "",
            "System.AreaPath": area, "System.IterationPath": iteration,
            "Microsoft.VSTS.Common.Priority": priority.map(String.init) ?? "",
            "System.Tags": tags.joined(separator: "; "),
        ]
        do {
            return try await client.createWorkItem(project: project, type: type, fields: fields, markdownDescription: description)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}

struct NewWorkItemSheet: View {
    let projects: [Project]
    var initialProject: String? = nil
    let onCreated: (WorkItem) -> Void

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var form = NewWorkItemModel()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("專案", selection: $form.project) { ForEach(projects) { Text($0.name).tag($0.name) } }
                    Picker("類型", selection: $form.type) { ForEach(form.meta.creatableTypes) { Text($0.name).tag($0.name) } }
                    TextField("標題", text: $form.title, axis: .vertical)
                }
                Section("描述") {
                    NavigationLink {
                        MarkdownEditor(text: $form.description, placeholder: "用 Markdown 撰寫描述…").padding()
                            .navigationTitle("描述").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Text(form.description.isEmpty ? "新增描述" : form.description).lineLimit(2).foregroundStyle(form.description.isEmpty ? .secondary : .primary)
                    }
                }
                Section("欄位") {
                    AssigneeField(assignee: $form.assignee, members: form.meta.members)
                    PathPicker(title: "區域", selection: $form.area, options: form.meta.areas, emptyLabel: "預設")
                    PathPicker(title: "疊代", selection: $form.iteration, options: form.meta.iterations, emptyLabel: "預設")
                    PriorityPicker(priority: $form.priority)
                }
                Section("標籤") { TagEditor(tags: $form.tags, suggestions: form.meta.tags) }
                if let error = form.error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.voteRejected).font(.footnote) } }
            }
            .navigationTitle("新增工作項目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("建立") { Task { await create() } }.disabled(!form.canCreate) }
            }
            .task(id: projects.count) {
                if form.project.isEmpty { form.project = initialProject.flatMap { n in projects.first { $0.name == n }?.name } ?? projects.first?.name ?? "" }
            }
            .task(id: form.project) {
                guard let client = session.client else { return }
                await form.loadMeta(client: client)
            }
        }
        .interactiveDismissDisabled(!form.title.isEmpty || !form.description.isEmpty)
    }

    private func create() async {
        guard let client = session.client else { return }
        if let item = await form.create(client: client, isDemo: session.isDemo) {
            onCreated(item)
            dismiss()
        }
    }
}
