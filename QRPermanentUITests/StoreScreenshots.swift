import XCTest

final class StoreScreenshots: XCTestCase {
    func testCapturePDFStudio() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 15))
        studio.tap()
        let library = app.staticTexts["Mes documents"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        capture("01-Studio-PDF")
        let word = app.staticTexts["Word vers PDF"]
        for _ in 0..<4 {
            if word.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(word.isHittable)
        capture("02-Conversion-PDF-Word")
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
