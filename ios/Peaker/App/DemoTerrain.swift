#if DEBUG
import Foundation
import PeakerKit

/// Made-up mountains around the Gornergrat for the UI tests: the simulator has no offline data, and without any the
/// finder draws nothing. Start with `-UITestDemoTerrain -fixedViewpointID gornergrat`.
enum DemoTerrain {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-UITestDemoTerrain")

    static let peaks: [PeakInfo] = {
        // Name, direction from the viewpoint (degrees), distance (km), height (m).
        let summits: [(String, Double, Double, Double)] = [
            ("Demohorn", 255, 11, 4400), ("Klein Demohorn", 250, 12, 3700), ("Testspitze", 244, 16, 3950),
            ("Punta di Prova Occidentale", 238, 14, 3600), ("Aiguille de l’Essai", 262, 17, 4100),
            ("Dent Blanche du Test", 267, 13, 3650), ("Probekogel", 272, 18, 3900), ("Musterwand", 259, 22, 4200),
            ("Beispielgrat", 247, 24, 4150), ("Pic du Modèle", 235, 20, 3900), ("Cima Esempio", 276, 15, 3700),
        ]
        return summits.enumerated().map { i, s in
            let north = cos(s.1 * .pi / 180) * s.2 / 111.2
            let east = sin(s.1 * .pi / 180) * s.2 / (111.2 * cos(center.latitude * .pi / 180))
            return PeakInfo(id: "demo:\(i)", name: s.0, coordinate: GeoCoordinate(
                latitude: center.latitude + north, longitude: center.longitude + east), elevation: s.3,
                importance: 1 - Double(i) / 20)
        }
    }()

    private static let center = GeoCoordinate(latitude: 45.9832, longitude: 7.7849)

    static let terrain: TerrainModel = {
        let size = 601
        var tiles: [TileID: ElevationTile] = [:]
        for lat in 45...46 {
            for lon in 7...8 {
                var heights = [Int16](repeating: 0, count: size * size)
                for row in 0..<size {
                    let y = Double(lat + 1) - Double(row) / Double(size - 1)
                    for column in 0..<size {
                        let x = Double(lon) + Double(column) / Double(size - 1)
                        // Ribs and gullies, a hill to stand on, and a cone per peak.
                        let ribs = 90 * sin(x * 700) * cos(y * 900) + 50 * sin(x * 1500 + y * 1100)
                        var height = 1900 + ribs
                        func cone(_ c: GeoCoordinate, _ top: Double, _ slope: Double) {
                            let dy = (y - c.latitude) * 111_200, dx = (x - c.longitude) * 77_300
                            height = max(height, top - slope * (dx * dx + dy * dy).squareRoot() + ribs * 0.6)
                        }
                        cone(center, 3090, 0.35)
                        for peak in peaks { cone(peak.coordinate, peak.elevation ?? 0, 0.75) }
                        heights[row * size + column] = Int16(height)
                    }
                }
                let id = TileID(lat: lat, lon: lon)
                tiles[id] = ElevationTile(id: id, rows: size, cols: size, heights: heights)
            }
        }
        return TerrainModel(covering: Array(tiles.keys), tiles: tiles) { _ in nil }
    }()
}
#endif
