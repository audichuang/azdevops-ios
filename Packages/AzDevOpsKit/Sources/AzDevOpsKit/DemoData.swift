import Foundation

enum DemoData {
    static let me = "1a2b3c4d-0000-4000-8000-000000000001"
    static let people: [(String, String)] = [
        (me, "Mei Lin"), ("1a2b3c4d-0000-4000-8000-000000000002", "Ken Watanabe"),
        ("1a2b3c4d-0000-4000-8000-000000000003", "Ana Souza"), ("1a2b3c4d-0000-4000-8000-000000000004", "Omar Haddad"),
    ]
    static func person(_ i: Int) -> [String: Any] { ["id": people[i].0, "displayName": people[i].1, "uniqueName": people[i].1.lowercased().replacingOccurrences(of: " ", with: ".") + "@contoso.com"] }

    static let markdownSample = "# Release checklist for v2.4\n\n[[_TOC_]]\n\n## Summary\nThis card covers the **login revamp** with _new_ token storage, ~~old cookies~~ removed and ==highlights==. See #1402 and !87, ping @<1a2b3c4d-0000-4000-8000-000000000001>.\n\nLine one with two trailing spaces  \nline two of the same paragraph.\n\n> Product note: keep the old flow behind a flag.\n>> Nested reply from QA.\n\n---\n\n### Tasks\n- [x] Move PAT into Keychain\n- [ ] Add biometric unlock\n  - [ ] Face ID prompt copy\n  - [x] Fallback to passcode\n1. [ ] Numbered task item\n\n### Table\n| Area | Owner | Status |\n|:-----|:-----:|-------:|\n| iOS | Mei | :white_check_mark: done |\n| Android | Ken | in progress |\n| API \\| gateway | Ana | blocked |\n\n### Code\n```swift\nstruct Token: Sendable {\n    let value: String // stored in Keychain\n}\n```\n\nInline `let x = 42` and a JSON block:\n\n```json\n{ \"feature\": \"login\", \"enabled\": true }\n```\n\n```suggestion\nlet timeout: Duration = .seconds(30)\n```\n\n### Math\nInline $E = mc^2$ and block:\n\n$$\n\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}\n$$\n\n### Diagram\n::: mermaid\ngraph TD\n  A[Open app] --> B{Token?}\n  B -->|yes| C[Home]\n  B -->|no| D[Login]\n:::\n\n### More\n<details>\n<summary>Logs from the failed run</summary>\n\nRetry happened **3 times** before giving up.\n\n</details>\n\nSuper^script^ and sub~script~, H~2~O. Emoji :rocket: :tada: :+1:\n\n![Architecture](https://dev.azure.com/contoso-demo/_apis/wit/attachments/abc?fileName=arch.png =320x)\n\nAutolink: https://learn.microsoft.com/azure/devops and [docs](https://learn.microsoft.com).\n\n<u>Underlined</u>, <mark>marked</mark>, <font color=\"red\">red text</font>, <sub>small</sub>.\n\n\\*not italic\\* and \\# not a heading.\n"

    nonisolated(unsafe) static let profile: [String: Any] = ["id": me, "displayName": "Mei Lin", "publicAlias": me, "emailAddress": "mei.lin@contoso.com"]
    nonisolated(unsafe) static let projects: [[String: Any]] = [
        ["id": "p1", "name": "Contoso App", "description": "iOS and Android clients", "defaultTeam": ["id": "t1", "name": "Mobile Team"]],
        ["id": "p2", "name": "Platform", "description": "Shared services"],
    ]

    static func date(_ hoursAgo: Double) -> String { Date().addingTimeInterval(-hoursAgo * 3600).ISO8601Format() }

    nonisolated(unsafe) static let pullRequests: [[String: Any]] = {
        let titles = ["Move PAT storage into the Keychain", "Board: drag cards between columns on iPad", "Fix WIQL escaping for iteration paths with quotes",
                      "Render Markdown tables and task lists in comments", "Bump networking timeout to 30 seconds", "Draft: experimental Liquid Glass toolbar"]
        return titles.enumerated().map { i, title in
            var votes = [10, 0, -5, 5]
            if i % 3 == 1 { votes = [0, 0, 0, 0] }
            if i == 2 { votes = [-10, 10, 0, 0] }
            return [
                "pullRequestId": 87 - i, "codeReviewId": 87 - i, "status": i == 4 ? "completed" : "active",
                "createdBy": person((i + 1) % 4), "creationDate": date(Double(i * 7 + 2)),
                "title": title, "description": i == 0 ? markdownSample : "Small change. Closes #\(1400 + i).",
                "sourceRefName": "refs/heads/feature/" + ["keychain", "board-dnd", "wiql", "markdown", "timeout", "glass"][i],
                "targetRefName": "refs/heads/main", "mergeStatus": i == 2 ? "conflicts" : "succeeded", "isDraft": i == 5,
                "reviewers": (0..<3).map { r in person(r).merging(["vote": votes[r], "isRequired": r == 0]) { $1 } },
                "labels": i == 0 ? [["id": "l1", "name": "security", "active": true], ["id": "l2", "name": "ios", "active": true]] : [],
                "repository": ["id": "r1", "name": i % 2 == 0 ? "contoso-ios" : "contoso-api", "project": ["id": "p1", "name": "Contoso App"]],
                "lastMergeSourceCommit": ["commitId": "a1b2c3d4e5f6"],
            ] as [String: Any]
        }
    }()

    nonisolated(unsafe) static let policies: [[String: Any]] = [
        ["evaluationId": "e1", "status": "approved", "configuration": ["isEnabled": true, "isBlocking": true, "type": ["id": "x1", "displayName": "Minimum number of reviewers"], "settings": ["minimumApproverCount": 2]]],
        ["evaluationId": "e2", "status": "running", "configuration": ["isEnabled": true, "isBlocking": true, "type": ["id": "x2", "displayName": "Build"], "settings": ["displayName": "iOS CI"]]],
        ["evaluationId": "e3", "status": "rejected", "configuration": ["isEnabled": true, "isBlocking": false, "type": ["id": "x3", "displayName": "Comment requirements"]]],
        ["evaluationId": "e4", "status": "approved", "configuration": ["isEnabled": true, "isBlocking": true, "type": ["id": PolicyEvaluation.mergeStrategyTypeId, "displayName": "Require a merge strategy"], "settings": ["allowSquash": true, "allowNoFastForward": true]]],
    ]

    nonisolated(unsafe) static let iterations: [[String: Any]] = [
        ["id": 1, "description": "Initial", "author": person(1), "createdDate": date(30), "sourceRefCommit": ["commitId": "c1"], "commonRefCommit": ["commitId": "base0"],
         "commits": [["commitId": "c1aa11", "comment": "Store PAT in Keychain", "author": ["name": "Ken Watanabe", "date": date(30)]]]],
        ["id": 2, "description": "Address review", "author": person(1), "createdDate": date(5), "sourceRefCommit": ["commitId": "c2"], "commonRefCommit": ["commitId": "base0"],
         "commits": [["commitId": "c2bb22", "comment": "Use kSecAttrAccessibleAfterFirstUnlock", "author": ["name": "Ken Watanabe", "date": date(5)]]]],
    ]

    nonisolated(unsafe) static let changes: [[String: Any]] = [
        ["changeTrackingId": 1, "changeType": "edit", "item": ["path": "/Sources/Auth/TokenStore.swift", "objectId": "o1", "originalObjectId": "o0"]],
        ["changeTrackingId": 2, "changeType": "add", "item": ["path": "/Sources/Auth/Keychain.swift", "objectId": "o2"]],
        ["changeTrackingId": 3, "changeType": "delete", "item": ["path": "/Sources/Auth/CookieStore.swift", "originalObjectId": "o3"]],
        ["changeTrackingId": 4, "changeType": "edit, rename", "item": ["path": "/Docs/auth.md", "objectId": "o4"], "originalPath": "/Docs/login.md"],
    ]

    nonisolated(unsafe) static let changesIter2Only: [[String: Any]] = [
        ["changeTrackingId": 1, "changeType": "edit", "item": ["path": "/Sources/Auth/TokenStore.swift", "objectId": "o1b", "originalObjectId": "o1a"]],
        ["changeTrackingId": 4, "changeType": "edit", "item": ["path": "/Docs/auth.md", "objectId": "o4b", "originalObjectId": "o4a"]],
    ]

    private static func tokenStoreFile(version: String) -> String {
        var lines: [String] = [
            "import Foundation",
            "",
            "struct TokenStore {",
        ]
        if version == "base0" {
            lines += [
                "    func save(_ token: String) {",
                "        UserDefaults.standard.set(token, forKey: \"pat\")",
                "    }",
                "",
                "    func load() -> String? {",
                "        UserDefaults.standard.string(forKey: \"pat\")",
                "    }",
            ]
        } else {
            let accessibility = version == "c1" ? "afterFirstUnlockThisDeviceOnly" : "afterFirstUnlock"
            lines += [
                "    let keychain = Keychain(service: \"azdevops\", accessibility: .\(accessibility))",
                "",
                "    func save(_ token: String) throws {",
                "        try keychain.set(token, for: \"pat\")",
                "    }",
                "",
                "    func load() -> String? {",
                "        try? keychain.get(\"pat\")",
                "    }",
            ]
        }
        lines += [
            "",
            "    // MARK: - Migration & Validation",
        ]
        // Generate ~200 lines of realistic helper routines with 2 more changed hunks around lines ~90 and ~190.
        for i in 1...18 {
            lines.append("")
            lines.append("    // MARK: Rule \(i)")
            lines.append("    func validateScopeRule\(i)(org: String, account: String, ttlSeconds: Int = \(i * 60)) -> Bool {")
            if i == 7 && version != "base0" {
                lines.append("        guard !org.isEmpty, !account.isEmpty, ttlSeconds >= 60 else { return false } // enforce minimum 60s cache window across all Azure DevOps tenants")
                lines.append("        let normalizedOrg = org.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()")
                lines.append("        let key = \"pat.\\(normalizedOrg).\\(account)\"")
                lines.append("        return key.count <= 256 && keychain.hasEntry(for: key)")
            } else if i == 7 {
                lines.append("        guard !org.isEmpty, !account.isEmpty else { return false }")
                lines.append("        let key = \"pat.\\(org).\\(account)\"")
                lines.append("        return UserDefaults.standard.string(forKey: key) != nil")
            } else if i == 16 && version != "base0" {
                lines.append("        guard ttlSeconds > 0 else { return false }")
                lines.append("        let prefix = \"azdevops.keychain.v2.\\(org).\\(account)\"")
                if version == "c2" {
                    lines.append("        let migrated = keychain.hasEntry(for: prefix)")
                    lines.append("        return migrated || (!prefix.isEmpty && ttlSeconds <= 86_400)")
                } else {
                    lines.append("        return !prefix.isEmpty && ttlSeconds <= 86_400")
                }
            } else if i == 16 {
                lines.append("        guard ttlSeconds > 0 else { return false }")
                lines.append("        let prefix = \"azdevops.defaults.v1.\\(org)\"")
                lines.append("        return !prefix.isEmpty")
            } else {
                lines.append("        guard !org.isEmpty, !account.isEmpty else { return false }")
                lines.append("        let bucket = (org.count + account.count + \(i)) % 32")
                lines.append("        let effectiveTTL = max(ttlSeconds, bucket * 15)")
                lines.append("        return effectiveTTL > 0")
            }
            lines.append("    }")
            lines.append("")
            lines.append("    func cacheKeyForRule\(i)(org: String) -> String {")
            lines.append("        \"com.contoso.azdevops.auth.rule\(i).\\(org.lowercased())\"")
            lines.append("    }")
        }
        lines.append("}")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func file(_ url: URL) -> String {
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let path = q.first { $0.name == "path" }?.value ?? ""
        let version = q.first { $0.name == "versionDescriptor.version" }?.value ?? "c2"
        let old = version == "base0"
        if path.hasSuffix("TokenStore.swift") {
            return tokenStoreFile(version: version)
        }
        if path.hasSuffix("Keychain.swift") {
            return old ? "" : """
            import Foundation
            import Security

            struct Keychain: Sendable {
                enum Accessibility: Sendable {
                    case afterFirstUnlock
                    case afterFirstUnlockThisDeviceOnly
                }

                let service: String
                var accessibility: Accessibility = .afterFirstUnlock

                func set(_ value: String, for account: String) throws {
                    let data = Data(value.utf8)
                    let query: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: service,
                        kSecAttrAccount as String: account,
                    ]
                    SecItemDelete(query as CFDictionary)
                    var item = query
                    item[kSecValueData as String] = data
                    let status = SecItemAdd(item as CFDictionary, nil)
                    guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
                }

                func get(_ account: String) throws -> String? {
                    let query: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: service,
                        kSecAttrAccount as String: account,
                        kSecReturnData as String: true,
                    ]
                    var out: AnyObject?
                    let status = SecItemCopyMatching(query as CFDictionary, &out)
                    guard status == errSecSuccess, let data = out as? Data else { return nil }
                    return String(decoding: data, as: UTF8.self)
                }

                func hasEntry(for account: String) -> Bool {
                    (try? get(account)) != nil
                }
            }
            """
        }
        if path.hasSuffix("CookieStore.swift") {
            return old ? """
            import Foundation

            /// Legacy cookie store replaced by Keychain-backed PAT storage.
            struct CookieStore {
                func save(_ cookie: String) {
                    UserDefaults.standard.set(cookie, forKey: "legacy_cookie")
                }

                func clear() {
                    UserDefaults.standard.removeObject(forKey: "legacy_cookie")
                }
            }
            """ : ""
        }
        if version == "base0" {
            return """
            # Login

            Personal Access Tokens were previously cached in `UserDefaults`.

            ## Limitations
            - Plaintext plist storage in app container.
            - No device-unlock accessibility control.
            """
        }
        return """
        # Auth

        Tokens live in the Keychain using `kSecAttrAccessibleAfterFirstUnlock`.

        ## Migration
        - Existing `UserDefaults` tokens are copied on launch.
        - Old keys are removed immediately after Keychain write succeeds.
        \(version == "c2" ? "\n## Iteration 2 Notes\n- Switched accessibility option to match background refresh needs.\n" : "")
        """
    }

    nonisolated(unsafe) static let threads: [[String: Any]] = [
        ["id": 1, "publishedDate": date(28), "status": "active", "comments": [
            ["id": 1, "author": person(0), "content": "Can we also cover the **migration** path?\n\n- [ ] read old value\n- [ ] delete it after copy", "publishedDate": date(28), "commentType": "text"],
            ["id": 2, "parentCommentId": 1, "author": person(1), "content": "Added in the second iteration :+1:", "publishedDate": date(6), "commentType": "text"]]],
        ["id": 2, "publishedDate": date(20), "status": "fixed", "threadContext": ["filePath": "/Sources/Auth/TokenStore.swift", "rightFileStart": ["line": 7, "offset": 1], "rightFileEnd": ["line": 7, "offset": 40]], "comments": [
            ["id": 1, "author": person(2), "content": "Prefer throwing here instead of swallowing errors.\n\n```suggestion\n    func save(_ token: String) throws {\n```", "publishedDate": date(20), "commentType": "text"]]],
        ["id": 3, "publishedDate": date(4), "status": "active", "properties": ["CodeReviewThreadType": ["$type": "System.String", "$value": "VoteUpdate"]], "comments": [
            ["id": 1, "author": person(0), "content": "Mei Lin voted 10", "publishedDate": date(4), "commentType": "system"]]],
    ]

    nonisolated(unsafe) static let backlogs: [[String: Any]] = [
        ["id": "Microsoft.EpicCategory", "name": "Epics", "rank": 3, "workItemTypes": [["name": "Epic"]]],
        ["id": "Microsoft.RequirementCategory", "name": "Stories", "rank": 1, "workItemTypes": [["name": "User Story"], ["name": "Bug"]]],
    ]

    nonisolated(unsafe) static let board: [String: Any] = [
        "id": "b1", "name": "Stories",
        "columns": [
            ["id": "c0", "name": "New", "itemLimit": 0, "stateMappings": ["User Story": "New", "Bug": "New"], "columnType": "incoming"],
            ["id": "c1", "name": "Active", "itemLimit": 5, "isSplit": true, "stateMappings": ["User Story": "Active", "Bug": "Active"], "columnType": "inProgress"],
            ["id": "c2", "name": "Review", "itemLimit": 3, "stateMappings": ["User Story": "Resolved", "Bug": "Resolved"], "columnType": "inProgress"],
            ["id": "c3", "name": "Closed", "itemLimit": 0, "stateMappings": ["User Story": "Closed", "Bug": "Closed"], "columnType": "outgoing"],
        ],
        "rows": [["id": "00000000-0000-0000-0000-000000000000", "name": NSNull()], ["id": "r2", "name": "Expedite", "color": "#ff9500"]],
        "fields": ["columnField": ["referenceName": "WEF_1_Kanban.Column"], "rowField": ["referenceName": "WEF_1_Kanban.Lane"], "doneField": ["referenceName": "WEF_1_Kanban.Column.Done"]],
    ]

    nonisolated(unsafe) static let workItems: [[String: Any]] = {
        let rows: [(Int, String, String, String, String, Int?, String)] = [
            (1401, "Biometric unlock for saved tokens", "User Story", "New", "New", 3, "ios; security"),
            (1402, "Release checklist for v2.4", "User Story", "Active", "Active", 5, "release"),
            (1403, "Crash when board has no columns", "Bug", "Active", "Active", 2, "crash"),
            (1404, "Markdown tables overflow on iPhone SE", "Bug", "Resolved", "Review", 1, "ui"),
            (1405, "Pull request vote reasons", "User Story", "New", "New", 8, ""),
            (1406, "Ship sign-in redesign", "User Story", "Closed", "Closed", 5, "ios"),
            (1407, "Swipe between board columns", "User Story", "Active", "Active", 3, "ios; board"),
        ]
        return rows.enumerated().map { i, r in
            var f: [String: Any] = [
                "System.Id": r.0, "System.Title": r.1, "System.WorkItemType": r.2, "System.State": r.3, "System.BoardColumn": r.4,
                "WEF_1_Kanban.Column": r.4, "WEF_1_Kanban.Column.Done": i == 6, "System.Tags": r.6, "System.TeamProject": "Contoso App",
                "System.AssignedTo": person(i % 4), "System.CommentCount": i, "System.ChangedDate": date(Double(i * 3)),
                "Microsoft.VSTS.Common.Priority": (i % 3) + 1, "System.AreaPath": "Contoso App", "System.IterationPath": "Contoso App\\" + (i >= 5 ? "Sprint 11" : "Sprint 12"),
                "System.CreatedBy": person((i + 2) % 4), "System.CreatedDate": date(Double(100 + i)),
            ]
            if let p = r.5 { f["Microsoft.VSTS.Scheduling.StoryPoints"] = p }
            if i == 2 { f["WEF_1_Kanban.Lane"] = "Expedite" }
            f["System.Description"] = i == 1 ? markdownSample : "<p>Legacy <b>HTML</b> description with a <a href=\"https://dev.azure.com/contoso-demo/Contoso%20App/_workitems/edit/1401\">link</a>.</p><ul><li>one</li><li>two</li></ul>"
            f["Microsoft.VSTS.Common.AcceptanceCriteria"] = "- [ ] Works on iPhone\n- [x] Works on iPad"
            var rels: [[String: Any]] = []
            if r.0 == 1402 { rels = [1403, 1407].map { ["rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/contoso-demo/_apis/wit/workItems/\($0)", "attributes": ["name": "Child"]] } }
            if r.0 == 1403 || r.0 == 1407 { rels = [["rel": "System.LinkTypes.Hierarchy-Reverse", "url": "https://dev.azure.com/contoso-demo/_apis/wit/workItems/1402", "attributes": ["name": "Parent"]]] }
            return ["id": r.0, "rev": 3, "fields": f, "relations": rels, "multilineFieldsFormat": i == 1 ? ["System.Description": "Markdown", "Microsoft.VSTS.Common.AcceptanceCriteria": "Markdown"] : ["Microsoft.VSTS.Common.AcceptanceCriteria": "Markdown"]] as [String: Any]
        }
    }()

    nonisolated(unsafe) static let comments: [[String: Any]] = [
        ["id": 11, "version": 1, "text": "Looks good. Remaining:\n\n| Step | Done |\n|---|---|\n| QA | :x: |\n| Docs | :white_check_mark: |", "format": "markdown", "createdBy": person(2), "createdDate": date(26)],
        ["id": 12, "version": 1, "text": "<div>Old HTML comment with <b>bold</b> and a mention <a href=\"#\" data-vss-mention=\"version:2.0,1a2b3c4d-0000-4000-8000-000000000002\">@Ken Watanabe</a></div>", "format": "html", "createdBy": person(1), "createdDate": date(10)],
    ]

    nonisolated(unsafe) static let types: [[String: Any]] = [
        ["name": "User Story", "color": "009CCC", "states": [["name": "New", "color": "b2b2b2", "category": "Proposed"], ["name": "Active", "color": "007acc", "category": "InProgress"], ["name": "Resolved", "color": "ff9d00", "category": "Resolved"], ["name": "Closed", "color": "339933", "category": "Completed"]]],
        ["name": "Bug", "color": "CC293D", "states": [["name": "New", "color": "b2b2b2", "category": "Proposed"], ["name": "Active", "color": "007acc", "category": "InProgress"], ["name": "Resolved", "color": "ff9d00", "category": "Resolved"], ["name": "Closed", "color": "339933", "category": "Completed"]]],
        ["name": "Epic", "color": "FF7B00", "states": []],
    ]
}
