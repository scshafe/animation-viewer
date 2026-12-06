import Foundation

/// What the owner has looked at, kept on the phone only (the app writes
/// nothing to the library). An item is new when it has never been opened, or
/// its current revision is higher than the one last opened (design 7.1).
public struct SeenTracker: Codable, Equatable, Sendable {
    /// The highest revision opened, per item id.
    public private(set) var opened: [String: Int]
    /// False until the first index has been seen: the first launch marks
    /// everything already in the feed as seen, so a big library doesn't light up.
    public private(set) var baselined: Bool

    public init(opened: [String: Int] = [:], baselined: Bool = false) {
        self.opened = opened
        self.baselined = baselined
    }

    public func isNew(_ item: FeedItem) -> Bool {
        baselined && (opened[item.id] ?? 0) < item.revision
    }

    public func newCount(in items: [FeedItem], kind: ItemKind? = nil) -> Int {
        items.filter { (kind == nil || $0.kind == kind) && isNew($0) }.count
    }

    public func newCount(in items: [FeedItem], kinds: Set<ItemKind>) -> Int {
        items.filter { kinds.contains($0.kind) && isNew($0) }.count
    }

    /// On the first index ever seen, everything in it counts as seen.
    /// Returns true if that changed anything (so the caller saves).
    @discardableResult
    public mutating func baseline(with items: [FeedItem]) -> Bool {
        guard !baselined else { return false }
        markAllSeen(items)
        baselined = true
        return true
    }

    /// Returns true if the item was new (so the caller saves).
    @discardableResult
    public mutating func markSeen(_ item: FeedItem) -> Bool {
        guard (opened[item.id] ?? 0) < item.revision else { return false }
        opened[item.id] = item.revision
        return true
    }

    public mutating func markAllSeen(_ items: [FeedItem]) {
        for item in items { markSeen(item) }
    }
}

/// Keeps the tracker in one small file (Application Support, so the system
/// does not purge it as it may a cache).
public struct FileSeenStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> SeenTracker {
        guard let data = try? Data(contentsOf: url),
              let tracker = try? JSONDecoder().decode(SeenTracker.self, from: data)
        else { return SeenTracker() }
        return tracker
    }

    public func save(_ tracker: SeenTracker) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(tracker) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
