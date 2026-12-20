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
                        Text("Bluedeck").font(.largeTitle.bold())
                        Text("Azure DevOps 的 PR 審核與看板。用 Personal Access Token 登入，Token 只存在這台裝置的鑰匙圈。")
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
                        DisclosureGroup("如何建立 PAT") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("1. 在瀏覽器登入 Azure DevOps，點右上角的 User settings，選 Personal access tokens。")
                                Text("2. 按 New Token，名稱隨意；Organization 想一次列出全部組織就選 All accessible organizations。")
                                Text("3. 勾選權限：Code（Read & write）、Work Items（Read & write）、Project and Team（Read）；要看 Pipeline 再加 Build（Read）。")
                                Text("4. 建立後複製 Token（只會顯示一次）貼到上面的欄位。")
                                Link("開啟 Token 管理頁（需先填組織名稱）", destination: patPageURL)
                                    .disabled(organization.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.top, 6)
                        }
                        .font(.footnote.weight(.medium))
                    }

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(Theme.voteRejected)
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

    private var patPageURL: URL {
        let org = organization.trimmingCharacters(in: .whitespaces).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        return URL(string: "https://dev.azure.com/\(org)/_usersSettings/tokens") ?? URL(string: "https://dev.azure.com")!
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
            .overlay(alignment: .bottom) { if let error { Text(error).foregroundStyle(Theme.voteRejected).padding() } }
        }
    }
}
