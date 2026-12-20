import SwiftUI
import AzDevOpsKit

extension Session {
    /// Label for the project capsule: the one selected project, a count, or all.
    var currentProjectLabel: String {
        if selectedProjectIds.isEmpty { return "全部專案" }
        if selectedProjectIds.count == 1, let p = projects.first(where: { selectedProjectIds.contains($0.id) }) { return p.name }
        return "\(selectedProjectIds.count) 個專案"
    }
}

/// Capsule showing the current project; opens the switcher sheet.
struct ProjectSwitcherPill: View {
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router

    var body: some View {
        Button { router.showProjects = true } label: {
            Label(session.currentProjectLabel, systemImage: "square.stack.3d.up")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切換專案，目前是 \(session.currentProjectLabel)")
    }
}

/// Sheet: choose one project or all. Rows open the project's teams and members.
struct ProjectSwitcher: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var path = NavigationPath()

    private var projects: [Project] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? session.projects : session.projects.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Button { select([]) } label: { row("全部專案", detail: "PR 與工作項目跨專案顯示；看板需要選一個專案", selected: session.selectedProjectIds.isEmpty) }.buttonStyle(.plain)
                Section("專案") {
                    ForEach(projects) { project in
                        HStack {
                            Button { select([project.id]) } label: {
                                row(project.name, detail: project.description, selected: session.selectedProjectIds == [project.id])
                            }
                            .buttonStyle(.plain)
                            Button { path.append(project) } label: { Image(systemName: "info.circle") }
                                .buttonStyle(.borderless).accessibilityLabel("專案詳情")
                        }
                    }
                }
            }
            .navigationTitle("切換專案")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜尋專案")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(for: Project.self) { ProjectDetailView(project: $0) }
            .navigationDestination(for: WorkItemRef.self) { WorkItemLoaderView(ref: $0) }
            .navigationDestination(for: TeamRoute.self) { TeamMembersView(route: $0) }
            .navigationDestination(for: IdentityRef.self) { MemberDetailView(member: $0) }
        }
        .presentationDetents([.medium, .large])
    }

    private func select(_ ids: Set<String>) {
        session.selectedProjectIds = ids
        dismiss()
    }

    private func row(_ title: String, detail: String?, selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Font.rowTitle)
                if let detail, !detail.isEmpty { Text(detail).font(Theme.Font.rowCaption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(Theme.accent).accessibilityLabel("目前選取") }
        }
        .contentShape(.rect)
    }
}
