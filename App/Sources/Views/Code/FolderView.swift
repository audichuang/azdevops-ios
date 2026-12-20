import SwiftUI
import AzDevOpsKit

struct FolderView: View {
    let browser: CodeBrowser
    let folder: String
    let wide: Bool
    @Binding var path: [CodeRoute]
    @Environment(Session.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var listing: Loadable<CodeFolder> = .loading
    @State private var pullRequestSource: GitRef?
    @State private var pullRequestOutcome: CreatePullRequestSheet.Outcome?
    @State private var openedCreatePRHook = false

    private struct Location: Hashable {
        let folder: String
        let ref: GitRef?
    }

    var body: some View {
        List {
            Section {
                if let ref = browser.current { picker(ref) }
                HStack {
                    Button("分支", systemImage: "arrow.triangle.branch") { show(.branches) }
                    Spacer()
                    Button("提交紀錄", systemImage: "clock.arrow.circlepath") { show(.commits) }
                        .disabled(browser.current == nil)
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderless)
                .frame(minHeight: 32)
                if let ref = browser.current,
                   !ref.isTag,
                   ref.name != browser.repo.defaultBranch,
                   let ahead = browser.stats[ref.shortName]?.aheadCount,
                   ahead > 0 {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("領先 \(browser.repo.defaultName ?? "預設分支") \(ahead) 個提交")
                                .font(.subheadline.weight(.semibold))
                            Text("可從此分支建立 PR 或草稿")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            pullRequestSource = ref
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.triangle.pull")
                                Text("建立 PR")
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
                if let created = router.lastCreatedPullRequest, created.repository.id == browser.repo.id {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("已建立 PR !\(created.id)")
                                .font(.subheadline.weight(.semibold))
                            Text(created.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("開啟") {
                            router.openPullRequest(created, isRegular: horizontalSizeClass == .regular)
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error = browser.error, !browser.loaded {
                ErrorBanner(error: error) { Task { await browser.reload() } }
            } else if let ref = browser.current {
                Section {
                    switch listing {
                    case .loading: ProgressView().frame(maxWidth: .infinity)
                    case let .failed(error):
                        ErrorBanner(error: error) { Task { await load(ref) } }
                        if folder != "/" {
                            Button("\(folder) 在 \(ref.shortName) 可能不存在，回到上一層", systemImage: "arrow.up.left") { navigate(CodeFolder.parent(of: folder)) }
                        }
                    case let .loaded(directory):
                        ForEach(directory.entries) { entry in
                            Button { open(entry) } label: { row(entry) }.buttonStyle(.plain)
                        }
                    }
                } header: { breadcrumbs }
                if !wide, let item = listing.value?.readme {
                    Section {
                        FileContents(browser: browser, ref: ref, item: item, source: false)
                            .id(item)
                            .listRowInsets(.init(top: 14, leading: 14, bottom: 14, trailing: 14))
                    } header: {
                        Label(item.name, systemImage: "book")
                    }
                }
            } else if browser.loaded {
                ContentUnavailableView("存放庫是空的", systemImage: "tray")
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(browser.repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if wide && folder != "/" {
                ToolbarItem(placement: .topBarLeading) {
                    Button("上一層", systemImage: "chevron.left") { navigate(CodeFolder.parent(of: folder)) }
                }
            }
        }
        .task(id: Location(folder: folder, ref: browser.current)) {
            listing = .loading
            if let ref = browser.current { await load(ref) }
        }
        .refreshable {
            let old = browser.current
            await browser.reload()
            if let ref = browser.current, ref == old { await load(ref) }
        }
        .sheet(item: $pullRequestSource, onDismiss: {
            guard let outcome = pullRequestOutcome else { return }
            pullRequestOutcome = nil
            switch outcome {
            case let .created(pr):
                session.pullRequestsRefreshToken += 1
                router.requestOpenPullRequest(pr, isRegular: horizontalSizeClass == .regular)
            case let .existing(pr):
                router.openPullRequest(pr, isRegular: horizontalSizeClass == .regular)
            }
        }) { branch in
            CreatePullRequestSheet(browser: browser, sourceBranch: branch) { outcome in
                pullRequestOutcome = outcome
            }
        }
        .onChange(of: browser.current, initial: true) { _, ref in
            guard !openedCreatePRHook,
                  ProcessInfo.processInfo.arguments.contains("-openCreatePR"),
                  let ref, !ref.isTag, ref.name != browser.repo.defaultBranch else { return }
            openedCreatePRHook = true
            pullRequestSource = ref
        }
    }

    @ViewBuilder private func picker(_ ref: GitRef) -> some View {
        Menu {
            Section("分支") {
                ForEach(browser.orderedBranches) { item in refButton(item, ref) }
            }
            Section("標籤") {
                if browser.tags.isEmpty { Text("沒有標籤") }
                ForEach(browser.tags) { item in refButton(item, ref) }
            }
        } label: {
            HStack {
                Label(ref.shortName, systemImage: ref.isTag ? "tag" : "arrow.triangle.branch")
                    .font(.headline).lineLimit(2)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold())
            }
            .frame(minHeight: 32).contentShape(.rect)
        }
        .accessibilityLabel("切換分支或標籤，\(ref.shortName)")
    }

    private func refButton(_ item: GitRef, _ selected: GitRef) -> some View {
        Button {
            browser.choose(item, keepingFolder: true)
            path = wide ? [] : CodeFolder.ancestors(of: folder).map(CodeRoute.folder)
        } label: {
            let name = item.shortName + (item.name == browser.repo.defaultBranch ? "（預設）" : "")
            if item == selected { Label(name, systemImage: "checkmark") }
            else { Text(name) }
        }
    }

    private var breadcrumbs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(CodeFolder.ancestors(of: folder), id: \.self) { part in
                        if part != "/" { Image(systemName: "chevron.right").font(.caption2) }
                        let name = part.split(separator: "/").last.map(String.init) ?? "根目錄"
                        Group {
                            if part == folder { Text(name).foregroundStyle(.secondary) }
                            else { Button(name) { navigate(part) } }
                        }.id(part)
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .textCase(nil)
            .onChange(of: folder, initial: true) { _, value in proxy.scrollTo(value, anchor: .trailing) }
        }
    }

    private func row(_ item: GitItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol).frame(width: 22)
                .foregroundStyle(item.isFolder ? Color.accentColor : .secondary)
            Text(item.name).lineLimit(2).truncationMode(.middle)
                .font(.subheadline.weight(item.isFolder ? .semibold : .regular))
            Spacer(minLength: 4)
            if let size = item.size, !wide {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if wide && item == browser.preview && path.isEmpty {
                Image(systemName: "checkmark").foregroundStyle(.tint)
            } else if !wide || item.isFolder {
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 32).contentShape(.rect)
    }

    private func show(_ route: CodeRoute) {
        if wide { path = [route] } else { path.append(route) }
    }

    private func navigate(_ target: String) {
        if wide {
            browser.preview = nil
            browser.folder = target
            path = []
        } else {
            path = CodeFolder.ancestors(of: target).map(CodeRoute.folder)
        }
    }

    private func open(_ item: GitItem) {
        if item.isFolder { navigate(item.path) }
        else if wide { browser.preview = item; path = [] }
        else { show(.file(item)) }
    }

    private func load(_ ref: GitRef) async {
        do {
            let items = try await browser.client.directory(repository: browser.repo.id, path: folder, ref: ref)
            guard !Task.isCancelled, ref == browser.current else { return }
            let directory = CodeFolder(items)
            listing = .loaded(directory)
            if let requested = browser.requestedPath, CodeFolder.parent(of: requested) == folder,
               let target = items.first(where: { $0.path == requested }) {
                browser.requestedPath = nil
                open(target)
            } else if wide {
                browser.preview = items.first { $0.path == browser.preview?.path }
                    ?? directory.readme ?? directory.entries.first { !$0.isFolder }
            }
        } catch {
            if !Task.isCancelled { listing = .failed(error) }
        }
    }
}
