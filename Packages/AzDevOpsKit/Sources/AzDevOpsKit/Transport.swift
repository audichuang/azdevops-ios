import Foundation

/// Sends one HTTP request. The live implementation uses URLSession; demo mode serves bundled fixtures.
public protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: Transport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            return (data, http)
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            throw CancellationError()
        }
    }
}

public enum APIError: Error, LocalizedError, Equatable {
    case unauthorized
    case invalidResponse
    case http(status: Int, message: String?, typeKey: String?)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Personal Access Token 無效、過期，或沒有這個操作需要的權限。"
        case .invalidResponse: "伺服器回應格式不正確。"
        case let .http(status, message, _): message.map { "\($0)（HTTP \(status)）" } ?? "HTTP \(status)"
        case let .decoding(detail): "無法解讀伺服器資料：\(detail)"
        }
    }

    public var statusCode: Int? { if case let .http(status, _, _) = self { status } else { nil } }
    public var typeKey: String? { if case let .http(_, _, key) = self { key } else { nil } }
}
