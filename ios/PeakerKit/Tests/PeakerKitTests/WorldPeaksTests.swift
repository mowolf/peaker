import Foundation
import Testing
@testable import PeakerKit

struct WorldPeaksTests {
    let world = WorldPeaks(data: WorldPeaksFixture.data)!

    @Test func readsEveryPeak() throws {
        #expect(world.count == 3)
        let matterhorn = try #require(world.peak(id: "wd:Q1374"))
        #expect(matterhorn.name == "Matterhorn")
        #expect(matterhorn.names == ["it": "Cervino"])
        #expect(matterhorn.elevation == 4478)
        // Offsets in the 1° cell: within 1/65536° (~1.7 m).
        #expect(abs(matterhorn.coordinate.latitude - 45.9763) < 1e-5)
        #expect(abs(matterhorn.coordinate.longitude - 7.6586) < 1e-5)
        let volcano = try #require(world.peak(id: "osm:n2"))
        #expect(volcano.kind == "volcano")
        #expect(abs(volcano.coordinate.latitude + 0.0736) < 1e-5)  // south and west of 0°: negative cells
        #expect(abs(volcano.coordinate.longitude + 78.437) < 1e-5)
        #expect(world.peak(id: "osm:n999") == nil)
    }

    @Test func searchesWordPrefixesWithoutAccents() {
        #expect(world.search("cerv").map(\.id) == ["wd:Q1374"])
        #expect(world.search("Mönch").map(\.id) == ["osm:n4"])
        #expect(world.search("monch").map(\.id) == ["osm:n4"])
        #expect(world.search("pich guagua").map(\.id) == ["osm:n2"])
        #expect(world.search("hörnli").map(\.id) == ["wd:Q1374"])  // alternative names are searched too
        #expect(world.search("atterhorn").isEmpty)  // inside a word: no match
        #expect(world.search("matterhorn x").isEmpty)  // every word must match
    }

    @Test func findsPeaksByArea() {
        let alps = GeoBox(south: 45, north: 47, west: 7, east: 9)
        #expect(Set(world.peaks(in: [alps]).map(\.id)) == ["wd:Q1374", "osm:n4"])
        let zermatt = GeoCoordinate(latitude: 45.98, longitude: 7.66)
        #expect(world.peaks(near: zermatt, radius: 1000).map(\.id) == ["wd:Q1374"])
    }

    @Test func rejectsOtherFiles() {
        #expect(WorldPeaks(data: Data("not a peak file at all".utf8)) == nil)
        #expect(WorldPeaks(data: WorldPeaksFixture.data.dropLast()) == nil)
    }
}
