import SwiftUI
import AzDevOpsKit

struct BoardsScreen: View {
    @Environment(Session.self) private var session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model = BoardsModel()
    @State private var search = ""
    @State private var selectedColumnId: String = ""
    @State private var cardToMove: WorkItem?
    @State private var showQuickCreate = false

    private var isRegular: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            Group {
                switch model.boardState {
                case .loading:
                    ProgressView("載入看板…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case let .failed(error):
                    ErrorBanner(error: error) {
                        Task { await reload() }
                    }
                case let .loaded(content):
                    if content.board.columns.isEmpty {
                        ContentUnavailableView("這個看板沒有欄位", systemImage: "rectangle.split.3x1")
                    } else if isRegular {
                        RegularBoardView(
                            model: model,
                            content: content,
                            search: search,
                            onRefresh: { await refresh() },
                            onMove: { cardId, col, done, lane in
                                await moveCard(cardId: cardId, to: col, done: done, lane: lane)
                            }
                        )
                    } else {
                        CompactBoardView(
                            model: model,
                            content: content,
                            search: search,
                            selectedColumnId: $selectedColumnId,
                            onRefresh: { await refresh() },
                            onMove: { cardId, col, done, lane in
                                await moveCard(cardId: cardId, to: col, done: done, lane: lane)
                            },
                            onPromptMove: { cardToMove = $0 },
                            onClearFilters: { model.filter = BoardFilter(); search = "" }
                        )
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    // Compact width: WorkScreen already pins its segmented control here, so the scope lives in one title Menu instead.
                    if isRegular { boardPickerBar } else { compactScopeBar }
                    if model.filter.isActive { activeFilterBar }
                }
            }
            // The inspector hangs off the board content, not the view that owns the toolbar: on a regular-width
            // NavigationStack an outer .inspector swallowed the navigation bar's title, search and toolbar items.
            .inspector(isPresented: Binding(
                get: { isRegular && model.selectedCard != nil },
                set: { if !$0 { model.selectedCard = nil } }
            )) {
                if let card = model.selectedCard {
                    detailView(for: card, isInspector: true)
                        .inspectorColumnWidth(min: 400, ideal: 500, max: 620)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(isRegular ? (model.selectedBacklog?.name ?? "看板") : "")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜尋標題、標籤、負責人")
            .toolbar { SettingsAvatarButton() }
            .toolbar { boardToolbar }
            .overlay(alignment: .bottom) {
                if let toast = model.moveToast {
                    HStack(spacing: 10) {
                        Text(toast.text).font(.footnote.weight(.medium)).lineLimit(2)
                        Button("查看") {
                            selectedColumnId = toast.columnId
                            if isRegular, let item = model.content?.items.first(where: { $0.id == toast.cardId }) { model.selectedCard = item }
                            model.moveToast = nil
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let notice = model.demoNotice {
                    Label(notice, systemImage: "info.circle.fill")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: model.demoNotice)
            .animation(.snappy, value: model.moveToast)
        }
        .sheet(item: Binding(
            get: { isRegular ? nil : model.selectedCard },
            set: { model.selectedCard = $0 }
        )) { card in
            NavigationStack {
                detailView(for: card, isInspector: false)
            }
        }
        .sheet(isPresented: $showQuickCreate) {
            QuickCreateCardSheet(model: model, initialColumnId: selectedColumnId)
        }
        .sheet(item: $cardToMove) { card in
            if let content = model.content {
                MoveCardSheet(
                    item: card,
                    board: content.board,
                    model: model
                ) { column, done, lane in
                    Task { await moveCard(cardId: card.id, to: column, done: done, lane: lane) }
                }
            }
        }
        .alert(
            "移動失敗",
            isPresented: Binding(get: { model.moveError != nil }, set: { if !$0 { model.moveError = nil } })
        ) {
            Button("好") {}
        } message: {
            Text(model.moveError ?? "")
        }
        .task(id: BootstrapKey(org: session.organization, projects: Array(session.selectedProjectIds).sorted())) {
            guard let client = session.client else { return }
            await model.bootstrap(client: client, visibleProjectIds: session.selectedProjectIds)
            syncSelectedColumn()
        }
        .onChange(of: model.content?.board.id) { _, _ in
            syncSelectedColumn()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAzureLink)) { note in
            guard let url = note.object as? URL,
                  url.host() == "workitem",
                  let id = Int(url.lastPathComponent),
                  let item = model.content?.items.first(where: { $0.id == id }) else { return }
            model.selectedCard = item
        }
    }

    private struct BootstrapKey: Equatable {
        let org: String?
        let projects: [String]
    }

    private func detailView(for card: WorkItem, isInspector: Bool) -> some View {
        CardDetailView(
            item: card,
            fallbackProject: model.selectedProject?.name ?? "",
            typeInfo: model.typeInfo(for: card.type),
            typeColor: model.typeColor(for: card.type),
            typeSymbol: model.typeSymbol(for: card.type),
            stateColorProvider: { state, type in model.stateColor(for: state, type: type) },
            onUpdated: { updated, stateChanged in
                model.replaceItem(updated)
                if stateChanged {
                    Task { await refresh() }
                }
            },
            isInspector: isInspector,
            onClose: { model.selectedCard = nil },
            onOpenItem: { id in
                Task {
                    guard let client = session.client, let item = try? await client.workItems(ids: [id], fields: WorkItem.listFields).first else { return }
                    model.selectedCard = item
                }
            }
        )
        // Key on id only: a rev-keyed id rebuilds the view and drops open editor/comment drafts; CardDetailView's .task(id: ItemTaskKey) syncs the rev instead.
        .id(card.id)
    }

    @ToolbarContentBuilder private var boardToolbar: some ToolbarContent {
                if model.content != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("新增卡片", systemImage: "plus") { showQuickCreate = true }
                    }
                    ToolbarItem(placement: .topBarTrailing) { filterMenu }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label("重新整理", systemImage: "arrow.clockwise")
                    }
                }
    }

    // MARK: Filter

    private var filterMenu: some View {
        Menu {
            // Nested menus: the group title (and the current choice) stays visible, which flat inline pickers did not show.
            Menu("負責人：\(model.filter.assignee.map { $0 == BoardFilter.unassigned ? "未指派" : $0 } ?? "全部")") {
                Picker("負責人", selection: $model.filter.assignee) {
                    Text("全部").tag(String?.none)
                    Text("未指派").tag(String?.some(BoardFilter.unassigned))
                    ForEach(model.filterOptions { $0.assignedTo?.displayName }, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            Menu("類型：\(model.filter.type ?? "全部")") {
                Picker("類型", selection: $model.filter.type) {
                    Text("全部").tag(String?.none)
                    ForEach(model.filterOptions { $0.type }, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            Menu("標籤：\(model.filter.tag ?? "全部")") {
                Picker("標籤", selection: $model.filter.tag) {
                    Text("全部").tag(String?.none)
                    ForEach(model.filterTags, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
            if !model.iterations.isEmpty {
                Menu("疊代：\(model.filter.iterationPath.flatMap { p in model.iterations.first { $0.path == p }?.name } ?? "全部")") {
                    Picker("疊代", selection: $model.filter.iterationPath) {
                        Text("全部").tag(String?.none)
                        ForEach(model.iterations) { it in
                            Text(it.frame == .current ? it.name + "（目前）" : it.name).tag(String?.some(it.path))
                        }
                    }
                }
            }
            if model.filter.isActive { Button("清除篩選", role: .destructive) { model.filter = BoardFilter() } }
        } label: {
            Label("篩選", systemImage: model.filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }

    private var activeFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("person", model.filter.assignee.map { $0 == BoardFilter.unassigned ? "未指派" : $0 }) { model.filter.assignee = nil }
                chip("square.stack", model.filter.type) { model.filter.type = nil }
                chip("tag", model.filter.tag) { model.filter.tag = nil }
                chip("calendar", model.filter.iterationPath.flatMap { p in model.iterations.first { $0.path == p }?.name ?? p }) { model.filter.iterationPath = nil }
                Button("清除") { model.filter = BoardFilter() }.font(.caption.weight(.semibold)).frame(minWidth: 44, minHeight: 32).contentShape(.rect)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private func chip(_ symbol: String, _ text: String?, remove: @escaping () -> Void) -> some View {
        if let text {
            Button(action: remove) {
                Label(text, systemImage: symbol).font(.caption.weight(.semibold))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.15), in: .capsule)
                Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除篩選 \(text)")
        }
    }

    // MARK: Board Picker Bar

    private var boardPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if !model.projects.isEmpty {
                    pickerMenu(
                        title: model.selectedProject?.name ?? "選擇專案",
                        systemImage: "folder",
                        items: model.projects,
                        selectedId: model.selectedProject?.id,
                        label: \.name
                    ) { project in
                        guard let client = session.client else { return }
                        model.runSelection {
                            await model.selectProject(project, client: client)
                            syncSelectedColumn()
                        }
                    }
                }

                if !model.teams.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    pickerMenu(
                        title: model.selectedTeam?.name ?? "選擇團隊",
                        systemImage: "person.2",
                        items: model.teams,
                        selectedId: model.selectedTeam?.id,
                        label: \.name
                    ) { team in
                        guard let client = session.client else { return }
                        model.runSelection {
                            await model.selectTeam(team, client: client)
                            syncSelectedColumn()
                        }
                    }
                }

                if !model.backlogs.isEmpty {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    pickerMenu(
                        title: model.selectedBacklog?.name ?? "選擇層級",
                        systemImage: "rectangle.split.3x1",
                        items: model.backlogs,
                        selectedId: model.selectedBacklog?.id,
                        label: \.name
                    ) { backlog in
                        guard let client = session.client else { return }
                        model.runSelection {
                            await model.selectBacklog(backlog, client: client)
                            syncSelectedColumn()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// iPhone / narrow iPad: one "Team · Level" Menu row replaces the three-chip bar.
    private var compactScopeBar: some View {
        HStack { compactScopeMenu; Spacer(minLength: 0) }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(.bar)
    }

    private var compactScopeMenu: some View {
        let title = [model.selectedTeam?.name, model.selectedBacklog?.name].compactMap { $0 }.joined(separator: " · ")
        return Menu {
            if model.projects.count > 1 {
                Menu("專案：\(model.selectedProject?.name ?? "")") {
                    scopeItems(model.projects, selectedId: model.selectedProject?.id, label: \.name) { project in
                        guard let client = session.client else { return }
                        model.runSelection { await model.selectProject(project, client: client); syncSelectedColumn() }
                    }
                }
            }
            if !model.teams.isEmpty {
                Menu("團隊：\(model.selectedTeam?.name ?? "")") {
                    scopeItems(model.teams, selectedId: model.selectedTeam?.id, label: \.name) { team in
                        guard let client = session.client else { return }
                        model.runSelection { await model.selectTeam(team, client: client); syncSelectedColumn() }
                    }
                }
            }
            if !model.backlogs.isEmpty {
                Menu("層級：\(model.selectedBacklog?.name ?? "")") {
                    scopeItems(model.backlogs, selectedId: model.selectedBacklog?.id, label: \.name) { backlog in
                        guard let client = session.client else { return }
                        model.runSelection { await model.selectBacklog(backlog, client: client); syncSelectedColumn() }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "person.2").font(.caption)
                Text(title.isEmpty ? "看板" : title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .accessibilityLabel("切換團隊與層級，目前是 \(title)")
    }

    @ViewBuilder private func scopeItems<Item: Identifiable>(
        _ items: [Item], selectedId: Item.ID?, label: KeyPath<Item, String>, onSelect: @escaping (Item) -> Void
    ) -> some View {
        ForEach(items) { item in
            Button { onSelect(item) } label: {
                if item.id == selectedId { Label(item[keyPath: label], systemImage: "checkmark") } else { Text(item[keyPath: label]) }
            }
        }
    }

    private func pickerMenu<Item: Identifiable>(
        title: String,
        systemImage: String,
        items: [Item],
        selectedId: Item.ID?,
        label: KeyPath<Item, String>,
        onSelect: @escaping (Item) -> Void
    ) -> some View {
        Menu {
            ForEach(items) { item in
                Button {
                    onSelect(item)
                } label: {
                    if item.id == selectedId {
                        Label(item[keyPath: label], systemImage: "checkmark")
                    } else {
                        Text(item[keyPath: label])
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(isRegular ? .subheadline.weight(.medium) : .footnote.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, isRegular ? 10 : 8)
            .padding(.vertical, isRegular ? 6 : 5)
            .glassEffect(.regular, in: .capsule)
        }
    }

    // MARK: Actions

    private func reload() async {
        guard let client = session.client else { return }
        if model.selectedBacklog != nil {
            await model.loadBoard(client: client, resetToLoading: true)
        } else {
            await model.bootstrap(client: client, visibleProjectIds: session.selectedProjectIds)
        }
        syncSelectedColumn()
    }

    private func refresh() async {
        guard let client = session.client else { return }
        await model.loadBoard(client: client, resetToLoading: false)
    }

    private func moveCard(cardId: Int, to column: BoardColumn, done: Bool, lane: BoardRow?) async {
        guard let client = session.client else { return }
        await model.move(cardId: cardId, to: column, done: done, lane: lane, client: client, me: session.myIdentityId)
    }

    private func syncSelectedColumn() {
        guard let columns = model.content?.board.columns, !columns.isEmpty else { return }
        if !columns.contains(where: { $0.id == selectedColumnId }) {
            selectedColumnId = columns[0].id
        }
    }
}

// MARK: - iPad (Regular Width) Kanban Board

private struct RegularBoardView: View {
    let model: BoardsModel
    let content: BoardContent
    let search: String
    let onRefresh: () async -> Void
    let onMove: (Int, BoardColumn, Bool, BoardRow?) async -> Void

    @State private var collapsedLanes: Set<String> = []

    private let standardColumnWidth: CGFloat = 276
    private let splitHalfWidth: CGFloat = 244
    private let splitGap: CGFloat = 8
    private let columnSpacing: CGFloat = 14

    private func width(for column: BoardColumn) -> CGFloat {
        column.isSplit == true ? (splitHalfWidth * 2 + splitGap + 16) : standardColumnWidth
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            if model.hasSwimlanes {
                swimlaneBoard
            } else {
                flatColumnsBoard
            }
        }
    }

    private var swimlaneBoard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Sticky column header row
            HStack(alignment: .top, spacing: columnSpacing) {
                ForEach(content.board.columns) { column in
                    columnHeader(column)
                        .frame(width: width(for: column), alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 10)

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(model.swimlanes) { lane in
                        swimlaneSection(lane)
                    }
                }
                .padding(16)
            }
            .refreshable { await onRefresh() }
        }
    }

    private func swimlaneSection(_ lane: BoardRow) -> some View {
        let isCollapsed = collapsedLanes.contains(lane.id)
        let laneColor = Color(hex: lane.color) ?? .secondary
        let laneCount = model.totalCount(in: lane, search: search)

        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy) {
                    if isCollapsed { collapsedLanes.remove(lane.id) }
                    else { collapsedLanes.insert(lane.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(laneColor)
                        .frame(width: 4, height: 16)
                    Text(model.laneDisplayName(lane))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(laneCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .foregroundStyle(.secondary)
                        .background(.fill.tertiary, in: .capsule)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                HStack(alignment: .top, spacing: columnSpacing) {
                    ForEach(content.board.columns) { column in
                        columnCell(column: column, lane: lane, minHeight: 116)
                            .frame(width: width(for: column), alignment: .top)
                    }
                }
            }
        }
    }

    private var flatColumnsBoard: some View {
        HStack(alignment: .top, spacing: columnSpacing) {
            ForEach(content.board.columns) { column in
                VStack(alignment: .leading, spacing: 10) {
                    columnHeader(column)
                    ScrollView(.vertical, showsIndicators: true) {
                        columnCell(column: column, lane: nil, minHeight: 280)
                    }
                    .refreshable { await onRefresh() }
                }
                .frame(width: width(for: column), alignment: .top)
            }
        }
        .padding(16)
    }

    private func columnHeader(_ column: BoardColumn) -> some View {
        let count = model.totalCount(in: column)
        let overLimit = model.isOverLimit(column)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(column.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                WIPBadge(count: count, limit: column.itemLimit, isOverLimit: overLimit)
            }
            if column.isSplit == true {
                let doingCount = model.cards(in: column, done: false, lane: nil, search: search).count
                let doneCount = model.cards(in: column, done: true, lane: nil, search: search).count
                HStack(spacing: splitGap) {
                    splitSubheader("進行中", count: doingCount)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    splitSubheader("已完成", count: doneCount)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func splitSubheader(_ title: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private func columnCell(column: BoardColumn, lane: BoardRow?, minHeight: CGFloat) -> some View {
        if column.isSplit == true {
            HStack(alignment: .top, spacing: splitGap) {
                BoardDropZone(
                    items: model.cards(in: column, done: false, lane: lane, search: search),
                    model: model,
                    board: content.board,
                    minHeight: minHeight,
                    onDropCard: { id in Task { await onMove(id, column, false, lane) } },
                    onMoveMenu: { id, col, done, targetLane in Task { await onMove(id, col, done, targetLane) } }
                )
                .frame(width: splitHalfWidth)

                BoardDropZone(
                    items: model.cards(in: column, done: true, lane: lane, search: search),
                    model: model,
                    board: content.board,
                    minHeight: minHeight,
                    onDropCard: { id in Task { await onMove(id, column, true, lane) } },
                    onMoveMenu: { id, col, done, targetLane in Task { await onMove(id, col, done, targetLane) } }
                )
                .frame(width: splitHalfWidth)
            }
            .padding(8)
            .background(Color(.tertiarySystemFill).opacity(0.45), in: .rect(cornerRadius: 16))
        } else {
            BoardDropZone(
                items: model.cards(in: column, done: nil, lane: lane, search: search),
                model: model,
                board: content.board,
                minHeight: minHeight,
                onDropCard: { id in Task { await onMove(id, column, false, lane) } },
                onMoveMenu: { id, col, done, targetLane in Task { await onMove(id, col, done, targetLane) } }
            )
        }
    }
}

private struct BoardDropZone: View {
    let items: [WorkItem]
    let model: BoardsModel
    let board: Board
    let minHeight: CGFloat
    let onDropCard: (Int) -> Void
    let onMoveMenu: (Int, BoardColumn, Bool, BoardRow?) -> Void

    @Environment(Session.self) private var session
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            ForEach(items) { item in
                cardView(for: item)
            }
            if items.isEmpty && isTargeted {
                Text("放開以移動至此")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .top)
        .background(
            isTargeted ? Color.accentColor.opacity(0.10) : Color(.quaternarySystemFill).opacity(0.75),
            in: .rect(cornerRadius: 14)
        )
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
        .animation(.snappy(duration: 0.18), value: isTargeted)
        .dropDestination(for: DraggedCard.self) { dropped, _ in
            guard let first = dropped.first else { return false }
            onDropCard(first.id)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
    }

    private func cardView(for item: WorkItem) -> some View {
        let color = model.typeColor(for: item.type)
        let symbol = model.typeSymbol(for: item.type)
        let progress = model.childProgress(for: item)
        return BoardCardView(
            item: item,
            typeColor: color,
            typeSymbol: symbol,
            isSelected: model.selectedCard?.id == item.id,
            childProgress: progress
        )
        .onTapGesture {
            model.selectedCard = item
        }
        .draggable(DraggedCard(id: item.id)) {
            BoardCardView(item: item, typeColor: color, typeSymbol: symbol, childProgress: progress)
                .frame(width: 256)
                .opacity(0.92)
                .environment(session)
        }
        .contextMenu {
            CardMoveContextMenu(
                item: item,
                board: board,
                model: model,
                onMove: { col, done, lane in onMoveMenu(item.id, col, done, lane) },
                onOpen: { model.selectedCard = item }
            )
        }
    }
}

// MARK: - iPhone (Compact Width) Kanban Board

private struct CompactBoardView: View {
    let model: BoardsModel
    let content: BoardContent
    let search: String
    @Binding var selectedColumnId: String
    let onRefresh: () async -> Void
    let onMove: (Int, BoardColumn, Bool, BoardRow?) async -> Void
    let onPromptMove: (WorkItem) -> Void
    let onClearFilters: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            columnChipBar
            TabView(selection: $selectedColumnId) {
                ForEach(content.board.columns) { column in
                    CompactColumnPage(
                        column: column,
                        board: content.board,
                        model: model,
                        search: search,
                        onRefresh: onRefresh,
                        onMove: onMove,
                        onPromptMove: onPromptMove,
                        onClearFilters: onClearFilters
                    )
                    .tag(column.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    private var columnChipBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(content.board.columns) { column in
                        let selected = selectedColumnId == column.id
                        let count = model.totalCount(in: column)
                        let over = model.isOverLimit(column)

                        Button {
                            withAnimation(.snappy) { selectedColumnId = column.id }
                        } label: {
                            HStack(spacing: 6) {
                                Text(column.name)
                                    .font(.subheadline.weight(selected ? .semibold : .medium))
                                WIPBadge(count: count, limit: column.itemLimit, isOverLimit: over)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundStyle(selected ? .primary : .secondary)
                            .glassEffect(
                                selected ? .regular.tint(.accentColor.opacity(0.22)) : .regular,
                                in: .capsule
                            )
                        }
                        .buttonStyle(.plain)
                        .id(column.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .onChange(of: selectedColumnId) { _, id in
                withAnimation(.snappy) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

private struct CompactColumnPage: View {
    let column: BoardColumn
    let board: Board
    let model: BoardsModel
    let search: String
    let onRefresh: () async -> Void
    let onMove: (Int, BoardColumn, Bool, BoardRow?) async -> Void
    let onPromptMove: (WorkItem) -> Void
    let onClearFilters: () -> Void

    private struct CardSection: Identifiable {
        let id: String
        let title: String?
        let accent: Color?
        let items: [WorkItem]
    }

    private var sections: [CardSection] {
        if model.hasSwimlanes {
            var out: [CardSection] = []
            for lane in model.swimlanes {
                let laneName = model.laneDisplayName(lane)
                let laneColor = Color(hex: lane.color) ?? .secondary
                if column.isSplit == true {
                    let doing = model.cards(in: column, done: false, lane: lane, search: search)
                    if !doing.isEmpty {
                        out.append(CardSection(id: "\(lane.id)-doing", title: "\(laneName) · 進行中", accent: laneColor, items: doing))
                    }
                    let done = model.cards(in: column, done: true, lane: lane, search: search)
                    if !done.isEmpty {
                        out.append(CardSection(id: "\(lane.id)-done", title: "\(laneName) · 已完成", accent: laneColor, items: done))
                    }
                } else {
                    let list = model.cards(in: column, done: nil, lane: lane, search: search)
                    if !list.isEmpty {
                        out.append(CardSection(id: lane.id, title: laneName, accent: laneColor, items: list))
                    }
                }
            }
            return out
        } else if column.isSplit == true {
            var out: [CardSection] = []
            let doing = model.cards(in: column, done: false, lane: nil, search: search)
            if !doing.isEmpty {
                out.append(CardSection(id: "doing", title: "進行中", accent: Theme.accent, items: doing))
            }
            let done = model.cards(in: column, done: true, lane: nil, search: search)
            if !done.isEmpty {
                out.append(CardSection(id: "done", title: "已完成", accent: Theme.voteApproved, items: done))
            }
            return out
        } else {
            let list = model.cards(in: column, done: nil, lane: nil, search: search)
            return list.isEmpty ? [] : [CardSection(id: "all", title: nil, accent: nil, items: list)]
        }
    }

    var body: some View {
        let currentSections = sections
        List {
            ForEach(currentSections) { section in
                Section {
                    ForEach(section.items) { item in
                        VStack(alignment: .trailing, spacing: 2) {
                            Button {
                                model.selectedCard = item
                            } label: {
                                BoardCardView(
                                    item: item,
                                    typeColor: model.typeColor(for: item.type),
                                    typeSymbol: model.typeSymbol(for: item.type),
                                    childProgress: model.childProgress(for: item)
                                )
                            }
                            .buttonStyle(.plain)
                            // Always-visible entry: the swipe competes with the page swipe between columns.
                            Button { onPromptMove(item) } label: {
                                Label("移動", systemImage: "arrow.right.square")
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 36)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("移動 #\(item.id)")
                        }
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                onPromptMove(item)
                            } label: {
                                Label("移到…", systemImage: "arrow.right.square")
                            }
                            .tint(.accentColor)
                        }
                        .contextMenu {
                            CardMoveContextMenu(
                                item: item,
                                board: board,
                                model: model,
                                onMove: { col, done, lane in Task { await onMove(item.id, col, done, lane) } },
                                onOpen: { model.selectedCard = item }
                            )
                        }
                    }
                } header: {
                    if let title = section.title {
                        HStack(spacing: 6) {
                            if let accent = section.accent {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(accent)
                                    .frame(width: 4, height: 14)
                            }
                            Text(title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text("\(section.items.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .refreshable { await onRefresh() }
        .overlay {
            if currentSections.isEmpty {
                let hidden = model.hiddenCount(in: column, search: search)
                let filtering = model.filter.isActive || !search.trimmingCharacters(in: .whitespaces).isEmpty
                ContentUnavailableView {
                    Label(BoardsModel.emptyColumnTitle(filterActive: model.filter.isActive, search: search), systemImage: "rectangle.dashed")
                } description: {
                    if filtering && hidden > 0 {
                        Text("符合 0 張；這欄實際有 \(hidden) 張被篩選或搜尋隱藏\(column.itemLimit.map { "（WIP 上限 \($0)）" } ?? "")。")
                    }
                } actions: {
                    if filtering { Button("清除篩選", action: onClearFilters).buttonStyle(.borderedProminent) }
                }
            }
        }
    }
}

// MARK: - Shared Helpers

private struct WIPBadge: View {
    let count: Int
    let limit: Int?
    let isOverLimit: Bool

    var body: some View {
        let text = if let limit, limit > 0 { "\(count)/\(limit)" } else { "\(count)" }
        HStack(spacing: 3) {
            if isOverLimit {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .foregroundStyle(isOverLimit ? Theme.orangeOnTint : .secondary)
        .background(isOverLimit ? Theme.voteWaiting.opacity(0.16) : Color(.tertiarySystemFill), in: .capsule)
    }
}

private struct CardMoveContextMenu: View {
    let item: WorkItem
    let board: Board
    let model: BoardsModel
    let onMove: (BoardColumn, Bool, BoardRow?) -> Void
    let onOpen: () -> Void

    var body: some View {
        let currentCol = model.columnName(of: item, on: board)
        let currentDone = board.isDone(item)
        let currentLane = board.lane(of: item) ?? ""

        Menu {
            ForEach(board.columns) { column in
                if column.isSplit == true {
                    Button {
                        onMove(column, false, nil)
                    } label: {
                        let isHere = currentCol == column.name && !currentDone
                        Label("\(column.name)（進行中）", systemImage: isHere ? "checkmark" : "arrow.right")
                    }
                    Button {
                        onMove(column, true, nil)
                    } label: {
                        let isHere = currentCol == column.name && currentDone
                        Label("\(column.name)（已完成）", systemImage: isHere ? "checkmark" : "arrow.right")
                    }
                } else {
                    Button {
                        onMove(column, false, nil)
                    } label: {
                        let isHere = currentCol == column.name
                        Label(column.name, systemImage: isHere ? "checkmark" : "arrow.right")
                    }
                }
            }
        } label: {
            Label("移到…", systemImage: "arrow.right.square")
        }

        if model.hasSwimlanes, let col = board.columns.first(where: { $0.name == currentCol }) {
            Menu {
                ForEach(model.swimlanes) { lane in
                    Button {
                        onMove(col, currentDone, lane)
                    } label: {
                        let isHere = currentLane == (lane.name ?? "")
                        Label(model.laneDisplayName(lane), systemImage: isHere ? "checkmark" : "line.3.horizontal")
                    }
                }
            } label: {
                Label("移到泳道…", systemImage: "line.3.horizontal")
            }
        }

        Button(action: onOpen) {
            Label("檢視詳情", systemImage: "doc.text")
        }
    }
}

private struct MoveCardSheet: View {
    let item: WorkItem
    let board: Board
    let model: BoardsModel
    let onMove: (BoardColumn, Bool, BoardRow?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let currentCol = model.columnName(of: item, on: board)
        let currentDone = board.isDone(item)
        let currentLane = board.lane(of: item) ?? ""

        NavigationStack {
            List {
                Section("移到欄位") {
                    ForEach(board.columns) { column in
                        if column.isSplit == true {
                            rowButton(
                                title: "\(column.name) — 進行中",
                                selected: currentCol == column.name && !currentDone
                            ) {
                                onMove(column, false, nil)
                                dismiss()
                            }
                            rowButton(
                                title: "\(column.name) — 已完成",
                                selected: currentCol == column.name && currentDone
                            ) {
                                onMove(column, true, nil)
                                dismiss()
                            }
                        } else {
                            rowButton(
                                title: column.name,
                                selected: currentCol == column.name
                            ) {
                                onMove(column, false, nil)
                                dismiss()
                            }
                        }
                    }
                }

                if model.hasSwimlanes, let col = board.columns.first(where: { $0.name == currentCol }) {
                    Section("泳道") {
                        ForEach(model.swimlanes) { lane in
                            rowButton(
                                title: model.laneDisplayName(lane),
                                dotColor: Color(hex: lane.color) ?? .secondary,
                                selected: currentLane == (lane.name ?? "")
                            ) {
                                onMove(col, currentDone, lane)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("移到…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func rowButton(title: String, dotColor: Color? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let dotColor {
                    Circle().fill(dotColor).frame(width: 10, height: 10)
                }
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}
