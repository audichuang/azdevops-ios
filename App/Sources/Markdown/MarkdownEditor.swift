import SwiftUI

/// Plain-text Markdown editor with a formatting bar and a live preview through the same renderer as display.
struct MarkdownEditor: View {
    @Binding var text: String
    var placeholder = "用 Markdown 撰寫…"
    @State private var selection: TextSelection?
    @State private var preview = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("模式", selection: $preview) {
                Text("編輯").tag(false)
                Text("預覽").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 10)

            if preview {
                ScrollView {
                    if text.isEmpty { Text("沒有內容").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                    else { RichTextView(text: text) }
                }
            } else {
                TextEditor(text: $text, selection: $selection)
                    .font(.body.monospaced())
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) }
                    }
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) { formatBar }
                    }
            }
        }
        .onAppear { focused = true }
    }

    private var formatBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                fmt("bold") { wrap("**") }
                fmt("italic") { wrap("_") }
                fmt("strikethrough") { wrap("~~") }
                fmt("chevron.left.forwardslash.chevron.right") { wrap("`") }
                fmt("number") { linePrefix("## ") }
                fmt("list.bullet") { linePrefix("- ") }
                fmt("list.number") { linePrefix("1. ") }
                fmt("checklist") { linePrefix("- [ ] ") }
                fmt("text.quote") { linePrefix("> ") }
                fmt("link") { wrap("[", "](https://)") }
                fmt("curlybraces") { insertBlock("```swift\n\n```") }
                fmt("tablecells") { insertBlock("| 欄位 | 欄位 |\n|---|---|\n| 內容 | 內容 |") }
                fmt("function") { wrap("$") }
            }
        }
    }

    private func fmt(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.accessibilityLabel(symbol)
    }

    private var range: Range<String.Index> {
        if case let .selection(r)? = selection?.indices, r.lowerBound >= text.startIndex, r.upperBound <= text.endIndex { return r }
        return text.endIndex..<text.endIndex
    }

    private func wrap(_ left: String, _ right: String? = nil) {
        let r = range
        let inner = String(text[r])
        let replacement = left + inner + (right ?? left)
        text.replaceSubrange(r, with: replacement)
        let cursor = text.index(r.lowerBound, offsetBy: left.count + inner.count)
        selection = TextSelection(insertionPoint: cursor)
    }

    private func linePrefix(_ prefix: String) {
        let r = range
        let lineStart = text[..<r.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        text.insert(contentsOf: prefix, at: lineStart)
    }

    private func insertBlock(_ block: String) {
        let r = range
        let needsBreak = r.lowerBound > text.startIndex && text[text.index(before: r.lowerBound)] != "\n"
        text.replaceSubrange(r, with: (needsBreak ? "\n\n" : "") + block + "\n")
    }
}

/// Toggles the task checkbox on a 0-based Markdown source line.
func toggleTask(in markdown: String, line: Int, checked: Bool) -> String? {
    var lines = markdown.components(separatedBy: "\n")
    guard lines.indices.contains(line) else { return nil }
    let l = lines[line]
    guard let m = l.firstMatch(of: #/^(\s*(?:[-*+]|\d+[.)])\s+)\[([ xX])\]/#) else { return nil }
    lines[line] = l.replacingCharacters(in: m.range, with: m.1 + (checked ? "[x]" : "[ ]"))
    return lines.joined(separator: "\n")
}
