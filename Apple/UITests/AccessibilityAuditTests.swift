import XCTest

final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    func testGlowneEkranyMajaDostepneKontrolki() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        let historia = app.buttons["Historia rozmów"]
        let ustawienia = app.buttons["Ustawienia"]

        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(historia.exists)
        XCTAssertTrue(ustawienia.exists)
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(historia.isHittable)
        XCTAssertTrue(ustawienia.isHittable)

        ustawienia.tap()
        XCTAssertTrue(app.secureTextFields["Klucz API Gemini"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Zapisz klucz API"].exists)

        app.navigationBars.buttons.firstMatch.tap()
        historia.tap()
        XCTAssertTrue(app.staticTexts["Nie masz jeszcze zapisanych rozmów."].waitForExistence(timeout: 3))
    }

    @available(iOS 17.0, *)
    func testSystemowyAudytDostepnosci() throws {
        try app.performAccessibilityAudit()
    }
}
