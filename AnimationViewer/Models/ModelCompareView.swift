import AnimationViewerKit
import Observation
import SceneKit
import SwiftUI

/// One side of a comparison: a model of a set, or one export of a model.
struct CompareSide: Identifiable, Hashable {
    let id: String
    let title: String
    let file: FeedModelFile
    let motions: [FeedMotion]
    let look: FeedModelFile?

    /// The sides an item offers: its models (a set), or one model's current and
    /// earlier exports (earlier exports have no motions).
    static func sides(of item: FeedItem) -> [CompareSide] {
        if item.isSet {
            return item.models.map {
                CompareSide(id: $0.id, title: $0.title, file: $0.file, motions: $0.motions, look: item.look(for: $0))
            }
        }
        guard let entry = item.models.first else { return [] }
        let current = CompareSide(id: entry.id, title: "Now (r\(entry.revision))", file: entry.file,
                                  motions: entry.motions, look: item.look(for: entry))
        let earlier = entry.previous.sorted { $0.revision > $1.revision }.map {
            CompareSide(id: "\(entry.id)-r\($0.revision)", title: "r\($0.revision)", file: $0.file, motions: [],
                        look: item.look(for: entry))
        }
        return [current] + earlier
    }

    static func canCompare(_ item: FeedItem) -> Bool { sides(of: item).count >= 2 }
}

/// Two models turned together: one camera (turn either, both follow), one
/// clock (play, scrub, step and speed drive both).
@MainActor
@Observable
final class ModelCompareController: PlaybackControlling {
    let left = ModelViewerController()
    let right = ModelViewerController()
    var focus: ModelFocus = .body {
        didSet { left.focus = focus; right.focus = focus }
    }
    @ObservationIgnored private var lastLeft: CameraState?
    @ObservationIgnored private var lastRight: CameraState?

    init() {
        left.onTick = { [weak self] in self?.tick() }
    }

    var isPlaying: Bool { left.isPlaying }
    var currentTime: Double { left.currentTime }
    var duration: Double { max(left.duration, right.duration) }
    var fps: Double { left.fps }
    var isLocal: Bool { true }
    var speed: Double { left.speed }
    var loop: Bool {
        get { left.loop }
        set { left.loop = newValue; right.loop = newValue }
    }
    var hasMotion: Bool { left.hasMotion || right.hasMotion }
    var canFocusHead: Bool { left.canFocusHead && right.canFocusHead }

    func togglePlay() {
        let play = !left.isPlaying
        if left.isPlaying != play { left.togglePlay() }
        if right.isPlaying != play { right.togglePlay() }
    }
    func step(_ frames: Int) { left.step(frames); right.step(frames) }
    func beginScrub() { left.beginScrub(); right.beginScrub() }
    func scrub(to seconds: Double) { left.scrub(to: seconds); right.scrub(to: seconds) }
    func endScrub() { left.endScrub(); right.endScrub() }
    func setSpeed(_ value: Double) { left.setSpeed(value); right.setSpeed(value) }

    func stop() {
        left.stop()
        right.stop()
    }

    /// Whichever camera moved is copied to the other; the clocks are kept equal.
    private func tick() {
        if let a = left.cameraState(), let b = right.cameraState() {
            if let last = lastLeft, !a.isClose(to: last) {
                right.applyCamera(a)
                lastLeft = a
                lastRight = right.cameraState() ?? a
            } else if let last = lastRight, !b.isClose(to: last) {
                left.applyCamera(b)
                lastRight = b
                lastLeft = left.cameraState() ?? b
            } else {
                lastLeft = a
                lastRight = b
            }
        }
        if left.hasMotion, right.hasMotion, abs(right.currentTime - left.currentTime) > 0.0001 {
            right.scrub(to: left.currentTime)
        }
    }
}

struct ModelCompareView: View {
    let item: FeedItem
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var controller = ModelCompareController()
    @State private var leftID: String
    @State private var rightID: String
    @State private var motionID: String?
    @State private var failure: String?
    @State private var loading = true

    private let sides: [CompareSide]

    init(item: FeedItem) {
        self.item = item
        let sides = CompareSide.sides(of: item)
        self.sides = sides
        _leftID = State(initialValue: sides.first?.id ?? "")
        _rightID = State(initialValue: sides.dropFirst().first?.id ?? "")
    }

    private var left: CompareSide? { sides.first { $0.id == leftID } }
    private var right: CompareSide? { sides.first { $0.id == rightID } }

    /// Motions both sides have, by id.
    private var commonMotions: [FeedMotion] {
        guard let left, let right else { return [] }
        let ids = Set(right.motions.map(\.id))
        return left.motions.filter { ids.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 8) {
                    let layout = verticalSizeClass == .compact
                        ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 2))
                    layout {
                        pane(controller.left, title: left?.title ?? "")
                        pane(controller.right, title: right?.title ?? "")
                    }
                    if controller.hasMotion {
                        ShotControls(controller: controller, onInteraction: {}).padding(.bottom, 8)
                    }
                }
                if let failure {
                    Text(failure).foregroundStyle(.white).multilineTextAlignment(.center).padding()
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                } else if loading {
                    ProgressView("Loading both models").tint(.white).foregroundStyle(.white)
                }
            }
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .principal) { pickers }
            }
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .task { await loadBoth() }
        .onChange(of: leftID) { _, _ in Task { await loadBoth(keepCamera: true) } }
        .onChange(of: rightID) { _, _ in Task { await loadBoth(keepCamera: true) } }
        .onChange(of: motionID) { _, _ in Task { await loadBoth(keepCamera: true) } }
        .onDisappear { controller.stop() }
    }

    private func pane(_ side: ModelViewerController, title: String) -> some View {
        ModelSceneView(controller: side)
            .overlay(alignment: .topLeading) {
                Text(title).font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule()).padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var pickers: some View {
        HStack(spacing: 10) {
            Picker("Left", selection: $leftID) {
                ForEach(sides) { Text($0.title).tag($0.id) }
            }
            Picker("Right", selection: $rightID) {
                ForEach(sides) { Text($0.title).tag($0.id) }
            }
            if !commonMotions.isEmpty {
                Picker("Motion", selection: $motionID) {
                    Text("Rest pose").tag(String?.none)
                    ForEach(commonMotions) { Text($0.title).tag(String?.some($0.id)) }
                }
            }
            if controller.canFocusHead {
                Picker("Orbit", selection: $controller.focus) {
                    ForEach(ModelFocus.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
        .pickerStyle(.menu)
        .tint(.white)
    }

    private func loadBoth(keepCamera: Bool = false) async {
        guard let left, let right else { return }
        failure = nil
        loading = true
        defer { loading = false }
        async let a = open(left, into: controller.left, keepCamera: keepCamera)
        async let b = open(right, into: controller.right, keepCamera: keepCamera)
        let results = await [a, b]
        if results.contains(false) {
            failure = model.offline
                ? "Both models have to be on this phone to compare them. Check that it is on the tailnet, then try again."
                : "Couldn't open one of the models."
        }
    }

    private func open(_ side: CompareSide, into target: ModelViewerController, keepCamera: Bool) async -> Bool {
        let motion = side.motions.first { $0.id == motionID }
        guard let url = await model.fullFile(file: motion?.file ?? side.file) else { return false }
        var sidecar: Data?
        if let look = side.look, let lookURL = await model.fullFile(file: look) {
            sidecar = try? Data(contentsOf: lookURL)
        }
        target.load(modelAt: url, sidecar: sidecar, source: "compare: \(side.title)", view: nil,
                    frameRate: motion?.fps, keepCamera: keepCamera, autoplay: motion != nil, loops: motion?.loops)
        return target.isLoaded
    }
}
