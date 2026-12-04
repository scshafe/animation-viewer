import AnimationViewerKit
import SwiftUI

/// Full screen, black, one sheet per page; swipe for the next or previous
/// sheet in the grid's order. Only the page on screen downloads its file.
struct SheetViewerView: View {
    @Environment(AppModel.self) private var model
    let items: [FeedItem]
    @State private var selection: String
    @State private var showingInfo = false
    @State private var comparing: FeedItem?
    @Environment(\.dismiss) private var dismiss

    init(items: [FeedItem], startID: String) {
        self.items = items
        _selection = State(initialValue: startID)
    }

    private var current: FeedItem? { items.first { $0.id == selection } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $selection) {
                ForEach(items) { item in
                    SheetPage(item: item, isCurrent: item.id == selection)
                        .tag(item.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            HStack {
                Button("Close", systemImage: "xmark.circle.fill") { dismiss() }
                Spacer()
                if let current {
                    Button(model.isPinned(current) ? "Unpin" : "Keep on this phone",
                           systemImage: model.isPinned(current) ? "pin.fill" : "pin") {
                        Task { await model.togglePin(current) }
                    }
                }
                if let current, current.defaultComparison != nil {
                    Button("Compare with an earlier render", systemImage: "square.split.2x1") { comparing = current }
                }
                Button("Info", systemImage: "info.circle") { showingInfo = true }
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(.white)
            .padding()
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $comparing) { CompareSheetView(item: $0) }
        .sheet(isPresented: $showingInfo) {
            if let current { SheetInfoView(item: current).presentationDetents([.medium]) }
        }
    }
}

private struct SheetPage: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    let isCurrent: Bool
    @State private var thumbnail: UIImage?
    @State private var sheet: LoadedSheet?
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let sheet {
                ZoomableImage(sheet: sheet)
            } else if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFit()
            }
            if sheet == nil {
                if let failure {
                    VStack(spacing: 8) {
                        Text(failure).font(.headline).multilineTextAlignment(.center)
                        Button("Try again") { Task { await load() } }.buttonStyle(.bordered)
                    }
                    .foregroundStyle(.white)
                    .padding().background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    ProgressView().tint(.white)
                }
            }
        }
        .task(id: item.thumb.path) {
            guard let base = model.base,
                  let data = try? await model.assets.thumbnail(base: base, path: item.thumb.path) else { return }
            thumbnail = UIImage(data: data)
        }
        .task(id: isCurrent) {
            if isCurrent { model.markSeen(item) }
            if isCurrent, sheet == nil { await load() }
        }
    }

    private func load() async {
        failure = nil
        guard let url = await model.fullFile(for: item) else {
            if !Task.isCancelled {
                failure = model.hasFile(item)
                    ? "Couldn't open this sheet"
                    : "Not on this phone, and the feed can't be reached. Check that this phone is on the tailnet."
            }
            return
        }
        let pixels = Int(UIScreen.main.bounds.size.height * UIScreen.main.scale)
        let decoded = await Task.detached(priority: .userInitiated) {
            LoadedSheet.load(url: url, previewPixels: pixels)
        }.value
        if let decoded {
            sheet = decoded
        } else if !Task.isCancelled {
            failure = "Couldn't open this sheet"
        }
    }
}

private struct SheetInfoView: View {
    let item: FeedItem

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Title", value: item.title)
                if let subject = item.subject { LabeledContent("Subject", value: subject) }
                LabeledContent("Added", value: item.created.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Revision", value: "\(item.revision)")
                LabeledContent("Pixels", value: "\(item.file.width) × \(item.file.height)")
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.file.bytes, countStyle: .file))
            }
            .navigationTitle("Sheet")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
