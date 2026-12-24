import Foundation
import PeakerKit

/// A sharper piece of the globe around the view: the world image is ~10 km per pixel, far too coarse once the
/// globe is zoomed in. Drawn from the downloaded tiles' smaller versions (with land cover) and, elsewhere, the
/// shipped world relief in grey, at ~0.5–3 km per pixel.
struct GlobePatch: Sendable {
    struct Key: Equatable, Sendable {
        var center: GeoCoordinate
        /// North-south extent (degrees).
        var span: Double
        var style: MapStyleChoice
        var packVersion: Int
    }

    let key: Key
    let west: Double, south: Double, east: Double, north: Double
    let mesh: TerrainMesh
    let texture: [UInt8]
    static let textureSize = 2048

    /// Extent for a view from `altitude` km: about twice what the screen shows, so panning stays sharp.
    static func span(altitude: Float) -> Double { min(60, max(5, Double(altitude) * 1.8 / 111.32)) }

    // Swift 6.2: run CPU work on the concurrent executor, inheriting cancellation
    // from the caller rather than creating detached builds.
    @concurrent
    static func build(_ key: Key, altitude: Float, packs: PackSnapshot, overview: OverviewTiles,
                      landCover: LandCoverLoader, outlines: CountryOutlines?, relief: WorldRelief?) async -> GlobePatch? {
        let n = textureSize
        let half = key.span / 2
        let north = min(85, key.center.latitude + half), south = max(-85, key.center.latitude - half)
        let halfLon = min(179, half / max(0.2, cos(key.center.latitude * .pi / 180)))
        let west = key.center.longitude - halfLon, east = key.center.longitude + halfLon
        func lat(_ r: Int) -> Double { north - (Double(r) + 0.5) / Double(n) * (north - south) }
        func lon(_ c: Int) -> Double { west + (Double(c) + 0.5) / Double(n) * (east - west) }
        func wrapped(_ l: Double) -> Double { l >= 180 ? l - 360 : l < -180 ? l + 360 : l }

        var heights = [Float](repeating: .nan, count: n * n)
        var cover = [UInt8](repeating: 0, count: n * n)
        var hasCover = false
        // Downloaded tiles in the patch, from their smaller versions matched to the pixel size.
        let pixelKm = key.span * 111.32 / Double(n)
        let step = pixelKm < 0.6 ? 3 : pixelKm < 1.2 ? 6 : OverviewTiles.globeStep
        var ids: [TileID] = []
        for la in Int(south.rounded(.down))..<Int(north.rounded(.up)) {
            for lo in Int(west.rounded(.down))..<Int(east.rounded(.up)) {
                let id = TileID(lat: la, lon: Int(wrapped(Double(lo)).rounded(.down)))
                if packs.tileFiles[id] != nil { ids.append(id) }
            }
        }
        for start in stride(from: 0, to: ids.count, by: 200) {
            if Task.isCancelled { return nil }
            let batch = Array(ids[start..<min(ids.count, start + 200)])
            let covers = await landCover.tiles(batch, files: packs.landCoverFiles, files30: [:], highDetail: false,
                                               step: max(1, Int(pixelKm * 1000 / 93)))
            hasCover = hasCover || !covers.isEmpty
            for (id, tile) in await overview.tiles(batch, files: packs.tileFiles, step: step) {
                let coverTile = covers[id]
                // Rows and columns of the tile, also when the patch crosses the date line.
                let r0 = Int(((north - Double(id.lat + 1)) / (north - south) * Double(n)).rounded(.down))
                let r1 = Int(((north - Double(id.lat)) / (north - south) * Double(n)).rounded(.up))
                for shift in [-360.0, 0, 360] {
                    let tileWest = Double(id.lon) + shift
                    let c0 = Int(((tileWest - west) / (east - west) * Double(n)).rounded(.down))
                    let c1 = Int(((tileWest + 1 - west) / (east - west) * Double(n)).rounded(.up))
                    guard c1 > 0, c0 < n else { continue }
                    for r in max(0, r0)..<min(n, r1) {
                        let la = lat(r)
                        guard la >= Double(id.lat), la < Double(id.lat + 1) else { continue }
                        for c in max(0, c0)..<min(n, c1) {
                            let lo = lon(c) - shift
                            guard lo >= Double(id.lon), lo < Double(id.lon + 1) else { continue }
                            heights[r * n + c] = tile.height(latitude: la, longitude: lo)
                            if let coverTile { cover[r * n + c] = coverTile.value(latitude: la, longitude: lo) }
                        }
                    }
                }
            }
        }
        if Task.isCancelled { return nil }
        let known = heights.map { !$0.isNaN }
        if let relief {
            for r in 0..<n {
                let la = lat(r)
                for c in 0..<n where !known[r * n + c] {
                    heights[r * n + c] = relief.height(latitude: la, longitude: wrapped(lon(c)))
                }
            }
        }
        var grid = HeightGrid(width: n, height: n, cellSize: pixelKm * 1000, center: key.center, heights: heights)
        let style = key.style.style
        var texture: [UInt8]
        if let outlines {
            // Each pixel's country; a patch across the date line is filled twice, shifted by a whole turn.
            var mask = [UInt16](repeating: 0, count: n * n)
            for shift in [-360.0, 0, 360] where west + shift < 180 && east + shift > -180 {
                let part = outlines.mask(width: n, height: n,
                                         bounds: (west + shift, south, east + shift, north)) { lo, la in
                    ((lo - west - shift) / (east - west) * Double(n), (north - la) / (north - south) * Double(n))
                }
                for i in 0..<part.count where part[i] != 0 { mask[i] = part[i] }
            }
            grid.alignCoasts(known: known, countries: mask)
            texture = style.render(grid, countries: mask, cover: hasCover ? cover : nil, exaggeration: 2)
            style.grayOut(&texture, grid: grid, known: known, countries: mask)
        } else {
            texture = style.render(grid, cover: hasCover ? cover : nil, exaggeration: 2)
            style.grayOut(&texture, grid: grid, known: known)
        }
        if Task.isCancelled { return nil }
        let mesh = Globe.patchMesh(west: west, south: south, east: east, north: north,
                                   lift: 1 + altitude * 0.003)
        return GlobePatch(key: key, west: west, south: south, east: east, north: north, mesh: mesh, texture: texture)
    }
}
