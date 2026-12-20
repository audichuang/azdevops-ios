import Foundation

/// Serves synthetic data for screenshots and previews. Writes succeed and change nothing.
public struct DemoTransport: Transport {
    public init() {}
    public static let organization = "contoso-demo"
    public static let token = "demo"

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try? await Task.sleep(for: .milliseconds(250))
        let url = request.url!
        let path = url.path()
        let body: Any
        if request.httpMethod == "POST" && path.hasSuffix("/pullrequests") {
            let payload = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let title = payload["title"] as? String ?? "Demo Pull Request"
            let description = payload["description"] as? String ?? ""
            let sourceRef = payload["sourceRefName"] as? String ?? "refs/heads/feature/home"
            let targetRef = payload["targetRefName"] as? String ?? "refs/heads/main"
            let isDraft = payload["isDraft"] as? Bool ?? false
            body = [
                "pullRequestId": 901, "codeReviewId": 901, "status": "active",
                "createdBy": DemoData.person(0), "creationDate": DemoData.date(0),
                "title": title, "description": description,
                "sourceRefName": sourceRef, "targetRefName": targetRef,
                "mergeStatus": "succeeded", "isDraft": isDraft,
                "reviewers": [], "labels": [],
                "repository": ["id": "r1", "name": "contoso-ios", "project": ["id": "p1", "name": "Contoso App"]],
                "lastMergeSourceCommit": ["commitId": "91ad301a"],
            ] as [String: Any]
        } else if request.httpMethod != "GET" && !path.hasSuffix("/wiql") && !path.hasSuffix("/workitemsbatch") {
            body = [String: Any]()
        } else if path.hasSuffix("/profiles/me") { body = DemoData.profile }
        else if path.hasSuffix("/_apis/accounts") { body = ["value": [["accountId": "1", "accountName": Self.organization]]] }
        else if path.hasSuffix("/_apis/projects") { body = ["value": DemoData.projects] }
        else if path.hasSuffix("/teams") { body = ["value": [["id": "t1", "name": "Mobile Team", "projectName": "Contoso App"]]] }
        else if path.hasSuffix("/connectionData") { body = ["authenticatedUser": ["id": DemoData.me]] }
        else if path.hasSuffix("/_apis/identities") { body = ["value": DemoData.people.map { ["id": $0.0, "providerDisplayName": $0.1] }] }
        else if path.contains("/_apis/git/repositories"), !path.contains("/pullrequests/"),
                let data = try DemoCode.response(url, accept: request.value(forHTTPHeaderField: "Accept")) { return (data, Self.ok(url)) }
        else if path.hasSuffix("/pullrequests") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q: (String) -> String? = { name in items.first { $0.name == name }?.value }
            let src = q("searchCriteria.sourceRefName")
            let dst = q("searchCriteria.targetRefName")
            let status = q("searchCriteria.status")
            let filtered = DemoData.pullRequests.filter { pr in
                if let src, (pr["sourceRefName"] as? String) != src { return false }
                if let dst, (pr["targetRefName"] as? String) != dst { return false }
                if let status, status != "all", (pr["status"] as? String) != status { return false }
                return true
            }
            body = ["value": filtered]
        }
        else if let id = path.firstMatch(of: #/pullrequests/(\d+)$/#).map({ Int($0.1)! }) { body = DemoData.pullRequests.first { ($0["pullRequestId"] as? Int) == id } ?? [:] }
        else if path.hasSuffix("/policy/evaluations") { body = ["value": DemoData.policies] }
        else if path.contains("/teamsettings/iterations/") { body = ["workItemRelations": DemoData.workItems.map { ["rel": NSNull(), "source": NSNull(), "target": ["id": $0["id"]!]] }] }
        else if path.hasSuffix("/teamsettings/iterations") { body = ["value": DemoData.teamIterations] }
        else if path.hasSuffix("/classificationnodes") { body = ["value": DemoData.classification] }
        else if path.hasSuffix("/wit/tags") { body = ["value": DemoData.tags] }
        else if path.hasSuffix("/wit/queries") { body = ["value": DemoData.queries] }
        else if let m = path.firstMatch(of: #/wiql/([^/]+)$/#) {
            let tree = String(m.1) == "q-tree"
            body = tree ? ["queryType": "oneHop", "workItemRelations": DemoData.workItems.prefix(4).map { ["target": ["id": $0["id"]!]] }]
                        : ["queryType": "flat", "workItems": DemoData.workItems.map { ["id": $0["id"]!] }]
        }
        else if path.hasSuffix("/updates") { body = ["value": DemoData.updates] }
        else if path.hasSuffix("/git/repositories") { body = ["value": DemoData.repositories] }
        else if path.hasSuffix("/members") { body = ["value": DemoData.teamMembers] }
        else if let m = path.firstMatch(of: #/_apis/projects/([^/]+)$/#) { body = DemoData.projectDetail(named: String(m.1).removingPercentEncoding ?? String(m.1)) }
        else if path.hasSuffix("/iterations") { body = ["value": DemoData.iterations] }
        else if path.hasSuffix("/changes") {
            let compareTo = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "$compareTo" }?.value
            body = ["changeEntries": compareTo == "1" ? DemoData.changesIter2Only : DemoData.changes]
        }
        else if path.hasSuffix("/threads") { body = ["value": DemoData.threads] }
        else if path.hasSuffix("/items") { return (Data(DemoData.file(url).utf8), Self.ok(url)) }
        else if path.hasSuffix("/backlogs") { body = ["value": DemoData.backlogs] }
        else if path.contains("/work/boards/") { body = DemoData.board }
        else if path.hasSuffix("/teamfieldvalues") { body = ["defaultValue": "Contoso App", "values": [["value": "Contoso App", "includeChildren": true]]] }
        else if path.hasSuffix("/wiql") { body = ["workItems": DemoData.workItems.map { ["id": $0["id"]!] }] }
        else if path.hasSuffix("/workitemsbatch") { body = ["value": DemoData.workItems] }
        else if path.hasSuffix("/comments") { body = ["comments": DemoData.comments, "totalCount": DemoData.comments.count] }
        else if let id = path.firstMatch(of: #/workitems/(\d+)$/#).map({ Int($0.1)! }) { body = DemoData.workItems.first { ($0["id"] as? Int) == id } ?? [:] }
        else if path.hasSuffix("/workitemtypes") { body = ["value": DemoData.types] }
        else if let m = path.firstMatch(of: #/workitemtypes/([^/]+)/states$/#) {
            let typeName = String(m.1).removingPercentEncoding ?? String(m.1)
            let states = DemoData.types.first { ($0["name"] as? String)?.caseInsensitiveCompare(typeName) == .orderedSame }?["states"] ?? []
            body = ["value": states]
        }
        else { return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!) }
        return (try JSONSerialization.data(withJSONObject: body), Self.ok(url))
    }

    static func ok(_ url: URL) -> HTTPURLResponse { HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)! }
}
