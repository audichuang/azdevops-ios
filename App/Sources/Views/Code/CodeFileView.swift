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
    static let limit: Int64 = TextFileCheck.maxByteSize

    static func decode(_ bytes: Data) -> Self {
        guard Int64(bytes.count) <= limit else { return .unavailable(Int64(bytes.count)) }
        if let image = UIImage(data: bytes) { return .image(image) }
        guard let text = plainText(bytes) else { return .unavailable(Int64(bytes.count)) }
        return .text(text)
    }

    static func plainText(_ bytes: Data) -> String? {
        TextFileCheck.plainText(bytes)
    }
}

struct CodeFileView: View {
    enum BranchSwitchResult: Equatable {
        case found(GitItem)
        case missing
        case failed(String)
        case cancelled
    }

    let browser: CodeBrowser
    let ref: GitRef
    let item: GitItem
    @State private var source = false
    /// The same relative path on another branch (nil until the user switches).
    @State private var switched: GitItem?
    @State private var missingOn: GitRef?
    @State private var switchError: String?
    @Environment(\.dismiss) private var dismiss

    private var shownRef: GitRef { browser.current ?? ref }
    private var shownItem: GitItem { switched ?? item }

    static func resolveBranchSwitch(
        client: AzureClient,
        repository: String,
        itemPath: String,
        target: GitRef
    ) async -> BranchSwitchResult {
        let parent = CodeFolder.parent(of: itemPath)
        do {
            let items = try await client.directory(repository: repository, path: parent, ref: target)
            if let found = items.first(where: { $0.path == itemPath && !$0.isFolder }) {
                return .found(found)
            } else {
                return .missing
            }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return .cancelled
            }
            return .failed(error.localizedDescription)
        }
    }

    private func switchBranch(_ target: GitRef) async {
        switchError = nil
        switch await Self.resolveBranchSwitch(
            client: browser.client,
            repository: browser.repo.id,
            itemPath: item.path,
            target: target
        ) {
        case let .found(found):
            switched = found
            browser.choose(target, keepingFolder: true)
        case .missing:
            missingOn = target
        case let .failed(message):
            switchError = message
        case .cancelled:
            break
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if item.markdown {
                    Picker("檢視方式", selection: $source) {
                        Text("預覽").tag(false)
                        Text("原始碼").tag(true)
                    }.pickerStyle(.segmented)
                }
                FileContents(browser: browser, ref: shownRef, item: shownItem, source: source)
            }
            .padding()
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("分支") { ForEach(browser.orderedBranches) { target in branchButton(target) } }
                    if !browser.tags.isEmpty { Section("標籤") { ForEach(browser.tags) { target in branchButton(target) } } }
                } label: { Label(shownRef.shortName, systemImage: shownRef.isTag ? "tag" : "arrow.triangle.branch") }
                    .accessibilityLabel("切換分支或標籤，\(shownRef.shortName)")
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: browser.repo.link(path: shownItem.path, ref: shownRef))
            }
        }
        .alert("這個檔案在 \(missingOn?.shortName ?? "") 不存在", isPresented: .init(get: { missingOn != nil }, set: { if !$0 { missingOn = nil } })) {
            Button("前往上層資料夾") { if let target = missingOn { browser.choose(target, keepingFolder: true) }; dismiss() }
            Button("留在這個分支", role: .cancel) {}
        } message: { Text(item.path) }
        .alert("無法切換分支", isPresented: .init(get: { switchError != nil }, set: { if !$0 { switchError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(switchError ?? "") }
    }
}

extension CodeFileView {
    @ViewBuilder fileprivate func branchButton(_ target: GitRef) -> some View {
        Button { Task { await switchBranch(target) } } label: {
            if target == shownRef { Label(target.shortName, systemImage: "checkmark") } else { Text(target.shortName) }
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
