import XCTest
@testable import AnimationViewerKit

final class FeedTests: XCTestCase {
    /// An index in the contract's shape (version 2) with invented names.
    private let sample = """
    {
      "version": 2,
      "generated": "2026-12-04T10:00:00Z",
      "future_field": true,
      "items": [
        {
          "id": "aaa", "kind": "sheet", "title": "Example sheet", "created": "2026-12-03T18:20:00Z",
          "revision": 3, "thumb": {"path": "thumbs/aaa-cover.jpg", "width": 480, "height": 480},
          "pages": [
            {"id": "p1", "title": "pose 01", "created": "2026-12-01T00:00:00Z", "revision": 1,
             "file": {"path": "catalogue/e/pose-01.png", "type": "image/png", "bytes": 5321876,
                      "width": 4096, "height": 3072, "version": "9f2c41aa07be"},
             "thumb": {"path": "thumbs/p1.jpg", "width": 480, "height": 360}},
            {"id": "p2", "title": "pose 02", "created": "2026-12-03T18:20:00Z", "revision": 2,
             "file": {"path": "catalogue/e/pose-02.png", "type": "image/png", "bytes": 4000000,
                      "width": 4096, "height": 3072},
             "thumb": {"path": "thumbs/p2.jpg", "width": 480, "height": 360},
             "previous": [
               {"revision": 1, "created": "2026-12-02T09:00:00Z",
                "file": {"path": "catalogue/e/before/pose-02.png", "type": "image/png", "bytes": 3900000,
                         "width": 4096, "height": 3072},
                "thumb": {"path": "thumbs/p2-before.jpg", "width": 480, "height": 360}}
             ]}
          ]
        },
        {
          "id": "bbb", "kind": "shot", "title": "Walk", "created": "2026-12-04T08:00:00.500Z",
          "revision": 1, "thumb": {"path": "thumbs/bbb.jpg", "width": 480, "height": 270},
          "pages": [
            {"id": "c1", "title": "walk", "created": "2026-12-04T08:00:00.500Z", "revision": 1,
             "file": {"path": "shots/w/walk.mp4", "type": "video/mp4", "bytes": 1840022,
                      "width": 1280, "height": 720},
             "thumb": {"path": "thumbs/c1.jpg", "width": 480, "height": 270},
             "clip": {"duration": 4.0, "fps": 24},
             "preview": {"file": {"path": "shots/w/walk_preview.mp4", "type": "video/mp4", "bytes": 90000,
                                  "width": 320, "height": 180}, "clip": {"duration": 4.0, "fps": 24}}}
          ],
          "stills": [
            {"id": "s1", "title": "frame 01", "created": "2026-12-04T08:00:00Z", "revision": 1,
             "file": {"path": "shots/w/frame-01.png", "type": "image/png", "bytes": 100, "width": 4, "height": 3},
             "thumb": {"path": "thumbs/s1.jpg", "width": 4, "height": 3}}
          ]
        },
        {"id": "ccc", "kind": "hologram", "title": "From the future"}
      ]
    }
    """

    func testDecodesTheContractShape() throws {
        let index = try FeedIndex.decode(Data(sample.utf8))
        XCTAssertEqual(index.version, 2)
        XCTAssertEqual(index.items.map(\.id), ["aaa", "bbb"], "unknown kinds are skipped")
        let sheet = index.items[0]
        XCTAssertEqual(sheet.kind, .sheet)
        XCTAssertNil(sheet.subject)
        XCTAssertEqual(sheet.tags, [])
        XCTAssertEqual(sheet.revision, 3)
        XCTAssertEqual(sheet.pages.map(\.title), ["pose 01", "pose 02"])
        XCTAssertEqual(sheet.pages[0].file.width, 4096)
        XCTAssertEqual(sheet.pages[1].previous.map(\.revision), [1])
        XCTAssertEqual(sheet.stills, [])
        XCTAssertFalse(sheet.isSinglePage)
        let shot = index.items[1]
        XCTAssertEqual(shot.pages[0].clip, ClipInfo(duration: 4.0, fps: 24))
        XCTAssertEqual(shot.pages[0].preview?.file.width, 320)
        XCTAssertEqual(shot.stills.map(\.title), ["frame 01"])
        XCTAssertEqual(shot.allPages.count, 2)
        XCTAssertFalse(shot.isSinglePage, "a shot with stills opens its folder")
        XCTAssertGreaterThan(shot.created, sheet.created)
    }

    func testDatesParseWithAndWithoutFractionalSeconds() {
        let plain = FeedIndex.parseDate("2026-12-04T08:00:00Z")
        let fractional = FeedIndex.parseDate("2026-12-04T08:00:00.500Z")
        XCTAssertNotNil(plain)
        XCTAssertEqual(fractional?.timeIntervalSince(plain!) ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(FeedIndex.parseDate("yesterday"))
    }

    func testOtherVersionsAreRefused() {
        for version in [1, 4] {
            let data = Data(#"{"version": \#(version), "generated": "2026-12-04T10:00:00Z", "items": "new shape"}"#.utf8)
            XCTAssertThrowsError(try FeedIndex.decode(data)) {
                XCTAssertEqual($0 as? FeedError, .unsupportedVersion(version))
            }
        }
    }

    func testGarbageIsMalformed() {
        for text in ["", "not json", #"{"version": 2, "items": [}"#, #"{"version": 2}"#] {
            XCTAssertThrowsError(try FeedIndex.decode(Data(text.utf8)), text) {
                XCTAssertEqual($0 as? FeedError, .malformed)
            }
        }
    }

    func testAKnownKindMissingAFieldIsMalformed() {
        let data = Data(#"{"version": 2, "generated": "2026-12-04T10:00:00Z", "items": [{"id": "a", "kind": "sheet"}]}"#.utf8)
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

    func testTheSavedCopyIsFiledUnderPathAndVersion() throws {
        let index = try FeedIndex.decode(Data(sample.utf8))
        let file = index.items[0].pages[0].file
        XCTAssertEqual(file.cacheKey, "catalogue/e/pose-01.png@9f2c41aa07be")
        XCTAssertEqual(index.items[0].pages[1].file.cacheKey, "catalogue/e/pose-02.png", "no version: the path alone")
    }

    func testRevisionsAreNewestFirstAndCompareOpensOnThePreviousOne() throws {
        let index = try FeedIndex.decode(Data(sample.utf8))
        let page = index.items[0].pages[1]
        XCTAssertEqual(page.revisions.map(\.revision), [2, 1])
        let pair = try XCTUnwrap(page.defaultComparison)
        XCTAssertEqual(pair.before.revision, 1)
        XCTAssertEqual(pair.after.revision, 2)
        XCTAssertEqual(pair.after.file, page.file)
        XCTAssertNil(index.items[0].pages[0].defaultComparison, "a first render has nothing to compare with")
    }

    // MARK: Version 3 (models)

    private let modelFeed = #"""
    {"version": 3, "generated": "2026-12-05T10:00:00Z", "items": [
      {"id": "m1", "kind": "model", "title": "Example figure", "created": "2026-12-05T10:00:00Z",
       "revision": 2, "subject": "Example character", "tags": ["character"],
       "thumb": {"path": "thumbs/m1.jpg", "width": 480, "height": 480},
       "look": {"path": "models/e/look.json", "type": "application/json", "bytes": 1800, "version": "5d0e"},
       "models": [
         {"id": "a", "title": "Option A", "revision": 1,
          "file": {"path": "models/e/a.usdz", "type": "model/vnd.usdz+zip", "bytes": 1400000, "version": "9f2c"},
          "view": {"yaw": 30, "pitch": 10},
          "motions": [
            {"id": "walk", "title": "Walk", "duration": 1.0, "fps": 24, "loops": true,
             "file": {"path": "models/e/a_walk.usdz", "type": "model/vnd.usdz+zip", "bytes": 1450000, "version": "1a7b"}},
            {"id": "idle", "title": "Idle",
             "file": {"path": "models/e/a_idle.usdz", "type": "model/vnd.usdz+zip", "bytes": 1450000}}
          ],
          "previous": [{"revision": 1, "created": "2026-12-04T10:00:00Z",
                        "file": {"path": "models/e/before/a.usdz", "type": "model/vnd.usdz+zip", "bytes": 1}}]},
         {"id": "b", "title": "Option B", "revision": 1,
          "thumb": {"path": "thumbs/b.jpg", "width": 480, "height": 480},
          "look": {"path": "models/e/b/look.json", "type": "application/json", "bytes": 10},
          "file": {"path": "models/e/b.usdz", "type": "model/vnd.usdz+zip", "bytes": 1400000}}
       ]},
      {"id": "m2", "kind": "model", "title": "Waiting", "created": "2026-12-05T09:00:00Z",
       "revision": 1, "models": []},
      {"id": "s1", "kind": "sheet", "title": "A sheet", "created": "2026-12-03T18:20:00Z", "revision": 1,
       "thumb": {"path": "thumbs/s1.jpg", "width": 480, "height": 480},
       "pages": [{"id": "p", "title": "pose", "created": "2026-12-03T18:20:00Z", "revision": 1,
                  "file": {"path": "c/p.png", "type": "image/png", "bytes": 1, "width": 1, "height": 1},
                  "thumb": {"path": "thumbs/p.jpg", "width": 1, "height": 1}}]}
    ]}
    """#

    func testReadsModelsSetsAndMotions() throws {
        let index = try FeedIndex.decode(Data(modelFeed.utf8))
        XCTAssertEqual(index.version, 3)
        XCTAssertEqual(index.items.map(\.kind), [.model, .model, .sheet])
        let item = index.items[0]
        XCTAssertTrue(item.isSet)
        XCTAssertFalse(item.isNoModelYet)
        XCTAssertEqual(item.subject, "Example character")
        XCTAssertEqual(item.models.count, 2)
        let first = item.models[0]
        XCTAssertEqual(first.view, ModelView(yaw: 30, pitch: 10))
        XCTAssertNil(first.thumb)
        XCTAssertEqual(first.motions.map(\.id), ["walk", "idle"])
        XCTAssertEqual(first.motions[0].duration, 1.0)
        XCTAssertNil(first.motions[1].duration, "a missing duration is allowed: the player reads it from the file")
        XCTAssertEqual(first.motions[0].loops, true)
        XCTAssertEqual(first.previous.count, 1)
        XCTAssertEqual(first.file.cacheKey, "models/e/a.usdz@9f2c")
        XCTAssertEqual(first.motions[1].file.cacheKey, "models/e/a_idle.usdz", "no version: the path alone")
        XCTAssertEqual(first.allFiles.count, 3)
    }

    func testTheSidecarIsTheModelsOwnElseTheItems() throws {
        let item = try FeedIndex.decode(Data(modelFeed.utf8)).items[0]
        XCTAssertEqual(item.look(for: item.models[0])?.path, "models/e/look.json")
        XCTAssertEqual(item.look(for: item.models[1])?.path, "models/e/b/look.json")
    }

    func testAModelItemWithoutModelsOrPosterIsNoModelYet() throws {
        let item = try FeedIndex.decode(Data(modelFeed.utf8)).items[1]
        XCTAssertTrue(item.isNoModelYet)
        XCTAssertNil(item.thumb)
        XCTAssertTrue(item.pages.isEmpty)
        XCTAssertFalse(item.isSinglePage)
    }

    func testAVersionTwoFeedSkipsModelItems() throws {
        let v2 = modelFeed.replacingOccurrences(of: #""version": 3"#, with: #""version": 2"#)
        let index = try FeedIndex.decode(Data(v2.utf8))
        XCTAssertEqual(index.items.map(\.kind), [.sheet])
    }

    func testSheetsAndShotsStillNeedACover() {
        let data = Data(#"{"version": 3, "generated": "2026-12-05T10:00:00Z", "items": [{"id": "s", "kind": "sheet", "title": "x", "created": "2026-12-03T18:20:00Z", "revision": 1, "pages": []}]}"#.utf8)
        XCTAssertThrowsError(try FeedIndex.decode(data)) { XCTAssertEqual($0 as? FeedError, .malformed) }
    }

    func testModelFilesKeepTheirEndingInTheSavedName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let cache = FullFileCache(directory: dir)
        let file = try FeedIndex.decode(Data(modelFeed.utf8)).items[0].models[0].file
        let url = try cache.store(Data([1]), forKey: file.cacheKey)
        XCTAssertEqual(url.pathExtension, "usdz")
    }
}
