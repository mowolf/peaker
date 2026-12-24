import Foundation
import PeakerKit
import UIKit

/// Little 3D pictures of the peaks in the peak book (`PeakPortrait`), rendered from the downloaded elevation
/// data (coloured by its land cover where downloaded) and kept on disk, so each is drawn once. Once a country's
/// land cover arrives, its peaks are drawn again with it (another file name).
///
/// Views ask with `image(for:)` and `request(_:)`: the picture appears once rendered. For a peak outside the
/// downloaded countries (wishlist peaks, mostly) just the few tiles around its summit are fetched from the data
/// server into Caches (~1.4 MB each, over mobile data only when country downloads may use it); a peak where the
/// server has no elevation data has no picture.
@MainActor
@Observable
final class PeakPortraits {
    private(set) var images: [String: UIImage] = [:]

    @ObservationIgnored private let tileLoader: TileLoader
    @ObservationIgnored private let landCover: LandCoverLoader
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
    /// Tiles fetched for pictures of peaks outside the downloaded countries (`tiles/90`, `tiles/lc90`).
    nonisolated private static let fetchedDirectory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("PortraitTiles", isDirectory: true)
    }()

    /// Whether fetching tiles may use mobile data (the country downloads' setting).
    @ObservationIgnored private let allowsMobileData: @MainActor () -> Bool

    init(tileLoader: TileLoader, landCover: LandCoverLoader, packs: PackStore,
         allowsMobileData: @escaping @MainActor () -> Bool = { false }) {
        self.tileLoader = tileLoader
        self.landCover = landCover
        self.packs = packs
        self.allowsMobileData = allowsMobileData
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
            guard images[key] == nil else { continue }  // asked for again while it was being drawn
            let snapshot = packs.snapshot()
            let version = packs.version
            let server = packs.baseURL.map { Server(v1: $0.appendingPathComponent("v1"),
                                                    allowsMobileData: allowsMobileData()) }
            switch await Self.render(coordinate, packs: snapshot, server: server, loader: tileLoader,
                                     landCover: landCover, version: version) {
            case .image(let image):
                images[key] = image
                let file = Self.directory.appendingPathComponent(key + ".png")
                Task.detached(priority: .utility) {
                    try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                    try? image.pngData()?.write(to: file, options: .atomic)
                }
            case .noData:
                missing[key] = version
            case .tryLater:
                break  // e.g. offline: asked again when the row shows next time
            }
        }
    }

    private struct Server: Sendable {
        var v1: URL
        var allowsMobileData: Bool
    }

    private enum Outcome: Sendable {
        case image(UIImage)
        /// No elevation data for the place (not on the server either): not tried again until the packs change.
        case noData
        /// The tiles couldn't be fetched (offline, Wi-Fi only): tried again on the next request.
        case tryLater
    }

    nonisolated private static func render(_ center: GeoCoordinate, packs: PackSnapshot, server: Server?,
                                           loader: TileLoader, landCover: LandCoverLoader,
                                           version: Int) async -> Outcome {
        let options = PeakPortrait.Options()
        let ids = TileID.covering(center: center, radius: options.radius * 1.2)
        var files = packs.tileFiles, coverFiles = packs.landCoverFiles
        // Outside the downloaded countries: the tiles the server has, fetched one by one.
        let notDownloaded = ids.filter { packs.tileFiles[$0] == nil && packs.tileFiles30[$0] == nil }
        for id in notDownloaded {
            guard let land = packs.landTiles else { return server == nil ? .noData : .tryLater }  // no catalog yet
            guard land.contains(id) else { continue }  // sea, or no data there
            guard let server else { return .noData }
            do {
                files[id] = try await fetch(id, resolution: "90", from: server)
            } catch PackError.badResponse(404) {
                return .noData
            } catch {
                return .tryLater
            }
            if packs.landCoverFiles[id] == nil, let cover = try? await fetch(id, resolution: "lc90", from: server) {
                coverFiles[id] = cover  // optional: without it, colours are guessed from height and slope
            }
        }
        guard ids.allSatisfy({ files[$0] != nil || packs.tileFiles30[$0] != nil
                               || packs.landTiles?.contains($0) == false }) else { return .noData }
        let peaks = PeakDatabase.peaks(in: packs.peakDatabases,
                                       boxes: GeoBox.covering(ids, margin: TileLoader.summitMargin))
        let tiles = await loader.tiles(ids, near: Set(ids), files: files, files30: packs.tileFiles30,
                                       peaks: peaks, version: version)
        let terrain = TerrainModel(covering: ids, tiles: tiles) { packs.landTiles?.contains($0) }
        let covers = await landCover.tiles(ids, files: coverFiles, files30: packs.landCoverFiles30,
                                           highDetail: true, step: 1)
        var cover: (@Sendable (Double, Double) -> UInt8)?
        if !covers.isEmpty {
            cover = { @Sendable lat, lon in
                covers[TileID.containing(latitude: lat, longitude: lon)]?.value(latitude: lat, longitude: lon) ?? 0
            }
        }
        let landCoverAt = cover
        let rendered = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let picture = PeakPortrait.render(latitude: center.latitude, longitude: center.longitude,
                                                    options: options, cover: landCoverAt,
                                                    height: { terrain.height(latitude: $0, longitude: $1) })
            else { return nil }
            return image(picture)
        }.value
        return rendered.map(Outcome.image) ?? .noData
    }

    /// A tile from the data server, kept in Caches (fetched once).
    nonisolated private static func fetch(_ id: TileID, resolution: String, from server: Server) async throws -> URL {
        let name = PackDownloader.fileName(id.name, resolution)
        let dir = fetchedDirectory.appendingPathComponent("tiles/\(resolution)", isDirectory: true)
        let file = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let url = server.v1.appendingPathComponent(PackDownloader.remotePath(id.name, resolution))
        let data = try await PackDownloader.fetch(url, session: PackDownloader.session(
            allowsMobileData: server.allowsMobileData))
        guard !data.isEmpty else { throw PackError.badResponse(404) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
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
