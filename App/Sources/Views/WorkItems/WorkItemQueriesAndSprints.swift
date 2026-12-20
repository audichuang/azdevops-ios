import SwiftUI
import Observation
import AzDevOpsKit

/// Project (and optionally team) menus shared by the queries and sprints sidebars.
private struct ScopeMenus: View {
    let projects: [Project]
    @Binding var project: Project?
    var teams: [Team] = []
    @Binding var team: Team?

    var body: some View {
        let layout = teams.isEmpty ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        layout {
            Menu {
                ForEach(projects) { p in
                    Button { project = p } label: { if p.id == project?.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) } }
                }
            } label: { Label(project?.name ?? "選擇專案", systemImage: "folder").lineLimit(1) }
            if !teams.isEmpty {
                Menu {
                    ForEach(teams) { t in
                        Button { team = t } label: { if t.id == team?.id { Label(t.name, systemImage: "checkmark") } else { Text(t.name) } }
                    }
                } label: { Label(team?.name ?? "選擇團隊", systemImage: "person.2").lineLimit(1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
    }
}

// MARK: Saved queries

struct QueriesSidebar: View {
    @Bindable var model: WorkItemsModel
    @Environment(Session.self) private var session
    @State private var project: Project?
    @State private var roots: Loadable<[SavedQuery]> = .loading
    @State private var active: SavedQuery?
    @State private var result: Loadable<(items: [WorkItem], hierarchical: Bool)> = .loading

    var body: some View {
        Group {
            if let active { resultsView(active) } else { queryList }
        }
        .task(id: session.projects.count) { if project == nil { project = session.visibleProjects.first } }
        .task(id: project?.id) { await loadRoots() }
        .onChange(of: model.editVersion) { _, _ in if let active { Task { await run(active, quiet: true) } } }
    }

    private var queryList: some View {
        List {
            Section { ScopeMenus(projects: session.visibleProjects, project: $project, team: .constant(nil)).listRowSeparator(.hidden) }
            switch roots {
            case .loading: ProgressView().frame(maxWidth: .infinity)
            case let .failed(error): Text(error.localizedDescription).foregroundStyle(.secondary)
            case let .loaded(list):
                ForEach(list) { root in
                    Section(root.name) {
                        let leaves = Self.leaves(of: root)
                        if leaves.isEmpty { Text("沒有查詢").foregroundStyle(.secondary) }
                        ForEach(leaves, id: \.query.id) { entry in
                            Button { Task { await run(entry.query) } } label: {
                                HStack {
                                    Image(systemName: entry.query.queryType == "flat" ? "list.bullet" : "list.bullet.indent").foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.query.name)
                                        if !entry.folder.isEmpty { Text(entry.folder).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await loadRoots() }
    }

    /// Queries below a folder, with the sub-folder path as a caption.
    nonisolated static func leaves(of folder: SavedQuery, prefix: String = "") -> [(query: SavedQuery, folder: String)] {
        (folder.children ?? []).flatMap { child -> [(SavedQuery, String)] in
            child.isFolderNode ? leaves(of: child, prefix: prefix.isEmpty ? child.name : prefix + " / " + child.name) : [(child, prefix)]
        }
    }

    @ViewBuilder private func resultsView(_ query: SavedQuery) -> some View {
        List(selection: $model.selected) {
            switch result {
            case .loading: ProgressView().frame(maxWidth: .infinity)
            case let .failed(error): Text(error.localizedDescription).foregroundStyle(Theme.voteRejected)
            case let .loaded(value):
                if value.hierarchical {
                    Label("這是樹狀或關聯查詢，已展開成目標項目的平面清單。", systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(value.items) { item in WorkItemRow(item: item, style: model.style(for: item)).tag(item) }
                if value.items.isEmpty { Text("查詢沒有結果").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.plain)
        .refreshable { await run(query, quiet: true) }
        .navigationTitle(query.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("查詢", systemImage: "chevron.backward") { active = nil } } }
    }

    private func loadRoots() async {
        guard let client = session.client, let project else { roots = .loaded([]); return }
        roots = .loading
        do { roots = .loaded(try await client.savedQueries(project: project.name)) }
        catch { if !(error is CancellationError) { roots = .failed(error) } }
        if let name = ProcessInfo.processInfo.arguments.firstIndex(of: "-openQuery").flatMap({ $0 + 1 < ProcessInfo.processInfo.arguments.count ? ProcessInfo.processInfo.arguments[$0 + 1] : nil }),
           active == nil, case let .loaded(list) = roots, let q = list.flatMap({ Self.leaves(of: $0) }).first(where: { $0.query.name == name })?.query {
            await run(q)
        }
    }

    /// quiet: keep the current rows (and scroll position) while re-running, for pull-to-refresh and after an edit.
    private func run(_ query: SavedQuery, quiet: Bool = false) async {
        guard let client = session.client, let project else { return }
        active = query
        if !quiet { result = .loading }
        do {
            let r = try await client.runQuery(project: project.name, id: query.id)
            let items = try await client.workItems(ids: r.ids, fields: WorkItem.listFields)
            model.styles.merge(await StyleCache.styles(client, projects: Set(items.map(\.project)).filter { !$0.isEmpty })) { $1 }
            result = .loaded((items, r.isHierarchical))
        } catch {
            if !(error is CancellationError), !(quiet && result.value != nil) { result = .failed(error) }
        }
    }
}

// MARK: Sprints

@MainActor @Observable
final class SprintsSidebarModel {
    var project: Project?
    var teams: [Team] = []
    var team: Team?
    var iterations: Loadable<[TeamIteration]> = .loading

    func loadTeams(client: AzureClient, workItems: WorkItemsModel) async {
        guard let project else { return }
        team = nil; teams = []; workItems.clearSprintSelection()
        let list = ((try? await client.teams(project: project.id)) ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !Task.isCancelled, self.project?.id == project.id else { return }
        teams = list
        team = list.first { $0.id == project.defaultTeam?.id } ?? list.first
        if list.isEmpty { iterations = .loaded([]) }
    }

    func loadIterations(client: AzureClient, workItems: WorkItemsModel) async {
        guard let project, let team else { return }
        if workItems.sprintContext?.team.id != team.id {
            workItems.clearSprintSelection()
        }
        iterations = .loading
        do {
            let list = try await client.teamIterations(project: project.id, team: team.id)
            guard !Task.isCancelled && self.project?.id == project.id && self.team?.id == team.id else { return }
            iterations = .loaded(list)
            workItems.updateSprintContext(project: project, team: team)
            if ProcessInfo.processInfo.arguments.contains("-openSprint"), workItems.selectedSprint == nil { workItems.selectedSprint = list.first { $0.frame == .current } }
        } catch {
            guard !Task.isCancelled && self.project?.id == project.id && self.team?.id == team.id else { return }
            if !(error is CancellationError) { iterations = .failed(error) }
        }
    }
}

struct SprintsSidebar: View {
    @Bindable var model: WorkItemsModel
    @Environment(Session.self) private var session
    @State private var sidebar = SprintsSidebarModel()

    var body: some View {
        List(selection: $model.selectedSprint) {
            Section { ScopeMenus(projects: session.visibleProjects, project: $sidebar.project, teams: sidebar.teams, team: $sidebar.team).listRowSeparator(.hidden) }
            switch sidebar.iterations {
            case .loading: ProgressView().frame(maxWidth: .infinity)
            case let .failed(error): Text(error.localizedDescription).foregroundStyle(.secondary)
            case let .loaded(list):
                if list.isEmpty { Text("這個團隊沒有設定疊代").foregroundStyle(.secondary) }
                ForEach([(TeamIteration.Frame.current, "目前"), (.future, "未來"), (.past, "過去")], id: \.1) { frame, title in
                    let group = list.filter { $0.frame == frame }
                    if !group.isEmpty {
                        Section(title) { ForEach(group) { SprintRow(iteration: $0).tag($0) } }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            guard let client = session.client else { return }
            await sidebar.loadIterations(client: client, workItems: model)
        }
        .task(id: session.projects.count) { if sidebar.project == nil { sidebar.project = session.visibleProjects.first } }
        .task(id: sidebar.project?.id) {
            guard let client = session.client else { return }
            await sidebar.loadTeams(client: client, workItems: model)
        }
        .onChange(of: sidebar.team?.id) { oldId, newId in
            if oldId != newId { model.clearSprintSelection() }
        }
        .task(id: sidebar.team?.id) {
            guard let client = session.client else { return }
            await sidebar.loadIterations(client: client, workItems: model)
        }
    }
}

struct SprintContext: Hashable { let project: Project; let team: Team }
struct SprintDetailKey: Hashable { let teamId: String; let sprintId: String }

private let sprintDateFormat = Date.FormatStyle().month(.abbreviated).day()

struct SprintRow: View {
    let iteration: TeamIteration
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(iteration.name).font(.headline)
            HStack(spacing: 6) {
                Text(rangeText).font(.caption).foregroundStyle(.secondary)
                if iteration.frame == .current, let left = iteration.daysLeft() { Pill(text: "剩 \(left) 天", tone: .info) }
            }
        }
    }
    private var rangeText: String { SprintRow.range(iteration) }
    static func range(_ it: TeamIteration) -> String {
        guard let s = it.attributes.startDate, let f = it.attributes.finishDate else { return "未設定日期" }
        return s.formatted(sprintDateFormat) + " – " + f.formatted(sprintDateFormat)
    }
}

struct SprintDetailView: View {
    let iteration: TeamIteration
    let context: SprintContext
    @Environment(Session.self) private var session
    @State private var items: Loadable<[WorkItem]> = .loading
    @State private var style = WorkItemStyle()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                switch items {
                case .loading: ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
                case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
                case let .loaded(list):
                    let summary = SprintSummary(items: list, style: style)
                    progressCard(summary)
                    if list.isEmpty { ContentUnavailableView("這個衝刺沒有工作項目", systemImage: "tray") }
                    ForEach(summary.groups) { group in
                        Card(title: group.state, trailing: "\(group.items.count) 項") {
                            VStack(spacing: 0) {
                                ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 { Divider() }
                                    NavigationLink(value: WorkItemRef(item)) { WorkItemRow(item: item, style: style) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding()
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
        }
        .navigationTitle(iteration.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: SprintDetailKey(teamId: context.team.id, sprintId: iteration.id)) {
            items = .loading
            await load()
        }
    }

    private var header: some View {
        Card(title: iteration.name) {
            VStack(alignment: .leading, spacing: 8) {
                Label(SprintRow.range(iteration), systemImage: "calendar")
                switch iteration.frame {
                case .current: Label(iteration.daysLeft().map { "剩下 \($0) 天" } ?? "進行中", systemImage: "hourglass")
                case .future: Label("尚未開始", systemImage: "clock")
                case .past: Label("已結束", systemImage: "checkmark.circle")
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func progressCard(_ s: SprintSummary) -> some View {
        Card(title: "進度") {
            VStack(alignment: .leading, spacing: 12) {
                progressRow("項目數", done: Double(s.done), total: Double(s.total), fraction: s.fraction, unit: "項")
                if s.totalPoints > 0 { progressRow("點數", done: s.donePoints, total: s.totalPoints, fraction: s.pointsFraction, unit: "點") }
            }
        }
    }

    private func progressRow(_ title: String, done: Double, total: Double, fraction: Double, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text("\(format(done)) / \(format(total)) \(unit)（\(Int((fraction * 100).rounded()))%）").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: fraction).tint(Theme.voteApproved)
        }
    }

    private func format(_ v: Double) -> String { v.rounded() == v ? String(Int(v)) : String(format: "%.1f", v) }

    private func load() async {
        guard let client = session.client else { return }
        do {
            let list = try await client.iterationWorkItems(project: context.project.id, team: context.team.id, iteration: iteration)
            let loadedStyle = await StyleCache.style(client, project: context.project.name)
            guard !Task.isCancelled else { return }
            style = loadedStyle
            items = .loaded(list)
        } catch { if !(error is CancellationError) { items = .failed(error) } }
    }
}
