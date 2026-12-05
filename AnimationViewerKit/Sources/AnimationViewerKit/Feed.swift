import Foundation

/// What went wrong reading `index.json` (docs/design.md section 2.3). The
/// cases are what the app tells the owner in plain words.
public enum FeedError: Error, Equatable, Sendable {
    /// The feed is a version this app does not know.
    case unsupportedVersion(Int)
    /// The bytes are not a feed index.
    case malformed
}

/// The two kinds of item the feed lists. Unknown kinds are skipped.
public enum ItemKind: String, Codable, Hashable, Sendable {
    case sheet
    case shot
}

/// A file the feed serves, by path relative to the feed root.
public struct FeedFile: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var type: String
    public var bytes: Int64
    public var width: Int
    public var height: Int
    /// Changes whenever the content does. The library re-renders in place, so
    /// the same path can hold a different picture tomorrow.
    public var version: String?

    public init(path: String, type: String, bytes: Int64, width: Int, height: Int, version: String? = nil) {
        self.path = path
        self.type = type
        self.bytes = bytes
        self.width = width
        self.height = height
        self.version = version
    }

    /// What the phone files its saved copy under: path and version, so a
    /// re-rendered file is fetched again instead of served stale.
    public var cacheKey: String {
        version.map { "\(path)@\($0)" } ?? path
    }
}

/// A small JPEG preview.
public struct FeedThumb: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var width: Int
    public var height: Int

    public init(path: String, width: Int, height: Int) {
        self.path = path
        self.width = width
        self.height = height
    }
}

/// Duration and frame rate of a clip.
public struct ClipInfo: Codable, Equatable, Hashable, Sendable {
    public var duration: Double
    public var fps: Double?

    public init(duration: Double, fps: Double? = nil) {
        self.duration = duration
        self.fps = fps
    }
}

/// A lower-quality clip of the same shot, for slow or metered connections.
public struct LowDataClip: Codable, Equatable, Hashable, Sendable {
    public var file: FeedFile
    public var clip: ClipInfo?

    public init(file: FeedFile, clip: ClipInfo? = nil) {
        self.file = file
        self.clip = clip
    }
}

/// An earlier render of a page, kept for comparing (design section 7.2).
public struct FeedRevision: Codable, Equatable, Hashable, Sendable {
    public var revision: Int
    public var created: Date
    public var file: FeedFile
    public var thumb: FeedThumb

    public init(revision: Int, created: Date, file: FeedFile, thumb: FeedThumb) {
        self.revision = revision
        self.created = created
        self.file = file
        self.thumb = thumb
    }
}

/// One picture of a sheet, one clip of a shot, or one still of a shot.
public struct FeedPage: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var created: Date
    public var revision: Int
    public var file: FeedFile
    public var thumb: FeedThumb
    public var clip: ClipInfo?
    public var preview: LowDataClip?
    public var previous: [FeedRevision]

    public init(
        id: String, title: String, created: Date, revision: Int, file: FeedFile, thumb: FeedThumb,
        clip: ClipInfo? = nil, preview: LowDataClip? = nil, previous: [FeedRevision] = []
    ) {
        self.id = id
        self.title = title
        self.created = created
        self.revision = revision
        self.file = file
        self.thumb = thumb
        self.clip = clip
        self.preview = preview
        self.previous = previous
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, created, revision, file, thumb, clip, preview, previous
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        created = try c.decode(Date.self, forKey: .created)
        revision = try c.decode(Int.self, forKey: .revision)
        file = try c.decode(FeedFile.self, forKey: .file)
        thumb = try c.decode(FeedThumb.self, forKey: .thumb)
        clip = try c.decodeIfPresent(ClipInfo.self, forKey: .clip)
        preview = try c.decodeIfPresent(LowDataClip.self, forKey: .preview)
        previous = try c.decodeIfPresent([FeedRevision].self, forKey: .previous) ?? []
    }

    /// Every render the feed lists, newest first, the current one first.
    public var revisions: [FeedRevision] {
        let current = FeedRevision(revision: revision, created: created, file: file, thumb: thumb)
        return ([current] + previous).sorted { $0.revision > $1.revision }
    }

    /// The pair Compare opens on: the render before the current one, then the
    /// current one. nil when the feed lists no earlier render.
    public var defaultComparison: (before: FeedRevision, after: FeedRevision)? {
        let all = revisions
        return all.count >= 2 ? (all[1], all[0]) : nil
    }
}

/// One sheet or one shot, as the grid shows it: a cover, and the pages inside.
public struct FeedItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var subject: String?
    public var tags: [String]
    public var created: Date
    /// Rises whenever anything in the item changes; "new" hangs on it.
    public var revision: Int
    public var thumb: FeedThumb
    /// A sheet's pictures; a shot's clips (the first is the shot, the rest variants).
    public var pages: [FeedPage]
    /// A shot's still frames.
    public var stills: [FeedPage]

    public init(
        id: String, kind: ItemKind, title: String, subject: String? = nil, tags: [String] = [],
        created: Date, revision: Int, thumb: FeedThumb, pages: [FeedPage], stills: [FeedPage] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subject = subject
        self.tags = tags
        self.created = created
        self.revision = revision
        self.thumb = thumb
        self.pages = pages
        self.stills = stills
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, subject, tags, created, revision, thumb, pages, stills
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(ItemKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        created = try c.decode(Date.self, forKey: .created)
        revision = try c.decode(Int.self, forKey: .revision)
        thumb = try c.decode(FeedThumb.self, forKey: .thumb)
        pages = try c.decode([FeedPage].self, forKey: .pages)
        stills = try c.decodeIfPresent([FeedPage].self, forKey: .stills) ?? []
    }

    /// Every page and still: what a "keep on this phone" covers.
    public var allPages: [FeedPage] { pages + stills }

    /// Whether the grid should go straight to the viewer: one page, nothing else.
    public var isSinglePage: Bool { pages.count == 1 && stills.isEmpty }
}

/// The feed's `index.json`.
public struct FeedIndex: Equatable, Sendable {
    /// The one version of the contract this app reads.
    public static let supportedVersion = 2

    public var version: Int
    public var generated: Date
    public var items: [FeedItem]

    public init(version: Int = FeedIndex.supportedVersion, generated: Date, items: [FeedItem]) {
        self.version = version
        self.generated = generated
        self.items = items
    }

    /// Reads an index. A version this app does not know throws
    /// `unsupportedVersion` before anything else is looked at; items of an
    /// unknown kind are skipped; unknown fields are ignored.
    public static func decode(_ data: Data) throws -> FeedIndex {
        struct Header: Decodable { var version: Int }
        /// An item of a kind this app knows, or nil to skip it.
        struct Lossy: Decodable {
            var item: FeedItem?
            private enum Keys: String, CodingKey { case kind }
            init(from decoder: Decoder) throws {
                let kind = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .kind)
                if ItemKind(rawValue: kind) != nil {
                    item = try FeedItem(from: decoder)
                }
            }
        }
        struct Body: Decodable {
            var generated: Date
            var items: [Lossy]
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = FeedIndex.parseDate(text) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 time"))
            }
            return date
        }
        do {
            let header = try decoder.decode(Header.self, from: data)
            guard header.version == supportedVersion else {
                throw FeedError.unsupportedVersion(header.version)
            }
            let body = try decoder.decode(Body.self, from: data)
            return FeedIndex(version: header.version, generated: body.generated,
                             items: body.items.compactMap(\.item))
        } catch let error as FeedError {
            throw error
        } catch {
            throw FeedError.malformed
        }
    }

    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

/// Turns a feed-relative path from the index into a URL under the feed's
/// base address. The index is data from outside, so a path that is not a
/// plain relative path gets no URL.
public enum FeedPath {
    public static func url(base: URL, path: String) -> URL? {
        guard !path.isEmpty, !path.contains("\\"), !path.hasPrefix("/") else { return nil }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        guard !segments[0].contains(":") else { return nil }
        var encodedSegments: [String] = []
        for segment in segments {
            guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                return nil
            }
            encodedSegments.append(encoded.replacingOccurrences(of: "/", with: "%2F"))
        }
        var root = base.absoluteString
        if !root.hasSuffix("/") { root += "/" }
        return URL(string: root + encodedSegments.joined(separator: "/"))
    }
}
