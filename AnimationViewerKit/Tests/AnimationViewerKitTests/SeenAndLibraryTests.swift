import XCTest
@testable import AnimationViewerKit

final class SeenAndLibraryTests: XCTestCase {
    private func item(_ id: String, _ kind: ItemKind = .sheet, subject: String? = nil, tags: [String] = [],
                      title: String? = nil, day: Int = 1, hour: Int = 0, revision: Int = 1) -> FeedItem {
        TestItems.item(id, kind, subject: subject, tags: tags, title: title, day: day, hour: hour,
                       revision: revision)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: new

    func testNothingIsNewBeforeTheFirstIndexIsSeen() {
        XCTAssertFalse(SeenTracker().isNew(item("a")))
    }

    func testTheFirstIndexIsTheBaseline() {
        var tracker = SeenTracker()
        let items = [item("a"), item("b", revision: 3)]
        XCTAssertTrue(tracker.baseline(with: items))
        XCTAssertEqual(tracker.newCount(in: items), 0)
        XCTAssertFalse(tracker.baseline(with: items + [item("c")]), "only the first index is a baseline")
        XCTAssertTrue(tracker.isNew(item("c")))
    }

    func testANewRevisionIsNewAgain() {
        var tracker = SeenTracker()
        tracker.baseline(with: [item("a")])
        XCTAssertFalse(tracker.isNew(item("a", revision: 1)))
        XCTAssertTrue(tracker.isNew(item("a", revision: 2)))
        XCTAssertTrue(tracker.markSeen(item("a", revision: 2)))
        XCTAssertFalse(tracker.isNew(item("a", revision: 2)))
        XCTAssertFalse(tracker.markSeen(item("a", revision: 2)), "already seen: nothing to save")
        XCTAssertFalse(tracker.markSeen(item("a", revision: 1)), "an older revision never lowers it")
    }

    func testMarkAllSeenAndCountsByKind() {
        var tracker = SeenTracker(baselined: true)
        let items = [item("a"), item("b"), item("s", .shot)]
        XCTAssertEqual(tracker.newCount(in: items), 3)
        XCTAssertEqual(tracker.newCount(in: items, kind: .shot), 1)
        tracker.markAllSeen(items)
        XCTAssertEqual(tracker.newCount(in: items), 0)
    }

    func testTrackerSurvivesTheFile() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileSeenStore(url: dir.appendingPathComponent("sub/seen.json"))
        XCTAssertEqual(store.load(), SeenTracker())
        var tracker = SeenTracker()
        tracker.baseline(with: [item("a", revision: 2)])
        store.save(tracker)
        XCTAssertEqual(store.load(), tracker)
    }

    // MARK: browsing

    func testFiltersCombine() {
        let items = [
            item("walk", .shot, subject: "Alpha", tags: ["walk"], title: "Walk cycle"),
            item("run", .shot, subject: "Alpha", tags: ["run"], title: "Run cycle"),
            item("face", .sheet, subject: "Beta", tags: ["expression"], title: "Face sheet"),
        ]
        func ids(_ query: LibraryQuery, _ isNew: @escaping (FeedItem) -> Bool = { _ in false }) -> [String] {
            Library.sections(items, kind: .shot, query: query, isNew: isNew).flatMap(\.items).map(\.id).sorted()
        }
        XCTAssertEqual(ids(LibraryQuery()), ["run", "walk"])
        XCTAssertEqual(ids(LibraryQuery(tag: "walk")), ["walk"])
        XCTAssertEqual(ids(LibraryQuery(search: "CYCLE")), ["run", "walk"])
        XCTAssertEqual(ids(LibraryQuery(search: "alpha run")), ["run"], "every word must match")
        XCTAssertEqual(ids(LibraryQuery(search: "face")), [], "other kinds are not searched")
        XCTAssertEqual(ids(LibraryQuery(onlyNew: true)) { $0.id == "run" }, ["run"])
        XCTAssertTrue(LibraryQuery(onlyNew: true).isFiltering)
        XCTAssertFalse(LibraryQuery(grouping: .date).isFiltering)
    }

    func testTagsOfOneKindAreSortedAndUnique() {
        let items = [item("a", tags: ["walk", "run"]), item("b", tags: ["run"]), item("s", .shot, tags: ["zzz"])]
        XCTAssertEqual(Library.tags(items, kind: .sheet), ["run", "walk"])
    }

    func testGroupingByDateMakesOneSectionPerDayNewestFirst() {
        let items = [
            item("a", day: 10, hour: 23), item("b", day: 10, hour: 1), item("c", day: 8), item("d", day: 9, hour: 12),
        ]
        let sections = Library.sections(items, kind: .sheet, query: LibraryQuery(grouping: .date), calendar: utc)
        XCTAssertEqual(sections.map { $0.items.map(\.id) }, [["a", "b"], ["d"], ["c"]])
        XCTAssertEqual(Set(sections.map(\.id)).count, 3)
    }

    func testGroupingBySubjectStillPutsUngroupedLast() {
        let items = [item("a", subject: "Alpha", day: 1), item("u", day: 9), item("b", subject: "Beta", day: 5)]
        XCTAssertEqual(Library.sections(items, kind: .sheet).map(\.title), ["Beta", "Alpha", "Ungrouped"])
    }

    func testTheModelsHomeListsModelItemsAndSheetsAndCanShowOnlyThoseWithAModel() {
        let withModel = FeedItem(id: "m", kind: .model, title: "m", created: Date(timeIntervalSince1970: 200_000), revision: 1,
                                 thumb: nil, pages: [], models: [FeedModel(id: "x", title: "x", file: FeedModelFile(path: "a.usdz", type: "t", bytes: 1))])
        let empty = FeedItem(id: "e", kind: .model, title: "e", created: Date(timeIntervalSince1970: 100_000), revision: 1,
                             thumb: nil, pages: [])
        let items = [withModel, empty, TestItems.item("sheet", .sheet), TestItems.item("shot", .shot)]
        let all = Library.sections(items, kinds: [.model, .sheet]).flatMap(\.items).map(\.id).sorted()
        XCTAssertEqual(all, ["e", "m", "sheet"])
        var query = LibraryQuery()
        query.onlyWithModel = true
        XCTAssertTrue(query.isFiltering)
        XCTAssertEqual(Library.sections(items, kinds: [.model, .sheet], query: query).flatMap(\.items).map(\.id), ["m"])
        XCTAssertEqual(Library.sections(items, kinds: [.model, .sheet], query: LibraryQuery(search: "x")).flatMap(\.items).map(\.id), ["m"],
                       "a model's title is searched")
    }
}
