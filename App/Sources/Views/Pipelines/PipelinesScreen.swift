import SwiftUI
import AzDevOpsKit

// Placeholder tab; replaced by its feature ticket.
struct PipelinesScreen: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("Pipelines", systemImage: "play.circle", description: Text("即將推出"))
                .navigationTitle("Pipelines")
        }
    }
}
