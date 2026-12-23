import Foundation
import Observation
import PeakerKit

/// The peak book's tracks as lines for the map: each entry's track file read once (off the main thread) and
/// simplified (`TrackLine`); read again only when the entry changes.
@MainActor
@Observable
final class MapTracks {
    struct Line: Identifiable, Sendable {
        /// The entry's file name.
        var id: String
        /// A wishlist entry's planned route.
        var isPlanned: Bool
        var line: TrackLine
    }

    private(set) var lines: [Line] = []
    /// Changes whenever `lines` does (cheap to compare, for the map's cache).
    private(set) var version = 0

    /// Where each entry's track starts, by the entry's file name.
    var starts: [String: GeoCoordinate] {
        Dictionary(lines.compactMap { line in line.line.segments.first?.first.map { (line.id, $0) } },
                   uniquingKeysWith: { first, _ in first })
    }

    /// "<track path>|<entry modified>" → line; nil: the file couldn't be read (not tried again).
    @ObservationIgnored private var cache: [String: TrackLine?] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    private struct Wanted: Sendable {
        var id: String
        var isPlanned: Bool
        var key: String
        var url: URL
    }

    /// Match the lines to the peak book's entries (call when they change).
    func update(from book: PeakBook) {
        let wanted = book.entries.compactMap { stored -> Wanted? in
            guard let path = stored.entry.tour.track, !path.isEmpty else { return nil }
            return Wanted(id: stored.fileName, isPlanned: stored.entry.status == .planned,
                          key: "\(path)|\(stored.modified.timeIntervalSince1970)", url: book.trackURL(path))
        }
        task?.cancel()
        let missing = wanted.filter { cache[$0.key] == nil }
        task = Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { () -> [String: TrackLine?] in
                var out: [String: TrackLine?] = [:]
                for item in missing {
                    guard let data = try? Data(contentsOf: item.url), let track = try? ActivityFile.parse(data) else {
                        out[item.key] = .some(nil)
                        continue
                    }
                    out[item.key] = .some(TrackLine(track))
                }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            self.cache.merge(loaded) { _, new in new }
            // Forget lines of entries that changed or went away.
            let keys = Set(wanted.map(\.key))
            self.cache = self.cache.filter { keys.contains($0.key) }
            let lines = wanted.compactMap { w -> Line? in
                guard let line = self.cache[w.key] ?? nil else { return nil }
                return Line(id: w.id, isPlanned: w.isPlanned, line: line)
            }
            if lines.map(\.id) != self.lines.map(\.id) || lines.map(\.line) != self.lines.map(\.line)
                || lines.map(\.isPlanned) != self.lines.map(\.isPlanned) {
                self.lines = lines
                self.version += 1
            }
        }
    }
}
