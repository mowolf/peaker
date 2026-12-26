import XCTest

/// The layout with room for two things side by side (CI runs these on an iPad only): the peak book beside the map, and
/// the finder's light as a card. Each step keeps a screenshot, uploaded by CI to look at.
final class PadLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    @MainActor
    func testBookLiesBesideTheMap() {
        let app = launch()
        let book = app.descendants(matching: .any)["book.overview"].firstMatch
        let style = app.buttons["Map style"], finder = app.buttons["Peak finder"]
        XCTAssertTrue(book.waitForExistence(timeout: 30), "no peak book")
        XCTAssertTrue(style.waitForExistence(timeout: 30), "map controls missing")

        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            keepScreenshot("Map \(name)")
            XCTAssertLessThan(book.frame.maxX, style.frame.minX, "book over the map's controls in \(name)")
            XCTAssertGreaterThan(book.frame.height, app.frame.height * 0.8, "book not at full height in \(name)")
            XCTAssertTrue(style.isHittable && finder.isHittable, "map not usable in \(name)")
        }

        // The editor opens in the panel; the map stays usable next to it.
        app.buttons["New Entry"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Entry"].waitForExistence(timeout: 10), "editor didn't open")
        keepScreenshot("Editor")
        XCTAssertLessThan(app.navigationBars["Entry"].frame.maxX, style.frame.minX)
        XCTAssertTrue(style.isHittable && finder.isHittable, "map not usable beside the editor")

        // Hidden with the interface, and back with the editor still open.
        style.tap()
        let hide = app.buttons["Hide interface"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        let show = app.buttons["Show interface"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Entry"].waitForNonExistence(timeout: 5), "book still shown")
        keepScreenshot("Hidden interface")
        show.tap()
        XCTAssertTrue(app.navigationBars["Entry"].waitForExistence(timeout: 10), "editor didn't come back")

        app.navigationBars["Entry"].buttons.firstMatch.tap()  // back
        let search = app.buttons["book.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 10), "search didn't open")
        sleep(2)  // the search field takes the focus, which may change the bar
        keepScreenshot("Search")
        let back = app.navigationBars["Search"].buttons.firstMatch
        XCTAssertTrue(back.isHittable, "no way out of the search")
        back.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 10), "search didn't close")
        assertStillRunning(app, after: "using the book beside the map")
    }

    @MainActor
    func testFinderAndSettings() {
        let app = launch()
        let finder = app.buttons["Peak finder"]
        XCTAssertTrue(finder.waitForExistence(timeout: 30))
        finder.tap()
        XCTAssertTrue(app.buttons["Back to the map"].waitForExistence(timeout: 10), "finder didn't open")
        for (orientation, name) in [(UIDeviceOrientation.portrait, "portrait"), (.landscapeLeft, "landscape")] {
            XCUIDevice.shared.orientation = orientation
            sleep(3)
            keepScreenshot("Finder \(name)")
        }
        app.buttons["Back to the map"].tap()
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10), "settings button missing on the map")
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings didn't open")
        keepScreenshot("Settings")
    }

    /// The light's controls leave the finder usable, and close.
    @MainActor
    func testLightIsACard() {
        let app = launch(["-UITestFinderLight"])
        let noon = app.buttons["Noon"]
        XCTAssertTrue(noon.waitForExistence(timeout: 30), "Light didn't open")
        sleep(1)
        keepScreenshot("Light")
        XCTAssertTrue(app.buttons["Back to the map"].isHittable, "finder not usable with the light open")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(noon.waitForNonExistence(timeout: 5), "Light didn't close")
    }

    // MARK: - Helpers

    /// Shortcuts open what they say, and a trackpad and mouse move the map.
    @MainActor
    func testKeyboardAndPointer() {
        continueAfterFailure = true  // the steps don't build on each other: see all that fail
        let app = launch()
        XCTAssertTrue(app.buttons["Map style"].waitForExistence(timeout: 30), "map controls missing")

        // Zooming in turns the globe into the flat map, which has a 2D/3D button.
        let angle = app.buttons.matching(NSPredicate(format: "label IN {'3D view', 'Flat map'}")).firstMatch
        for _ in 0..<12 where !angle.exists { app.typeKey("+", modifierFlags: .command) }
        XCTAssertTrue(angle.waitForExistence(timeout: 10), "⌘+ didn't zoom in to the flat map")
        keepScreenshot("Zoomed in with the keyboard")

        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.buttons["3D view"].waitForExistence(timeout: 10), "⌘2 didn't look straight down")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Flat map"].waitForExistence(timeout: 10), "⌘3 didn't tilt the map")

        // A test's scrolling arrives like two fingers on a trackpad: another country gets into the middle of the map.
        // The wheel and scrolling with ⌥ need trying by hand: XCTest sends its scrolling without the held keys.
        let country = app.buttons.matching(NSPredicate(format: "label ENDSWITH \"isn't downloaded yet\"")).firstMatch
        XCTAssertTrue(country.waitForExistence(timeout: 30), "no country in the middle of the map")
        let before = country.label
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).scroll(byDeltaX: 0, deltaY: -300)
        let moved = expectation(for: NSPredicate(format: "exists == true AND label != %@", before), evaluatedWith: country)
        XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 20), .completed, "scrolling didn't move the map")
        keepScreenshot("Scrolled")

        app.typeKey("f", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Back to the map"].waitForExistence(timeout: 10), "⇧⌘F didn't open the finder")
        app.typeKey("f", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Peak finder"].waitForExistence(timeout: 10), "⇧⌘F didn't go back to the map")

        app.typeKey(",", modifierFlags: .command)
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "⌘, didn't open Settings")
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 10))

        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 10), "⌘F didn't open the search")
        keepScreenshot("Search from the keyboard")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Entry"].waitForExistence(timeout: 10), "⌘N didn't start an entry")
        assertStillRunning(app, after: "using the keyboard")
    }

    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        allowSystemAlerts()
        return app
    }

    @MainActor
    private func keepScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
