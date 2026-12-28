import XCTest

final class Screens: XCTestCase {
    @MainActor func testScreens() {
        let app = XCUIApplication()
        app.launch()
        let tabs = app.tabBars.firstMatch.buttons
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        for index in 0..<5 {
            let button = tabs.element(boundBy: index)
            button.tap()
            Thread.sleep(forTimeInterval: 1)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = button.label
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
