import SwiftUI
import AzDevOpsKit

extension GitItem {
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    var markdown: Bool { ["md", "markdown", "mdown"].contains(fileExtension) || name.lowercased() == "readme" }
    var symbol: String {
        if isFolder { return "folder.fill" }
        if markdown { return "doc.richtext" }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff"].contains(fileExtension) { return "photo" }
        return fileExtension == "swift" ? "swift" : "doc.text"
    }
    var language: String {
        switch fileExtension {
        case "h", "m", "mm": "objectivec"
        case "sh", "zsh": "bash"
        case "plist", "svg", "html": "xml"
        case "js", "jsx", "mjs": "javascript"
        case "ts", "tsx": "typescript"
        case "yml": "yaml"
        case "py": "python"
        case "kt": "kotlin"
        case "cs": "csharp"
        case "md", "mdown": "markdown"
        case "": name.lowercased() == "makefile" ? "makefile" : "plaintext"
        default: fileExtension
        }
    }
}

enum CodeFile {
    case text(String), image(UIImage), unavailable(Int64)
    static let limit: Int64 = 300_000

    static func decode(_ bytes: Data) -> Self {
        guard bytes.count <= limit else { return .unavailable(Int64(bytes.count)) }
        if let image = UIImage(data: bytes) { return .image(image) }
        guard let text = plainText(bytes) else { return .unavailable(Int64(bytes.count)) }
        return .text(text)
    }

    static func plainText(_ bytes: Data) -> String? {
        guard bytes.count <= limit, !bytes.contains(0) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}

struct CodeFileView: View {
    let browser: CodeBrowser
    let ref: GitRef
    let item: GitItem
    @State private var source = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if item.markdown {
                    Picker("檢視方式", selection: $source) {
                        Text("預覽").tag(false)
                        Text("原始碼").tag(true)
                    }.pickerStyle(.segmented)
                }
                FileContents(browser: browser, ref: ref, item: item, source: source)
            }
            .padding()
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: browser.repo.link(path: item.path, ref: ref))
            }
        }
    }
}

struct FileContents: View {
    let browser: CodeBrowser
    let ref: GitRef
    let item: GitItem
    let source: Bool
    @State private var state: Loadable<CodeFile> = .loading

    var body: some View {
        Group {
            switch state {
            case .loading: ProgressView()
            case let .failed(error): ErrorBanner(error: error) { Task { await load() } }
            case let .loaded(file):
                switch file {
                case let .text(text):
                    if text.isEmpty { ContentUnavailableView("空白檔案", systemImage: "doc") }
                    else { RichTextView(text: text, sourceLanguage: item.markdown && !source ? nil : item.language, showsLoading: true) }
                case let .image(image):
                    Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(item.name)
                case let .unavailable(size):
                    ContentUnavailableView {
                        Label(size > CodeFile.limit ? "檔案超過 300 KB" : "無法預覽二進位檔", systemImage: "doc")
                    } description: {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    } actions: {
                        Link("在瀏覽器開啟", destination: browser.repo.link(path: item.path, ref: ref))
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: item) { await load() }
    }

    private func load() async {
        if let size = item.size, size > CodeFile.limit {
            state = .loaded(.unavailable(size))
            return
        }
        do {
            let data = try await browser.client.blob(repository: browser.repo.id, objectId: item.objectId)
            guard !Task.isCancelled else { return }
            state = .loaded(CodeFile.decode(data))
        } catch {
            if !Task.isCancelled { state = .failed(error) }
        }
    }
}
