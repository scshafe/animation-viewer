import AnimationViewerKit
import Foundation
import Observation

/// The app's one model: the feed address, the last snapshot of the index and
/// the loaders. The logic is in AnimationViewerKit; this holds it for views.
@MainActor
@Observable
final class AppModel {
    private static let addressKey = "feedAddress"
    private static let limitKey = "cacheLimitBytes"

    private(set) var base: URL?
    private(set) var snapshot: FeedSnapshot = .empty
    private(set) var isRefreshing = false
    /// Feed paths of the full files saved on this phone, and their total size.
    private(set) var savedPaths: Set<String> = []
    private(set) var savedBytes: Int64 = 0
    private(set) var cacheLimit: Int64 = CacheLimit.standard
    /// What has been looked at (design 7.1); the badges and the "New" filter read it.
    private(set) var seen = SeenTracker()

    private let repository: FeedRepository
    private let thumbnailCache: FileCache
    private let fullFiles: FullFileCache
    private let seenStore: FileSeenStore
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
        assets = FeedAssets(client: client, thumbnails: thumbs, files: full)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        seenStore = FileSeenStore(url: support.appendingPathComponent("seen.json"))
        seen = seenStore.load()
        let savedLimit = Int64(defaults.integer(forKey: Self.limitKey))
        if savedLimit > 0 { cacheLimit = savedLimit }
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
        await refresh()
    }

    func refresh() async {
        guard let base, !isRefreshing else { return }
        isRefreshing = true
        snapshot = await repository.refresh(base: base)
        isRefreshing = false
        reconcileSeen()
    }

    /// Saves a new feed address; false if the text is not one.
    func setAddress(_ text: String) async -> Bool {
        guard let url = FeedAddress.parse(text) else { return false }
        if url != base {
            await clearCache()
            fullFiles.removeAll()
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
        savedPaths = fullFiles.keys()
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
