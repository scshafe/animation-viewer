import Foundation

/// Full sheets and clips kept on the phone, newest use last, under a size
/// limit (design 5.4). A file's modification date is when it was last used.
/// Writes are atomic: a half-written file is never read back.
public struct FullFileCache: Sendable {
    public let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    private func name(for key: String) -> String {
        key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "_"
    }

    private func location(for key: String) -> URL {
        directory.appendingPathComponent(name(for: key))
    }

    /// The cached file for a feed path, marked as just used; nil if absent.
    public func url(forKey key: String) -> URL? {
        let url = location(for: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: url.path)
        return url
    }

    public func contains(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: location(for: key).path)
    }

    /// Moves an existing file in as the file for a feed path (pinning and
    /// unpinning move files between two caches).
    public func adopt(_ source: URL, forKey key: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = location(for: key)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: source, to: destination)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: destination.path)
        return destination
    }

    /// Keeps this directory out of device backups (pinned files can be fetched
    /// again, so they have no business in a backup).
    public func excludeFromBackup() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Keeps `data` as the file for a feed path and returns where it is.
    public func store(_ data: Data, forKey key: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = location(for: key)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: url.path)
        return url
    }

    private func entries() -> [(url: URL, bytes: Int64, used: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let size = values.fileSize else {
                return nil
            }
            return (url, Int64(size), values.contentModificationDate ?? .distantPast)
        }
    }

    public func totalBytes() -> Int64 {
        entries().reduce(0) { $0 + $1.bytes }
    }

    /// The feed paths that are on the phone.
    public func keys() -> Set<String> {
        Set(entries().compactMap { $0.url.lastPathComponent.removingPercentEncoding })
    }

    /// Removes the least recently used files until the total is within
    /// `limit`. The file for `keeping` (the one just opened) is never removed.
    /// Returns how many files were removed.
    @discardableResult
    public func evict(toLimit limit: Int64, keeping: String? = nil) -> Int {
        var all = entries()
        var total = all.reduce(0) { $0 + $1.bytes }
        let keep = keeping.map(name(for:))
        all.sort { $0.used < $1.used }
        var removed = 0
        for entry in all where total > limit {
            if entry.url.lastPathComponent == keep { continue }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.bytes
                removed += 1
            }
        }
        return removed
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The sizes the owner can choose for the cache of full files (design 5.4).
public enum CacheLimit {
    public static let choices: [Int64] = [500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, 10_000_000_000]
    public static let standard: Int64 = 2_000_000_000
}
