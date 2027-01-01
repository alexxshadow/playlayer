import XCTest

final class RoomUITests: XCTestCase {
    @MainActor
    func testRoomRehearsal() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolated-test", "-rehearsal"]
        app.launch()
        let enter = app.buttons["openRoom"]
        XCTAssertTrue(enter.waitForExistence(timeout: 15))
        enter.tap()
        XCTAssertTrue(enter.waitForNonExistence(timeout: 12))
        XCTAssertTrue(enter.waitForExistence(timeout: 55), "Room did not finish two wall placements and return")
        XCTAssertTrue(enter.isEnabled)
    }

    @MainActor
    func testRefineButtonUsesCurrentCreationAndFinalDictation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolated-test", "-composer-test", "-dictation-test", "-refine-test"]
        app.launch()
        let wand = app.buttons["Refine creation"]
        XCTAssertTrue(wand.waitForExistence(timeout: 12))
        wand.tap()
        let refine = app.buttons["Refine"]
        XCTAssertTrue(refine.waitForExistence(timeout: 5))
        app.buttons["Back"].tap()
        XCTAssertTrue(wand.waitForExistence(timeout: 5))
        wand.tap()
        XCTAssertTrue(refine.waitForExistence(timeout: 5))
        refine.tap()
        XCTAssertTrue(app.staticTexts["<p>Refined</p>"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testTypedPrompt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-isolated-test", "-composer-test"]
        app.launch()
        let idea = app.textFields["idea"]
        XCTAssertTrue(idea.waitForExistence(timeout: 12), app.debugDescription)
        idea.tap()
        idea.typeText("clock")
        app.buttons["Create"].tap()
        let bar = app.descendants(matching: .any)["generationBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        XCTAssertTrue(bar.frame.width > bar.frame.height * 5)
        XCTAssertTrue(app.staticTexts["<p>Time</p>"].waitForExistence(timeout: 8))
        XCTAssertFalse(bar.exists)
    }

    @MainActor
    func testDictationStartsOnReleaseAndCreateSubmitsFinal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-isolated-test", "-composer-test", "-dictation-test"]
        app.launch()
        let create = app.buttons["Create"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Type instead"].exists)
        XCTAssertFalse(app.textFields["idea"].exists)
        XCTAssertTrue(create.isEnabled)
        create.tap()
        XCTAssertTrue(app.staticTexts["<p>Moon</p>"].waitForExistence(timeout: 8))
    }
}
