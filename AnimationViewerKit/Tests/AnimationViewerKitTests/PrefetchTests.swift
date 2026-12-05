import XCTest
@testable import AnimationViewerKit

final class PrefetchTests: XCTestCase {
    private func item(_ id: String, day: Int, pages: [(String, Int64)]) -> FeedItem {
        TestItems.item(id, day: day, pages: pages.map { TestItems.page($0.0, bytes: $0.1, day: day) })
    }

    func testNewestItemsFirstWithinTheRoomLeft() {
        let items = [item("old", day: 1, pages: [("o1", 40)]), item("mid", day: 2, pages: [("m1", 40)]),
                     item("new", day: 3, pages: [("n1", 40)]), item("seen", day: 4, pages: [("s1", 1)])]
        let plan = PrefetchPlanner.plan(
            items: items, isNew: { $0.id != "seen" }, isSaved: { _ in false }, limit: 100, used: 10)
        XCTAssertEqual(plan.map(\.id), ["n1", "m1"], "90 bytes of room fit two of the three")
    }

    func testTakesAFoldersPagesInOrderAndSkipsWhatIsSavedOrTooBig() {
        let items = [item("sheet", day: 3, pages: [("a", 10), ("b", 500), ("c", 10), ("d", 10)])]
        let plan = PrefetchPlanner.plan(
            items: items, isNew: { _ in true }, isSaved: { $0.id == "c" }, limit: 100, used: 0)
        XCTAssertEqual(plan.map(\.id), ["a", "d"])
    }

    func testNothingWhenFullAndAtMostMaxFiles() {
        let many = [item("i", day: 1, pages: (0..<5).map { ("p\($0)", 1) })]
        XCTAssertEqual(PrefetchPlanner.plan(items: many, isNew: { _ in true }, isSaved: { _ in false },
                                            limit: 100, used: 100), [])
        XCTAssertEqual(PrefetchPlanner.plan(items: many, isNew: { _ in true }, isSaved: { _ in false },
                                            limit: 100, used: 0, maxFiles: 2).count, 2)
    }
}
