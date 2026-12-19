import Foundation

public struct DiffLine: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case context, added, removed, gap }
    public let id: Int
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String

    public init(id: Int, kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
        self.id = id; self.kind = kind; self.oldNumber = oldNumber; self.newNumber = newNumber; self.text = text
    }
}

private func splitDiffLines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
    let body = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
    return body.components(separatedBy: "\n")
}

/// Line diff on device (the web UI's diff provider is an internal endpoint). Unchanged runs collapse to gaps.
public func computeDiff(old: String, new: String, context: Int = 3) -> [DiffLine] {
    let a = splitDiffLines(old)
    let b = splitDiffLines(new)
    let diff = b.difference(from: a)
    var removed = Set<Int>(), inserted = Set<Int>()
    for c in diff {
        switch c { case let .remove(o, _, _): removed.insert(o); case let .insert(o, _, _): inserted.insert(o) }
    }
    var full: [DiffLine] = []
    var i = 0, j = 0, id = 0
    while i < a.count || j < b.count {
        if i < a.count, removed.contains(i) { full.append(.init(id: id, kind: .removed, oldNumber: i + 1, newNumber: nil, text: a[i])); i += 1 }
        else if j < b.count, inserted.contains(j) { full.append(.init(id: id, kind: .added, oldNumber: nil, newNumber: j + 1, text: b[j])); j += 1 }
        else if i < a.count, j < b.count { full.append(.init(id: id, kind: .context, oldNumber: i + 1, newNumber: j + 1, text: b[j])); i += 1; j += 1 }
        else { break }
        id += 1
    }
    let changed = full.indices.filter { full[$0].kind != .context }
    guard !changed.isEmpty else { return [] }
    var keep = Set<Int>()
    for c in changed { for k in max(0, c - context)...min(full.count - 1, c + context) { keep.insert(k) } }
    var out: [DiffLine] = []
    var last = -1
    for k in full.indices where keep.contains(k) {
        if k > last + 1 { out.append(.init(id: -k, kind: .gap, oldNumber: nil, newNumber: nil, text: "⋯ \(k - last - 1) 行未變更")) }
        out.append(full[k]); last = k
    }
    if last < full.count - 1 { out.append(.init(id: -full.count - 1, kind: .gap, oldNumber: nil, newNumber: nil, text: "⋯ \(full.count - 1 - last) 行未變更")) }
    return out
}
