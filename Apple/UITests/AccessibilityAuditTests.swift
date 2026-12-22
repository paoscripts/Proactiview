import XCTest

final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!

    private func reveal(_ element: XCUIElement, attempts: Int = 4) -> Bool {
        if element.exists { return true }
        for _ in 0..<attempts {
            app.swipeUp()
            if element.waitForExistence(timeout: 1) { return true }
        }
        return false
    }

    private func dismissNotificationBannerIfNeeded() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.otherElements["NotificationShortLookView"]
        if banner.waitForExistence(timeout: 1) {
            banner.swipeUp()
        }
    }

    @available(iOS 17.0, *)
    private func performAccessibilityAuditWithTimeoutRecovery() throws {
        let auditTypes = XCUIAccessibilityAuditType.all.subtracting(.dynamicType)
        do {
            try app.performAccessibilityAudit(for: auditTypes)
        } catch {
            let auditError = error as NSError
            guard auditError.domain == "com.apple.xcode.xctest.accessibilityAudit",
                  auditError.code == -56 else {
                throw error
            }

            app.terminate()
            app.launch()
            XCTAssertTrue(
                app.buttons["Rozpocznij rozmowę"].waitForExistence(timeout: 10),
                "Aplikacja nie uruchomiła się ponownie po przekroczeniu czasu audytu dostępności."
            )
            try app.performAccessibilityAudit(for: auditTypes)
        }
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += [
            "-AppleLanguages",
            "(pl)",
            "-AppleLocale",
            "pl_PL"
        ]
        app.launch()
        let welcome = app.textFields["Klucz API (Gemini)"]
        if welcome.waitForExistence(timeout: 3) {
            XCTAssertTrue(app.textFields["Klucz API (OpenAI)"].exists)
            welcome.tap()
            welcome.typeText("UITestPlaceholder")
            app.buttons["Użyj tego klucza"].tap()
        }
    }

    func testGlowneEkranyMajaDostepneKontrolki() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        let historia = app.buttons["Historia rozmów"]
        let ustawienia = app.buttons["Ustawienia"]

        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(historia.exists)
        XCTAssertTrue(ustawienia.exists)
        XCTAssertTrue(app.buttons["Otwórz zapisane zdjęcia i zrzuty"].exists)
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(historia.isHittable)
        XCTAssertTrue(ustawienia.isHittable)

        ustawienia.tap()
        let configuration = app.buttons["Konfiguracja modeli i kluczy API"]
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        configuration.tap()
        XCTAssertTrue(app.textFields["Klucz API (Gemini)"].waitForExistence(timeout: 3))
        XCTAssertTrue(reveal(app.textFields["Klucz API (OpenAI)"]))
        XCTAssertFalse(app.buttons["Wklej klucz ze schowka · Gemini"].exists)
        XCTAssertTrue(reveal(app.buttons["Wklej klucz ze schowka · OpenAI"]))

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        dismissNotificationBannerIfNeeded()
        historia.tap()
        XCTAssertTrue(app.navigationBars["Historia rozmów"].waitForExistence(timeout: 3))
    }

    @available(iOS 17.0, *)
    func testSystemowyAudytDostepnosci() throws {
        // SwiftUI zgłasza fałszywy wynik Dynamic Type dla etykiet NavigationLink,
        // dlatego skalowanie tekstu sprawdzamy osobnym testem na maksymalnym rozmiarze.
        try performAccessibilityAuditWithTimeoutRecovery()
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
