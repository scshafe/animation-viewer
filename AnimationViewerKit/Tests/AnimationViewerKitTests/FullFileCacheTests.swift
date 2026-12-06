import XCTest
@testable import AnimationViewerKit

final class FullFileCacheTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: Double = 1_000
        func tick() -> Date {
            lock.lock(); defer { lock.unlock() }
            seconds += 10
            return Date(timeIntervalSince1970: seconds)
        }
    }

    private func makeCache() -> (FullFileCache, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let clock = Clock()
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (FullFileCache(directory: dir, now: { clock.tick() }), dir)
    }

    private func bytes(_ count: Int) -> Data { Data(repeating: 7, count: count) }

    func testStoresAndFindsByFeedPath() throws {
        let (cache, _) = makeCache()
        XCTAssertNil(cache.url(forKey: "catalogue/a.png"))
        XCTAssertFalse(cache.contains("catalogue/a.png"))
        let url = try cache.store(bytes(10), forKey: "catalogue/a.png")
        XCTAssertEqual(try Data(contentsOf: url).count, 10)
        XCTAssertEqual(cache.url(forKey: "catalogue/a.png"), url)
        XCTAssertEqual(cache.keys(), ["catalogue/a.png"])
        XCTAssertEqual(cache.totalBytes(), 10)
    }

    func testEvictsLeastRecentlyUsedFirst() throws {
        let (cache, _) = makeCache()
        _ = try cache.store(bytes(10), forKey: "a")
        _ = try cache.store(bytes(10), forKey: "b")
        _ = try cache.store(bytes(10), forKey: "c")
        _ = cache.url(forKey: "a")  // a is now the most recently used
        XCTAssertEqual(cache.evict(toLimit: 20), 1)
        XCTAssertEqual(cache.keys(), ["a", "c"], "b was the least recently used")
        XCTAssertEqual(cache.evict(toLimit: 20), 0)
    }

    func testTheFileJustOpenedIsNeverEvicted() throws {
        let (cache, _) = makeCache()
        _ = try cache.store(bytes(50), forKey: "old")
        _ = try cache.store(bytes(50), forKey: "new")
        _ = cache.url(forKey: "old")
        cache.evict(toLimit: 10, keeping: "old")
        XCTAssertEqual(cache.keys(), ["old"])
    }

    func testRemoveAll() throws {
        let (cache, _) = makeCache()
        _ = try cache.store(bytes(5), forKey: "a")
        cache.removeAll()
        XCTAssertEqual(cache.keys(), [])
        XCTAssertEqual(cache.totalBytes(), 0)
    }

    func testFullFileIsDownloadedOnceThenOpensOffline() async throws {
        let (files, dir) = makeCache()
        let client = StubClient([.response(FeedResponse(status: 200, data: bytes(8))), .unreachable])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir.appendingPathComponent("t")),
                                files: files)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        let first = try await assets.fullFile(base: base, path: "catalogue/a.png", limit: 100)
        let second = try await assets.fullFile(base: base, path: "catalogue/a.png", limit: 100)
        XCTAssertEqual(first, second)
        XCTAssertEqual(client.requests.count, 1, "the second open needs no network")
    }

    func testAFailedDownloadSavesNothing() async throws {
        let (files, dir) = makeCache()
        let client = StubClient([.unreachable])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir.appendingPathComponent("t")),
                                files: files)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        do {
            _ = try await assets.fullFile(base: base, path: "catalogue/a.png", limit: 100)
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error is FeedUnreachable)
        }
        XCTAssertEqual(files.keys(), [])
    }

    func testDownloadsTrimTheCacheToTheLimit() async throws {
        let (files, dir) = makeCache()
        let client = StubClient([.response(FeedResponse(status: 200, data: bytes(60))),
                                 .response(FeedResponse(status: 200, data: bytes(60)))])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir.appendingPathComponent("t")),
                                files: files)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        _ = try await assets.fullFile(base: base, path: "a", limit: 100)
        _ = try await assets.fullFile(base: base, path: "b", limit: 100)
        XCTAssertEqual(files.keys(), ["b"])
    }

    func testTheChoicesIncludeTheStandardLimit() {
        XCTAssertTrue(CacheLimit.choices.contains(CacheLimit.standard))
        XCTAssertEqual(CacheLimit.choices, CacheLimit.choices.sorted())
    }

    func testAdoptMovesAFileBetweenCaches() throws {
        let (cache, dir) = makeCache()
        let other = FullFileCache(directory: dir.appendingPathComponent("other"))
        let source = try cache.store(bytes(6), forKey: "catalogue/a.png")
        let moved = try other.adopt(source, forKey: "catalogue/a.png")
        XCTAssertEqual(try Data(contentsOf: moved), bytes(6))
        XCTAssertFalse(cache.contains("catalogue/a.png"))
        XCTAssertEqual(other.keys(), ["catalogue/a.png"])
    }

    func testAPinnedFileOpensAndIsNotEvicted() async throws {
        let (files, dir) = makeCache()
        let pinned = FullFileCache(directory: dir.appendingPathComponent("pinned"))
        _ = try pinned.store(bytes(500), forKey: "kept")
        let client = StubClient([.response(FeedResponse(status: 200, data: bytes(60)))])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir.appendingPathComponent("t")),
                                files: files, pinned: pinned)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        let url = try await assets.fullFile(base: base, path: "kept", limit: 100)
        XCTAssertEqual(try Data(contentsOf: url).count, 500)
        XCTAssertTrue(client.requests.isEmpty, "a pinned file needs no network")
        _ = try await assets.fullFile(base: base, path: "other", limit: 100)
        XCTAssertEqual(pinned.keys(), ["kept"], "the limit applies to the cache, not to pinned files")
    }

    func testAReRenderedFileIsFetchedAgainBecauseItsVersionChanged() async throws {
        let (files, dir) = makeCache()
        let client = StubClient([.response(FeedResponse(status: 200, data: Data([1]))),
                                 .response(FeedResponse(status: 200, data: Data([2])))])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir.appendingPathComponent("t")),
                                files: files)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        func file(_ version: String) -> FeedFile {
            FeedFile(path: "catalogue/a/p.png", type: "image/png", bytes: 1, width: 1, height: 1, version: version)
        }
        let first = try await assets.fullFile(base: base, file: file("v1"), limit: 100)
        let again = try await assets.fullFile(base: base, file: file("v1"), limit: 100)
        let rerendered = try await assets.fullFile(base: base, file: file("v2"), limit: 100)
        XCTAssertEqual(first, again)
        XCTAssertEqual(client.requests.count, 2, "same version: saved copy; new version: fetched again")
        XCTAssertEqual(try Data(contentsOf: rerendered), Data([2]))
        XCTAssertEqual(client.requests.map { $0.url.absoluteString },
                       ["https://feed.example/catalogue/a/p.png", "https://feed.example/catalogue/a/p.png"],
                       "the request is for the plain path; the version only names the saved copy")
    }

    func testSavedCopyKeepsThePlayableEnding() throws {
        let (cache, _) = makeCache()
        let clip = try cache.store(bytes(10), forKey: "shots/a.mp4@abc123")
        XCTAssertEqual(clip.pathExtension, "mp4")
        let model = try cache.store(bytes(10), forKey: "models/b.USDZ@9")
        XCTAssertEqual(model.pathExtension, "usdz")
        XCTAssertEqual(try cache.store(bytes(1), forKey: "x/noending").pathExtension, "")
        XCTAssertEqual(cache.keys(), ["shots/a.mp4@abc123", "models/b.USDZ@9", "x/noending"])
        XCTAssertTrue(cache.contains("shots/a.mp4@abc123"))
    }

    func testOldNamesWithoutEndingAreRenamedOnFirstUse() throws {
        let (cache, dir) = makeCache()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent("shots%2Fa%2Emp4%40abc123")
        try bytes(5).write(to: old)
        XCTAssertEqual(cache.keys(), ["shots/a.mp4@abc123"])
        let url = try XCTUnwrap(cache.url(forKey: "shots/a.mp4@abc123"))
        XCTAssertEqual(url.pathExtension, "mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(try Data(contentsOf: url).count, 5)
        XCTAssertEqual(cache.totalBytes(), 5)
    }
}
