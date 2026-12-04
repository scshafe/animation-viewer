import AnimationViewerKit
import Foundation
import Network
import Observation

/// The app's one model: the feed address, the last snapshot of the index and
/// the loaders. The logic is in AnimationViewerKit; this holds it for views.
@MainActor
@Observable
final class AppModel {
    private static let addressKey = "feedAddress"
    private static let limitKey = "cacheLimitBytes"
    private static let prefetchKey = "prefetchNew"

    private(set) var base: URL?
    private(set) var snapshot: FeedSnapshot = .empty
    private(set) var isRefreshing = false
    /// Feed paths of the full files saved on this phone, and their total size.
    private(set) var savedPaths: Set<String> = []
    private(set) var savedBytes: Int64 = 0
    private(set) var cacheLimit: Int64 = CacheLimit.standard
    /// What has been looked at (design 7.1); the badges and the "New" filter read it.
    private(set) var seen = SeenTracker()
    /// Feed paths of the pinned files, and their total size.
    private(set) var pinnedPaths: Set<String> = []
    private(set) var pinnedBytes: Int64 = 0
    /// Fetch new items ahead of time when the connection isn't metered.
    private(set) var prefetchNew = false

    private let repository: FeedRepository
    private let thumbnailCache: FileCache
    private let fullFiles: FullFileCache
    private let seenStore: FileSeenStore
    private let pinnedFiles: FullFileCache
    private let connection = ConnectionWatcher()
    private var prefetchTask: Task<Void, Never>?
    let assets: FeedAssets
    private let defaults = UserDefaults.standard

    init() {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("feed", isDirectory: true)
        let client = URLSessionFeedClient()
        let thumbs = FileCache(directory: root.appendingPathComponent("thumbs", isDirectory: true))
        thumbnailCache = thumbs
        repository = FeedRepository(client: client, store: FileIndexStore(directory: root.appendingPathComponent("index", isDirectory: true)))
        let full = FullFileCache(directory: root.appendingPathComponent("files", isDirectory: true))
        fullFiles = full
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let pinned = FullFileCache(directory: supportDirectory.appendingPathComponent("pinned", isDirectory: true))
        pinned.excludeFromBackup()
        pinnedFiles = pinned
        assets = FeedAssets(client: client, thumbnails: thumbs, files: full, pinned: pinned)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        seenStore = FileSeenStore(url: support.appendingPathComponent("seen.json"))
        seen = seenStore.load()
        let savedLimit = Int64(defaults.integer(forKey: Self.limitKey))
        if savedLimit > 0 { cacheLimit = savedLimit }
        prefetchNew = defaults.bool(forKey: Self.prefetchKey)
        base = defaults.string(forKey: Self.addressKey).flatMap(FeedAddress.parse)
    }

    var items: [FeedItem] { snapshot.index?.items ?? [] }
    var addressText: String { base?.absoluteString ?? "" }

    /// Shows what is on the phone at once, then asks the feed.
    func start() async {
        updateSaved()
        guard let base else { return }
        snapshot = await repository.cached(base: base)
        reconcileSeen()
        updateSaved()
        await refresh()
    }

    func refresh() async {
        guard let base, !isRefreshing else { return }
        isRefreshing = true
        snapshot = await repository.refresh(base: base)
        isRefreshing = false
        reconcileSeen()
        startPrefetch()
    }

    /// Saves a new feed address; false if the text is not one.
    func setAddress(_ text: String) async -> Bool {
        guard let url = FeedAddress.parse(text) else { return false }
        if url != base {
            await clearCache()
            prefetchTask?.cancel()
            fullFiles.removeAll()
            pinnedFiles.removeAll()
            updateSaved()
            seen = SeenTracker()
            seenStore.save(seen)
            base = url
            defaults.set(url.absoluteString, forKey: Self.addressKey)
            snapshot = FeedSnapshot(index: nil, asOf: nil, state: .upToDate)
            await refresh()
        }
        return true
    }

    /// Forgets the index and thumbnails (the full files are kept).
    func clearCache() async {
        await repository.clear()
        thumbnailCache.removeAll()
    }

    func removeSavedFiles() {
        fullFiles.removeAll()
        updateSaved()
    }

    func setCacheLimit(_ bytes: Int64) {
        cacheLimit = bytes
        defaults.set(Int(bytes), forKey: Self.limitKey)
        fullFiles.evict(toLimit: bytes)
        updateSaved()
    }

    func hasFile(_ item: FeedItem) -> Bool { savedPaths.contains(item.file.path) }

    // MARK: Pinning and prefetching

    func isPinned(_ item: FeedItem) -> Bool { pinnedPaths.contains(item.file.path) }

    /// Pins the file (fetching it first if need be), or unpins it back into
    /// the ordinary cache.
    func togglePin(_ item: FeedItem) async {
        let path = item.file.path
        if let kept = pinnedFiles.url(forKey: path) {
            _ = try? fullFiles.adopt(kept, forKey: path)
            fullFiles.evict(toLimit: cacheLimit, keeping: path)
        } else if await fullFile(for: item) != nil, let saved = fullFiles.url(forKey: path) {
            _ = try? pinnedFiles.adopt(saved, forKey: path)
        }
        updateSaved()
    }

    func unpinAll() {
        for path in pinnedFiles.keys() {
            if let kept = pinnedFiles.url(forKey: path) { _ = try? fullFiles.adopt(kept, forKey: path) }
        }
        fullFiles.evict(toLimit: cacheLimit)
        updateSaved()
    }

    func setPrefetch(_ on: Bool) {
        prefetchNew = on
        defaults.set(on, forKey: Self.prefetchKey)
        if on { startPrefetch() } else { prefetchTask?.cancel() }
    }

    /// Fetches the new items that fit, newest first, unless the connection is
    /// metered (cellular, personal hotspot, Low Data Mode).
    private func startPrefetch() {
        prefetchTask?.cancel()
        guard prefetchNew, base != nil, snapshot.state == .upToDate, !connection.isMetered else { return }
        let plan = PrefetchPlanner.plan(
            items: items, isNew: isNew, isSaved: hasFile, limit: cacheLimit, used: fullFiles.totalBytes())
        guard !plan.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            for item in plan {
                guard let self, !Task.isCancelled, !self.connection.isMetered else { return }
                _ = await self.fullFile(for: item)
            }
        }
    }

    /// The full file on this phone: saved, or downloaded now. nil if neither.
    func fullFile(for item: FeedItem) async -> URL? {
        await fullFile(path: item.file.path)
    }

    func fullFile(path: String) async -> URL? {
        guard let base else { return nil }
        let url = try? await assets.fullFile(base: base, path: path, limit: cacheLimit)
        updateSaved()
        return url
    }

    // MARK: New

    func isNew(_ item: FeedItem) -> Bool { seen.isNew(item) }

    func newCount(_ kind: ItemKind) -> Int { seen.newCount(in: items, kind: kind) }

    func markSeen(_ item: FeedItem) {
        if seen.markSeen(item) { seenStore.save(seen) }
    }

    func markAllSeen() {
        seen.markAllSeen(items)
        seenStore.save(seen)
    }

    /// The first index ever seen is the baseline: nothing in it is new.
    private func reconcileSeen() {
        guard let index = snapshot.index else { return }
        if seen.baseline(with: index.items) { seenStore.save(seen) }
    }

    private func updateSaved() {
        pinnedPaths = pinnedFiles.keys()
        pinnedBytes = pinnedFiles.totalBytes()
        savedPaths = fullFiles.keys().union(pinnedPaths)
        savedBytes = fullFiles.totalBytes()
    }

    /// True when the feed is not answering, so what is not saved is out of reach.
    var offline: Bool {
        switch snapshot.state {
        case .unreachable, .problem: true
        case .notConfigured, .upToDate: false
        }
    }

    var banner: String? {
        base == nil ? FeedState.notConfigured.banner(asOf: nil) : snapshot.state.banner(asOf: snapshot.asOf)
    }
}

/// Whether the current connection is metered: cellular, a personal hotspot
/// or Low Data Mode.
final class ConnectionWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var metered = false

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.lock.lock()
            self?.metered = path.isExpensive || path.isConstrained
            self?.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "connection-watcher"))
    }

    var isMetered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return metered
    }
}
