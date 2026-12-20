import Foundation

/// Heights on a regular grid in local metres around a centre: the input for the map's terrain mesh and texture.
public struct HeightGrid: Sendable {
    public let width: Int
    public let height: Int
    /// Distance between neighbouring samples (metres), the same east-west and north-south.
    public let cellSize: Double
    public let center: GeoCoordinate
    /// Row-major, row 0 in the north. NaN where there is no data.
    public var heights: [Float]

    public init(width: Int, height: Int, cellSize: Double, center: GeoCoordinate, heights: [Float]) {
        precondition(heights.count == width * height)
        self.width = width; self.height = height; self.cellSize = cellSize; self.center = center; self.heights = heights
    }

    /// Sample `heightAt` on a `samples`×`samples` grid covering a square of `size` metres around `center`.
    public static func sample(center: GeoCoordinate, size: Double, samples: Int,
                              heightAt: (Double, Double) -> Float?) -> HeightGrid {
        let heights = sampleValues(center: center, size: size, samples: samples) { heightAt($0, $1) ?? .nan }
        return HeightGrid(width: samples, height: samples, cellSize: size / Double(samples - 1), center: center,
                          heights: heights)
    }

    /// `value(lat, lon)` on the `samples`×`samples` grid of a square of `size` metres around `center`, row-major,
    /// row 0 in the north (the positions of `sample`).
    /// `value` is called from several threads at once (rows in parallel): it must only read shared state.
    static func sampleValues<T>(center: GeoCoordinate, size: Double, samples: Int,
                                _ value: (Double, Double) -> T) -> [T] {
        guard samples > 0 else { return [] }
        let cell = size / Double(samples - 1)
        let metresPerDegreeLat = 111_320.0
        let metresPerDegreeLon = 111_320.0 * cos(center.latitude * .pi / 180)
        let first = value(center.latitude, center.longitude)
        return Parallel.rows(samples, width: samples, initial: first) { rows, out in
            for row in rows {
                let north = size / 2 - Double(row) * cell
                let lat = center.latitude + north / metresPerDegreeLat
                let base = row * samples
                for col in 0..<samples {
                    let east = Double(col) * cell - size / 2
                    out[base + col] = value(lat, center.longitude + east / metresPerDegreeLon)
                }
            }
        }
    }

    public subscript(row: Int, col: Int) -> Float {
        heights[min(max(row, 0), height - 1) * width + min(max(col, 0), width - 1)]
    }

    /// Grid position (fractional row, col) of a coordinate.
    public func position(of c: GeoCoordinate) -> (row: Double, col: Double) {
        let north = (c.latitude - center.latitude) * 111_320
        let east = (c.longitude - center.longitude) * 111_320 * cos(center.latitude * .pi / 180)
        let half = Double(width - 1) * cellSize / 2
        return ((half - north) / cellSize, (east + half) / cellSize)
    }
}

/// The map's look: colour by height and by what the ground is (land cover: forest, rock, glaciers, …), hill
/// shading and contour lines, drawn into an RGBA image (one pixel per grid sample) that is laid over the terrain
/// mesh.
public struct MapStyle: Sendable {
    public struct Stop: Sendable {
        public var height: Float
        public var color: (r: Float, g: Float, b: Float)
        public init(_ height: Float, _ r: Float, _ g: Float, _ b: Float) { self.height = height; color = (r, g, b) }
    }

    /// How a land cover class is painted: its colour, mixed over the height tint by `amount` (0: height tint
    /// only, 1: the class colour only). Hill shading and contours are drawn on top.
    public struct CoverPaint: Sendable {
        public var color: (r: Float, g: Float, b: Float)
        public var amount: Float
        public init(_ r: Float, _ g: Float, _ b: Float, _ amount: Float) { color = (r, g, b); self.amount = amount }
        public static let none = CoverPaint(0, 0, 0, 0)
    }

    /// Colour by height (between stops: interpolated).
    public var tints: [Stop]
    public var water: (r: Float, g: Float, b: Float)
    public var noData: (r: Float, g: Float, b: Float)
    /// Shading strength: 0 flat, 1 full.
    public var shading: Float
    public var contourInterval: Float
    /// Every n-th contour is drawn stronger.
    public var indexContourEvery: Int
    public var contourColor: (r: Float, g: Float, b: Float)
    public var contourOpacity: Float
    /// Land of countries without downloaded data.
    public var unknownLand: (r: Float, g: Float, b: Float)
    /// Line along coasts (water next to land), so sea and land can't be confused.
    public var coast: (r: Float, g: Float, b: Float)
    /// Paint per `LandCoverClass` (index = raw value); missing entries paint nothing.
    public var cover: [CoverPaint]

    /// Light and classic: green valleys, ochre and grey rock, white snow.
    public static let alpine = MapStyle(
        tints: [Stop(0, 0.66, 0.77, 0.60), Stop(700, 0.72, 0.80, 0.62), Stop(1500, 0.86, 0.84, 0.66),
                Stop(2300, 0.80, 0.72, 0.60), Stop(2900, 0.72, 0.69, 0.67), Stop(3300, 0.93, 0.94, 0.96),
                Stop(4500, 1.00, 1.00, 1.00)],
        water: (0.60, 0.76, 0.88), noData: (0.85, 0.85, 0.85), shading: 0.85,
        contourInterval: 100, indexContourEvery: 5, contourColor: (0.35, 0.25, 0.18), contourOpacity: 0.4,
        unknownLand: (0.22, 0.23, 0.25), coast: (0.10, 0.35, 0.60),
        cover: MapStyle.palette([
            .tree: CoverPaint(0.42, 0.58, 0.36, 0.75),
            .shrub: CoverPaint(0.62, 0.68, 0.46, 0.55),
            .grass: CoverPaint(0.72, 0.81, 0.56, 0.5),
            .crop: CoverPaint(0.86, 0.85, 0.63, 0.5),
            .built: CoverPaint(0.82, 0.72, 0.70, 0.65),
            .bare: CoverPaint(0.76, 0.73, 0.69, 0.8),  // rock and scree: grey, also above the white height tints
            .snow: CoverPaint(0.97, 0.98, 1.00, 0.9),
            .water: CoverPaint(0.60, 0.76, 0.88, 1),
            .wetland: CoverPaint(0.63, 0.75, 0.68, 0.55),
            .mangrove: CoverPaint(0.38, 0.55, 0.40, 0.7),
            .moss: CoverPaint(0.72, 0.73, 0.60, 0.5),
        ]))

    /// Paint table indexed by class raw value.
    public static func palette(_ paints: [LandCoverClass: CoverPaint]) -> [CoverPaint] {
        LandCoverClass.allCases.map { paints[$0] ?? .none }
    }

    public init(tints: [Stop], water: (r: Float, g: Float, b: Float), noData: (r: Float, g: Float, b: Float),
                shading: Float, contourInterval: Float, indexContourEvery: Int,
                contourColor: (r: Float, g: Float, b: Float), contourOpacity: Float,
                unknownLand: (r: Float, g: Float, b: Float) = (0, 0, 0),
                coast: (r: Float, g: Float, b: Float) = (1, 1, 1), cover: [CoverPaint] = []) {
        self.tints = tints; self.water = water; self.noData = noData; self.shading = shading
        self.contourInterval = contourInterval; self.indexContourEvery = indexContourEvery
        self.contourColor = contourColor; self.contourOpacity = contourOpacity
        self.unknownLand = unknownLand
        self.coast = coast
        self.cover = cover
    }

    public func tint(_ h: Float) -> (r: Float, g: Float, b: Float) {
        guard let first = tints.first, let last = tints.last else { return noData }
        if h <= first.height { return first.color }
        if h >= last.height { return last.color }
        for (a, b) in zip(tints, tints.dropFirst()) where h <= b.height {
            let t = (h - a.height) / (b.height - a.height)
            return (a.color.r + (b.color.r - a.color.r) * t, a.color.g + (b.color.g - a.color.g) * t,
                    a.color.b + (b.color.b - a.color.b) * t)
        }
        return last.color
    }

    /// Hill shading (0…1, 1 = facing the light) for a slope, lit from the north-west, 45° high (the usual
    /// cartographic convention: shadows fall to the south-east, which reads as relief rather than as valleys).
    public static func shade(dzdx: Float, dzdy: Float) -> Float {
        // Dot the unit surface normal with the fixed NW light. Algebraically the same
        // as slope/aspect shading, without atan, atan2, sin and cos for every texel.
        let value = (Float(0.7071067811865476) + 0.5 * (dzdx - dzdy))
            / (1 + dzdx * dzdx + dzdy * dzdy).squareRoot()
        return max(0, min(1, value))
    }

    /// RGBA, 8 bits per channel, one pixel per grid sample.
    /// - Parameter cover: `LandCoverClass` raw value per grid sample (see `HeightGrid.sampleClasses`), or nil to
    ///   colour by height alone. Class edges are softened over the neighbouring pixels.
    /// - Parameter lines: draw contours (off when the GPU draws them sharp from `lineTexture`).
    public func render(_ grid: HeightGrid, cover: [UInt8]? = nil, exaggeration: Float = 1.5,
                       lines: Bool = true) -> [UInt8] {
        precondition(cover == nil || cover?.count == grid.width * grid.height)
        var out = [UInt8](repeating: 255, count: grid.width * grid.height * 4)
        let w = grid.width, hgt = grid.height
        guard w > 0, hgt > 0 else { return out }
        let cell = Float(grid.cellSize)
        let flatShade = Self.shade(dzdx: 0, dzdy: 0)
        // Premultiplied paint per class value (all 256, so any byte is a valid index): r, g, b, amount.
        var paint = [SIMD4<Float>](repeating: .zero, count: 256)
        for (k, p) in self.cover.enumerated() where k > 0 && k < 256 {
            paint[k] = SIMD4(p.color.r * p.amount, p.color.g * p.amount, p.color.b * p.amount, p.amount)
        }
        // Contours follow slightly smoothed heights: the raw 30 m data is noisy enough to fray them.
        let smooth = lines && contourOpacity > 0
            ? Self.smoothed(Self.smoothed(grid.heights, width: w, height: hgt), width: w, height: hgt) : []
        let water8 = Int(LandCoverClass.water.rawValue)
        if Task.isCancelled { return out }
        let classes = cover ?? [], hasCover = cover != nil
        // Rows in parallel, each writing only its own pixels, reading plain buffers: no reference counting per
        // pixel, which threads would wait for each other on.
        grid.heights.withUnsafeBufferPointer { heights in paint.withUnsafeBufferPointer { paint in
        classes.withUnsafeBufferPointer { classes in smooth.withUnsafeBufferPointer { smooth in
        tints.withUnsafeBufferPointer { stops in
            nonisolated(unsafe) let (heights, paint, classes, smooth, stops) = (heights, paint, classes, smooth, stops)
            @inline(__always) func height(_ row: Int, _ col: Int) -> Float {
                heights[min(max(row, 0), hgt - 1) * w + min(max(col, 0), w - 1)]
            }
            Parallel.writeRows(&out, rows: hgt) { rows, out in
                for row in rows {
                    for col in 0..<w {
                        let h = heights[row * w + col]
                        var c: (r: Float, g: Float, b: Float)
                        if h.isNaN {
                            c = noData
                        } else if h <= 0.5 {
                            c = water
                        } else {
                            c = Self.tint(h, stops: stops, noData: noData)
                            let dzdx = (height(row, col + 1) - height(row, col - 1)) / (2 * cell) * exaggeration
                            let dzdy = (height(row - 1, col) - height(row + 1, col)) / (2 * cell) * exaggeration
                            if hasCover {
                                // The pixel's class (weight 0.4) and its four neighbours' (0.15 each), so the 30–90 m
                                // cells don't show as steps on the finer texture.
                                let i = row * w + col
                                // Lakes are flat: "water" on a slope is deep shadow the satellite took for water
                                // (north faces, glaciers); there the height tint shows instead.
                                let sloped = !(hypot(dzdx, dzdy) / exaggeration < 0.1)
                                @inline(__always) func kind(_ j: Int) -> Int {
                                    let k = Int(classes[j])
                                    return sloped && k == water8 ? 0 : k
                                }
                                let k = kind(i)
                                let kw = kind(col > 0 ? i - 1 : i), ke = kind(col + 1 < w ? i + 1 : i)
                                let kn = kind(row > 0 ? i - w : i), ks = kind(row + 1 < hgt ? i + w : i)
                                let m = paint[k] * 0.4 + (paint[kw] + paint[ke] + paint[kn] + paint[ks]) * 0.15
                                let a = m.w
                                c = (c.r * (1 - a) + m.x, c.g * (1 - a) + m.y, c.b * (1 - a) + m.z)
                            }
                            if !dzdx.isNaN && !dzdy.isNaN {
                                // Relative to flat ground, so plains keep their tint; shadows darken, lit slopes
                                // brighten.
                                let s = Self.shade(dzdx: dzdx, dzdy: dzdy) / flatShade
                                let factor = 1 + (s - 1) * shading * 0.6
                                c = (c.r * factor, c.g * factor, c.b * factor)
                            }
                            if !smooth.isEmpty, let strength = contour(at: row * w + col, col: col, row: row,
                                                                       smooth: smooth, width: w, height: hgt) {
                                let a = contourOpacity * strength
                                c = (c.r + (contourColor.r - c.r) * a, c.g + (contourColor.g - c.g) * a,
                                     c.b + (contourColor.b - c.b) * a)
                            }
                        }
                        let i = (row * w + col) * 4
                        out[i] = UInt8(max(0, min(255, c.r * 255)))
                        out[i + 1] = UInt8(max(0, min(255, c.g * 255)))
                        out[i + 2] = UInt8(max(0, min(255, c.b * 255)))
                    }
                }
            }
        } } } } }
        return out
    }

    /// `tint(_:)` from a plain buffer of the stops.
    @inline(__always)
    private static func tint(_ h: Float, stops: UnsafeBufferPointer<Stop>,
                             noData: (r: Float, g: Float, b: Float)) -> (r: Float, g: Float, b: Float) {
        guard let first = stops.first, let last = stops.last else { return noData }
        if h <= first.height { return first.color }
        if h >= last.height { return last.color }
        for j in 1..<stops.count where h <= stops[j].height {
            let a = stops[j - 1], b = stops[j]
            let t = (h - a.height) / (b.height - a.height)
            return (a.color.r + (b.color.r - a.color.r) * t, a.color.g + (b.color.g - a.color.g) * t,
                    a.color.b + (b.color.b - a.color.b) * t)
        }
        return last.color
    }

    /// Contour line strength at a pixel (0…1, index contours stronger), nil off the lines. Anti-aliased: the
    /// distance to the nearest contour level, in pixels, is the height difference over the slope, so lines have the
    /// same width on gentle and steep ground. Where contours crowd closer than a few pixels (cliffs, small-scale
    /// views) the ordinary ones fade out, then the index ones, instead of turning into a grey band.
    private func contour(at i: Int, col: Int, row: Int, smooth: UnsafeBufferPointer<Float>, width w: Int,
                         height h: Int) -> Float? {
        let v = smooth[i]
        let east = col + 1 < w ? 1 : 0, west = col > 0 ? 1 : 0, south = row + 1 < h ? 1 : 0, north = row > 0 ? 1 : 0
        let gx = east + west > 0 ? (smooth[i + east] - smooth[i - west]) / Float(east + west) : 0
        let gy = south + north > 0 ? (smooth[i + south * w] - smooth[i - north * w]) / Float(south + north) : 0
        let slope = hypot(gx, gy)  // metres per pixel
        guard !v.isNaN, !slope.isNaN, slope > 1e-3 else { return nil }
        let level = (v / contourInterval).rounded()
        let distance = abs(v - level * contourInterval) / slope  // pixels
        let isIndex = Int(level) % indexContourEvery == 0
        let halfWidth: Float = isIndex ? 1.5 : 1.0
        let coverage = min(1, halfWidth + 0.5 - distance)
        guard coverage > 0 else { return nil }
        let spacing = contourInterval / slope * (isIndex ? Float(indexContourEvery) : 1)
        let fade = min(1, max(0, (spacing - 5) / 4))
        let strength = coverage * fade * (isIndex ? 1 : 0.6)
        return strength > 0 ? strength : nil
    }

    /// Heights smoothed with a 5×5 binomial kernel (σ ≈ 1 pixel), ignoring missing samples; NaN where all are.
    static func smoothed(_ heights: [Float], width w: Int, height h: Int) -> [Float] {
        // Bands of rows in parallel. Only five horizontal rows feed each vertical row: a rolling buffer per band
        // avoids two full-size scratch images (~128 MiB together for a 4096² texture).
        heights.withUnsafeBufferPointer { heights in
            nonisolated(unsafe) let heights = heights
            return Parallel.rows(h, width: w, initial: Float.nan) { rows, out in
                var sumV = [Float](repeating: 0, count: 5 * w), sumW = sumV
                sumV.withUnsafeMutableBufferPointer { sumV in
                    sumW.withUnsafeMutableBufferPointer { sumW in
                        smoothRows(rows, heights: heights, width: w, height: h, sumV: sumV, sumW: sumW, out: out)
                    }
                }
            }
        }
    }

    /// The 5×5 binomial kernel (1 4 6 4 1 per axis) over `rows`; see `smoothed`.
    private static func smoothRows(_ rows: Range<Int>, heights: UnsafeBufferPointer<Float>, width w: Int, height h: Int,
                                   sumV: UnsafeMutableBufferPointer<Float>, sumW: UnsafeMutableBufferPointer<Float>,
                                   out: UnsafeMutableBufferPointer<Float>) {
        @inline(__always) func weight(_ k: Int) -> Float { k == 2 ? 6 : k == 1 || k == 3 ? 4 : 1 }
        var nextRow = max(0, rows.lowerBound - 2)
        for row in rows {
            while nextRow <= min(h - 1, row + 2) {
                let base = nextRow * w, slot = (nextRow % 5) * w
                for col in 0..<w {
                    var sv: Float = 0, sw: Float = 0
                    for k in 0..<5 {
                        let v = heights[base + min(max(col + k - 2, 0), w - 1)]
                        if !v.isNaN { sv += v * weight(k); sw += weight(k) }
                    }
                    sumV[slot + col] = sv
                    sumW[slot + col] = sw
                }
                nextRow += 1
            }
            for col in 0..<w {
                var sv: Float = 0, sw: Float = 0
                for k in 0..<5 {
                    let j = (min(max(row + k - 2, 0), h - 1) % 5) * w + col
                    sv += sumV[j] * weight(k); sw += sumW[j] * weight(k)
                }
                if sw > 0 { out[row * w + col] = sv / sw }
            }
        }
    }

    /// An RGBA texture blurred by two box passes of `radius` pixels (edges repeated): the peak finder's terrain,
    /// seen from the ground, shows the land cover's pixel edges as steps; blurred over a few tens of metres it
    /// reads like real vegetation and rock borders.
    public static func blurred(_ pixels: [UInt8], width w: Int, height h: Int, radius r: Int) -> [UInt8] {
        guard r > 0, w > 0, h > 0, pixels.count == w * h * 4 else { return pixels }
        var a = pixels, b = pixels
        for _ in 0..<2 {
            boxRows(a, into: &b, width: w, height: h, radius: r)
            boxColumns(b, into: &a, width: w, height: h, radius: r)
        }
        return a
    }

    private static func boxRows(_ src: [UInt8], into dst: inout [UInt8], width w: Int, height h: Int, radius r: Int) {
        let n = UInt32(2 * r + 1)
        src.withUnsafeBufferPointer { src in
            nonisolated(unsafe) let src = src
            Parallel.writeRows(&dst, rows: h) { rows, dst in
                for row in rows {
                    let base = row * w * 4
                    for c in 0..<4 {
                        var sum: UInt32 = 0
                        for k in -r...r { sum += UInt32(src[base + min(max(k, 0), w - 1) * 4 + c]) }
                        for col in 0..<w {
                            dst[base + col * 4 + c] = UInt8((sum + n / 2) / n)
                            sum += UInt32(src[base + min(col + r + 1, w - 1) * 4 + c])
                            sum -= UInt32(src[base + max(col - r, 0) * 4 + c])
                        }
                    }
                }
            }
        }
    }

    private static func boxColumns(_ src: [UInt8], into dst: inout [UInt8], width w: Int, height h: Int, radius r: Int) {
        let n = UInt32(2 * r + 1), stride = w * 4
        src.withUnsafeBufferPointer { src in
            nonisolated(unsafe) let src = src
            // Bands of columns (as "rows" of the parallel split), each walking down the image.
            Parallel.writeRows(&dst, rows: w) { cols, dst in
                var sums = [UInt32](repeating: 0, count: cols.count * 4)
                for (j, col) in cols.enumerated() {
                    for c in 0..<4 {
                        var sum: UInt32 = 0
                        for k in -r...r { sum += UInt32(src[min(max(k, 0), h - 1) * stride + col * 4 + c]) }
                        sums[j * 4 + c] = sum
                    }
                }
                for row in 0..<h {
                    let add = min(row + r + 1, h - 1) * stride, remove = max(row - r, 0) * stride
                    for (j, col) in cols.enumerated() {
                        for c in 0..<4 {
                            let i = col * 4 + c
                            dst[row * stride + i] = UInt8((sums[j * 4 + c] + n / 2) / n)
                            sums[j * 4 + c] += UInt32(src[add + i])
                            sums[j * 4 + c] -= UInt32(src[remove + i])
                        }
                    }
                }
            }
        }
    }

    /// Box blur with edge samples repeated (two passes approximate a Gaussian).
    static func boxBlur(_ v: [Float], width w: Int, height h: Int, radius r: Int) -> [Float] {
        let n = Float(2 * r + 1)
        var tmp = [Float](repeating: 0, count: v.count), out = tmp
        for row in 0..<h {
            let base = row * w
            var sum: Float = 0
            for k in -r...r { sum += v[base + min(max(k, 0), w - 1)] }
            for col in 0..<w {
                tmp[base + col] = sum / n
                sum += v[base + min(col + r + 1, w - 1)] - v[base + max(col - r, 0)]
            }
        }
        for col in 0..<w {
            var sum: Float = 0
            for k in -r...r { sum += tmp[min(max(k, 0), h - 1) * w + col] }
            for row in 0..<h {
                out[row * w + col] = sum / n
                sum += tmp[min(row + r + 1, h - 1) * w + col] - tmp[max(row - r, 0) * w + col]
            }
        }
        return out
    }
}

/// What the GPU needs to draw contours and borders sharp at any zoom (`MapSurface.metal`), per texture pixel:
/// RGBA, 8 bits each. R and G: a 16-bit value, (height + 500 m) in whole metres (smoothed heights) shifted left by 2,
/// plus the kind of ground (0 water, 1 land without downloaded data, 2 downloaded land). B: distance to the nearest
/// border between countries, `borderLimit` pixels at 255. A: distance to the nearest river or stream in the low 7
/// bits (`waterLimit` pixels at 127), the top bit set when it is a stream.
public enum MapLines {
    public static let heightOffset: Float = 500
    public static let borderLimit: Float = 12
    public static let waterLimit: Float = 8

    public static func texture(_ grid: HeightGrid, known: [Bool]?, countries mask: [UInt16]?,
                               borderDistance: [Float]?,
                               waterways: (distance: [Float], stream: [Bool])? = nil) -> [UInt8] {
        let w = grid.width, h = grid.height
        let smooth = MapStyle.smoothed(MapStyle.smoothed(grid.heights, width: w, height: h), width: w, height: h)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        // Plain buffers for the per-pixel loop (no reference counting per pixel across threads); empty when absent.
        let mask = mask ?? [], known = known ?? [], borders = borderDistance ?? []
        let water = waterways?.distance ?? [], stream = waterways?.stream ?? []
        let hasWater = waterways != nil
        grid.heights.withUnsafeBufferPointer { raw in smooth.withUnsafeBufferPointer { smooth in
        mask.withUnsafeBufferPointer { mask in known.withUnsafeBufferPointer { known in
        borders.withUnsafeBufferPointer { borders in water.withUnsafeBufferPointer { water in
        stream.withUnsafeBufferPointer { stream in
            nonisolated(unsafe) let (raw, smooth, mask, known, borders, water, stream) =
                (raw, smooth, mask, known, borders, water, stream)
            Parallel.writeRows(&out, rows: h) { rows, out in
                for i in (rows.lowerBound * w)..<(rows.upperBound * w) {
                    let height = raw[i]
                    let lake = !mask.isEmpty && mask[i] == CountryOutlines.lake
                    let kind: UInt32 = height.isNaN || height <= 0.5 || lake ? 0 : known.isEmpty || known[i] ? 2 : 1
                    let v = smooth[i]
                    let metres = UInt32(max(0, min(16383, ((v.isNaN ? 0 : v) + heightOffset).rounded())))
                    let packed = metres << 2 | kind
                    out[i * 4] = UInt8(packed >> 8)
                    out[i * 4 + 1] = UInt8(packed & 255)
                    let d = borders.isEmpty ? borderLimit : borders[i]
                    out[i * 4 + 2] = UInt8(max(0, min(255, (d / borderLimit * 255).rounded())))
                    if hasWater {
                        let a = UInt8(max(0, min(127, (water[i] / waterLimit * 127).rounded())))
                        out[i * 4 + 3] = stream[i] ? a | 0x80 : a
                    }
                }
            }
        } } } } } } }
        return out
    }
}
