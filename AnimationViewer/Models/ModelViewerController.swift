import AnimationViewerKit
import Observation
import SceneKit
import simd
import UIKit

/// Where the camera orbits: the whole figure, or the head (for judging faces
/// close up). The head is taken as the top seventh of a tall figure.
enum ModelFocus: String, CaseIterable, Identifiable {
    case body = "Body"
    case head = "Head"
    var id: String { rawValue }
}

/// The camera angles shared by the models of a set, so the next one opens
/// from the side the last one was left at.
@MainActor
final class SetCamera {
    var angles: ModelView?
}

/// The camera as two models can share it.
struct CameraState: Equatable {
    var yaw: Double
    var pitch: Double
    var zoom: Double

    func isClose(to other: CameraState) -> Bool {
        abs(yaw - other.yaw) < 0.05 && abs(pitch - other.pitch) < 0.05 && abs(zoom - other.zoom) < 0.0005
    }
}

/// Lets the display link call the controller without keeping it alive.
private final class TickProxy: NSObject {
    weak var target: ModelViewerController?
    init(_ target: ModelViewerController) { self.target = target }
    @MainActor @objc func tick(_ link: CADisplayLink) {
        guard let target else { link.invalidate(); return }
        target.tick(link)
    }
}

/// Shows one USDZ model in SceneKit with the Look menu's choices applied.
/// Look-agnostic: with the defaults it draws what the file carries (colours,
/// textures, its own outline shell one-sided) and adds nothing. The app's toon
/// shader and hull are options. Every claim about what SceneKit did with the
/// file is kept in `found` for the info sheet.
@MainActor
@Observable
final class ModelViewerController: NSObject, PlaybackControlling {
    private(set) var status = "Starting…"
    private(set) var found: [String] = []
    private(set) var isLoaded = false
    private(set) var canFocusHead = false
    private(set) var clock = ModelClock(duration: 0)
    var focus: ModelFocus = .body { didSet { if focus != oldValue { resetCamera() } } }
    var options = ModelLookOptions.load() {
        didSet {
            guard options != oldValue else { return }
            options.save()
            restyle()
        }
    }

    @ObservationIgnored var sharedCamera: SetCamera?
    /// Called once per frame (compare uses it to keep two views in step).
    @ObservationIgnored var onTick: (() -> Void)?
    @ObservationIgnored private var initialDistances: [ModelFocus: Float] = [:]
    @ObservationIgnored private weak var view: SCNView?
    @ObservationIgnored private var scene: SCNScene?
    @ObservationIgnored private var look = ModelLook()
    @ObservationIgnored private var cameraNode = SCNNode()
    @ObservationIgnored private var initialTransforms: [ModelFocus: SCNMatrix4] = [:]
    @ObservationIgnored private var targets: [ModelFocus: SCNVector3] = [:]
    @ObservationIgnored private var viewAngles = ModelView(yaw: 25, pitch: 12)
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
    /// True when the file carries an animation.
    var hasMotion: Bool { !players.isEmpty }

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

    /// Loads the USDZ at `url`. `sidecar` is the `look.json` bytes, if any.
    /// `keepCamera` carries the camera (angles, distance, orbit target) over to a
    /// motion of the same model; `autoplay` starts the motion; `loops` sets the loop switch.
    func load(modelAt url: URL, sidecar: Data?, source: String, view start: ModelView?,
              frameRate: Double? = nil, keepCamera: Bool = false, autoplay: Bool = false,
              loops: Bool? = nil) {
        var kept: (transform: SCNMatrix4, target: SCNVector3)?
        if keepCamera, isLoaded, let node = view?.pointOfView?.presentation, let target = view?.defaultCameraController.target {
            kept = (node.transform, target)
        }
        let loaded: SCNScene
        do {
            loaded = try SCNScene(url: url, options: nil)
        } catch {
            status = "SceneKit could not read that file."
            found = []
            isLoaded = false
            return
        }
        look = ModelLook(data: sidecar)
        scene = loaded
        viewAngles = sharedCamera?.angles ?? start ?? ModelView(yaw: 25, pitch: 12)
        var lines = ["source: \(source)"]
        if sidecar == nil {
            lines.append("sidecar: none (the file is shown as it is)")
        } else {
            lines.append("sidecar: \(look.materials.count) material tones, shell width "
                + "\(look.shellWidth.map { String($0) } ?? "not given"), switch \(look.threshold)")
            lines.append("colours: \(look.coloursAreLinear ? "linear" : "sRGB"); light: "
                + (look.viewLight != nil ? "light_towards_view (view space)" : "no view light in the file"))
            if let style = look.style { lines.append("style: \(style)") }
            if let note = look.note { lines.append("note: \(note)") }
        }
        inspect(loaded, frameRate: frameRate, into: &lines)
        buildCamera(in: loaded, lines: &lines)
        found = lines
        status = "Loaded."
        isLoaded = true
        bind()
        if let kept, let view {
            cameraNode.transform = kept.transform
            view.defaultCameraController.target = kept.target
        }
        if let loops { clock.loop = loops }
        if autoplay, hasMotion { clock.seek(to: 0); clock.setPlaying(true) }
    }

    private func inspect(_ scene: SCNScene, frameRate: Double?, into lines: inout [String]) {
        entries = []
        players = []
        var shellMaterials = Set<String>()
        var materialNames = Set<String>()
        var groundNodes: [String] = []
        var skinners = 0
        var morphers: [String] = []
        var geometryCount = 0
        var textured = 0
        scene.rootNode.enumerateHierarchy { node, _ in
            if let geometry = node.geometry {
                geometryCount += 1
                let names = geometry.materials.map { $0.name ?? "" }
                materialNames.formUnion(names)
                for name in names where ModelNaming.isShell(material: name, override: look.outlineMaterial) {
                    shellMaterials.insert(name)
                }
                textured += geometry.materials.filter { Self.hasPicture($0.diffuse) || Self.hasPicture($0.emission) }.count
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
        lines.append("geometry nodes: \(geometryCount), skinned: \(skinners), textured materials: \(textured)")
        lines.append("materials: \(materialNames.sorted().joined(separator: ", "))")
        lines.append("shell material matched: \(shellMaterials.isEmpty ? "none" : shellMaterials.sorted().joined(separator: ", "))")
        lines.append("ground parts matched: \(groundNodes.isEmpty ? "none" : groundNodes.joined(separator: ", "))")
        lines.append("blend shapes (morphers with targets): \(morphers.isEmpty ? "none seen by SceneKit" : morphers.joined(separator: ", "))")

        var longest = 0.0
        for player in players {
            player.animation.usesSceneTimeBase = true
            player.animation.repeatCount = 1
            player.animation.isAppliedOnCompletion = true
            longest = max(longest, player.animation.duration)
        }
        lines.append("animation players: \(players.count), longest \(String(format: "%.2f", longest)) s")
        let previous = clock
        clock = ModelClock(duration: longest, fps: frameRate ?? 24)
        clock.speed = previous.speed
        clock.loop = previous.loop
    }

    private static func hasPicture(_ property: SCNMaterialProperty) -> Bool {
        guard let contents = property.contents else { return false }
        return !(contents is UIColor) && CFGetTypeID(contents as CFTypeRef) != CGColor.typeID
    }

    /// True when the file's materials need a light to be seen: a picture or a
    /// lit colour with no emission. Flat emission colours must not be lit, or
    /// the flat look is lost.
    private func needsLight() -> Bool {
        var lights = false
        scene?.rootNode.enumerateHierarchy { node, _ in if node.light != nil { lights = true } }
        if lights { return false }
        for entry in entries {
            for material in entry.originals {
                if Self.hasPicture(material.diffuse) { return true }
                if baseColor(of: material.diffuse) != nil, baseColor(of: material.emission) == nil,
                   material.lightingModel != .constant {
                    return true
                }
            }
        }
        return false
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
        let centre = SCNVector3((low.x + high.x) / 2, (low.y + high.y) / 2, (low.z + high.z) / 2)
        let size = SCNVector3(high.x - low.x, high.y - low.y, high.z - low.z)
        let radius = max(0.05, (size.x * size.x + size.y * size.y + size.z * size.z).squareRoot() / 2)
        lines.append(String(format: "size: %.2f × %.2f × %.2f", size.x, size.y, size.z))

        // A tall figure can be looked at head first: orbit at head height,
        // close enough that a head fills the picture.
        canFocusHead = size.y > 1.2 * max(size.x, size.z)
        let headCentre = SCNVector3(centre.x, high.y - size.y / 14, centre.z)
        let headRadius = size.y / 7 * 0.9
        let fieldOfView: Float = 35
        let tanHalf = tan(fieldOfView / 2 * .pi / 180)
        let bodyDistance = radius / tanHalf * 1.1
        let headDistance = headRadius / tanHalf * 1.15
        targets = [.body: centre, .head: headCentre]
        initialDistances = [.body: bodyDistance, .head: headDistance]

        cameraNode.removeFromParentNode()
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(fieldOfView)
        // The near plane is set for the closest look (a head), so faces can be
        // examined; the far plane covers the whole figure from afar.
        camera.zNear = Double(min(headDistance, bodyDistance)) / 400
        camera.zFar = Double(bodyDistance) * 40
        cameraNode = SCNNode()
        cameraNode.camera = camera
        let yaw = Float(viewAngles.yaw) * .pi / 180
        let pitch = Float(viewAngles.pitch) * .pi / 180
        initialTransforms = [:]
        for (which, target, distance) in [(ModelFocus.body, centre, bodyDistance), (.head, headCentre, headDistance)] {
            cameraNode.position = SCNVector3(
                target.x + distance * sin(yaw) * cos(pitch),
                target.y + distance * sin(pitch),
                target.z + distance * cos(yaw) * cos(pitch))
            cameraNode.look(at: target)
            initialTransforms[which] = cameraNode.transform
        }
        if !canFocusHead { focus = .body }
        cameraNode.transform = initialTransforms[focus] ?? initialTransforms[.body]!
        scene.rootNode.addChildNode(cameraNode)
        if needsLight() {
            // Pictures and lit colours need a light; flat emission files do not get one.
            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 900
            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .ambient
            fill.light?.intensity = 450
            cameraNode.addChildNode(key)
            cameraNode.addChildNode(fill)
            lines.append("light: none in the file, a headlight was added")
        }
    }

    // MARK: The view

    func attach(_ view: SCNView) {
        self.view = view
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = true
        bind()
        if link == nil {
            let link = CADisplayLink(target: TickProxy(self), selector: #selector(TickProxy.tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    /// Pauses, and remembers where the camera was for the next model of a set.
    func stop() {
        clock.setPlaying(false)
        if isLoaded, let angles = currentAngles() { sharedCamera?.angles = angles }
    }

    /// The camera's yaw and pitch around the orbit target, in degrees.
    func currentAngles() -> ModelView? {
        guard let view, let node = view.pointOfView?.presentation else { return nil }
        let target = view.defaultCameraController.target
        let dx = node.position.x - target.x, dy = node.position.y - target.y, dz = node.position.z - target.z
        let length = (dx * dx + dy * dy + dz * dz).squareRoot()
        guard length > 0 else { return nil }
        return ModelView(yaw: Double(atan2(dx, dz)) * 180 / .pi, pitch: Double(asin(max(-1, min(1, dy / length)))) * 180 / .pi)
    }

    func resetCamera() {
        guard let view, scene != nil else { return }
        view.allowsCameraControl = false
        cameraNode.transform = initialTransforms[focus] ?? initialTransforms[.body] ?? SCNMatrix4Identity
        view.pointOfView = cameraNode
        view.allowsCameraControl = true
        view.defaultCameraController.target = targets[focus] ?? SCNVector3Zero
    }

    /// Angles and how far in the camera is, as a multiple of the opening distance:
    /// comparable between two models of different sizes.
    func cameraState() -> CameraState? {
        guard let angles = currentAngles(), let view, let node = view.pointOfView?.presentation,
              let base = initialDistances[focus] else { return nil }
        let target = view.defaultCameraController.target
        let dx = node.position.x - target.x, dy = node.position.y - target.y, dz = node.position.z - target.z
        let distance = (dx * dx + dy * dy + dz * dz).squareRoot()
        return CameraState(yaw: angles.yaw, pitch: angles.pitch, zoom: Double(distance / max(base, 0.0001)))
    }

    func applyCamera(_ state: CameraState) {
        guard let view, let node = view.pointOfView, let base = initialDistances[focus] else { return }
        let target = view.defaultCameraController.target
        let length = base * Float(state.zoom)
        let yaw = Float(state.yaw) * .pi / 180, pitch = Float(state.pitch) * .pi / 180
        node.position = SCNVector3(target.x + length * sin(yaw) * cos(pitch),
                                   target.y + length * sin(pitch),
                                   target.z + length * cos(yaw) * cos(pitch))
        node.look(at: target)
    }

    /// Turns the camera to these angles around the current target, keeping its distance.
    func applyAngles(_ angles: ModelView) {
        guard let view, let node = view.pointOfView else { return }
        let target = view.defaultCameraController.target
        let dx = node.position.x - target.x, dy = node.position.y - target.y, dz = node.position.z - target.z
        let length = (dx * dx + dy * dy + dz * dz).squareRoot()
        guard length > 0 else { return }
        let yaw = Float(angles.yaw) * .pi / 180, pitch = Float(angles.pitch) * .pi / 180
        node.position = SCNVector3(target.x + length * sin(yaw) * cos(pitch),
                                   target.y + length * sin(pitch),
                                   target.z + length * cos(yaw) * cos(pitch))
        node.look(at: target)
    }

    private func bind() {
        guard let view, let scene else { return }
        view.scene = scene
        view.pointOfView = cameraNode
        view.allowsCameraControl = true
        let controller = view.defaultCameraController
        controller.interactionMode = .orbitTurntable
        controller.target = targets[focus] ?? SCNVector3Zero
        controller.inertiaEnabled = true
        restyle()
    }

    func tick(_ link: CADisplayLink) {
        guard let view else { return }
        defer { onTick?() }
        if !options.lightFixedToView { updateLight() }
        if options.outline == .appHull { updateHull() }
        guard !players.isEmpty else { return }
        if clock.playing { clock.advance(by: link.duration) }
        // Set every frame, so SceneKit's own clock cannot move the pose.
        view.sceneTime = clock.time
    }

    // MARK: The look

    private var toneEncoding: ToneEncoding {
        options.toneEncoding ?? (look.coloursAreLinear ? .linearAsGiven : .srgbToLinear)
    }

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
        for entry in entries where entry.isGround { entry.node.isHidden = !options.showGround }
        updateLight()
        updateHull()
    }

    private func styled(_ original: SCNMaterial, ground: Bool) -> SCNMaterial {
        let material = (original.copy() as? SCNMaterial) ?? original
        let name = original.name ?? ""
        if ModelNaming.isShell(material: name, override: look.outlineMaterial) {
            switch options.outline {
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
                material.setValue(Float(options.shellNormalsInward ? -1 : 1), forKey: "outwardSign")
                material.setValue(Float(0), forKey: "worldPerDepth")
                hullMaterials.append(material)
            case .none:
                material.colorBufferWriteMask = []
                material.writesToDepthBuffer = false
            }
            return material
        }
        if options.shading == .appToon, !ground { applyToon(to: material, original: original, name: name) }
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
        let tones = look.tones(for: name, base: baseColor(of: original.emission) ?? baseColor(of: original.diffuse))
            ?? fallback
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

    /// The light in view space: the file's `light_towards_view` as given when
    /// fixed to the view; otherwise the authoring world's direction, turned by
    /// the camera (for comparing).
    private func updateLight() {
        guard !toonMaterials.isEmpty else { return }
        var light = SIMD3<Float>(look.unitLight.map { Float($0) })
        if !options.lightFixedToView, let camera = view?.pointOfView?.presentation {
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
        let perDepth = 2 * tanHalf * Float(options.lineWidth) / Float(view.bounds.height)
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

    /// The flat colour a material property carries, or nil for a picture,
    /// black or nothing.
    private func baseColor(of property: SCNMaterialProperty) -> ModelColor? {
        guard let contents = property.contents else { return nil }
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
        return nil
    }
}
