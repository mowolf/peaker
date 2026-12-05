import XCTest

/// The peak book's navigation and the editor's modal pickers.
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

        // Under the title, so first (the helper only scrolls down).
        open(app, "entry.addTag", expecting: "Add tag")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "tags")

        open(app, "tour.weather", expecting: "Weather")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "weather")

        open(app, "tour.totalTime", expecting: "Total time")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "total time")

        open(app, "tour.addDifficulty", expecting: "Difficulty")
        app.buttons["Close"].firstMatch.tap()
        assertEditorStillOpen(app, after: "difficulty")

        open(app, "tour.addHut", expecting: "Add hut or place to eat")
        app.buttons["Close"].firstMatch.tap()
        assertEditorStillOpen(app, after: "huts")

        open(app, "entry.addCompanion", expecting: "Add companion")
        app.buttons["Done"].firstMatch.tap()
        assertEditorStillOpen(app, after: "companions")
    }

    @MainActor
    func testBookCollapsesToSearchAndExpandsAtFullWidth() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestOpenPeakBook"]
        app.launch()
        allowSystemAlerts()

        let grabber = app.buttons["book.resize"]
        XCTAssertTrue(grabber.waitForExistence(timeout: 30))
        XCTAssertEqual(grabber.frame.width, app.frame.width, accuracy: 1)
        let expandedY = grabber.frame.minY

        // Collapse from full to peek, then from peek to the search bar.
        for _ in 0..<2 {
            let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 100)))
        }
        let search = app.buttons["Search peaks and entries"]
        XCTAssertTrue(search.isHittable)
        XCTAssertGreaterThan(grabber.frame.minY, app.frame.maxY - 175)
        XCTAssertEqual(grabber.frame.width, app.frame.width, accuracy: 1)

        search.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        XCTAssertEqual(grabber.frame.minY, expandedY, accuracy: 2)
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

    /// Location/camera permission prompts at launch.
    @MainActor
    private func allowSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow While Using App", "Allow Once", "OK", "Allow"] {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 3) { button.tap() }
        }
    }
}
