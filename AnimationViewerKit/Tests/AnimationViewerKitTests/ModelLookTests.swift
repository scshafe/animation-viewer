import Foundation
import XCTest
@testable import AnimationViewerKit

final class ModelLookTests: XCTestCase {
    private func look(_ json: String) -> ModelLook { ModelLook(data: json.data(using: .utf8)) }

    func testReadsHexColours() {
        let color = ModelColor(hex: "#ff8000")
        XCTAssertEqual(color, ModelColor(red: 1, green: Double(0x80) / 255, blue: 0))
        XCTAssertNotNil(ModelColor(hex: "e8b04a"))
        XCTAssertNil(ModelColor(hex: "#12345"))
        XCTAssertNil(ModelColor(hex: "red"))
    }

    func testMissingOrBrokenSidecarGivesDefaults() {
        XCTAssertEqual(ModelLook(data: nil), ModelLook())
        XCTAssertEqual(look("not json"), ModelLook())
        XCTAssertEqual(look("[1, 2]"), ModelLook())
        XCTAssertEqual(ModelLook().threshold, 0.071)
    }

    func testReadsWhatItKnowsAndIgnoresTheRest() {
        let read = look("""
        {"materials": {"Body": {"light": "#ffffff", "shade": "#808080"}, "Odd": {"shade": "#000000"}},
         "light": [0, 3, 4], "switch": 0.1, "page": "#f2f2f7", "ground": "#cccccc",
         "outline": {"width": 2.5, "color": "#000000", "material": "Ink"}, "extra": true}
        """)
        XCTAssertEqual(read.materials.keys.sorted(), ["Body"])
        XCTAssertEqual(read.materials["Body"]?.shade, ModelColor(hex: "#808080"))
        XCTAssertEqual(read.threshold, 0.1)
        XCTAssertEqual(read.page, ModelColor(hex: "#f2f2f7"))
        XCTAssertEqual(read.outlineWidth, 2.5)
        XCTAssertEqual(read.outlineMaterial, "Ink")
        XCTAssertEqual(read.unitLight[1], 0.6)
        XCTAssertEqual(read.unitLight[2], 0.8)
    }

    func testReadsTheLibrarysLookJson() {
        let read = look("""
        {"style": "flat two-tone", "background": [0.9, 0.9, 0.95], "ground": [0.5, 0.5, 0.5],
         "outline_width": 0.012, "light_towards": [0, 3, 4], "light_dot_step": 0.0714, "note": "n",
         "materials": {"Body": {"base": [1, 0.5, 0], "shade": [0.5, 0.25, 0], "light_dot": 0.1},
                       "Head": {"base": [1, 1, 1]}, "Bad": {"base": [2, 0, 0]}}}
        """)
        XCTAssertEqual(read.style, "flat two-tone")
        XCTAssertEqual(read.note, "n")
        XCTAssertEqual(read.page, ModelColor(red: 0.9, green: 0.9, blue: 0.95))
        XCTAssertEqual(read.ground, ModelColor(red: 0.5, green: 0.5, blue: 0.5))
        XCTAssertEqual(read.shellWidth, 0.012)
        XCTAssertEqual(read.threshold, 0.0714)
        XCTAssertEqual(read.unitLight[2], 0.8)
        XCTAssertEqual(read.materials["Body"]?.light, ModelColor(red: 1, green: 0.5, blue: 0))
        XCTAssertEqual(read.materials["Body"]?.shade, ModelColor(red: 0.5, green: 0.25, blue: 0))
        XCTAssertEqual(read.materials["Body"]?.switchPoint, 0.1)
        XCTAssertNil(read.materials["Head"]?.switchPoint)
        XCTAssertEqual(read.materials["Head"]?.shade, ModelColor(red: 0.68, green: 0.68, blue: 0.68))
        XCTAssertNil(read.materials["Bad"])
    }

    func testColourTriplesMustBeInRange() {
        XCTAssertNotNil(ModelColor(triple: [0, 0.5, 1]))
        XCTAssertNil(ModelColor(triple: [0, 0.5, 1.5]))
        XCTAssertNil(ModelColor(triple: [0, 0.5]))
        XCTAssertNil(ModelColor(any: ["a", "b", "c"]))
    }

    func testAMissingShadeIsDerivedAndBadValuesAreIgnored() {
        let read = look("""
        {"materials": {"Body": {"light": "#ffffff"}}, "light": [0, 0, 0], "outline": {"width": -1}}
        """)
        XCTAssertEqual(read.materials["Body"]?.shade, ModelColor(red: 0.68, green: 0.68, blue: 0.68))
        XCTAssertEqual(read.lightDirection, ModelLook.defaultLight)
        XCTAssertEqual(read.outlineWidth, 3)
    }

    func testTonesFallBackToTheBaseColour() {
        let sidecar = look("""
        {"materials": {"Body": {"light": "#ffffff", "shade": "#000000"}}}
        """)
        XCTAssertEqual(sidecar.tones(for: "Body", base: nil)?.shade, ModelColor(hex: "#000000"))
        let base = ModelColor(hex: "#ff0000")!
        XCTAssertEqual(sidecar.tones(for: "Other", base: base)?.light, base)
        XCTAssertNil(sidecar.tones(for: "Other", base: nil))
    }

    func testNamesAreMatchedLoosely() {
        XCTAssertTrue(ModelNaming.isShell(material: "Outline", override: nil))
        XCTAssertTrue(ModelNaming.isShell(material: "char_outline_mat", override: nil))
        XCTAssertTrue(ModelNaming.isShell(material: "Ink", override: "ink"))
        XCTAssertFalse(ModelNaming.isShell(material: "Body", override: nil))
        XCTAssertTrue(ModelNaming.isGround(name: "ground_disc"))
        XCTAssertTrue(ModelNaming.isGround(name: "Contact_Shadow"))
        XCTAssertFalse(ModelNaming.isGround(name: "Head"))
    }
}

final class ModelClockTests: XCTestCase {
    func testPlaysAndLoops() {
        var clock = ModelClock(duration: 1, fps: 24)
        clock.advance(by: 0.5)
        XCTAssertEqual(clock.time, 0) // not playing
        clock.setPlaying(true)
        clock.advance(by: 0.75)
        clock.advance(by: 0.5)
        XCTAssertTrue(abs(clock.time - 0.25) < 1e-9)
        XCTAssertTrue(clock.playing)
    }

    func testStopsAtTheEndWithoutLoop() {
        var clock = ModelClock(duration: 1)
        clock.loop = false
        clock.setPlaying(true)
        clock.advance(by: 2)
        XCTAssertEqual(clock.time, 1)
        XCTAssertFalse(clock.playing)
        clock.setPlaying(true)                  // replays from the start
        XCTAssertEqual(clock.time, 0)
    }

    func testSpeedScalesTime() {
        var clock = ModelClock(duration: 4)
        clock.speed = 0.25
        clock.setPlaying(true)
        clock.advance(by: 2)
        XCTAssertEqual(clock.time, 0.5)
    }

    func testStepsOneFrameAndWraps() {
        var clock = ModelClock(duration: 1, fps: 4)
        clock.setPlaying(true)
        clock.step(1)
        XCTAssertEqual(clock.time, 0.25)
        XCTAssertFalse(clock.playing)
        clock.step(-2)
        XCTAssertEqual(clock.time, 0.75) // wrapped round
        clock.loop = false
        clock.step(10)
        XCTAssertEqual(clock.time, 1)
    }

    func testSeekClamps() {
        var clock = ModelClock(duration: 2)
        clock.seek(to: 5)
        XCTAssertEqual(clock.time, 2)
        clock.seek(to: -1)
        XCTAssertEqual(clock.time, 0)
        clock.seek(to: .nan)
        XCTAssertEqual(clock.time, 0)
    }

    func testAZeroLengthClockDoesNothing() {
        var clock = ModelClock(duration: 0)
        clock.setPlaying(true)
        clock.advance(by: 1)
        clock.step(3)
        XCTAssertEqual(clock.time, 0)
    }
}
