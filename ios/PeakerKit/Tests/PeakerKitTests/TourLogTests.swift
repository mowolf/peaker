import Foundation
import Testing
@testable import PeakerKit

struct TourLogTests {
    private let full = """
        ---
        date: 2026-08-14
        status: summited
        peaks:
          - id: wd:Q1
            name: Großvenediger
        companions: [Mo, Paul, Lou]
        weather: [sunny, thunderstorm]
        temperature: [2, 14]
        ascent: 1400
        descent: 1400
        distance: 14.2
        time: "6:30"
        moving_time: "5:10"
        huts:
          - id: osm:n5
            name: Kürsingerhütte
            elevation: 2547
          - name: Postalm
        difficulty: [SAC T4, Via ferrata B, easy]
        track: Tracks/2026-08-14 Großvenediger.gpx
        ---
        Text

        """

    @Test func readsAllFields() {
        let t = PeakEntry(markdown: full).tour
        #expect(t.weather == ["sunny", "thunderstorm"])
        #expect(t.temperature == 2...14)
        #expect(t.ascent == 1400 && t.descent == 1400)
        #expect(t.distance == 14.2)
        #expect(t.time == 390 && t.movingTime == 310)
        #expect(t.huts.map(\.displayName) == ["Kürsingerhütte", "Postalm"])
        #expect(t.huts.first?.id == "osm:n5" && t.huts.first?.elevation == 2547)
        #expect(t.difficulty == ["SAC T4", "Via ferrata B", "easy"])
        #expect(t.track == "Tracks/2026-08-14 Großvenediger.gpx")
    }

    @Test func roundTripUnchanged() {
        #expect(PeakEntry(markdown: full).markdown() == full)
    }

    @Test func writesNewFieldsAndKeepsTheRest() {
        let text = "---\ndate: 2026-08-14\n# my comment\nstatus: summited\nrating: 5\n---\nBody\n"
        var entry = PeakEntry(markdown: text)
        entry.tour.ascent = 1234.4
        entry.tour.time = 75
        entry.tour.temperature = 12...12
        entry.tour.weather = ["sunny"]
        let out = entry.markdown()
        // New fields go after the last known one; the comment and the unknown key stay where they were.
        #expect(out == "---\ndate: 2026-08-14\n# my comment\nstatus: summited\nweather: [sunny]\ntemperature: 12\nascent: 1234\ntime: \"1:15\"\nrating: 5\n---\nBody\n")
        let again = PeakEntry(markdown: out).tour
        #expect(again.ascent == 1234 && again.time == 75 && again.temperature == 12...12 && again.weather == ["sunny"])
        // Clearing a field removes its line.
        var cleared = PeakEntry(markdown: out)
        cleared.tour.ascent = nil
        #expect(!cleared.markdown().contains("ascent"))
    }

    @Test func handWrittenValues() {
        let text = """
            ---
            ascent: 1'400 m
            descent: 1.400
            distance: 14,5 km
            time: 6h30
            moving_time: 5.5 h
            temperature: -3–8 °C
            weather: Sunny, föhn
            difficulty: T3
            ---

            """
        let t = PeakEntry(markdown: text).tour
        #expect(t.ascent == 1400 && t.descent == 1400)
        #expect(t.distance == 14.5)
        #expect(t.time == 390 && t.movingTime == 330)
        #expect(t.temperature == -3...8)
        #expect(t.weather == ["Sunny", "föhn"])
        #expect(t.difficulty == ["T3"])
    }

    @Test func values() {
        #expect(TourValues.metres("1400.5") == 1400.5)
        #expect(TourValues.kilometres("850 m") == 0.85)
        #expect(TourValues.minutes("6:30") == 390)
        #expect(TourValues.minutes("6 h 30 min") == 390)
        #expect(TourValues.minutes("390 min") == 390)
        #expect(TourValues.minutes("6:75") == nil)
        #expect(TourValues.temperature("12") == 12...12)
        #expect(TourValues.temperature("14 to 2") == 2...14)
        #expect(TourValues.temperature("warm") == nil)
        #expect(TourValues.formatMinutes(65) == "1:05")
        #expect(TourValues.plain(14.20, decimals: 2) == "14.2")
    }

    @Test func weatherWords() {
        #expect(WeatherCondition(word: "Mostly sunny") == .mostlySunny)
        #expect(WeatherCondition(word: "partly_cloudy") == .partlyCloudy)
        #expect(WeatherCondition(word: "⛈") == .thunderstorm)
        #expect(WeatherCondition(word: "föhn") == nil)
    }

    @Test func difficulty() {
        #expect(Difficulty("SAC T4") == Difficulty(scale: .hiking, grade: "T4"))
        #expect(Difficulty("via ferrata b/c") == Difficulty(scale: .viaFerrata, grade: "B/C"))
        #expect(Difficulty("T3").text == "SAC T3")
        #expect(Difficulty("einfach") == Difficulty(scale: nil, grade: "einfach"))
        #expect(Difficulty("Ski tour WS+").scale == .skiTour)
        #expect(DifficultyScale.french.grades.contains("6a+"))
        #expect(DifficultyScale.uiaa.grades.prefix(4) == ["I", "I+", "II-", "II"])
    }

    @Test func statsPerYear() {
        func entry(_ status: PeakEntry.Status, _ date: String, ascent: Double?, km: Double?) -> (entry: PeakEntry, resolvedIDs: [String?]) {
            (PeakEntry(date: DayDate(date), status: status, peaks: [],
                       tour: PeakEntry.Tour(ascent: ascent, distance: km)), [])
        }
        let stats = PeakBookStats([
            entry(.summited, "2026-07-01", ascent: 1000, km: 10),
            entry(.attempted, "2026-08-01", ascent: 500, km: nil),
            entry(.planned, "2026-09-01", ascent: 900, km: 9),
            entry(.summited, "2025-07-01", ascent: nil, km: 5),
        ])
        #expect(stats.ascentPerYear == [2026: 1500])
        #expect(stats.distancePerYear == [2026: 10, 2025: 5])
    }
}
