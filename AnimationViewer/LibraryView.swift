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
    @State private var opened: FeedItem?
    @State private var query = LibraryQuery()

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]
    private var noun: String { kind == .sheet ? "sheets" : "shots" }

    var body: some View {
        NavigationStack {
            let sections = Library.sections(model.items, kind: kind, query: query, isNew: model.isNew)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                    ForEach(sections) { section in
                        if !(sections.count == 1 && section.title == "Ungrouped") { sectionHeader(section) }
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(section.items) { item in
                                Button { open(item) } label: {
                                    ThumbnailView(
                                        thumb: item.thumb ?? FeedThumb(path: "", width: 1, height: 1), isNew: model.isNew(item),
                                        pinned: model.isPinnedAny(item),
                                        duration: item.kind == .shot ? item.pages.first?.clip?.duration : nil,
                                        pageCount: item.allPages.count,
                                        unavailable: model.offline && !model.hasAnyFile(item))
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
            .navigationDestination(item: $opened) { ItemPagesView(item: $0) }
            .fullScreenCover(item: $viewing) { start in
                if start.video {
                    ShotViewerView(pages: start.pages, startID: start.id)
                } else {
                    SheetViewerView(pages: start.pages, startID: start.id)
                }
            }
        }
    }

    /// A single picture or clip opens at once; a folder opens its pages.
    private func open(_ item: FeedItem) {
        model.markSeen(item)
        if item.isSinglePage {
            viewing = ViewerStart(pages: item.pages, id: item.pages[0].id, video: item.kind == .shot)
        } else {
            opened = item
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
    let pages: [FeedPage]
    let id: String
    /// Clips (the shot viewer) rather than pictures (the sheet viewer).
    let video: Bool
}

/// What is inside a sheet or a shot: its pages (a shot's clips and stills).
struct ItemPagesView: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    @State private var viewing: ViewerStart?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section(item.kind == .shot ? "Clips" : nil, item.pages, video: item.kind == .shot)
                if !item.stills.isEmpty { section("Frames", item.stills, video: false) }
            }
            .padding(.vertical)
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(model.isPinnedAll(item) ? "Unpin all" : "Keep all on this phone",
                       systemImage: model.isPinnedAll(item) ? "pin.fill" : "pin") {
                    Task { await model.togglePinAll(item) }
                }
            }
        }
        .onAppear { model.markSeen(item) }
        .fullScreenCover(item: $viewing) { start in
            if start.video {
                ShotViewerView(pages: start.pages, startID: start.id)
            } else {
                SheetViewerView(pages: start.pages, startID: start.id)
            }
        }
    }

    private func section(_ title: String?, _ pages: [FeedPage], video: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).padding(.horizontal) }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(pages) { page in
                    Button { viewing = ViewerStart(pages: pages, id: page.id, video: video) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ThumbnailView(
                                thumb: page.thumb, isNew: false, pinned: model.isPinned(page),
                                duration: page.clip?.duration, pageCount: 1,
                                unavailable: model.offline && !model.hasFile(page))
                            Text(page.title).font(.caption).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.title)
                }
            }
            .padding(.horizontal)
        }
    }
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

/// A thumbnail from the cache or the feed, at its own proportions, with the
/// marks the grids share.
struct ThumbnailView: View {
    @Environment(AppModel.self) private var model
    let thumb: FeedThumb
    var isNew = false
    var pinned = false
    /// A clip's length, for a play badge.
    var duration: Double?
    /// How many pictures or clips are inside; shown when more than one.
    var pageCount = 1
    /// Out of reach: the feed isn't answering and nothing of it is saved.
    var unavailable = false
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
        .aspectRatio(CGFloat(thumb.width) / CGFloat(max(thumb.height, 1)), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .topLeading) {
            if pinned {
                Image(systemName: "pin.fill").font(.caption2)
                    .padding(4).background(.regularMaterial, in: Circle()).padding(4)
                    .accessibilityLabel("Kept on this phone")
            }
        }
        .overlay(alignment: .topTrailing) {
            if isNew {
                Circle().fill(.tint).frame(width: 12, height: 12)
                    .overlay(Circle().stroke(.background, lineWidth: 2))
                    .padding(6)
                    .accessibilityLabel("New")
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let duration {
                badge(Timecode.short(seconds: duration), systemImage: "play.fill")
            } else if pageCount > 1 {
                badge("\(pageCount)", systemImage: "square.stack")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if unavailable {
                Image(systemName: "icloud.slash")
                    .font(.caption)
                    .padding(4)
                    .background(.regularMaterial, in: Circle())
                    .padding(4)
                    .accessibilityLabel("Not available offline")
            }
        }
        .task(id: thumb.path) {
            guard let base = model.base,
                  let data = try? await model.assets.thumbnail(base: base, path: thumb.path) else { return }
            image = UIImage(data: data)
        }
    }

    private func badge(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.regularMaterial, in: Capsule())
            .padding(4)
    }
}
