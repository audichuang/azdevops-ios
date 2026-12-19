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
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .cyan]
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

struct Pill: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = .secondary
    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .labelStyle(.titleAndIcon)
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .foregroundStyle(tint)
        .background(tint.opacity(0.14), in: .capsule)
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
        case .approved, .approvedWithSuggestions: .green
        case .none: .secondary
        case .waitingForAuthor: .orange
        case .rejected: .red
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
