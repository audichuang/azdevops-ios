import Foundation

extension ChangeEntry {
    /// Lowercased set of change types from comma-separated values such as `"edit, rename"`.
    public var changeTypeSet: Set<String> {
        Set(changeType.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }

    public var isAdd: Bool { changeTypeSet.contains("add") }
    public var isDelete: Bool { changeTypeSet.contains("delete") }
    public var isRename: Bool { changeTypeSet.contains("rename") }
    public var isEdit: Bool { changeTypeSet.contains("edit") }

    /// Canonical file path for display and navigation, falling back to `originalPath` for deletions.
    public var displayPath: String {
        item.path ?? originalPath ?? ""
    }

    /// True when the entry represents a folder rather than a file.
    public var isFolderEntry: Bool {
        displayPath.isEmpty || displayPath.hasSuffix("/")
    }

    /// Final path component (file name).
    public var fileName: String {
        displayPath.split(separator: "/").last.map(String.init) ?? displayPath
    }

    /// Single-letter change badge matching Azure DevOps conventions.
    public var changeBadge: String {
        if isAdd { return "A" }
        if isDelete { return "D" }
        if isRename { return "R" }
        return "M"
    }

    /// Localized Traditional Chinese change label.
    public var localizedChangeLabel: String {
        if isAdd { return "新增" }
        if isDelete { return "刪除" }
        if isRename { return isEdit ? "改名並修改" : "改名" }
        return "修改"
    }
}
