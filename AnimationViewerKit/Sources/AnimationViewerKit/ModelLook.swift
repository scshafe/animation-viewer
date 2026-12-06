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

    /// `[r, g, b]` as floats from 0 to 1, as the library's `look.json` writes them.
    public init?(triple: [Double]) {
        guard triple.count == 3, triple.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return nil }
        self.init(red: triple[0], green: triple[1], blue: triple[2])
    }

    /// A colour as the sidecar may write it: a triple or a hex string.
    public init?(any value: Any?) {
        if let text = value as? String {
            self.init(hex: text)
        } else if let numbers = value as? [Any] {
            let triple = numbers.compactMap { ($0 as? NSNumber)?.doubleValue }
            guard triple.count == numbers.count else { return nil }
            self.init(triple: triple)
        } else {
            return nil
        }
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

    /// The colour as the screen wants it, when these channels are scene-linear
    /// (the standard sRGB transfer function).
    public func encodedToSRGB() -> ModelColor {
        func encode(_ v: Double) -> Double {
            v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return ModelColor(red: encode(red), green: encode(green), blue: encode(blue))
    }

    /// The scene-linear colour for these sRGB channels.
    public func decodedFromSRGB() -> ModelColor {
        func decode(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return ModelColor(red: decode(red), green: decode(green), blue: decode(blue))
    }

    /// The same colour, darker by `factor` (0.7 keeps 70% of each channel).
    public func darkened(by factor: Double) -> ModelColor {
        ModelColor(red: red * factor, green: green * factor, blue: blue * factor)
    }
}

/// The two flat tones of one material: the lit one and the shaded one, and
/// where the shade starts when the material has its own switch point.
public struct ModelTones: Equatable, Sendable {
    public var light: ModelColor
    public var shade: ModelColor
    public var switchPoint: Double?

    public init(light: ModelColor, shade: ModelColor, switchPoint: Double? = nil) {
        self.light = light
        self.shade = shade
        self.switchPoint = switchPoint
    }
}

/// What the sidecar beside a model says about how to draw it (design-3d.md,
/// part 7). Two shapes are read: the library's `look.json` (one per folder:
/// `style`, `background`, `ground`, `outline_width`, `light_towards`,
/// `light_dot_step`, `note`, `materials` with `base`, `shade`, `light_dot`) and
/// the older guess (`page`, `light`, `switch`, `outline`, materials with
/// `light` and `shade` as hex). Every field is optional and anything unknown is
/// ignored, so reading never fails.
public struct ModelLook: Equatable, Sendable {
    public var materials: [String: ModelTones] = [:]
    /// Direction towards the light in the authoring tool's world (`light_towards`,
    /// kept for reference) or the older guess's `light`.
    public var lightDirection: [Double] = ModelLook.defaultLight
    /// `light_towards_view`: towards the light, x right, y up, z to the viewer.
    public var viewLight: [Double]?
    /// "linear" or "srgb" when the file says (`colour_space`).
    public var colourSpace: String?
    /// True when colour values are scene-linear: as the file says, else true for
    /// the library's `look.json` shape and false for the older guess (hex).
    public var coloursAreLinear = false
    /// normal · light at which the shade starts, unless a material has its own.
    public var threshold: Double = 0.071
    public var page: ModelColor?
    public var ground: ModelColor?
    /// The shell's width in model units, when the file says.
    public var shellWidth: Double?
    /// Width of the app's own outline, in points.
    public var outlineWidth: Double = 3
    public var outlineColor: ModelColor = ModelColor(hex: "#14141a")!
    /// The shell's material name when it is not one of the usual ones.
    public var outlineMaterial: String?
    public var style: String?
    public var note: String?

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
                      let light = ModelColor(any: tones["base"] ?? tones["light"]) else { continue }
                let shade = ModelColor(any: tones["shade"]) ?? light.darkened(by: Self.derivedShade)
                let dot = (tones["light_dot"] as? NSNumber)?.doubleValue
                materials[name] = ModelTones(light: light, shade: shade,
                                             switchPoint: dot.flatMap { $0.isFinite ? $0 : nil })
            }
        }
        if let light = (object["light_towards_view"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }),
           light.count == 3, light.allSatisfy({ $0.isFinite }), light.contains(where: { $0 != 0 }) {
            viewLight = light
        }
        colourSpace = (object["colour_space"] as? String)?.lowercased()
        let libraryShape = object["background"] != nil || object["light_dot_step"] != nil
        coloursAreLinear = colourSpace.map { $0 == "linear" } ?? libraryShape
        for key in ["light_towards", "light"] {
            if let light = (object[key] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), light.count == 3,
               light.contains(where: { $0 != 0 }) {
                lightDirection = light
                break
            }
        }
        for key in ["light_dot_step", "switch"] {
            if let value = (object[key] as? NSNumber)?.doubleValue, value.isFinite {
                threshold = value
                break
            }
        }
        page = ModelColor(any: object["background"] ?? object["page"])
        ground = ModelColor(any: object["ground"])
        if let width = (object["outline_width"] as? NSNumber)?.doubleValue, width.isFinite, width >= 0 {
            shellWidth = width
        }
        style = object["style"] as? String
        note = object["note"] as? String
        if let outline = object["outline"] as? [String: Any] {
            if let width = (outline["width"] as? NSNumber)?.doubleValue, width.isFinite, width >= 0 {
                outlineWidth = min(width, 20)
            }
            if let color = ModelColor(any: outline["color"]) { outlineColor = color }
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

    /// The light as a unit vector, for a light fixed to the view: the file's
    /// `light_towards_view` when it has one, else the older direction.
    public var unitLight: [Double] {
        Self.unit(viewLight ?? lightDirection) ?? Self.defaultLight
    }

    /// The older, world-space direction as a unit vector (for reference).
    public var unitWorldLight: [Double] {
        Self.unit(lightDirection) ?? Self.defaultLight
    }

    private static func unit(_ v: [Double]) -> [Double]? {
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? v.map { $0 / length } : nil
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
