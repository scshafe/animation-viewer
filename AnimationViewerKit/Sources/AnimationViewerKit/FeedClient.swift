import Foundation

/// One answer from the feed.
public struct FeedResponse: Sendable, Equatable {
    public var status: Int
    public var data: Data
    public var etag: String?

    public init(status: Int, data: Data = Data(), etag: String? = nil) {
        self.status = status
        self.data = data
        self.etag = etag
    }
}

/// Why a request got no answer at all: no route, no DNS, refused, timed out.
public struct FeedUnreachable: Error, Equatable, Sendable {
    public init() {}
}

/// How the app talks to the feed. It only reads: the one method is a GET, so
/// nothing in the app can write to the library (design section 10).
public protocol FeedClient: Sendable {
    /// GETs `url`. A 304 answer comes back as a response, not an error.
    /// Throws `FeedUnreachable` when the feed gave no HTTP answer.
    func get(_ url: URL, ifNoneMatch: String?) async throws -> FeedResponse
}

/// The real client: URLSession with short timeouts, so the app decides
/// "not on the tailnet" in seconds, and with its own ETag handling instead of
/// URLCache's.
public struct URLSessionFeedClient: FeedClient {
    private let session: URLSession

    public init(timeout: TimeInterval = 8) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    public func get(_ url: URL, ifNoneMatch: String?) async throws -> FeedResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let ifNoneMatch {
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError {
                throw CancellationError()
            }
            throw FeedUnreachable()
        }
        guard let http = response as? HTTPURLResponse else { throw FeedUnreachable() }
        return FeedResponse(status: http.statusCode, data: data,
                            etag: http.value(forHTTPHeaderField: "ETag"))
    }
}

/// The address the owner types into Settings.
public enum FeedAddress {
    /// A base URL from what was typed, or nil. Without a scheme, https is
    /// assumed. Only http and https with a host are accepted.
    public static func parse(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil
        else { return nil }
        return url
    }
}
