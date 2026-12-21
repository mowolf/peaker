import Foundation
import PeakerKit

/// Decodes tiles from disk, raises the summits to their official heights (SummitBurnIn), and keeps
/// recently used tiles in memory.
///
/// Near the viewer the high-detail 30 m tiles are used when downloaded (26 MB in memory each, so only a
/// handful are kept); everywhere else the 90 m tiles (3 MB each).
actor TileLoader {
    private struct Key: Hashable {
        var id: TileID
        var highDetail: Bool
    }

    private var cache: [Key: ElevationTile] = [:]
    private var order: [Key] = []
    private let capacity90 = 80
    private let capacity30 = 6
    private var cacheVersion = -1
    /// Decodes running now, shared: a build asking for a tile a prefetch (or another build) is decoding waits for
    /// that instead of decoding it a second time.
    private var loading: [Key: Task<ElevationTile?, Never>] = [:]
    /// Callers waiting per tile. A decode whose callers all gave up (their build was cancelled: the view moved on)
    /// is skipped when its turn comes, so it doesn't hold up the tiles the view needs now.
    private var interest: [Key: Int] = [:]
    /// Decodes at once: inflate + predictor take ~20 ms per 90 m tile, ~100–200 ms per 30 m tile; a 30 m tile
    /// needs ~55 MB while decoding (inflated bytes + heights), so only two of those at a time.
    private let gate90 = Gate(max(2, ProcessInfo.processInfo.activeProcessorCount))
    private let gate30 = Gate(2)

    /// - Parameters:
    ///   - near: tiles close enough to the viewer to be worth the 30 m version
    ///   - peaks: all peaks on the requested tiles (and a little around them); their official heights are
    ///     burned into the tiles. Must cover whole tiles: loaded tiles are cached and reused.
    ///   - version: installed-packs version; a change (new peaks, new tiles) empties the cache.
    ///
    /// Cancelling the caller stops waiting (tiles not ready are left out); decodes already started finish and
    /// land in the cache.
    func tiles(_ ids: [TileID], near: Set<TileID>, files: [TileID: URL], files30: [TileID: URL],
               peaks: [PeakInfo], version: Int) async -> [TileID: ElevationTile] {
        var out = await fetch(ids, near: near, files: files, files30: files30, peaks: peaks, version: version)
        // A decode this call joined just as its other callers gave up was skipped: once more for those.
        let missed = ids.filter { out[$0] == nil && (files[$0] != nil || files30[$0] != nil) }
        if !missed.isEmpty, !Task.isCancelled {
            out.merge(await fetch(missed, near: near, files: files, files30: files30, peaks: peaks, version: version)) { a, _ in a }
        }
        return out
    }

    private func fetch(_ ids: [TileID], near: Set<TileID>, files: [TileID: URL], files30: [TileID: URL],
                      peaks: [PeakInfo], version: Int) async -> [TileID: ElevationTile] {
        if version != cacheVersion {
            cache = [:]
            order = []
            loading = [:]  // running decodes finish for nobody: `store` drops them
            interest = [:]
            cacheVersion = version
        }
        var out: [TileID: ElevationTile] = [:]
        var waiting: [(Key, Task<ElevationTile?, Never>)] = []
        var summits: [SummitBurnIn.Summit]?
        for id in ids {
            let wantsDetail = near.contains(id) && files30[id] != nil
            let key = Key(id: id, highDetail: wantsDetail)
            if let t = cache[key] {
                out[id] = t
                touch(key)
            } else if let task = loading[key] {
                waiting.append((key, task))
            } else if let url = wantsDetail ? files30[id] : files[id] {
                if summits == nil {
                    summits = peaks.compactMap { p in
                        p.elevation.map { SummitBurnIn.Summit(coordinate: p.coordinate, elevation: $0) }
                    }
                }
                let gate = wantsDetail ? gate30 : gate90
                let task = Task.detached(priority: Task.currentPriority) { [summits] () -> ElevationTile? in
                    await gate.enter()
                    let tile = await self.isWanted(key) ? Self.load(id, from: url, summits: summits ?? []) : nil
                    await gate.leave()
                    await self.store(key, tile, version: version)
                    return tile
                }
                loading[key] = task
                waiting.append((key, task))
            }
        }
        for (key, _) in waiting { interest[key, default: 0] += 1 }
        var done = 0
        for (key, task) in waiting {
            if Task.isCancelled { break }
            if let tile = await task.value { out[key.id] = tile }
            release(key)
            done += 1
        }
        for (key, _) in waiting[done...] { release(key) }
        return out
    }

    private func isWanted(_ key: Key) -> Bool { interest[key, default: 0] > 0 }

    private func release(_ key: Key) {
        guard let n = interest[key] else { return }
        interest[key] = n > 1 ? n - 1 : nil
    }

    /// A finished decode: into the cache, unless the packs changed meanwhile.
    private func store(_ key: Key, _ tile: ElevationTile?, version: Int) {
        guard version == cacheVersion else { return }
        loading[key] = nil
        guard let tile else { return }
        cache[key] = tile
        touch(key)
        evict()
    }

    /// Margin (degrees) around a tile for summits to burn in: a summit's cone can reach over the tile edge.
    static let summitMargin = 0.01

    private static func load(_ id: TileID, from url: URL, summits: [SummitBurnIn.Summit]) -> ElevationTile? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              var tile = try? TileCodec.decode(data) else { return nil }
        let m = summitMargin
        let south = Double(id.lat) - m, north = Double(id.lat + 1) + m
        let centerLon = Double(id.lon) + 0.5
        let near = summits.filter { s in
            s.coordinate.latitude >= south && s.coordinate.latitude <= north
                && abs(Geo.angleDifference(s.coordinate.longitude, centerLon)) <= 0.5 + m
        }
        SummitBurnIn.apply(near, to: &tile)  // in place: no second copy of the heights
        return tile
    }

    /// Low memory: forget the decoded tiles (decodes running now still finish for their callers).
    func releaseMemory() {
        cache = [:]
        order = []
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func evict() {
        for highDetail in [true, false] {
            let limit = highDetail ? capacity30 : capacity90
            var count = order.reduce(0) { $0 + ($1.highDetail == highDetail ? 1 : 0) }
            while count > limit, let oldest = order.firstIndex(where: { $0.highDetail == highDetail }) {
                cache[order.remove(at: oldest)] = nil
                count -= 1
            }
        }
    }
}

/// At most `limit` holders at once; the others wait in order.
actor Gate {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { available = limit }

    func enter() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func leave() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()  // the place passes on directly
        }
    }
}
