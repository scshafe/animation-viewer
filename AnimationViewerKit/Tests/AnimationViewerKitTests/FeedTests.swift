import XCTest
@testable import AnimationViewerKit

final class FeedTests: XCTestCase {
    /// An index in the contract's shape with invented names (design 2.3).
    private let sample = """
    {
      "version": 1,
      "generated": "2026-12-04T10:00:00Z",
      "future_field": true,
      "items": [
        {
          "id": "aaa", "kind": "sheet", "title": "Expressions", "subject": "Example Character",
          "tags": ["expression"], "created": "2026-12-03T18:20:00Z", "revision": 2,
          "file": {"path": "catalogue/x-r2.png", "type": "image/png", "bytes": 5321876,
                   "width": 4096, "height": 3072},
          "thumb": {"path": "thumbs/aaa-r2.jpg", "width": 480, "height": 360},
          "clip": null, "captions": null,
          "previous": [
            {"revision": 1, "created": "2026-12-02T09:00:00Z",
             "file": {"path": "catalogue/x-r1.png", "type": "image/png", "bytes": 4980112,
                      "width": 4096, "height": 3072},
             "thumb": {"path": "thumbs/aaa-r1.jpg", "width": 480, "height": 360}}
          ]
        },
        {
          "id": "bbb", "kind": "shot", "title": "Walk", "created": "2026-12-04T08:00:00.500Z",
          "revision": 1,
          "file": {"path": "shots/w.mp4", "type": "video/mp4", "bytes": 1840022,
                   "width": 1280, "height": 720},
          "thumb": {"path": "thumbs/bbb-r1.jpg", "width": 480, "height": 270},
          "clip": {"duration": 4.0, "fps": 24}
        },
        {"id": "ccc", "kind": "hologram", "title": "From the future"}
      ]
    }
    """

    func testDecodesTheContractShape() throws {
        let index = try FeedIndex.decode(Data(sample.utf8))
        XCTAssertEqual(index.version, 1)
        XCTAssertEqual(index.items.map(\.id), ["aaa", "bbb"], "unknown kinds are skipped")
        let sheet = index.items[0]
        XCTAssertEqual(sheet.kind, .sheet)
        XCTAssertEqual(sheet.subject, "Example Character")
        XCTAssertEqual(sheet.tags, ["expression"])
        XCTAssertEqual(sheet.file.width, 4096)
        XCTAssertEqual(sheet.previous.map(\.revision), [1])
        XCTAssertNil(sheet.clip)
        let shot = index.items[1]
        XCTAssertNil(shot.subject)
        XCTAssertEqual(shot.tags, [])
        XCTAssertEqual(shot.previous, [])
        XCTAssertEqual(shot.clip, ClipInfo(duration: 4.0, fps: 24))
        XCTAssertGreaterThan(shot.created, sheet.created)
    }

    func testDatesParseWithAndWithoutFractionalSeconds() {
        let plain = FeedIndex.parseDate("2026-12-04T08:00:00Z")
        let fractional = FeedIndex.parseDate("2026-12-04T08:00:00.500Z")
        XCTAssertNotNil(plain)
        XCTAssertEqual(fractional?.timeIntervalSince(plain!) ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(FeedIndex.parseDate("yesterday"))
    }

    func testUnknownVersionIsRefused() {
        let data = Data(#"{"version": 2, "generated": "2026-12-04T10:00:00Z", "items": "new shape"}"#.utf8)
        XCTAssertThrowsError(try FeedIndex.decode(data)) {
            XCTAssertEqual($0 as? FeedError, .unsupportedVersion(2))
        }
    }

    func testGarbageIsMalformed() {
        for text in ["", "not json", #"{"version": 1, "items": [}"#, #"{"version": 1}"#] {
            XCTAssertThrowsError(try FeedIndex.decode(Data(text.utf8)), text) {
                XCTAssertEqual($0 as? FeedError, .malformed)
            }
        }
    }

    func testAKnownKindMissingAFieldIsMalformed() {
        let data = Data(#"{"version": 1, "generated": "2026-12-04T10:00:00Z", "items": [{"id": "a", "kind": "sheet"}]}"#.utf8)
        XCTAssertThrowsError(try FeedIndex.decode(data)) {
            XCTAssertEqual($0 as? FeedError, .malformed)
        }
    }

    func testPathsBecomeURLsUnderTheBase() throws {
        let base = try XCTUnwrap(URL(string: "https://feed.example/library"))
        XCTAssertEqual(FeedPath.url(base: base, path: "thumbs/a-r1.jpg")?.absoluteString,
                       "https://feed.example/library/thumbs/a-r1.jpg")
        XCTAssertEqual(FeedPath.url(base: base, path: "catalogue/two words.png")?.absoluteString,
                       "https://feed.example/library/catalogue/two%20words.png")
        XCTAssertEqual(FeedPath.url(base: base, path: "a/b?c#d.png")?.absoluteString,
                       "https://feed.example/library/a/b%3Fc%23d.png")
    }

    func testBadPathsGetNoURL() throws {
        let base = try XCTUnwrap(URL(string: "https://feed.example/"))
        for path in ["", "/etc/x", "../x", "a/../x", "a//b", "a/./b", #"a\b"#, "http://other/x", "a/"] {
            XCTAssertNil(FeedPath.url(base: base, path: path), path)
        }
    }

    func testRevisionsAreNewestFirstAndCompareOpensOnThePreviousOne() throws {
        let index = try FeedIndex.decode(Data(sample.utf8))
        let sheet = index.items[0]
        XCTAssertEqual(sheet.revisions.map(\.revision), [2, 1])
        let pair = try XCTUnwrap(sheet.defaultComparison)
        XCTAssertEqual(pair.before.revision, 1)
        XCTAssertEqual(pair.after.revision, 2)
        XCTAssertEqual(pair.after.file, sheet.file)
        XCTAssertNil(index.items[1].defaultComparison, "a first render has nothing to compare with")
        XCTAssertEqual(index.items[1].revisions.map(\.revision), [1])
    }
}
