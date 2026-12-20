import SwiftUI

@main
struct AzDevOpsApp: App {
    @State private var session = Session()

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(DebugWidth())
                .environment(session)
                .task { await session.restore() }
        }
    }
}
