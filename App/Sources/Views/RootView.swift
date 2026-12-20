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

struct MainTabs: View {
    enum Tab: Hashable { case pullRequests, boards, workItems, code, pipelines, projects, settings }
    @State private var tab: Tab = Self.initialTab

    private static var initialTab: Tab {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-tab"), i + 1 < args.count {
            switch args[i + 1].lowercased() {
            case "boards": return .boards
            case "workitems": return .workItems
            case "code": return .code
            case "pipelines": return .pipelines
            case "projects": return .projects
            case "settings": return .settings
            default: return .pullRequests
            }
        }
        return .pullRequests
    }

    var body: some View {
        TabView(selection: $tab) {
            SwiftUI.Tab("Pull Requests", systemImage: "arrow.triangle.pull", value: Tab.pullRequests) { PullRequestsScreen() }
            SwiftUI.Tab("看板", systemImage: "rectangle.split.3x1", value: Tab.boards) { BoardsScreen() }
            SwiftUI.Tab("工作項目", systemImage: "checklist", value: Tab.workItems) { WorkItemsScreen() }
            SwiftUI.Tab("程式碼", systemImage: "chevron.left.forwardslash.chevron.right", value: Tab.code) { CodeScreen() }
            SwiftUI.Tab("Pipelines", systemImage: "play.circle", value: Tab.pipelines) { PipelinesScreen() }
            SwiftUI.Tab("專案", systemImage: "folder", value: Tab.projects) { ProjectsScreen() }
            SwiftUI.Tab("設定", systemImage: "gearshape", value: Tab.settings) { SettingsScreen() }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}
