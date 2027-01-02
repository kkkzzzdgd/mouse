import XCTest

final class MouseLaunchUITests: XCTestCase {
    @MainActor
    func testLaunchShowsM2TabsAndSubscriptionSettings() {
        let app = XCUIApplication()
        app.launch()

        let tabs = app.tabBars.buttons
        for title in ["首页", "搜索", "我的", "设置"] {
            XCTAssertTrue(tabs[title].waitForExistence(timeout: 15), "missing tab \(title)")
        }

        tabs["设置"].tap()
        XCTAssertTrue(app.staticTexts["订阅管理"].waitForExistence(timeout: 5))
        app.staticTexts["订阅管理"].tap()
        XCTAssertTrue(app.navigationBars["订阅管理"].waitForExistence(timeout: 5))
    }
}
