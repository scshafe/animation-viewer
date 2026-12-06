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
    private(set) var savedKeys: Set<String> = []
    private(set) var savedBytes: Int64 = 0
    /// The last playback failure, kept for the Settings screen.
    private(set) var lastPlaybackProblem: String?
    func notePlaybackProblem(_ text: String) { lastPlaybackProblem = text }
    private(set) var cacheLimit: Int64 = CacheLimit.standard
    /// What has been looked at (design 7.1); the badges and the "New" filter read it.
    private(set) var seen = SeenTracker()
    /// Feed paths of the pinned files, and their total size.
    private(set) var pinnedKeys: Set<String> = []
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

    func hasFile(_ page: FeedPage) -> Bool { savedKeys.contains(page.file.cacheKey) }

    func hasFile(_ file: FeedModelFile) -> Bool { savedKeys.contains(file.cacheKey) }

    /// Whether anything of the item is on this phone to open without the feed.
    func hasAnyFile(_ item: FeedItem) -> Bool {
        item.allPages.contains(where: hasFile) || item.models.contains { hasFile($0.file) }
    }

    // MARK: Pinning and prefetching

    func isPinned(_ page: FeedPage) -> Bool { pinnedKeys.contains(page.file.cacheKey) }

    func isPinned(_ file: FeedModelFile) -> Bool { pinnedKeys.contains(file.cacheKey) }

    func isPinnedAny(_ item: FeedItem) -> Bool {
        item.allPages.contains(where: isPinned) || item.models.contains { isPinned($0.file) }
    }

    /// The model files a "keep on this phone" covers: every model's rest file,
    /// and its motions that are already on the phone (or all of them).
    private func modelFilesToKeep(_ item: FeedItem, allMotions: Bool) -> [FeedModelFile] {
        item.models.flatMap { entry in
            [entry.file] + entry.motions.map(\.file).filter { allMotions || hasFile($0) }
        }
    }

    func isModelPinned(_ item: FeedItem) -> Bool {
        item.hasModel && item.models.allSatisfy { isPinned($0.file) }
    }

    /// Keeps an item's models on the phone (the rest files and the motions
    /// already fetched, or every motion), or lets them go if they are all kept.
    func toggleModelPin(_ item: FeedItem, allMotions: Bool = false) async {
        if isModelPinned(item) && !allMotions {
            for file in item.models.flatMap(\.allFiles) where isPinned(file) { unpin(key: file.cacheKey) }
        } else {
            for file in modelFilesToKeep(item, allMotions: allMotions) where !isPinned(file) {
                if await fullFile(file: file) != nil, let saved = fullFiles.url(forKey: file.cacheKey) {
                    _ = try? pinnedFiles.adopt(saved, forKey: file.cacheKey)
                }
            }
        }
        updateSaved()
    }

    func isPinnedAll(_ item: FeedItem) -> Bool { !item.allPages.isEmpty && item.allPages.allSatisfy(isPinned) }

    /// Pins the page's file (fetching it first if need be), or unpins it back
    /// into the ordinary cache.
    func togglePin(_ page: FeedPage) async {
        if isPinned(page) { unpin(page) } else { await pin(page) }
        updateSaved()
    }

    /// Pins every page and still of an item, or unpins them all if all are pinned.
    func togglePinAll(_ item: FeedItem) async {
        if isPinnedAll(item) {
            for page in item.allPages { unpin(page) }
        } else {
            for page in item.allPages where !isPinned(page) { await pin(page) }
        }
        updateSaved()
    }

    private func pin(_ page: FeedPage) async {
        let key = page.file.cacheKey
        if await fullFile(for: page) != nil, let saved = fullFiles.url(forKey: key) {
            _ = try? pinnedFiles.adopt(saved, forKey: key)
        }
    }

    private func unpin(_ page: FeedPage) { unpin(key: page.file.cacheKey) }

    private func unpin(key: String) {
        if let kept = pinnedFiles.url(forKey: key) {
            _ = try? fullFiles.adopt(kept, forKey: key)
            fullFiles.evict(toLimit: cacheLimit, keeping: key)
        }
    }

    func unpinAll() {
        for key in pinnedFiles.keys() {
            if let kept = pinnedFiles.url(forKey: key) { _ = try? fullFiles.adopt(kept, forKey: key) }
        }
        fullFiles.evict(toLimit: cacheLimit)
        updateSaved()
    }

    func setPrefetch(_ on: Bool) {
        prefetchNew = on
        defaults.set(on, forKey: Self.prefetchKey)
        if on { startPrefetch() } else { prefetchTask?.cancel() }
    }

    /// True on cellular, a personal hotspot or Low Data Mode.
    var onMeteredConnection: Bool { connection.isMetered }

    /// Fetches the pages of new items that fit, newest first, unless the
    /// connection is metered.
    private func startPrefetch() {
        prefetchTask?.cancel()
        guard prefetchNew, base != nil, snapshot.state == .upToDate, !connection.isMetered else { return }
        let plan = PrefetchPlanner.plan(
            items: items, isNew: isNew, isSaved: hasFile, limit: cacheLimit, used: fullFiles.totalBytes())
        let modelPlan = PrefetchPlanner.planModels(
            items: items, isNew: isNew, isSaved: hasFile, limit: cacheLimit, used: fullFiles.totalBytes())
        guard !plan.isEmpty || !modelPlan.isEmpty else { return }
        prefetchTask = Task { [weak self] in
            // models first: they are what the app is for; rest files only
            for file in modelPlan {
                guard let self, !Task.isCancelled, !self.connection.isMetered else { return }
                _ = await self.fullFile(file: file)
            }
            for page in plan {
                guard let self, !Task.isCancelled, !self.connection.isMetered else { return }
                _ = await self.fullFile(for: page)
            }
        }
    }

    /// The full file of a page on this phone: saved, or downloaded now. nil if neither.
    func fullFile(for page: FeedPage) async -> URL? {
        await fullFile(file: page.file)
    }

    func fullFile(file: FeedFile) async -> URL? {
        guard let base else { return nil }
        let url = try? await assets.fullFile(base: base, file: file, limit: cacheLimit)
        updateSaved()
        return url
    }

    /// A model, motion or sidecar file: saved, or downloaded now. nil if neither.
    func fullFile(file: FeedModelFile) async -> URL? {
        guard let base else { return nil }
        let url = try? await assets.fullFile(base: base, file: file, limit: cacheLimit)
        updateSaved()
        return url
    }

    // MARK: New

    func isNew(_ item: FeedItem) -> Bool { seen.isNew(item) }

    func newCount(_ kind: ItemKind) -> Int { seen.newCount(in: items, kind: kind) }

    func newCount(_ kinds: Set<ItemKind>) -> Int { seen.newCount(in: items, kinds: kinds) }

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
        pinnedKeys = pinnedFiles.keys()
        pinnedBytes = pinnedFiles.totalBytes()
        savedKeys = fullFiles.keys().union(pinnedKeys)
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
