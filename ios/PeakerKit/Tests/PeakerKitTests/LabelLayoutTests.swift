import Testing
@testable import PeakerKit

struct LabelLayoutTests {
    @Test func fewKeepsTheHighestInView() {
        let heights = ["a": 2_100.0, "b": 3_900, "c": 2_800, "d": 1_200, "e": 3_100]
        let candidates = heights.keys.sorted().map { LabelLayout.Candidate(id: $0, x: 0, y: 0, width: 50, priority: 1) }
        let few = LabelLayout.highest(candidates, count: 3) { heights[$0] }
        #expect(few.map(\.id) == ["b", "e", "c"])
        #expect(few[0].priority > few[1].priority && few[1].priority > few[2].priority)
        // A pinned peak (search result) stays, on top, whatever its height.
        let pinned = LabelLayout.highest(candidates, count: 2, pinned: ["d"]) { heights[$0] }
        #expect(pinned.map(\.id) == ["d", "b", "e"])
    }

    @Test func symbolsKeepTheirPlaceAndNamesGetTheRoomLeft() {
        func at(_ id: String, _ x: Double, _ y: Double) -> SymbolLayout.Candidate {
            .init(id: id, x: x, y: y, nameWidth: 50)
        }
        let label = SymbolLayout.Box(x: 200, y: 90, width: 80, height: 20)
        let placed = SymbolLayout.place([
            at("free", 100, 300),
            at("onTop", 108, 304),       // on the first one: dropped
            at("underLabel", 230, 100),  // a peak label is there: dropped
            at("leftOfLabel", 185, 100), // its name would run into the label: to the left
            at("edge", 380, 300),        // the name would leave the screen: to the left
            at("a", 100, 400), at("b", 125, 400), at("c", 75, 400),  // a has b and c on both sides: no name
        ], avoiding: [label], size: 20, maxX: 396)
        #expect(placed.map(\.id) == ["free", "leftOfLabel", "edge", "a", "b", "c"])
        let names = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.nameX) })
        #expect(names["free"] == 112)
        #expect(names["leftOfLabel"] == 123)
        #expect(names["edge"] == 318)
        #expect(names["a"] == .some(nil))
        #expect(names["b"] == 137 && names["c"] == 13)
        #expect(SymbolLayout.place([at("x", 0, 0), at("y", 100, 0)], avoiding: [], size: 20, maxCount: 1).count == 1)
    }
}
