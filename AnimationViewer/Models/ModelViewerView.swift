import AnimationViewerKit
import SceneKit
import SwiftUI

/// What the viewer shows: the figure bundled with the app (for trying the
/// viewer with nothing private), or one model of a feed item.
enum ModelSource {
    case bundled
    case feed(item: FeedItem, model: FeedModel)
}

/// The SceneKit view, with a double tap that puts the camera back.
struct ModelSceneView: UIViewRepresentable {
    let controller: ModelViewerController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap))
        tap.numberOfTapsRequired = 2
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        controller.attach(view)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject {
        let controller: ModelViewerController
        init(controller: ModelViewerController) { self.controller = controller }
        @objc func doubleTap() { controller.resetCamera() }
    }
}

/// One model, full screen: orbit with a finger, pinch to zoom, two fingers to
/// pan, double tap to reset. Models with a motion get the shot player's
/// transport. The Look menu holds the debug routes (design 3d parts 3 and 4).
struct ModelViewerView: View {
    let source: ModelSource
    /// Shared by the models of a set; nil for a model on its own.
    var camera: SetCamera?
    /// A set's pages open only when they are the one on screen.
    var isCurrent = true
    @Environment(AppModel.self) private var model
    @State private var controller = ModelViewerController()
    @State private var poster: UIImage?
    @State private var problem: String?
    @State private var showInfo = false
    /// The motion shown: nil is the rest pose.
    @State private var motionID: String?
    @State private var fetchingMotion = false
    @State private var motionProblem: String?
    @State private var restURL: URL?
    @State private var sidecarData: Data?

    private var feedModel: FeedModel? {
        if case .feed(_, let entry) = source { return entry }
        return nil
    }

    private func motionPicker(_ entry: FeedModel) -> some View {
        Picker("Motion", selection: $motionID) {
            Text("Rest pose").tag(String?.none)
            ForEach(entry.motions) { motion in
                Text(motion.title).tag(String?.some(motion.id))
            }
        }
        .pickerStyle(.menu)
        .padding(.horizontal, 12).padding(.vertical, 2)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .disabled(!controller.isLoaded || fetchingMotion)
        .overlay { if fetchingMotion { ProgressView() } }
        .onChange(of: motionID) { _, newValue in
            Task { await show(motion: newValue) }
        }
    }

    /// Switches between the rest pose and a motion (a complete USDZ with the
    /// same mesh), keeping the camera where it is.
    private func show(motion id: String?) async {
        guard case .feed(_, let entry) = source else { return }
        controller.stop()
        guard let id, let motion = entry.motions.first(where: { $0.id == id }) else {
            if let restURL {
                controller.load(modelAt: restURL, sidecar: sidecarData, source: "feed", view: entry.view, keepCamera: true)
            }
            return
        }
        fetchingMotion = true
        defer { fetchingMotion = false }
        guard let url = await model.fullFile(file: motion.file) else {
            problemText("Couldn't fetch this motion from the feed.")
            motionID = nil
            return
        }
        controller.load(modelAt: url, sidecar: sidecarData, source: "feed, motion \(motion.title)", view: entry.view,
                        frameRate: motion.fps, keepCamera: true, autoplay: true, loops: motion.loops)
    }

    private func problemText(_ text: String) { motionProblem = text }

    private var title: String {
        switch source {
        case .bundled: "Placeholder figure"
        case .feed(_, let model): model.title
        }
    }

    var body: some View {
        ZStack {
            ModelSceneView(controller: controller).ignoresSafeArea(edges: .bottom)
            if !controller.isLoaded {
                ZStack {
                    Color(.systemBackground)
                    if let poster { Image(uiImage: poster).resizable().scaledToFit().padding() }
                    if let problem {
                        Text(problem).multilineTextAlignment(.center).padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        ProgressView("Opening the model")
                            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            VStack {
                if let entry = feedModel, !entry.motions.isEmpty { motionPicker(entry) }
                if controller.canFocusHead {
                    Picker("Orbit around", selection: $controller.focus) {
                        ForEach(ModelFocus.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    .padding(.top, 8)
                }
                Spacer()
                if controller.hasMotion {
                    ShotControls(controller: controller, onInteraction: {})
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { lookMenu } }
        .sheet(isPresented: $showInfo) { infoSheet }
        .alert("Motion", isPresented: Binding(get: { motionProblem != nil }, set: { if !$0 { motionProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(motionProblem ?? "") }
        .task(id: isCurrent) {
            if isCurrent {
                controller.sharedCamera = camera
                if !controller.isLoaded { await open() }
                if let angles = camera?.angles, controller.isLoaded { controller.applyAngles(angles) }
            } else {
                controller.stop()
            }
        }
        .onDisappear { controller.stop() }
    }

    // MARK: Opening

    private func open() async {
        switch source {
        case .bundled:
            guard let url = Bundle.main.url(forResource: "placeholder-figure_swing", withExtension: "usdz") else {
                problem = "The bundled placeholder is missing from the app."
                return
            }
            let sidecar = Bundle.main.url(forResource: "look", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
            controller.load(modelAt: url, sidecar: sidecar, source: "bundled placeholder", view: nil, frameRate: 24)
        case .feed(let item, let entry):
            if let thumb = entry.thumb ?? item.thumb, let base = model.base,
               let data = try? await model.assets.thumbnail(base: base, path: thumb.path) {
                poster = UIImage(data: data)
            }
            guard let url = await model.fullFile(file: entry.file) else {
                problem = model.offline
                    ? "This model isn't on the phone and the feed can't be reached."
                    : "Couldn't fetch the model from the feed."
                return
            }
            var sidecar: Data?
            if let look = item.look(for: entry), let lookURL = await model.fullFile(file: look) {
                sidecar = try? Data(contentsOf: lookURL)
            }
            restURL = url
            sidecarData = sidecar
            controller.load(modelAt: url, sidecar: sidecar, source: "feed", view: entry.view)
            if controller.isLoaded { model.markSeen(item) } else { problem = "SceneKit could not read this model." }
        }
    }

    // MARK: Look menu

    private var lookMenu: some View {
        @Bindable var controller = controller
        return Menu {
            Section("Look (debug routes)") {
                Picker("Outline", selection: $controller.options.outline) {
                    ForEach(OutlineRoute.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Shading", selection: $controller.options.shading) {
                    ForEach(ShadingRoute.allCases) { Text($0.rawValue).tag($0) }
                }
                if controller.options.shading == .appToon {
                    Picker("Tone colours", selection: Binding(
                        get: { controller.options.toneEncoding ?? .linearAsGiven },
                        set: { controller.options.toneEncoding = $0 })) {
                        ForEach(ToneEncoding.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Light fixed to the view", isOn: $controller.options.lightFixedToView)
                }
                if controller.options.outline == .appHull {
                    Picker("Line width", selection: $controller.options.lineWidth) {
                        ForEach([1.0, 2.0, 3.0, 4.0, 6.0], id: \.self) { Text("\(Int($0)) pt").tag($0) }
                    }
                    Toggle("Shell normals point inward", isOn: $controller.options.shellNormalsInward)
                }
                Toggle("Ground parts", isOn: $controller.options.showGround)
            }
            Button("Reset the look") { controller.options = ModelLookOptions() }
                .disabled(controller.options.isDefault)
            Button("Reset the camera") { controller.resetCamera() }
            Button("What SceneKit found") { showInfo = true }
        } label: {
            Label("Look", systemImage: "paintbrush")
        }
    }

    private var infoSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(controller.found, id: \.self) { Text($0).font(.caption.monospaced()) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("What SceneKit found")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showInfo = false } } }
        }
        .presentationDetents([.medium, .large])
    }
}
