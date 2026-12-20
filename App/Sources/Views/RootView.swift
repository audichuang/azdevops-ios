import SwiftUI
import AzDevOpsKit

struct RootView: View {
    @Environment(Session.self) private var session

    var body: some View {
        switch session.phase {
        case .launching: ProgressView()
        case .signedOut: LoginView()
        case let .choosingOrganization(accounts): OrganizationPicker(accounts: accounts)
        case .ready: MainTabs()
        }
    }
}

/// Regular width: one fixed sidebar whose sections expand in place, content on the right (never 3 navigation columns).
/// Compact width (iPhone, iPad Slide Over, iPad 1/3 split): 5 tabs.
struct MainTabs: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(Session.self) private var session
    @State private var router = AppRouter()

    var body: some View {
        Group {
            if sizeClass == .regular { SidebarShell() } else { CompactTabs() }
        }
        .environment(router)
        .sheet(isPresented: $router.showSettings) { SettingsScreen() }
        .sheet(isPresented: $router.showProjects) { ProjectSwitcher() }
        .onChange(of: sizeClass) { _, new in syncSelection(regular: new == .regular) }
        // Forward legacy session-level PR open requests into the single AppRouter handoff.
        .onChange(of: session.pendingPullRequest?.id) { _, id in
            guard id != nil, let pr = session.pendingPullRequest else { return }
            session.pendingPullRequest = nil
            router.requestOpenPullRequest(pr, isRegular: sizeClass == .regular)
        }
    }

    /// Carry the current place across a size-class change.
    private func syncSelection(regular: Bool) {
        if regular {
            guard router.selection?.compactTab != router.compactTab else { return }
            router.selection = switch router.compactTab {
            case .inbox: .inbox
            case .pullRequests: .pr(.reviewing)
            case .work: .work(.board)
            case .code: .repo("", .files)
            case .search: .search
            }
        } else {
            router.compactTab = router.selection?.compactTab ?? .inbox
        }
    }
}

struct CompactTabs: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.compactTab) {
            SwiftUI.Tab("收件匣", systemImage: "tray.full", value: CompactTab.inbox) { InboxScreen() }
            SwiftUI.Tab("PR", systemImage: "arrow.triangle.pull", value: CompactTab.pullRequests) { PullRequestsScreen() }
            SwiftUI.Tab("工作", systemImage: "rectangle.split.3x1", value: CompactTab.work) { WorkScreen() }
            SwiftUI.Tab("程式碼", systemImage: "chevron.left.forwardslash.chevron.right", value: CompactTab.code) { CodeScreen() }
            SwiftUI.Tab("搜尋", systemImage: "magnifyingglass", value: CompactTab.search, role: .search) { SearchScreen() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .modifier(ConditionalBottomAccessory(isEnabled: !router.isReadingDiff))
    }
}

private struct ConditionalBottomAccessory: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled) {
                ProjectSwitcherPill()
            }
        } else if isEnabled {
            content.tabViewBottomAccessory {
                ProjectSwitcherPill()
            }
        } else {
            content
        }
    }
}
