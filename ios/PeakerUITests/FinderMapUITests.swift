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

    /// On made-up mountains (`DemoTerrain`): the outlines with their shading, slanted names, and the loupe catching a
    /// peak.
    @MainActor
    func testShadedOutlinesAndLoupe() throws {
        let app = launch(["-UITestDemoTerrain", "-fixedViewpointID", "gornergrat", "-finderStyle", "outline"])
        openFinder(app)
        XCTAssertTrue(app.buttons["Save picture"].waitForExistence(timeout: 30), "no view of the demo terrain")
        sleep(5)  // the shading follows a moment later
        // The lit side of the mountain straight ahead: bright only when shaded (the plain fill is nearly black).
        let picture = keepScreenshot("Finder: shaded outlines")
        let light = try XCTUnwrap(brightness(of: picture, in: CGRect(x: 0.47, y: 0.495, width: 0.03, height: 0.02)))
        XCTAssertGreaterThan(light, 90, "the outlines aren't shaded")

        app.buttons["View style"].firstMatch.tap()
        let loupe = app.buttons["Loupe"].firstMatch
        XCTAssertTrue(loupe.waitForExistence(timeout: 5), "no loupe in the menu")
        loupe.tap()
        sleep(1)  // the menu closes
        // Tilt the view up to its summit.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        let fullHeight = app.frame.height
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: fullHeight * 0.052)))
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Demohorn'")).firstMatch
        let found = card.waitForExistence(timeout: 5)
        keepScreenshot("Finder: loupe")
        XCTAssertTrue(found, "the loupe didn't catch the peak")
        card.tap()
        assertStillRunning(app, after: "opening the peak in the loupe")
    }

    /// Over the camera: the hint about lining up goes by itself, a drag offers to undo it, and nothing covers the zoom.
    @MainActor
    func testCameraHintGoesAndDragCanBeReset() {
        let app = launch(["-UITestCamera", "-UITestDemoTerrain", "-fixedViewpointID", "gornergrat"])
        let zoom = app.buttons["Zoom 1×"]
        XCTAssertTrue(zoom.waitForExistence(timeout: 30), "zoom buttons missing")
        XCTAssertFalse(app.buttons["Settings"].exists, "settings belong on the map")
        XCTAssertTrue(app.buttons["Save picture"].waitForExistence(timeout: 30), "no view of the demo terrain")
        sleep(3)
        XCTAssertFalse(app.staticTexts["Lines off? Drag to align."].exists, "the hint stayed")
        XCTAssertTrue(zoom.isHittable, "zoom buttons covered")
        let reset = app.buttons["Reset"]
        XCTAssertFalse(reset.exists)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 0)))
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "no way to undo the drag")
        reset.tap()
        XCTAssertTrue(reset.waitForNonExistence(timeout: 5), "still aligned by hand")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        keepScreenshot("Finder: camera, landscape")
        XCTAssertTrue(zoom.isHittable, "zoom buttons covered in landscape")
        // In the bottom bar, in line with the search.
        let search = app.buttons["Find a peak"]
        XCTAssertEqual(zoom.frame.midY, search.frame.midY, accuracy: 4)
        let map = app.buttons["Back to the map"]
        XCTAssertEqual(map.frame.midY, search.frame.midY, accuracy: 4)
        // Right at the edge, except where the camera cutout is: also when turned from one landscape to the other.
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let atEdge = map.frame.maxX
        XCUIDevice.shared.orientation = .landscapeRight
        sleep(2)
        XCTAssertLessThan(map.frame.maxX, atEdge - 30, "under the camera cutout")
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

    /// "My position" means the GPS position, not the finder's viewpoint, and says so when there is none.
    @MainActor
    func testMyPositionWithoutAPosition() {
        let app = launch(["-UITestNoPosition", "-fixedViewpointID", "gornergrat"])
        let button = app.buttons["My position"]
        XCTAssertTrue(button.waitForExistence(timeout: 30), "my position button missing")
        button.tap()
        XCTAssertTrue(app.staticTexts["Finding your position…"].waitForExistence(timeout: 5), "no sign of looking for a position")
        let none = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No position found'")).firstMatch
        // The texts on screen only when it failed: reading them takes longer than the message stays, and a text that goes
        // away meanwhile fails the test.
        if !none.waitForExistence(timeout: 40) {
            let shown = app.staticTexts.allElementsBoundByIndex.prefix(20).map(\.label)
            XCTFail("didn't say that no position was found; on screen: \(shown)")
        }
    }

    /// The map button leaves a picked place: the finder is back at your position (here: still unknown).
    @MainActor
    func testMapButtonLeavesThePickedPlace() {
        let app = launch(["-UITestPickedPlace", "-UITestNoPosition", "-fixedViewpointID", ""])
        let map = app.buttons["Back to the map"]
        XCTAssertTrue(map.waitForExistence(timeout: 30), "the finder didn't open")
        let place = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Position: Chosen place'")).firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 10), "not at the picked place")
        map.tap()
        openFinder(app)
        let locating = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Position: Locating'")).firstMatch
        XCTAssertTrue(locating.waitForExistence(timeout: 10), "the finder isn't back at your position")
        XCTAssertFalse(place.exists, "still at the picked place")
    }

    @MainActor
    func testOfflineDataOpensFromSettings() {
        let app = launch()
        openSettings(app)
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
        openSettings(app)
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
        openSettings(app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open")
        let status = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'iCloud isn’t available'")).firstMatch
        scroll(app, to: status)
        XCTAssertTrue(status.exists, "no message about iCloud")
        assertStillRunning(app, after: "starting the sync without iCloud")
    }

    // MARK: - Helpers

    @MainActor
    @discardableResult
    private func keepScreenshot(_ name: String) -> UIImage {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return screenshot.image
    }

    /// Mean brightness (0…255) of a part of a picture, given in fractions of its size.
    private func brightness(of picture: UIImage, in part: CGRect) -> Double? {
        guard let image = picture.cgImage else { return nil }
        let area = CGRect(x: part.minX * CGFloat(image.width), y: part.minY * CGFloat(image.height),
                          width: part.width * CGFloat(image.width), height: part.height * CGFloat(image.height)).integral
        guard let cut = image.cropping(to: area) else { return nil }
        // Drawn onto a single grey pixel: the mean.
        var pixel: UInt8 = 0
        let drawn = withUnsafeMutableBytes(of: &pixel) { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drawn ? Double(pixel) : nil
    }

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

    /// From the book sheet on the map, where the app starts.
    @MainActor
    private func openSettings(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "settings button missing", file: file, line: line)
        settings.tap()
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
