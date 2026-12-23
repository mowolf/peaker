import Foundation
import Observation
import PeakerKit

/// The huts around the middle of the map (L-15), read from the installed packs off the main thread. Only when zoomed
/// in: farther out they would cover the map.
@MainActor
@Observable
final class MapHuts {
    /// What is loaded: whole steps of a coarse grid, so panning and zooming a little needs no new query.
    struct Area: Hashable {
        var box: GeoBox
        var packVersion: Int
    }

    /// Huts and bivouacs first, then places to eat, the larger ones first: the order in which they get room.
    private(set) var huts: [HutInfo] = []
    /// Changes with `huts` (for caches keyed on them).
    private(set) var version = 0
    /// The hut whose page is open or that was looked up on the map: always shown, marked.
    var highlighted: HutInfo?

    /// Camera distances (km) up to which huts and places to eat show.
    private static let showDistance: Float = 20
    private static let restaurantDistance: Float = 6
    private static let step = 0.1  // degrees
    nonisolated private static let limit = 1500

    /// The area to load for the map's view; nil: too far out, or the globe.
    static func area(for map: MapModel, packVersion: Int) -> Area? {
        guard map.mode == .flat, map.camera.distance <= showDistance, let frame = map.frame else { return nil }
        let middle = frame.coordinate(x: map.camera.target.x, z: map.camera.target.z)
        // Tilted, the view reaches farther than the distance to its middle.
        let reach = Double(map.camera.distance <= showDistance / 2 ? showDistance : 2 * showDistance) * 1000
        let dLat = reach / 111_320
        let dLon = dLat / max(0.05, cos(middle.latitude * .pi / 180))
        func down(_ v: Double) -> Double { (v / step).rounded(.down) * step }
        func up(_ v: Double) -> Double { (v / step).rounded(.up) * step }
        return Area(box: GeoBox(south: down(middle.latitude - dLat), north: up(middle.latitude + dLat),
                                west: down(middle.longitude - dLon), east: up(middle.longitude + dLon)),
                    packVersion: packVersion)
    }

    static func shows(_ kind: HutInfo.Kind, at distance: Float) -> Bool {
        distance <= (kind == .restaurant ? restaurantDistance : showDistance)
    }

    /// Load the huts of `area`; cancelled when the view moved on to another one.
    func load(_ area: Area?, databases: [URL]) async {
        guard let area else { return }  // zoomed out: kept for zooming back in
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let found = await Task.detached(priority: .utility) {
            Array(HutDatabase.huts(in: area.box, databases: databases).sorted(by: Self.goesFirst).prefix(Self.limit))
        }.value
        guard !Task.isCancelled, found != huts else { return }
        huts = found
        version += 1
    }

    nonisolated static func goesFirst(_ a: HutInfo, _ b: HutInfo) -> Bool {
        if (a.kind == .restaurant) != (b.kind == .restaurant) { return b.kind == .restaurant }
        if a.beds ?? 0 != b.beds ?? 0 { return a.beds ?? 0 > b.beds ?? 0 }
        return a.id < b.id
    }
}

/// A hut in line of sight of the peak finder.
struct VisibleHut: Sendable, Hashable {
    var hut: HutInfo
    var azimuth: Double
    var altitude: Double
    var distance: Double
}
