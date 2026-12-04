import AnimationViewerKit
import SwiftUI

/// Sheets and shots: two tabs of the same grid (design section 4).
struct LibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Tab("Sheets", systemImage: "photo.on.rectangle") { LibraryTab(kind: .sheet) }
                .badge(model.newCount(.sheet))
            Tab("Shots", systemImage: "film") { LibraryTab(kind: .shot) }
                .badge(model.newCount(.shot))
        }
    }
}

/// One kind of item, grouped by subject, with the feed's state above it.
struct LibraryTab: View {
    @Environment(AppModel.self) private var model
    let kind: ItemKind
    @State private var showingSettings = false
    @State private var viewing: ViewerStart?
    @State private var query = LibraryQuery()

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]
    private var noun: String { kind == .sheet ? "sheets" : "shots" }

    var body: some View {
        NavigationStack {
            let sections = Library.sections(model.items, kind: kind, query: query, isNew: model.isNew)
            let ordered = sections.flatMap(\.items)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                    ForEach(sections) { section in
                        sectionHeader(section)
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
                    if sections.isEmpty { emptyState }
                }
                .padding(.vertical)
            }
            .refreshable { await model.refresh() }
            .searchable(text: $query.search, prompt: "Search \(noun)")
            .safeAreaInset(edge: .top, spacing: 0) {
                if let banner = model.banner { BannerView(text: banner) }
            }
            .navigationTitle(kind == .sheet ? "Sheets" : "Shots")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filterMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .fullScreenCover(item: $viewing) { start in
                if kind == .sheet {
                    SheetViewerView(items: start.items, startID: start.id)
                } else {
                    ShotViewerView(items: start.items, startID: start.id)
                }
            }
        }
    }

    private func sectionHeader(_ section: LibrarySection) -> some View {
        let fresh = section.items.filter(model.isNew).count
        return HStack {
            Text(section.title).font(.headline)
            if fresh > 0 {
                Text("\(fresh) new").font(.caption.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .padding(.horizontal)
    }

    private var filterMenu: some View {
        Menu {
            Picker("Group", selection: $query.grouping) {
                ForEach(Grouping.allCases) { Text($0.title).tag($0) }
            }
            Toggle("New only", isOn: $query.onlyNew)
            let tags = Library.tags(model.items, kind: kind)
            if !tags.isEmpty {
                Picker("Tag", selection: $query.tag) {
                    Text("All tags").tag(String?.none)
                    ForEach(tags, id: \.self) { Text($0).tag(String?.some($0)) }
                }
            }
        } label: {
            Label("Filter", systemImage: query.isFiltering
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.base == nil {
            ContentUnavailableView("No feed yet", systemImage: "network",
                                   description: Text("Add your feed address in Settings."))
        } else if model.snapshot.index == nil {
            ContentUnavailableView("Nothing to show", systemImage: "photo.on.rectangle",
                                   description: Text("Check that this phone is on the tailnet, then pull to refresh."))
        } else if query.isFiltering {
            ContentUnavailableView("Nothing matches", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text("Change the search or the filter."))
        } else {
            ContentUnavailableView("No \(noun)", systemImage: "photo.on.rectangle",
                                   description: Text("The feed lists no \(noun) yet."))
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
        .overlay(alignment: .topLeading) {
            if model.isPinned(item) {
                Image(systemName: "pin.fill").font(.caption2)
                    .padding(4).background(.regularMaterial, in: Circle()).padding(4)
                    .accessibilityLabel("Kept on this phone")
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.isNew(item) {
                Circle().fill(.tint).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(.background, lineWidth: 2))
                    .padding(6)
                    .accessibilityLabel("New")
            }
        }
        .overlay(alignment: .bottomLeading) {
            if item.kind == .shot, let clip = item.clip {
                Label(Timecode.short(seconds: clip.duration), systemImage: "play.fill")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.regularMaterial, in: Capsule())
                    .padding(4)
            }
        }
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
