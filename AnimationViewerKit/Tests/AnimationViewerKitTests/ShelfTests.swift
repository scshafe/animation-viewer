import XCTest
@testable import AnimationViewerKit

final class ShelfTests: XCTestCase {
    func testShelvesAreCatalogueThenShots() {
        XCTAssertEqual(Shelf.allCases.map(\.title), ["Catalogue", "Shots"])
    }
}
