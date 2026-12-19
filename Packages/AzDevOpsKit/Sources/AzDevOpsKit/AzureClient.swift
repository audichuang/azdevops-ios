import Foundation

/// Thin client for Azure DevOps Services REST. One instance per signed-in organization.
public struct AzureClient: Sendable {
    public let organization: String
    let token: String
    let transport: Transport

    public static let vssps = URL(string: "https://vssps.dev.azure.com")!
    public static let accountsHost = URL(string: "https://app.vssps.visualstudio.com")!

    public init(organization: String, token: String, transport: Transport = URLSessionTransport()) {
        self.organization = organization.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        self.token = token
        self.transport = transport
    }

    public var base: URL { URL(string: "https://dev.azure.com")!.appending(path: organization) }

    var authorization: String { "Basic " + Data(":\(token)".utf8).base64EncodedString() }

    public enum Body: Sendable {
        case json(Data)
        case jsonPatch(Data)
        case raw(Data, contentType: String)
    }

    func url(_ root: URL, _ path: String, _ query: [String: String?] = [:], version: String = "7.1") -> URL {
        var comps = URLComponents(url: root.appending(path: path), resolvingAgainstBaseURL: false)!
        var items = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
        items.append(URLQueryItem(name: "api-version", value: version))
        comps.queryItems = items
        // URLComponents leaves "+" alone, which servers read as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.url!
    }

    func data(_ method: String, _ url: URL, body: Body? = nil, accept: String = "application/json") async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(authorization, forHTTPHeaderField: "Authorization")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        switch body {
        case let .json(d): req.httpBody = d; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case let .jsonPatch(d): req.httpBody = d; req.setValue("application/json-patch+json", forHTTPHeaderField: "Content-Type")
        case let .raw(d, type): req.httpBody = d; req.setValue(type, forHTTPHeaderField: "Content-Type")
        case nil: break
        }
        let (data, http) = try await transport.send(req)
        switch http.statusCode {
        case 200, 201, 204, 206: return data
        // A bad PAT gets 203 with an HTML sign-in page instead of 401.
        case 203, 401: throw APIError.unauthorized
        default:
            let err = try? JSONDecoder().decode(ServerError.self, from: data)
            throw APIError.http(status: http.statusCode, message: err?.message, typeKey: err?.typeKey)
        }
    }

    func get<T: Decodable>(_ url: URL, as: T.Type = T.self) async throws -> T {
        try decode(await data("GET", url))
    }

    func send<T: Decodable>(_ method: String, _ url: URL, json: some Encodable, as: T.Type = T.self) async throws -> T {
        try decode(await data(method, url, body: .json(JSONEncoder().encode(json))))
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try AzureJSON.decoder.decode(T.self, from: data) } catch {
            throw APIError.decoding(String(describing: error))
        }
    }
}

struct ServerError: Decodable { let message: String?; let typeKey: String? }

public struct ValueList<T: Decodable & Sendable>: Decodable, Sendable { public let value: [T] }

enum AzureJSON {
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }()

    static func parseDate(_ s: String) -> Date? {
        // Azure mixes 0-7 fractional digits; ISO8601 parse styles handle that, the formatter does not.
        if let d = try? Date(s, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted)) { return d }
        if let d = try? Date(s, strategy: .iso8601) { return d }
        let trimmed = s.replacing(#/\.\d+/#, with: "")
        return try? Date(trimmed, strategy: .iso8601)
    }
}

/// WIQL string literal: single quotes are doubled (upstream issue #69).
public func wiqlLiteral(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "''") + "'" }
