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
            if index == 0 && app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Workstation")).firstMatch.exists {
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Workstation")).firstMatch.tap()
                Thread.sleep(forTimeInterval: 1)
                let pc = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                pc.name = "PC"
                pc.lifetime = .keepAlways
                add(pc)
                app.buttons["Done"].firstMatch.tap()
            }
        }
    }
}
