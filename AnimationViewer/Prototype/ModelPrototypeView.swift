import AnimationViewerKit
import SceneKit
import SwiftUI

// THROWAWAY PROTOTYPE (docs/design-3d.md, milestone 0). Lives on the branch
// proto-3d only; not for main.

struct ModelSceneView: UIViewRepresentable {
    let controller: ModelPrototypeController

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
        let controller: ModelPrototypeController
        init(controller: ModelPrototypeController) { self.controller = controller }
        @objc func doubleTap() { controller.resetCamera() }
    }
}

struct ModelPrototypeView: View {
    @State private var controller = ModelPrototypeController()

    var body: some View {
        VStack(spacing: 0) {
            ModelSceneView(controller: controller)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ShotControls(controller: controller, onInteraction: {})
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { panel }
                    .padding()
            }
            .frame(maxHeight: 320)
        }
        .navigationTitle("3D prototype")
        .navigationBarTitleDisplayMode(.inline)
        .task { await controller.loadBundled() }
        .onDisappear { controller.stop() }
    }

    @ViewBuilder private var panel: some View {
        Text("Throwaway prototype (docs/design-3d.md). Drag to orbit, pinch to zoom, two fingers to pan, double tap to reset.")
            .font(.footnote).foregroundStyle(.secondary)
        HStack {
            TextField("Model address (https://…/name.usdz)", text: $controller.address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await controller.loadAddress() } }
            Button("Load") { Task { await controller.loadAddress() } }
                .disabled(controller.loading)
        }
        HStack {
            Button("Bundled placeholder") { Task { await controller.loadBundled() } }
            Spacer()
            Button("Reset view") { controller.resetCamera() }
        }
        Text(controller.status).font(.callout)

        Picker("Outline", selection: $controller.outline) {
            ForEach(PrototypeOutline.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        if controller.outline == .appHull {
            VStack(alignment: .leading) {
                Text("Line width \(controller.lineWidth, specifier: "%.1f") pt").font(.caption)
                Slider(value: $controller.lineWidth, in: 0.5...10)
                Toggle("Shell normals point inward (turn off if the line goes the wrong way)",
                       isOn: $controller.shellNormalsInward)
                    .font(.caption)
            }
        }
        Picker("Shading", selection: $controller.shading) {
            ForEach(PrototypeShading.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        if controller.shading == .appToon {
            Picker("Tone colours", selection: $controller.toneEncoding) {
                ForEach(ToneEncoding.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle("Light fixed to the view (the file's view-space light); off: the older world direction",
                   isOn: $controller.lightFixedToView)
                .font(.caption)
        }
        Toggle("Ground parts", isOn: $controller.showGround)

        if !controller.found.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("What SceneKit found").font(.caption.bold())
                ForEach(controller.found, id: \.self) { Text($0).font(.caption2.monospaced()) }
            }
        }
    }
}
