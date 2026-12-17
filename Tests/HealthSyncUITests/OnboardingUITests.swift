import XCTest

final class OnboardingUITests: XCTestCase {
    @MainActor
    func testHostedPlanActionIsVisibleWithoutScrolling() {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let welcome = app.buttons["onboarding-continue-button"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        welcome.tap()
        app.buttons["onboarding-destination-hosted"].tap()

        let action = app.buttons["onboarding-create-hosted-storage"]
        let footer = app.buttons["onboarding-destination-continue"]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(action.isHittable)
        XCTAssertTrue(app.frame.contains(action.frame))
        XCTAssertLessThanOrEqual(action.frame.maxY, footer.frame.minY)
        XCTAssertFalse(footer.isEnabled)
    }
}
