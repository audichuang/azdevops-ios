import SwiftUI
import AzDevOpsKit

/// The 工作 destination. iPad: the sidebar leaf fixes the mode. iPhone: a segmented control switches 看板 / 清單 / 查詢 / Sprint.
/// It owns the NavigationStack, so rows push their detail in the same column.
struct WorkScreen: View {
    var fixed: WorkMode? = nil
    @State private var picked: WorkMode = .board
    @Environment(AppRouter.self) private var router

    private var current: WorkMode { fixed ?? picked }
    private static let pickerModes: [(WorkMode, String)] = [(.board, "看板"), (.assigned, "清單"), (.queries, "查詢"), (.sprints, "Sprint")]

    var body: some View {
        NavigationStack {
            // A real stack, not a safeAreaInset: the board's own pinned bars did not inherit the parent's inset and ended up underneath.
            VStack(spacing: 0) {
                if fixed == nil {
                    Picker("檢視", selection: $picked) { ForEach(Self.pickerModes, id: \.0) { Text($0.1).tag($0.0) } }
                        .pickerStyle(.segmented)
                        .padding(.horizontal).padding(.vertical, 6)
                        .background(.bar)
                }
                content.id(current)
            }
            .task {
                // Launch hooks (-tab workitems / -openQuery / -openSprint) pick the iPhone segment.
                guard fixed == nil, case let .work(mode)? = router.selection else { return }
                picked = mode == .recent ? .assigned : mode
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch current {
        case .board: BoardsScreen()
        // No fixed scope: the chips also reach 我建立的 / 我關注的 / 全部, which have no sidebar entry of their own.
        case .assigned: WorkItemsScreen(mode: .items)
        case .recent: WorkItemsScreen(mode: .items, fixedScope: .recent)
        case .queries: WorkItemsScreen(mode: .queries)
        case .sprints: WorkItemsScreen(mode: .sprints)
        }
    }
}
