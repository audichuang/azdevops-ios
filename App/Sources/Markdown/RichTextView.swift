import SwiftUI
import WebKit
import AzDevOpsKit

/// Lightweight native Markdown fallback displayed while WKWebView cold-starts or loads `index.html`,
/// preventing empty/blank comment cards inside lazy containers.
enum RichTextFallback {
    static func attributedString(for markdown: String) -> AttributedString {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AttributedString() }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let parsed = try? AttributedString(markdown: trimmed, options: options) {
            return parsed
        }
        return AttributedString(trimmed)
    }
}

/// Renders Azure DevOps rich text (Markdown or legacy HTML) with the bundled renderer, sized to its content.
struct RichTextView: View {
    enum Format { case markdown, html }
    let text: String
    var format: Format = .markdown
    var compact = false
    var sourceLanguage: String? = nil
    var showsLoading = false
    /// Non-nil makes task-list checkboxes tappable; receives the 0-based source line and the new state.
    var onToggleTask: ((Int, Bool) -> Void)? = nil

    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var height: CGFloat = 0
    @State private var mentions: [String: String] = [:]

    private var showsMarkdownFallback: Bool {
        height == 0
            && !showsLoading
            && sourceLanguage == nil
            && format == .markdown
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if showsMarkdownFallback {
                Text(RichTextFallback.attributedString(for: text))
                    .font(compact ? .subheadline : .body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            RichTextWebView(payload: payload, height: $height, onLink: handle, onToggleTask: onToggleTask, fetch: fetch)
                .frame(maxWidth: .infinity)
                .frame(height: height == 0 ? 24 : height)
                .opacity(showsMarkdownFallback ? 0.01 : 1)
                .allowsHitTesting(!showsMarkdownFallback)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { if showsLoading && height == 0 && !showsMarkdownFallback { ProgressView() } }
        .task(id: text) { if sourceLanguage == nil { mentions = await session.mentionNames(in: [text]) } }
        .accessibilityElement(children: .contain)
    }

    private var payload: RichTextWebView.Payload {
        .init(
            text: text,
            format: format == .html ? "html" : "markdown",
            organization: session.organization ?? "",
            mentions: mentions,
            compact: compact,
            sourceLanguage: sourceLanguage,
            editableTasks: onToggleTask != nil
        )
    }

    private func handle(_ url: URL) {
        if url.scheme == "azdevops" { NotificationCenter.default.post(name: .openAzureLink, object: url); return }
        openURL(url)
    }

    private func fetch(_ url: URL) async throws -> Data {
        guard let client = session.client else { throw APIError.unauthorized }
        if session.isDemo { return DemoImage.png }
        return try await client.authorizedData(url)
    }
}

extension Notification.Name { static let openAzureLink = Notification.Name("openAzureLink") }

/// WKWebView subclass that reports layout width changes so content height is always re-measured
/// accurately when inside lazy stacks, split views, or resizable containers.
final class SizingWebView: WKWebView {
    var onWidthChange: ((CGFloat) -> Void)?
    private var lastReportedWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        if w > 1, abs(w - lastReportedWidth) > 0.5 {
            lastReportedWidth = w
            onWidthChange?(w)
        }
    }
}

struct RichTextWebView: UIViewRepresentable {
    struct Payload: Encodable, Equatable { let text: String; let format: String; let organization: String; let mentions: [String: String]; let compact: Bool; let sourceLanguage: String?; let editableTasks: Bool }
    let payload: Payload
    @Binding var height: CGFloat
    let onLink: (URL) -> Void
    let onToggleTask: ((Int, Bool) -> Void)?
    let fetch: @Sendable (URL) async throws -> Data

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> SizingWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator.images, forURLScheme: "azimg")
        for name in ["height", "link", "task"] { config.userContentController.add(context.coordinator, name: name) }
        config.dataDetectorTypes = []
        let web = SizingWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        web.onWidthChange = { [weak coordinator = context.coordinator, weak web] _ in
            guard let coordinator, let web else { return }
            coordinator.remeasure(in: web)
        }
        #if DEBUG
        web.isInspectable = true
        #endif
        context.coordinator.loadRenderer(in: web)
        return web
    }

    func updateUIView(_ web: SizingWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.render(payload, in: web)
    }

    static func dismantleUIView(_ web: SizingWebView, coordinator: Coordinator) {
        web.onWidthChange = nil
        for name in ["height", "link", "task"] { web.configuration.userContentController.removeScriptMessageHandler(forName: name) }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: RichTextWebView
        let images: AuthImageHandler
        private var loaded = false
        private var rendered: Payload?

        init(_ parent: RichTextWebView) { self.parent = parent; images = AuthImageHandler(fetch: parent.fetch) }

        func loadRenderer(in web: WKWebView) {
            loaded = false
            rendered = nil
            let dir = Bundle.main.url(forResource: "Renderer", withExtension: nil)!
            web.loadFileURL(dir.appending(path: "index.html"), allowingReadAccessTo: dir)
        }

        func render(_ payload: Payload, in web: WKWebView) {
            guard loaded else { return }
            if payload == rendered {
                if parent.height == 0 {
                    remeasure(in: web)
                }
                return
            }
            guard let json = try? JSONEncoder().encode(payload) else { return }
            rendered = payload
            web.evaluateJavaScript("AzRender.render(" + String(decoding: json, as: UTF8.self) + ")")
        }

        func remeasure(in web: WKWebView) {
            guard loaded else { return }
            if rendered == nil {
                render(parent.payload, in: web)
            } else {
                web.evaluateJavaScript("window.AzRender && window.AzRender.measure && window.AzRender.measure()")
            }
        }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            render(parent.payload, in: web)
        }

        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            loadRenderer(in: web)
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url { parent.onLink(url); return .cancel }
            return .allow
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            switch message.name {
            case "height":
                if let h = message.body as? Double, h > 0, abs(CGFloat(h) - parent.height) > 0.5 {
                    parent.height = max(CGFloat(h), 1)
                }
            case "link":
                if let s = message.body as? String, let url = URL(string: s) { parent.onLink(url) }
            case "task":
                if let d = message.body as? [String: Any], let line = d["line"] as? Int, let checked = d["checked"] as? Bool { parent.onToggleTask?(line, checked) }
            default: break
            }
        }
    }
}

/// Loads azimg://host/path as https://host/path with the PAT, so Azure attachments render inline.
final class AuthImageHandler: NSObject, WKURLSchemeHandler {
    let fetch: @Sendable (URL) async throws -> Data
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    init(fetch: @escaping @Sendable (URL) async throws -> Data) { self.fetch = fetch }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let raw = task.request.url?.absoluteString, let url = URL(string: "https://" + raw.dropFirst("azimg://".count)) else {
            task.didFailWithError(URLError(.badURL)); return
        }
        let key = ObjectIdentifier(task)
        let fetch = self.fetch
        tasks[key] = Task { @MainActor in
            defer { self.tasks[key] = nil }
            do {
                let data = try await fetch(url)
                guard !Task.isCancelled else { return }
                task.didReceive(URLResponse(url: task.request.url!, mimeType: nil, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            } catch { if !Task.isCancelled { task.didFailWithError(error) } }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

enum DemoImage {
    /// Generated placeholder for demo mode attachments.
    static var png: Data {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 280))
        return r.pngData { ctx in
            UIColor.systemBlue.withAlphaComponent(0.15).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 280))
            let s = "Architecture diagram (demo attachment)" as NSString
            s.draw(at: CGPoint(x: 40, y: 125), withAttributes: [.font: UIFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: UIColor.systemBlue])
        }
    }
}
