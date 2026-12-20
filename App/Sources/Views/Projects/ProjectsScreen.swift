import SwiftUI
import AzDevOpsKit

/// A project's detail (teams, members, repos, recent work) in its own NavigationStack; the iPad sidebar picks the project.
struct ProjectScreen: View {
    let project: Project
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ProjectDetailView(project: project)
                .id(project.id)
                .toolbar { SettingsAvatarButton() }
                .navigationDestination(for: WorkItemRef.self) { WorkItemLoaderView(ref: $0) }
                .navigationDestination(for: TeamRoute.self) { TeamMembersView(route: $0) }
                .navigationDestination(for: IdentityRef.self) { MemberDetailView(member: $0) }
        }
    }
}

struct TeamRoute: Hashable { let project: Project; let team: Team }

// MARK: Project detail

struct ProjectDetailView: View {
    let project: Project
    @Environment(Session.self) private var session
    @State private var info: ProjectInfo?
    @State private var repos: [ProjectRepo]?
    @State private var teams: [Team]?
    @State private var pullRequests: [PullRequest]?
    @State private var items: [WorkItem]?
    @State private var style = WorkItemStyle()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card(title: project.name) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text((info?.description ?? project.description).flatMap { $0.isEmpty ? nil : $0 } ?? "沒有描述")
                            .foregroundStyle((info?.description ?? project.description)?.isEmpty == false ? .primary : .secondary)
                        FlowRow(spacing: 6) {
                            if let v = info?.visibility { Pill(text: v == "public" ? "公開" : "私人", systemImage: v == "public" ? "globe" : "lock.fill", tone: .info) }
                            if let p = info?.processTemplate { Pill(text: p, systemImage: "gearshape", tone: .purple) }
                        }
                    }
                }
                reposCard
                teamsCard
                pullRequestsCard
                itemsCard
            }
            .padding()
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
        }
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private var reposCard: some View {
        Card(title: "Repos", trailing: repos.map { "\($0.count) 個" }) {
            if let repos {
                if repos.isEmpty { Text("沒有 repo").foregroundStyle(.secondary) }
                ForEach(repos) { repo in
                    // TODO(code tab): open this repo in the 程式碼 tab once it exposes a selection hook.
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive.connected.to.line.under").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(repo.name).font(.subheadline.weight(.medium))
                            if let b = repo.defaultBranch { Text(b.replacingOccurrences(of: "refs/heads/", with: "")).font(.caption.monospaced()).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if repo.isDisabled == true { Pill(text: "已停用", tone: .warning) }
                    }
                }
            } else { ProgressView() }
        }
    }

    private var teamsCard: some View {
        Card(title: "團隊", trailing: teams.map { "\($0.count) 個" }) {
            if let teams {
                if teams.isEmpty { Text("沒有團隊").foregroundStyle(.secondary) }
                ForEach(teams) { team in
                    NavigationLink(value: TeamRoute(project: project, team: team)) {
                        HStack {
                            Image(systemName: "person.2.fill").foregroundStyle(Theme.accent)
                            Text(team.name).font(.subheadline.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            } else { ProgressView() }
        }
    }

    private var pullRequestsCard: some View {
        Card(title: "最近的 Pull Request") {
            if let pullRequests {
                if pullRequests.isEmpty { Text("沒有 Pull Request").foregroundStyle(.secondary) }
                ForEach(pullRequests) { pr in
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(identity: pr.createdBy, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pr.title).font(.subheadline.weight(.medium)).lineLimit(2)
                            Text("!\(pr.id) · \(pr.repository.name) · \(pr.creationDate.relative)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        if pr.status != "active" { Pill(text: pr.status == "completed" ? "已完成" : "已放棄", tone: pr.status == "completed" ? .success : .neutral) }
                    }
                }
            } else { ProgressView() }
        }
    }

    private var itemsCard: some View {
        Card(title: "最近更新的工作項目") {
            if let items {
                if items.isEmpty { Text("沒有工作項目").foregroundStyle(.secondary) }
                ForEach(items) { item in
                    NavigationLink(value: WorkItemRef(item)) { WorkItemRow(item: item, style: style).contentShape(.rect) }.buttonStyle(.plain)
                }
            } else { ProgressView() }
        }
    }

    private func load() async {
        guard let client = session.client else { return }
        async let i = try? client.projectInfo(project.id)
        async let r = try? client.repositories(project: project.id)
        async let t = try? client.teams(project: project.id)
        async let p = try? client.pullRequests(project: project.name, status: .all, top: 5)
        async let w = try? client.recentWorkItems(project: project.name)
        async let s = StyleCache.style(client, project: project.name)
        info = await i
        repos = await r ?? []
        teams = (await t ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        pullRequests = await p ?? []
        items = await w ?? []
        style = await s
    }
}

// MARK: Teams and members

struct TeamMembersView: View {
    let route: TeamRoute
    @Environment(Session.self) private var session
    @State private var members: Loadable<[TeamMember]> = .loading

    var body: some View {
        Group {
            switch members {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
            case let .loaded(list):
                List(list) { member in
                    NavigationLink(value: member.identity) {
                        HStack(spacing: 12) {
                            Avatar(identity: member.identity, size: 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(member.identity.displayName).font(.headline)
                                if let e = member.identity.uniqueName { Text(e).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if member.isTeamAdmin == true { Pill(text: "管理員", tone: .warning) }
                        }
                    }
                }
                .overlay { if list.isEmpty { ContentUnavailableView("團隊沒有成員", systemImage: "person.2") } }
            }
        }
        .navigationTitle(route.team.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard let client = session.client else { return }
        do { members = .loaded(try await client.teamMembers(project: route.project.id, team: route.team.id)) }
        catch { if !(error is CancellationError) { members = .failed(error) } }
    }
}

struct MemberDetailView: View {
    let member: IdentityRef
    @Environment(Session.self) private var session
    @State private var pullRequests: [PullRequest]?
    @State private var items: [WorkItem]?
    @State private var styles: [String: WorkItemStyle] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    Avatar(identity: member, size: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(member.displayName).font(.title2.bold())
                        if let e = member.uniqueName { Text(e).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                }
                Card(title: "開啟中的 Pull Request", trailing: pullRequests.map { "\($0.count) 個" }) {
                    if let pullRequests {
                        if pullRequests.isEmpty { Text("沒有進行中的 Pull Request").foregroundStyle(.secondary) }
                        ForEach(pullRequests) { pr in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pr.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text("!\(pr.id) · \(pr.repository.name) · \(pr.creationDate.relative)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else { ProgressView() }
                }
                Card(title: "指派的工作項目", trailing: items.map { "\($0.count) 項" }) {
                    if let items {
                        if items.isEmpty { Text("沒有進行中的工作項目").foregroundStyle(.secondary) }
                        ForEach(items) { item in
                            NavigationLink(value: WorkItemRef(item)) { WorkItemRow(item: item, style: styles[item.project] ?? WorkItemStyle()).contentShape(.rect) }.buttonStyle(.plain)
                        }
                    } else { ProgressView() }
                }
            }
            .padding()
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
        }
        .navigationTitle(member.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard let client = session.client else { return }
        async let prs = try? client.pullRequests(project: nil, status: .active, creatorId: member.id, top: 20)
        async let work = try? client.workItemsAssigned(to: member)
        pullRequests = await prs ?? []
        let list = await work ?? []
        styles = await StyleCache.styles(client, projects: Set(list.map(\.project)).filter { !$0.isEmpty })
        items = list
    }
}

// MARK: Profile

struct ProfileView: View {
    @Environment(Session.self) private var session

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Avatar(identity: session.meIdentity, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.profile?.displayName ?? "—").font(.title3.bold())
                        if let e = session.profile?.emailAddress { Text(e).font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
            }
            Section("帳號") {
                LabeledContent("組織", value: session.organization ?? "")
                LabeledContent("專案數", value: "\(session.projects.count)")
                if session.isDemo { Text("目前是示範資料，所有寫入都不會送出。").foregroundStyle(.secondary) }
            }
            Section { Text("登出請到「設定」。").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("個人資料")
        .navigationBarTitleDisplayMode(.inline)
    }
}
