import AnimationViewerKit
import Observation
import SceneKit
import simd
import UIKit

// THROWAWAY PROTOTYPE (docs/design-3d.md, milestone 0). Lives on the branch
// proto-3d only; not for main.

enum PrototypeOutline: String, CaseIterable, Identifiable {
    case none = "None"
    case fileShell = "File's shell, one-sided"
    case fileShellFlipped = "File's shell, other side"
    case appHull = "App hull (constant screen width)"
    var id: String { rawValue }
}

enum PrototypeShading: String, CaseIterable, Identifiable {
    case asFile = "As in the file"
    case appToon = "App toon shader"
    var id: String { rawValue }
}

/// How the sidecar's tone colours reach the shader. The library's `look.json`
/// colours are scene-linear (`colour_space: linear`).
enum ToneEncoding: String, CaseIterable, Identifiable {
    case linearAsGiven = "Linear, handed to SceneKit as given"
    case linearEncodedByApp = "Linear, encoded to sRGB by the app"
    case srgbToLinear = "sRGB, converted to linear"
    var id: String { rawValue }
}

/// Loads one USDZ (and the sidecar beside it) into SceneKit and applies the
/// look switches. Every claim about what SceneKit does with the file is shown on
/// screen in `found`, so what the owner reports is what happened.
@MainActor
@Observable
final class ModelPrototypeController: NSObject, PlaybackControlling {
    var address = ""
    private(set) var status = "Starting…"
    private(set) var found: [String] = []
    private(set) var loading = false
    var outline: PrototypeOutline = .fileShell { didSet { restyle() } }
    var shading: PrototypeShading = .asFile { didSet { restyle() } }
    var showGround = true { didSet { applyGround() } }
    var toneEncoding: ToneEncoding = .linearAsGiven { didSet { restyle() } }
    var lightFixedToView = true { didSet { updateLight() } }
    var shellNormalsInward = true { didSet { restyle() } }
    var lineWidth: Double = 3
    private(set) var clock = ModelClock(duration: 0)

    @ObservationIgnored private weak var view: SCNView?
    @ObservationIgnored private var scene: SCNScene?
    @ObservationIgnored private var look = ModelLook()
    @ObservationIgnored private var cameraNode = SCNNode()
    @ObservationIgnored private var initialTransform = SCNMatrix4Identity
    @ObservationIgnored private var centre = SCNVector3Zero
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var players: [SCNAnimationPlayer] = []
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var toonMaterials: [SCNMaterial] = []
    @ObservationIgnored private var hullMaterials: [SCNMaterial] = []

    private struct Entry {
        let node: SCNNode
        let originals: [SCNMaterial]
        let isGround: Bool
    }

    // MARK: PlaybackControlling

    var isPlaying: Bool { clock.playing }
    var currentTime: Double { clock.time }
    var duration: Double { clock.duration }
    var fps: Double { clock.fps }
    var isLocal: Bool { true }
    var speed: Double { clock.speed }
    var loop: Bool {
        get { clock.loop }
        set { clock.loop = newValue }
    }

    func togglePlay() { clock.setPlaying(!clock.playing) }
    func step(_ frames: Int) { clock.step(frames) }
    func beginScrub() {
        wasPlaying = clock.playing
        clock.setPlaying(false)
    }
    func scrub(to seconds: Double) { clock.seek(to: seconds) }
    func endScrub() { if wasPlaying { clock.setPlaying(true) } }
    func setSpeed(_ value: Double) { clock.speed = value }

    // MARK: Loading

    func loadBundled() async {
        guard let usdz = Bundle.main.url(forResource: "placeholder-figure_swing", withExtension: "usdz") else {
            status = "The bundled placeholder is missing from the app."
            return
        }
        let sidecar = Bundle.main.url(forResource: "look", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
        install(modelAt: usdz, sidecar: sidecar, sidecarName: "look.json", source: "bundled placeholder")
    }

    /// Downloads the typed address (never shown back or stored) and its sidecar.
    func loadAddress() async {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            status = "That is not a web address."
            return
        }
        loading = true
        status = "Downloading…"
        defer { loading = false }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                status = "The server answered \(code)."
                return
            }
            let local = FileManager.default.temporaryDirectory.appendingPathComponent("prototype-model.usdz")
            try? FileManager.default.removeItem(at: local)
            try FileManager.default.moveItem(at: temp, to: local)
            // The sidecar is look.json in the model's folder; <model>.json is tried first.
            var sidecar: Data?
            var sidecarName: String?
            let candidates = [
                url.deletingPathExtension().appendingPathExtension("json"),
                url.deletingLastPathComponent().appendingPathComponent("look.json"),
            ]
            for candidate in candidates {
                if let (data, reply) = try? await URLSession.shared.data(from: candidate),
                   (reply as? HTTPURLResponse)?.statusCode == 200 {
                    sidecar = data
                    sidecarName = candidate.lastPathComponent == "look.json" ? "look.json" : "<model>.json"
                    break
                }
            }
            install(modelAt: local, sidecar: sidecar, sidecarName: sidecarName, source: "downloaded model")
        } catch {
            status = "Could not load it (error \((error as NSError).code))."
        }
    }

    private func install(modelAt url: URL, sidecar: Data?, sidecarName: String? = nil, source: String) {
        let loaded: SCNScene
        do {
            loaded = try SCNScene(url: url, options: nil)
        } catch {
            status = "SceneKit could not read that file."
            found = []
            return
        }
        look = ModelLook(data: sidecar)
        // The library says its colours are linear; an older-shaped sidecar is sRGB.
        toneEncoding = look.coloursAreLinear ? .linearAsGiven : .srgbToLinear
        scene = loaded
        var lines: [String] = []
        lines.append("source: \(source)")
        if sidecar == nil {
            lines.append("sidecar: none found (tried <model>.json, then look.json)")
        } else {
            lines.append("sidecar: \(sidecarName ?? "?") read, \(look.materials.count) material tones, "
                + "shell width \(look.shellWidth.map { String($0) } ?? "not given"), switch \(look.threshold)")
            lines.append("colours: \(look.coloursAreLinear ? "linear" : "sRGB"); light: "
                + (look.viewLight != nil ? "light_towards_view (view space)" : "no view light in the file"))
            if let style = look.style { lines.append("style: \(style)") }
            if let note = look.note { lines.append("note: \(note)") }
        }
        inspect(loaded, into: &lines)
        buildCamera(in: loaded, lines: &lines)
        found = lines
        status = "Loaded: \(source)."
        bind()
    }

    private func inspect(_ scene: SCNScene, into lines: inout [String]) {
        entries = []
        players = []
        var shellMaterials = Set<String>()
        var materialNames = Set<String>()
        var groundNodes: [String] = []
        var skinners = 0
        var morphers: [String] = []
        var geometryCount = 0
        scene.rootNode.enumerateHierarchy { node, _ in
            if let geometry = node.geometry {
                geometryCount += 1
                let names = geometry.materials.map { $0.name ?? "" }
                materialNames.formUnion(names)
                for name in names where ModelNaming.isShell(material: name, override: look.outlineMaterial) {
                    shellMaterials.insert(name)
                }
                let ground = ModelNaming.isGround(name: node.name ?? "")
                    || (!names.isEmpty && names.allSatisfy { ModelNaming.isGround(name: $0) })
                if ground { groundNodes.append(node.name ?? "(unnamed)") }
                entries.append(Entry(node: node, originals: geometry.materials, isGround: ground))
            }
            if node.skinner != nil { skinners += 1 }
            if let morpher = node.morpher { morphers.append("\(morpher.targets.count)") }
            for key in node.animationKeys {
                if let player = node.animationPlayer(forKey: key) { players.append(player) }
            }
        }
        lines.append("geometry nodes: \(geometryCount), skinned: \(skinners)")
        lines.append("materials: \(materialNames.sorted().joined(separator: ", "))")
        lines.append("shell material matched: \(shellMaterials.isEmpty ? "NONE" : shellMaterials.sorted().joined(separator: ", "))")
        lines.append("ground parts matched: \(groundNodes.isEmpty ? "none" : groundNodes.joined(separator: ", "))")
        lines.append("blend shapes (morphers with targets): \(morphers.isEmpty ? "NONE seen by SceneKit" : morphers.joined(separator: ", "))")

        var longest = 0.0
        for player in players {
            player.animation.usesSceneTimeBase = true
            player.animation.repeatCount = 1
            player.animation.isAppliedOnCompletion = true
            longest = max(longest, player.animation.duration)
        }
        lines.append("animation players: \(players.count), longest \(String(format: "%.2f", longest)) s (24 fps assumed)")
        let previous = clock
        clock = ModelClock(duration: longest, fps: 24)
        clock.speed = previous.speed
        clock.loop = previous.loop
    }

    private func buildCamera(in scene: SCNScene, lines: inout [String]) {
        var low = SCNVector3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
        var high = SCNVector3(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
        for entry in entries where !entry.isGround {
            let (minimum, maximum) = entry.node.boundingBox
            for x in [minimum.x, maximum.x] {
                for y in [minimum.y, maximum.y] {
                    for z in [minimum.z, maximum.z] {
                        let point = entry.node.convertPosition(SCNVector3(x, y, z), to: nil)
                        low = SCNVector3(min(low.x, point.x), min(low.y, point.y), min(low.z, point.z))
                        high = SCNVector3(max(high.x, point.x), max(high.y, point.y), max(high.z, point.z))
                    }
                }
            }
        }
        if low.x > high.x {
            low = SCNVector3(-1, 0, -1)
            high = SCNVector3(1, 2, 1)
        }
        centre = SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2)
        let size = SCNVector3(high.x - low.x, high.y - low.y, high.z - low.z)
        let radius = max(0.05, (size.x * size.x + size.y * size.y + size.z * size.z).squareRoot() / 2)
        lines.append(String(format: "size: %.2f × %.2f × %.2f", size.x, size.y, size.z))

        cameraNode.removeFromParentNode()
        let camera = SCNCamera()
        camera.fieldOfView = 35
        let distance = radius / tan(Float(17.5) * .pi / 180) * 1.1
        camera.zNear = Double(distance) / 200
        camera.zFar = Double(distance) * 40
        cameraNode = SCNNode()
        cameraNode.camera = camera
        let yaw = Float(25) * .pi / 180
        let pitch = Float(12) * .pi / 180
        cameraNode.position = SCNVector3(
            centre.x + distance * sin(yaw) * cos(pitch),
            centre.y + distance * sin(pitch),
            centre.z + distance * cos(yaw) * cos(pitch))
        scene.rootNode.addChildNode(cameraNode)
        cameraNode.look(at: centre)
        initialTransform = cameraNode.transform
    }

    // MARK: The view

    func attach(_ view: SCNView) {
        self.view = view
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        bind()
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    func resetCamera() {
        guard let view else { return }
        view.allowsCameraControl = false
        cameraNode.transform = initialTransform
        view.pointOfView = cameraNode
        view.allowsCameraControl = true
        view.defaultCameraController.target = centre
    }

    private func bind() {
        guard let view, let scene else { return }
        view.scene = scene
        view.pointOfView = cameraNode
        view.allowsCameraControl = true
        let controller = view.defaultCameraController
        controller.interactionMode = .orbitTurntable
        controller.target = centre
        controller.inertiaEnabled = true
        restyle()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let view else { return }
        if !lightFixedToView { updateLight() }
        if outline == .appHull { updateHull() }
        guard !players.isEmpty else { return }
        if clock.playing { clock.advance(by: link.duration) }
        // Set every frame, so SceneKit's own clock cannot move the pose.
        view.sceneTime = clock.time
    }

    // MARK: The look

    private func pageColor() -> UIColor {
        if var page = look.page {
            if look.coloursAreLinear { page = page.encodedToSRGB() }
            return UIColor(red: page.red, green: page.green, blue: page.blue, alpha: 1)
        }
        return UIColor.systemBackground.resolvedColor(with: view?.traitCollection ?? UITraitCollection.current)
    }

    private func restyle() {
        guard let view, let scene else { return }
        toonMaterials = []
        hullMaterials = []
        for entry in entries {
            entry.node.geometry?.materials = entry.originals.map { styled($0, ground: entry.isGround) }
        }
        let page = pageColor()
        scene.background.contents = page
        view.backgroundColor = page
        applyGround()
        updateLight()
        updateHull()
    }

    private func applyGround() {
        for entry in entries where entry.isGround { entry.node.isHidden = !showGround }
    }

    private func styled(_ original: SCNMaterial, ground: Bool) -> SCNMaterial {
        let material = (original.copy() as? SCNMaterial) ?? original
        let name = original.name ?? ""
        if ModelNaming.isShell(material: name, override: look.outlineMaterial) {
            switch outline {
            case .fileShell:
                material.isDoubleSided = false
                material.cullMode = .back
            case .fileShellFlipped:
                material.isDoubleSided = false
                material.cullMode = .front
            case .appHull:
                material.isDoubleSided = false
                material.cullMode = .back
                material.shaderModifiers = [.geometry: Self.hullSource]
                material.setValue(Float(look.shellWidth ?? 0), forKey: "fileWidth")
                material.setValue(Float(shellNormalsInward ? -1 : 1), forKey: "outwardSign")
                material.setValue(Float(0), forKey: "worldPerDepth")
                hullMaterials.append(material)
            case .none:
                material.colorBufferWriteMask = []
                material.writesToDepthBuffer = false
            }
            return material
        }
        if shading == .appToon, !ground { applyToon(to: material, original: original, name: name) }
        return material
    }

    private static let toonSource = """
    #pragma arguments
    float3 lightTone;
    float3 shadeTone;
    float3 lightDir;
    float switchPoint;
    #pragma body
    float ndl = dot(normalize(_surface.normal), normalize(lightDir));
    float t = smoothstep(switchPoint - 0.015, switchPoint + 0.015, ndl);
    _surface.diffuse = float4(mix(shadeTone, lightTone, t), 1.0);
    """

    private func applyToon(to material: SCNMaterial, original: SCNMaterial, name: String) {
        let fallback = ModelTones(light: ModelColor(red: 0.85, green: 0.85, blue: 0.85),
                                  shade: ModelColor(red: 0.58, green: 0.58, blue: 0.58))
        let tones = look.tones(for: name, base: baseColor(of: original)) ?? fallback
        func vector(_ source: ModelColor) -> SCNVector3 {
            let color: ModelColor
            switch toneEncoding {
            case .linearAsGiven: color = source
            case .linearEncodedByApp: color = source.encodedToSRGB()
            case .srgbToLinear: color = source.decodedFromSRGB()
            }
            return SCNVector3(Float(color.red), Float(color.green), Float(color.blue))
        }
        let light = look.unitLight.map { Float($0) }
        material.lightingModel = .constant
        material.diffuse.contents = UIColor.white
        material.emission.contents = UIColor.black
        material.shaderModifiers = [.surface: Self.toonSource]
        material.setValue(vector(tones.light), forKey: "lightTone")
        material.setValue(vector(tones.shade), forKey: "shadeTone")
        material.setValue(SCNVector3(light[0], light[1], light[2]), forKey: "lightDir")
        material.setValue(Float(tones.switchPoint ?? look.threshold), forKey: "switchPoint")
        toonMaterials.append(material)
    }

    /// The light in view space. Fixed to the view: the file's `light_towards_view`
    /// as given (else the older direction). Not fixed: the older world direction,
    /// turned by the camera, for comparison.
    private func updateLight() {
        guard !toonMaterials.isEmpty else { return }
        var light = SIMD3<Float>(look.unitLight.map { Float($0) })
        if !lightFixedToView, let camera = view?.pointOfView?.presentation {
            let world = SIMD3<Float>(look.unitWorldLight.map { Float($0) })
            let m = camera.simdWorldTransform
            let x = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
            let y = SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)
            let z = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
            light = SIMD3<Float>(simd_dot(x, world), simd_dot(y, world), simd_dot(z, world))
        }
        for material in toonMaterials {
            material.setValue(SCNVector3(light.x, light.y, light.z), forKey: "lightDir")
        }
    }

    /// World units of shell growth per metre of view depth, for `lineWidth` points.
    private func updateHull() {
        guard !hullMaterials.isEmpty, let view, let camera = view.pointOfView?.camera, view.bounds.height > 0 else { return }
        let tanHalf = Float(tan(camera.fieldOfView * .pi / 360))
        let perDepth = 2 * tanHalf * Float(lineWidth) / Float(view.bounds.height)
        for material in hullMaterials { material.setValue(perDepth, forKey: "worldPerDepth") }
    }

    private static let hullSource = """
    #pragma arguments
    float worldPerDepth;
    float fileWidth;
    float outwardSign;
    #pragma body
    float4 viewPosition = scn_node.modelViewTransform * _geometry.position;
    float depth = max(-viewPosition.z, 0.001);
    float3 outward = normalize(_geometry.normal) * outwardSign;
    _geometry.position.xyz += outward * (worldPerDepth * depth - fileWidth);
    """

    /// The flat colour a material carries (emission first, as the library writes
    /// it), or nil when it is a picture.
    private func baseColor(of material: SCNMaterial) -> ModelColor? {
        for property in [material.emission, material.diffuse] {
            guard let contents = property.contents else { continue }
            let color: UIColor?
            if let ui = contents as? UIColor {
                color = ui
            } else if CFGetTypeID(contents as CFTypeRef) == CGColor.typeID {
                color = UIColor(cgColor: contents as! CGColor)
            } else {
                color = nil
            }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            if let color, color.getRed(&red, green: &green, blue: &blue, alpha: &alpha), red + green + blue > 0.01 {
                return ModelColor(red: Double(red), green: Double(green), blue: Double(blue))
            }
        }
        return nil
    }
}
