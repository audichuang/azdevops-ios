import SwiftUI
import AzDevOpsKit

/// Avatar loaded with the PAT (Azure avatar URLs need auth); falls back to initials.
struct Avatar: View {
    let identity: IdentityRef?
    var size: CGFloat = 28
    @Environment(Session.self) private var session: Session?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(color.gradient)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Text(initials).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white) }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        .task(id: cacheKey) { await load() }
    }

    private var cacheKey: String? {
        guard let identity else { return nil }
        if !identity.id.isEmpty { return identity.id }
        return identity.descriptor ?? identity.imageUrl
    }

    private var initials: String {
        let parts = (identity?.displayName ?? "?").split(separator: " ").prefix(2)
        return parts.compactMap(\.first).map(String.init).joined().uppercased()
    }

    private var color: Color {
        let palette: [Color] = [Theme.accent, Theme.prCompleted, Theme.voteWaiting, Theme.voteApproved, Theme.witFallback["Feature"]!, Theme.witFallback["User Story"]!, Theme.witFallback["Issue"]!, Theme.witFallback["Test Case"]!]
        let hash = (identity?.id ?? "").unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[hash % palette.count]
    }

    private func load() async {
        guard let identity, let cacheKey, !cacheKey.isEmpty else { return }
        if let cached = AvatarCache.shared.object(forKey: cacheKey as NSString) { image = cached; return }
        guard let session, let client = session.client, !session.isDemo else { return }
        var loaded: UIImage?
        if let lookup = identity.descriptor ?? (identity.id.isEmpty ? nil : identity.id),
           let data = try? await client.avatar(descriptorOrId: lookup),
           let img = UIImage(data: data) {
            loaded = img
        } else if let raw = identity.imageUrl, let url = URL(string: raw),
                  let data = try? await client.authorizedData(url),
                  let img = UIImage(data: data) {
            loaded = img
        }
        guard let loaded else { return }
        AvatarCache.shared.setObject(loaded, forKey: cacheKey as NSString)
        image = loaded
    }
}

enum AvatarCache { nonisolated(unsafe) static let shared = NSCache<NSString, UIImage>() }

/// Fill/text pairs for pills: text uses the *OnTint tokens because plain status colours lose contrast on their own 12% tint.
enum Tone {
    case info, neutral, success, lime, warning, danger, purple, yellow
    var fill: Color {
        switch self {
        case .info: Theme.accent
        case .neutral: Theme.prDraft
        case .success: Theme.voteApproved
        case .lime: Theme.voteApprovedSuggest
        case .warning: Theme.voteWaiting
        case .danger: Theme.voteRejected
        case .purple: Theme.prCompleted
        case .yellow: Theme.checkRunning
        }
    }
    var text: Color {
        switch self {
        case .info: Theme.blueOnTint
        case .neutral: Theme.grayOnTint
        case .success: Theme.greenOnTint
        case .lime: Theme.limeOnTint
        case .warning: Theme.orangeOnTint
        case .danger: Theme.redOnTint
        case .purple: Theme.purpleOnTint
        case .yellow: Theme.yellowOnTint
        }
    }
}

struct Pill: View {
    let text: String
    var systemImage: String? = nil
    var fill: Color
    var textColor: Color
    init(text: String, systemImage: String? = nil, tone: Tone = .neutral) {
        self.text = text; self.systemImage = systemImage; fill = tone.fill; textColor = tone.text
    }
    /// For colours that come from the server (work item types, states): neutral text, tinted fill.
    init(text: String, systemImage: String? = nil, tint: Color) {
        self.text = text; self.systemImage = systemImage; fill = tint; textColor = .primary
    }
    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .labelStyle(.titleAndIcon)
        .font(Theme.Font.pill)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(textColor)
        .background(fill.opacity(0.12), in: .capsule)
    }
}

extension Vote {
    var label: String {
        switch self {
        case .approved: "已核准"
        case .approvedWithSuggestions: "核准但有建議"
        case .none: "尚未投票"
        case .waitingForAuthor: "等待作者"
        case .rejected: "已拒絕"
        }
    }
    /// Action verb wording for casting or changing a review vote.
    var actionLabel: String {
        switch self {
        case .approved: "核准"
        case .approvedWithSuggestions: "核准並附建議"
        case .waitingForAuthor: "要求修改"
        case .rejected: "拒絕"
        case .none: "重設投票"
        }
    }
    var actionSubtitle: String {
        switch self {
        case .approved: "同意目前變更"
        case .approvedWithSuggestions: "可合併，但附帶建議"
        case .waitingForAuthor: "等待作者修改後再審查"
        case .rejected: "不建議合併目前變更"
        case .none: "清除目前的審查投票"
        }
    }
    var symbol: String {
        switch self {
        case .approved: "checkmark.circle.fill"
        case .approvedWithSuggestions: "checkmark.circle.badge.questionmark.fill"
        case .none: "circle.dotted"
        case .waitingForAuthor: "clock.fill"
        case .rejected: "xmark.circle.fill"
        }
    }
    var badgeSymbol: String {
        switch self {
        case .approved, .approvedWithSuggestions: "checkmark"
        case .none: ""
        case .waitingForAuthor: "clock"
        case .rejected: "xmark"
        }
    }
    var tint: Color {
        switch self {
        case .approved: Theme.voteApproved
        case .approvedWithSuggestions: Theme.voteApprovedSuggest
        case .none: Theme.voteNone
        case .waitingForAuthor: Theme.voteWaiting
        case .rejected: Theme.voteRejected
        }
    }
}

/// Avatar with a small vote badge.
struct ReviewerAvatar: View {
    let reviewer: Reviewer
    var size: CGFloat = 26
    var body: some View {
        Avatar(identity: IdentityRef(id: reviewer.id, displayName: reviewer.displayName, imageUrl: reviewer.imageUrl, descriptor: reviewer.descriptor), size: size)
            .overlay(alignment: .bottomTrailing) {
                if reviewer.voteValue != .none {
                    Image(systemName: reviewer.voteValue.badgeSymbol)
                        .font(.system(size: size * 0.26, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: size * 0.46, height: size * 0.46)
                        .background(reviewer.voteValue.tint, in: .circle)
                        .overlay(Circle().stroke(.background, lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
            }
    }
}

struct ErrorBanner: View {
    let error: Error
    var retry: (() -> Void)? = nil
    var body: some View {
        ContentUnavailableView {
            Label("載入失敗", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error.localizedDescription)
        } actions: {
            if let retry { Button("重試", action: retry).buttonStyle(.glassProminent) }
        }
    }
}

extension Date {
    var relative: String { formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }
}

extension Color {
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 8 { s = String(s.dropFirst(2)) }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// Generic async loader state used by screens.
enum Loadable<Value> {
    case loading, loaded(Value), failed(Error)
    var value: Value? { if case let .loaded(v) = self { v } else { nil } }
}
