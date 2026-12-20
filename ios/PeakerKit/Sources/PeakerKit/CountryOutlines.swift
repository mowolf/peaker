import Foundation

/// Country outlines for the map (Natural Earth, simplified; written by the pipeline's `outlines` command).
public struct CountryOutlines: Sendable {
    public struct Country: Sendable {
        public var code: String
        /// Outer rings and holes alike; filled with the even-odd rule. Points are (longitude, latitude).
        public var rings: [[SIMD2<Float>]]
        public var west: Float, south: Float, east: Float, north: Float

        func contains(longitude x: Float, latitude y: Float) -> Bool {
            guard x >= west, x <= east, y >= south, y <= north else { return false }
            var inside = false
            for ring in rings where ring.count >= 3 {
                var a = ring[ring.count - 1]
                for b in ring {
                    if (a.y <= y) != (b.y <= y), x < a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
                    a = b
                }
            }
            return inside
        }
    }

    public var countries: [Country]
    /// Larger lakes (painted as water, also over downloaded terrain).
    public var lakes: [Country] = []

    /// Distance (pixels) from each pixel centre of a `width`×`height` image to the nearest border between two
    /// countries, up to `limit` (and `limit` beyond). `mask` is `mask(...)` of the same image and `pixel` the same
    /// mapping (pixel centres at +0.5). A ring segment is a border where the pixels on both of its sides belong
    /// to two different countries (not along coasts and lakes). Exact distances to the outline segments, so the
    /// GPU can draw sharp lines from it at any zoom.
    public func borderDistance(width: Int, height: Int, bounds: (west: Double, south: Double, east: Double, north: Double),
                               mask: [UInt16], limit: Float,
                               pixel: (Double, Double) -> (x: Double, y: Double)) -> [Float] {
        var out = [Float](repeating: limit, count: width * height)
        let lim = Double(limit)
        func countryAt(_ x: Double, _ y: Double) -> UInt16? {
            let c = Int(x.rounded(.down)), r = Int(y.rounded(.down))
            guard c >= 0, r >= 0, c < width, r < height else { return nil }
            let m = mask[r * width + c]
            return m == 0 || m == Self.lake ? nil : m
        }
        for country in countries {
            guard Double(country.east) >= bounds.west, Double(country.west) <= bounds.east,
                  Double(country.north) >= bounds.south, Double(country.south) <= bounds.north else { continue }
            for ring in country.rings where ring.count >= 2 {
                var a = pixel(Double(ring[ring.count - 1].x), Double(ring[ring.count - 1].y))
                for point in ring {
                    let b = pixel(Double(point.x), Double(point.y))
                    defer { a = b }
                    let minX = min(a.x, b.x) - lim, maxX = max(a.x, b.x) + lim
                    let minY = min(a.y, b.y) - lim, maxY = max(a.y, b.y) + lim
                    guard maxX >= 0, maxY >= 0, minX < Double(width), minY < Double(height) else { continue }
                    let dx = b.x - a.x, dy = b.y - a.y
                    let length = (dx * dx + dy * dy).squareRoot()
                    guard length > 1e-9 else { continue }
                    // Both sides of the segment's middle, 1.5 pixels away.
                    let mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2
                    let nx = -dy / length * 1.5, ny = dx / length * 1.5
                    guard let left = countryAt(mx + nx, my + ny), let right = countryAt(mx - nx, my - ny),
                          left != right else { continue }
                    let c0 = max(0, Int(minX.rounded(.down))), c1 = min(width - 1, Int(maxX.rounded(.up)))
                    let r0 = max(0, Int(minY.rounded(.down))), r1 = min(height - 1, Int(maxY.rounded(.up)))
                    guard c0 <= c1, r0 <= r1 else { continue }
                    let ll = length * length
                    for r in r0...r1 {
                        let py = Double(r) + 0.5
                        for c in c0...c1 {
                            let px = Double(c) + 0.5
                            let t = min(1, max(0, ((px - a.x) * dx + (py - a.y) * dy) / ll))
                            let ex = a.x + t * dx - px, ey = a.y + t * dy - py
                            let d = Float((ex * ex + ey * ey).squareRoot())
                            if d < out[r * width + c] { out[r * width + c] = d }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Mask value of lake pixels.
    public static let lake = UInt16.max

    public enum DecodingError: Error { case badHeader, truncated }

    public init(countries: [Country], lakes: [Country] = []) { self.countries = countries; self.lakes = lakes }

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        var pos = 0
        func u16() throws -> Int {
            guard pos + 2 <= bytes.count else { throw DecodingError.truncated }
            defer { pos += 2 }
            return Int(bytes[pos]) | Int(bytes[pos + 1]) << 8
        }
        func u32() throws -> Int {
            guard pos + 4 <= bytes.count else { throw DecodingError.truncated }
            defer { pos += 4 }
            return Int(bytes[pos]) | Int(bytes[pos + 1]) << 8 | Int(bytes[pos + 2]) << 16 | Int(bytes[pos + 3]) << 24
        }
        func f32() throws -> Float { Float(bitPattern: UInt32(try u32())) }
        guard bytes.count >= 8, Array(bytes[0..<4]) == Array("PKOL".utf8) else { throw DecodingError.badHeader }
        pos = 4
        guard try u16() == 1 else { throw DecodingError.badHeader }
        let count = try u16()
        var countries: [Country] = []
        countries.reserveCapacity(count)
        for _ in 0..<count {
            guard pos + 2 <= bytes.count else { throw DecodingError.truncated }
            let code = String(decoding: bytes[pos..<(pos + 2)], as: UTF8.self)
            pos += 2
            var rings: [[SIMD2<Float>]] = []
            var w = Float.infinity, s = Float.infinity, e = -Float.infinity, n = -Float.infinity
            for _ in 0..<(try u32()) {
                let points = try u32()
                var ring: [SIMD2<Float>] = []
                ring.reserveCapacity(points)
                for _ in 0..<points {
                    let p = SIMD2(try f32(), try f32())
                    ring.append(p)
                    w = min(w, p.x); e = max(e, p.x); s = min(s, p.y); n = max(n, p.y)
                }
                rings.append(ring)
            }
            countries.append(Country(code: code, rings: rings, west: w, south: s, east: e, north: n))
        }
        self.countries = countries.filter { $0.code != "~~" }
        lakes = countries.filter { $0.code == "~~" }
    }

    /// The country a coordinate lies in (ISO code), by the even-odd rule over its rings; nil at sea.
    public func country(at c: GeoCoordinate) -> String? {
        // A flat map can pan past ±180° while retaining the same scene frame.
        let x = Float(Geo.normalizedLongitude(c.longitude)), y = Float(c.latitude)
        return countries.first { $0.contains(longitude: x, latitude: y) }?.code
    }

    /// Which country each pixel of a `width`×`height` image lies in: index into `countries` + 1, 0 for sea,
    /// `CountryOutlines.lake` for lakes.
    /// `pixel` maps a (longitude, latitude) to fractional pixel coordinates (x right, y down); the image covers
    /// `bounds` (west, south, east, north) so countries outside it are skipped.
    public func mask(width: Int, height: Int, bounds: (west: Double, south: Double, east: Double, north: Double),
                     pixel: (Double, Double) -> (x: Double, y: Double)) -> [UInt16] {
        // The shapes in pixels, in drawing order (later ones win), then bands of rows filled in parallel.
        var shapes: [(rings: [[(x: Double, y: Double)]], value: UInt16)] = []
        for (index, country) in countries.enumerated() {
            guard Double(country.east) >= bounds.west, Double(country.west) <= bounds.east,
                  Double(country.north) >= bounds.south, Double(country.south) <= bounds.north else { continue }
            shapes.append((country.rings.map { ring in ring.map { p in pixel(Double(p.x), Double(p.y)) } },
                           UInt16(index + 1)))
        }
        for lakes in self.lakes {
            // Lake by lake (each ring is a lake; islands inside are their own rings), skipping those outside.
            for ring in lakes.rings {
                guard let first = ring.first else { continue }
                var w = first.x, e = first.x, s = first.y, n = first.y
                for p in ring { w = min(w, p.x); e = max(e, p.x); s = min(s, p.y); n = max(n, p.y) }
                guard Double(e) >= bounds.west, Double(w) <= bounds.east, Double(n) >= bounds.south,
                      Double(s) <= bounds.north else { continue }
                shapes.append(([ring.map { p in pixel(Double(p.x), Double(p.y)) }], Self.lake))
            }
        }
        // Rows each shape spans, so bands skip the shapes outside them without a look at their points.
        let spans = shapes.map { shape -> (lower: Double, upper: Double) in
            var minY = Double.infinity, maxY = -Double.infinity
            for ring in shape.rings { for p in ring { minY = min(minY, p.y); maxY = max(maxY, p.y) } }
            return (minY, maxY)
        }
        return Parallel.rows(height, width: width, initial: UInt16(0)) { rows, mask in
            for (shape, span) in zip(shapes, spans)
            where span.upper >= Double(rows.lowerBound) - 1 && span.lower <= Double(rows.upperBound) + 1 {
                Self.fill(shape.rings, value: shape.value, into: mask, width: width, height: height, rows: rows)
            }
        }
    }

    static func fill(_ rings: [[(x: Double, y: Double)]], value: UInt16, into mask: inout [UInt16], width: Int, height: Int) {
        mask.withUnsafeMutableBufferPointer { mask in
            fill(rings, value: value, into: mask, width: width, height: height, rows: 0..<height)
        }
    }

    /// Even-odd scanline fill at pixel centres.
    /// Only the rows in `rows` are written.
    static func fill(_ rings: [[(x: Double, y: Double)]], value: UInt16, into mask: UnsafeMutableBufferPointer<UInt16>,
                     width: Int, height: Int, rows: Range<Int>) {
        var minY = Double.infinity, maxY = -Double.infinity
        for ring in rings { for p in ring { minY = min(minY, p.y); maxY = max(maxY, p.y) } }
        guard maxY >= 0, minY < Double(height) else { return }
        let firstRow = max(rows.lowerBound, Int((minY - 0.5).rounded(.up)))
        let lastRow = min(rows.upperBound - 1, Int((maxY - 0.5).rounded(.down)))
        guard firstRow <= lastRow else { return }
        var crossings: [Double] = []
        for row in firstRow...lastRow {
            let y = Double(row) + 0.5
            crossings.removeAll(keepingCapacity: true)
            for ring in rings where ring.count >= 3 {
                var a = ring[ring.count - 1]
                for b in ring {
                    if (a.y <= y) != (b.y <= y) {
                        crossings.append(a.x + (y - a.y) / (b.y - a.y) * (b.x - a.x))
                    }
                    a = b
                }
            }
            crossings.sort()
            var i = 0
            while i + 1 < crossings.count {
                let from = max(0, Int((crossings[i] - 0.5).rounded(.up)))
                let to = min(width - 1, Int((crossings[i + 1] - 0.5).rounded(.down)))
                if from <= to {
                    let base = row * width
                    for col in from...to { mask[base + col] = value }
                }
                i += 2
            }
        }
    }
}

public extension MapStyle {
    /// Like `render`, plus the world around the data: land of countries without downloaded data in
    /// `unknownLand`, sea in `water`, and borders where neighbouring pixels belong to different countries.
    /// `mask` comes from `CountryOutlines.mask` for the same pixels as `grid`.
    /// `smoothBorders`: borders as smooth lines a few pixels wide (the map); off, one pixel (the globe, where a
    /// pixel is ~1°).
    func render(_ grid: HeightGrid, countries mask: [UInt16], cover: [UInt8]? = nil,
                exaggeration: Float = 1.5, smoothBorders: Bool = true, lines: Bool = true) -> [UInt8] {
        var out = render(grid, cover: cover, exaggeration: exaggeration, lines: lines)
        let w = grid.width, h = grid.height
        let land = unknownLand
        let border = contourColor
        // Borders: pixels on either side of a change between two countries, blurred twice and thresholded into a
        // smooth line a few pixels wide (the raw mask steps pixel by pixel).
        let lake = CountryOutlines.lake
        func isCountry(_ m: UInt16) -> Bool { m != 0 && m != lake }
        var edges = [Float](repeating: 0, count: lines ? w * h : 0)
        var hasBorder = false
        // Without lines no border is drawn: skip finding them.
        for row in 0..<(lines ? h : 0) {
            for col in 0..<w {
                let i = row * w + col
                let country = mask[i]
                guard isCountry(country) else { continue }
                for j in [col + 1 < w ? i + 1 : i, row + 1 < h ? i + w : i] where isCountry(mask[j]) && mask[j] != country {
                    edges[i] = 1; hasBorder = true
                    if smoothBorders { edges[j] = 1 }
                }
            }
        }
        let borderLine: [Float]? = !hasBorder || !lines ? nil : smoothBorders
            ? Self.boxBlur(Self.boxBlur(edges, width: w, height: h, radius: 2), width: w, height: h, radius: 2) : edges
        // Water: sea level in the data, or outside any country where there is no data.
        func isWater(_ i: Int) -> Bool {
            if mask[i] == CountryOutlines.lake { return true }
            let v = grid.heights[i]
            return v.isNaN ? mask[i] == 0 : v <= 0.5
        }
        // Rows in parallel; each writes only its own pixels.
        Parallel.writeRows(&out, rows: h) { rows, out in
            for row in rows {
                for col in 0..<w {
                    let i = row * w + col
                    let country = mask[i]
                    var c: (r: Float, g: Float, b: Float)?
                    if country == CountryOutlines.lake {
                        c = water
                    } else if grid.heights[i].isNaN {
                        c = country == 0 ? water : land
                    }
                    // Coast: water next to land, drawn on the water side.
                    if isWater(i) {
                        if !isWater(col > 0 ? i - 1 : i) || !isWater(col + 1 < w ? i + 1 : i)
                            || !isWater(row > 0 ? i - w : i) || !isWater(row + 1 < h ? i + w : i) {
                            out[i * 4] = UInt8(coast.r * 255)
                            out[i * 4 + 1] = UInt8(coast.g * 255)
                            out[i * 4 + 2] = UInt8(coast.b * 255)
                            continue
                        }
                    }
                    // A border between two countries (coasts are clear enough from the colours).
                    if let borderLine, isCountry(country) {
                        let t = min(1, max(0, (borderLine[i] - 0.1) / 0.2))
                        let a = t * t * (3 - 2 * t) * 0.8
                        if a > 0 {
                            let base = c ?? (Float(out[i * 4]) / 255, Float(out[i * 4 + 1]) / 255, Float(out[i * 4 + 2]) / 255)
                            c = (base.r + (border.r - base.r) * a, base.g + (border.g - base.g) * a,
                                 base.b + (border.b - base.b) * a)
                        }
                    }
                    if let c {
                        out[i * 4] = UInt8(max(0, min(255, c.r * 255)))
                        out[i * 4 + 1] = UInt8(max(0, min(255, c.g * 255)))
                        out[i * 4 + 2] = UInt8(max(0, min(255, c.b * 255)))
                    }
                }
            }
        }
        return out
    }
}

public extension ElevationTile {
    /// Every `step`-th sample (with the last row and column): an overview of the tile, e.g. 1201 → 101 samples
    /// (~1 km) for step 12, for maps of whole countries.
    func downsampled(step: Int) -> ElevationTile {
        let r = (rows - 1) / step + 1, c = (cols - 1) / step + 1
        var out = [Int16](repeating: 0, count: r * c)
        for row in 0..<r {
            let src = min(rows - 1, row * step) * cols
            for col in 0..<c { out[row * c + col] = heights[src + min(cols - 1, col * step)] }
        }
        return ElevationTile(id: id, rows: r, cols: c, heights: out)
    }
}
