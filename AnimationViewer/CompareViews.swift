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
