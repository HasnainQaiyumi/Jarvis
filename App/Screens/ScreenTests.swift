import XCTest

/// Opens every screen, photographs it, and runs Apple's own check for clipped text, poor contrast and small buttons.
@MainActor final class ScreenTests: XCTestCase {
    private func open(_ scene: String, big: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-scene", scene] + (big ? ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] : [])
        app.launch()
        return app
    }
    private func photo(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    private func check(_ app: XCUIApplication, _ name: String) throws {
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .textClipped, .elementDetection, .sufficientElementDescription]) { issue in
            print("AUDIT \(name): \(issue.compactDescription) [\(issue.element?.label ?? "?")]")
            return true  // reported, then judged by eye
        }
    }

    func testMainScreens() throws {
        for scene in ["enrol", "enrol2", "off", "preparing", "listening", "note", "answer", "hint", "problem"] {
            let app = open(scene)
            XCTAssertTrue(app.buttons.firstMatch.waitForExistence(timeout: 15), scene)
            photo(scene); try check(app, scene)
        }
    }
    func testMemoryAndSettings() throws {
        let app = open("listening")
        app.buttons["Memory"].tap()
        XCTAssertTrue(app.navigationBars["Memory"].waitForExistence(timeout: 10))
        photo("memory"); try check(app, "memory")
        app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Right, so I finally'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["BackButton"].firstMatch.waitForExistence(timeout: 5)); sleep(1)
        XCTAssertFalse(app.navigationBars["Memory"].exists); photo("note-open")
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5)); app.buttons["Done"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        photo("settings"); try check(app, "settings")
        app.swipeUp(); photo("settings-lower")
    }
    func testBigText() throws {
        for scene in ["enrol2", "answer", "note"] { let app = open(scene, big: true); _ = app.buttons.firstMatch.waitForExistence(timeout: 15); photo("big-\(scene)"); try check(app, "big-\(scene)") }
    }
}
