import SwiftUI
import AzDevOpsKit

// Placeholder tab; replaced by its feature ticket.
struct CodeScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("程式碼", systemImage: "chevron.left.forwardslash.chevron.right", description: Text("即將推出"))
                .navigationTitle("程式碼")
        }
    }
}
