import XCTest

/// The peak finder and the map. The simulator has no offline data, so these cover what works without it: the
/// finder's style switch (the 3D terrain once crashed the app when switched on), its Light sheet, hiding and
/// showing the interface in both, picking a place on the map, and the offline data list.
final class FinderMapUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFinderStyleSwitchAndHiddenInterface() {
        let app = launch()
        openFinder(app)

        // The style is a stored setting: start from the outlines whatever an earlier run left.
        let outlines = app.buttons["Show outlines"]
        if outlines.waitForExistence(timeout: 3) { outlines.tap() }
        let terrain = app.buttons["Show 3D terrain"]
        XCTAssertTrue(terrain.waitForExistence(timeout: 10), "style button missing")
        terrain.tap()
        XCTAssertTrue(outlines.waitForExistence(timeout: 5), "3D terrain didn't switch on")
        assertStillRunning(app, after: "switching to the 3D terrain")
        outlines.tap()
        XCTAssertTrue(terrain.waitForExistence(timeout: 5), "outlines didn't come back")

        hideInterface(app, menu: "View style")
        XCTAssertFalse(terrain.exists, "controls still shown")
        XCTAssertFalse(app.buttons["Back to the map"].exists, "map button still shown")
        app.buttons["Show interface"].tap()
        XCTAssertTrue(terrain.waitForExistence(timeout: 5), "controls didn't come back")
        XCTAssertTrue(app.buttons["Back to the map"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMapHidesAndShowsInterface() {
        let app = launch()
        let menu = app.buttons["Map style"]
        XCTAssertTrue(menu.waitForExistence(timeout: 30), "map controls missing")
        hideInterface(app, menu: "Map style")
        XCTAssertFalse(menu.exists, "map controls still shown")
        app.buttons["Show interface"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "map controls didn't come back")
        // The book sheet is back too.
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10), "book sheet didn't come back")
        assertStillRunning(app, after: "showing the interface again")
    }

    @MainActor
    func testLightSheetSetsTheTime() {
        let app = launch(["-UITestFinderLight"])
        let noon = app.buttons["Noon"]
        XCTAssertTrue(noon.waitForExistence(timeout: 30), "Light sheet didn't open")
        let slider = app.sliders["light.time"]
        XCTAssertTrue(slider.exists, "time slider missing")
        app.buttons["Now"].tap()
        slider.adjust(toNormalizedSliderPosition: 0.25)
        assertStillRunning(app, after: "moving the time slider")
        noon.tap()
        // 12:00 or 12 PM, whatever the simulator's locale.
        let time = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '12'")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5), "Noon didn't set 12:00")
    }

    @MainActor
    func testPickingAPlaceAndCancelling() {
        let app = launch(["-UITestPickPlace"])
        let title = app.staticTexts["Pick a place"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "picking didn't start")
        // No offline data on the simulator: wherever the crosshair is, it stays in picking (with a hint).
        app.buttons["View from here"].tap()
        assertStillRunning(app, after: "picking a place without data")
        XCTAssertTrue(title.exists, "left picking without a downloaded country")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Back to the map"].waitForExistence(timeout: 10), "Cancel didn't return to the finder")
    }

    @MainActor
    func testOfflineDataOpensFromSettings() {
        let app = launch()
        openFinder(app)
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open")
        // The row's label also holds a summary ("Manage offline data, …").
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Manage offline data'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Offline data"].waitForExistence(timeout: 10), "offline data didn't open")
        assertStillRunning(app, after: "opening the offline data")
        XCTAssertTrue(app.navigationBars["Offline data"].exists, "offline data closed by itself")
    }

    @MainActor
    func testUnusedPhotosOpenFromSettings() {
        let app = launch()
        openFinder(app)
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unused photos'")).firstMatch
        scroll(app, to: row)
        XCTAssertTrue(row.exists, "no row for unused photos")
        row.tap()
        XCTAssertTrue(app.navigationBars["Unused photos"].waitForExistence(timeout: 10), "unused photos didn't open")
        // A new simulator has no photos.
        XCTAssertTrue(app.staticTexts["No unused photos"].waitForExistence(timeout: 10), "the check didn't finish")
    }

    /// The simulator has no Apple Account: the iCloud sync says so, and the app goes on without it.
    @MainActor
    func testSyncWithoutICloud() {
        let app = launch(["-syncsPeakBook", "YES"])
        openFinder(app)
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open")
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'iCloud isn’t available'")).firstMatch
        scroll(app, to: status)
        XCTAssertTrue(status.exists, "no message about iCloud")
        assertStillRunning(app, after: "starting the sync without iCloud")
    }

    // MARK: - Helpers

    /// Rows below the fold aren't created until scrolled to.
    @MainActor
    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        var swipes = 0
        while !(element.waitForExistence(timeout: 3) && element.isHittable) && swipes < 5 {
            app.swipeUp()
            swipes += 1
        }
    }

    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        allowSystemAlerts()
        return app
    }

    /// From the map (where the app starts) to the peak finder.
    @MainActor
    private func openFinder(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let finder = app.buttons["Peak finder"]
        XCTAssertTrue(finder.waitForExistence(timeout: 30), "peak finder button missing", file: file, line: line)
        finder.tap()
        XCTAssertTrue(app.buttons["Back to the map"].waitForExistence(timeout: 10), "finder didn't open",
                      file: file, line: line)
    }

    /// Layers menu › Hide interface; only the small button to show it again stays.
    @MainActor
    private func hideInterface(_ app: XCUIApplication, menu: String, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons[menu].firstMatch.tap()
        let hide = app.buttons["Hide interface"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "Hide interface missing in \(menu)", file: file, line: line)
        hide.tap()
        XCTAssertTrue(app.buttons["Show interface"].firstMatch.waitForExistence(timeout: 10), "show button missing",
                      file: file, line: line)
    }
}
