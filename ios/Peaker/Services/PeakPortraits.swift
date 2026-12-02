import Foundation
import PeakerKit
import UIKit

/// Little 3D pictures of the peaks in the peak book (`PeakPortrait`), rendered from the downloaded elevation
/// data (coloured by its land cover where downloaded) and kept on disk, so each is drawn once. Once a country's
/// land cover arrives, its peaks are drawn again with it (another file name).
///
/// Views ask with `image(for:)` and `request(_:)`: the picture appears once rendered. A peak outside the
/// downloaded countries has none (until its country is installed).
@MainActor
@Observable
final class PeakPortraits {
    private(set) var images: [String: UIImage] = [:]

    @ObservationIgnored private let tileLoader: TileLoader
    @ObservationIgnored private let landCover = LandCoverLoader()
    @ObservationIgnored private let packs: PackStore
    @ObservationIgnored private var queue: [(key: String, coordinate: GeoCoordinate)] = []
    @ObservationIgnored private var isRendering = false
    /// Keys that had no data, with the packs version they were tried with.
    @ObservationIgnored private var missing: [String: Int] = [:]

    nonisolated private static let version = "v1"
    nonisolated private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("PeakPortraits", isDirectory: true)
    }()

    init(tileLoader: TileLoader, packs: PackStore) {
        self.tileLoader = tileLoader
        self.packs = packs
    }

    /// The peak the picture of an entry shows: its highest peak with a position.
    static func subject(of entry: PeakEntry) -> GeoCoordinate? {
        entry.peaks.filter { $0.coordinate != nil }.max { ($0.elevation ?? 0) < ($1.elevation ?? 0) }?.coordinate
    }

    nonisolated static func key(_ c: GeoCoordinate) -> String {
        "\(version)_\(String(format: "%.4f_%.4f", c.latitude, c.longitude))"
    }

    /// Name of the picture: with `_lc` when drawn with land cover (pictures from before it was downloaded have
    /// none, and are drawn again once it is).
    private func fileKey(_ c: GeoCoordinate) -> String {
        Self.key(c) + (packs.hasLandCover(at: c) ? "_lc" : "")
    }

    func image(for coordinate: GeoCoordinate) -> UIImage? { images[fileKey(coordinate)] }

    /// Load the picture from disk, or render it when the elevation data is there.
    func request(_ coordinate: GeoCoordinate) {
        let key = fileKey(coordinate)
        guard images[key] == nil, !queue.contains(where: { $0.key == key }) else { return }
        if missing[key] == packs.version { return }
        let file = Self.directory.appendingPathComponent(key + ".png")
        if let image = UIImage(contentsOfFile: file.path) {
            images[key] = image
            return
        }
        queue.append((key, coordinate))
        if !isRendering { Task { await renderQueue() } }
    }

    /// One at a time: a render may load several 30 m tiles.
    private func renderQueue() async {
        isRendering = true
        defer { isRendering = false }
        while !queue.isEmpty {
            let (key, coordinate) = queue.removeFirst()
            let snapshot = packs.snapshot()
            let version = packs.version
            let image = await Self.render(coordinate, packs: snapshot, loader: tileLoader, landCover: landCover,
                                          version: version)
            if let image {
                images[key] = image
                let file = Self.directory.appendingPathComponent(key + ".png")
                Task.detached(priority: .utility) {
                    try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                    try? image.pngData()?.write(to: file, options: .atomic)
                }
            } else {
                missing[key] = version
            }
        }
    }

    nonisolated private static func render(_ center: GeoCoordinate, packs: PackSnapshot, loader: TileLoader,
                                           landCover: LandCoverLoader, version: Int) async -> UIImage? {
        let options = PeakPortrait.Options()
        let ids = TileID.covering(center: center, radius: options.radius * 1.2)
        guard ids.allSatisfy({ packs.tileFiles[$0] != nil || packs.tileFiles30[$0] != nil
                               || packs.landTiles?.contains($0) == false }) else { return nil }
        let peaks = PeakDatabase.peaks(in: packs.peakDatabases,
                                       boxes: GeoBox.covering(ids, margin: TileLoader.summitMargin))
        let tiles = await loader.tiles(ids, near: Set(ids), files: packs.tileFiles, files30: packs.tileFiles30,
                                       peaks: peaks, version: version)
        let terrain = TerrainModel(covering: ids, tiles: tiles) { packs.landTiles?.contains($0) }
        let covers = await landCover.tiles(ids, files: packs.landCoverFiles, files30: packs.landCoverFiles30,
                                           highDetail: true, step: 1)
        var cover: (@Sendable (Double, Double) -> UInt8)?
        if !covers.isEmpty {
            cover = { @Sendable lat, lon in
                covers[TileID.containing(latitude: lat, longitude: lon)]?.value(latitude: lat, longitude: lon) ?? 0
            }
        }
        let landCoverAt = cover
        return await Task.detached(priority: .userInitiated) {
            guard let picture = PeakPortrait.render(latitude: center.latitude, longitude: center.longitude,
                                                    options: options, cover: landCoverAt,
                                                    height: { terrain.height(latitude: $0, longitude: $1) })
            else { return nil }
            return image(picture)
        }.value
    }

    nonisolated private static func image(_ picture: PeakPortrait.Image) -> UIImage? {
        let data = Data(picture.rgba) as CFData
        guard let provider = CGDataProvider(data: data),
              let cg = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: picture.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true,
                               intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg, scale: 2, orientation: .up)
    }
}
