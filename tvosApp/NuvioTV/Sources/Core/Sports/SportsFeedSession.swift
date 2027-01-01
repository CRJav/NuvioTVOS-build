import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The network side of `SportsFeedReader`: plain requests that keep nothing, neither answers nor cookies.
enum SportsFeedSession {
    /// 20 s without a byte, 30 s in all. Android also ends the connecting itself after 10 s; `URLSession` has no such limit.
    private static let page = session(idle: 20, whole: 30)
    private static let quick = session(idle: 3, whole: 3)

    /// The body of an answer with a 2xx status; anything else throws. Cancelling the task cancels the request.
    @Sendable static func fetch(_ url: URL, limit: SportsFetchLimit) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await (limit == .quick ? quick : page).data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static func session(idle: TimeInterval, whole: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = idle
        configuration.timeoutIntervalForResource = whole
        return URLSession(configuration: configuration)
    }
}

extension SportsFeedReader {
    /// One for all profiles: the feeds are public, and two profiles on one day need one request.
    static let shared = SportsFeedReader(fetch: { try await SportsFeedSession.fetch($0, limit: $1) }, now: { Date() })
}
