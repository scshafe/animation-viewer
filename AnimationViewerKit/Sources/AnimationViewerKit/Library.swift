import Foundation

/// A run of items shown under one heading.
public struct LibrarySection: Equatable, Identifiable, Sendable {
    /// The subject, or nil for items with none.
    public var subject: String?
    public var items: [FeedItem]

    public var id: String { subject ?? "" }
    public var title: String { subject ?? "Ungrouped" }

    public init(subject: String?, items: [FeedItem]) {
        self.subject = subject
        self.items = items
    }
}

public enum Library {
    /// Items of one kind grouped by subject (design section 8): sections
    /// ordered by their newest item, items in a section newest first, and the
    /// items with no subject last.
    public static func sections(_ items: [FeedItem], kind: ItemKind) -> [LibrarySection] {
        func newestFirst(_ a: FeedItem, _ b: FeedItem) -> Bool {
            a.created != b.created ? a.created > b.created : a.id < b.id
        }
        let groups = Dictionary(grouping: items.filter { $0.kind == kind }, by: \.subject)
        let sections = groups.map { LibrarySection(subject: $0.key, items: $0.value.sorted(by: newestFirst)) }
        return sections.sorted { a, b in
            if (a.subject == nil) != (b.subject == nil) { return b.subject == nil }
            let newestA = a.items[0].created
            let newestB = b.items[0].created
            if newestA != newestB { return newestA > newestB }
            return a.title < b.title
        }
    }
}
