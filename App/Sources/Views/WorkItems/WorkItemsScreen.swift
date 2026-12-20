import SwiftUI
import Observation
import AzDevOpsKit

extension WorkItemScope {
    var title: String {
        switch self {
        case .assignedToMe: "指派給我"
        case .createdByMe: "我建立的"
        case .followed: "我關注的"
        case .recent: "最近更新"
        case .all: "全部"
        }
    }
}

@MainActor @Observable
final class WorkItemsModel {
    enum Mode: String, CaseIterable, Identifiable {
        case items = "項目", queries = "查詢", sprints = "衝刺"
        var id: String { rawValue }
    }

    var mode: Mode = .items
    var scope: WorkItemScope = .assignedToMe
    var filter = WorkItemListFilter()
    var state: Loadable<[WorkItem]> = .loading
    var styles: [String: WorkItemStyle] = [:]
    var selected: WorkItem?
    var selectedSprint: TeamIteration?
    var sprintContext: SprintContext?
    var showNew = false

    private var launchHandled = false

    func style(for item: WorkItem) -> WorkItemStyle { styles[item.project] ?? WorkItemStyle() }

    func load(_ client: AzureClient, projects: [String]) async {
        if state.value == nil { state = .loading }
        do {
            let items = try await client.listWorkItems(scope: scope, projects: projects)
            styles = await StyleCache.styles(client, projects: Set(items.map(\.project)).filter { !$0.isEmpty })
            state = .loaded(items)
            await handleLaunchArguments(client, items: items)
        } catch {
            if !(error is CancellationError) { state = .failed(error) }
        }
    }

    /// Bumped on every edit, including items outside the assigned list, so saved-query results can re-run.
    var editVersion = 0

    func replace(_ updated: WorkItem) {
        editVersion += 1
        guard case var .loaded(items) = state, let i = items.firstIndex(where: { $0.id == updated.id }) else { return }
        items[i] = updated
        state = .loaded(items)
        if selected?.id == updated.id { selected = updated }
    }

    func clearSprintSelection() {
        selectedSprint = nil
        sprintContext = nil
    }

    func updateSprintContext(project: Project, team: Team) {
        let next = SprintContext(project: project, team: team)
        if sprintContext != next {
            selectedSprint = nil
            sprintContext = next
        }
    }

    /// Screenshot hooks: -wiMode, -wiScope, -openWorkItem, -newWorkItem.
    private func handleLaunchArguments(_ client: AzureClient, items: [WorkItem]) async {
        guard !launchHandled else { return }
        launchHandled = true
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if let s = value("-wiScope"), let sc = WorkItemScope(rawValue: s) { scope = sc }
        if let raw = value("-openWorkItem"), let id = Int(raw) {
            if let found = items.first(where: { $0.id == id }) { selected = found }
            else { selected = (try? await client.workItems(ids: [id], fields: WorkItem.listFields))?.first }
        }
        if args.contains("-newWorkItem") { showNew = true }
    }
}

/// Work item lists (items, saved queries, sprints). Lives inside the NavigationStack that WorkScreen provides:
/// a tapped row pushes its detail in the same column.
struct WorkItemsScreen: View {
    let mode: WorkItemsModel.Mode
    /// iPad sidebar leaves (指派給我、最近更新) fix the scope; nil shows the scope chips.
    var fixedScope: WorkItemScope? = nil
    @Environment(Session.self) private var session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model = WorkItemsModel()

    var body: some View {
        sidebar
            .navigationTitle(fixedScope?.title ?? "工作項目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SettingsAvatarButton() }
            .toolbar { toolbar }
            .safeAreaInset(edge: .top, spacing: 0) { if mode == .items && fixedScope == nil { header } }
            .navigationDestination(for: WorkItemRef.self) { ref in
                WorkItemLoaderView(ref: ref, onChanged: { model.replace($0) })
            }
            .navigationDestination(item: $model.selected) { item in
                WorkItemLoaderView(ref: WorkItemRef(item), initial: item, onChanged: { model.replace($0) }).id(item.id)
            }
            .navigationDestination(item: $model.selectedSprint) { sprint in
                if let ctx = model.sprintContext {
                    SprintDetailView(iteration: sprint, context: ctx).id(SprintDetailKey(teamId: ctx.team.id, sprintId: sprint.id))
                }
            }
            .onChange(of: mode, initial: true) { _, new in model.mode = new }
            .onChange(of: fixedScope, initial: true) { _, new in if let new { model.scope = new } }
            .sheet(isPresented: $model.showNew) {
            NewWorkItemSheet(projects: session.visibleProjects) { created in
                model.selected = created
                Task { await reload() }
            }
        }
        .task(id: LoadKey(scope: model.scope, projects: session.visibleProjects.map(\.name), org: session.organization)) { await reload() }
    }

    private struct LoadKey: Equatable { let scope: WorkItemScope; let projects: [String]; let org: String? }

    private func reload() async {
        guard let client = session.client else { return }
        await model.load(client, projects: session.selectedProjectIds.isEmpty ? [] : session.visibleProjects.map(\.name))
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            Group {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(WorkItemScope.allCases) { scope in
                            Button { model.scope = scope } label: {
                                Text(scope.title).font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(model.scope == scope ? Color.accentColor : Color.secondary.opacity(0.15), in: .capsule)
                                    .foregroundStyle(model.scope == scope ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("新增", systemImage: "plus") { model.showNew = true }
        }
        if mode == .items {
            ToolbarItem(placement: .topBarTrailing) { filterMenu }
        }
    }

    private var filterMenu: some View {
        let items = model.state.value ?? []
        return Menu {
            filterPicker("類型", selection: $model.filter.type, options: WorkItemListFilter.options(items) { $0.type })
            filterPicker("狀態", selection: $model.filter.state, options: WorkItemListFilter.options(items) { $0.state })
            filterPicker("區域", selection: $model.filter.area, options: WorkItemListFilter.options(items) { $0.string("System.AreaPath") })
            Picker("負責人", selection: $model.filter.assignee) {
                Text("全部").tag(String?.none)
                Text("未指派").tag(String?.some(WorkItemListFilter.unassigned))
                ForEach(WorkItemListFilter.options(items) { $0.assignedTo?.displayName }, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            if model.filter.isActive { Button("清除篩選", role: .destructive) { model.filter = WorkItemListFilter(search: model.filter.search) } }
        } label: {
            Label("篩選", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }

    private func filterPicker(_ title: String, selection: Binding<String?>, options: [String]) -> some View {
        Picker(title, selection: selection) {
            Text("全部").tag(String?.none)
            ForEach(options, id: \.self) { Text($0).tag(String?.some($0)) }
        }
    }

    // MARK: Sidebar and detail

    @ViewBuilder private var sidebar: some View {
        switch mode {
        case .items: itemsList
        case .queries: QueriesSidebar(model: model)
        case .sprints: SprintsSidebar(model: model)
        }
    }

    @ViewBuilder private var itemsList: some View {
        switch model.state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .failed(error): ErrorBanner(error: error) { Task { await reload() } }
        case let .loaded(all):
            let shown = model.filter.apply(all)
            List(selection: $model.selected) {
                ForEach(shown) { item in
                    WorkItemRow(item: item, style: model.style(for: item), showsProject: session.visibleProjects.count > 1).tag(item)
                }
            }
            .listStyle(.plain)
            .searchable(text: $model.filter.search, prompt: "標題或編號")
            .refreshable { await reload() }
            .overlay {
                if shown.isEmpty { ContentUnavailableView(all.isEmpty ? "沒有工作項目" : "找不到符合的項目", systemImage: "tray") }
            }
        }
    }
}
