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
}
