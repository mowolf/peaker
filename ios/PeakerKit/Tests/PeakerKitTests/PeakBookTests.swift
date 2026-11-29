import Foundation
import Testing
@testable import PeakerKit

struct PeakBookStatsTests {
    private func entry(_ status: PeakEntry.Status, _ date: String?, _ peaks: [(String?, String, Double?)]) -> PeakEntry {
        PeakEntry(date: date.flatMap(DayDate.init), status: status,
                  peaks: peaks.map { PeakEntry.Peak(id: $0.0, name: $0.1, elevation: $0.2) })
    }

    @Test func countsDistinctPeaksAndHighest() {
        let stats = PeakBookStats([
            (entry(.summited, "2025-07-01", [("wd:1", "Matterhorn", 4478), ("osm:n2", "Pic Tyndall", 4241)]), ["wd:1", "osm:n2"]),
            // Old ID, resolved to the same peak: counted once.
            (entry(.summited, "2026-08-14", [("osm:n9", "Matterhorn", 4478)]), ["wd:1"]),
            (entry(.attempted, "2026-07-01", [("wd:3", "Weisshorn", 4506)]), ["wd:3"]),
            (entry(.planned, nil, [("wd:3", "Weisshorn", 4506), ("wd:1", "Matterhorn", 4478)]), ["wd:3", "wd:1"]),
            // Typed by hand, no ID: matched by name.
            (entry(.summited, "2026-09-01", [(nil, "Hausberg", nil)]), [nil]),
            (entry(.summited, "2026-09-02", [(nil, "hausberg", nil)]), [nil]),
        ])
        #expect(stats.peaksClimbed == 3)
        #expect(stats.summits == 5)
        #expect(stats.highest?.name == "Matterhorn")  // the attempted Weisshorn doesn't count
        #expect(stats.peaksPerYear == [2025: 2, 2026: 2])
        #expect(stats.wishlist == 1)  // Matterhorn is climbed already
    }

    @Test func empty() {
        let stats = PeakBookStats([])
        #expect(stats.peaksClimbed == 0 && stats.highest == nil && stats.peaksPerYear.isEmpty)
    }
}

struct MarkdownTests {
    @Test func blocks() {
        let text = """
            # Matterhorn
            Left the hut at 4.
            Windy on the **ridge**.

            ## Gear
            - rope
            * crampons
            - [x] helmet
            1. Hörnli
            2) Solvay
            > Never again!
            ---
            #hashtag is text
            """
        #expect(Markdown.blocks(text) == [
            .heading(level: 1, text: "Matterhorn"),
            .paragraph("Left the hut at 4.\nWindy on the **ridge**."),
            .heading(level: 2, text: "Gear"),
            .listItem(marker: "•", text: "rope"),
            .listItem(marker: "•", text: "crampons"),
            .listItem(marker: "•", text: "✓ helmet"),
            .listItem(marker: "1.", text: "Hörnli"),
            .listItem(marker: "2.", text: "Solvay"),
            .quote("Never again!"),
            .rule,
            .paragraph("#hashtag is text"),
        ])
        #expect(Markdown.blocks("").isEmpty)
    }
}
