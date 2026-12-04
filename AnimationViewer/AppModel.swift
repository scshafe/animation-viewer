import AnimationViewerKit
import Foundation
import Observation

/// The app's one model: the feed address, the last snapshot of the index and
/// the loaders. The logic is in AnimationViewerKit; this holds it for views.
@MainActor
@Observable
final class AppModel {
    private static let addressKey = "feedAddress"

    private(set) var base: URL?
    private(set) var snapshot: FeedSnapshot = .empty
    private(set) var isRefreshing = false

    private let repository: FeedRepository
    private let thumbnailCache: FileCache
    let assets: FeedAssets
    private let defaults = UserDefaults.standard

    init() {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("feed", isDirectory: true)
        let client = URLSessionFeedClient()
        let thumbs = FileCache(directory: root.appendingPathComponent("thumbs", isDirectory: true))
        thumbnailCache = thumbs
        repository = FeedRepository(client: client, store: FileIndexStore(directory: root.appendingPathComponent("index", isDirectory: true)))
        assets = FeedAssets(client: client, thumbnails: thumbs)
        base = defaults.string(forKey: Self.addressKey).flatMap(FeedAddress.parse)
    }

    var items: [FeedItem] { snapshot.index?.items ?? [] }
    var addressText: String { base?.absoluteString ?? "" }

    /// Shows what is on the phone at once, then asks the feed.
    func start() async {
        guard let base else { return }
        snapshot = await repository.cached(base: base)
        await refresh()
    }

    func refresh() async {
        guard let base, !isRefreshing else { return }
        isRefreshing = true
        snapshot = await repository.refresh(base: base)
        isRefreshing = false
    }

    /// Saves a new feed address; false if the text is not one.
    func setAddress(_ text: String) async -> Bool {
        guard let url = FeedAddress.parse(text) else { return false }
        if url != base {
            await clearCache()
            base = url
            defaults.set(url.absoluteString, forKey: Self.addressKey)
            snapshot = FeedSnapshot(index: nil, asOf: nil, state: .upToDate)
            await refresh()
        }
        return true
    }

    func clearCache() async {
        await repository.clear()
        thumbnailCache.removeAll()
    }

    var banner: String? {
        base == nil ? FeedState.notConfigured.banner(asOf: nil) : snapshot.state.banner(asOf: snapshot.asOf)
    }
}
