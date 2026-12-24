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
