import Foundation

/// A directory of cached files keyed by feed path. Writes are atomic, so a
/// half-written file is never read back (design 5.3).
public struct FileCache: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private func location(for key: String) -> URL {
        // One flat file name per key: "/" cannot appear in it.
        let name = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "_"
        return directory.appendingPathComponent(name)
    }

    public func data(forKey key: String) -> Data? {
        try? Data(contentsOf: location(for: key))
    }

    public func store(_ data: Data, forKey key: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: location(for: key), options: .atomic)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
