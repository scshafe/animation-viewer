import AnimationViewerKit
import SwiftUI

/// Full screen, black, one shot per page; swipe for the next or previous shot
/// in the grid's order. Only the page on screen plays.
struct ShotViewerView: View {
    @Environment(AppModel.self) private var model
    let pages: [FeedPage]
    @State private var selection: String
    @State private var comparing: FeedPage?
    @Environment(\.dismiss) private var dismiss

    init(pages: [FeedPage], startID: String) {
        self.pages = pages
        _selection = State(initialValue: startID)
    }

    private var current: FeedPage? { pages.first { $0.id == selection } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(pages) { page in
                    ShotPage(page: page, isCurrent: page.id == selection)
                        .tag(page.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            HStack {
                Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly)
                Spacer()
                if let current {
                    Button(model.isPinned(current) ? "Unpin" : "Keep on this phone",
                           systemImage: model.isPinned(current) ? "pin.fill" : "pin") {
                        Task { await model.togglePin(current) }
                    }
                    .labelStyle(.iconOnly)
                }
                if let current, current.defaultComparison != nil {
                    Button("Compare with an earlier render", systemImage: "square.split.2x1") { comparing = current }
                        .labelStyle(.iconOnly)
                }
            }
            .font(.title2)
            .foregroundStyle(.white)
            .padding()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .fullScreenCover(item: $comparing) { CompareShotView(page: $0) }
    }
}

private struct ShotPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let page: FeedPage
    let isCurrent: Bool

    @State private var controller: PlayerController?
    @State private var thumbnail: UIImage?
    @State private var showDetail = false
    @State private var controlsShown = true
    @State private var hideTask: Task<Void, Never>?

    /// In landscape the controls step aside for the picture.
    private var landscape: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            if let controller {
                if controller.currentTime == 0, !controller.isPlaying, let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit()
                }
                PlayerSurface(player: controller.player) { tapped(controller) }
                if controller.failed {
                    message(controller.failureMessage,
                            "Hold to see the technical line. Also in Settings.")
                        .onLongPressGesture { showDetail = true }
                        .alert("Technical line", isPresented: $showDetail) {
                            Button("OK", role: .cancel) {}
                        } message: { Text(controller.failureDetail) }
                }
                if controlsShown || !landscape {
                    ShotControls(controller: controller, onInteraction: { reveal(controller) })
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            } else if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFit()
            }
        }
        .task(id: page.thumb.path) {
            guard let base = model.base,
                  let data = try? await model.assets.thumbnail(base: base, path: page.thumb.path) else { return }
            thumbnail = UIImage(data: data)
        }
        .task(id: isCurrent) {
            if isCurrent {
                let made = PlayerController(page: page)
                controller = made
                await made.start(model: model)
            } else {
                controller?.stop()
                controller = nil
            }
        }
        .onDisappear {
            controller?.stop()
            controller = nil
        }
    }

    private func tapped(_ controller: PlayerController) {
        if landscape, !controlsShown {
            reveal(controller)
        } else {
            controller.togglePlay()
            reveal(controller)
        }
    }

    /// Shows the controls; in landscape they hide again after a few seconds of playing.
    private func reveal(_ controller: PlayerController) {
        controlsShown = true
        hideTask?.cancel()
        guard landscape else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, controller.isPlaying { controlsShown = false }
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.headline)
            Text(detail).font(.footnote).multilineTextAlignment(.center)
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .padding()
    }
}

struct ShotControls<Controller: PlaybackControlling>: View {
    let controller: Controller
    let onInteraction: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(Timecode.string(seconds: controller.currentTime, fps: controller.fps))
                    .monospacedDigit()
                Spacer()
                Text(Timecode.short(seconds: controller.duration)).monospacedDigit()
            }
            .font(.caption)
            Slider(
                value: Binding(get: { controller.currentTime }, set: { controller.scrub(to: $0) }),
                in: 0...max(controller.duration, 0.01),
                onEditingChanged: { editing in
                    if editing { controller.beginScrub() } else { controller.endScrub() }
                    onInteraction()
                })
            HStack(spacing: 28) {
                Toggle(isOn: Binding(get: { controller.loop }, set: { controller.loop = $0 })) { Label("Loop", systemImage: "repeat") }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                StepButton(systemImage: "backward.frame.fill", label: "Previous frame",
                           enabled: controller.isLocal) {
                    controller.step(-1)
                    onInteraction()
                }
                Button {
                    controller.togglePlay()
                    onInteraction()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill").font(.title)
                }
                .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
                StepButton(systemImage: "forward.frame.fill", label: "Next frame",
                           enabled: controller.isLocal) {
                    controller.step(1)
                    onInteraction()
                }
                Menu {
                    Picker("Speed", selection: Binding(get: { controller.speed }, set: { controller.setSpeed($0) })) {
                        ForEach(PlaybackSpeed.all, id: \.self) { Text(PlaybackSpeed.label($0)).tag($0) }
                    }
                } label: {
                    Text(PlaybackSpeed.label(controller.speed)).monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity)
            if !controller.isLocal {
                Text("Frame stepping is available once the shot has finished downloading.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.55))
    }
}

/// Steps one frame when pressed and keeps stepping while held.
private struct StepButton: View {
    let systemImage: String
    let label: String
    let enabled: Bool
    let step: () -> Void
    @State private var repeating: Task<Void, Never>?

    var body: some View {
        Image(systemName: systemImage)
            .font(.title2)
            .opacity(enabled ? 1 : 0.35)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 600, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
                repeating?.cancel()
                guard pressing, enabled else { return }
                step()
                repeating = Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    while !Task.isCancelled {
                        step()
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                }
            })
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if enabled { step() } }
    }
}
