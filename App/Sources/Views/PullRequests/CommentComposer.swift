import SwiftUI
import AzDevOpsKit

struct CommentComposer: View {
    let target: CommentTarget
    let pr: PullRequest
    let onDone: () async -> Void
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if case let .fileLine(path, line, rightSide, lineText) = target {
                    lineContextPreview(path: path, line: line, rightSide: rightSide, lineText: lineText)
                }
                MarkdownEditor(text: $text)
            }
            .padding()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("送出") { Task { await submit() } }
                        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("送出失敗", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") {} } message: { Text(error ?? "") }
        }
        .onAppear { if case let .edit(_, _, existing) = target { text = existing } }
        .interactiveDismissDisabled(!text.isEmpty)
    }

    private func lineContextPreview(path: String, line: Int, rightSide: Bool, lineText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Pill(
                    text: rightSide ? "新版" : "舊版",
                    systemImage: rightSide ? "plus.circle" : "minus.circle",
                    tone: rightSide ? .success : .danger
                )
                Text(path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("第 \(line) 行")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            let displayCode = lineText.isEmpty ? "（空白行）" : lineText
            Text(displayCode)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(lineText.isEmpty ? .secondary : .primary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    (rightSide ? Theme.diffAddBG : Theme.diffDelBG).opacity(0.85),
                    in: .rect(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder((rightSide ? Theme.voteApproved : Theme.voteRejected).opacity(0.25), lineWidth: 1)
                )
        }
        .padding(10)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    private var title: String {
        switch target {
        case .newThread: "新增留言"
        case .reply: "回覆"
        case .edit: "編輯留言"
        case let .fileLine(path, line, rightSide, _):
            "\(path.split(separator: "/").last ?? "") \(rightSide ? "新版" : "舊版")第 \(line) 行"
        }
    }

    private func submit() async {
        guard let client = session.client else { return }
        if session.isDemo { error = "示範資料不會送出變更。"; return }
        busy = true
        defer { busy = false }
        do {
            switch target {
            case .newThread: try await client.createThread(pr, markdown: text)
            case let .reply(thread, parent): try await client.reply(pr, thread: thread, parent: parent, markdown: text)
            case let .edit(thread, comment, _): try await client.editComment(pr, thread: thread, comment: comment, markdown: text)
            case let .fileLine(path, line, right, _):
                let pos = FilePosition(line: line, offset: 1)
                let end = FilePosition(line: line, offset: 2)
                let ctx = right ? ThreadContext(filePath: path, rightFileStart: pos, rightFileEnd: end, leftFileStart: nil, leftFileEnd: nil)
                                : ThreadContext(filePath: path, rightFileStart: nil, rightFileEnd: nil, leftFileStart: pos, leftFileEnd: end)
                try await client.createThread(pr, markdown: text, context: ctx)
            }
            await onDone()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
