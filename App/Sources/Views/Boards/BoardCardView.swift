import SwiftUI
import UniformTypeIdentifiers
import AzDevOpsKit

struct DraggedCard: Codable, Transferable, Sendable {
    let id: Int
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

struct BoardCardView: View {
    let item: WorkItem
    let typeColor: Color
    let typeSymbol: String
    var isSelected: Bool = false
    var showLaneTag: String? = nil
    var childProgress: ChildProgress? = nil

    private var priority: Int? {
        item.fields["Microsoft.VSTS.Common.Priority"]?.double.map(Int.init)
    }

    private var effortText: String? {
        guard let value = item.fields["Microsoft.VSTS.Scheduling.StoryPoints"]?.double
                ?? item.fields["Microsoft.VSTS.Scheduling.Effort"]?.double,
              value > 0 else { return nil }
        return value.rounded() == value ? "\(Int(value)) 點" : String(format: "%.1f 點", value)
    }

    private var commentCount: Int {
        item.fields["System.CommentCount"]?.double.map(Int.init) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow
            Text(item.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            if !item.tags.isEmpty || showLaneTag != nil {
                FlowRow(spacing: 5) {
                    if let lane = showLaneTag {
                        Pill(text: lane, systemImage: "bolt.fill", tone: .warning)
                    }
                    ForEach(item.tags, id: \.self) { tag in
                        Pill(text: tag, tone: .info)
                    }
                }
            }

            footerRow
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(typeColor)
                .frame(width: 4.5)
        }
        .clipShape(.rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2 : 0.6)
        }
        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.type) #\(String(item.id)) \(item.title)")
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(systemName: typeSymbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(typeColor)
            Text(verbatim: "#\(item.id)")
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let priority {
                priorityBadge(priority)
            }
            if let effortText {
                Text(effortText)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(.secondary)
                    .background(.fill.tertiary, in: .capsule)
            }
        }
    }

    private func priorityBadge(_ p: Int) -> some View {
        let tint: Color = switch p {
        case 1: Theme.voteRejected
        case 2: Theme.voteWaiting
        default: .secondary
        }
        return Text("P\(p)")
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: .capsule)
    }

    private var footerRow: some View {
        HStack(spacing: 7) {
            if let assignee = item.assignedTo {
                Avatar(identity: assignee, size: 22)
                Text(assignee.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Image(systemName: "person.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(.quaternary)
                Text("未指派")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if let childProgress {
                let allDone = childProgress.done == childProgress.total
                HStack(spacing: 3) {
                    Image(systemName: "checklist")
                    Text("\(childProgress.done)/\(childProgress.total)").monospacedDigit()
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(allDone ? Theme.voteApproved : .secondary)
            }
            if commentCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "bubble.right")
                    Text("\(commentCount)").monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }
}
