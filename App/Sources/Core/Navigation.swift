import SwiftUI
import Observation
import AzDevOpsKit

enum WorkMode: String, CaseIterable, Identifiable, Hashable {
    case board = "看板", assigned = "指派給我", recent = "最近更新", queries = "已存查詢", sprints = "Sprint"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .board: "rectangle.split.3x1"
        case .assigned: "person.crop.circle"
        case .recent: "clock"
        case .queries: "list.bullet.rectangle"
        case .sprints: "calendar.badge.clock"
        }
    }
}

enum RepoSection: String, CaseIterable, Identifiable, Hashable {
    case files = "檔案", branches = "分支", commits = "提交紀錄"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .files: "folder"
        case .branches: "arrow.triangle.branch"
        case .commits: "clock.arrow.circlepath"
        }
    }
}

/// One leaf of the iPad sidebar. The detail column shows exactly one of these.
enum SidebarItem: Hashable {
    case inbox
    case pr(PullRequestsScreen.Scope)
    case work(WorkMode)
    case repo(String, RepoSection)
    case project(String)
    case search
}

/// The five iPhone tabs.
enum CompactTab: Hashable { case inbox, pullRequests, work, code, search }

extension SidebarItem {
    var compactTab: CompactTab {
        switch self {
        case .inbox: .inbox
        case .pr, .project: .pullRequests
        case .work: .work
        case .repo: .code
        case .search: .search
        }
    }
}

/// Lightweight event published whenever a PR write succeeds so lists update immediately.
struct PullRequestMutation: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case updated(PullRequest)
        case voted(prId: Int, repositoryId: String, reviewerId: String, vote: Vote, reviewer: Reviewer? = nil)
    }

    let sequence: Int
    let kind: Kind
}

/// Live PR file tree state published into the single iPad sidebar while reading PR diffs.
@MainActor @Observable
final class PRSidebarFilesState {
    let ownerSelection: SidebarItem?
    let prId: Int
    let prTitle: String
    let model: PullRequestDetailModel
    var selectedFilePath: String?

    init(
        ownerSelection: SidebarItem?,
        prId: Int,
        prTitle: String,
        model: PullRequestDetailModel,
        selectedFilePath: String?
    ) {
        self.ownerSelection = ownerSelection
        self.prId = prId
        self.prTitle = prTitle
        self.model = model
        self.selectedFilePath = selectedFilePath
    }
}

/// Live commit file list state published into the single iPad sidebar while reading a commit diff.
@MainActor @Observable
final class CommitSidebarFilesState {
    let ownerSelection: SidebarItem?
    let commitId: String
    let commitSubject: String
    let fullComment: String?
    var changes: [ChangeEntry]
    var selectedChange: ChangeEntry?

    init(
        ownerSelection: SidebarItem?,
        commitId: String,
        commitSubject: String,
        fullComment: String?,
        changes: [ChangeEntry],
        selectedChange: ChangeEntry?
    ) {
        self.ownerSelection = ownerSelection
        self.commitId = commitId
        self.commitSubject = commitSubject
        self.fullComment = fullComment
        self.changes = changes
        self.selectedChange = selectedChange
    }
}

/// Active diff file tree hosted inside the single fixed iPad sidebar (never a 3rd column).
enum SidebarFileTreeActive {
    case pullRequest(PRSidebarFilesState)
    case commit(CommitSidebarFilesState)

    var ownerSelection: SidebarItem? {
        switch self {
        case let .pullRequest(state): state.ownerSelection
        case let .commit(state): state.ownerSelection
        }
    }
}

/// Selection shared by the iPad sidebar and the iPhone tab bar, so a size-class change keeps the place.
/// Launch hooks (-tab, -openPR, -openRepo, -openWorkItem, -openProject, -openCard, -openQuery, -openSprint) map to a selection here.
@MainActor @Observable
final class AppRouter {
    var selection: SidebarItem? = .inbox
    var compactTab: CompactTab = .inbox
    var expanded: Set<String> = []
    var showSettings = false
    var showProjects = false
    /// Repository name from -openRepo, resolved to an id once the sidebar has loaded the repositories.
    var pendingRepoName: String?
    /// Repository id handed over from search on iPhone; consumed (or dropped when not found) by CodeScreen.
    var pendingRepoId: String?
    /// Latest PR mutation published after a successful vote, status, draft, or completion write.
    var latestPRMutation: PullRequestMutation?
    private var prMutationSequence = 0
    /// PR waiting to be pushed once the PR destination column/tab has mounted (after any sheet has dismissed).
    var pendingPullRequestToOpen: PullRequest?
    /// Most recently created PR so its number and reopen entry stay reachable even if the user returns to Code.
    var lastCreatedPullRequest: PullRequest?
    /// Depth counter of active compact diff readers so the bottom project accessory hides cleanly while reading code.
    private var diffReaderDepth = 0
    var isReadingDiff: Bool { diffReaderDepth > 0 }
    /// File tree currently expanded in-place inside the iPad sidebar under the active PR or commit node.
    var sidebarFileTree: SidebarFileTreeActive?

    func enterDiffReader() { diffReaderDepth += 1 }
    func exitDiffReader() { diffReaderDepth = max(0, diffReaderDepth - 1) }

    func clearSidebarFileTreeIfPR(_ prId: Int) {
        if case let .pullRequest(state) = sidebarFileTree, state.prId == prId {
            sidebarFileTree = nil
        }
    }

    func clearSidebarFileTreeIfCommit(_ commitId: String) {
        if case let .commit(state) = sidebarFileTree, state.commitId == commitId {
            sidebarFileTree = nil
        }
    }

    func publishPRMutation(_ kind: PullRequestMutation.Kind) {
        prMutationSequence += 1
        latestPRMutation = PullRequestMutation(sequence: prMutationSequence, kind: kind)
        switch kind {
        case let .updated(pr):
            if let last = lastCreatedPullRequest, last.id == pr.id && last.repository.id == pr.repository.id {
                lastCreatedPullRequest = pr
            }
        case let .voted(prId, repoId, reviewerId, vote, reviewer):
            if let last = lastCreatedPullRequest, last.id == prId && last.repository.id == repoId {
                lastCreatedPullRequest = last.withVote(vote, for: reviewerId, reviewer: reviewer)
            }
        }
    }

    /// Single-state handoff to open an existing or reopened PR without marking it as newly created.
    func openPullRequest(_ pr: PullRequest, isRegular: Bool) {
        pendingPullRequestToOpen = pr
        if isRegular {
            expanded.insert("pr")
            selection = .pr(.all)
        } else {
            compactTab = .pullRequests
        }
    }

    /// Single-state handoff for a newly created PR: records it for the Code reopen banner and opens it.
    func requestOpenPullRequest(_ pr: PullRequest, isRegular: Bool) {
        lastCreatedPullRequest = pr
        openPullRequest(pr, isRegular: isRegular)
    }

    /// Search result handoff: the sidebar selects by id on iPad; the Code tab consumes pendingRepoId on iPhone.
    func requestOpenRepository(_ repo: CodeRepository, isRegular: Bool) {
        if isRegular {
            expanded.insert("code"); expanded.insert("repo-" + repo.id)
            selection = .repo(repo.id, .files)
        } else {
            pendingRepoId = repo.id
            compactTab = .code
        }
    }

    /// Consumes the pending PR once the target PR list is ready. Only the "全部" scope consumes on iPad.
    func consumePendingPullRequest(for fixedScope: PullRequestsScreen.Scope?) -> PullRequest? {
        guard let pr = pendingPullRequestToOpen else { return nil }
        if let fixedScope, fixedScope != .all { return nil }
        pendingPullRequestToOpen = nil
        return pr
    }

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        var item: SidebarItem = .inbox
        if let tab = value("-tab")?.lowercased() {
            switch tab {
            case "pullrequests", "pr", "prs": item = .pr(.reviewing)
            case "boards", "board", "work": item = .work(.board)
            case "workitems": item = .work(.assigned)
            case "queries": item = .work(.queries)
            case "sprints": item = .work(.sprints)
            case "code": item = .repo("", .files)
            case "search": item = .search
            case "projects": item = .project("")
            case "settings": showSettings = true
            default: item = .inbox
            }
        } else if value("-openPR") != nil { item = .pr(.all) }
        else if value("-openRepo") != nil { item = .repo("", .files) }
        else if value("-openCard") != nil { item = .work(.board) }
        else if value("-openWorkItem") != nil { item = .work(.assigned) }
        else if value("-openQuery") != nil { item = .work(.queries) }
        else if arguments.contains("-openSprint") { item = .work(.sprints) }
        else if value("-openProject") != nil { item = .project("") }
        if let mode = value("-wiMode") {
            if mode == "queries" || mode == "查詢" { item = .work(.queries) }
            if mode == "sprints" || mode == "衝刺" { item = .work(.sprints) }
        }
        if case .work(.assigned) = item, let scope = value("-wiScope"), scope == WorkItemScope.recent.rawValue { item = .work(.recent) }
        if case .pr = item, value("-openPR") != nil { item = .pr(.all) }
        pendingRepoName = value("-openRepo")
        selection = item
        compactTab = item.compactTab
        if arguments.contains("-showProjects") { showProjects = true }
        switch item {
        case .pr: expanded.insert("pr")
        case .work: expanded.insert("work")
        case .repo: expanded.insert("code")
        case .project: expanded.insert("projects")
        default: break
        }
    }
}

/// Avatar button that opens settings. Shown wherever the sidebar (which carries it on iPad) is not on screen.
struct SettingsAvatarButton: ToolbarContent {
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if sizeClass == .compact {
                Button { router.showSettings = true } label: { Avatar(identity: session.meIdentity, size: 28) }
                    .accessibilityLabel("設定與個人")
            }
        }
    }
}
