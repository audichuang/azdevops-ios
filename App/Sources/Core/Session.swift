import Foundation
import Observation
import AzDevOpsKit

@MainActor @Observable
final class Session {
    enum Phase: Equatable { case launching, signedOut, choosingOrganization([Account]), ready }

    var phase: Phase = .launching
    private(set) var client: AzureClient?
    private(set) var profile: Profile?
    private(set) var myIdentityId: String?
    private(set) var projects: [Project] = []
    var isDemo: Bool { client?.organization == DemoTransport.organization }
    var pendingPullRequest: PullRequest?
    var pullRequestsRefreshToken = 0

    func openPullRequest(_ pr: PullRequest, refresh: Bool = true) {
        pendingPullRequest = pr
        if refresh { pullRequestsRefreshToken += 1 }
    }

    /// Project filter for lists; empty = all projects. Stored per organization and identity (demo has its own), never shared:
    /// a leftover ID from another account used to hide every repository.
    var selectedProjectIds: Set<String> = [] {
        didSet { if client != nil { UserDefaults.standard.set(Array(selectedProjectIds), forKey: selectionKey) } }
    }

    private var selectionKey: String {
        isDemo ? "selectedProjects.demo" : "selectedProjects.\(client?.organization ?? "")|\(myIdentityId ?? "")"
    }

    /// Keeps the stored IDs that still exist. Only call with a project list that was fetched successfully:
    /// an empty or failed load must not wipe a valid selection.
    nonisolated static func reconcile(_ stored: Set<String>, available: [Project]) -> Set<String> {
        guard !available.isEmpty else { return stored }
        return stored.intersection(available.map(\.id))
    }

    private var pendingToken: String?
    private var mentionCache: [String: String] = [:]

    var organization: String? { client?.organization }

    /// The signed-in user as an identity, for avatars.
    var meIdentity: IdentityRef? {
        guard let profile else { return nil }
        return IdentityRef(id: myIdentityId ?? profile.id, displayName: profile.displayName, uniqueName: profile.emailAddress)
    }

    func restore() async {
        if ProcessInfo.processInfo.arguments.contains("-demo") { await startDemo(); return }
        #if DEBUG
        // Automation only: sign in from the environment without touching the Keychain.
        let env = ProcessInfo.processInfo.environment
        if let org = env["AZ_DEBUG_ORG"], let pat = env["AZ_DEBUG_PAT"] {
            await finish(AzureClient(organization: org, token: pat)); return
        }
        #endif
        guard let org = UserDefaults.standard.string(forKey: "organization"), let token = Keychain.load(account: org) else {
            phase = .signedOut; return
        }
        await finish(AzureClient(organization: org, token: token))
    }

    /// Signs in with a PAT. With no organization given, lists the orgs the PAT can see.
    func signIn(token: String, organization: String?) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let org = organization?.trimmingCharacters(in: .whitespaces), !org.isEmpty {
            let client = AzureClient(organization: org, token: token)
            _ = try await client.profile()
            try Keychain.save(token, account: client.organization)
            UserDefaults.standard.set(client.organization, forKey: "organization")
            await finish(client)
            return
        }
        let probe = AzureClient(organization: "", token: token)
        let me = try await probe.profile()
        let accounts = try await probe.accounts(memberId: me.publicAlias)
        if accounts.count == 1 { try await signIn(token: token, organization: accounts[0].accountName); return }
        pendingToken = token
        phase = .choosingOrganization(accounts)
    }

    func choose(_ account: Account) async throws {
        guard let token = pendingToken else { return }
        pendingToken = nil
        try await signIn(token: token, organization: account.accountName)
    }

    func startDemo() async {
        await finish(AzureClient(organization: DemoTransport.organization, token: DemoTransport.token, transport: DemoTransport()))
    }

    /// Loads profile, projects and identity before the app shows anything, so the inbox never has to guess whether
    /// "no identity yet" means "still loading". A failed identity stays nil and the inbox offers a retry.
    private func finish(_ client: AzureClient) async {
        async let p = try? client.profile()
        async let projects = try? client.projects()
        async let me = try? client.myIdentityId()
        let (loadedProfile, loadedProjects, loadedMe) = await (p, projects, me)
        self.client = client
        profile = loadedProfile
        self.projects = loadedProjects ?? []
        myIdentityId = loadedMe
        restoreSelection(projectsLoaded: loadedProjects != nil)
        phase = .ready
    }

    private func restoreSelection(projectsLoaded: Bool) {
        let stored = Set(UserDefaults.standard.stringArray(forKey: selectionKey) ?? [])
        selectedProjectIds = projectsLoaded ? Self.reconcile(stored, available: projects) : stored
    }

    /// Retry for an identity that failed to load.
    func reloadIdentity() async {
        guard let client else { return }
        async let p = try? client.profile()
        async let me = try? client.myIdentityId()
        let (loadedProfile, loadedMe) = await (p, me)
        if let loadedProfile { profile = loadedProfile }
        if let loadedMe { myIdentityId = loadedMe; restoreSelection(projectsLoaded: !projects.isEmpty) }
    }

    func signOut() {
        if let org = client?.organization, !isDemo { Keychain.delete(account: org) }
        UserDefaults.standard.removeObject(forKey: "organization")
        client = nil; profile = nil; projects = []; myIdentityId = nil; mentionCache = [:]; selectedProjectIds = []
        phase = .signedOut
    }

    var visibleProjects: [Project] {
        selectedProjectIds.isEmpty ? projects : projects.filter { selectedProjectIds.contains($0.id) }
    }

    /// Display names for @<GUID> mentions found in the given texts.
    func mentionNames(in texts: [String]) async -> [String: String] {
        let ids = Set(texts.flatMap { $0.matches(of: #/@<([0-9a-fA-F-]{36})>/#).map { String($0.1).lowercased() } })
        let missing = ids.filter { mentionCache[$0] == nil }
        if !missing.isEmpty, let client, let names = try? await client.identityNames(Array(missing)) {
            mentionCache.merge(names) { $1 }
        }
        return mentionCache.filter { ids.contains($0.key) }
    }
}
