import Foundation
import PeakerKit

extension PeakEntry.Peak {
    /// A hut as an entry stores it: like a peak.
    init(_ hut: HutInfo, language: String?) {
        self.init(id: hut.id, name: hut.displayName(language: language), elevation: hut.elevation,
                  coordinate: hut.coordinate)
    }
}

/// Huts a track passes (within `radius` metres), in the order the track reaches them.
enum HutsAlongTrack {
    /// - Parameter kinds: only these (nil: all).
    static func find(_ track: Track, in databases: [URL], radius: Double = 150, kinds: Set<HutInfo.Kind>? = nil) -> [HutInfo] {
        guard let b = track.bounds, !databases.isEmpty else { return [] }
        let dLat = radius / 111_320
        let dLon = dLat / max(0.05, cos(min(89, max(abs(b.south), abs(b.north))) * .pi / 180))
        let box = GeoBox(south: b.south - dLat, north: b.north + dLat, west: b.west - dLon, east: b.east + dLon)
        let huts = HutDatabase.huts(in: box, databases: databases).filter { kinds?.contains($0.kind) ?? true }
        return zip(huts, track.firstPasses(of: huts.map(\.coordinate), radius: radius))
            .compactMap { hut, pass in pass.map { (hut, $0) } }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}
