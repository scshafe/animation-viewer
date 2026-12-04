import Foundation

/// The two kinds of thing the library publishes (docs/brief.md). What an
/// item on a shelf is, and how the app learns what exists, is
/// docs/design.md's to define.
public enum Shelf: String, CaseIterable, Identifiable, Hashable, Sendable {
    /// Still sheets that show what the library holds: styles, characters,
    /// expressions and the like.
    case catalogue
    /// Short rendered clips.
    case shots

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .catalogue: "Catalogue"
        case .shots: "Shots"
        }
    }

    public var summary: String {
        switch self {
        case .catalogue: "Sheets of what the library holds"
        case .shots: "Short rendered clips"
        }
    }
}
