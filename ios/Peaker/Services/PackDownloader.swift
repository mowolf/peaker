import CryptoKit
import Foundation
import PeakerKit

enum PackError: LocalizedError {
    case noServer, badResponse(Int), checksumMismatch(String), decompressionFailed
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The connection is mobile data (or Low Data Mode) and the download may only use Wi-Fi.
    case needsWiFi

    var errorDescription: String? {
        switch self {
        case .noServer: String(localized: "No download server is configured for this build.")
        case .badResponse(let code): String(localized: "The server answered with HTTP \(code).")
        case .checksumMismatch(let file): String(localized: "\(file) was damaged during download. Please try again.")
        case .decompressionFailed: String(localized: "The peak database could not be unpacked.")
        case .needsWiFi:
            String(localized: "Stopped: no Wi-Fi. Downloads over mobile data are off in Settings.")
        case .notEnoughSpace(let needed, let available):
            String(localized: "Not enough free space: the download needs \(Self.size(needed)), \(Self.size(available)) are free.")
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Networking and file checks for pack downloads. Stateless and off the main actor; `PackStore` keeps the
/// bookkeeping (which pack owns which tiles).
enum PackDownloader {
    /// Session for the catalog and manifests (the files themselves go through `BackgroundDownloader`): Wi-Fi only
    /// refuses mobile data, hotspots and Low Data Mode. Requests then fail right away (see `PackError.needsWiFi`)
    /// instead of waiting.
    /// - Parameter waits: wait for a suitable connection after all, for a download that goes on after a restart.
    static func session(allowsMobileData: Bool, waits: Bool = false) -> URLSession {
        switch (allowsMobileData, waits) {
        case (true, false): anyNetwork
        case (false, false): wifiOnly
        case (true, true): anyNetworkWaiting
        case (false, true): wifiOnlyWaiting
        }
    }

    private static let anyNetwork = makeSession(allowsMobileData: true, waits: false)
    private static let wifiOnly = makeSession(allowsMobileData: false, waits: false)
    private static let anyNetworkWaiting = makeSession(allowsMobileData: true, waits: true)
    private static let wifiOnlyWaiting = makeSession(allowsMobileData: false, waits: true)

    private static func makeSession(allowsMobileData: Bool, waits: Bool) -> URLSession {
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = allowsMobileData
        config.allowsConstrainedNetworkAccess = allowsMobileData
        config.waitsForConnectivity = waits
        return URLSession(configuration: config)
    }

    /// A request was refused because the connection is mobile data / Low Data Mode (Wi-Fi-only session).
    static func isRefusedForMobileData(_ error: any Error) -> Bool {
        guard let reason = (error as? URLError)?.networkUnavailableReason else { return false }
        return reason == .expensive || reason == .constrained
    }

    /// File extension in the store: elevation tiles (`.pkt`, keys "90"/"30") or land cover ("lc90"/"lc30", `.pkl`).
    static func fileExtension(_ resolution: String) -> String { resolution.hasPrefix("lc") ? ".pkl" : ".pkt" }

    static func fileName(_ name: String, _ resolution: String) -> String { name + fileExtension(resolution) }

    /// Path of a tile under `v1/` (docs/pack-format.md): `tiles/90/N46E007.pkt`, `landcover/90/N46E007.pkl`.
    static func remotePath(_ name: String, _ resolution: String) -> String {
        resolution.hasPrefix("lc") ? "landcover/\(resolution.dropFirst(2))/\(name).pkl" : "tiles/\(resolution)/\(name).pkt"
    }

    static func fetch(_ url: URL, session: URLSession = .shared) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw PackError.badResponse(http.statusCode)
        }
        return data
    }

    /// Tiles that must be downloaded: missing on disk, or a different version than the manifest lists.
    /// Files without a recorded checksum (stored by an older app version) are hashed once; their checksums
    /// are returned in `hashed` so the caller can record them.
    static func outdatedTiles(_ tiles: [PackManifest.TileFile], in dir: URL, resolution: String,
                              known: [String: String]) -> (outdated: [PackManifest.TileFile], hashed: [String: String]) {
        var outdated: [PackManifest.TileFile] = []
        var hashed: [String: String] = [:]
        for t in tiles {
            let url = dir.appendingPathComponent(fileName(t.name, resolution))
            guard FileManager.default.fileExists(atPath: url.path) else {
                outdated.append(t)
                continue
            }
            let local: String?
            if let sha = known[t.name] {
                local = sha
            } else {
                local = (try? Data(contentsOf: url, options: .mappedIfSafe)).map(sha256)
                if let local { hashed[t.name] = local }
            }
            if local != t.sha256 { outdated.append(t) }
        }
        return (outdated, hashed)
    }

    /// Download tiles in a background session, reporting each tile once it is verified and in place.
    ///
    /// All tiles are handed to the system at once (it runs a few at a time): only then do they keep downloading
    /// while the app is suspended.
    static func downloadTiles(_ tiles: [PackManifest.TileFile], resolution: String, from v1: URL, to dir: URL,
                              downloader: BackgroundDownloader, pack: String, priority: Float,
                              finished: @escaping @Sendable (PackManifest.TileFile) async -> Void) async throws {
        try await withThrowingTaskGroup(of: PackManifest.TileFile.self) { group in
            for t in tiles {
                group.addTask {
                    try await downloader.download(v1.appendingPathComponent(remotePath(t.name, resolution)),
                                                  sha256: t.sha256, to: dir.appendingPathComponent(fileName(t.name, resolution)),
                                                  group: pack, priority: priority)
                    return t
                }
            }
            while let t = try await group.next() {
                await finished(t)
            }
        }
    }

    /// Download (in a background session), verify and inflate the peak database. Returns the size of the
    /// SQLite file. The compressed file is kept next to it until it is unpacked, so a download that finished
    /// while the app was not running is not fetched again.
    static func downloadPeakDatabase(_ file: PackManifest.PeaksFile, from v1: URL, to destination: URL,
                                     downloader: BackgroundDownloader, pack: String) async throws -> Int {
        let packed = destination.appendingPathExtension("zlib")
        let existing = try? Data(contentsOf: packed, options: .mappedIfSafe)
        if existing.map(sha256) != file.sha256 {
            try await downloader.download(v1.appendingPathComponent(file.path), sha256: file.sha256, to: packed,
                                          group: pack, priority: 0.9)
        }
        defer { try? FileManager.default.removeItem(at: packed) }
        let data = try Data(contentsOf: packed, options: .mappedIfSafe)
        guard let inflated = try? (data as NSData).decompressed(using: .zlib) else {
            throw PackError.decompressionFailed
        }
        let sqlite = inflated as Data
        try sqlite.write(to: destination, options: .atomic)
        return sqlite.count
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
