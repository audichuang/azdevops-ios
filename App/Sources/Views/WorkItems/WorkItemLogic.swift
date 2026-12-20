import Foundation
import AzDevOpsKit

// MARK: Editing

/// Editable fields of a work item. `patchOps` yields only what changed, always led by a test on /rev.
struct WorkItemDraft: Equatable {
    var title: String
    var assignee: IdentityRef?
    var area: String
    var iteration: String
    var priority: Int?
    var tags: [String]
    var effortText: String

    private var trimmedEffortText: String {
        effortText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEffortValid: Bool {
        let text = trimmedEffortText
        guard !text.isEmpty else { return true }
        guard let value = Double(text), value.isFinite else { return false }
        return true
    }

    var effort: Double? {
        get {
            let text = trimmedEffortText
            guard !text.isEmpty, let value = Double(text), value.isFinite else { return nil }
            return value
        }
        set {
            effortText = Self.formatEffort(newValue)
        }
    }

    private static func formatEffort(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return value.rounded() == value && value >= Double(Int.min) && value <= Double(Int.max)
            ? String(Int(value))
            : String(value)
    }

    init(item: WorkItem) {
        title = item.title
        assignee = item.assignedTo
        area = item.string("System.AreaPath") ?? ""
        iteration = item.string("System.IterationPath") ?? ""
        priority = item.fields["Microsoft.VSTS.Common.Priority"]?.double.map(Int.init)
        tags = item.tags
        effortText = Self.formatEffort(item.effort)
    }

    func patchOps(from item: WorkItem) -> [PatchOp] {
        let old = WorkItemDraft(item: item)
        var ops: [PatchOp] = []
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if newTitle != old.title, !newTitle.isEmpty { ops.append(.set("System.Title", newTitle)) }
        if assignee?.id != old.assignee?.id { ops.append(.set("System.AssignedTo", assignee.map { $0.uniqueName ?? $0.displayName } ?? "")) }
        if area != old.area, !area.isEmpty { ops.append(.set("System.AreaPath", area)) }
        if iteration != old.iteration, !iteration.isEmpty { ops.append(.set("System.IterationPath", iteration)) }
        if priority != old.priority {
            if let priority {
                ops.append(PatchOp("add", "/fields/Microsoft.VSTS.Common.Priority", .number(Double(priority))))
            } else {
                ops.append(.remove("Microsoft.VSTS.Common.Priority"))
            }
        }
        if tags != old.tags { ops.append(.set("System.Tags", tags.joined(separator: "; "))) }
        if isEffortValid, effort != old.effort {
            let field = item.effortField ?? "Microsoft.VSTS.Scheduling.StoryPoints"
            if let effort {
                ops.append(PatchOp("add", "/fields/" + field, .number(effort)))
            } else {
                ops.append(.remove(field))
            }
        }
        guard !ops.isEmpty else { return [] }
        return (item.rev.map { [PatchOp.test(rev: $0)] } ?? []) + ops
    }

    /// Tags typed into the editor: trimmed, no semicolons (the field separator), no case-insensitive duplicates.
    static func adding(tag raw: String, to tags: [String]) -> [String] {
        let tag = raw.replacingOccurrences(of: ";", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { return tags }
        return tags + [tag]
    }
}

/// Picker data for one project, loaded in parallel; each part degrades to empty on failure.
struct ProjectMetadata: Sendable {
    var areas: [String] = []
    var iterations: [String] = []
    var tags: [String] = []
    var members: [IdentityRef] = []
    var types: [WorkItemTypeInfo] = []

    static func load(_ client: AzureClient, project: String) async -> ProjectMetadata {
        async let nodes = try? client.classificationNodes(project: project)
        async let tags = try? client.tags(project: project)
        async let members = try? client.projectMembers(project: project)
        async let types = try? client.workItemTypes(project: project)
        var meta = ProjectMetadata()
        let roots = await nodes ?? []
        meta.areas = roots.first { $0.structureType == "area" }?.paths() ?? []
        meta.iterations = roots.first { $0.structureType == "iteration" }?.paths() ?? []
        meta.tags = (await tags ?? []).map(\.name)
        meta.members = await members ?? []
        meta.types = await types ?? []
        return meta
    }

    static let hiddenTypes: Set<String> = ["test plan", "test suite", "shared steps", "shared parameter", "code review request", "code review response", "feedback request", "feedback response"]
    var creatableTypes: [WorkItemTypeInfo] { types.filter { !Self.hiddenTypes.contains($0.name.lowercased()) } }
    var defaultType: String? {
        let names = creatableTypes.map(\.name)
        return ["User Story", "Product Backlog Item", "Requirement", "Task", "Bug"].first(where: names.contains) ?? names.first
    }
}

// MARK: List filtering

struct WorkItemListFilter: Equatable {
    static let unassigned = "\u{0}unassigned"
    var type: String?
    var state: String?
    var area: String?
    var assignee: String?
    var search = ""

    var isActive: Bool { type != nil || state != nil || area != nil || assignee != nil }

    func apply(_ items: [WorkItem]) -> [WorkItem] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            if let type, item.type != type { return false }
            if let state, item.state != state { return false }
            if let area, item.string("System.AreaPath") != area { return false }
            if let assignee, (item.assignedTo?.displayName ?? Self.unassigned) != assignee { return false }
            guard !q.isEmpty else { return true }
            return item.title.lowercased().contains(q) || "#\(item.id)".contains(q) || String(item.id) == q
        }
    }

    static func options(_ items: [WorkItem], _ key: (WorkItem) -> String?) -> [String] {
        Array(Set(items.compactMap(key))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

// MARK: Sprint summary

struct SprintSummary {
    struct Group: Identifiable { let state: String; let items: [WorkItem]; var id: String { state } }
    let groups: [Group]
    let done: Int
    let total: Int
    let donePoints: Double
    let totalPoints: Double

    var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }
    var pointsFraction: Double { totalPoints == 0 ? 0 : donePoints / totalPoints }

    init(items: [WorkItem], style: WorkItemStyle) {
        func rank(_ item: WorkItem) -> Int {
            switch style.category(of: item.state, type: item.type) {
            case "proposed": 0
            case "inprogress": 1
            case "resolved": 2
            case "completed": 3
            case "removed": 4
            default: style.isCompleted(item.state, type: item.type) ? 3 : (style.isRemoved(item.state, type: item.type) ? 4 : 1)
            }
        }
        let byState = Dictionary(grouping: items, by: \.state)
        groups = byState.map { Group(state: $0.key, items: $0.value) }
            .sorted { (rank($0.items[0]), $0.state) < (rank($1.items[0]), $1.state) }
        let live = items.filter { !style.isRemoved($0.state, type: $0.type) }
        let finished = live.filter { style.isCompleted($0.state, type: $0.type) }
        total = live.count
        done = finished.count
        totalPoints = live.compactMap(\.effort).reduce(0, +)
        donePoints = finished.compactMap(\.effort).reduce(0, +)
    }
}

// MARK: History

enum HistoryFormat {
    static let labels: [String: String] = [
        "System.Title": "標題", "System.State": "狀態", "System.AssignedTo": "負責人", "System.AreaPath": "區域", "System.IterationPath": "疊代",
        "System.Tags": "標籤", "Microsoft.VSTS.Common.Priority": "優先", "Microsoft.VSTS.Scheduling.StoryPoints": "點數",
        "Microsoft.VSTS.Scheduling.Effort": "點數", "Microsoft.VSTS.Scheduling.Size": "點數", "System.Description": "描述",
        "Microsoft.VSTS.Common.AcceptanceCriteria": "驗收條件",
    ]

    static func label(_ field: String) -> String { labels[field] ?? String(field.split(separator: ".").last ?? Substring(field)) }

    static func text(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        if case let .object(o) = value { return o["displayName"]?.string ?? "" }
        if case .null = value { return "" }
        let s = value.string ?? ""
        // Long rich-text values would swamp a compact list.
        return s.count > 60 ? String(s.prefix(60)) + "…" : s
    }

    /// One short line per visible change: "狀態：New → Active".
    static func lines(for update: WorkItemUpdate) -> [String] {
        var out = update.visibleChanges.map { field, change in
            let old = text(change.oldValue), new = text(change.newValue)
            let shownNew = new.isEmpty ? "（清空）" : new
            return old.isEmpty ? "\(label(field))：\(shownNew)" : "\(label(field))：\(old) → \(shownNew)"
        }
        if update.relations?.added?.isEmpty == false { out.append("新增連結") }
        if update.relations?.removed?.isEmpty == false { out.append("移除連結") }
        return out
    }
}
