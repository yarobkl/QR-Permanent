
final class StudioRelease24Smoke: XCTestCase {
    func testSyntheticLocalPDFToDocxAndInkExport() {
        let app = XCUIApplication()
        app.launchArguments = ["--qa-pdf24-release"]
        app.launch()
        let result = app.staticTexts["qa.pdf24.docx"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "DOCX READY"), object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, result.label)
        XCTAssertTrue(app.staticTexts["QA ink export"].waitForExistence(timeout: 5))
    }
}
