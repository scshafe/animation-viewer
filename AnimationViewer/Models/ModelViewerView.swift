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
    @Environment(AppModel.self) private var model
    @State private var controller = ModelViewerController()
    @State private var poster: UIImage?
    @State private var problem: String?
    @State private var showInfo = false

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
        .task { await open() }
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

/// A plain list of the model items in the feed, so the viewer can be tried on
/// real models before the Models home screen exists (milestone 3 replaces it).
struct ModelDebugList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.items.filter { $0.kind == .model }
        List {
            if items.isEmpty {
                Text("The feed has no models yet.").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Section(item.title) {
                    if item.models.isEmpty { Text("No model yet").foregroundStyle(.secondary) }
                    ForEach(item.models) { entry in
                        NavigationLink {
                            ModelViewerView(source: .feed(item: item, model: entry))
                        } label: {
                            VStack(alignment: .leading) {
                                Text(entry.title)
                                Text("\(ByteCountFormatter.string(fromByteCount: entry.file.bytes, countStyle: .file)), \(entry.motions.count) motions")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Models in the feed")
    }
}
