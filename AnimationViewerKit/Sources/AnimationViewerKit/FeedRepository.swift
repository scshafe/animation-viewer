import Foundation

/// The last good `index.json` as kept on the phone.
public struct StoredIndex: Equatable, Sendable {
    public var base: String
    public var data: Data
    public var etag: String?
    public var fetchedAt: Date

    public init(base: String, data: Data, etag: String?, fetchedAt: Date) {
        self.base = base
        self.data = data
        self.etag = etag
        self.fetchedAt = fetchedAt
    }
}

public protocol IndexStore: Sendable {
    /// The stored index for this feed address; nil if none or for another one.
    func load(base: URL) -> StoredIndex?
    func save(_ stored: StoredIndex)
    func clear()
}

/// Keeps the index in two files: the bytes as served, and a small record.
public struct FileIndexStore: IndexStore {
    private struct Meta: Codable {
        var base: String
        var etag: String?
        var fetchedAt: Date
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func load(base: URL) -> StoredIndex? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("index.json")),
              let metaData = try? Data(contentsOf: directory.appendingPathComponent("index-meta.json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: metaData),
              meta.base == base.absoluteString
        else { return nil }
        return StoredIndex(base: meta.base, data: data, etag: meta.etag, fetchedAt: meta.fetchedAt)
    }

    public func save(_ stored: StoredIndex) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let meta = Meta(base: stored.base, etag: stored.etag, fetchedAt: stored.fetchedAt)
        guard let metaData = try? JSONEncoder().encode(meta) else { return }
        try? stored.data.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        try? metaData.write(to: directory.appendingPathComponent("index-meta.json"), options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// What the screen shows after a load or a refresh.
public struct FeedSnapshot: Equatable, Sendable {
    public var index: FeedIndex?
    /// When the index on screen was fetched from the feed; nil if none.
    public var asOf: Date?
    public var state: FeedState

    public init(index: FeedIndex?, asOf: Date?, state: FeedState) {
        self.index = index
        self.asOf = asOf
        self.state = state
    }

    public static let empty = FeedSnapshot(index: nil, asOf: nil, state: .notConfigured)
}

/// Reads the index from the feed, falls back to what is on the phone, and
/// says which state it ended in (design 4.1). It never shows less than it
/// has: a failed refresh keeps the last good index.
public actor FeedRepository {
    private let client: FeedClient
    private let store: IndexStore
    private let now: @Sendable () -> Date

    public init(client: FeedClient, store: IndexStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.store = store
        self.now = now
    }

    /// What is on the phone for this address, without touching the network.
    public func cached(base: URL) -> FeedSnapshot {
        guard let stored = store.load(base: base), let index = try? FeedIndex.decode(stored.data) else {
            return FeedSnapshot(index: nil, asOf: nil, state: .upToDate)
        }
        return FeedSnapshot(index: index, asOf: stored.fetchedAt, state: .upToDate)
    }

    public func refresh(base: URL) async -> FeedSnapshot {
        let stored = store.load(base: base)
        var keptIndex: FeedIndex?
        var keptAsOf: Date?
        if let stored, let index = try? FeedIndex.decode(stored.data) {
            keptIndex = index
            keptAsOf = stored.fetchedAt
        }
        func fallback(_ state: FeedState) -> FeedSnapshot {
            FeedSnapshot(index: keptIndex, asOf: keptAsOf, state: state)
        }
        guard let url = FeedPath.url(base: base, path: "index.json") else {
            return fallback(.problem(.malformed))
        }
        let response: FeedResponse
        do {
            response = try await client.get(url, ifNoneMatch: keptIndex == nil ? nil : stored?.etag)
        } catch {
            return fallback(.unreachable)
        }
        switch response.status {
        case 304:
            guard let stored, let keptIndex else { return fallback(.problem(.badStatus(304))) }
            let fetchedAt = now()
            store.save(StoredIndex(base: stored.base, data: stored.data, etag: stored.etag, fetchedAt: fetchedAt))
            return FeedSnapshot(index: keptIndex, asOf: fetchedAt, state: .upToDate)
        case 200:
            do {
                let index = try FeedIndex.decode(response.data)
                let fetchedAt = now()
                store.save(StoredIndex(base: base.absoluteString, data: response.data,
                                       etag: response.etag, fetchedAt: fetchedAt))
                return FeedSnapshot(index: index, asOf: fetchedAt, state: .upToDate)
            } catch FeedError.unsupportedVersion(let version) {
                return fallback(.problem(.unsupportedVersion(version)))
            } catch {
                return fallback(.problem(.malformed))
            }
        default:
            return fallback(.problem(.badStatus(response.status)))
        }
    }

    /// Forgets the stored index (the address changed or the cache was cleared).
    public func clear() {
        store.clear()
    }
}

/// Thumbnails and full files: from the phone when there, else from the feed.
/// Paths in the index carry the revision, so a saved file never goes stale.
public struct FeedAssets: Sendable {
    public let client: FeedClient
    public let thumbnails: FileCache
    public let files: FullFileCache
    /// Files the owner pinned: opened like the others, never removed to make room.
    public let pinned: FullFileCache?

    public init(client: FeedClient, thumbnails: FileCache, files: FullFileCache, pinned: FullFileCache? = nil) {
        self.client = client
        self.thumbnails = thumbnails
        self.files = files
        self.pinned = pinned
    }

    public func thumbnail(base: URL, path: String) async throws -> Data {
        if let cached = thumbnails.data(forKey: path) { return cached }
        let data = try await fetch(base: base, path: path)
        thumbnails.store(data, forKey: path)
        return data
    }

    /// A full file on the phone: the saved copy if there is one (it opens off
    /// the tailnet), else downloaded and saved, then the least recently used
    /// files are removed to stay within `limit` bytes. Saved under the file's
    /// path and version, so a re-render in place is fetched again.
    public func fullFile(base: URL, file: FeedFile, limit: Int64) async throws -> URL {
        try await fullFile(base: base, path: file.path, key: file.cacheKey, limit: limit)
    }

    /// A model, motion or sidecar file, saved like any other (with its ending).
    public func fullFile(base: URL, file: FeedModelFile, limit: Int64) async throws -> URL {
        try await fullFile(base: base, path: file.path, key: file.cacheKey, limit: limit)
    }

    public func fullFile(base: URL, path: String, limit: Int64) async throws -> URL {
        try await fullFile(base: base, path: path, key: path, limit: limit)
    }

    private func fullFile(base: URL, path: String, key: String, limit: Int64) async throws -> URL {
        if let kept = pinned?.url(forKey: key) { return kept }
        if let saved = files.url(forKey: key) { return saved }
        let data = try await fetch(base: base, path: path)
        let url = try files.store(data, forKey: key)
        files.evict(toLimit: limit, keeping: key)
        return url
    }

    /// The bytes of a file straight from the feed.
    public func fetch(base: URL, path: String) async throws -> Data {
        guard let url = FeedPath.url(base: base, path: path) else { throw FeedUnreachable() }
        let response = try await client.get(url, ifNoneMatch: nil)
        guard response.status == 200 else { throw FeedUnreachable() }
        return response.data
    }
}
