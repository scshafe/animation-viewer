import AnimationViewerKit
import SwiftUI

/// Models are home (docs/design-3d.md part 1.1): the grid of models and sets,
/// with sheets that have no model yet as poster tiles. Finished shots stay
/// video, in the second tab.
struct LibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Tab("Models", systemImage: "cube") { LibraryTab(kinds: [.model, .sheet]) }
                .badge(model.newCount([.model, .sheet]))
            Tab("Shots", systemImage: "film") { LibraryTab(kinds: [.shot]) }
                .badge(model.newCount(.shot))
        }
    }
}

/// The items of some kinds, grouped by subject, with the feed's state above it.
struct LibraryTab: View {
    @Environment(AppModel.self) private var model
    let kinds: Set<ItemKind>
    @State private var showingSettings = false
    @State private var viewing: ViewerStart?
    @State private var opened: FeedItem?
    @State private var turning: FeedItem?
    @State private var poster: FeedItem?
    @State private var query = LibraryQuery()

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]
    private var modelsHome: Bool { kinds.contains(.model) }
    private var noun: String { modelsHome ? "models" : "shots" }

    var body: some View {
        NavigationStack {
            let sections = Library.sections(model.items, kinds: kinds, query: query, isNew: model.isNew)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                    ForEach(sections) { section in
                        if !(sections.count == 1 && section.title == "Ungrouped") { sectionHeader(section) }
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(section.items) { item in
                                Button { open(item) } label: {
                                    ItemTile(item: item)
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
            .navigationTitle(modelsHome ? "Models" : "Shots")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { filterMenu }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .navigationDestination(item: $opened) { ItemPagesView(item: $0) }
            .fullScreenCover(item: $turning) { ModelSetView(item: $0) }
            .sheet(item: $poster) { PosterView(item: $0) }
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
        if item.kind == .model {
            if item.hasModel {
                turning = item
            } else if item.pages.isEmpty {
                model.markSeen(item)
                poster = item
            } else {
                model.markSeen(item)
                opened = item
            }
            return
        }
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
            if modelsHome { Toggle("Has a model", isOn: $query.onlyWithModel) }
            let tags = Library.tags(model.items, kinds: kinds)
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
            ContentUnavailableView("No \(noun)", systemImage: modelsHome ? "cube" : "film",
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

/// What is inside a sheet, a shot or a model's companions: its pages (a shot's clips and stills).
struct ItemPagesView: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    @State private var viewing: ViewerStart?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if item.kind == .model {
                    section("Video", item.pages.filter { $0.clip != nil }, video: true)
                    section("Pictures", item.pages.filter { $0.clip == nil }, video: false)
                } else {
                    section(item.kind == .shot ? "Clips" : nil, item.pages, video: item.kind == .shot)
                }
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

    @ViewBuilder private func section(_ title: String?, _ pages: [FeedPage], video: Bool) -> some View {
        if !pages.isEmpty { sectionBody(title, pages, video: video) }
    }

    private func sectionBody(_ title: String?, _ pages: [FeedPage], video: Bool) -> some View {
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

/// A grid tile: the poster (or a flat tile with the title when there is none),
/// the shared marks, and "No model yet" on what is only a picture so far.
struct ItemTile: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let thumb = item.thumb {
                    ThumbnailView(
                        thumb: thumb, isNew: model.isNew(item), pinned: model.isPinnedAny(item),
                        duration: item.kind == .shot ? item.pages.first?.clip?.duration : nil,
                        pageCount: item.kind == .model ? item.models.count : item.allPages.count,
                        unavailable: model.offline && !model.hasAnyFile(item))
                } else {
                    flat
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.kind == .sheet || item.isNoModelYet {
                    Text("No model yet").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule()).padding(4)
                }
            }
            if item.kind == .model {
                Text(item.title).font(.caption).lineLimit(1)
            }
        }
    }

    private var flat: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary)
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .topTrailing) {
            if model.isNew(item) {
                Circle().fill(.tint).frame(width: 12, height: 12).padding(6).accessibilityLabel("New")
            }
        }
    }
}

/// An item the library has no model for yet: its poster, large, and the plain words.
struct PosterView: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 16) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "cube").font(.system(size: 64)).foregroundStyle(.secondary)
            }
            Text(item.title).font(.title3.weight(.semibold))
            Text("No model yet").foregroundStyle(.secondary)
        }
        .padding()
        .presentationDetents([.medium, .large])
        .task {
            guard let thumb = item.thumb, let base = model.base,
                  let data = try? await model.assets.thumbnail(base: base, path: thumb.path) else { return }
            image = UIImage(data: data)
        }
    }
}

/// A model, or a set of them to swipe between. The camera angle carries over
/// from one to the next; the pin keeps the models (and fetched motions) on the phone.
struct ModelSetView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem
    @State private var selection: String
    @State private var camera = SetCamera()
    @State private var companions = false
    @State private var comparing = false

    init(item: FeedItem) {
        self.item = item
        _selection = State(initialValue: item.models.first?.id ?? "")
    }

    var body: some View {
        NavigationStack {
            Group {
                if item.isSet {
                    TabView(selection: $selection) {
                        ForEach(item.models) { entry in
                            ModelViewerView(source: .feed(item: item, model: entry), camera: camera,
                                            isCurrent: selection == entry.id)
                                .tag(entry.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                } else if let only = item.models.first {
                    ModelViewerView(source: .feed(item: item, model: only), camera: camera)
                }
            }
            .navigationTitle(item.isSet ? currentTitle : item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(model.isModelPinned(item) ? "Don't keep on this phone" : "Keep on this phone",
                               systemImage: model.isModelPinned(item) ? "pin.slash" : "pin") {
                            Task { await model.toggleModelPin(item) }
                        }
                        if item.models.contains(where: { !$0.motions.isEmpty }) {
                            Button("Keep with all motions", systemImage: "pin") {
                                Task { await model.toggleModelPin(item, allMotions: true) }
                            }
                        }
                        if CompareSide.canCompare(item) {
                            Button(item.isSet ? "Compare two of these" : "Compare with an earlier export",
                                   systemImage: "square.split.2x1") { comparing = true }
                        }
                        if !item.pages.isEmpty {
                            Button("Pictures and video", systemImage: "photo.on.rectangle") { companions = true }
                        }
                    } label: {
                        Label("More", systemImage: model.isPinnedAny(item) ? "pin.fill" : "ellipsis.circle")
                    }
                }
            }
            .navigationDestination(isPresented: $companions) { ItemPagesView(item: item) }
            .fullScreenCover(isPresented: $comparing) { ModelCompareView(item: item) }
        }
    }

    private var currentTitle: String {
        item.models.first { $0.id == selection }?.title ?? item.title
    }
}
