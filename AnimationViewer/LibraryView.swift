import AnimationViewerKit
import SwiftUI

/// The sheets, grouped by subject, with the feed's state above them.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var showingSettings = false
    @State private var viewing: ViewerStart?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        NavigationStack {
            let sheets = Library.sections(model.items, kind: .sheet)
            let ordered = sheets.flatMap(\.items)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                    ForEach(sheets) { section in
                        Text(section.title).font(.headline).padding(.horizontal)
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(section.items) { item in
                                Button {
                                    viewing = ViewerStart(items: ordered, id: item.id)
                                } label: {
                                    ThumbnailView(item: item)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(item.title)
                            }
                        }
                        .padding(.horizontal)
                    }
                    if sheets.isEmpty { emptyState }
                }
                .padding(.vertical)
            }
            .refreshable { await model.refresh() }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = model.banner { BannerView(text: banner) }
            }
            .navigationTitle("Sheets")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .fullScreenCover(item: $viewing) { start in
                SheetViewerView(items: start.items, startID: start.id)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.base == nil {
            ContentUnavailableView("No feed yet", systemImage: "network",
                                   description: Text("Add your feed address in Settings."))
        } else if model.snapshot.index == nil {
            ContentUnavailableView("Nothing to show", systemImage: "photo.on.rectangle",
                                   description: Text("Check that this phone is on the tailnet, then pull to refresh."))
        } else {
            ContentUnavailableView("No sheets", systemImage: "photo.on.rectangle",
                                   description: Text("The feed lists no sheets yet."))
        }
    }
}

struct ViewerStart: Identifiable {
    let items: [FeedItem]
    let id: String
}

private struct BannerView: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.regularMaterial)
    }
}

/// A thumbnail from the cache or the feed, at the item's own proportions.
struct ThumbnailView: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ProgressView()
            }
        }
        .aspectRatio(CGFloat(item.thumb.width) / CGFloat(max(item.thumb.height, 1)), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .bottomTrailing) {
            // Out of reach: the feed isn't answering and this sheet isn't saved.
            if model.offline, !model.hasFile(item) {
                Image(systemName: "icloud.slash")
                    .font(.caption)
                    .padding(4)
                    .background(.regularMaterial, in: Circle())
                    .padding(4)
                    .accessibilityLabel("Not available offline")
            }
        }
        .task(id: item.thumb.path) {
            guard let base = model.base,
                  let data = try? await model.assets.thumbnail(base: base, path: item.thumb.path) else { return }
            image = UIImage(data: data)
        }
    }
}
