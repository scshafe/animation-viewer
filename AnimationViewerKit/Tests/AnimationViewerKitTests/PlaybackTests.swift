import XCTest
@testable import AnimationViewerKit

final class PlaybackTests: XCTestCase {
    func testSpeedsRunSlowToFastAndIncludeNormal() {
        XCTAssertEqual(PlaybackSpeed.all, PlaybackSpeed.all.sorted())
        XCTAssertTrue(PlaybackSpeed.all.contains(PlaybackSpeed.standard))
        XCTAssertEqual(PlaybackSpeed.all.map(PlaybackSpeed.label), ["0.1×", "0.25×", "0.5×", "1×", "2×"])
    }

    func testFrameIndex() {
        XCTAssertEqual(Timecode.frameIndex(seconds: 0, fps: 24), 0)
        XCTAssertEqual(Timecode.frameIndex(seconds: 1.08, fps: 24), 26)
        XCTAssertEqual(Timecode.frameIndex(seconds: -1, fps: 24), 0)
        XCTAssertEqual(Timecode.frameIndex(seconds: 1, fps: 0), 0)
        XCTAssertEqual(Timecode.frameIndex(seconds: .nan, fps: 24), 0)
    }

    func testTimecodeString() {
        XCTAssertEqual(Timecode.string(seconds: 1.08, fps: 24), "00:01.08 f26")
        XCTAssertEqual(Timecode.string(seconds: 1.08, fps: nil), "00:01.08")
        XCTAssertEqual(Timecode.string(seconds: 0.29, fps: nil), "00:00.29")
        XCTAssertEqual(Timecode.string(seconds: 75.5, fps: nil), "01:15.50")
        XCTAssertEqual(Timecode.string(seconds: -3, fps: nil), "00:00.00")
    }

    func testShortLength() {
        XCTAssertEqual(Timecode.short(seconds: 4.0), "0:04")
        XCTAssertEqual(Timecode.short(seconds: 4.6), "0:05")
        XCTAssertEqual(Timecode.short(seconds: 125), "2:05")
    }
}
