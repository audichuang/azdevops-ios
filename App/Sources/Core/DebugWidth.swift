import SwiftUI

/// Debug-only stand-in for iPad Split View: `-debugWidth 340` renders the app in a column of that width and reports the size class iPadOS would.
struct DebugWidth: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-debugWidth"), i + 1 < args.count, let w = Double(args[i + 1]) {
            content
                .frame(width: w)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.horizontalSizeClass, w < 678 ? .compact : .regular)
        } else { content }
        #else
        content
        #endif
    }
}
