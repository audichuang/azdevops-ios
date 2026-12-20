import SwiftUI
import AzDevOpsKit

struct WorkItemRef: Hashable {
    let id: Int
    let project: String
    init(id: Int, project: String) { self.id = id; self.project = project }
    init(_ item: WorkItem) { id = item.id; project = item.project }
}

/// Work item types per project, fetched once per session; shared by every screen that colours items.
@MainActor
enum StyleCache {
    private static var cache: [String: WorkItemStyle] = [:]

    static func style(_ client: AzureClient, project: String) async -> WorkItemStyle {
        let key = client.organization + "/" + project.lowercased()
        if let cached = cache[key] { return cached }
        let types = (try? await client.workItemTypes(project: project)) ?? []
        let style = WorkItemStyle(list: types)
        if !types.isEmpty { cache[key] = style }
        return style
    }

    static func styles(_ client: AzureClient, projects: Set<String>) async -> [String: WorkItemStyle] {
        var out: [String: WorkItemStyle] = [:]
        for p in projects { out[p] = await style(client, project: p) }
        return out
    }
}

struct WorkItemRow: View {
    let item: WorkItem
    let style: WorkItemStyle
    var showsProject = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(style.typeColor(for: item.type)).frame(width: 4)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2)
                HStack(spacing: 6) {
                    Image(systemName: style.typeSymbol(for: item.type)).foregroundStyle(style.typeColor(for: item.type))
                    Text(verbatim: "#\(item.id)").monospacedDigit()
                    if showsProject, !item.project.isEmpty { Text("· " + item.project).lineLimit(1) }
                    if let changed = item.fields["System.ChangedDate"]?.string.flatMap(AzureJSONDate.parse) {
                        Text("· " + changed.relative).lineLimit(1).fixedSize()
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 6) {
                Pill(text: item.state, tint: style.stateColor(for: item.state, type: item.type))
                if let assignee = item.assignedTo { Avatar(identity: assignee, size: 22) }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

enum AzureJSONDate {
    static func parse(_ s: String) -> Date? {
        (try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)))
            ?? (try? Date(s, strategy: .iso8601))
    }
}

/// Loads a work item by reference and shows it in the card editor (fields, Markdown, comments, links, history).
struct WorkItemLoaderView: View {
    let ref: WorkItemRef
    var initial: WorkItem? = nil
    var onOpenItem: ((WorkItemRef) -> Void)? = nil
    var onChanged: ((WorkItem) -> Void)? = nil

    @Environment(Session.self) private var session
    @State private var item: WorkItem?
    @State private var style = WorkItemStyle()
    @State private var error: Error?

    var body: some View {
        Group {
            if let item {
                CardDetailView(
                    item: item,
                    fallbackProject: ref.project,
                    typeInfo: style.typeInfo(for: item.type),
                    typeColor: style.typeColor(for: item.type),
                    typeSymbol: style.typeSymbol(for: item.type),
                    stateColorProvider: { state, type in style.stateColor(for: state, type: type) },
                    onUpdated: { updated, _ in onChanged?(updated) },
                    onOpenItem: onOpenItem.map { open in { id in open(WorkItemRef(id: id, project: ref.project)) } }
                )
                .id(item.id)
            } else if let error {
                ErrorBanner(error: error) { Task { await load() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: ref) { await load() }
    }

    private func load() async {
        guard let client = session.client else { return }
        error = nil
        item = initial?.id == ref.id ? initial : nil
        do {
            async let styleTask = StyleCache.style(client, project: ref.project)
            if item == nil {
                guard let fetched = try await client.workItems(ids: [ref.id], fields: WorkItem.listFields).first else { throw APIError.http(status: 404, message: "找不到工作項目 #\(ref.id)", typeKey: nil) }
                item = fetched
            }
            style = await styleTask
        } catch {
            if !(error is CancellationError) { self.error = error }
        }
    }
}
