import XCTest

final class LanguageTests: XCTestCase {
    func testManualLanguagePersistsAndSystemModeRestoresIPhoneLanguage() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        openLanguages(app, labels: ["Settings", "Réglages", "Bobongisi", "Ajustes", "الإعدادات"])
        select("system", title: "Follow iPhone", app: app)
        assertTitle("Language", app: app)

        for (code, endonym, title) in [
            ("es", "Español", "Idioma"),
            ("pt-BR", "Português (Brasil)", "Idioma"),
            ("ar", "العربية", "اللغة"),
            ("fr", "Français", "Langue"),
            ("en", "English", "Language"),
            ("ln", "Lingála", "Langue")
        ] {
            select(code, title: endonym, app: app)
            assertTitle(title, app: app)
        }

        app.terminate()
        app.launch()
        openLanguages(app, labels: ["Bobongisi"])
        assertTitle("Langue", app: app)
        let systemRow = app.buttons["settings.language.system"]
        XCTAssertTrue(systemRow.waitForExistence(timeout: 5))
        XCTAssertEqual(systemRow.label, "Landá langue ya iPhone")
        systemRow.tap()
        assertTitle("Language", app: app)
    }

    private func openLanguages(_ app: XCUIApplication, labels: [String]) {
        let tab = app.tabBars.buttons["tab.settings"]
        if tab.waitForExistence(timeout: 3) {
            tab.tap()
        } else if let label = labels.first(where: { app.tabBars.buttons[$0].exists }) {
            app.tabBars.buttons[label].tap()
        } else {
            XCTFail("Could not find Settings tab")
            return
        }

        let button = app.buttons["settings.language"]
        if button.waitForExistence(timeout: 3) {
            button.tap()
        } else {
            let labels = ["Language", "Langue", "Lokótá", "Idioma", "اللغة"]
            guard let label = labels.first(where: { app.staticTexts[$0].exists }) else {
                XCTFail("Could not find the language settings row")
                return
            }
            app.staticTexts[label].tap()
        }
    }

    private func select(_ code: String, title: String, app: XCUIApplication) {
        let candidate = app.buttons["settings.language." + code]
        if candidate.waitForExistence(timeout: 3) { candidate.tap(); return }
        let row = app.buttons[title]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing \(code) language")
        row.tap()
    }

    private func assertTitle(_ title: String, app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), "Expected navigation title \(title)")
    }
}
