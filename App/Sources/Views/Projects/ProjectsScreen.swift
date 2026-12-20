import SwiftUI
import AzDevOpsKit

// Placeholder tab; replaced by its feature ticket.
struct ProjectsScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("專案", systemImage: "folder", description: Text("即將推出"))
                .navigationTitle("專案")
        }
    }
}
