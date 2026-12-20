import SwiftUI
import AzDevOpsKit

/// Colours and symbols for work item types and states, keyed by lower-cased type name.
struct WorkItemStyle {
    var types: [String: WorkItemTypeInfo] = [:]

    init(types: [String: WorkItemTypeInfo] = [:]) { self.types = types }
    init(list: [WorkItemTypeInfo]) { types = Dictionary(list.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a }) }

    /// Lower-cased state category (proposed, inprogress, resolved, completed, removed) when the type is known.
    func category(of state: String, type typeName: String) -> String? {
        typeInfo(for: typeName)?.states?.first { $0.name.caseInsensitiveCompare(state) == .orderedSame }?.category?.lowercased()
    }

    func isCompleted(_ state: String, type typeName: String) -> Bool {
        if let cat = category(of: state, type: typeName) { return cat == "completed" }
        return ["closed", "done", "completed"].contains(state.lowercased())
    }

    func isRemoved(_ state: String, type typeName: String) -> Bool {
        if let cat = category(of: state, type: typeName) { return cat == "removed" }
        return state.lowercased() == "removed"
    }

    func typeInfo(for typeName: String) -> WorkItemTypeInfo? {
        types[typeName.lowercased()]
    }

    func typeColor(for typeName: String) -> Color {
        if let hex = typeInfo(for: typeName)?.color, let color = Color(hex: hex) { return color }
        switch typeName.lowercased() {
        case "bug": return Theme.witFallback["Bug"]!
        case "user story", "product backlog item": return Theme.witFallback["User Story"]!
        case "feature": return Theme.witFallback["Feature"]!
        case "epic": return Theme.witFallback["Epic"]!
        case "task": return Theme.witFallback["Task"]!
        case "issue": return Theme.witFallback["Issue"]!
        case "test case": return Theme.witFallback["Test Case"]!
        default: return Theme.accent
        }
    }

    func typeSymbol(for typeName: String) -> String {
        switch typeName.lowercased() {
        case "bug": "ladybug.fill"
        case "user story", "product backlog item": "book.closed.fill"
        case "feature": "trophy.fill"
        case "epic": "crown.fill"
        case "task": "checkmark.square.fill"
        case "issue": "exclamationmark.circle.fill"
        default: "square.fill"
        }
    }

    func stateColor(for stateName: String, type typeName: String) -> Color {
        if let hex = typeInfo(for: typeName)?.states?.first(where: { $0.name.caseInsensitiveCompare(stateName) == .orderedSame })?.color,
           let color = Color(hex: hex) {
            return color
        }
        switch stateName.lowercased() {
        case "new", "to do", "proposed": return .secondary
        case "active", "doing", "in progress", "committed": return Theme.accent
        case "resolved", "in review": return Theme.voteWaiting
        case "closed", "done", "completed": return Theme.voteApproved
        default: return .secondary
        }
    }

}
