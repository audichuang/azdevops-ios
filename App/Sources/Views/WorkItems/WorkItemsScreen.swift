import SwiftUI
import AzDevOpsKit

// Placeholder tab; replaced by its feature ticket.
struct WorkItemsScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("工作項目", systemImage: "checklist", description: Text("即將推出"))
                .navigationTitle("工作項目")
        }
    }
}
