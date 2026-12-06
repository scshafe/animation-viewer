import Foundation

/// A run of items shown under one heading.
public struct LibrarySection: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var items: [FeedItem]

    public init(id: String, title: String, items: [FeedItem]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

/// How a tab is grouped.
public enum Grouping: String, CaseIterable, Identifiable, Sendable {
    case subject
    case date

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .subject: "By subject"
        case .date: "By date"
        }
    }
}

/// What the owner narrowed a tab to.
public struct LibraryQuery: Equatable, Sendable {
    public var grouping: Grouping = .subject
    public var onlyNew = false
    public var tag: String?
    public var search = ""
    /// Only items that have a 3D model (not the "no model yet" tiles).
    public var onlyWithModel = false

    public init(grouping: Grouping = .subject, onlyNew: Bool = false, tag: String? = nil, search: String = "",
                onlyWithModel: Bool = false) {
        self.grouping = grouping
        self.onlyNew = onlyNew
        self.tag = tag
        self.search = search
        self.onlyWithModel = onlyWithModel
    }

    /// True when something narrows the list (the grouping alone does not).
    public var isFiltering: Bool {
        onlyNew || onlyWithModel || tag != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

public enum Library {
    private static func newestFirst(_ a: FeedItem, _ b: FeedItem) -> Bool {
        a.created != b.created ? a.created > b.created : a.id < b.id
    }

    /// The tags used by items of one kind, sorted.
    public static func tags(_ items: [FeedItem], kind: ItemKind) -> [String] {
        tags(items, kinds: [kind])
    }

    public static func tags(_ items: [FeedItem], kinds: Set<ItemKind>) -> [String] {
        Array(Set(items.filter { kinds.contains($0.kind) }.flatMap(\.tags))).sorted()
    }

    /// Items of one kind, filtered by the query and grouped (design section 8).
    /// By subject: sections ordered by their newest item, items newest first,
    /// items with no subject last. By date: one section per day, newest first.
    public static func sections(
        _ items: [FeedItem], kind: ItemKind, query: LibraryQuery = LibraryQuery(),
        isNew: (FeedItem) -> Bool = { _ in false }, calendar: Calendar = .current
    ) -> [LibrarySection] {
        sections(items, kinds: [kind], query: query, isNew: isNew, calendar: calendar)
    }

    /// The Models home lists several kinds in one grid: model items and the
    /// sheets that have no model yet.
    public static func sections(
        _ items: [FeedItem], kinds: Set<ItemKind>, query: LibraryQuery = LibraryQuery(),
        isNew: (FeedItem) -> Bool = { _ in false }, calendar: Calendar = .current
    ) -> [LibrarySection] {
        let words = query.search.lowercased().split(separator: " ").map(String.init)
        let kept = items.filter { item in
            guard kinds.contains(item.kind) else { return false }
            if query.onlyWithModel, !item.hasModel { return false }
            if query.onlyNew, !isNew(item) { return false }
            if let tag = query.tag, !item.tags.contains(tag) { return false }
            let text = ([item.title, item.subject ?? ""] + item.tags + item.pages.map(\.title) + item.models.map(\.title))
                .joined(separator: " ").lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        switch query.grouping {
        case .subject: return bySubject(kept)
        case .date: return byDay(kept, calendar: calendar)
        }
    }

    private static func bySubject(_ items: [FeedItem]) -> [LibrarySection] {
        let groups = Dictionary(grouping: items, by: \.subject)
        let sections = groups.map { subject, members in
            LibrarySection(id: "subject:" + (subject ?? ""), title: subject ?? "Ungrouped",
                           items: members.sorted(by: newestFirst))
        }
        return sections.sorted { a, b in
            let aNone = a.id == "subject:", bNone = b.id == "subject:"
            if aNone != bNone { return bNone }
            let newestA = a.items[0].created
            let newestB = b.items[0].created
            if newestA != newestB { return newestA > newestB }
            return a.title < b.title
        }
    }

    private static func byDay(_ items: [FeedItem], calendar: Calendar) -> [LibrarySection] {
        let groups = Dictionary(grouping: items) { calendar.startOfDay(for: $0.created) }
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: .current,
                                     calendar: calendar, timeZone: calendar.timeZone)
        return groups.keys.sorted(by: >).map { day in
            LibrarySection(id: "day:\(Int(day.timeIntervalSince1970))", title: day.formatted(style),
                           items: (groups[day] ?? []).sorted(by: newestFirst))
        }
    }
}
