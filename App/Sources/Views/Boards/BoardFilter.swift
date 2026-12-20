import Foundation
import AzDevOpsKit

/// In-place filter for the board; the keyword search stays in the screen's search field.
struct BoardFilter: Equatable {
    static let unassigned = "\u{0}unassigned"
    var assignee: String?
    var type: String?
    var tag: String?
    var iterationPath: String?

    var isActive: Bool { assignee != nil || type != nil || tag != nil || iterationPath != nil }
    var activeCount: Int { [assignee, type, tag, iterationPath].compactMap { $0 }.count }

    func matches(_ item: WorkItem) -> Bool {
        if let assignee, (item.assignedTo?.displayName ?? Self.unassigned) != assignee { return false }
        if let type, item.type != type { return false }
        if let tag, !item.tags.contains(tag) { return false }
        if let iterationPath, item.string("System.IterationPath") != iterationPath { return false }
        return true
    }
}
