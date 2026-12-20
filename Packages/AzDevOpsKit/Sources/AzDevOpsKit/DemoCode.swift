import Foundation

enum DemoCode {
    private static let readme = """
    # Contoso iOS

    以 **SwiftUI** 打造的行動工作台，支援 iPhone 和 iPad。

    ## 專案結構

    | 目錄 | 用途 |
    | --- | --- |
    | Sources | 應用程式與畫面 |
    | Docs | 開發指南 |

    ## 開始使用

    ```sh
    open Contoso.xcodeproj
    ```
    """
    private static let app = """
    import SwiftUI

    // Long line on purpose: demo checks that code wraps instead of scrolling sideways (`-openRepo contoso-ios`, Sources/App.swift).

    @main
    struct ContosoApp: App {
        var body: some Scene {
            WindowGroup {
                Text("歡迎回來")
            }
        }
    }
    """
    private static let blobs = [
        "guide": "# 開發指南\n\n在模擬器上執行 **Contoso**。",
        "old": app.replacingOccurrences(of: "歡迎回來", with: "Hello"),
        "app": app, "readme": readme,
        "home": "import SwiftUI\n\nstruct Home: View {\n    var body: some View { Text(\"首頁\") }\n}",
    ]
    private static let icon = try? Data(contentsOf: Bundle.module.url(forResource: "CodeIcon", withExtension: "png")!)
    private static let binary = Data([0x43, 0x54, 0x53, 0, 1, 2, 3, 4])
    private static let largeSize = 384_000
    private static let ids = ["91ad301a", "64bd5ec3", "d91a20c7", "f130a681"]
    private static let messages = ["新增首頁畫面", "更新首頁歡迎詞\n\n登入後顯示新的問候語。", "補上開發指南", "建立 SwiftUI 專案"]
    private static let branches = ["main": 1, "feature/home": 0, "release/2.3": 2]

    private static func commit(_ i: Int) -> [String: Any] {
        ["commitId": ids[i], "parents": Array(ids.dropFirst(i + 1).prefix(1)), "comment": messages[i],
         "author": ["name": DemoData.people[i].1, "date": DemoData.date(Double([1, 4, 25, 53][i]))]]
    }

    private static func snapshot(_ i: Int) -> [String: String] {
        var files = ["/README.md": "readme", "/Sources/App.swift": i < 2 ? "app" : "old"]
        if i <= 2 {
            files["/Docs/README.md"] = "guide"
            files["/Docs/AppIcon.png"] = "icon"
            files["/Docs/Examples/index.bin"] = "binary"
            files["/Docs/Examples/trace.log"] = "large"
        }
        if i == 0 { files["/Sources/Home.swift"] = "home" }
        return files
    }

    static func response(_ url: URL, accept: String? = nil) throws -> Data? {
        let path = url.path()
        func query(_ key: String) -> String? {
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == key }?.value
        }
        func head(_ key: String) -> Int {
            let name = query(key) ?? "main"
            return name == "v2.3" ? 2 : branches[name] ?? 1
        }
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        func list(_ rows: [[String: Any]]) throws -> Data { try json(["value": rows]) }

        if path.hasSuffix("/repositories") {
            // Only handle org-wide /<org>/_apis/git/repositories; let project-scoped
            // /<org>/<project>/_apis/git/repositories fall through to DemoData.repositories.
            guard path.split(separator: "/").count == 4 else { return nil }
            return try list([["id": "r1", "name": "contoso-ios", "project": ["id": "p1", "name": "Contoso App"],
                              "webUrl": "https://dev.azure.com/contoso-demo/Contoso%20App/_git/contoso-ios",
                              "defaultBranch": "refs/heads/main", "size": 26420, "lastUpdateTime": DemoData.date(1)]])
        }
        if path.hasSuffix("/refs") {
            if query("filter") == "tags/" { return try list([["name": "refs/tags/v2.3", "objectId": ids[2]]]) }
            return try list(["main", "feature/home", "release/2.3"].map { ["name": "refs/heads/" + $0, "objectId": ids[branches[$0]!]] })
        }
        if path.hasSuffix("/stats/branches") {
            return try list(branches.map { name, i in
                ["name": name, "aheadCount": max(1 - i, 0), "behindCount": max(i - 1, 0), "commit": commit(i)]
            })
        }
        if path.hasSuffix("/items"), let folder = query("scopePath") {
            let i = head("versionDescriptor.version")
            let prefix = folder == "/" ? "/" : folder + "/"
            var rows = [["path": folder, "gitObjectType": "tree", "objectId": String(i)]]
            var seen = Set<String>()
            for (path, blob) in snapshot(i) where path.hasPrefix(prefix) {
                let child = prefix + path.dropFirst(prefix.count).prefix { $0 != "/" }
                if seen.insert(child).inserted {
                    rows.append(["path": child, "gitObjectType": child == path ? "blob" : "tree", "objectId": child == path ? blob : String(i)])
                }
            }
            return try list(rows)
        }
        if path.contains("/trees/") {
            var entries: [[String: Any]] = blobs.map { ["objectId": $0.key, "size": $0.value.utf8.count] }
            entries.append(["objectId": "icon", "size": icon?.count ?? 0])
            entries.append(["objectId": "binary", "size": binary.count])
            entries.append(["objectId": "large", "size": largeSize])
            return try json(["treeEntries": entries])
        }
        if path.contains("/blobs/") {
            let id = url.lastPathComponent
            let raw: Data? = switch id {
            case "icon": icon
            case "binary": binary
            case "large": Data(repeating: 65, count: largeSize)
            default: blobs[id].map { Data($0.utf8) }
            }
            if accept?.contains("application/json") == true, let raw {
                return try json(["objectId": id, "size": raw.count])
            }
            return raw
        }
        if path.hasSuffix("/diffs/commits") {
            let base = head("baseVersion")
            let target = head("targetVersion")
            let ahead = max(base - target, 0)
            let behind = max(target - base, 0)
            let old = snapshot(base)
            let new = snapshot(target)
            var changes: [[String: Any]] = []
            if ahead > 0 {
                for (filePath, blob) in new where old[filePath] != blob {
                    changes.append(["changeType": old[filePath] == nil ? "add" : "edit",
                                    "item": ["path": filePath, "objectId": blob, "originalObjectId": old[filePath] ?? ""]])
                }
                for (filePath, oldBlob) in old where new[filePath] == nil {
                    changes.append(["changeType": "delete",
                                    "item": ["path": filePath, "objectId": "", "originalObjectId": oldBlob]])
                }
            }
            return try json(["allChangesIncluded": true, "aheadCount": ahead, "behindCount": behind, "changes": changes])
        }
        if path.hasSuffix("/commits") {
            if query("searchCriteria.compareVersion.version") != nil {
                let base = head("searchCriteria.itemVersion.version")
                let compare = head("searchCriteria.compareVersion.version")
                let rows = compare < base ? Array(compare..<base).prefix(Int(query("$top") ?? "") ?? 50).map(commit) : []
                return try list(rows)
            }
            let start = head("searchCriteria.itemVersion.version") + (Int(query("$skip") ?? "") ?? 0)
            return try list(ids.indices.dropFirst(start).prefix(Int(query("$top") ?? "") ?? 30).map(commit))
        }
        if path.contains("/commits/"), let i = ids.firstIndex(where: { path.contains($0) }) {
            if path.hasSuffix("/changes") {
                let old = i == ids.count - 1 ? [:] : snapshot(i + 1)
                let changes: [[String: Any]] = snapshot(i).compactMap { path, blob in
                    guard old[path] != blob else { return nil }
                    return ["changeType": old[path] == nil ? "add" : "edit",
                            "item": ["path": path, "objectId": blob, "originalObjectId": old[path] ?? ""]]
                }
                return try json(["changes": changes])
            }
            return try json(commit(i))
        }
        return nil
    }
}
