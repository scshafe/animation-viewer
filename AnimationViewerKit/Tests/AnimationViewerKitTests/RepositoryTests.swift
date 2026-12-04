import XCTest
@testable import AnimationViewerKit

/// A client that answers from a script and records what it was asked.
final class StubClient: FeedClient, @unchecked Sendable {
    enum Answer { case response(FeedResponse), unreachable }
    private let lock = NSLock()
    private var answers: [Answer]
    private(set) var requests: [(url: URL, ifNoneMatch: String?)] = []

    init(_ answers: [Answer]) { self.answers = answers }

    func get(_ url: URL, ifNoneMatch: String?) async throws -> FeedResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append((url, ifNoneMatch))
        switch answers.removeFirst() {
        case .response(let response): return response
        case .unreachable: throw FeedUnreachable()
        }
    }
}

final class MemoryStore: IndexStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: StoredIndex?
    func load(base: URL) -> StoredIndex? {
        lock.lock(); defer { lock.unlock() }
        return stored?.base == base.absoluteString ? stored : nil
    }
    func save(_ stored: StoredIndex) { lock.lock(); self.stored = stored; lock.unlock() }
    func clear() { lock.lock(); stored = nil; lock.unlock() }
}

final class RepositoryTests: XCTestCase {
    private let base = URL(string: "https://feed.example/")!
    private let good = Data("""
    {"version": 1, "generated": "2026-12-04T10:00:00Z", "items": [
      {"id": "a", "kind": "sheet", "title": "A", "created": "2026-12-03T18:20:00Z", "revision": 1,
       "file": {"path": "catalogue/a.png", "type": "image/png", "bytes": 10, "width": 4, "height": 3},
       "thumb": {"path": "thumbs/a-r1.jpg", "width": 4, "height": 3}}]}
    """.utf8)

    private func repository(_ answers: [StubClient.Answer], store: MemoryStore = MemoryStore(),
                            now: Date = Date(timeIntervalSince1970: 1_000))
        -> (FeedRepository, StubClient, MemoryStore) {
        let client = StubClient(answers)
        return (FeedRepository(client: client, store: store, now: { now }), client, store)
    }

    func testFirstFetchSavesTheIndex() async {
        let (repo, client, store) = repository([.response(FeedResponse(status: 200, data: good, etag: "\"v1\""))])
        let snapshot = await repo.refresh(base: base)
        XCTAssertEqual(snapshot.state, .upToDate)
        XCTAssertEqual(snapshot.index?.items.count, 1)
        XCTAssertEqual(snapshot.asOf, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(client.requests.map { $0.url.absoluteString }, ["https://feed.example/index.json"])
        XCTAssertNil(client.requests[0].ifNoneMatch)
        XCTAssertEqual(store.load(base: base)?.etag, "\"v1\"")
    }

    func testNotModifiedKeepsTheStoredIndexAndRefreshesTheTime() async {
        let store = MemoryStore()
        store.save(StoredIndex(base: base.absoluteString, data: good, etag: "\"v1\"",
                               fetchedAt: Date(timeIntervalSince1970: 1)))
        let (repo, client, _) = repository([.response(FeedResponse(status: 304))], store: store)
        let snapshot = await repo.refresh(base: base)
        XCTAssertEqual(client.requests[0].ifNoneMatch, "\"v1\"")
        XCTAssertEqual(snapshot.state, .upToDate)
        XCTAssertEqual(snapshot.index?.items.count, 1)
        XCTAssertEqual(snapshot.asOf, Date(timeIntervalSince1970: 1_000))
    }

    func testUnreachableShowsWhatIsSaved() async {
        let store = MemoryStore()
        store.save(StoredIndex(base: base.absoluteString, data: good, etag: nil,
                               fetchedAt: Date(timeIntervalSince1970: 1)))
        let (repo, _, _) = repository([.unreachable], store: store)
        let snapshot = await repo.refresh(base: base)
        XCTAssertEqual(snapshot.state, .unreachable)
        XCTAssertEqual(snapshot.index?.items.count, 1)
        XCTAssertEqual(snapshot.asOf, Date(timeIntervalSince1970: 1))
    }

    func testUnreachableWithNothingSavedIsEmptyAndSaysSo() async {
        let (repo, _, _) = repository([.unreachable])
        let snapshot = await repo.refresh(base: base)
        XCTAssertNil(snapshot.index)
        XCTAssertEqual(snapshot.state, .unreachable)
        XCTAssertTrue(snapshot.state.banner(asOf: snapshot.asOf)?.contains("Nothing is saved") == true)
    }

    func testBadAnswersKeepTheLastGoodIndex() async {
        let cases: [(FeedResponse, FeedProblem)] = [
            (FeedResponse(status: 503), .badStatus(503)),
            (FeedResponse(status: 200, data: Data("{".utf8)), .malformed),
            (FeedResponse(status: 200, data: Data(#"{"version": 9, "generated": "x", "items": []}"#.utf8)),
             .unsupportedVersion(9)),
        ]
        for (response, problem) in cases {
            let store = MemoryStore()
            store.save(StoredIndex(base: base.absoluteString, data: good, etag: "\"v1\"",
                                   fetchedAt: Date(timeIntervalSince1970: 1)))
            let (repo, _, saved) = repository([.response(response)], store: store)
            let snapshot = await repo.refresh(base: base)
            XCTAssertEqual(snapshot.state, .problem(problem))
            XCTAssertEqual(snapshot.index?.items.count, 1, "the last good index stays on screen")
            XCTAssertEqual(saved.load(base: base)?.data, good, "a bad answer is never saved")
        }
    }

    func testAnotherAddressDoesNotShowTheOldIndex() async {
        let store = MemoryStore()
        store.save(StoredIndex(base: "https://other.example/", data: good, etag: nil,
                               fetchedAt: Date(timeIntervalSince1970: 1)))
        let (repo, _, _) = repository([.unreachable], store: store)
        let snapshot = await repo.refresh(base: base)
        XCTAssertNil(snapshot.index)
    }

    func testCachedNeedsNoNetwork() async {
        let store = MemoryStore()
        store.save(StoredIndex(base: base.absoluteString, data: good, etag: nil,
                               fetchedAt: Date(timeIntervalSince1970: 5)))
        let (repo, client, _) = repository([], store: store)
        let snapshot = await repo.cached(base: base)
        XCTAssertEqual(snapshot.index?.items.count, 1)
        XCTAssertTrue(client.requests.isEmpty)
    }
}

final class AssetsAndLibraryTests: XCTestCase {
    func testFileIndexStoreRoundTripsAndChecksTheAddress() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileIndexStore(directory: dir)
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        let entry = StoredIndex(base: base.absoluteString, data: Data("{}".utf8), etag: "\"e\"",
                                fetchedAt: Date(timeIntervalSince1970: 100))
        XCTAssertNil(store.load(base: base))
        store.save(entry)
        XCTAssertEqual(store.load(base: base), entry)
        XCTAssertNil(store.load(base: try XCTUnwrap(URL(string: "https://elsewhere.example/"))))
        store.clear()
        XCTAssertNil(store.load(base: base))
    }

    func testFileCacheKeysBecomeFlatFiles() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = FileCache(directory: dir)
        XCTAssertNil(cache.data(forKey: "thumbs/a-r1.jpg"))
        cache.store(Data([1, 2, 3]), forKey: "thumbs/a-r1.jpg")
        XCTAssertEqual(cache.data(forKey: "thumbs/a-r1.jpg"), Data([1, 2, 3]))
        XCTAssertNil(cache.data(forKey: "thumbs/b-r1.jpg"))
        cache.removeAll()
        XCTAssertNil(cache.data(forKey: "thumbs/a-r1.jpg"))
    }

    func testThumbnailsComeFromTheCacheAfterTheFirstFetch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let client = StubClient([.response(FeedResponse(status: 200, data: Data([9, 9])))])
        let assets = FeedAssets(client: client, thumbnails: FileCache(directory: dir),
                            files: FullFileCache(directory: dir.appendingPathComponent("full")))
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        let first = try await assets.thumbnail(base: base, path: "thumbs/a-r1.jpg")
        let second = try await assets.thumbnail(base: base, path: "thumbs/a-r1.jpg")
        XCTAssertEqual(first, Data([9, 9]))
        XCTAssertEqual(second, first)
        XCTAssertEqual(client.requests.count, 1)
    }

    func testAddressParsing() {
        XCTAssertEqual(FeedAddress.parse("  feed.example/library ")?.absoluteString, "https://feed.example/library")
        XCTAssertEqual(FeedAddress.parse("http://feed.example:8080")?.absoluteString, "http://feed.example:8080")
        for bad in ["", "   ", "ftp://feed.example", "https://", "https://feed.example/?x=1", "https://feed.example/#a"] {
            XCTAssertNil(FeedAddress.parse(bad), bad)
        }
    }

    private func item(_ id: String, _ kind: ItemKind, subject: String?, day: Int) -> FeedItem {
        FeedItem(
            id: id, kind: kind, title: id, subject: subject,
            created: Date(timeIntervalSince1970: Double(day) * 86_400), revision: 1,
            file: FeedFile(path: "f/\(id)", type: "image/png", bytes: 1, width: 1, height: 1),
            thumb: FeedThumb(path: "t/\(id)", width: 1, height: 1))
    }

    func testSectionsAreBySubjectNewestFirstWithUngroupedLast() {
        let items = [
            item("a1", .sheet, subject: "Alpha", day: 1),
            item("a2", .sheet, subject: "Alpha", day: 5),
            item("b1", .sheet, subject: "Beta", day: 9),
            item("u1", .sheet, subject: nil, day: 20),
            item("s1", .shot, subject: "Alpha", day: 30),
        ]
        let sections = Library.sections(items, kind: .sheet)
        XCTAssertEqual(sections.map(\.title), ["Beta", "Alpha", "Ungrouped"])
        XCTAssertEqual(sections[1].items.map(\.id), ["a2", "a1"])
        XCTAssertEqual(Library.sections(items, kind: .shot).map(\.title), ["Alpha"])
    }

    func testBannersSayWhatToDo() {
        let date = Date(timeIntervalSince1970: 0)
        XCTAssertNil(FeedState.upToDate.banner(asOf: date))
        XCTAssertTrue(FeedState.unreachable.banner(asOf: date)?.contains("tailnet") == true)
        XCTAssertTrue(FeedState.problem(.badStatus(503)).banner(asOf: nil)?.contains("503") == true)
        XCTAssertTrue(FeedState.problem(.unsupportedVersion(2)).banner(asOf: nil)?.contains("Update the app") == true)
        XCTAssertTrue(FeedState.notConfigured.banner(asOf: nil)?.contains("Settings") == true)
    }
}
