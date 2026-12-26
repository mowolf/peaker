import Foundation

/// The peak book as last read, in one file, so the app starts without opening every entry file and looking up every
/// peak in the databases again. Only a cache: the entry files are the source of truth, each cached one counts only
/// while its modification date is the same, and without the cache everything is read from the files.
///
/// It holds the files' text, not the parsed entries: parsing is quick, keeps odd files exactly as they are, and an
/// app update that reads entries differently needs no new format.
public struct PeakBookCache: Codable, Sendable, Equatable {
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        public var modified: Date
        public var text: String
        /// The installed peak each of the entry's peaks refers to (nil: none found).
        public var resolvedIDs: [String?]

        public init(name: String, modified: Date, text: String, resolvedIDs: [String?]) {
            self.name = name; self.modified = modified; self.text = text; self.resolvedIDs = resolvedIDs
        }
    }

    /// The peak data and app version `resolvedIDs` were found with. With any other, the cache is of no use.
    public var key: String
    public var files: [File]

    public init(key: String, files: [File]) {
        self.key = key; self.files = files
    }

    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary  // keeps dates exact, and quick to read
        return try encoder.encode(self)
    }

    /// Nil for a damaged cache, or one made with another `key`.
    public init?(data: Data, key: String) {
        guard let cache = try? PropertyListDecoder().decode(Self.self, from: data), cache.key == key else { return nil }
        self = cache
    }
}
