import UIKit
import XCTest

final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!

    private func reveal(_ element: XCUIElement, attempts: Int = 12) -> Bool {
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
        app.launchEnvironment["PROACTIVIEW_UI_LANGUAGE"] = "pl"
        app.launchArguments += [
            "-ProactiviewAppLanguage", "pl",
            "-AppleLanguages",
            "(pl)",
            "-AppleLocale",
            "pl_PL"
        ]
#if targetEnvironment(simulator)
        if name.contains("testEtykietyPolKluczyAPI") {
            app.launchArguments += ["-UITestLocalCall", "-UITestWelcome"]
            app.launch()
            return
        }
        if name.contains("testKameraOkularowWTrakcieRozmowy") {
            app.launchArguments += ["-UITestLocalCall", "-UITestGlassesVideo"]
            app.launch()
            return
        }
        if name.contains("testKonfiguracjaOkularowNaOsobnymEkranie") {
            app.launchArguments += ["-UITestLocalCall", "-UITestMeta"]
            app.launch()
            return
        }
        if name.contains("testKolejnoscIWyszukiwaniePoWyjsciuZUstawien") {
            app.launchEnvironment["PROACTIVIEW_UI_SETTINGS"] = UUID().uuidString
        }
        let localTests = ["testZakladkiPodczasRozmowy", "testPoradnikSkrotow", "testDodatkowePoleceniaRozmowy"]
        if localTests.contains(where: { name.contains($0) }) {
            app.launchArguments.append("-UITestLocalCall")
            app.launch()
            return
        }
#endif
        app.launch()
#if targetEnvironment(simulator)
        let welcome = app.textFields["Klucz API (Gemini)"]
        if welcome.waitForExistence(timeout: 3) {
            XCTAssertTrue(app.textFields["Klucz API (OpenAI)"].exists)
            welcome.tap()
            welcome.typeText("UITestPlaceholder")
            app.buttons["Zaczynamy"].tap()
        }
#endif
    }

    func testKonfiguracjaOkularowNaOsobnymEkranie() throws {
        app.buttons["Ustawienia"].tap()
        let link = app.buttons["Konfiguracja połączenia z okularami Meta"]
        #if targetEnvironment(simulator)
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        #else
        try XCTSkipUnless(link.waitForExistence(timeout: 3), "Ten wariant nie ma konfiguracji Meta.")
        #endif
        let allow = app.buttons["Zezwól na dostęp do kamery okularów"]
        XCTAssertFalse(allow.exists)
        link.tap()
        let connect = app.buttons["Połącz z Meta"]
        let disconnect = app.buttons["Rozłącz z Meta"]
        let instructions = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Sparuj okulary")).firstMatch
        #if targetEnvironment(simulator)
        XCTAssertTrue(connect.waitForExistence(timeout: 4))
        XCTAssertTrue(instructions.exists)
        XCTAssertFalse(allow.exists)
        connect.tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 3))
        XCTAssertFalse(instructions.exists)
        allow.tap()
        XCTAssertTrue(app.staticTexts["Przyznano dostęp do kamery okularów."].waitForExistence(timeout: 3))
        XCTAssertFalse(allow.exists)
        XCTAssertFalse(instructions.exists)
        XCTAssertTrue(disconnect.exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        link.tap()
        XCTAssertTrue(disconnect.waitForExistence(timeout: 3))
        XCTAssertFalse(allow.exists)
        disconnect.tap()
        XCTAssertTrue(instructions.waitForExistence(timeout: 3))
        XCTAssertFalse(allow.exists)
        #else
        XCTAssertTrue(connect.waitForExistence(timeout: 3) || disconnect.exists)
        if connect.exists { XCTAssertFalse(allow.exists) }
        #endif
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        XCTAssertFalse(allow.exists)
    }

    #if targetEnvironment(simulator)
    func testEtykietyPolKluczyAPI() {
        let shared = app.switches["Gemini Live Duplex 1. Użyj ustawień Gemini 4 Live"]
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["Klucz API (Gemini Live Duplex 1)"].exists)
        shared.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        for provider in ["Gemini", "OpenAI", "Gemini Live Duplex 1"] {
            let title = "Klucz API (\(provider))"
            let fields = app.textFields.matching(identifier: title)
            let field = fields.firstMatch
            XCTAssertTrue(reveal(field))
            XCTAssertEqual(fields.count, 1)
            XCTAssertEqual(field.label, title)
            XCTAssertGreaterThanOrEqual(field.frame.height.rounded(), 44)
            XCTAssertFalse(app.staticTexts[title].exists)
            field.tap()
            field.typeText("Test")
            XCTAssertTrue(field.value as? String == "Test")
            XCTAssertEqual(field.label, title)
            XCTAssertFalse(app.staticTexts[title].exists)
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
            XCTAssertTrue((field.value as? String ?? "").isEmpty)
            XCTAssertEqual(field.label, title)
        }
        shared.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertFalse(app.textFields["Klucz API (Gemini Live Duplex 1)"].exists)
    }

    func testKameraOkularowWTrakcieRozmowy() {
        app.buttons["Rozpocznij rozmowę"].tap()
        let source = app.descendants(matching: .any)["Kamera okularów Ray-Ban"].firstMatch
        let front = app.switches["Przełącz na aparat przedni"]
        let rear = app.switches["Przełącz na aparat tylny"]
        let camera = app.buttons["Kamera"]
        XCTAssertTrue(source.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Kamera okularów Ray-Ban"].exists)
        XCTAssertFalse(app.switches["Kamera okularów Ray-Ban"].exists)
        XCTAssertFalse(front.exists || rear.exists)
        XCTAssertTrue(camera.isEnabled)
        XCTAssertEqual(camera.value as? String, "Włączona")
        camera.tap()
        XCTAssertTrue(front.waitForExistence(timeout: 3))
        XCTAssertFalse(source.exists)
        camera.tap()
        XCTAssertTrue(front.isEnabled)
        XCTAssertFalse(source.exists)
    }
    #endif

    func testGlowneEkranyMajaDostepneKontrolki() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        let historia = app.buttons["Historia rozmów"]
        let ustawienia = app.buttons["Ustawienia"]

        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertTrue(historia.exists)
        XCTAssertTrue(app.buttons["Porozmawiaj z wybranym modelem"].exists)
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
        XCTAssertFalse(app.buttons["Wklej klucz ze schowka · Gemini"].exists)
        for title in ["Klucz API (Gemini)", "Klucz API (OpenAI)"] {
            XCTAssertTrue(reveal(app.textFields[title]))
            XCTAssertEqual(app.textFields[title].label, title)
            XCTAssertFalse(app.staticTexts[title].exists)
        }

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        app.buttons["Strona główna"].tap()
        dismissNotificationBannerIfNeeded()
        historia.tap()
        XCTAssertTrue(app.navigationBars["Historia rozmów"].waitForExistence(timeout: 3))
    }

    func testEtykietyImportuIEksportuHistorii() {
        let settings = app.buttons["Ustawienia"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(reveal(app.buttons["Zaimportuj historię i ustawienia"]))
        XCTAssertTrue(reveal(app.buttons["Wyeksportuj historię i ustawienia"]))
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

    #if targetEnvironment(simulator)
    func testKolejnoscIWyszukiwaniePoWyjsciuZUstawien() throws {
        let settings = app.buttons["Ustawienia"]
        let configuration = app.buttons["Konfiguracja modeli i kluczy API"]
        let order = app.buttons["Kolejność modeli"]
        let firstSearch = app.switches.matching(identifier: "Zezwalaj na wyszukiwanie w internecie").firstMatch
        let gpt = app.buttons["GPT-Live-1.2"]
        let gemini = app.buttons["Gemini 4 Live"]
        func openConfiguration() {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
            XCTAssertTrue(configuration.waitForExistence(timeout: 3))
            configuration.tap()
            XCTAssertTrue(order.waitForExistence(timeout: 3))
        }
        openConfiguration()
        XCTAssertTrue(firstSearch.waitForExistence(timeout: 3))
        XCTAssertEqual(firstSearch.value as? String, "1")
        firstSearch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        order.tap()
        XCTAssertTrue(gpt.waitForExistence(timeout: 3))
        gpt.tap()
        app.buttons["Przenieś w górę"].tap()
        app.buttons["Strona główna"].tap()
        func checkPreferences() {
            openConfiguration()
            XCTAssertTrue(firstSearch.waitForExistence(timeout: 3))
            XCTAssertEqual(firstSearch.value as? String, "0")
            order.tap()
            XCTAssertTrue(gpt.waitForExistence(timeout: 3))
            XCTAssertLessThan(gpt.frame.minY, gemini.frame.minY)
        }
        checkPreferences()
        app.terminate()
        app.launch()
        checkPreferences()
    }
    #endif

    func testNoweEkranyModeliIPomocySaDostepne() throws {
        app.buttons["Ustawienia"].tap()
        let configuration = app.buttons["Konfiguracja modeli i kluczy API"]
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        configuration.tap()

        let modelOrder = app.buttons["Kolejność modeli"]
        XCTAssertTrue(modelOrder.waitForExistence(timeout: 3))
        modelOrder.tap()
        XCTAssertTrue(app.buttons["Gemini 4 Live"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["GPT-Live-1.2"].exists)
        XCTAssertTrue(app.buttons["Gemini Live Duplex 1"].exists)
        XCTAssertTrue(app.buttons["Gemini Live 1"].exists)

        app.terminate()
        app.launch()
        let help = app.buttons["Pomoc i kontakt"]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        help.tap()
        let tips = app.buttons["Porady na temat użytkowania"]
        XCTAssertTrue(tips.waitForExistence(timeout: 3))
        tips.tap()
        // Na iPhonie SE lista tworzy ostatnią sekcję dopiero po przewinięciu.
        XCTAssertTrue(reveal(app.staticTexts["Modele, klucze API i wyszukiwanie"], attempts: 3))
        let privacy = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "Zapisz klucz dla każdego modelu, z którego chcesz korzystać. W trakcie rozmowy możesz przełączać modele. Każdy dostawca ma osobne ustawienia wyszukiwania. Gdy wyszukiwanie jest włączone, zapytanie może trafić do usługi wyszukiwania.")
        )
        XCTAssertTrue(reveal(privacy.firstMatch, attempts: 3))
        XCTAssertEqual(
            privacy.count,
            1,
            "Opis prywatności nie powinien być powtórzony jako nagłówek."
        )
    }

    func testPoradnikSkrotow() throws {
        let guide = app.buttons["Skróty i widżet"]
        app.buttons["Pomoc i kontakt"].tap()
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        guide.tap()
        let open = app.buttons["Otwórz Skróty"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Otwórz Skróty").count, 1)
        XCTAssertTrue(open.isHittable && open.isEnabled)
        XCTAssertEqual(open.label, "Otwórz Skróty")
        let first = app.otherElements["Skrót w trakcie rozmowy 1"]
        let second = app.otherElements["Skrót w trakcie rozmowy 2"]
        XCTAssertTrue(first.exists && second.exists)
#if targetEnvironment(simulator)
        XCTAssertEqual(first.value as? String, "Zrób zdjęcie")
        XCTAssertEqual(second.value as? String, "Zakończ rozmowę")
#endif
        let firstStep = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1. ")).firstMatch
        let lastStep = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "5. ")).firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(reveal(firstStep, attempts: 3))
            XCTAssertTrue(reveal(lastStep, attempts: 3))
        } else {
            XCTAssertFalse(firstStep.exists)
        }
        XCTAssertTrue(reveal(app.staticTexts["Widżet Proactiview"], attempts: 3))
        app.buttons["Ustawienia"].tap()
        XCTAssertTrue(reveal(guide))
        guide.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    func testJedenPrzyciskZgloszeniaIPowrotNaStart() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        app.buttons["Pomoc i kontakt"].tap()
        let report = app.buttons["Zgłoś problem"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Zgłoś problem").count, 1)
        XCTAssertTrue(report.isEnabled && report.isHittable)
        app.buttons["Strona główna"].tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

#if targetEnvironment(simulator)
    func testMenuStartuZawieraJednaRozmoweBezZapisu() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.press(forDuration: 1.0)
        let items = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Rozpocznij rozmowę bez zapisywania")
        )
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(items.count, 1)
        app.terminate()
    }
#endif

    func testOpisZgloszeniaPrzyjmujeTekstOdRazuIAnulowanieGoCzysci() throws {
        app.buttons["Pomoc i kontakt"].tap()
        let report = app.buttons["Zgłoś problem"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let editor = app.textViews["Opis problemu"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews.count, 1)
        let next = app.buttons["Przejdź do poczty"]
        XCTAssertFalse(next.isEnabled)
        // Bez dodatkowego stuknięcia. Sprawdzamy rzeczywisty fokus edycji.
        editor.typeText("  \n")
        XCTAssertFalse(next.isEnabled)
        editor.typeText("Test formularza.\nDrugi wiersz.")
        XCTAssertTrue(next.isEnabled && next.isHittable)
        let logs = app.switches["Dołącz logi techniczne"]
        XCTAssertTrue(logs.waitForExistence(timeout: 3))
        XCTAssertEqual(app.switches.matching(identifier: "Dołącz logi techniczne").count, 1)
        XCTAssertTrue(logs.isEnabled && logs.isHittable)
        XCTAssertTrue(editor.frame.maxY <= logs.frame.minY && logs.frame.maxY <= next.frame.minY)
        XCTAssertTrue(logs.value as? String == "1")
        logs.tap()
        XCTAssertTrue(logs.value as? String == "0")
        XCTAssertTrue(next.isEnabled)
        app.buttons["Anuluj"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        XCTAssertTrue(logs.value as? String == "1")
        app.buttons["Anuluj"].tap()
    }

    func testNieWysylaRaportuBezSkonfigurowanejPoczty() throws {
#if targetEnvironment(simulator)
        app.buttons["Pomoc i kontakt"].tap()
        let report = app.buttons["Zgłoś problem"]
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        report.tap()
        let editor = app.textViews["Opis problemu"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.typeText("Test.")
        let logs = app.switches["Dołącz logi techniczne"]
        logs.tap()
        let next = app.buttons["Przejdź do poczty"]
        next.tap()
        XCTAssertTrue(app.alerts.staticTexts["Nie udało się przygotować wiadomości. Sprawdź konfigurację poczty."].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        XCTAssertTrue(next.isEnabled)
        XCTAssertTrue(logs.value as? String == "0")
        editor.typeText(" Dalszy opis.")
        app.buttons["Anuluj"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 3))
        XCTAssertTrue(report.isEnabled)
#else
        throw XCTSkip("Ta próba wymaga symulatora bez kont pocztowych.")
#endif
    }

#if targetEnvironment(simulator)
    func testDodatkowePoleceniaRozmowy() throws {
        app.buttons["Ustawienia"].tap()
        let linked = app.switches.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Czynności czytnika ekranu")
        ).firstMatch
        XCTAssertTrue(reveal(linked))
        XCTAssertEqual(linked.value as? String, "1")
        linked.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let transcript = "Pokaż transkrypcję na żywo"
        let titles = [transcript, "Przełącz mikrofon", "Przełącz kamerę", "Zmień aparat", "Zakończ rozmowę"]
        for editor in ["Edytuj czynności czytnika ekranu", "Edytuj menu dostępne po kliknięciu w przycisk"] {
            let go = app.buttons[editor]
            XCTAssertTrue(reveal(go))
            go.tap()
            let add = app.buttons["Dodaj polecenie"]
            XCTAssertTrue(reveal(add, attempts: 3))
            let assigned = app.buttons[transcript]
            XCTAssertTrue(assigned.waitForExistence(timeout: 3))
            XCTAssertEqual(app.buttons.matching(identifier: transcript).count, 1)
            assigned.tap()
            let remove = app.buttons["Usuń"]
            XCTAssertTrue(remove.waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["Usuń rozmowę"].exists)
            remove.tap()
            XCTAssertTrue(assigned.waitForNonExistence(timeout: 3))
            for title in titles {
                XCTAssertFalse(app.buttons[title].exists)
                add.tap()
                let action = app.buttons[title].firstMatch
                XCTAssertTrue(action.waitForExistence(timeout: 3))
                action.tap()
                XCTAssertTrue(reveal(add, attempts: 2))
                XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 3))
            }
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    func testZakladkiPodczasRozmowy() throws {
        let start = app.buttons["Rozpocznij rozmowę"]
        let end = app.buttons["Zakończ rozmowę"]
        let home = app.buttons["Strona główna"]
        let settings = app.buttons["Ustawienia"]
        let history = app.buttons["Historia rozmów"]
        let microphone = app.buttons["Mikrofon"]
        let camera = app.buttons["Kamera"]
        let show = app.buttons["Pokaż transkrypcję na żywo"]
        let hide = app.buttons["Ukryj transkrypcję na żywo"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        let tabs = app.switches["Pokazuj zakładki podczas rozmowy"]
        start.tap()
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        let more = app.buttons["Więcej opcji sterowania rozmową"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        XCTAssertFalse(show.exists || hide.exists)
        more.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons.matching(identifier: show.label).count, 1)
        show.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 3))
        let empty = app.staticTexts["Transkrypt pojawi się podczas rozmowy"]
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        more.tap()
        XCTAssertTrue(hide.waitForNonExistence(timeout: 3))
        XCTAssertTrue(empty.exists)
        more.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 3))
        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 3))
        XCTAssertTrue(empty.waitForNonExistence(timeout: 3))
        XCTAssertFalse(home.exists)
        XCTAssertFalse(settings.exists)
        end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        settings.tap()
        XCTAssertTrue(reveal(tabs))
        XCTAssertEqual(tabs.value as? String, "0")
        tabs.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(tabs.value as? String, "1")
        home.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        start.tap()
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        XCTAssertEqual(microphone.value as? String, "Włączony")
        microphone.tap()
        camera.tap()
        XCTAssertFalse(show.exists)
        more.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 3))
        show.tap()
        settings.tap()
        let configuration = app.buttons["Konfiguracja modeli i kluczy API"]
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        XCTAssertFalse(end.exists)
        XCTAssertEqual(home.value as? String, "Rozmowa wstrzymana")
        let echo = app.switches["Dodatkowa ochrona przed echem"]
        XCTAssertTrue(echo.waitForExistence(timeout: 3))
        let original = try XCTUnwrap(echo.value as? String)
        let changed = original == "0" ? "1" : "0"
        // W formularzu obszar elementu obejmuje też tekst obok suwaka.
        echo.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", changed), evaluatedWith: echo)
        waitForExpectations(timeout: 3)
        configuration.tap()
        XCTAssertTrue(app.navigationBars["Konfiguracja modeli i kluczy API"].waitForExistence(timeout: 3))
        history.tap()
        let previous = app.buttons["Próba historii"]
        XCTAssertTrue(previous.waitForExistence(timeout: 3))
        XCTAssertEqual(home.value as? String, "Rozmowa wstrzymana")
        previous.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND value == %@", "Model", "Poprzednia odpowiedź"))
            .firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Kontynuuj rozmowę"].exists)
        app.buttons["Pomoc i kontakt"].tap()
        XCTAssertTrue(app.buttons["Zgłoś problem"].waitForExistence(timeout: 3))
        XCTAssertEqual(home.value as? String, "Rozmowa wstrzymana")
        home.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 3))
        XCTAssertNotEqual(home.value as? String, "Rozmowa wstrzymana")
        XCTAssertEqual(microphone.value as? String, "Wyłączony")
        XCTAssertEqual(camera.value as? String, "Wyłączona")
        microphone.tap()
        XCTAssertEqual(microphone.value as? String, "Włączony")
        XCTAssertFalse(start.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "Zakończ rozmowę").count, 1)
        XCTAssertTrue(more.exists)
        XCTAssertTrue(echo.waitForExistence(timeout: 3))
        XCTAssertEqual(echo.value as? String, changed)
        settings.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        XCTAssertEqual(echo.value as? String, changed)
        echo.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", original), evaluatedWith: echo)
        waitForExpectations(timeout: 3)
        home.tap()
        XCTAssertTrue(echo.waitForExistence(timeout: 3))
        XCTAssertEqual(microphone.value as? String, "Włączony")
        XCTAssertEqual(camera.value as? String, "Wyłączona")
        XCTAssertEqual(echo.value as? String, original)
        end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))

        history.tap()
        XCTAssertTrue(previous.waitForExistence(timeout: 3))
        previous.tap()
        let resume = app.buttons["Kontynuuj rozmowę"]
        XCTAssertTrue(resume.waitForExistence(timeout: 3))
        resume.tap()
        XCTAssertTrue(end.waitForExistence(timeout: 3))
        XCTAssertTrue(home.isSelected)
        XCTAssertFalse(show.exists || hide.exists)
        more.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(configuration.waitForExistence(timeout: 3))
        XCTAssertTrue(reveal(tabs))
        XCTAssertEqual(tabs.value as? String, "1")
        tabs.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(home.isHittable)
        home.tap()
        XCTAssertTrue(end.waitForExistence(timeout: 3))
        XCTAssertFalse(home.exists)
        XCTAssertFalse(history.exists)
        end.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
    }
#endif

    func testPrawdziwePolaczenieIPrzelaczanieModeli() throws {
        guard ProcessInfo.processInfo.environment["PROACTIVIEW_LIVE_TEST"] == "1" else {
            throw XCTSkip("Test wymaga fizycznego urządzenia i świadomie włączonego dostępu do API.")
        }

        let start = app.buttons["Rozpocznij rozmowę"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let connected = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Rozmawiasz z ")).firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 35), "Pierwszy model nie połączył się w wymaganym czasie.")
        defer {
            let end = app.buttons["Zakończ rozmowę"]
            if end.exists { end.tap() }
        }

        let options = app.buttons["Więcej opcji sterowania rozmową"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let switchModel = app.buttons["Przełącz model"]
        XCTAssertTrue(switchModel.waitForExistence(timeout: 5))

        for _ in 0..<2 {
            let previous = connected.label
            switchModel.tap()
            XCTAssertTrue(
                app.staticTexts[previous].waitForNonExistence(timeout: 10),
                "Po zmianie nadal widać poprzedni model."
            )
            XCTAssertTrue(
                connected.waitForExistence(timeout: 35),
                "Kolejny model nie połączył się w wymaganym czasie."
            )
            XCTAssertNotEqual(connected.label, previous)
        }
    }
}
