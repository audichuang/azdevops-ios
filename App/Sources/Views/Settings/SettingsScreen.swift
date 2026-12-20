import SwiftUI
import AzDevOpsKit

/// Opened from the avatar (sidebar on iPad, top-left on iPhone).
struct SettingsScreen: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Avatar(identity: session.meIdentity, size: 56)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(session.profile?.displayName ?? "—").font(.title3.bold())
                            if let e = session.profile?.emailAddress { Text(e).font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                }
                Section {
                    LabeledContent("組織", value: session.organization ?? "")
                    LabeledContent("專案數", value: "\(session.projects.count)")
                    if session.isDemo { Text("目前是示範資料，所有寫入都不會送出。").foregroundStyle(.secondary) }
                } header: { Text("帳號") } footer: {
                    if !session.isDemo { Text("要換組織：登出後重新登入。Token 建立在 All accessible organizations 時，組織欄留白就能從清單挑選。專案範圍會依組織與帳號分開記住。") }
                }
                Section {
                    Button("登出", role: .destructive) { dismiss(); session.signOut() }
                }
                Section("關於") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Text("Bluedeck：Azure DevOps 的 PR 審核與看板 App。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
