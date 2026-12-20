import SwiftUI
import AzDevOpsKit

/// Shared changed-file row used by PR file trees and commit detail lists.
/// Displays the change badge (A/M/D/R), file name / path, rename origin,
/// optional viewed checkbox, comment count badge, and disclosure chevron.
struct ChangeFileRow: View {
    let change: ChangeEntry
    /// When true (flat lists such as commit detail), shows the directory path and full rename origin.
    /// When false (inside a folder tree), shows only the file name and short rename origin.
    var showFullPath: Bool = true
    var depth: Int = 0
    var indentStep: CGFloat = 14
    var isSelected: Bool = false
    var isViewed: Bool = false
    var commentCount: Int = 0
    var showChevron: Bool = false
    var onToggleViewed: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            if let onToggleViewed {
                Button(action: onToggleViewed) {
                    Image(systemName: isViewed ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .foregroundStyle(isViewed ? Theme.voteApproved : Color(.tertiaryLabel))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isViewed ? "取消已檢視 \(change.fileName)" : "標記已檢視 \(change.fileName)")
            }

            if let onSelect {
                Button(action: onSelect) {
                    rowContent
                        .padding(.leading, onToggleViewed == nil ? 8 : 2)
                        .padding(.trailing, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                rowContent
                    .padding(.leading, onToggleViewed == nil ? 8 : 2)
                    .padding(.trailing, 10)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .padding(.leading, CGFloat(depth) * indentStep)
        .frame(minHeight: 44)
        .background(
            isSelected
                ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                : (showChevron ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear)),
            in: .rect(cornerRadius: 10)
        )
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            Text(change.changeBadge)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(badgeTint)
                .frame(width: 18, height: 18)
                .background(badgeTint.opacity(0.15), in: .rect(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 2) {
                Text(change.fileName)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isViewed && !isSelected ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if showFullPath, let directory = parentDirectory {
                    Text(directory)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }

                if change.isRename, let original = change.originalPath {
                    let originLabel = showFullPath
                        ? original
                        : (original.split(separator: "/").last.map(String.init) ?? original)
                    Text("← \(originLabel)")
                        .font(showFullPath ? .caption2.monospaced() : .caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 4)

            if commentCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 9))
                    Text("\(commentCount)")
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.fill.tertiary, in: .capsule)
            }

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(.rect)
    }

    private var parentDirectory: String? {
        let parts = change.displayPath.split(separator: "/")
        guard parts.count > 1 else { return nil }
        return "/" + parts.dropLast().joined(separator: "/")
    }

    private var badgeTint: Color {
        if change.isAdd { return Theme.voteApproved }
        if change.isDelete { return Theme.voteRejected }
        if change.isRename { return Theme.prCompleted }
        return Theme.voteWaiting
    }
}
