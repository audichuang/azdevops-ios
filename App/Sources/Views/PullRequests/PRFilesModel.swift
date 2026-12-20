import Foundation
import AzDevOpsKit

/// Launch arguments controlling PR navigation and screenshot hooks.
struct PRLaunchConfig: Equatable, Sendable {
    enum PRTab: String, Equatable, Sendable {
        case overview, files, commits
    }

    let openPRId: Int?
    let prTab: PRTab?
    let openFile: String?
    let diffMode: DiffDisplayMode?
    let fullScreen: Bool

    static var current: PRLaunchConfig {
        PRLaunchConfig(arguments: ProcessInfo.processInfo.arguments)
    }

    init(arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        self.openPRId = value(after: "-openPR").flatMap(Int.init)
        self.prTab = value(after: "-prTab").flatMap { PRTab(rawValue: $0.lowercased()) }
        self.openFile = value(after: "-openFile")
        self.diffMode = value(after: "-diffMode").flatMap(DiffDisplayMode.init(launchArgument:))
        self.fullScreen = arguments.contains("-fullscreen")
    }
}

/// Represents a comparison between a base iteration (0 = merge base) and a target iteration.
struct IterationComparison: Hashable, Identifiable, Sendable {
    let targetIterationId: Int
    let baseIterationId: Int

    var id: String { "\(baseIterationId)->\(targetIterationId)" }
    var isAllChanges: Bool { baseIterationId == 0 }

    func label(latestId: Int) -> String {
        if baseIterationId == 0 && targetIterationId == latestId {
            return "全部變更（更新 \(targetIterationId)）"
        } else if baseIterationId == 0 {
            return "更新 \(targetIterationId)（相對於目標分支）"
        } else {
            return "更新 \(baseIterationId) → \(targetIterationId)"
        }
    }

    func shortLabel(latestId: Int) -> String {
        if baseIterationId == 0 && targetIterationId == latestId {
            return "全部變更"
        } else if baseIterationId == 0 {
            return "更新 \(targetIterationId)"
        } else {
            return "更新 \(baseIterationId) → \(targetIterationId)"
        }
    }

    static func defaultComparison(for iterations: [Iteration]) -> IterationComparison? {
        guard let latest = iterations.max(by: { $0.id < $1.id }) else { return nil }
        return IterationComparison(targetIterationId: latest.id, baseIterationId: 0)
    }

    static func options(for iterations: [Iteration]) -> [IterationComparison] {
        let sorted = iterations.sorted { $0.id < $1.id }
        guard let latest = sorted.last else { return [] }
        var out: [IterationComparison] = [IterationComparison(targetIterationId: latest.id, baseIterationId: 0)]
        guard sorted.count >= 2 else { return out }

        var seen = Set(out)
        // Compare latest against each earlier iteration (newest first)
        for older in sorted.dropLast().reversed() {
            let item = IterationComparison(targetIterationId: latest.id, baseIterationId: older.id)
            if seen.insert(item).inserted { out.append(item) }
        }
        // Individual iteration deltas (newest first)
        for idx in sorted.indices.reversed() {
            let target = sorted[idx].id
            let base = idx > 0 ? sorted[idx - 1].id : 0
            let item = IterationComparison(targetIterationId: target, baseIterationId: base)
            if seen.insert(item).inserted { out.append(item) }
        }
        return out
    }

    func commitPair(in iterations: [Iteration]) -> (oldCommit: String?, newCommit: String?) {
        let target = iterations.first { $0.id == targetIterationId }
        let newCommit = target?.sourceRefCommit?.commitId
        let oldCommit: String?
        if baseIterationId == 0 {
            oldCommit = target?.commonRefCommit?.commitId
                ?? iterations.min(by: { $0.id < $1.id })?.commonRefCommit?.commitId
        } else {
            oldCommit = iterations.first { $0.id == baseIterationId }?.sourceRefCommit?.commitId
        }
        return (oldCommit, newCommit)
    }
}

/// Tree node representing either a compacted folder or a changed file.
enum PRFileTreeNode: Identifiable, Hashable, Sendable {
    case folder(id: String, name: String, children: [PRFileTreeNode])
    case file(ChangeEntry)

    var id: String {
        switch self {
        case let .folder(id, _, _): return "dir:\(id)"
        case let .file(change): return "file:\(change.displayPath)"
        }
    }

    var allFilePaths: [String] {
        switch self {
        case let .file(change): return [change.displayPath]
        case let .folder(_, _, children): return children.flatMap(\.allFilePaths)
        }
    }
}

/// Flattened visible row for rendering the collapsible file tree with indentation.
enum PRFileTreeRow: Identifiable, Hashable, Sendable {
    case folder(id: String, name: String, depth: Int, fileCount: Int, viewedCount: Int, isCollapsed: Bool)
    case file(change: ChangeEntry, depth: Int)

    var id: String {
        switch self {
        case let .folder(id, _, _, _, _, _): return "dir:\(id)"
        case let .file(change, _): return "file:\(change.displayPath)"
        }
    }
}

/// Builds a compacted, deterministically sorted file tree from PR `ChangeEntry` values.
enum PRFileTreeBuilder {
    private final class MutableFolder {
        let segment: String
        var folders: [String: MutableFolder] = [:]
        var files: [ChangeEntry] = []
        init(segment: String) { self.segment = segment }
    }

    static func build(from changes: [ChangeEntry]) -> [PRFileTreeNode] {
        let files = changes.filter { !$0.isFolderEntry }
        let root = MutableFolder(segment: "")

        for change in files {
            let parts = change.displayPath.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var cursor = root
            for dir in parts.dropLast() {
                if let existing = cursor.folders[dir] {
                    cursor = existing
                } else {
                    let next = MutableFolder(segment: dir)
                    cursor.folders[dir] = next
                    cursor = next
                }
            }
            cursor.files.append(change)
        }

        return convertChildren(of: root, prefixPath: "")
    }

    private static func convertChildren(of folder: MutableFolder, prefixPath: String) -> [PRFileTreeNode] {
        let sortedFolders = folder.folders.values.sorted {
            $0.segment.localizedStandardCompare($1.segment) == .orderedAscending
        }
        let sortedFiles = folder.files.sorted {
            $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
        }

        var nodes: [PRFileTreeNode] = []
        for sub in sortedFolders {
            nodes.append(compactFolder(sub, prefixPath: prefixPath))
        }
        for file in sortedFiles {
            nodes.append(.file(file))
        }
        return nodes
    }

    /// Compacts chains of single-child folders (e.g. `Sources` -> `Auth` becomes `Sources/Auth`).
    private static func compactFolder(_ folder: MutableFolder, prefixPath: String) -> PRFileTreeNode {
        var current = folder
        var nameParts = [folder.segment]
        var pathParts = prefixPath.isEmpty ? [folder.segment] : [prefixPath, folder.segment]

        while current.files.isEmpty && current.folders.count == 1, let onlyChild = current.folders.values.first {
            current = onlyChild
            nameParts.append(onlyChild.segment)
            pathParts.append(onlyChild.segment)
        }

        let fullId = "/" + pathParts.joined(separator: "/")
        let displayName = nameParts.joined(separator: "/")
        let children = convertChildren(of: current, prefixPath: pathParts.joined(separator: "/"))
        return .folder(id: fullId, name: displayName, children: children)
    }

    /// Flattens tree nodes into the exact visual DFS file order used for Previous/Next navigation.
    static func flattenFiles(from nodes: [PRFileTreeNode]) -> [ChangeEntry] {
        var out: [ChangeEntry] = []
        for node in nodes {
            switch node {
            case let .file(change):
                out.append(change)
            case let .folder(_, _, children):
                out += flattenFiles(from: children)
            }
        }
        return out
    }

    /// Produces the visible flat rows respecting collapsed folder IDs.
    static func visibleRows(
        from nodes: [PRFileTreeNode],
        collapsedFolders: Set<String>,
        viewedPaths: Set<String> = []
    ) -> [PRFileTreeRow] {
        var rows: [PRFileTreeRow] = []
        func walk(_ list: [PRFileTreeNode], depth: Int) {
            for node in list {
                switch node {
                case let .folder(id, name, children):
                    let paths = node.allFilePaths
                    let viewedCount = paths.filter { viewedPaths.contains($0) }.count
                    let collapsed = collapsedFolders.contains(id)
                    rows.append(.folder(
                        id: id,
                        name: name,
                        depth: depth,
                        fileCount: paths.count,
                        viewedCount: viewedCount,
                        isCollapsed: collapsed
                    ))
                    if !collapsed {
                        walk(children, depth: depth + 1)
                    }
                case let .file(change):
                    rows.append(.file(change: change, depth: depth))
                }
            }
        }
        walk(nodes, depth: 0)
        return rows
    }
}

/// Persists locally viewed file checkboxes per organization, repository, PR, and iteration.
struct ViewedFilesStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func storageKey(org: String, repoId: String, prId: Int, iterationId: Int) -> String {
        "prfiles.viewed.\(org).\(repoId).\(prId).iter\(iterationId)"
    }

    func viewedPaths(org: String, repoId: String, prId: Int, iterationId: Int) -> Set<String> {
        let key = storageKey(org: org, repoId: repoId, prId: prId, iterationId: iterationId)
        return Set(defaults.stringArray(forKey: key) ?? [])
    }

    @discardableResult
    func setViewed(
        _ viewed: Bool,
        path: String,
        org: String,
        repoId: String,
        prId: Int,
        iterationId: Int
    ) -> Set<String> {
        var current = viewedPaths(org: org, repoId: repoId, prId: prId, iterationId: iterationId)
        if viewed { current.insert(path) } else { current.remove(path) }
        let key = storageKey(org: org, repoId: repoId, prId: prId, iterationId: iterationId)
        defaults.set(Array(current).sorted(), forKey: key)
        return current
    }

    @discardableResult
    func toggleViewed(
        path: String,
        org: String,
        repoId: String,
        prId: Int,
        iterationId: Int
    ) -> Set<String> {
        let current = viewedPaths(org: org, repoId: repoId, prId: prId, iterationId: iterationId)
        return setViewed(!current.contains(path), path: path, org: org, repoId: repoId, prId: prId, iterationId: iterationId)
    }
}

/// Pure navigation helper for stepping Previous/Next across ordered PR files and matching launch paths.
struct PRFileNavigator: Sendable {
    let orderedFiles: [ChangeEntry]
    let selectedPath: String?

    var selectedIndex: Int? {
        guard let selectedPath else { return nil }
        return orderedFiles.firstIndex { $0.displayPath == selectedPath }
    }

    var selectedChange: ChangeEntry? {
        selectedIndex.map { orderedFiles[$0] }
    }

    var canGoPrevious: Bool {
        guard let i = selectedIndex else { return false }
        return i > 0
    }

    var canGoNext: Bool {
        guard let i = selectedIndex else { return !orderedFiles.isEmpty }
        return i + 1 < orderedFiles.count
    }

    var previousPath: String? {
        guard let i = selectedIndex, i > 0 else { return nil }
        return orderedFiles[i - 1].displayPath
    }

    var nextPath: String? {
        if let i = selectedIndex {
            guard i + 1 < orderedFiles.count else { return nil }
            return orderedFiles[i + 1].displayPath
        }
        return orderedFiles.first?.displayPath
    }

    var positionLabel: String? {
        guard let i = selectedIndex, !orderedFiles.isEmpty else { return nil }
        return "\(i + 1)/\(orderedFiles.count)"
    }

    var positionAccessibilityLabel: String? {
        guard let i = selectedIndex, !orderedFiles.isEmpty else { return nil }
        return "第 \(i + 1) 個，共 \(orderedFiles.count) 個"
    }

    /// Resolves a launch-arg `-openFile` path against the ordered PR files.
    static func matchPath(_ requested: String, in files: [ChangeEntry]) -> String? {
        let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        if let exact = files.first(where: { $0.displayPath == normalized || $0.displayPath == trimmed }) {
            return exact.displayPath
        }
        if let caseInsensitive = files.first(where: { $0.displayPath.caseInsensitiveCompare(normalized) == .orderedSame }) {
            return caseInsensitive.displayPath
        }
        if let suffix = files.first(where: { $0.displayPath.lowercased().hasSuffix(trimmed.lowercased()) }) {
            return suffix.displayPath
        }
        return nil
    }
}
