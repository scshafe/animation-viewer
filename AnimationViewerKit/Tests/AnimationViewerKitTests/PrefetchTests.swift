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

    private func modelItem(_ id: String, day: Int, bytes: [Int64]) -> FeedItem {
        let models = bytes.enumerated().map { index, size in
            FeedModel(id: "\(id)-\(index)", title: "m", file: FeedModelFile(path: "m/\(id)-\(index).usdz", type: "model/vnd.usdz+zip", bytes: size, version: "v"),
                      motions: [FeedMotion(id: "w", title: "w", file: FeedModelFile(path: "m/\(id)-\(index)_w.usdz", type: "x", bytes: 1))])
        }
        return FeedItem(id: id, kind: .model, title: id, created: Date(timeIntervalSince1970: Double(day) * 86_400),
                        revision: 1, thumb: nil, pages: [], models: models)
    }

    func testModelPrefetchTakesRestFilesOnlyNewestFirstAndSkipsBigOnes() {
        let items = [modelItem("old", day: 1, bytes: [10]), modelItem("new", day: 3, bytes: [20, 30_000_000]),
                     TestItems.item("sheet")]
        let plan = PrefetchPlanner.planModels(items: items, isNew: { _ in true }, isSaved: { _ in false },
                                              limit: 1_000_000_000, used: 0)
        XCTAssertEqual(plan.map(\.path), ["m/new-0.usdz", "m/old-0.usdz"], "no motions, nothing over 25 MB, no sheets")
    }

    func testModelPrefetchSkipsSavedAndStopsAtTheLimit() {
        let items = [modelItem("a", day: 3, bytes: [20]), modelItem("b", day: 2, bytes: [20]), modelItem("c", day: 1, bytes: [20])]
        let saved: (FeedModelFile) -> Bool = { $0.path == "m/a-0.usdz" }
        let plan = PrefetchPlanner.planModels(items: items, isNew: { _ in true }, isSaved: saved, limit: 30, used: 5)
        XCTAssertEqual(plan.map(\.path), ["m/b-0.usdz"])
    }
}
