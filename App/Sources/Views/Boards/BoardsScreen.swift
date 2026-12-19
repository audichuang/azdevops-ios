import SwiftUI
import AzDevOpsKit

struct BoardsScreen: View {
    var body: some View {
        NavigationStack { ContentUnavailableView("看板即將推出", systemImage: "rectangle.split.3x1") .navigationTitle("看板") }
    }
}
