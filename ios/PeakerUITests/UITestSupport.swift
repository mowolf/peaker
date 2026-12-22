import XCTest

extension XCTestCase {
    /// Location/camera permission prompts at launch.
    @MainActor
    func allowSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow While Using App", "Allow Once", "OK", "Allow"] {
            let button = springboard.buttons[label]
            if button.waitForExistence(timeout: 3) { button.tap() }
        }
    }

    /// The app is still running in the foreground a moment after `what` (no crash, no sheet closing it).
    @MainActor
    func assertStillRunning(_ app: XCUIApplication, after what: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        sleep(2)
        XCTAssertEqual(app.state, .runningForeground, "app is gone after \(what)", file: file, line: line)
    }
}
