import SwiftUI

/// A stop on a drawn route (branch → branch). Hollow marks where it starts, filled where it lands.
struct RouteNode: View {
    let name: String
    let caption: String
    var filled = false
    var menu = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if filled { Circle().fill(Theme.accent) }
                else { Circle().strokeBorder(Theme.accent, lineWidth: 2.5) }
            }
            .frame(width: 16, height: 16)
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(caption).font(.caption).foregroundStyle(.secondary)
                Text(name)
                    .font(.subheadline.monospaced().weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if menu {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}

/// The arrow between two RouteNodes, labelled with what travels along it.
struct RouteLink<Label: View>: View {
    @ViewBuilder let label: Label

    var body: some View {
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                Rectangle().fill(Theme.accent.opacity(0.45)).frame(width: 2)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 22)
            .accessibilityHidden(true)
            label
            Spacer(minLength: 0)
        }
        .frame(minHeight: 36)
    }
}
