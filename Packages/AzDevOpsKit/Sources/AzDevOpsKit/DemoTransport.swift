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
        if request.httpMethod != "GET" && !path.hasSuffix("/wiql") && !path.hasSuffix("/workitemsbatch") {
            body = [String: Any]()
        } else if path.hasSuffix("/profiles/me") { body = DemoData.profile }
        else if path.hasSuffix("/_apis/accounts") { body = ["value": [["accountId": "1", "accountName": Self.organization]]] }
        else if path.hasSuffix("/_apis/projects") { body = ["value": DemoData.projects] }
        else if path.hasSuffix("/teams") { body = ["value": [["id": "t1", "name": "Mobile Team", "projectName": "Contoso App"]]] }
        else if path.hasSuffix("/connectionData") { body = ["authenticatedUser": ["id": DemoData.me]] }
        else if path.hasSuffix("/_apis/identities") { body = ["value": DemoData.people.map { ["id": $0.0, "providerDisplayName": $0.1] }] }
        else if path.contains("/_apis/git/repositories"), !path.contains("/pullrequests/"),
                let data = try DemoCode.response(url) { return (data, Self.ok(url)) }
        else if path.hasSuffix("/git/pullrequests") { body = ["value": DemoData.pullRequests] }
        else if let id = path.firstMatch(of: #/pullrequests/(\d+)$/#).map({ Int($0.1)! }) { body = DemoData.pullRequests.first { ($0["pullRequestId"] as? Int) == id } ?? [:] }
        else if path.hasSuffix("/policy/evaluations") { body = ["value": DemoData.policies] }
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
