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

    public init(path: String, type: String, bytes: Int64, width: Int, height: Int) {
        self.path = path
        self.type = type
        self.bytes = bytes
        self.width = width
        self.height = height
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

/// Duration and frame rate of a shot.
public struct ClipInfo: Codable, Equatable, Hashable, Sendable {
    public var duration: Double
    public var fps: Double?

    public init(duration: Double, fps: Double? = nil) {
        self.duration = duration
        self.fps = fps
    }
}

/// An earlier render of an item, kept for comparing (design section 7.2).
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

/// One sheet or shot: the current revision, and earlier ones newest first.
public struct FeedItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var subject: String?
    public var tags: [String]
    public var created: Date
    public var revision: Int
    public var file: FeedFile
    public var thumb: FeedThumb
    public var clip: ClipInfo?
    public var captions: String?
    public var previous: [FeedRevision]

    public init(
        id: String, kind: ItemKind, title: String, subject: String? = nil, tags: [String] = [],
        created: Date, revision: Int, file: FeedFile, thumb: FeedThumb, clip: ClipInfo? = nil,
        captions: String? = nil, previous: [FeedRevision] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subject = subject
        self.tags = tags
        self.created = created
        self.revision = revision
        self.file = file
        self.thumb = thumb
        self.clip = clip
        self.captions = captions
        self.previous = previous
    }

    /// Every revision the feed lists, newest first, the current one first.
    public var revisions: [FeedRevision] {
        let current = FeedRevision(revision: revision, created: created, file: file, thumb: thumb)
        return ([current] + previous).sorted { $0.revision > $1.revision }
    }

    /// The pair Compare opens on: the revision before the current one, then the
    /// current one. nil when the feed lists no earlier revision.
    public var defaultComparison: (before: FeedRevision, after: FeedRevision)? {
        let all = revisions
        return all.count >= 2 ? (all[1], all[0]) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, subject, tags, created, revision, file, thumb, clip, captions, previous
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
        file = try c.decode(FeedFile.self, forKey: .file)
        thumb = try c.decode(FeedThumb.self, forKey: .thumb)
        clip = try c.decodeIfPresent(ClipInfo.self, forKey: .clip)
        captions = try c.decodeIfPresent(String.self, forKey: .captions)
        previous = try c.decodeIfPresent([FeedRevision].self, forKey: .previous) ?? []
    }
}

/// The feed's `index.json`.
public struct FeedIndex: Equatable, Sendable {
    /// The one version of the contract this app reads.
    public static let supportedVersion = 1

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
