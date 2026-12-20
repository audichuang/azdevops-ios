import Foundation

/// Fixtures for the work item, query, sprint and project screens.
extension DemoData {
    static func sprintNode(_ id: Int, _ name: String, start: Double, finish: Double) -> [String: Any] {
        ["id": id, "name": name, "structureType": "iteration", "hasChildren": false,
         "attributes": ["startDate": date(start), "finishDate": date(finish)]]
    }

    nonisolated(unsafe) static let classification: [[String: Any]] = [
        ["id": 10, "name": "Contoso App", "structureType": "area", "hasChildren": true, "children": [
            ["id": 11, "name": "iOS", "structureType": "area", "hasChildren": false],
            ["id": 12, "name": "Android", "structureType": "area", "hasChildren": false]]],
        ["id": 20, "name": "Contoso App", "structureType": "iteration", "hasChildren": true, "children": [
            sprintNode(21, "Sprint 11", start: 24 * 28, finish: 24 * 14),
            sprintNode(22, "Sprint 12", start: 24 * 14, finish: -24 * 2),
            sprintNode(23, "Sprint 13", start: -24 * 2, finish: -24 * 16)]],
    ]

    nonisolated(unsafe) static let tags: [[String: Any]] = ["ios", "security", "release", "crash", "ui", "board"].enumerated().map { ["id": "tag\($0.offset)", "name": $0.element] }

    nonisolated(unsafe) static let queries: [[String: Any]] = [
        ["id": "qf-my", "name": "My Queries", "path": "My Queries", "isFolder": true, "hasChildren": true, "children": [
            ["id": "q-mine", "name": "我的進行中項目", "path": "My Queries/我的進行中項目", "isFolder": false, "queryType": "flat"]]],
        ["id": "qf-shared", "name": "Shared Queries", "path": "Shared Queries", "isFolder": true, "hasChildren": true, "children": [
            ["id": "q-bugs", "name": "Open Bugs", "path": "Shared Queries/Open Bugs", "isFolder": false, "queryType": "flat"],
            ["id": "q-tree", "name": "Stories and Tasks", "path": "Shared Queries/Stories and Tasks", "isFolder": false, "queryType": "oneHop"]]],
    ]

    nonisolated(unsafe) static let teamIterations: [[String: Any]] = [
        ["id": "it11", "name": "Sprint 11", "path": "Contoso App\\Sprint 11", "attributes": ["startDate": date(24 * 28), "finishDate": date(24 * 14), "timeFrame": "past"]],
        ["id": "it12", "name": "Sprint 12", "path": "Contoso App\\Sprint 12", "attributes": ["startDate": date(24 * 14), "finishDate": date(-24 * 2), "timeFrame": "current"]],
        ["id": "it13", "name": "Sprint 13", "path": "Contoso App\\Sprint 13", "attributes": ["startDate": date(-24 * 2), "finishDate": date(-24 * 16), "timeFrame": "future"]],
    ]

    nonisolated(unsafe) static let updates: [[String: Any]] = [
        ["id": 1, "workItemId": 1402, "rev": 1, "revisedBy": person(1), "revisedDate": date(100), "fields": ["System.Title": ["newValue": "Release checklist for v2.4"], "System.State": ["newValue": "New"]]],
        ["id": 2, "workItemId": 1402, "rev": 2, "revisedBy": person(0), "revisedDate": date(30), "fields": ["System.State": ["oldValue": "New", "newValue": "Active"], "System.AssignedTo": ["newValue": person(1)], "System.Rev": ["newValue": 2]]],
        ["id": 3, "workItemId": 1402, "rev": 3, "revisedBy": person(2), "revisedDate": date(5), "fields": ["Microsoft.VSTS.Common.Priority": ["oldValue": 3, "newValue": 2], "System.Tags": ["newValue": "release"]]],
    ]

    nonisolated(unsafe) static let repositories: [[String: Any]] = [
        ["id": "r1", "name": "contoso-ios", "defaultBranch": "refs/heads/main", "size": 48_000_000, "webUrl": "https://dev.azure.com/contoso-demo/Contoso%20App/_git/contoso-ios"],
        ["id": "r2", "name": "contoso-api", "defaultBranch": "refs/heads/main", "size": 12_000_000, "webUrl": "https://dev.azure.com/contoso-demo/Contoso%20App/_git/contoso-api"],
    ]

    static func projectDetail(named key: String) -> [String: Any] {
        let p = projects.first { ($0["id"] as? String) == key || ($0["name"] as? String) == key } ?? projects[0]
        return p.merging(["visibility": "private", "state": "wellFormed", "capabilities": ["processTemplate": ["templateName": "Agile"]]]) { $1 }
    }

    nonisolated(unsafe) static let teamMembers: [[String: Any]] = people.indices.map { ["isTeamAdmin": $0 == 0, "identity": person($0)] }
}
