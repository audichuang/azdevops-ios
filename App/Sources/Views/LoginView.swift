import SwiftUI
import AzDevOpsKit

struct LoginView: View {
    @Environment(Session.self) private var session
    @State private var token = ""
    @State private var organization = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "arrow.triangle.pull")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(.tint)
                            .padding(16)
                            .glassEffect(.regular.tint(.accentColor.opacity(0.2)), in: .rect(cornerRadius: 22))
                        Text("Azure DevOps").font(.largeTitle.bold())
                        Text("用 Personal Access Token 登入。Token 只存在這台裝置的鑰匙圈。")
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        SecureField("Personal Access Token", text: $token)
                            .textContentType(.password)
                            .focused($focused)
                            .padding(14)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 14))
                        TextField("組織名稱（選填，例如 contoso）", text: $organization)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(14)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 14))
                        Text("不填組織時，Token 需要建立在「All accessible organizations」並有 User Profile 讀取權限。需要的權限：Code（讀寫）、Work Items（讀寫）、Project and Team（讀）。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.red)
                    }

                    Button {
                        Task { await signIn() }
                    } label: {
                        Group { if busy { ProgressView() } else { Text("登入").bold() } }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(token.isEmpty || busy)

                    Button("用示範資料看看") { Task { await session.startDemo() } }
                        .frame(maxWidth: .infinity)
                }
                .padding(24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func signIn() async {
        busy = true; error = nil
        defer { busy = false }
        do { try await session.signIn(token: token, organization: organization) }
        catch APIError.unauthorized where organization.isEmpty {
            error = "這組 Token 無法列出組織。請填入組織名稱再試一次，或確認 Token 建立時選了 All accessible organizations。"
        } catch { self.error = error.localizedDescription }
    }
}

struct OrganizationPicker: View {
    @Environment(Session.self) private var session
    let accounts: [Account]
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List(accounts) { account in
                Button(account.accountName) {
                    Task { do { try await session.choose(account) } catch { self.error = error.localizedDescription } }
                }
            }
            .navigationTitle("選擇組織")
            .overlay(alignment: .bottom) { if let error { Text(error).foregroundStyle(.red).padding() } }
        }
    }
}

struct SettingsScreen: View {
    @Environment(Session.self) private var session

    var body: some View {
        @Bindable var session = session
        NavigationStack {
            Form {
                Section("帳號") {
                    LabeledContent("組織", value: session.organization ?? "")
                    if let p = session.profile { LabeledContent("使用者", value: p.displayName) }
                    if session.isDemo { Text("目前是示範資料，所有寫入都不會送出。").foregroundStyle(.secondary) }
                }
                Section {
                    ForEach(session.projects) { project in
                        Toggle(project.name, isOn: Binding(
                            get: { session.selectedProjectIds.isEmpty || session.selectedProjectIds.contains(project.id) },
                            set: { on in
                                var ids = session.selectedProjectIds.isEmpty ? Set(session.projects.map(\.id)) : session.selectedProjectIds
                                if on { ids.insert(project.id) } else { ids.remove(project.id) }
                                session.selectedProjectIds = ids.count == session.projects.count ? [] : ids
                            }))
                    }
                } header: { Text("顯示的專案") } footer: { Text("Pull Request 列表與看板只顯示勾選的專案。") }
                Section { Button("登出", role: .destructive) { session.signOut() } }
            }
            .navigationTitle("設定")
        }
    }
}
