import XCTest
@testable import AnimationViewerKit

final class PrefetchTests: XCTestCase {
    private func item(_ id: String, bytes: Int64, day: Int) -> FeedItem {
        FeedItem(
            id: id, kind: .sheet, title: id, created: Date(timeIntervalSince1970: Double(day) * 86_400),
            revision: 1, file: FeedFile(path: "f/\(id)", type: "image/png", bytes: bytes, width: 1, height: 1),
            thumb: FeedThumb(path: "t/\(id)", width: 1, height: 1))
    }

    func testNewestFirstWithinTheRoomLeft() {
        let items = [item("old", bytes: 40, day: 1), item("mid", bytes: 40, day: 2),
                     item("new", bytes: 40, day: 3), item("seen", bytes: 1, day: 4)]
        let plan = PrefetchPlanner.plan(
            items: items, isNew: { $0.id != "seen" }, isSaved: { _ in false }, limit: 100, used: 10)
        XCTAssertEqual(plan.map(\.id), ["new", "mid"], "90 bytes of room fit two of the three")
    }

    func testSkipsWhatIsSavedAndWhatDoesNotFit() {
        let items = [item("saved", bytes: 10, day: 3), item("huge", bytes: 500, day: 2), item("small", bytes: 10, day: 1)]
        let plan = PrefetchPlanner.plan(
            items: items, isNew: { _ in true }, isSaved: { $0.id == "saved" }, limit: 100, used: 0)
        XCTAssertEqual(plan.map(\.id), ["small"])
    }

    func testNothingWhenFullAndAtMostMaxItems() {
        let items = (0..<5).map { item("i\($0)", bytes: 1, day: $0) }
        XCTAssertEqual(PrefetchPlanner.plan(items: items, isNew: { _ in true }, isSaved: { _ in false },
                                            limit: 100, used: 100), [])
        XCTAssertEqual(PrefetchPlanner.plan(items: items, isNew: { _ in true }, isSaved: { _ in false },
                                            limit: 100, used: 0, maxItems: 2).count, 2)
    }
}
