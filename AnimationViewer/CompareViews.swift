import AVFoundation
import AnimationViewerKit
import SwiftUI

/// Which two revisions are being compared.
private struct RevisionPair: Hashable {
    var before: Int
    var after: Int
}

/// Two menus to pick the revisions; the default is the previous one against
/// the current one.
private struct RevisionPickers: View {
    let revisions: [FeedRevision]
    @Binding var pair: RevisionPair

    var body: some View {
        HStack(spacing: 16) {
            Picker("Before", selection: $pair.before) {
                ForEach(revisions, id: \.revision) { Text("Before: r\($0.revision)").tag($0.revision) }
            }
            Picker("After", selection: $pair.after) {
                ForEach(revisions, id: \.revision) { Text("After: r\($0.revision)").tag($0.revision) }
            }
        }
        .pickerStyle(.menu)
        .tint(.white)
    }
}

private func initialPair(_ page: FeedPage) -> RevisionPair {
    let defaults = page.defaultComparison
    return RevisionPair(before: defaults?.before.revision ?? page.revision,
                        after: defaults?.after.revision ?? page.revision)
}

private func notOnPhone() -> String {
    "Both renders have to be on this phone to compare them. Check that it is on the tailnet, then try again."
}

/// Two renders of one sheet in the same place: drag the line to wipe between
/// them, or flip; pan and zoom move both together.
struct CompareSheetView: View {
    let page: FeedPage
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pair: RevisionPair
    @State private var wipe = 0.5
    @State private var flip = false
    @State private var showingBefore = true
    @State private var before: LoadedSheet?
    @State private var after: LoadedSheet?
    @State private var failure: String?

    init(page: FeedPage) {
        self.page = page
        _pair = State(initialValue: initialPair(page))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let before, let after {
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        CompareImages(before: before, after: after, mode: flip ? .flip : .wipe,
                                      wipe: wipe, showingBefore: showingBefore)
                        if !flip {
                            Rectangle().fill(.white).frame(width: 2)
                                .offset(x: geometry.size.width * wipe - 1)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .ignoresSafeArea()
            } else if let failure {
                Text(failure).foregroundStyle(.white).multilineTextAlignment(.center).padding()
            } else {
                ProgressView("Loading both renders").tint(.white).foregroundStyle(.white)
            }
        }
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .preferredColorScheme(.dark)
        .task(id: pair) { await load() }
    }

    private var topBar: some View {
        HStack {
            Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
                .labelStyle(.iconOnly).font(.title2)
            Spacer()
            RevisionPickers(revisions: page.revisions, pair: $pair)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            Picker("Mode", selection: $flip) {
                Text("Wipe").tag(false)
                Text("Flip").tag(true)
            }
            .pickerStyle(.segmented)
            if flip {
                Button(showingBefore ? "Showing before (r\(pair.before)): tap for after" :
                        "Showing after (r\(pair.after)): tap for before") {
                    showingBefore.toggle()
                }
                .buttonStyle(.borderedProminent)
            } else {
                HStack {
                    Text("r\(pair.before)").font(.caption)
                    Slider(value: $wipe, in: 0...1)
                    Text("r\(pair.after)").font(.caption)
                }
            }
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.55))
    }

    private func load() async {
        failure = nil
        before = nil
        after = nil
        guard let older = page.revisions.first(where: { $0.revision == pair.before }),
              let newer = page.revisions.first(where: { $0.revision == pair.after }),
              let olderURL = await model.fullFile(file: older.file),
              let newerURL = await model.fullFile(file: newer.file) else {
            if !Task.isCancelled { failure = notOnPhone() }
            return
        }
        let pixels = Int(UIScreen.main.bounds.size.height * UIScreen.main.scale)
        let decoded = await Task.detached(priority: .userInitiated) {
            (LoadedSheet.load(url: olderURL, previewPixels: pixels), LoadedSheet.load(url: newerURL, previewPixels: pixels))
        }.value
        if Task.isCancelled { return }
        if let first = decoded.0, let second = decoded.1 {
            before = first
            after = second
        } else {
            failure = "Couldn't open one of the renders."
        }
    }
}

/// Two renders of one shot side by side (stacked in portrait), one transport.
struct CompareShotView: View {
    let page: FeedPage
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var pair: RevisionPair
    @State private var controller: CompareController?
    @State private var failure: String?

    init(page: FeedPage) {
        self.page = page
        _pair = State(initialValue: initialPair(page))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller {
                let layout = verticalSizeClass == .compact
                    ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 2))
                layout {
                    labelled("Before: r\(pair.before)", player: controller.olderPlayer, controller)
                    labelled("After: r\(pair.after)", player: controller.newerPlayer, controller)
                }
                .padding(.top, 56)
                .padding(.bottom, 150)
                .ignoresSafeArea(edges: .horizontal)
                if controller.failed {
                    Text("Couldn't open one of the renders.\n\(controller.failureDetail)")
                        .foregroundStyle(.white).multilineTextAlignment(.center)
                }
                ShotControls(controller: controller, onInteraction: {})
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } else if let failure {
                Text(failure).foregroundStyle(.white).multilineTextAlignment(.center).padding()
            } else {
                ProgressView("Loading both renders").tint(.white).foregroundStyle(.white)
            }
        }
        .overlay(alignment: .top) {
            HStack {
                Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).font(.title2)
                Spacer()
                RevisionPickers(revisions: page.revisions, pair: $pair)
            }
            .foregroundStyle(.white)
            .padding()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .task(id: pair) { await load() }
        .onDisappear {
            controller?.stop()
            controller = nil
        }
    }

    private func labelled(_ title: String, player: AVPlayer, _ controller: CompareController) -> some View {
        ZStack(alignment: .topLeading) {
            PlayerSurface(player: player) { controller.togglePlay() }
            Text(title).font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.6), in: Capsule())
                .foregroundStyle(.white)
                .padding(6)
                .allowsHitTesting(false)
        }
    }

    private func load() async {
        controller?.stop()
        controller = nil
        failure = nil
        guard let older = page.revisions.first(where: { $0.revision == pair.before }),
              let newer = page.revisions.first(where: { $0.revision == pair.after }),
              let olderURL = await model.fullFile(file: older.file),
              let newerURL = await model.fullFile(file: newer.file) else {
            if !Task.isCancelled { failure = notOnPhone() }
            return
        }
        if Task.isCancelled { return }
        let made = CompareController(fps: page.clip?.fps ?? 24, duration: page.clip?.duration ?? 0)
        controller = made
        made.load(older: olderURL, newer: newerURL)
    }
}
