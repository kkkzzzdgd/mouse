import XCTest

final class MouseLaunchUITests: XCTestCase {
    @MainActor
    func testLaunchShowsBuildInformation() {
        let app = XCUIApplication()
        app.launch()

        let rootVisible = app.navigationBars["Mouse"].waitForExistence(timeout: 15)
        XCTAssertTrue(rootVisible, "the root screen must appear")

        for identifier in ["build-info.version", "build-info.commit", "build-info.run"] {
            let exists = app.descendants(matching: .any)[identifier].exists
            XCTAssertTrue(exists, "\(identifier) must be on the root screen")
        }
    }
}
