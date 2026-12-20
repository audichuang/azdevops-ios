import SwiftUI
import AzDevOpsKit

/// Creates a card directly into a board column.
struct QuickCreateCardSheet: View {
    let model: BoardsModel
    let initialColumnId: String

    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var columnId = ""
    @State private var type = ""
    @State private var title = ""
    @State private var busy = false
    @State private var error: String?

    private var columns: [BoardColumn] { model.content?.board.columns ?? [] }
    private var column: BoardColumn? { columns.first { $0.id == columnId } }
    private var types: [String] { column.map(model.creatableTypes(in:)) ?? [] }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("欄位", selection: $columnId) { ForEach(columns) { Text($0.name).tag($0.id) } }
                    Picker("類型", selection: $type) { ForEach(types, id: \.self) { Text($0).tag($0) } }
                    TextField("卡片標題", text: $title, axis: .vertical)
                } footer: {
                    if let column, let state = column.stateMappings[type] { Text("建立後狀態為「\(state)」，放在「\(column.name)」欄。") }
                }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.voteRejected).font(.footnote) } }
            }
            .navigationTitle("新增卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("建立") { Task { await create() } }.disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty || type.isEmpty)
                }
            }
            .onAppear { columnId = columns.contains { $0.id == initialColumnId } ? initialColumnId : (columns.first?.id ?? "") }
            .onChange(of: columnId) { _, _ in if !types.contains(type) { type = types.first ?? "" } }
            .onChange(of: types) { _, new in if !new.contains(type) { type = new.first ?? "" } }
        }
        .interactiveDismissDisabled(!title.isEmpty)
    }

    private func create() async {
        guard let client = session.client, let column else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            try await model.quickCreate(title: title, type: type, column: column, client: client)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
