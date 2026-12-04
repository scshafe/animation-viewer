import Foundation

/// The speeds the player offers (design section 6), slowest first.
public enum PlaybackSpeed {
    public static let all: [Double] = [0.1, 0.25, 0.5, 1, 2]
    public static let standard: Double = 1

    /// "0.25×", "1×".
    public static func label(_ speed: Double) -> String {
        let text = speed == speed.rounded() ? String(Int(speed)) : String(speed)
        return text + "×"
    }
}

/// Time as the player shows it.
public enum Timecode {
    /// The frame under `seconds` at `fps`, counted from 0; never negative.
    public static func frameIndex(seconds: Double, fps: Double) -> Int {
        guard seconds.isFinite, fps > 0 else { return 0 }
        return max(0, Int((seconds * fps).rounded()))
    }

    /// "00:01.08", and with a frame rate "00:01.08 f26" (0-based frame).
    public static func string(seconds: Double, fps: Double?) -> String {
        let clock = clockString(seconds)
        guard let fps, fps > 0 else { return clock }
        return "\(clock) f\(frameIndex(seconds: seconds, fps: fps))"
    }

    /// "0:04": a short length for a grid badge, rounded to the nearest second.
    public static func short(seconds: Double) -> String {
        let whole = seconds.isFinite ? max(0, Int(seconds.rounded())) : 0
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    private static func clockString(_ seconds: Double) -> String {
        // A little extra so 0.29 s, which is 28.999... hundredths in floating
        // point, reads as 00:00.29.
        let hundredths = seconds.isFinite ? max(0, Int((seconds * 100 + 1e-6).rounded(.down))) : 0
        let minutes = hundredths / 6000
        let rest = hundredths % 6000
        return String(format: "%02d:%02d.%02d", minutes, rest / 100, rest % 100)
    }
}
