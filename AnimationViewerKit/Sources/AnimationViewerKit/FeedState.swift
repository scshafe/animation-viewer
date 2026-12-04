import Foundation

/// What went wrong when the feed did answer, or nearly.
public enum FeedProblem: Equatable, Sendable {
    case badStatus(Int)
    case malformed
    case unsupportedVersion(Int)
}

/// The result of the last refresh, in the terms design section 4.1 names.
public enum FeedState: Equatable, Sendable {
    case notConfigured
    case upToDate
    /// No answer: off the tailnet, the feed is down, or it timed out.
    case unreachable
    /// The feed answered but not with a usable index.
    case problem(FeedProblem)

    /// The banner shown above the grid, or nil when all is well. `asOf` is
    /// when the data on screen was fetched, nil if nothing is saved.
    public func banner(asOf: Date?) -> String? {
        let saved: String
        if let asOf {
            saved = " Showing what's on this phone from \(asOf.formatted(date: .abbreviated, time: .shortened))."
        } else {
            saved = " Nothing is saved on this phone yet."
        }
        switch self {
        case .notConfigured:
            return "Add your feed address in Settings."
        case .upToDate:
            return nil
        case .unreachable:
            return "Can't reach the feed. Are you on the tailnet?" + saved
        case .problem(.badStatus(let code)):
            return "The feed answered with an error (HTTP \(code))." + saved
        case .problem(.malformed):
            return "The feed's index isn't readable." + saved
        case .problem(.unsupportedVersion(let version)):
            return "The feed is version \(version); this app reads version \(FeedIndex.supportedVersion). Update the app."
                + saved
        }
    }
}
