import XCTest

final class PhotoCleanerTests: XCTestCase {
    private func app(_ fixture: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-qrPermanent.uiLanguage", "fr", fixture]
        app.launch()
        return app
    }
    private func open(_ app: XCUIApplication) {
        let tab = app.tabBars.buttons["Nettoyer"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        tab.tap()
        let scan = app.buttons["cleaner-scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 10), app.debugDescription)
        scan.tap()
    }
    private func deck(_ app: XCUIApplication, category: String = "screenshots") {
        let button = app.buttons["cleaner-category-\(category)"]
        XCTAssertTrue(button.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(button.isEnabled)
        button.tap()
        XCTAssertTrue(app.buttons["cleaner-mark"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:app.buttons["cleaner-mark"])], timeout: 10), .completed)
    }
    func testExistingTabsAndCleanerEntry() {
        let app = app("--cleaner-fixture")
        for tab in ["Nouveau Code","Mes Codes","Studio PDF","Nettoyer","Réglages"] {
            XCTAssertTrue(app.tabBars.buttons[tab].waitForExistence(timeout: 10), "missing \(tab): \(app.debugDescription)")
        }
        open(app)
        XCTAssertTrue(app.buttons["cleaner-category-screenshots"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["cleaner-category-screenshots"].value as? String, "3")
        XCTAssertEqual(app.buttons["cleaner-category-duplicates"].value as? String, "1")
        XCTAssertEqual(app.buttons["cleaner-category-videos"].value as? String, "1")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Cleaner dashboard"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testSwipeUndoReviewRemoveAndCancelNoDeletion() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        app.descendants(matching: .any)["cleaner-card"].firstMatch.swipeLeft()
        let selected = app.staticTexts["cleaner-selected-count"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", "1"), object: selected)], timeout: 8), .completed)
        app.buttons["cleaner-undo"].tap()
        XCTAssertTrue(selected.label.hasSuffix("0"))
        let keep = app.buttons["cleaner-keep"]
        keep.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:app.buttons["cleaner-mark"])], timeout: 10), .completed)
        app.buttons["cleaner-mark"].tap()
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.staticTexts["cleaner-review-count"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "Photos iCloud")).firstMatch.exists)
        let remove = app.buttons["cleaner-unmark-qa-shot-2"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8)); remove.tap()
        XCTAssertFalse(app.buttons["cleaner-confirm"].isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Reversible selection"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testDuplicateKeeperAndConfirmedFixtureDeletion() {
        let app = app("--cleaner-fixture")
        open(app); deck(app, category:"duplicates")
        XCTAssertTrue(app.staticTexts["Une copie identique sera conservée"].exists)
        app.buttons["cleaner-mark"].tap()
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-confirm"].waitForExistence(timeout: 10))
        app.buttons["cleaner-confirm"].tap()
        let ok = app.alerts.buttons["OK"]
        XCTAssertTrue(ok.waitForExistence(timeout: 12)); ok.tap()
        XCTAssertEqual(app.buttons["cleaner-category-duplicates"].value as? String, "0")
        XCTAssertEqual(app.buttons["cleaner-category-screenshots"].value as? String, "3")
    }
    func testPermissionDeniedAndNoScanData() {
        let app = app("--cleaner-fixture-denied")
        open(app)
        XCTAssertTrue(app.buttons["cleaner-settings"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["cleaner-category-screenshots"].exists)
    }
    func testLimitedAccessIsExplicit() {
        let app = app("--cleaner-fixture-limited")
        open(app)
        XCTAssertTrue(app.staticTexts["Accès limité aux photos autorisées"].waitForExistence(timeout: 10))
    }
    func testEmptyResultCannotStartDeck() {
        let app = app("--cleaner-fixture-empty")
        open(app)
        XCTAssertTrue(app.staticTexts["Aucun élément à trier"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["cleaner-category-screenshots"].isEnabled)
    }
    func testDeletionFailurePreservesReview() {
        let app = app("--cleaner-fixture-deny-delete")
        open(app); deck(app, category:"videos")
        app.buttons["cleaner-mark"].tap(); app.buttons["cleaner-review"].tap()
        app.buttons["cleaner-confirm"].tap()
        let alert = app.alerts["Suppression non effectuée"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["cleaner-confirm"].exists)
        XCTAssertTrue(app.buttons["cleaner-confirm"].isEnabled)
    }
    func testRealPhotoKitScanUsesAuthorizedSimulatorLibrary() {
        let app = app("--cleaner-real-simulator")
        open(app)
        let duplicate = app.buttons["cleaner-category-duplicates"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertTrue(app.buttons["cleaner-category-screenshots"].exists)
        XCTAssertTrue(app.staticTexts["cleaner-total"].exists)
        let checked = app.staticTexts["cleaner-checked"]
        XCTAssertTrue(checked.exists)
        let scanned = checked.label.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) } ?? 0
        XCTAssertGreaterThanOrEqual(scanned, 3, "The synthetic media must actually be enumerated")
        // The isolated CI simulator has dummy media; no deletion request is made.
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Actual PhotoKit scan"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
}
