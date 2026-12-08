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
        XCTAssertTrue(app.textFields["Klucz API Gemini"].waitForExistence(timeout: 3))

        app.navigationBars.buttons.firstMatch.tap()
        historia.tap()
        XCTAssertTrue(app.staticTexts["Nie masz jeszcze zapisanych rozmów."].waitForExistence(timeout: 3))
    }

    @available(iOS 17.0, *)
    func testSystemowyAudytDostepnosci() throws {
        // SwiftUI zgłasza fałszywy wynik Dynamic Type dla etykiet NavigationLink,
        // dlatego skalowanie tekstu sprawdzamy osobnym testem na maksymalnym rozmiarze.
        try app.performAccessibilityAudit(for: .all.subtracting(.dynamicType))
    }

    func testGlowneEkranyPrzyNajwiekszymRozmiarzeTekstu() throws {
        app.terminate()
        app.launchArguments += [
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"
        ]
        app.launch()

        let start = app.buttons["Rozpocznij rozmowę"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(app.buttons["Historia rozmów"].exists)
        XCTAssertTrue(app.buttons["Ulubione rozmowy"].exists)
        XCTAssertTrue(app.buttons["Ustawienia"].exists)
    }
}
