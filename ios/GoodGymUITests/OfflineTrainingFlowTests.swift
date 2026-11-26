import XCTest

final class OfflineTrainingFlowTests: XCTestCase {
    func testManualWorkoutSurvivesRelaunchAndIsAvailableToCoach() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GOODGYM_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let start = app.buttons["start-session"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        start.tap()

        let squat = app.buttons["choose-exercise-squat"]
        for _ in 0..<5 where !squat.isHittable { app.swipeUp() }
        XCTAssertTrue(squat.isHittable)
        squat.tap()
        let log = app.buttons["log-set-squat"]
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        log.tap()
        app.buttons["保存"].tap()
        let finish = app.buttons["finish-session"]
        for _ in 0..<5 where !finish.isHittable { app.swipeUp() }
        XCTAssertTrue(finish.isHittable)
        finish.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        app.tabBars.buttons["教练"].tap()
        let evidence = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "深蹲", "8 次")).first
        XCTAssertTrue(evidence.waitForExistence(timeout: 5))
        app.tabBars.buttons["记录"].tap()
        XCTAssertTrue(app.navigationBars["记录"].waitForExistence(timeout: 5))
    }
}
