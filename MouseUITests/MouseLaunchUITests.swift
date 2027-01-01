import XCTest

final class MouseLaunchUITests: XCTestCase {
    func testLaunchShowsBuildInformation() {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.navigationBars["Mouse"].waitForExistence(timeout: 15), "the root screen must appear")
        XCTAssertTrue(app.descendants(matching: .any)["build-info.version"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["build-info.commit"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["build-info.run"].exists)
    }
}
