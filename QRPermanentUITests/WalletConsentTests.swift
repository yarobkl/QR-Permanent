import XCTest

final class WalletConsentTests: XCTestCase {
    func testDecliningDoesNotTransferAndConfirmingUsesOneInterceptedPost() {
        let app = XCUIApplication()
        app.launchArguments = ["--wallet-consent-qa", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        app.launch()

        let count = app.staticTexts["wallet.qa.transfers"]
        XCTAssertTrue(count.waitForExistence(timeout: 10), "Expected the hermetic simulator fixture")
        XCTAssertEqual(count.label, "0")

        let add = app.buttons["wallet.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let cancel = app.buttons["Annuler"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Tap must open an in-app consent prompt first")
        XCTAssertEqual(count.label, "0", "Presenting consent must not start the signing POST")
        cancel.tap()

        let none = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "1"), object: count)
        none.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [none], timeout: 1), .completed)
        XCTAssertEqual(count.label, "0")

        add.tap()
        // The real PKAddPassButton carries an identifier; the confirmation action carries only its title.
        let confirm = app.buttons
            .matching(NSPredicate(format: "label == %@ AND identifier != %@", "Ajouter à Apple Wallet", "wallet.add"))
            .firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Missing positive consent action")
        confirm.tap()
        let once = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "1"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [once], timeout: 5), .completed)
        XCTAssertEqual(count.label, "1")
    }
}
