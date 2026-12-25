import Foundation
import Testing
@testable import PeakerKit

struct PeakEntryTests {
    private let matterhorn = PeakEntry.Peak(id: "wd:Q1374", name: "Matterhorn", elevation: 4478,
                                            coordinate: GeoCoordinate(latitude: 45.9763, longitude: 7.6586))

    // MARK: Writing new entries

    @Test func newEntryFormat() {
        let entry = PeakEntry(date: DayDate("2026-08-14"), status: .summited, peaks: [matterhorn],
                              companions: ["Anna", "Ben, Jr."], body: "# Hörnli ridge\nText\n")
        #expect(entry.markdown() == """
            ---
            date: 2026-08-14
            status: summited
            peaks:
              - id: wd:Q1374
                name: Matterhorn
                elevation: 4478
                lat: 45.97630
                lon: 7.65860
            companions: [Anna, "Ben, Jr."]
            ---
            # Hörnli ridge
            Text

            """)
    }

    @Test func importedFromRoundTripsAndStaysUntouched() {
        var entry = PeakEntry(date: DayDate("2026-08-14"), status: .summited, peaks: [])
        entry.importedFrom = ["health:0A1B", "Strava/activities/12.gpx.gz", "file:Tour, 2019.gpx#1200"]
        let text = entry.markdown()
        #expect(text == """
            ---
            date: 2026-08-14
            status: summited
            imported_from: [health:0A1B, Strava/activities/12.gpx.gz, "file:Tour, 2019.gpx#1200"]
            ---

            """)
        var read = PeakEntry(markdown: text)
        #expect(read.importedFrom == entry.importedFrom)
        // Editing something else keeps the line as written.
        read.date = DayDate("2026-08-15")
        #expect(read.markdown().contains("imported_from: [health:0A1B, Strava/activities/12.gpx.gz, \"file:Tour, 2019.gpx#1200\"]"))
        #expect(PeakEntry(markdown: read.markdown()).importedFrom == entry.importedFrom)
    }

    @Test func wishlistEntryHasNoDateAndNoBody() {
        let entry = PeakEntry(date: nil, status: .planned, peaks: [PeakEntry.Peak(id: "osm:n42", name: "Piz Palü")])
        #expect(entry.markdown() == "---\nstatus: planned\npeaks:\n  - id: osm:n42\n    name: Piz Palü\n---\n")
    }

    @Test func roundTrip() {
        let entry = PeakEntry(date: DayDate("2026-08-14"), status: .attempted,
                              peaks: [matterhorn, PeakEntry.Peak(id: nil, name: "Hörnli: hut")],
                              companions: ["Anna"], body: "\nSome *text*.\n")
        let read = PeakEntry(markdown: entry.markdown())
        #expect(read.date == entry.date)
        #expect(read.status == .attempted)
        #expect(read.peaks == entry.peaks)
        #expect(read.companions == ["Anna"])
        #expect(read.body == entry.body)
        // Writing what was read changes nothing.
        #expect(read.markdown() == entry.markdown())
    }

    // MARK: Reading hand-edited files

    @Test func keepsUnknownKeysCommentsAndUntouchedFields() {
        let text = """
            ---
            # my notes
            date: 2026-08-14   # a Friday
            weather: sunny
            status: summited
            peaks:
            - id: wd:Q1374
              name: "Matterhorn"
              lat: 45.9763
              lon: 7.6586
            gear:
              - rope
            ---
            Body

            """
        var entry = PeakEntry(markdown: text)
        #expect(entry.date == DayDate("2026-08-14"))
        #expect(entry.peaks.first?.name == "Matterhorn")
        #expect(entry.peaks.first?.coordinate?.latitude == 45.9763)
        #expect(entry.markdown() == text)  // nothing changed: byte for byte

        entry.status = .attempted
        entry.companions = ["Anna"]
        #expect(entry.markdown() == """
            ---
            # my notes
            date: 2026-08-14   # a Friday
            weather: sunny
            status: attempted
            peaks:
            - id: wd:Q1374
              name: "Matterhorn"
              lat: 45.9763
              lon: 7.6586
            companions: [Anna]
            gear:
              - rope
            ---
            Body

            """)
    }

    @Test func toleratesMissingAndBrokenFields() {
        let entry = PeakEntry(markdown: "---\ndate: someday\nstatus: done\npeaks:\n  - Matterhorn\n  - wd:Q1374\n---\nHi")
        #expect(entry.date == nil)
        #expect(entry.status == .planned)  // unknown status, no date: wishlist
        #expect(entry.peaks == [PeakEntry.Peak(id: nil, name: "Matterhorn"), PeakEntry.Peak(id: "wd:Q1374", name: nil)])
        #expect(entry.body == "Hi")
        // The unreadable lines are kept as they were.
        #expect(entry.markdown() == "---\ndate: someday\nstatus: done\npeaks:\n  - Matterhorn\n  - wd:Q1374\n---\nHi")

        let dated = PeakEntry(markdown: "---\ndate: 2026-08-14T09:30:00Z\n---\n")
        #expect(dated.date == DayDate("2026-08-14"))
        #expect(dated.status == .summited)  // a date without status: climbed
    }

    @Test func otherSpellings() {
        let entry = PeakEntry(markdown: """
            ---
            Date: 2026-08-14
            peaks: [wd:Q1374, "Dent d'Hérens"]
            companions: Anna, Ben
            ---
            """)
        // Keys are case-sensitive in YAML; "Date" is an unknown key and kept.
        #expect(entry.date == nil)
        #expect(entry.peaks.map(\.displayName) == ["wd:Q1374", "Dent d'Hérens"])
        #expect(entry.companions == ["Anna", "Ben"])

        let decimalComma = PeakEntry(markdown: "---\npeaks:\n  - name: X\n    elevation: 4478 m\n    latitude: 45,5\n    longitude: 7,25\n---\n")
        #expect(decimalComma.peaks.first?.elevation == 4478)
        #expect(decimalComma.peaks.first?.coordinate == GeoCoordinate(latitude: 45.5, longitude: 7.25))
    }

    @Test func windowsLineEndingsAndByteOrderMark() {
        let entry = PeakEntry(markdown: "\u{FEFF}---\r\ndate: 2026-08-14\r\npeaks:\r\n  - id: wd:Q1374\r\n---\r\nText\r\n")
        #expect(entry.date == DayDate("2026-08-14"))
        #expect(entry.peaks.first?.id == "wd:Q1374")
        #expect(entry.body == "Text\n")
    }

    @Test func fileWithoutFrontMatterIsUnlinked() {
        let entry = PeakEntry(markdown: "# Just notes\nNo header here.")
        #expect(!entry.isLinked)
        #expect(entry.body == "# Just notes\nNo header here.")
        #expect(entry.title == "Just notes")
        // An unclosed header is text too.
        #expect(PeakEntry(markdown: "---\ndate: 2026-08-14\nno end").body == "---\ndate: 2026-08-14\nno end")
    }

    @Test func removingAFieldDropsItsLines() {
        var entry = PeakEntry(markdown: "---\ndate: 2026-08-14\ncompanions:\n  - Anna\n  - Ben\nmood: great\n---\n")
        #expect(entry.companions == ["Anna", "Ben"])
        entry.companions = []
        entry.date = nil
        entry.status = .planned
        #expect(entry.markdown() == "---\nstatus: planned\nmood: great\n---\n")
    }

    @Test func quoting() {
        #expect(PeakEntry.quoted("Matterhorn") == "Matterhorn")
        #expect(PeakEntry.quoted("wd:Q1374") == "wd:Q1374")
        #expect(PeakEntry.quoted("Piz: Bernina") == "\"Piz: Bernina\"")
        #expect(PeakEntry.quoted("1234") == "\"1234\"")
        #expect(PeakEntry.quoted("yes") == "\"yes\"")
        #expect(PeakEntry.quoted("#1 \"peak\"") == "\"#1 \\\"peak\\\"\"")
        #expect(PeakEntry.scalar("\"#1 \\\"peak\\\"\"") == "#1 \"peak\"")
        #expect(PeakEntry.scalar("'it''s'") == "it's")
    }

    // MARK: Names and dates

    @Test func entryFileNamesIncludeFilesNotDownloaded() {
        let names = ["A.md", ".B.md.icloud", "C.MD", "Photos", ".hidden.md", "track.gpx", ".D.heic.icloud"]
        #expect(PeakEntry.entryFileNames(in: names) == ["A.md", "B.md", "C.MD"])
    }

    @Test func fileNames() {
        let entry = PeakEntry(date: DayDate("2026-08-14"), status: .summited, peaks: [matterhorn])
        #expect(entry.suggestedFileName == "2026-08-14 Matterhorn.md")
        let wish = PeakEntry(date: nil, status: .planned, peaks: [PeakEntry.Peak(id: nil, name: "Aiguille du Midi / Nord")])
        #expect(wish.suggestedFileName == "Aiguille du Midi - Nord.md")
        #expect(PeakEntry.uniqueFileName("A.md", existing: ["a.md", "A 2.md"]) == "A 3.md")
        #expect(PeakEntry.uniqueFileName("B.md", existing: ["a.md"]) == "B.md")
        #expect(entry.hasAutomaticName("2026-08-14 Matterhorn.md"))
        #expect(entry.hasAutomaticName("2026-08-14 matterhorn 3.md"))
        #expect(!entry.hasAutomaticName("Best day ever.md"))
        #expect(!entry.hasAutomaticName("2026-08-14 Matterhorn with Anna.md"))
    }

    @Test func dayDates() {
        #expect(DayDate("2026-02-30") != nil)  // not checked per month; harmless
        #expect(DayDate("2026-13-01") == nil)
        #expect(DayDate("26-08-14") == nil)
        #expect(DayDate("2026-08-14x") == nil)
        #expect(DayDate("2026-08-14")! < DayDate("2026-09-01")!)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(DayDate(Date(timeIntervalSince1970: 0), calendar: utc).description == "1970-01-01")
    }
}

struct PeakEntryMatchingTests {
    private let current = PeakInfo(id: "wd:Q1374", name: "Matterhorn", coordinate: GeoCoordinate(latitude: 45.9763, longitude: 7.6586),
                                   elevation: 4478, importance: 1)
    private let neighbour = PeakInfo(id: "osm:n9", name: "Pic Tyndall", coordinate: GeoCoordinate(latitude: 45.9775, longitude: 7.6555),
                                     elevation: 4241, importance: 0.5)

    private func resolve(_ peak: PeakEntry.Peak, aliases: [String: String] = [:]) -> PeakInfo? {
        let all = [current, neighbour]
        return peak.resolve(
            byID: { id in all.first { $0.id == (aliases[id] ?? id) } },
            near: { _, _ in all })
    }

    @Test func byIDThenAliasThenPosition() {
        #expect(resolve(.init(id: "wd:Q1374", name: nil))?.id == "wd:Q1374")
        // The peak got a Wikidata item since the entry was written: its old OSM ID is an alias now.
        #expect(resolve(.init(id: "osm:n123", name: nil), aliases: ["osm:n123": "wd:Q1374"])?.id == "wd:Q1374")
        // Unknown ID: the nearest peak within 200 m of the recorded coordinates (Tyndall is ~270 m away).
        let moved = PeakEntry.Peak(id: "osm:n777", name: "Matterhorn",
                                   coordinate: GeoCoordinate(latitude: 45.9765, longitude: 7.6590))
        #expect(resolve(moved)?.id == "wd:Q1374")
    }

    @Test func noMatchKeepsTheSnapshot() {
        let far = PeakEntry.Peak(id: nil, name: "Somewhere", coordinate: GeoCoordinate(latitude: 45.99, longitude: 7.70))
        #expect(resolve(far) == nil)
        #expect(resolve(.init(id: nil, name: "Matterhorn")) == nil)  // names alone are not matched
    }
}

struct EntryTagsTests {
    @Test func readsAndWritesTags() {
        let text = "---\ndate: 2026-08-14\nstatus: summited\ntags: [\"#Skitour\", sunset, skitour, \" \"]\n---\nBody\n"
        var entry = PeakEntry(markdown: text)
        #expect(entry.tags == ["Skitour", "sunset"])
        #expect(entry.markdown() == text)  // unchanged: written as it was

        entry.tags.append("Sonnenuntergang Tour")
        #expect(entry.markdown() == "---\ndate: 2026-08-14\nstatus: summited\ntags: [Skitour, sunset, Sonnenuntergang Tour]\n---\nBody\n")

        // A new entry writes them after the companions; a block list is read too.
        let fresh = PeakEntry(date: nil, status: .planned, peaks: [], companions: ["Anna"], tags: ["skitour"])
        #expect(fresh.markdown() == "---\nstatus: planned\ncompanions: [Anna]\ntags: [skitour]\n---\n")
        #expect(PeakEntry(markdown: "---\ntags:\n  - skitour\n  - '#sunset'\n---\n").tags == ["skitour", "sunset"])
    }

    @Test func cleansAndMatches() {
        #expect(EntryTags.clean("  ##ski  tour ") == "ski tour")
        #expect(EntryTags.clean("#") == nil)
        #expect(EntryTags.contains(["Skitour"], "skitour"))
        #expect(EntryTags.display("skitour") == "skitour")
        #expect(EntryTags.known(in: [["skitour"], ["sunset", "Skitour"]]) == ["skitour", "sunset"])
        #expect(EntryTags.suggestions(["skitour", "sunset"], matching: "#sun", excluding: []) == ["sunset"])
    }
}

struct EntryTitleTests {
    /// Only a heading at the very start is the title; the notes' own headings stay theirs.
    @Test func headingsInTheNotesAreNotTheTitle() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [], body: "Intro\n\n# Day 1\n\nWe left at 5.")
        #expect(e.title == nil && e.writtenNotes.contains("# Day 1"))
        // Typed as the first line without a title: stays in the notes.
        e.writtenNotes = "# A"
        #expect(e.title == nil && e.writtenNotes == "## A")
        // Clearing the title doesn't promote the next heading.
        e.body = "# Tour\n\n# Day 1\n\nUp."
        e.title = nil
        #expect(e.title == nil && e.writtenNotes == "## Day 1\n\nUp.")
    }

    /// Without `status:` it follows from the date; a new date mustn't turn a wish into a climb.
    @Test func statusIsWrittenOnceTheDateChanges() {
        var e = PeakEntry(markdown: "---\npeaks:\n  - name: Matterhorn\n---\n")
        #expect(e.status == .planned && !e.markdown().contains("status:"))
        e.date = DayDate(year: 2027, month: 7, day: 1)
        #expect(PeakEntry(markdown: e.markdown()).status == .planned)
    }

    @Test func setTitleAddsHeading() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [], body: "Long day.\n")
        e.title = "Around the lake"
        #expect(e.body == "# Around the lake\n\nLong day.\n")
        #expect(e.title == "Around the lake")
        #expect(e.notes == "Long day.\n")
    }

    @Test func setTitleOnEmptyBody() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [])
        e.title = "Hike"
        #expect(e.body == "# Hike\n")
        #expect(e.notes == "")
    }

    @Test func renameAndRemove() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [], body: "# Hike\n\nNotes\n## Later\n")
        e.title = "Zugspitze via Höllental"
        #expect(e.body == "# Zugspitze via Höllental\n\nNotes\n## Later\n")
        e.title = "  "
        #expect(e.title == nil)
        #expect(e.body == "Notes\n## Later\n")
        e.title = nil
        #expect(e.body == "Notes\n## Later\n")
    }
}

struct WrittenNotesTests {
    @Test func hidesTitleAndPhotos() {
        let e = PeakEntry(date: nil, status: .summited, peaks: [],
                          body: "# Ackerlspitze\n\nGreat view.\n\n![](Photos/Ackerlspitze.heic)\n")
        #expect(e.writtenNotes == "Great view.")
    }

    @Test func editingKeepsTitleAndPhotos() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [],
                          body: "# Ackerlspitze\n\nGreat view.\n\n![](Photos/Ackerlspitze.heic)\n")
        e.writtenNotes = "Great view.\n\n- windy"
        #expect(e.body == "# Ackerlspitze\n\nGreat view.\n\n- windy\n\n![](Photos/Ackerlspitze.heic)\n")
        #expect(e.title == "Ackerlspitze")
        #expect(EntryPhotos.paths(in: e.body) == ["Photos/Ackerlspitze.heic"])
    }

    @Test func roundTripsWhileTyping() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [],
                          body: "# T\n\nText\n\n![](Photos/a.heic)\n![](Photos/b.heic)\n")
        for typed in ["Text ", "Text\n", "Text\n\n", "\nText", "", " ", "- a\n- "] {
            e.writtenNotes = typed
            #expect(e.writtenNotes == typed)
            #expect(e.title == "T")
            #expect(EntryPhotos.paths(in: e.body) == ["Photos/a.heic", "Photos/b.heic"])
        }
        var plain = PeakEntry(date: nil, status: .summited, peaks: [])
        for typed in ["Hi ", "Hi\n", ""] {
            plain.writtenNotes = typed
            #expect(plain.writtenNotes == typed)
        }
    }

    @Test func photosAmidTextAreHidden() {
        let e = PeakEntry(date: nil, status: .summited, peaks: [],
                          body: "Up.\n![](Photos/a.heic)\nDown.\n")
        #expect(e.writtenNotes == "Up.\nDown.\n")
    }

    @Test func trackIsUnusedOnceNoEntryHasIt() {
        var e = PeakEntry(date: nil, status: .summited, peaks: [])
        #expect(PeakEntry.isUnusedTrack("Tracks/Rigi.gpx", in: []))
        #expect(PeakEntry.isUnusedTrack("Tracks/Rigi.gpx", in: [e]))
        e.tour.track = "Tracks/Rigi.gpx"
        #expect(!PeakEntry.isUnusedTrack("Tracks/Rigi.gpx", in: [e]))
        #expect(PeakEntry.isUnusedTrack("Tracks/Rigi 2.gpx", in: [e]))
        // Only the peak book's own copies.
        for path in ["/tmp/Rigi.gpx", "Rigi.gpx", "Tracks/", "Tracks", "Tracks/../Rigi.md", ""] {
            #expect(!PeakEntry.isUnusedTrack(path, in: []))
        }
    }
}
