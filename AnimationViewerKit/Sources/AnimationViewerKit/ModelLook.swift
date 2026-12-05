import Foundation

/// A colour as the sidecar writes it ("#rrggbb"), with no UI framework involved.
public struct ModelColor: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// "#e8b04a" or "e8b04a"; nil for anything else.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// The same colour, darker by `factor` (0.7 keeps 70% of each channel).
    public func darkened(by factor: Double) -> ModelColor {
        ModelColor(red: red * factor, green: green * factor, blue: blue * factor)
    }
}

/// The two flat tones of one material: the lit one and the shaded one.
public struct ModelTones: Equatable, Sendable {
    public var light: ModelColor
    public var shade: ModelColor

    public init(light: ModelColor, shade: ModelColor) {
        self.light = light
        self.shade = shade
    }
}

/// What the sidecar beside a model says about how to draw it (design-3d.md,
/// part 7). Every field is optional and anything unknown is ignored: the real
/// file's exact shape is still to be confirmed, so reading it never fails.
public struct ModelLook: Equatable, Sendable {
    public var materials: [String: ModelTones] = [:]
    /// Direction towards the light in view space: x right, y up, z to the viewer.
    public var lightDirection: [Double] = ModelLook.defaultLight
    /// normal · light at which the shade starts.
    public var threshold: Double = 0.071
    public var page: ModelColor?
    public var ground: ModelColor?
    /// Width of the app's outline, in points.
    public var outlineWidth: Double = 3
    public var outlineColor: ModelColor = ModelColor(hex: "#14141a")!
    /// The shell's material name when it is not one of the usual ones.
    public var outlineMaterial: String?

    public static let defaultLight: [Double] = [-0.35, 0.55, 0.76]
    /// How much of a colour the shade keeps when the sidecar gives no shade.
    public static let derivedShade = 0.68

    public init() {}

    /// Reads a sidecar; never fails (bad or missing content gives the defaults).
    public init(data: Data?) {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let mats = object["materials"] as? [String: Any] {
            for (name, value) in mats {
                guard let tones = value as? [String: Any],
                      let light = (tones["light"] as? String).flatMap(ModelColor.init(hex:)) else { continue }
                let shade = (tones["shade"] as? String).flatMap(ModelColor.init(hex:))
                    ?? light.darkened(by: Self.derivedShade)
                materials[name] = ModelTones(light: light, shade: shade)
            }
        }
        if let light = (object["light"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), light.count == 3,
           light.contains(where: { $0 != 0 }) {
            lightDirection = light
        }
        if let value = (object["switch"] as? NSNumber)?.doubleValue, value.isFinite { threshold = value }
        page = (object["page"] as? String).flatMap(ModelColor.init(hex:))
        ground = (object["ground"] as? String).flatMap(ModelColor.init(hex:))
        if let outline = object["outline"] as? [String: Any] {
            if let width = (outline["width"] as? NSNumber)?.doubleValue, width.isFinite, width >= 0 {
                outlineWidth = min(width, 20)
            }
            if let color = (outline["color"] as? String).flatMap(ModelColor.init(hex:)) { outlineColor = color }
            outlineMaterial = outline["material"] as? String
        }
    }

    /// The tones to draw `material` with: the sidecar's, else `base` and a
    /// darker copy, else nil.
    public func tones(for material: String, base: ModelColor?) -> ModelTones? {
        if let known = materials[material] { return known }
        guard let base else { return nil }
        return ModelTones(light: base, shade: base.darkened(by: Self.derivedShade))
    }

    /// The light as a unit vector.
    public var unitLight: [Double] {
        let length = lightDirection.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? lightDirection.map { $0 / length } : Self.defaultLight
    }
}

/// How parts of a model are recognised by name. The real names the library
/// uses are to be confirmed, so these are loose on purpose and the prototype
/// shows what each matched.
public enum ModelNaming {
    public static func isShell(material name: String, override: String?) -> Bool {
        let lowered = name.lowercased()
        if let override, !override.isEmpty, lowered == override.lowercased() { return true }
        return lowered.contains("outline") || lowered.contains("shell")
    }

    public static func isGround(name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.contains("ground") || lowered.contains("shadow")
    }
}

/// The time of a model's animation: play, loop, step and scrub, with no
/// SceneKit in it.
public struct ModelClock: Equatable, Sendable {
    public private(set) var time: Double = 0
    public var duration: Double
    public var fps: Double
    public var speed: Double = PlaybackSpeed.standard
    public var loop = true
    public private(set) var playing = false

    public init(duration: Double, fps: Double = 24) {
        self.duration = max(duration, 0)
        self.fps = fps > 0 ? fps : 24
    }

    public mutating func setPlaying(_ value: Bool) {
        if value, !loop, duration > 0, time >= duration { time = 0 }
        playing = value
    }

    /// Moves the time on by `seconds` of real time while playing.
    public mutating func advance(by seconds: Double) {
        guard playing, duration > 0, seconds.isFinite, seconds > 0 else { return }
        let next = time + seconds * speed
        if next < duration {
            time = next
        } else if loop {
            time = next.truncatingRemainder(dividingBy: duration)
        } else {
            time = duration
            playing = false
        }
    }

    /// Jumps to `seconds`, clamped to the animation.
    public mutating func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        time = min(max(seconds, 0), duration)
    }

    /// One frame forwards or back; stops playing, wraps round when looping.
    public mutating func step(_ frames: Int) {
        playing = false
        guard duration > 0 else { return }
        let target = time + Double(frames) / fps
        if loop {
            let wrapped = target.truncatingRemainder(dividingBy: duration)
            time = wrapped < 0 ? wrapped + duration : wrapped
        } else {
            time = min(max(target, 0), duration)
        }
    }
}
