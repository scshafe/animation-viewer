import Foundation

/// What went wrong reading `index.json` (docs/design.md section 2.3). The
/// cases are what the app tells the owner in plain words.
public enum FeedError: Error, Equatable, Sendable {
    /// The feed is a version this app does not know.
    case unsupportedVersion(Int)
    /// The bytes are not a feed index.
    case malformed
}

/// The kinds of item the feed lists. Unknown kinds are skipped. `model` is
/// version 3 (docs/design-3d.md part 7); a version 2 feed has none.
public enum ItemKind: String, Codable, Hashable, Sendable {
    case sheet
    case shot
    case model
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

/// A file that is not a picture: a USDZ model or a JSON sidecar. It has no
/// width or height.
public struct FeedModelFile: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var type: String
    public var bytes: Int64
    public var version: String?

    public init(path: String, type: String, bytes: Int64, version: String? = nil) {
        self.path = path
        self.type = type
        self.bytes = bytes
        self.version = version
    }

    /// Path and version, as for `FeedFile`. The saved copy keeps the path's
    /// ending (`.usdz`), which is how the system picks how to open it.
    public var cacheKey: String {
        version.map { "\(path)@\($0)" } ?? path
    }
}

/// One baked animation of a model: a complete USDZ with the same skeleton.
public struct FeedMotion: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// Seconds. nil if the library did not say: the player reads it from the file.
    public var duration: Double?
    public var fps: Double?
    public var loops: Bool?
    public var file: FeedModelFile

    public init(id: String, title: String, duration: Double? = nil, fps: Double? = nil,
                loops: Bool? = nil, file: FeedModelFile) {
        self.id = id
        self.title = title
        self.duration = duration
        self.fps = fps
        self.loops = loops
        self.file = file
    }
}

/// An earlier export of a model, for comparing.
public struct FeedModelRevision: Codable, Equatable, Hashable, Sendable {
    public var revision: Int
    public var created: Date
    public var file: FeedModelFile

    public init(revision: Int, created: Date, file: FeedModelFile) {
        self.revision = revision
        self.created = created
        self.file = file
    }
}

/// The camera a model opens on, in degrees.
public struct ModelView: Codable, Equatable, Hashable, Sendable {
    public var yaw: Double
    public var pitch: Double

    public init(yaw: Double = 0, pitch: Double = 0) {
        self.yaw = yaw
        self.pitch = pitch
    }

    private enum CodingKeys: String, CodingKey { case yaw, pitch }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        yaw = try c.decodeIfPresent(Double.self, forKey: .yaw) ?? 0
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch) ?? 0
    }
}

/// One 3D model: a rest-pose USDZ, its motions, and an optional poster and sidecar.
public struct FeedModel: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var revision: Int
    public var file: FeedModelFile
    /// The poster. nil: the app shows a flat tile.
    public var thumb: FeedThumb?
    /// This model's own sidecar, overriding the item's.
    public var look: FeedModelFile?
    public var view: ModelView?
    public var motions: [FeedMotion]
    public var previous: [FeedModelRevision]

    public init(id: String, title: String, revision: Int = 1, file: FeedModelFile, thumb: FeedThumb? = nil,
                look: FeedModelFile? = nil, view: ModelView? = nil, motions: [FeedMotion] = [],
                previous: [FeedModelRevision] = []) {
        self.id = id
        self.title = title
        self.revision = revision
        self.file = file
        self.thumb = thumb
        self.look = look
        self.view = view
        self.motions = motions
        self.previous = previous
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, revision, file, thumb, look, view, motions, previous
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        revision = try c.decode(Int.self, forKey: .revision)
        file = try c.decode(FeedModelFile.self, forKey: .file)
        thumb = try c.decodeIfPresent(FeedThumb.self, forKey: .thumb)
        look = try c.decodeIfPresent(FeedModelFile.self, forKey: .look)
        view = try c.decodeIfPresent(ModelView.self, forKey: .view)
        motions = try c.decodeIfPresent([FeedMotion].self, forKey: .motions) ?? []
        previous = try c.decodeIfPresent([FeedModelRevision].self, forKey: .previous) ?? []
    }

    /// The model and every motion: what "pin all motions" keeps.
    public var allFiles: [FeedModelFile] { [file] + motions.map(\.file) }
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

/// One sheet, shot or model item, as the grid shows it: a cover, and what is
/// inside. A model item with several models is a set.
public struct FeedItem: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var subject: String?
    public var tags: [String]
    public var created: Date
    /// Rises whenever anything in the item changes; "new" hangs on it.
    public var revision: Int
    /// The cover. Only a model item can lack one (no poster yet).
    public var thumb: FeedThumb?
    /// A sheet's pictures; a shot's clips (the first is the shot, the rest
    /// variants); a model item's optional companion pictures or clip.
    public var pages: [FeedPage]
    /// A shot's still frames.
    public var stills: [FeedPage]
    /// A model item's models (several: a set). Empty: "no model yet".
    public var models: [FeedModel]
    /// A model item's sidecar for the whole folder.
    public var look: FeedModelFile?

    public init(
        id: String, kind: ItemKind, title: String, subject: String? = nil, tags: [String] = [],
        created: Date, revision: Int, thumb: FeedThumb?, pages: [FeedPage], stills: [FeedPage] = [],
        models: [FeedModel] = [], look: FeedModelFile? = nil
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
        self.models = models
        self.look = look
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, subject, tags, created, revision, thumb, pages, stills, models, look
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
        if kind == .model {
            thumb = try c.decodeIfPresent(FeedThumb.self, forKey: .thumb)
            pages = try c.decodeIfPresent([FeedPage].self, forKey: .pages) ?? []
        } else {
            thumb = try c.decode(FeedThumb.self, forKey: .thumb)
            pages = try c.decode([FeedPage].self, forKey: .pages)
        }
        stills = try c.decodeIfPresent([FeedPage].self, forKey: .stills) ?? []
        models = try c.decodeIfPresent([FeedModel].self, forKey: .models) ?? []
        look = try c.decodeIfPresent(FeedModelFile.self, forKey: .look)
    }

    /// True for a model item the library has published no model for yet:
    /// the app shows its poster and says so.
    public var isNoModelYet: Bool { kind == .model && models.isEmpty }

    /// At least one model to turn.
    public var hasModel: Bool { !models.isEmpty }

    /// More than one model: swiped between in the viewer.
    public var isSet: Bool { models.count > 1 }

    /// The sidecar that applies to one of this item's models: its own, else the item's.
    public func look(for model: FeedModel) -> FeedModelFile? { model.look ?? look }

    /// Every page and still: what a "keep on this phone" covers.
    public var allPages: [FeedPage] { pages + stills }

    /// Whether the grid should go straight to the viewer: one page, nothing else.
    public var isSinglePage: Bool { kind != .model && pages.count == 1 && stills.isEmpty }
}

/// The feed's `index.json`.
public struct FeedIndex: Equatable, Sendable {
    /// The versions of the contract this app reads: 2 (sheets and shots) and
    /// 3 (the same plus models).
    public static let supportedVersions = [2, 3]
    /// The newest one.
    public static let supportedVersion = 3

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
                let version = decoder.userInfo[FeedIndex.versionKey] as? Int ?? 3
                // models are version 3; in a version 2 feed the kind is unknown
                if let known = ItemKind(rawValue: kind), known != .model || version >= 3 {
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
            guard supportedVersions.contains(header.version) else {
                throw FeedError.unsupportedVersion(header.version)
            }
            decoder.userInfo[versionKey] = header.version
            let body = try decoder.decode(Body.self, from: data)
            return FeedIndex(version: header.version, generated: body.generated,
                             items: body.items.compactMap(\.item))
        } catch let error as FeedError {
            throw error
        } catch {
            throw FeedError.malformed
        }
    }

    static let versionKey = CodingUserInfoKey(rawValue: "feedVersion")!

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
