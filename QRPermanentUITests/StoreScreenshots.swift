import XCTest

final class StoreScreenshots: XCTestCase {
    func testCaptureCreateScreen() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "QR Permanent - Creation"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
