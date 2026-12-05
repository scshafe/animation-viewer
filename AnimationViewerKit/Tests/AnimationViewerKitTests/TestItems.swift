import Foundation
@testable import AnimationViewerKit

/// Items and pages with invented names, for tests that need not spell out
/// every field.
enum TestItems {
    static func page(_ id: String, bytes: Int64 = 1, revision: Int = 1, day: Int = 1,
                     version: String? = nil, clip: ClipInfo? = nil) -> FeedPage {
        FeedPage(
            id: id, title: id, created: Date(timeIntervalSince1970: Double(day) * 86_400), revision: revision,
            file: FeedFile(path: "f/\(id)", type: "image/png", bytes: bytes, width: 1, height: 1, version: version),
            thumb: FeedThumb(path: "t/\(id)", width: 1, height: 1), clip: clip)
    }

    static func item(_ id: String, _ kind: ItemKind = .sheet, subject: String? = nil, tags: [String] = [],
                     title: String? = nil, day: Int = 1, hour: Int = 0, revision: Int = 1,
                     pages: [FeedPage]? = nil) -> FeedItem {
        FeedItem(
            id: id, kind: kind, title: title ?? id, subject: subject, tags: tags,
            created: Date(timeIntervalSince1970: Double(day) * 86_400 + Double(hour) * 3_600),
            revision: revision, thumb: FeedThumb(path: "t/\(id)", width: 1, height: 1),
            pages: pages ?? [page(id + "-p1", day: day)])
    }
}
