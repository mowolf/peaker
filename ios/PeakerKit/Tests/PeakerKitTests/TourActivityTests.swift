import Testing
@testable import PeakerKit

struct TourActivityTests {
    private func entry(_ activity: [String] = [], _ difficulty: [String] = [], tags: [String] = []) -> PeakEntry {
        PeakEntry(date: nil, status: .summited, peaks: [], tags: tags, tour: .init(difficulty: difficulty, activity: activity))
    }

    @Test func words() {
        for kind in ActivityKind.choices { #expect(ActivityKind(word: kind.word) == kind) }
        #expect(ActivityKind(word: "Klettersteig") == .viaFerrata && ActivityKind(word: " Skitour ") == .skiTour)
        #expect(ActivityKind(word: "other") == nil && ActivityKind(word: "paragliding") == nil)
    }

    @Test func activitiesOfOlderEntries() {
        #expect(entry([], ["SAC T4", "Via ferrata B", "SAC T3"], tags: ["bike"]).activities == [.hike, .viaFerrata])
        #expect(entry([], ["easy"], tags: ["Skitour", "sunset"]).activities == [.skiTour])
        #expect(entry([], [], tags: ["sunset"]).activities.isEmpty)
        // Named ones win.
        #expect(entry(["mountaineering"], ["SAC T4"], tags: ["bike"]).activities == [.mountaineering])
    }

    @Test func gradesGoWithTheirActivity() {
        let e = entry(["climbing", "mountaineering"], ["UIAA V", "Alpine PD", "easy", "SAC T4"])
        let (graded, others) = e.gradedActivities
        #expect(graded.map(\.kind) == [.climbing, .mountaineering])
        #expect(graded.map { $0.grades.map(\.grade) } == [["V"], ["PD"]])
        #expect(others.map(\.text) == ["easy", "SAC T4"])
    }

    @Test func changing() {
        var e = entry([], ["SAC T4"], tags: ["sunset"])
        e.toggleGrade(Difficulty(scale: .viaFerrata, grade: "B"), of: .viaFerrata)
        #expect(e.tour.activity == ["hike", "via-ferrata"] && e.tour.difficulty == ["SAC T4", "Via ferrata B"])
        e.setActivity(.hike, false)
        #expect(e.activities == [.viaFerrata] && e.tour.difficulty == ["Via ferrata B"])
        // Without its only grade the activity stays.
        var hike = entry([], ["T4"])
        hike.toggleGrade(Difficulty(scale: .hiking, grade: "T4"), of: .hike)
        #expect(hike.activities == [.hike] && hike.tour.difficulty.isEmpty)
        // From a tag: removing the activity removes the tag, or it would come back.
        var ski = entry(["paragliding"], [], tags: ["skitour", "sunset"])
        ski.setActivity(.skiTour, false)
        #expect(ski.activities.isEmpty && ski.tags == ["sunset"] && ski.tour.activity == ["paragliding"])
    }

    @Test func storedInTheFile() {
        var e = PeakEntry(markdown: "---\ndate: 2026-08-14\nstatus: summited\nactivity: hike\nmood: good\n---\nHi\n")
        #expect(e.tour.activity == ["hike"])
        e.setActivity(.skiTour, true)
        let text = e.markdown()
        #expect(text.contains("activity: [hike, ski-tour]\n") && text.contains("mood: good\n"))
        #expect(PeakEntry(markdown: text).activities == [.hike, .skiTour])
        #expect(!PeakEntry(date: nil, status: .planned, peaks: []).markdown().contains("activity"))
    }

    @Test func effort() {
        var e = PeakEntry(markdown: "---\nstatus: summited\neffort: 6\n---\n")
        #expect(e.tour.effort == 6 && Effort.level(of: 6) == .medium && !e.tour.isEmpty)
        e.tour.effort = 7
        #expect(e.markdown().contains("effort: 7\n") && PeakEntry(markdown: e.markdown()).tour.effort == 7)
        e.tour.effort = nil
        #expect(!e.markdown().contains("effort"))
        // Not on the scale: not read, but left in the file.
        let odd = PeakEntry(markdown: "---\nstatus: summited\neffort: 12\n---\n")
        #expect(odd.tour.effort == nil && odd.markdown().contains("effort: 12\n"))
        #expect(Effort.range.map { Effort.level(of: $0) } == [.easy, .easy, .easy, .medium, .medium, .medium, .hard, .hard, .hard])
        #expect(Effort.clamped(0) == 1 && Effort.clamped(10) == 9 && Effort.level(of: 0) == nil)
    }

    @Test func filter() {
        var filter = TourFilter()
        filter.activities = [.skiTour, .other]
        func item(_ kinds: ActivityKind...) -> TourFilter.Item { .init(day: nil, edited: nil, stops: [], activities: kinds) }
        #expect(filter.isActive && filter.matches(item(.hike, .skiTour)) && filter.matches(item()) && !filter.matches(item(.hike)))
        #expect(TourFilter.activities(of: [item(.hike), item(.hike, .climbing), item()]).map(\.kind) == [.hike, .climbing, .other])
        #expect(TourFilter.activities(of: [item(.hike), item(.hike, .climbing), item()]).map(\.count) == [2, 1, 1])
    }
}
