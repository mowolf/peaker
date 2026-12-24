import XCTest

/// The entry editor's pickers open as sheets over the peak book (itself a sheet). They must open and close
/// without taking the editor (or the app) down with them.
final class EntryEditorUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testPickersOpenAndCloseInTheEditor() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook"]
        app.launch()
        allowSystemAlerts()

        let newEntry = app.buttons["New Entry"]
        XCTAssertTrue(newEntry.waitForExistence(timeout: 30), "peak book didn't open")

        newEntry.tap()

        // In the page's order from top to bottom: the helper only scrolls down.
        open(app, "entry.addTag", expecting: "Add tag")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "tags")

        open(app, "tour.totalTime", expecting: "Total time")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "total time")

        open(app, "tour.weather", expecting: "Weather")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "weather")

        open(app, "entry.addCompanion", expecting: "Add companion")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "companions")

        open(app, "tour.addActivity", expecting: "Activity")
        app.buttons["activity.skiTour"].tap()
        XCTAssertTrue(app.buttons["WS+"].waitForExistence(timeout: 5), "grades missing")
        app.buttons["WS+"].tap()
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "activity")

        let effort = app.descendants(matching: .any)["tour.effort"].firstMatch
        XCTAssertTrue(effort.exists, "effort slider missing")
        effort.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(effort.value as? String, "Medium, 5")

        open(app, "tour.addHut", expecting: "Add hut or place to eat")
        app.buttons["Close"].firstMatch.tap()
        assertEditorStillOpen(app, after: "huts")
    }

    /// Dragging a photo in the editor changes the order.
    @MainActor
    func testRearrangingPhotos() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook", "-UITestEntryPhotos"]
        app.launch()
        allowSystemAlerts()

        let newEntry = app.buttons["New Entry"]
        XCTAssertTrue(newEntry.waitForExistence(timeout: 30), "peak book didn't open")
        newEntry.tap()

        let first = app.buttons["entry.photo.A.heic"], last = app.buttons["entry.photo.C.heic"]
        var swipes = 0
        while !(last.waitForExistence(timeout: 2) && last.isHittable) && swipes < 8 {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
        XCTAssertTrue(first.isHittable && last.isHittable, "photos not on screen")
        XCTAssertEqual(first.label, "Photo 1 of 3")

        // On a busy CI simulator the photo lifts, but the finger is gone again before the system starts the drag: hold
        // long, and drag again if nothing came of it.
        let moved = NSPredicate(format: "label == 'Photo 3 of 3'")
        for hold in [1.5, 3, 5] where !moved.evaluate(with: first) {
            first.press(forDuration: hold, thenDragTo: last, withVelocity: .slow, thenHoldForDuration: hold)
            let deadline = Date.now.addingTimeInterval(10)
            while !moved.evaluate(with: first) && Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.5))
            }
        }
        XCTAssertEqual(first.label, "Photo 3 of 3", "photo didn't move")
        XCTAssertEqual(app.buttons["entry.photo.B.heic"].label, "Photo 1 of 3")
        assertStillRunning(app, after: "rearranging photos")
    }

    @MainActor
    func testExpandedBookFillsWindowWidth() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook"]
        app.launch()
        allowSystemAlerts()

        let overview = app.descendants(matching: .any)["book.overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 30))
        let window = app.windows.containing(.button, identifier: "New Entry").firstMatch
        XCTAssertTrue(window.exists)
        func fillsWidth() -> Bool {
            let book = overview.frame
            let bounds = window.frame
            return !book.isEmpty && abs(book.minX - bounds.minX) <= 1 && abs(book.maxX - bounds.maxX) <= 1
        }
        // The sheet opens small (floating, with side margins) and then expands: on a busy CI runner that can take
        // well over 5 s. Only the final, expanded state must fill the width. Polled here rather than with an
        // XCTNSPredicateExpectation, whose block predicate timed out on CI while the frames already matched.
        let deadline = Date.now.addingTimeInterval(30)
        while !fillsWidth() && Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.5))
        }
        XCTAssertTrue(fillsWidth(), "Expanded book \(overview.frame), presenting window \(window.frame)")
    }

    @MainActor
    func testCollapsingBookKeepsOpenEditor() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook"]
        app.launch()
        allowSystemAlerts()

        let newEntry = app.buttons["New Entry"]
        XCTAssertTrue(newEntry.waitForExistence(timeout: 30))
        newEntry.tap()
        let editor = app.navigationBars["Entry"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))

        let search = app.buttons["book.collapsedSearch"]
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        for _ in 0..<2 {
            let top = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            top.press(forDuration: 0.1, thenDragTo: bottom)
            if search.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(search.isHittable)

        let handle = search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        handle.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)))
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["entry.addTag"].isHittable)
    }

    /// The book's filter opens, takes a choice and shows as active.
    @MainActor
    func testBookFilter() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook"]
        app.launch()
        allowSystemAlerts()

        let newEntry = app.buttons["New Entry"]
        XCTAssertTrue(newEntry.waitForExistence(timeout: 30))
        newEntry.tap()
        XCTAssertTrue(app.navigationBars["Entry"].waitForExistence(timeout: 5))
        app.navigationBars["Entry"].buttons.firstMatch.tap()  // back

        let filter = app.buttons["book.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10), "filter button missing")
        filter.tap()
        XCTAssertTrue(app.navigationBars["Filter"].waitForExistence(timeout: 5), "filter didn't open")
        XCTAssertFalse(app.buttons["Reset"].isEnabled)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Last edited'")).firstMatch.tap()
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Reset"].isEnabled, "choice didn't stick")
        app.buttons["filter.done"].tap()
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertTrue(filter.isSelected)
        assertStillRunning(app, after: "filtering the peak book")

        // Every sorting once (stored: ends with the usual one).
        for sorting in ["Country, region, peak", "Activity", "Last edited", "Climbed, wishlist", "Tags", "Tour date"] {
            app.buttons["book.sort"].firstMatch.tap()
            let choice = app.buttons[sorting].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "\(sorting) missing")
            choice.tap()
        }
        assertStillRunning(app, after: "sorting the peak book")
    }

    @MainActor
    private func open(_ app: XCUIApplication, _ identifier: String, expecting title: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[identifier].firstMatch
        // Rows below the fold aren't created until scrolled to.
        var swipes = 0
        while !(button.waitForExistence(timeout: 2) && button.isHittable) && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(button.exists, "\(identifier) not found; screens: \(screens(app))", file: file, line: line)
        button.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5),
                      "\(title) didn't open; app state \(app.state.rawValue); screens: \(screens(app))",
                      file: file, line: line)
        // Still there a moment later (not closed again right away).
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "app is gone after opening \(title)", file: file, line: line)
        XCTAssertTrue(app.navigationBars[title].exists, "\(title) closed by itself", file: file, line: line)
    }

    @MainActor
    private func assertEditorStillOpen(_ app: XCUIApplication, after what: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground, "app is gone after \(what)", file: file, line: line)
        // The editor of a new entry is titled "Entry"; the peak book's list would be "Peak book".
        XCTAssertTrue(app.navigationBars["Entry"].waitForExistence(timeout: 5),
                      "editor closed after \(what); screens: \(screens(app))", file: file, line: line)
    }

    /// Titles of the navigation bars on screen, for failure messages.
    @MainActor
    private func screens(_ app: XCUIApplication) -> String {
        app.navigationBars.allElementsBoundByIndex.map(\.identifier).joined(separator: ", ")
    }
}
