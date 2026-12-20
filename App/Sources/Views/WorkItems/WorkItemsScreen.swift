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

    func replace(_ updated: WorkItem) {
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
        if let m = value("-wiMode"), let mode = Mode.allCases.first(where: { $0.rawValue == m || String(describing: $0) == m }) { self.mode = mode }
        if let s = value("-wiScope"), let sc = WorkItemScope(rawValue: s) { scope = sc }
        if let raw = value("-openWorkItem"), let id = Int(raw) {
            if let found = items.first(where: { $0.id == id }) { selected = found }
            else { selected = (try? await client.workItems(ids: [id], fields: WorkItem.listFields))?.first }
        }
        if args.contains("-newWorkItem") { showNew = true }
    }
}

struct WorkItemsScreen: View {
    @Environment(Session.self) private var session
    @State private var model = WorkItemsModel()
    @State private var path = NavigationPath()

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationTitle("工作項目")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .sidebarToggle) // the sidebar-adaptable TabView already shows one
                .toolbar { toolbar }
                .safeAreaInset(edge: .top, spacing: 0) { header }
        } detail: {
            NavigationStack(path: $path) {
                detailRoot
                    .navigationDestination(for: WorkItemRef.self) { ref in
                        WorkItemLoaderView(ref: ref, onOpenItem: { path.append($0) }, onChanged: { model.replace($0) })
                    }
            }
        }
        .sheet(isPresented: $model.showNew) {
            NewWorkItemSheet(projects: session.visibleProjects) { created in
                model.selected = created
                Task { await reload() }
            }
        }
        .task(id: LoadKey(scope: model.scope, projects: session.visibleProjects.map(\.name), org: session.organization)) { await reload() }
        .onChange(of: model.selected?.id) { _, _ in path = NavigationPath() }
        .onChange(of: model.selectedSprint?.id) { _, _ in path = NavigationPath() }
        .onChange(of: model.sprintContext?.team.id) { _, _ in path = NavigationPath() }
    }

    private struct LoadKey: Equatable { let scope: WorkItemScope; let projects: [String]; let org: String? }

    private func reload() async {
        guard let client = session.client else { return }
        await model.load(client, projects: session.selectedProjectIds.isEmpty ? [] : session.visibleProjects.map(\.name))
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            Picker("模式", selection: $model.mode) { ForEach(WorkItemsModel.Mode.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            if model.mode == .items {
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
        if model.mode == .items {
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
        switch model.mode {
        case .items: itemsList
        case .queries: QueriesSidebar(model: model)
        case .sprints: SprintsSidebar(model: model)
        }
    }

    @ViewBuilder private var detailRoot: some View {
        switch model.mode {
        case .sprints:
            if let sprint = model.selectedSprint, let ctx = model.sprintContext {
                SprintDetailView(iteration: sprint, context: ctx).id(SprintDetailKey(teamId: ctx.team.id, sprintId: sprint.id))
            }
            else { ContentUnavailableView("選一個衝刺", systemImage: "calendar.badge.clock") }
        default:
            if let item = model.selected {
                WorkItemLoaderView(ref: WorkItemRef(item), initial: item, onOpenItem: { path.append($0) }, onChanged: { model.replace($0) }).id(item.id)
            } else { ContentUnavailableView("選一個工作項目", systemImage: "checklist") }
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
