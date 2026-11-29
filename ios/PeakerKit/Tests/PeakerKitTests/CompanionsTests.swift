import Testing
@testable import PeakerKit

struct CompanionsTests {
    @Test func knownByFrequencyThenRecency() {
        let known = Companions.known(in: [
            ["Ben", "anna "],           // newest
            ["Clara"],
            ["Anna", "Ben", "Ben"],     // a name twice in one entry counts once
            ["Anna", "  "],
            ["Dörte"],
            ["dorte"],
        ])
        #expect(known == ["anna", "Ben", "Dörte", "Clara"])
    }

    @Test func suggestionsSkipTakenAndMatchQuery() {
        let known = ["Anna Muster", "Ben", "Johanna", "Dörte"]
        #expect(Companions.suggestions(known, matching: "", excluding: ["ben"]) == ["Anna Muster", "Johanna", "Dörte"])
        #expect(Companions.suggestions(known, matching: "ANNA", excluding: []) == ["Anna Muster", "Johanna"])
        #expect(Companions.suggestions(known, matching: "dor", excluding: []) == ["Dörte"])
    }

    @Test func containsAndClean() {
        #expect(Companions.contains(["Anna Muster"], " anna   muster"))
        #expect(!Companions.contains(["Anna"], "Ann"))
        #expect(Companions.clean("  Anna \t Muster ") == "Anna Muster")
    }
}
