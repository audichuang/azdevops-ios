import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    /// Light/dark pair resolved by trait.
    init(light: String, dark: String) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

enum Theme {
    // MARK: Brand
    static let accent      = Color(light: "#2F5BEA", dark: "#7A9BFF")
    static let accentSoft  = Color(light: "#E8EEFD", dark: "#1A2547")   // selected row / chip bg

    // MARK: PR status
    static let prActive    = accent                                       // intentional
    static let prDraft     = Color(light: "#59636E", dark: "#9198A1")
    static let prCompleted = Color(light: "#8250DF", dark: "#B48CFF")   // merged = purple
    static let prAbandoned = Color(light: "#CF222E", dark: "#F85149")
    static let prConflict  = Color(light: "#BC4C00", dark: "#F0883E")

    // MARK: Votes (Vote.tint maps here)
    static let voteApproved        = Color(light: "#1A7F37", dark: "#3FB950")
    static let voteApprovedSuggest = Color(light: "#4D7A00", dark: "#8DCB4A")
    static let voteWaiting         = Color(light: "#BC4C00", dark: "#F0883E")
    static let voteRejected        = Color(light: "#CF222E", dark: "#F85149")
    static let voteNone            = Color.secondary

    // MARK: Text on a 12% tint of the same hue (pills). Plain status colours drop to ~4.3:1 there.
    static let greenOnTint  = Color(light: "#116329", dark: "#3FB950")
    static let limeOnTint   = Color(light: "#3A5C00", dark: "#A3D96A")
    static let orangeOnTint = Color(light: "#953800", dark: "#F0883E")
    static let redOnTint    = Color(light: "#A40E26", dark: "#FF7B72")
    static let purpleOnTint = Color(light: "#6639BA", dark: "#C9A6FF")
    static let blueOnTint   = Color(light: "#1F45C4", dark: "#9DB5FF")
    static let yellowOnTint = Color(light: "#7D4E00", dark: "#E3B341")
    static let grayOnTint   = Color(light: "#424A53", dark: "#B1B8C0")

    // MARK: Checks / policies
    static let checkPass    = voteApproved
    static let checkFail    = voteRejected
    static let checkRunning = Color(light: "#9A6700", dark: "#D29922")

    // MARK: Work item types: FALLBACK ONLY.
    // BoardsModel reads the server colour via typeInfo(for:)?.color; use these only when that is nil.
    static let witFallback: [String: Color] = [
        "Bug": Color(light: "#CC293D", dark: "#E5485C"),
        "User Story": Color(light: "#009CCC", dark: "#3BBFE6"),
        "Product Backlog Item": Color(light: "#009CCC", dark: "#3BBFE6"),
        "Task": Color(light: "#A68500", dark: "#F2CB1D"),
        "Feature": Color(light: "#773B93", dark: "#B07CCB"),
        "Epic": Color(light: "#E06C00", dark: "#FF9A3D"),
        "Issue": Color(light: "#B4009E", dark: "#E04FCB"),
        "Test Case": Color(light: "#004B50", dark: "#3E9AA0"),
    ]

    // MARK: Diff
    static let diffAddBG      = Color(light: "#E6FFEC", dark: "#0F2A1B")
    static let diffAddWord    = Color(light: "#ACF2BD", dark: "#1D5C34")
    static let diffAddGutter  = Color(light: "#CCFFD8", dark: "#173A25")
    static let diffDelBG      = Color(light: "#FFEBE9", dark: "#33151A")
    static let diffDelWord    = Color(light: "#FFCECB", dark: "#6E2630")
    static let diffDelGutter  = Color(light: "#FFD7D5", dark: "#4A1C22")
    static let diffHunkBG     = Color(light: "#DDF4FF", dark: "#132339")
    static let diffText       = Color(light: "#1F2328", dark: "#E6EDF3")
    static let diffLineNumber = Color(light: "#6E7781", dark: "#8B949E")
    static let diffEmptySide  = Color(light: "#F6F8FA", dark: "#161B22")   // split view filler
    static let codeBG         = Color(light: "#FFFFFF", dark: "#0D1117")

    // MARK: Surfaces
    static let canvas  = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let columnBG = Color.primary.opacity(0.04)                    // board column

    // MARK: Type (Dynamic Type everywhere except code)
    enum Font {
        static let rowTitle    = SwiftUI.Font.body.weight(.semibold)
        static let rowMeta     = SwiftUI.Font.subheadline
        static let rowCaption  = SwiftUI.Font.caption
        static let sectionHead = SwiftUI.Font.footnote.weight(.semibold)
        static let pill        = SwiftUI.Font.caption.weight(.semibold)
        static let id          = SwiftUI.Font.caption.monospacedDigit()
        static let branch      = SwiftUI.Font.caption.monospaced()
        static let sha         = SwiftUI.Font.caption.monospaced()
        static func code(size: CGFloat) -> SwiftUI.Font { .system(size: size, design: .monospaced) }
        static let codeDefaultCompact: CGFloat = 12   // iPhone / narrow
        static let codeDefaultRegular: CGFloat = 13   // iPad / wide; user range 11...16
    }

    // MARK: Spacing (4pt grid)
    enum Space {
        static let xxs: CGFloat = 2, xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12
        static let l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
    }

    // MARK: Radius
    enum Radius {
        static let chip: CGFloat = 8
        static let card: CGFloat = 16      // board card
        static let column: CGFloat = 20    // board column
    }

    // MARK: Sizes
    enum Size {
        static let rowMinHeight: CGFloat = 60
        static let avatarRow: CGFloat = 28
        static let avatarStack: CGFloat = 20
        static let diffGutter: CGFloat = 44
        static let typeStripe: CGFloat = 4
        static let fileTreeWidth: CGFloat = 300
    }

    // MARK: Layout breakpoints (measured width, not device)
    enum Breakpoint {
        static let twoPane: CGFloat = 700       // measured on the window (root view)
        static let splitDiff: CGFloat = 760     // measured on the diff pane itself
        static let threePane: CGFloat = 1100    // measured on the window
        static let inspectorDefaultOpen: CGFloat = 1300
    }
}