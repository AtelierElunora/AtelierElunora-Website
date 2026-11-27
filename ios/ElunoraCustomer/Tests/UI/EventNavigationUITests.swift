import XCTest

@MainActor final class EventNavigationUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testRepeatedEventPhotoVisitsDoNotNestTheEvent() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--event-navigation-preview"]
        app.launch()
        let sharing = app.buttons["capture-shared-event"]
        XCTAssertTrue(sharing.waitForExistence(timeout: 10))
        sharing.tap()
        XCTAssertTrue(app.navigationBars["Event sharing"].waitForExistence(timeout: 5))

        for _ in 0..<6 {
            app.buttons["event-add-photos"].tap()
            XCTAssertTrue(app.navigationBars["Add event photos"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["capture-shared-event"].exists,
                           "Event photo capture must not navigate back into another event screen")
            XCTAssertFalse(app.buttons["magnet-shop-link"].exists)
            XCTAssertTrue(app.buttons["capture-take-photo"].exists)
            XCTAssertTrue(app.buttons["capture-import-photos"].exists)
            let event = app.staticTexts["Adding photos for Wedding test event"]
            XCTAssertTrue(event.exists)
            event.tap()
            XCTAssertTrue(app.navigationBars["Add event photos"].exists)
            app.buttons["event-photo-capture-done"].tap()
            XCTAssertTrue(app.navigationBars["Event sharing"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["event-photo-capture-done"].exists,
                           "One Done must return to the original event, with no stacked capture sheets")
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(sharing.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Capture"].exists)
    }

    func testCancelingPhotoImportReturnsToEventCapture() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--event-buttons-preview"]
        app.launch()
        XCTAssertTrue(app.buttons["event-add-photos"].waitForExistence(timeout: 10))
        app.buttons["event-add-photos"].tap()
        XCTAssertTrue(app.buttons["capture-import-photos"].waitForExistence(timeout: 5))
        app.buttons["capture-import-photos"].tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(app.buttons["event-photo-capture-done"].waitForExistence(timeout: 5))
        app.buttons["event-photo-capture-done"].tap()
        XCTAssertTrue(app.navigationBars["Event sharing"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["event-photo-capture-done"].exists)
    }
}
