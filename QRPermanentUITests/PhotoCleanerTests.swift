import XCTest

final class PhotoCleanerTests: XCTestCase {
    private func app(_ fixture: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-qrPermanent.uiLanguage", "fr", fixture]
        if fixture == "--cleaner-real-simulator" || fixture == "--cleaner-real-slow" {
            app.launchArguments += ["--cleaner-qa-fresh", "--cleaner-qa-stable-scan"]
        }
        app.launch()
        return app
    }
    private func open(_ app: XCUIApplication) {
        let tab = app.tabBars.buttons["Stockage"]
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
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:app.buttons["cleaner-mark"])], timeout: 35), .completed, app.debugDescription)
    }
    func testPartialCoverageNeverDisplaysFalseZero() {
        let app = self.app("--cleaner-fixture-partial-coverage")
        open(app)
        let exact = app.buttons["cleaner-category-duplicates"]
        let videos = app.buttons["cleaner-category-videos"]
        let similar = app.buttons["cleaner-category-similar"]
        XCTAssertTrue(exact.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(exact.value as? String, "Vérification partielle")
        XCTAssertEqual(videos.value as? String, "Non vérifié")
        XCTAssertEqual(similar.value as? String, "Vérification partielle")
        let resume = app.buttons["cleaner-continue-verification"]
        for _ in 0..<4 where !resume.isHittable { app.swipeUp() }
        XCTAssertTrue(resume.waitForExistence(timeout: 10) && resume.isHittable, app.debugDescription)
    }

    func testExistingTabsAndCleanerEntry() {
        let app = app("--cleaner-fixture")
        for tab in ["Nouveau Code","Mes Codes","Studio PDF","Stockage","Réglages"] {
            XCTAssertTrue(app.tabBars.buttons[tab].waitForExistence(timeout: 10), "missing \(tab): \(app.debugDescription)")
        }
        open(app)
        XCTAssertTrue(app.buttons["cleaner-category-screenshots"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["cleaner-category-screenshots"].value as? String, "3")
        XCTAssertEqual(app.buttons["cleaner-category-duplicates"].value as? String, "1")
        XCTAssertEqual(app.buttons["cleaner-category-videos"].value as? String, "1")
        XCTAssertEqual(app.buttons["cleaner-category-similar"].value as? String, "1")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Cleaner dashboard"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    func testSwipeUndoReviewRemoveAndCancelNoDeletion() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        let card = app.descendants(matching: .any)["cleaner-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThan(card.frame.width, 200, "The whole card must be a swipe target")
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.50)))
        let selected = app.staticTexts["cleaner-selected-count"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", "1"), object: selected)], timeout: 8), .completed)
        app.buttons["cleaner-undo"].tap()
        XCTAssertTrue(selected.label.hasSuffix("0"))
        // Exercise the left swipe (keep) as well as right swipe (mark) above.
        let restored = app.descendants(matching: .any)["cleaner-card"].firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: restored.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.50)))
        let progress = app.staticTexts["cleaner-progress"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label BEGINSWITH %@", "2"), object:progress)], timeout: 10), .completed, app.debugDescription)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:app.buttons["cleaner-mark"])], timeout: 35), .completed, app.debugDescription)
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
        let success = app.staticTexts["cleaner-success-count"]
        XCTAssertTrue(success.waitForExistence(timeout: 12), app.debugDescription)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Native completion"; proof.lifetime = .keepAlways; add(proof)
        app.buttons["cleaner-success-done"].tap()
        XCTAssertEqual(app.buttons["cleaner-category-duplicates"].value as? String, "0")
        XCTAssertEqual(app.buttons["cleaner-category-screenshots"].value as? String, "3")
    }
    func testSharedSelectionAndGalleryScope() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        let mark = app.buttons["cleaner-mark"]
        mark.tap()
        let count = app.staticTexts["cleaner-selected-count"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label ENDSWITH %@", "1"), object:count)], timeout: 10), .completed)
        app.buttons["cleaner-scope-duplicates"].tap()
        XCTAssertTrue(count.label.hasSuffix("1"))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:mark)], timeout: 20), .completed)
        mark.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label ENDSWITH %@", "2"), object:count)], timeout: 10), .completed)
        app.buttons["cleaner-scope-gallery"].tap()
        XCTAssertTrue(count.label.hasSuffix("2"))
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-unmark-qa-shot-1"].exists)
        XCTAssertTrue(app.buttons["cleaner-unmark-qa-duplicate"].exists)
        XCTAssertFalse(app.buttons["cleaner-unmark-qa-keeper"].exists)
        XCTAssertFalse(app.buttons["cleaner-success-done"].exists)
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
    func testScreenshotsCompleteDeckShowsReclaimableSpaceAndKeptCount() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        let mark = app.buttons["cleaner-mark"]
        XCTAssertTrue(mark.isHittable, "Delete action must be immediately visible")
        XCTAssertTrue(app.buttons["cleaner-keep"].isHittable, "Keep action must be immediately visible")
        let initialCard = app.descendants(matching: .any)["cleaner-card"].firstMatch
        XCTAssertTrue(initialCard.exists)
        XCTAssertGreaterThan(initialCard.frame.height, 250, "The photo should dominate the screen")
        let initial = XCTAttachment(screenshot: app.screenshot())
        initial.name = "Screenshot swipe card"; initial.lifetime = .keepAlways; add(initial)
        func swipeRight() {
            let card = app.descendants(matching: .any)["cleaner-card"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 10))
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.50))
                .press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.50)))
        }
        swipeRight()
        let selected = app.staticTexts["cleaner-selected-count"], storage = app.staticTexts["cleaner-selected-bytes"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label ENDSWITH %@", "1"), object:selected)], timeout: 10), .completed)
        XCTAssertTrue(storage.exists); XCTAssertTrue(storage.label.contains("1,8") || storage.label.contains("1.8"), storage.label)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:mark)], timeout: 10), .completed)
        swipeRight()
        let card = app.descendants(matching: .any)["cleaner-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let progress = app.staticTexts["cleaner-progress"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label BEGINSWITH %@", "3"), object:progress)], timeout: 10), .completed)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.50)))
        let kept = app.staticTexts["cleaner-kept-count"]
        XCTAssertTrue(kept.waitForExistence(timeout: 10))
        XCTAssertTrue(kept.label.hasSuffix("1"))
        XCTAssertTrue(selected.label.hasSuffix("2"))
        XCTAssertTrue(storage.label.contains("4,3") || storage.label.contains("4.3"), storage.label)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Screenshot swipe completion"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-unmark-qa-shot-1"].exists)
        XCTAssertTrue(app.buttons["cleaner-unmark-qa-shot-2"].exists)
        XCTAssertFalse(app.buttons["cleaner-unmark-qa-shot-3"].exists)
    }
    func testSimilarPhotosRequireComparisonAndExplicitSelection() {
        let app = app("--cleaner-fixture")
        open(app); deck(app, category:"similar")
        let reference = app.buttons["cleaner-similar-keeper"]
        XCTAssertTrue(reference.exists)
        let warning = "Photos ressemblantes, pas identiques. Comparez avant de choisir."
        XCTAssertTrue(app.staticTexts[warning].exists || reference.label.contains(warning), app.debugDescription)
        XCTAssertTrue(app.buttons["cleaner-mark"].isHittable && app.buttons["cleaner-keep"].isHittable, "Actions must stay visible while comparing")
        XCTAssertFalse(app.buttons["cleaner-review"].isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Similar photos comparison"; screenshot.lifetime = .keepAlways; add(screenshot)
        reference.tap()
        let enlargedTitle = app.navigationBars["Photo suggérée à conserver"]
        XCTAssertTrue(enlargedTitle.waitForExistence(timeout: 10), app.debugDescription)
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "Full-size reference preview"; expanded.lifetime = .keepAlways; add(expanded)
        enlargedTitle.buttons["Fermer"].tap()
        XCTAssertTrue(app.buttons["cleaner-mark"].waitForExistence(timeout: 10))
        app.buttons["cleaner-mark"].tap()
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-unmark-qa-similar"].waitForExistence(timeout: 10))
        app.buttons["cleaner-unmark-qa-similar"].tap()
        XCTAssertFalse(app.buttons["cleaner-confirm"].isEnabled)
    }
    func testMotionShortDragReturnsAndBothDirectionsUndo() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        let card = app.descendants(matching: .any)["cleaner-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let originalFrame = card.frame
        let progress = app.staticTexts["cleaner-progress"]
        let count = app.staticTexts["cleaner-selected-count"]
        let middle = card.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.50))
        middle.press(forDuration: 0.15, thenDragTo: middle.withOffset(CGVector(dx: 25, dy: 0)))
        XCTAssertTrue(progress.label.hasPrefix("1 /"))
        XCTAssertTrue(count.label.hasSuffix("0"))
        XCTAssertEqual(card.frame.midX, originalFrame.midX, accuracy: 5)
        let neutral = XCTAttachment(screenshot: app.screenshot())
        neutral.name = "Card springs back without changing selection"; neutral.lifetime = .keepAlways; add(neutral)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.50)))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label ENDSWITH %@", "1"), object:count)], timeout: 10), .completed)
        app.buttons["cleaner-undo"].tap()
        XCTAssertTrue(count.label.hasSuffix("0"))
        XCTAssertTrue(progress.label.hasPrefix("1 /"))
        let restored = app.descendants(matching: .any)["cleaner-card"].firstMatch
        restored.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.50))
            .press(forDuration: 0.05, thenDragTo: restored.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.50)))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label BEGINSWITH %@", "2"), object:progress)], timeout: 10), .completed)
        XCTAssertTrue(count.label.hasSuffix("0"))
        app.buttons["cleaner-undo"].tap()
        XCTAssertTrue(progress.label.hasPrefix("1 /"))
        XCTAssertTrue(app.buttons["cleaner-mark"].isHittable && app.buttons["cleaner-keep"].isHittable)
    }

    func testRealPhotoKitScanUsesAuthorizedSimulatorLibrary() {
        // Xcode may reinstall the target despite simctl privacy grant. Accept
        // only the native full-access prompt for our isolated synthetic library.
        let allowed = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access", "Allow", "Autoriser l’accès complet", "Autoriser l’accès total", "Autoriser"])
        let monitor = addUIInterruptionMonitor(withDescription: "Synthetic Photos library permission") { alert in
            guard alert.label.contains("Photo") || alert.label.contains("photo") else { return false }
            let button = alert.buttons.matching(allowed).firstMatch
            guard button.exists else { return false }
            button.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = app("--cleaner-real-simulator")
        open(app)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 8) {
            let full = alert.buttons.matching(allowed).firstMatch
            XCTAssertTrue(full.exists, "Unexpected Photos prompt: \(alert.debugDescription)")
            full.tap()
        }
        let duplicate = app.buttons["cleaner-category-duplicates"]
        // Handle a late system alert directly. Do not tap an obsolete
        // app-level Retry while PhotoKit is already processing the permission.
        if !duplicate.waitForExistence(timeout: 60), alert.exists {
            let full = alert.buttons.matching(allowed).firstMatch
            XCTAssertTrue(full.exists, alert.debugDescription)
            full.tap()
        }
        XCTAssertTrue(duplicate.waitForExistence(timeout: 150), app.debugDescription)
        XCTAssertTrue(app.buttons["cleaner-category-screenshots"].exists)
        XCTAssertTrue(app.staticTexts["cleaner-total"].exists)
        let checked = app.staticTexts["cleaner-checked"]
        XCTAssertTrue(checked.exists)
        let scanned = checked.label.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) } ?? 0
        XCTAssertGreaterThanOrEqual(scanned, 6, "The synthetic media must actually be enumerated")
        let similar = app.buttons["cleaner-category-similar"]
        XCTAssertTrue(similar.exists)
        XCTAssertGreaterThanOrEqual(Int(similar.value as? String ?? "0") ?? 0, 1, "Distinct files sharing the same visual scene must be found using Vision")
        let evidence = app.staticTexts["cleaner-real-pair-evidence"]
        XCTAssertTrue(evidence.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(evidence.label, "near-fixture:yes|all-color-gates:yes", "The specific injected visual scene must match, without unrelated color/texture pairs")
        // The isolated CI simulator has dummy media; no deletion request is made.
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Actual PhotoKit scan"; screenshot.lifetime = .keepAlways; add(screenshot)
        deck(app, category:"similar")
        XCTAssertTrue(app.buttons["cleaner-similar-keeper"].exists)
        XCTAssertTrue(app.buttons["cleaner-mark"].isHittable && app.buttons["cleaner-keep"].isHittable)
        let realComparison = XCTAttachment(screenshot: app.screenshot())
        realComparison.name = "Actual PhotoKit visual pair"; realComparison.lifetime = .keepAlways; add(realComparison)
    }
    func testRealScanSurvivesBackgroundAndRelaunch() {
        let allowed = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access", "Allow", "Autoriser l’accès complet", "Autoriser l’accès total", "Autoriser"])
        let monitor = addUIInterruptionMonitor(withDescription: "Synthetic Photos library permission") { alert in
            guard alert.label.contains("Photo") || alert.label.contains("photo") else { return false }
            let full = alert.buttons.matching(allowed).firstMatch
            guard full.exists else { return false }
            full.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = app("--cleaner-real-slow")
        open(app)
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 3) {
            let full = alert.buttons.matching(allowed).firstMatch
            XCTAssertTrue(full.exists, alert.debugDescription)
            full.tap()
        }
        let progress = app.staticTexts["cleaner-scan-progress"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label BEGINSWITH %@", "4 /"), object:progress)], timeout: 60), .completed, app.debugDescription)
        let scanProof = XCTAttachment(screenshot: app.screenshot())
        scanProof.name = "Native scan in progress"; scanProof.lifetime = .keepAlways; add(scanProof)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(progress.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(progress.label.hasPrefix("0 /"), "Background must not clear scan progress")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--cleaner-qa-fresh" }
        app.launch()
        let tab = app.tabBars.buttons["Stockage"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        tab.tap()
        let evidence = app.staticTexts["cleaner-resume-evidence"]
        XCTAssertTrue(evidence.waitForExistence(timeout: 35), app.debugDescription)
        let restored = evidence.label.split(separator: ":").last.flatMap { Int($0) } ?? 0
        XCTAssertGreaterThanOrEqual(restored, 4)
        XCTAssertTrue(app.buttons["cleaner-category-duplicates"].waitForExistence(timeout: 120), app.debugDescription)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Real scan resumed after app termination"; proof.lifetime = .keepAlways; add(proof)
        app.terminate()
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        tab.tap()
        XCTAssertTrue(app.buttons["cleaner-category-duplicates"].waitForExistence(timeout: 60), app.debugDescription)
        XCTAssertTrue(evidence.waitForExistence(timeout: 8))
        XCTAssertTrue(evidence.label.hasPrefix("completed:"), evidence.label)
        XCTAssertFalse(app.buttons["cleaner-scan"].exists)
        XCTAssertFalse(app.staticTexts["cleaner-scan-progress"].exists)
    }

    func testBulkGridMarkClearAndUndo() {
        let app = app("--cleaner-fixture")
        open(app); deck(app)
        app.buttons["cleaner-grid-toggle"].tap()
        let all = app.buttons["cleaner-select-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        all.tap()
        let count = app.staticTexts["cleaner-selected-count"]
        XCTAssertTrue(count.label.hasSuffix("3"), app.debugDescription)
        app.buttons["cleaner-undo"].tap()
        XCTAssertTrue(count.label.hasSuffix("0"))
        app.buttons["cleaner-grid-qa-shot-1"].tap()
        XCTAssertTrue(count.label.hasSuffix("1"))
        all.tap()
        XCTAssertTrue(count.label.hasSuffix("3"))
        app.buttons["cleaner-scope-gallery"].tap()
        XCTAssertFalse(app.buttons["cleaner-grid-qa-keeper"].isEnabled)
        XCTAssertFalse(app.buttons["cleaner-grid-qa-similar-keeper"].isEnabled)
        all.tap()
        XCTAssertTrue(count.label.hasSuffix("6"), app.debugDescription)
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.staticTexts["cleaner-review-count"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["cleaner-confirm"].isEnabled)
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = "Bulk review before native deletion"; proof.lifetime = .keepAlways; add(proof)
        // No real deletion request: current library is a debug fixture.
    }

    func testFixtureDeletionKeepsKnownSubtotalAndUnknownCount() {
        let app = self.app("--cleaner-fixture")
        open(app); deck(app)
        app.buttons["cleaner-grid-toggle"].tap()
        app.buttons["cleaner-select-all"].tap()
        app.buttons["cleaner-review"].tap()
        let reviewSize = app.staticTexts["cleaner-review-size"]
        XCTAssertTrue(reviewSize.waitForExistence(timeout: 10))
        XCTAssertTrue(reviewSize.label.contains("≥"), reviewSize.label)
        XCTAssertTrue(app.staticTexts["cleaner-review-unknown"].exists)
        let before = reviewSize.label
        app.buttons["cleaner-confirm"].tap()
        let after = app.staticTexts["cleaner-success-size"]
        XCTAssertTrue(after.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(before, after.label)
        XCTAssertFalse(after.label.lowercased().contains("inconnue"))
    }

    // Uses the imported synthetic PhotoKit originals, injects only a missing
    // initial estimate, and forces the public resource stream during retry.
    // No real deletion: validates the measured photo size before confirmation.
    func testSmartNativeUnknownPhotoSizeIsMeasuredInReview() {
        continueAfterFailure = false
        let allowed = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access", "Allow", "Autoriser l’accès complet", "Autoriser l’accès total", "Autoriser"])
        let monitor = addUIInterruptionMonitor(withDescription: "Synthetic library permission") { alert in
            guard let full = alert.buttons.matching(allowed).allElementsBoundByIndex.first else { return false }
            full.tap(); return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-qrPermanent.uiLanguage", "fr",
                               "--cleaner-real-simulator", "--cleaner-qa-fresh", "--cleaner-qa-initial-unknown-size",
                               "--cleaner-qa-force-resource-size", "--cleaner-qa-stable-scan"]
        app.launch()
        let tab = app.tabBars.buttons["Stockage"]
        XCTAssertTrue(tab.waitForExistence(timeout: 25), app.debugDescription); tab.tap()
        let smart = app.buttons["cleaner-smart"]
        XCTAssertTrue(smart.waitForExistence(timeout: 15)); smart.tap()
        let scope = app.segmentedControls["smart-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 10)); scope.buttons["Toute la galerie"].tap()
        app.buttons["smart-filter-receipts"].tap()
        app.buttons["smart-scan"].tap()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 5) { let full = alert.buttons.matching(allowed).firstMatch; XCTAssertTrue(full.exists); full.tap() }
        let count = app.staticTexts["smart-result-count"]
        if !count.waitForExistence(timeout: 50) {
            if alert.exists {
                let full = alert.buttons.matching(allowed).firstMatch
                XCTAssertTrue(full.exists); full.tap()
            }
            // The product returns to filters when permission is delayed.
            // Start the same real scan once after authorization.
            let retry = app.buttons["smart-scan"]
            if retry.isHittable { retry.tap() }
        }
        XCTAssertTrue(count.waitForExistence(timeout: 180), app.debugDescription)
        XCTAssertGreaterThan(Int(count.label.split(whereSeparator: { !$0.isNumber }).first ?? "0") ?? 0, 0)
        XCTAssertTrue(app.staticTexts["smart-result-size"].label.lowercased().contains("inconnue"))
        app.buttons["smart-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-select-all"].waitForExistence(timeout: 15))
        app.buttons["cleaner-select-all"].tap()
        app.buttons["cleaner-review"].tap()
        let confirm = app.buttons["cleaner-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 15))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: confirm)], timeout: 60), .completed, app.debugDescription)
        assertPositiveKnownSize(app.staticTexts["cleaner-review-size"])
        XCTAssertFalse(app.staticTexts["cleaner-review-unknown"].exists)
    }

    private func assertPositiveKnownSize(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), file: file, line: line)
        let label = element.label
        XCTAssertFalse(label.lowercased().contains("inconnue"), label, file: file, line: line)
        XCTAssertFalse(label.lowercased().contains("unknown"), label, file: file, line: line)
        XCTAssertFalse(label.contains("≥"), label, file: file, line: line)
        let digits = label.compactMap(\.wholeNumberValue)
        XCTAssertTrue(digits.contains(where: { $0 > 0 }), "Expected a positive measured size; got \(label)", file: file, line: line)
    }
    // Metadata count may be available immediately; wait for the real
    // progressive measurement rather than assuming it completed with discovery.
    private func waitForSmartKnownSize(_ element: XCUIElement, timeout: TimeInterval = 180, file: StaticString = #filePath, line: UInt = #line) {
        let measured = NSPredicate { object, _ in
            guard let element = object as? XCUIElement, element.exists else { return false }
            let label = element.label
            return !label.lowercased().contains("inconnue") && !label.contains("≥")
                && label.compactMap(\.wholeNumberValue).contains(where: { $0 > 0 })
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: measured, object: element)], timeout: timeout), .completed, file: file, line: line)
        assertPositiveKnownSize(element, file: file, line: line)
    }
    func testSmartNativeVideoWeightsAndSemanticFilter() {
        let allowed = NSPredicate(format: "label IN %@", ["Allow Full Access", "Allow Access", "Allow", "Autoriser l’accès complet", "Autoriser l’accès total", "Autoriser"])
        let monitor = addUIInterruptionMonitor(withDescription: "Synthetic library permission") { alert in
            guard let full = alert.buttons.matching(allowed).allElementsBoundByIndex.first else { return false }
            full.tap(); return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = self.app("--cleaner-real-simulator")
        let tab = app.tabBars.buttons["Stockage"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription); tab.tap()
        let smart = app.buttons["cleaner-smart"]
        XCTAssertTrue(smart.waitForExistence(timeout: 15)); smart.tap()
        let scope = app.segmentedControls["smart-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 10), app.debugDescription)
        scope.buttons["Vidéos"].tap()
        app.buttons["smart-scan"].tap()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 5) { let full = alert.buttons.matching(allowed).firstMatch; XCTAssertTrue(full.exists); full.tap() }
        let count = app.staticTexts["smart-result-count"]
        if !count.waitForExistence(timeout: 50), alert.exists { let full = alert.buttons.matching(allowed).firstMatch; XCTAssertTrue(full.exists); full.tap() }
        XCTAssertTrue(count.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertGreaterThan(Int(count.label.split(whereSeparator: { !$0.isNumber }).first ?? "0") ?? 0, 0)
        let size = app.staticTexts["smart-result-size"]
        XCTAssertTrue(app.buttons["smart-review"].isEnabled, "Gallery selection must be available independently of original sizes")
        waitForSmartKnownSize(size)
        let expectedVideoSize = size.label
        let videoProof = XCTAttachment(screenshot: app.screenshot()); videoProof.name = "Native video resource size"; videoProof.lifetime = .keepAlways; add(videoProof)
        app.buttons["smart-review"].tap()
        XCTAssertTrue(app.buttons["cleaner-select-all"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["cleaner-select-all"].tap()
        app.buttons["cleaner-review"].tap()
        XCTAssertTrue(app.staticTexts["cleaner-review-count"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["cleaner-confirm"].isEnabled)
        let reviewSize = app.staticTexts["cleaner-review-size"]
        assertPositiveKnownSize(reviewSize)
        XCTAssertEqual(reviewSize.label, expectedVideoSize, "The selected video size should match the scan total")
        let reviewProof = XCTAttachment(screenshot: app.screenshot()); reviewProof.name = "Native filtered bulk review with size"; reviewProof.lifetime = .keepAlways; add(reviewProof)
        // No real deletion even in the synthetic library during this test.
        app.buttons["Retour"].tap()
        app.buttons["cleaner-select-all"].tap()
        app.buttons["Fermer"].firstMatch.tap()
        XCTAssertTrue(app.buttons["smart-edit-filters"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["smart-edit-filters"].tap()
        XCTAssertTrue(scope.waitForExistence(timeout: 10)); scope.buttons["Toute la galerie"].tap()
        app.buttons["smart-filter-receipts"].tap()
        let scan = app.buttons["smart-scan"]
        XCTAssertTrue(scan.isEnabled); scan.tap()
        let progress = app.staticTexts["smart-result-count"]
        XCTAssertTrue(progress.waitForExistence(timeout: 360), app.debugDescription)
        XCTAssertGreaterThan(Int(progress.label.split(whereSeparator: { !$0.isNumber }).first ?? "0") ?? 0, 0, "The imported real receipt should be recognized by Vision. \(app.debugDescription)")
        waitForSmartKnownSize(app.staticTexts["smart-result-size"])
        let receiptProof = XCTAttachment(screenshot: app.screenshot()); receiptProof.name = "Native semantic receipt result"; receiptProof.lifetime = .keepAlways; add(receiptProof)
    }

}




