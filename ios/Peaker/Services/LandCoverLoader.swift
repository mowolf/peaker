import Foundation
import PeakerKit

/// Decodes land cover tiles (forest, rock, glaciers, …; docs/landcover-format.md) for the map's texture and keeps
/// recently used ones in memory.
///
/// The detailed layer uses the ~37 m tiles where downloaded (9 MB each in memory); the regional layer the ~93 m
/// ones (1.4 MB), merged `step`×`step` for large squares, where one texture pixel covers several cells.
actor LandCoverLoader {
    private struct Key: Hashable {
        var id: TileID
        var highDetail: Bool
        var step: Int
    }

    private var cache: [Key: LandCoverTile] = [:]
    private var lastUse: [Key: Int] = [:]
    private var clock = 0
    private var cellsInMemory = 0
    /// Cells (bytes) kept in memory at most.
    private static let capacity = 100_000_000

    /// Land cover for those of `ids` that have it.
    /// - Parameters:
    ///   - files: the ~93 m tiles; `files30`: the ~37 m ones
    ///   - highDetail: prefer the ~37 m tiles (the detailed layer)
    ///   - step: merge this many cells per side (1: as stored)
    func tiles(_ ids: [TileID], files: [TileID: URL], files30: [TileID: URL], highDetail: Bool,
               step: Int) async -> [TileID: LandCoverTile] {
        var out: [TileID: LandCoverTile] = [:]
        var toLoad: [(Key, URL)] = []
        for id in ids {
            let detail = highDetail && files30[id] != nil
            let key = Key(id: id, highDetail: detail, step: detail ? 1 : step)
            if let tile = cache[key] {
                out[id] = tile
                touch(key)
            } else if let url = detail ? files30[id] : files[id] {
                toLoad.append((key, url))
            }
        }
        let window = max(2, ProcessInfo.processInfo.activeProcessorCount)
        await withTaskGroup(of: (Key, LandCoverTile?).self) { group in
            var pending = toLoad.makeIterator()
            for _ in 0..<window {
                guard let (key, url) = pending.next() else { break }
                group.addTask { (key, Self.load(url, step: key.step)) }
            }
            while let (key, tile) = await group.next() {
                if let tile {
                    if cache[key] == nil { cellsInMemory += tile.classes.count }
                    cache[key] = tile
                    touch(key)
                    out[key.id] = tile
                }
                if let (next, url) = pending.next() {
                    group.addTask { (next, Self.load(url, step: next.step)) }
                }
            }
        }
        evict()
        return out
    }

    nonisolated private static func load(_ url: URL, step: Int) -> LandCoverTile? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let tile = try? LandCoverCodec.decode(data) else { return nil }
        return tile.downsampled(step: step)
    }

    /// Low memory: forget the decoded tiles.
    func releaseMemory() {
        cache = [:]
        lastUse = [:]
        cellsInMemory = 0
    }

    private func touch(_ key: Key) {
        clock += 1
        lastUse[key] = clock
    }

    /// Least recently used first, down to the capacity.
    private func evict() {
        guard cellsInMemory > Self.capacity else { return }
        for (key, _) in lastUse.sorted(by: { $0.value < $1.value }) {
            guard cellsInMemory > Self.capacity else { break }
            cellsInMemory -= cache[key]?.classes.count ?? 0
            cache[key] = nil
            lastUse[key] = nil
        }
    }
}
