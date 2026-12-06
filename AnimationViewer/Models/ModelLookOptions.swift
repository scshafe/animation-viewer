import Foundation

/// How the outline of a model is drawn (docs/design-3d.md part 3). The default
/// is the file's own shell, drawn one-sided; the rest are kept for comparing
/// until the owner has seen them on a real model.
enum OutlineRoute: String, CaseIterable, Identifiable, Codable {
    case fileShell = "File's shell, one-sided"
    case fileShellFlipped = "File's shell, other side"
    case appHull = "App hull (constant screen width)"
    case none = "None"
    var id: String { rawValue }
}

/// How a model is shaded (part 4). The default shows the file as it is.
enum ShadingRoute: String, CaseIterable, Identifiable, Codable {
    case asFile = "As in the file"
    case appToon = "App toon shader"
    var id: String { rawValue }
}

/// How the sidecar's tone colours reach the shader (the library's are linear).
enum ToneEncoding: String, CaseIterable, Identifiable, Codable {
    case linearAsGiven = "Linear, handed to SceneKit as given"
    case linearEncodedByApp = "Linear, encoded to sRGB by the app"
    case srgbToLinear = "sRGB, converted to linear"
    var id: String { rawValue }
}

/// The Look menu's choices, kept on the phone. The defaults are the library's
/// recommendation: the file as it is, its shell one-sided, ground parts shown.
struct ModelLookOptions: Codable, Equatable {
    var outline: OutlineRoute = .fileShell
    var shading: ShadingRoute = .asFile
    /// nil: follow the sidecar (linear colours as given, an old shape as sRGB).
    var toneEncoding: ToneEncoding?
    var lightFixedToView = true
    var showGround = true
    var lineWidth: Double = 3
    var shellNormalsInward = true

    private static let key = "modelLookOptions"

    static func load() -> ModelLookOptions {
        guard let data = UserDefaults.standard.data(forKey: key),
              let options = try? JSONDecoder().decode(ModelLookOptions.self, from: data) else {
            return ModelLookOptions()
        }
        return options
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    var isDefault: Bool { self == ModelLookOptions() }
}
