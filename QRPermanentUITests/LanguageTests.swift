import XCTest

final class ExternalPDFSignatureTests: XCTestCase {
    func testOpeningExternalPDFPreloadsBothPagesInSignatureEditor() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-external-pdf-fixture"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Signer un PDF"].waitForExistence(timeout: 20), app.debugDescription)
        let pageIndex = app.buttons["studio-page-index"]
        XCTAssertTrue(pageIndex.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Dessiner une signature"].exists, app.debugDescription)
        pageIndex.tap()
        XCTAssertTrue(app.buttons["studio-page-2"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["studio-page-2"].tap()
        XCTAssertTrue(pageIndex.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2 / 2"), object: pageIndex)], timeout: 10), .completed, app.debugDescription)
    }
}

final class YaroCameraGuidanceTests: XCTestCase {
    func testScanGuidesToFirstFieldThenNext() {
        let app = scanDemo("--qr-yaro-camera-fixture")
        let guide = app.buttons["Me guider"]
        XCTAssertTrue(guide.waitForExistence(timeout: 25), app.debugDescription)
        let scanResult = app.staticTexts["studio-yaro-message"]
        XCTAssertTrue(scanResult.label.contains("2 zone(s) de texte à vérifier"), scanResult.label)
        guide.tap()
        XCTAssertTrue(app.staticTexts["Prénom et nom · Page 1"].waitForExistence(timeout: 10), app.debugDescription)
        let input = app.descendants(matching: .any)["studio-native-field-value"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("Camille")
        let next = app.buttons["studio-yaro-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        XCTAssertTrue(app.staticTexts["Adresse postale · Page 1"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["studio-yaro-skip"].tap()
        XCTAssertTrue(guide.waitForExistence(timeout: 10))
        let copy = app.buttons["studio-pdf-save"]
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        copy.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15))
    }

    func testScanWithNoDetectedFieldsKeepsThePDFAndAllowsManualEntry() {
        let app = scanDemo("--qr-yaro-camera-unknown-fixture")
        let result = app.staticTexts["studio-yaro-message"]
        let missing = NSPredicate(format: "label CONTAINS %@", "Aucune zone de saisie")
        let settled = XCTNSPredicateExpectation(predicate: missing, object: result)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 30), .completed, app.debugDescription)
        app.buttons["studio-yaro-manual"].tap()
        let help = app.staticTexts["Touchez la page à l’endroit où vous voulez l’ajouter."]
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.40)).tap()
        let editor = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        editor.typeText("Note QA")
        let confirm = app.buttons["studio-form-manual-confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        let copy = app.buttons["studio-pdf-save"]
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        copy.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15))
    }

    private func scanDemo(_ fixture: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", fixture]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let scan = app.buttons["studio-camera-scan"]
        XCTAssertTrue(scan.waitForExistence(timeout: 12))
        scan.tap()
        return app
    }
}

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


final class QRDocumentComposerTests: XCTestCase {
    func testLargeQRWalletAndFullScreenPresentation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let networkName = "Demo WiFi"
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "-walletStacked", "YES"]
        app.launch()
        let network = app.textFields["Nom du réseau"]
        XCTAssertTrue(network.waitForExistence(timeout: 12), app.debugDescription)
        if !network.isHittable { app.swipeUp() }
        network.tap()
        network.typeText(networkName)
        let save = app.buttons["Enregistrer le QR Code"]
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let confirmation = app.alerts["QR Code enregistré"].buttons["OK"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 12))
        confirmation.tap()
        app.tabBars.buttons["Mes Codes"].tap()
        let card = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", networkName + ",")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12), app.debugDescription)
        let full = app.buttons["wallet-open-fullscreen"]
        if !full.exists { card.tap() }
        for _ in 0..<3 where !full.isHittable { app.swipeUp() }
        XCTAssertTrue(full.isHittable, app.debugDescription)
        capture("Wallet-carte-QR-agrandi")
        Thread.sleep(forTimeInterval: 2)
        full.tap()
        let qr = app.images["wallet-qr-fullscreen"]
        XCTAssertTrue(qr.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThanOrEqual(qr.frame.width, app.frame.width * 0.76)
        XCTAssertTrue(app.staticTexts["Présentez ce code au scanner"].exists)
        capture("Wallet-QR-plein-ecran")
        Thread.sleep(forTimeInterval: 3)
        app.buttons["Fermer"].tap()
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        capture("Wallet-retour-carte")
    }

    func testSavedWiFiQRSurvivesRelaunchAndDecodesOriginalPayload() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let networkName = "QAPermanent" + String(UUID().uuidString.prefix(8))
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr"]
        app.launch()
        let network = app.textFields["Nom du réseau"]
        XCTAssertTrue(network.waitForExistence(timeout: 10), app.debugDescription)
        if !network.isHittable { app.swipeUp() }
        network.tap()
        network.typeText(networkName)
        let input = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", networkName), object: network)
        XCTAssertEqual(XCTWaiter.wait(for: [input], timeout: 20), .completed,
                       "Network name was incomplete: \(String(describing: network.value))")
        let save = app.buttons["Enregistrer le QR Code"]
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let confirmation = app.alerts["QR Code enregistré"].buttons["OK"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        confirmation.tap()

        app.terminate()
        app.launch()
        let codes = app.tabBars.buttons["Mes Codes"]
        XCTAssertTrue(codes.waitForExistence(timeout: 10))
        codes.tap()
        // The newest card may be collapsed when another card is selected.
        let card = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", networkName + ",")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
        card.tap()
        let detail = app.navigationBars[networkName]
        if !detail.waitForExistence(timeout: 4) { card.tap() }
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        let verify = app.buttons["qr-review-payload"]
        for _ in 0..<4 where !verify.isHittable { app.swipeUp() }
        XCTAssertTrue(verify.isHittable)
        verify.tap()
        XCTAssertTrue(app.staticTexts["Le QR correspond au contenu enregistré."].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "S:" + networkName + ";")).firstMatch.exists)
        capture("QR-enregistre-verifie-apres-relance")
    }

    func testQRScansInExportedCopyOfSecondRotatedPDFPage() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-composer-fixture"]
        app.launch()
        let network = app.textFields["Nom du réseau"]
        XCTAssertTrue(network.waitForExistence(timeout: 10))
        if !network.isHittable { app.swipeUp() }
        network.tap()
        network.typeText("QRFixture")
        app.swipeUp()
        let shortcut = app.buttons["qr-add-to-document"]
        if !shortcut.isHittable { app.swipeUp() }
        XCTAssertTrue(shortcut.waitForExistence(timeout: 10))
        shortcut.tap()

        let pdf = app.buttons["QR fixture.pdf"]
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        capture("01-Sources")
        pdf.tap()
        let next = app.buttons["qr-document-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        capture("02-QR-sur-le-PDF")
        let test = app.buttons["qr-document-test-scan"]
        for _ in 0..<4 where !test.isHittable { app.swipeUp() }
        XCTAssertTrue(test.isHittable)
        test.tap()
        let passed = app.descendants(matching: .any)["qr-document-scan-pass"].firstMatch
        let scanOK = passed.waitForExistence(timeout: 15)
        capture(scanOK ? "03-Scan-verifie" : "03-Scan-non-confirme")
        XCTAssertTrue(scanOK, "QR scan was not confirmed. UI: \(app.debugDescription)")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

final class PDFFormTests: XCTestCase {
    func testCompressionDefaultsToEightyPercentReduction() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-compression-fixture"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let target = app.descendants(matching: .any)["studio-compression-target"].firstMatch
        for _ in 0..<5 {
            if target.exists && target.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 12), app.debugDescription)
        let original = app.descendants(matching: .any)["studio-compression-original"].firstMatch
        XCTAssertTrue(original.exists, app.debugDescription)
        guard let originalBytes = Int(original.value as? String ?? ""),
              let targetBytes = Int(target.value as? String ?? "") else {
            XCTFail("Compression byte counts must be available")
            return
        }
        XCTAssertEqual(targetBytes, max(1, originalBytes / 5))
        let compress = app.buttons["Compresser maintenant"]
        if !compress.isHittable { app.swipeUp() }
        XCTAssertTrue(compress.waitForExistence(timeout: 8))
        compress.tap()
        XCTAssertTrue(app.segmentedControls["qr-compression-compare"].waitForExistence(timeout: 30), app.debugDescription)
    }

    func testYaroDetectsSpanishAndPortugueseAddressAliases() {
        verifyYaroLanguage(code: "es", name: "Español", address: "Dirección postal", imageOnly: false)
        verifyYaroLanguage(code: "pt", name: "Português", address: "Endereço postal", imageOnly: false)
    }

    func testYaroDetectsSpanishAndPortugueseImageOnlyDocuments() {
        verifyYaroLanguage(code: "es", name: "Español", address: nil, imageOnly: true)
        verifyYaroLanguage(code: "pt", name: "Português", address: nil, imageOnly: true)
    }

    func testYaroDocumentLanguageCanBeOverriddenWithoutChangingAppLanguage() {
        let app = launchYaroLanguageForm(code: "es", imageOnly: false)
        let summary = app.staticTexts["studio-yaro-language-summary"]
        let menu = app.buttons["studio-yaro-language"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let portuguese = app.buttons["Português"]
        XCTAssertTrue(portuguese.waitForExistence(timeout: 8))
        portuguese.tap()
        let predicate = NSPredicate(format: "label == %@", "Langue choisie : Português")
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: summary)],
                                     timeout: 15) == .completed)
        XCTAssertTrue(app.buttons["Ajouter du texte manuellement"].exists)
        capture("Langue-du-PDF-choix-manuel")
    }

    private func verifyYaroLanguage(code: String, name: String, address: String?, imageOnly: Bool) {
        let app = launchYaroLanguageForm(code: code, imageOnly: imageOnly)
        defer { app.terminate() }
        let summary = app.staticTexts["studio-yaro-language-summary"]
        let expected = NSPredicate(format: "label CONTAINS %@", name)
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: summary)],
                                     timeout: 25) == .completed, "Expected \(name), observed \(summary.label)")
        if imageOnly {
            XCTAssertTrue(app.staticTexts["studio-yaro-language-ocr"].exists, "Image-only PDF must run Vision OCR")
        }
        if let address {
            let guide = app.buttons["Me guider"]
            XCTAssertTrue(guide.waitForExistence(timeout: 10))
            guide.tap()
            XCTAssertTrue(app.staticTexts["\(address) · Page 1"].waitForExistence(timeout: 10))
        }
        capture("Langue-du-PDF-\(code)-\(imageOnly ? "scan" : "texte")")
    }

    private func launchYaroLanguageForm(code: String, imageOnly: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture",
                               "--qr-yaro-language-fixture=\(code)"]
        if imageOnly { app.launchArguments.append("--qr-yaro-image-fixture") }
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let summary = app.staticTexts["studio-yaro-language-summary"]
        if !summary.waitForExistence(timeout: 12) {
            let toggle = app.buttons["studio-yaro-toggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 8))
            toggle.tap()
        }
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        return app
    }

    func testYaroScansBeforeGuidedFillAndSupportsUndoRedo() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture", "--qr-yaro-regression"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let toggle = app.buttons["studio-yaro-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        let message = app.staticTexts["studio-yaro-message"]
        let guide = app.buttons["Me guider"]
        if !message.waitForExistence(timeout: 12) { toggle.tap() }
        XCTAssertTrue(guide.waitForExistence(timeout: 20), "Guided entry must wait for the full scan")
        XCTAssertTrue(message.label.contains("1 champ(s)"))
        guide.tap()
        let value = app.descendants(matching: .any)["studio-native-field-value"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        value.tap()
        value.typeText("Camille Test")
        app.buttons["Appliquer"].tap()
        let undo = app.buttons["studio-undo-direct"]
        let redo = app.buttons["studio-redo-direct"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertTrue(redo.isEnabled)
        redo.tap()
        let create = app.buttons["studio-pdf-save"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 12))
        capture("Yaro-IA-guided-form-roundtrip")
    }

    func testYaroDetectsStaticTextRegionAndExportsWithoutAlteringOriginalLabel() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture",
                               "--qr-yaro-static-fixture"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let toggle = app.buttons["studio-yaro-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 12))
        let message = app.staticTexts["studio-yaro-message"]
        if !message.waitForExistence(timeout: 15) { toggle.tap() }
        let guide = app.buttons["Me guider"]
        XCTAssertTrue(guide.waitForExistence(timeout: 20), "The static PDF must yield a proposed text region")
        XCTAssertTrue(message.label.contains("1 zone(s) de texte à vérifier"))
        guide.tap()
        let value = app.descendants(matching: .any)["studio-native-field-value"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        value.tap()
        value.typeText("Business Development")
        app.buttons["Appliquer"].tap()
        let undo = app.buttons["studio-undo-direct"]
        let redo = app.buttons["studio-redo-direct"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertTrue(redo.isEnabled)
        redo.tap()
        let create = app.buttons["studio-pdf-save"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 12),
                      "The exported PDF must reopen with the exact added text and the original label intact")
        capture("Yaro-static-field-roundtrip")
    }

    func testYaroDetectedFieldCanBeCorrected() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture", "--qr-yaro-static-fixture"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let menu = app.buttons["studio-form-field-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 30))
        menu.tap()
        let region = app.buttons["studio-form-region-p1r1"]
        XCTAssertTrue(region.waitForExistence(timeout: 8))
        region.tap()
        let input = app.descendants(matching: .any)["studio-native-field-value"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("Commerce")
        app.buttons["Appliquer"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        region.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, "Commerce")
        app.buttons["studio-form-clear-field"].tap()
        input.tap()
        input.typeText("Business Development")
        app.buttons["Appliquer"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        region.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, "Business Development")
        app.navigationBars["Modifier le champ"].buttons["Annuler"].tap()
        let create = app.buttons["studio-pdf-save"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 12))
        let share = app.buttons["studio-reader-share-menu"]
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        share.tap()
        let export = app.buttons["studio-export-images"]
        XCTAssertTrue(export.waitForExistence(timeout: 8))
        export.tap()
        let page = app.buttons["Page-1.jpg"]
        XCTAssertTrue(page.waitForExistence(timeout: 20), app.debugDescription)
        page.tap()
        XCTAssertTrue(app.images["studio-exported-image-preview"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testRemoveSignatureAndImmediatelyEnterText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture", "--qr-pdf-gallery",
                               "--qr-pdf-fixture-verify-manual-tools", "--qr-pdf-fixture-verify-text-only"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let toggle = app.buttons["studio-form-tools-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
        // The quick action has a unique identifier; the segmented option is still the native picker.
        app.buttons["Signature"].firstMatch.tap()
        let use = app.buttons["Utiliser ma signature"]
        XCTAssertTrue(use.waitForExistence(timeout: 10))
        use.tap()
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        let counter = app.buttons["studio-page-index"]
        func count(_ value: String) {
            let predicate = NSPredicate { _, _ in (counter.value as? String ?? "").contains(value) }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: counter)], timeout: 10), .completed, app.debugDescription)
        }
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.66)).tap()
        count("text=0 · ink=1")
        let delete = app.buttons["studio-signature-delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["studio-signature-switch-text"].isHittable)
        capture("Signature-acciones-directes")
        delete.tap()
        count("text=0 · ink=0")
        let hint = app.staticTexts["studio-placement-hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
        XCTAssertTrue(hint.label.contains("ajouter du texte"))
        XCTAssertFalse(delete.exists)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)).tap()
        let input = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.typeText("Camille Test")
        let done = app.buttons["studio-form-manual-done"].firstMatch
        if done.isHittable { done.tap() }
        else { app.buttons["studio-form-manual-confirm"].firstMatch.tap() }
        count("text=1 · ink=0")
        capture("Signature-supprimee-texte-ajoute")
        let save = app.buttons["studio-pdf-save"]
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15), app.debugDescription)
        capture("Signature-supprimee-copie-verifiee")
    }

    func testOnlyThreeManualToolsAndReopenPDFCopy() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture", "--qr-pdf-gallery", "--qr-pdf-fixture-verify-manual-tools"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 10))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["studio-edit-original"].exists)
        fill.tap()
        let toggle = app.buttons["studio-form-tools-toggle"]
        let hint = app.staticTexts["studio-placement-hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(hint.label.contains("ajouter du texte"))
        toggle.tap()
        let text = app.buttons["Texte"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Signature"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Date"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Champs PDF"].exists)
        XCTAssertFalse(app.buttons["studio-form-field-menu"].exists)
        XCTAssertFalse(app.buttons["studio-form-edit-original"].exists)
        XCTAssertFalse(app.buttons["studio-yaro-toggle"].exists)
        capture("11-Trois-outils-manuels")
        toggle.tap()

        let counter = app.buttons["studio-page-index"]
        func checkCount(_ expected: String, _ detail: String) {
            let predicate = NSPredicate { _, _ in (counter.value as? String ?? "").contains(expected) }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: counter)], timeout: 10),
                           .completed, "\(detail), compteur : \(String(describing: counter.value))")
        }

        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)).tap()
        let input = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.typeText("Camille Test")
        let done = app.buttons["studio-form-manual-done"].firstMatch
        if done.isHittable { done.tap() }
        else { app.buttons["studio-form-manual-confirm"].firstMatch.tap() }
        checkCount("text=1 · ink=0", "Le texte doit être placé seul")
        toggle.tap()
        XCTAssertTrue(app.buttons["Date"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Date"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["studio-form-date-picker"].firstMatch.waitForExistence(timeout: 8),
                      "Le sélecteur doit rester accessible en mode Date")
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.53)).tap()
        checkCount("text=2 · ink=0", "La date doit être placée séparément")
        capture("12-Date-sur-le-PDF")

        toggle.tap()
        app.buttons["Signature"].firstMatch.tap()
        let useSignature = app.buttons["Utiliser ma signature"]
        XCTAssertTrue(useSignature.waitForExistence(timeout: 10))
        useSignature.tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
        XCTAssertTrue(hint.label.contains("poser votre signature"))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.66)).tap()
        checkCount("text=2 · ink=1", "La signature doit être placée sans sélectionner une annotation existante")
        capture("13-Signature-sur-le-PDF")

        let create = app.buttons["studio-pdf-save"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let ready = app.navigationBars["PDF modifié"].waitForExistence(timeout: 12)
        capture(ready ? "14-Copie-PDF-verifiee" : "14-Controle-PDF")
        XCTAssertTrue(ready, "The preview opens only after the actual PDF is reopened with the manual text, date, and signature, while preserving the original field. UI: \(app.debugDescription)")
        XCTAssertTrue(app.buttons["studio-reader-fill-sign"].exists)
        XCTAssertFalse(app.buttons["Modifier"].exists)
        XCTAssertFalse(app.buttons["Modifier le PDF"].exists)
        XCTAssertFalse(app.buttons["Réécrire le texte d’une page"].exists)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

final class StudioPDFMultipageTests: XCTestCase {
    func testTwoPageRotatedDocumentSignAndReopen() {
        runMultipageRoundTrip(count: 2, rotatesSecondPage: true)
    }

    func testFivePageDocumentSignAndReopen() {
        runMultipageRoundTrip(count: 5)
    }

    func testTenPageDocumentSignAndReopen() {
        runMultipageRoundTrip(count: 10)
    }

    func testFiftyPageDocumentSignAndReopen() {
        runMultipageRoundTrip(count: 50)
    }

    private func runMultipageRoundTrip(count: Int, rotatesSecondPage: Bool = false) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-qrPermanent.uiLanguage", "fr",
                               "--qr-pdf-form-fixture", "--qr-pdf-gallery", "--qr-pdf-fixture-pages=\(count)",
                               "--qr-pdf-fixture-verify-multipage"]
        if rotatesSecondPage { app.launchArguments.append("--qr-pdf-fixture-rotate") }
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()

        let create = app.buttons["studio-pdf-save"]
        XCTAssertTrue(create.waitForExistence(timeout: 12))
        XCTAssertFalse(create.isEnabled, "An untouched fixture must not be reported as a modified copy")
        let signature = app.buttons["Signature"].firstMatch
        XCTAssertTrue(signature.waitForExistence(timeout: 8))
        signature.tap()
        let useSignature = app.buttons["Utiliser ma signature"]
        XCTAssertTrue(useSignature.waitForExistence(timeout: 8))
        useSignature.tap()
        let hint = app.staticTexts["studio-placement-hint"]
        let armed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            hint.exists && hint.label.contains("poser votre signature")
        }, object: nil)
        guard XCTWaiter.wait(for: [armed], timeout: 10) == .completed else {
            capture("Studio-\(count)-signature-non-active")
            XCTFail("The saved signature must be selected before tapping the PDF")
            return
        }

        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        var pages = [1, 2]
        if count > 2 { pages.append(count) }
        for page in pages {
            if page != 1 { goToPage(page, in: app) }
            assertPageCounter(page, total: count, in: app)
            // Portrait placement follows the proven one-page path; rotated pages are shorter.
            let offsets: [Double] = rotatesSecondPage && page == 2 ? [0.30, 0.23, 0.40, 0.54] : [0.50, 0.42, 0.58, 0.28, 0.68]
            let counter = app.buttons["studio-page-index"]
            for y in offsets {
                canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: y)).tap()
                let ink = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (counter.value as? String ?? "").contains("ink=1")
                }, object: nil)
                if XCTWaiter.wait(for: [ink], timeout: 5) == .completed { break }
            }
            guard (counter.value as? String ?? "").contains("ink=1") else {
                capture("Studio-\(count)-page-\(page)-signature-non-posee")
                XCTFail("A signature must land on page \(page); cursor: \(counter.value as? String ?? "indisponible")")
                return
            }
            XCTAssertTrue(create.isEnabled, "A signature must make the edited copy available")
            capture("Studio-\(count)-page-\(page)-signature")
        }
        create.tap()
        let ready = app.navigationBars["PDF modifié"].waitForExistence(timeout: 16)
        capture(ready ? "Studio-\(count)-copie-reouverte" : "Studio-\(count)-echec-export")
        XCTAssertTrue(ready, "The app must reopen its PDF output and verify the page count, rotations and ink on every target page.")
    }

    private func assertPageCounter(_ page: Int, total: Int, in app: XCUIApplication) {
        let counter = app.descendants(matching: .any)["studio-page-index"].firstMatch
        XCTAssertTrue(counter.waitForExistence(timeout: 8), "Missing current page indicator")
        let predicate = NSPredicate { _, _ in
            return [counter.label, counter.value as? String ?? ""].contains { text in
                let numbers = text.prefix(while: { $0 != "·" }).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                return numbers == [page, total]
            }
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, "Expected page \(page) / \(total)")
    }

    private func goToPage(_ page: Int, in app: XCUIApplication) {
        let index = app.buttons["studio-page-index"]
        XCTAssertTrue(index.waitForExistence(timeout: 8), "Missing page index")
        index.tap()
        let target = app.buttons["studio-page-\(page)"]
        // Lazy page lists may not instantiate distant rows until reached.
        for _ in 0..<18 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable, "Missing or inaccessible page \(page)")
        target.tap()
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

final class StudioOriginalPDFTests: XCTestCase {
    func testGroupedOriginalWordReplacesBothPDFObjects() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let blocks = app.buttons["original-pdf-blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        let oldWord = app.buttons["Demeurant"]
        XCTAssertTrue(oldWord.waitForExistence(timeout: 5))
        oldWord.tap()
        let input = app.descendants(matching: .any)["original-pdf-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, "Demeurant")
        let clear = app.buttons["original-pdf-clear-input"]
        clear.tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: clear)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 8), .completed, "Vider le champ must clear the existing word")
        input.tap()
        let visiblyEmpty = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let value = input.value as? String
            return value == nil || value == "" || value == "Texte"
        }, object: input)
        XCTAssertEqual(XCTWaiter.wait(for: [visiblyEmpty], timeout: 8), .completed,
                       "The native input must still be empty after refocus")
        let replacement = "Residant"
        input.typeText(replacement)
        // The keyboard may still be delivering events when XCUI's first
        // accessibility snapshot arrives. Require the exact final value.
        let entered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", replacement),
            object: input
        )
        let result = XCTWaiter.wait(for: [entered], timeout: 8)
        XCTAssertEqual(result, .completed, "Expected the full typed word, got \(String(describing: input.value))")
        guard result == .completed else { return }
        app.buttons["Valider"].tap()
        XCTAssertTrue(blocks.waitForExistence(timeout: 8))
        blocks.tap()
        XCTAssertTrue(app.buttons["Residant"].waitForExistence(timeout: 8))
        XCTAssertFalse(oldWord.exists)
        XCTAssertFalse(app.buttons["Modifier un fragment"].exists,
                       "The replacement must be one real PDF text object")
        XCTAssertTrue(app.buttons["UNTOUCHED 0123456789"].exists)
        XCTAssertFalse(app.buttons[": ...................."].exists)
        app.navigationBars["Blocs de texte"].buttons["Fermer"].tap()
        app.buttons["original-pdf-options"].tap()
        app.buttons["studio-pdf-save"].tap()
        XCTAssertTrue(app.staticTexts["original-pdf-exported"].waitForExistence(timeout: 10))
    }


    func testReplaceOriginalTextAndCreateVerifiedPDFCopy() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let blocks = app.buttons["original-pdf-blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        let oldBlock = app.buttons["DATE 2026"]
        XCTAssertTrue(oldBlock.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[": ...................."].exists, "Printed writing guides must not be editable text rows")
        oldBlock.tap()
        let clear = app.buttons["original-pdf-clear-input"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let input = app.descendants(matching: .any)["original-pdf-input"].firstMatch
        XCTAssertTrue(input.exists)
        input.tap()
        input.typeText("DATE 2020")
        XCTAssertEqual(input.value as? String, "DATE 2020", "Keyboard must preserve the exact PDF replacement")
        app.buttons["Valider"].tap()
        let editError = app.alerts["Édition PDF"]
        XCTAssertFalse(editError.exists, "The editor rejected the replacement: \(editError.debugDescription)")
        guard !editError.exists else { return }
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        XCTAssertTrue(app.buttons["DATE 2020"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(oldBlock.exists)
        XCTAssertTrue(app.buttons["UNTOUCHED 0123456789"].exists)
        app.navigationBars["Blocs de texte"].buttons["Fermer"].tap()
        let options = app.buttons["original-pdf-options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        app.buttons["studio-pdf-save"].tap()
        XCTAssertTrue(app.staticTexts["original-pdf-exported"].waitForExistence(timeout: 10))
    }

    func testFillPrintedGuideKeepsOriginalLabelAndNeighbor() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-guide-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let blocks = app.buttons["original-pdf-blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        let line = app.buttons["original-pdf-guide-0"]
        XCTAssertTrue(line.waitForExistence(timeout: 6))
        line.tap()
        let input = app.descendants(matching: .any)["original-pdf-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        input.tap()
        input.typeText("Camille")
        app.buttons["Valider"].tap()
        XCTAssertTrue(blocks.waitForExistence(timeout: 6))
        blocks.tap()
        XCTAssertTrue(app.buttons[": Camille"].waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(app.buttons["Prénom"].exists)
        XCTAssertTrue(app.buttons["Voisin"].exists)
        XCTAssertFalse(line.exists)
        app.navigationBars["Blocs de texte"].buttons["Fermer"].tap()
        app.buttons["original-pdf-options"].tap()
        app.buttons["studio-pdf-save"].tap()
        XCTAssertTrue(app.staticTexts["original-pdf-exported"].waitForExistence(timeout: 10))
    }

    func testRejectedEditKeepsDraftAndOriginalPDF() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let blocks = app.buttons["original-pdf-blocks"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        app.buttons["DATE 2026"].tap()
        let clear = app.buttons["original-pdf-clear-input"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let input = app.descendants(matching: .any)["original-pdf-input"].firstMatch
        XCTAssertTrue(input.exists)
        input.tap()
        let overlong = String(repeating: "W", count: 36)
        input.typeText(overlong)
        app.buttons["Valider"].tap()
        let error = app.descendants(matching: .any)["original-pdf-draft-error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, overlong)
        app.buttons["Annuler"].tap()
        XCTAssertTrue(blocks.waitForExistence(timeout: 8))
        blocks.tap()
        XCTAssertTrue(app.buttons["DATE 2026"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["UNTOUCHED 0123456789"].exists)
    }

    func testScanRecognizesTextLocallyWithoutMakingImageEditable() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-scan-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let empty = app.staticTexts["Aucun bloc de texte éditable sur cette page."]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Modifier"].exists)
        app.buttons["OCR local"].tap()
        XCTAssertTrue(app.navigationBars["Reconnaissance locale"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Texte reconnu, non éditable dans l’image du PDF."].exists)
        let recognized = app.staticTexts["original-pdf-recognized-text"]
        XCTAssertTrue(recognized.waitForExistence(timeout: 5))
        XCTAssertTrue(recognized.label.localizedCaseInsensitiveContains("FACTURE SCAN 2026"), recognized.label)
    }

    func testNativeOriginalTextEditOpensSeparatelyFromFillSign() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-original-pdf-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        XCTAssertTrue(app.buttons["studio-fill-sign"].exists)
        let editor = app.buttons["studio-edit-original"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        XCTAssertTrue(app.navigationBars["Modifier le PDF"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["original-pdf-page"].exists)
        XCTAssertTrue(app.buttons["OCR local"].exists)
        XCTAssertFalse(app.buttons["Utiliser ma signature"].exists)
    }
}

// Yaro IA end-to-end flow: scan → detection → chat message → proposals → user approval →
// writing → export → reopened copy verified in-app (exact zones, original bytes unchanged).
// "Engine" tests replace ONLY the model with a fixed label → value table and are labelled
// as such in the UI; "Model" tests use Apple's on-device model with no substitute.
final class YaroParcoursTests: XCTestCase {
    private struct Case {
        let code: String
        let message: String
        let expected: [(label: String, value: String)]
    }

    private static let cases: [String: Case] = [
        "fr": Case(code: "fr", message: "Je m’appelle Alma Démo, j’habite au 12 rue des Lilas",
                   expected: [("Prénom et nom", "Alma Démo"), ("Adresse postale", "12 rue des Lilas")]),
        "en": Case(code: "en", message: "My name is Alma Demo, I live at 12 Lilac Street",
                   expected: [("Full name", "Alma Demo"), ("Address", "12 Lilac Street")]),
        "es": Case(code: "es", message: "Me llamo Alma Demo, vivo en Calle de las Lilas 12",
                   expected: [("Nombre completo", "Alma Demo"), ("Dirección postal", "Calle de las Lilas 12")]),
        "pt": Case(code: "pt", message: "Meu nome é Alma Demo, moro na Rua das Lilases 12",
                   expected: [("Nome completo", "Alma Demo"), ("Endereço postal", "Rua das Lilases 12")])
    ]

    private static let realForm = Case(code: "schirmeck", message: "Je m’appelle Alma Démo, j’habite au 12 rue des Lilas",
                                       expected: [("Prénom", "Alma"), ("Nom", "Démo"), ("Adresse postale", "12 rue des Lilas")])

    // MARK: PDF engine (no model)
    func testEngineRealPublicFormFrench() throws { try runEngine(Self.realForm, fixture: realFormArgument()) }
    func testEngineScanFrench() throws { try runEngine(Self.cases["fr"]!, fixture: "--qr-yaro-chat-fixture=fr") }
    func testEngineScanEnglish() throws { try runEngine(Self.cases["en"]!, fixture: "--qr-yaro-chat-fixture=en") }
    func testEngineScanSpanish() throws { try runEngine(Self.cases["es"]!, fixture: "--qr-yaro-chat-fixture=es") }
    func testEngineScanPortuguese() throws { try runEngine(Self.cases["pt"]!, fixture: "--qr-yaro-chat-fixture=pt") }

    // MARK: Apple on-device model (no substitute)
    func testModelRealPublicFormFrench() throws { try runModel(Self.realForm, fixture: realFormArgument()) }
    func testModelScanFrench() { runModel(Self.cases["fr"]!, fixture: "--qr-yaro-chat-fixture=fr") }
    func testModelScanEnglish() { runModel(Self.cases["en"]!, fixture: "--qr-yaro-chat-fixture=en") }
    func testModelScanSpanish() { runModel(Self.cases["es"]!, fixture: "--qr-yaro-chat-fixture=es") }
    func testModelScanPortuguese() { runModel(Self.cases["pt"]!, fixture: "--qr-yaro-chat-fixture=pt") }

    // MARK: Diagnostic button: plain → structured → PDF, step by step
    func testModelDiagnosticSteps() {
        let app = launch(["--qr-yaro-chat-fixture=fr"])
        waitForDetection(app, count: 2)
        let group = app.buttons["Diagnostic de la bêta"]
        if !group.isHittable { app.swipeUp() }
        XCTAssertTrue(group.waitForExistence(timeout: 8), app.debugDescription)
        group.tap()
        let run = app.buttons["Tester Apple Intelligence"]
        XCTAssertTrue(run.waitForExistence(timeout: 8))
        run.tap()
        let result = app.staticTexts["studio-yaro-diagnostic"]
        let done = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Première étape en échec", "Toutes les étapes ont réussi")
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: done, object: result)], timeout: 150)
        print("[YARO-DIAG-UI]\n\(result.label)")
        capture("Yaro-diagnostic")
        XCTAssertTrue(result.label.contains("3a. Moteur PDF seul (valeurs fixes, sans modèle) : OK"), result.label)
        XCTAssertTrue(result.label.contains("Toutes les étapes ont réussi"), result.label)
    }

    // MARK: When the model fails, the user is not blocked and nothing is presented as an AI result.
    func testModelFailureLeavesManualPaths() throws {
        let c = Self.cases["fr"]!
        let app = launch(["--qr-yaro-chat-fixture=fr"])
        waitForDetection(app, count: 2)
        let input = app.descendants(matching: .any)["studio-yaro-input"].firstMatch
        guard input.waitForExistence(timeout: 10) else {
            throw XCTSkip("Model reported unavailable: chat hidden, guided fill shown instead.")
        }
        send(c.message, app: app)
        let status = app.staticTexts["studio-yaro-message"]
        let apply = app.buttons["studio-yaro-apply"]
        let failed = NSPredicate(format: "label CONTAINS %@", "Aucune valeur n’a été proposée")
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            apply.exists || failed.evaluate(with: status)
        }, object: nil)
        _ = XCTWaiter.wait(for: [ended], timeout: 150)
        if apply.exists { throw XCTSkip("The model answered on this device: fallback not applicable.") }
        print("[YARO-FALLBACK] \(status.label)")
        XCTAssertFalse(status.label.contains("Vérifiez chaque proposition"))
        XCTAssertFalse(app.staticTexts["Proposé par Apple Intelligence · sur l’appareil"].exists)
        capture("Yaro-fallback-message")
        let guide = app.buttons["Me guider"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        guide.tap()
        XCTAssertTrue(app.staticTexts["\(c.expected[0].label) · Page 1"].waitForExistence(timeout: 10),
                      "Guided fill must open the first detected field. UI: \(app.debugDescription)")
        capture("Yaro-fallback-guided")
    }

    // MARK: Flow
    private func realFormArgument() throws -> String {
        guard ProcessInfo.processInfo.environment["YARO_REAL_FORM"] == "1" else {
            throw XCTSkip("Real public form not installed in the app container (set YARO_REAL_FORM=1).")
        }
        return "--qr-yaro-form-file=Schirmeck-QA-Original.pdf"
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-qrPermanent.uiLanguage", "fr",
                               "--qr-pdf-form-fixture", "--qr-yaro-verify"] + extra
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 15))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        return app
    }

    private func waitForDetection(_ app: XCUIApplication, count: Int?) {
        let status = app.staticTexts["studio-yaro-message"]
        if !status.waitForExistence(timeout: 15) { app.buttons["studio-yaro-toggle"].tap() }
        let found = NSPredicate(format: "label CONTAINS %@", "champ(s) :")
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: found, object: status)], timeout: 45) == .completed,
                      "Detection did not finish: \(status.label)")
        if let count { XCTAssertTrue(status.label.contains("\(count) zone(s) de texte à vérifier"), status.label) }
        print("[YARO-DETECTION] \(status.label)")
    }

    private func send(_ message: String, app: XCUIApplication) {
        let input = app.descendants(matching: .any)["studio-yaro-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10), "Chat input missing. UI: \(app.debugDescription)")
        input.tap()
        input.typeText(message)
        let send = app.buttons["studio-yaro-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        send.tap()
    }

    private func runEngine(_ c: Case, fixture: String) throws {
        let stub = c.expected.map { "\($0.label)=\($0.value)" }.joined(separator: ";")
        let app = launch([fixture, "--qr-yaro-engine-stub=\(stub)"])
        flow(app, c, engine: true)
    }

    private func runModel(_ c: Case, fixture: String) {
        let app = launch([fixture])
        flow(app, c, engine: false)
    }

    private func flow(_ app: XCUIApplication, _ c: Case, engine: Bool) {
        let tag = (engine ? "moteur" : "modele") + "-" + c.code
        waitForDetection(app, count: nil)
        capture("\(tag)-1-detection")
        send(c.message, app: app)
        let status = app.staticTexts["studio-yaro-message"]
        let apply = app.buttons["studio-yaro-apply"]
        let ended = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            apply.exists || status.label.contains("Aucune valeur") || status.label.contains("association suffisamment")
        }, object: nil)
        _ = XCTWaiter.wait(for: [ended], timeout: engine ? 20 : 150)
        let chatError = app.staticTexts["studio-yaro-chat-error"]
        print("[YARO-\(tag)] statut : \(status.label)" + (chatError.exists ? " | \(chatError.label)" : ""))
        XCTAssertTrue(apply.exists, "No proposals (\(tag)): \(status.label)")
        let origin = engine ? "Proposition de test (sans Apple Intelligence)" : "Proposé par Apple Intelligence · sur l’appareil"
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", origin)).count, c.expected.count,
                       "Every proposal must show its origin")
        for item in c.expected {
            XCTAssertTrue(app.staticTexts["\(item.label) · Page 1"].exists, "Missing proposal for \(item.label)")
            XCTAssertTrue(app.staticTexts[item.value].exists, "Missing value \(item.value)")
        }
        capture("\(tag)-2-propositions")
        apply.tap()
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10), "The Yaro keyboard still covers the PDF export action.")
        }
        let create = app.buttons["studio-pdf-save"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            create.isHittable && create.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, app.debugDescription)
        capture("\(tag)-3-applique")
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 20),
                      "In-app verification of the reopened copy failed. UI: \(app.debugDescription)")
        capture("\(tag)-4-copie-rouverte")
        print("[YARO-\(tag)] parcours complet OK")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

final class StudioDraftResumeTests: XCTestCase {
    func testResumesUncommittedTextOnSecondPageAfterTermination() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-resume-draft-fixture"]
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        app.buttons["studio-fill-sign"].tap()
        let pageIndex = app.buttons["studio-page-index"]
        XCTAssertTrue(pageIndex.waitForExistence(timeout: 12))
        pageIndex.tap()
        let second = app.buttons["studio-page-2"]
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        second.tap()
        let pageTwo = NSPredicate(format: "value == %@", "2 / 2")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pageTwo, object: pageIndex)], timeout: 10), .completed)
        let hint = app.staticTexts["studio-placement-hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
        XCTAssertTrue(hint.label.contains("ajouter du texte"), "Texte est l’outil par défaut")
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45)).tap()
        let input = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        let expectedText = "Texte avant appel"
        input.typeText(expectedText)
        let textReady = NSPredicate(format: "value == %@", expectedText)
        let typed = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: textReady, object: input)], timeout: 10)
        XCTAssertEqual(typed, .completed, "Text was not present before termination: \(String(describing: input.value))")
        guard typed == .completed else { return }
        app.terminate()
        app.launch()
        app.tabBars.buttons["Studio PDF"].tap()
        let recent = app.buttons.matching(identifier: "studio-resume-draft").firstMatch
        for _ in 0..<4 where !recent.isHittable { app.swipeUp() }
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        recent.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(input.value as? String, expectedText)
        XCTAssertEqual(pageIndex.value as? String, "2 / 2")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Brouillon-texte-repris-page-2"
        attachment.lifetime = .keepAlways
        add(attachment)
        let confirm = app.buttons["studio-form-manual-done"].firstMatch
        if confirm.isHittable { confirm.tap() }
        else { app.buttons["studio-form-manual-confirm"].firstMatch.tap() }
        let copy = app.buttons["studio-pdf-save"]
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        copy.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 10))
    }

    func testSharedPDFOffersTheTwoActionsAndKeepsBothPages() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-external-pdf-fixture", "--qr-external-actions"]
        app.launch()
        let router = app.navigationBars["PDF partagé"]
        XCTAssertTrue(router.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Réduire le poids"].exists)
        app.buttons["Remplir et signer"].tap()
        let pages = app.buttons["studio-page-index"]
        XCTAssertTrue(pages.waitForExistence(timeout: 8))
        XCTAssertEqual(pages.value as? String, "1 / 2")
    }
}



extension PDFFormTests {
    @objc func testCompressionWritesReadableScanAtEightyPercentAndPreservesOriginal() throws {
        let app = launchOutputQA("scan")
        try runOutputCompression(app)
        let proof = try outputProof(app, id: "studio-qa-compression", fields: 11)
        let original = try XCTUnwrap(Int(proof[0]))
        let exported = try XCTUnwrap(Int(proof[1]))
        XCTAssertGreaterThan(original, 1_000_000, "The input must actually be an uncompressed scan")
        XCTAssertGreaterThan(exported, 0)
        XCTAssertLessThanOrEqual(exported, original / 5, "Actual saved bytes must meet the 80% target")
        XCTAssertEqual(proof[2], proof[3], "Source PDF changed on disk")
        XCTAssertEqual(proof[2], proof[4], "The before preview is not the original PDF")
        XCTAssertNotEqual(proof[2], proof[5], "The compression output has the original digest")
        XCTAssertEqual(proof[6], "1", "Export could not be reopened as a one-page PDF")
        XCTAssertEqual(proof[7], "1", "PDF page geometry changed")
        XCTAssertEqual(proof[8], "1", "PDF output lost the readable scan legend")
        let detail = app.staticTexts["studio-qa-compression-detail"]
        XCTAssertFalse(detail.label.contains("n’a pas été atteinte"), detail.label)
        outputSnapshot("compression-scan-reouvert")
        let save = app.buttons["studio-compression-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isHittable && save.isEnabled, app.debugDescription)
        save.tap()
        let alert = app.alerts["Bibliothèque"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["1 document(s) enregistré(s)."].exists, alert.debugDescription)
        alert.buttons["OK"].tap()
        XCTAssertFalse(save.isEnabled, "A second tap must not duplicate the file.")
        outputSnapshot("compression-enregistree-sans-date")
    }

    @objc func testProtectedFormShowsMissedTargetAndRetainsTextWidgetAndAnnotation() throws {
        let app = launchOutputQA("protected")
        try runOutputCompression(app)
        let proof = try outputProof(app, id: "studio-qa-compression", fields: 11)
        let original = try XCTUnwrap(Int(proof[0]))
        let exported = try XCTUnwrap(Int(proof[1]))
        XCTAssertGreaterThan(original, 0)
        XCTAssertEqual(exported, original, "Without flattening, a protected PDF must not be rewritten")
        XCTAssertEqual(proof[2], proof[3], "The imported file changed")
        XCTAssertEqual(proof[2], proof[4], "The before preview does not match the import")
        XCTAssertEqual(proof[2], proof[5], "The protected output differs from the original bytes")
        XCTAssertEqual(proof[6], "1")
        XCTAssertEqual(proof[7], "1")
        XCTAssertEqual(proof[8], "1", "The reopened PDF lost selectable text")
        XCTAssertEqual(proof[9], "Camille QA", "The reopened text widget lost its value")
        XCTAssertEqual(proof[10], "1", "The reopened PDF lost its note annotation")
        let detail = app.staticTexts["studio-qa-compression-detail"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.label.contains("n’a pas été atteinte"), detail.label)
        outputSnapshot("compression-formulaire-protege")
    }

    @objc func testSelectiveCompressionKeepsLinkAndFilledField() throws {
        let app = launchOutputQA("interactive-compression")
        try runOutputCompression(app)
        let proof = try outputProof(app, id: "studio-qa-compression", fields: 12)
        let source = try XCTUnwrap(Int(proof[0]))
        let exported = try XCTUnwrap(Int(proof[1]))
        XCTAssertGreaterThan(source, 1_000_000)
        XCTAssertLessThan(exported, source / 5)
        XCTAssertEqual(proof[2], proof[3], "Source PDF changed")
        XCTAssertEqual(proof[2], proof[4], "Before preview changed")
        XCTAssertEqual(Array(proof[6...11]), ["1", "1", "1", "Camille QA", "1", "1"])
        outputSnapshot("compression-selective-formulaire-lien")
    }

    @objc func testReaderExportsTwoJPEGsIncludingCorrectRotatedCropWithoutChangingSource() throws {
        let app = launchOutputQA("images")
        let share = app.buttons["studio-reader-share-menu"]
        XCTAssertTrue(share.waitForExistence(timeout: 15), app.debugDescription)
        share.tap()
        let export = app.buttons["studio-export-images"]
        XCTAssertTrue(export.waitForExistence(timeout: 10), app.debugDescription)
        export.tap()

        let result = try outputProof(app, id: "studio-qa-images", fields: 15)
        XCTAssertEqual(result[0], result[1], "Exporting images changed the source PDF")
        XCTAssertEqual(result[2], "2")
        XCTAssertEqual(result[3], "Page-1.jpg")
        XCTAssertEqual(result[9], "Page-2.jpg")
        for (start, widthHeightRatio, colors) in [(3, 420.0 / 600.0, "R"), (9, 420.0 / 220.0, "BG")] {
            XCTAssertEqual(result[start + 1], "public.jpeg")
            XCTAssertGreaterThan(try XCTUnwrap(Int(result[start + 2])), 0)
            let width = try XCTUnwrap(Double(result[start + 3]))
            let height = try XCTUnwrap(Double(result[start + 4]))
            XCTAssertGreaterThan(height, 0)
            XCTAssertLessThanOrEqual(max(width, height), 2400)
            XCTAssertEqual(width / height, widthHeightRatio, accuracy: 0.045)
            XCTAssertEqual(result[start + 5], colors,
                           "A missing interior swatch or a red out-of-crop swatch means export lost the crop")
        }

        outputSnapshot("jpeg-deux-fichiers")
        for file in ["Page-1.jpg", "Page-2.jpg"] {
            let item = app.buttons[file]
            XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
            item.tap()
            let preview = app.images["studio-exported-image-preview"]
            XCTAssertTrue(preview.waitForExistence(timeout: 10), "\(file) cannot reopen. \(app.debugDescription)")
            XCTAssertEqual(preview.label, file)
            outputSnapshot(file)
            let close = app.navigationBars[file].buttons["Fermer"]
            XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
            close.tap()
        }
    }

    private func launchOutputQA(_ kind: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-output-qa=\(kind)"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 15), app.debugDescription)
        studio.tap()
        return app
    }

    private func runOutputCompression(_ app: XCUIApplication) throws {
        let original = app.descendants(matching: .any)["studio-compression-original"].firstMatch
        for _ in 0..<6 where !original.isHittable { app.swipeUp() }
        XCTAssertTrue(original.waitForExistence(timeout: 15), app.debugDescription)
        let originalBytes = try XCTUnwrap(Int((original.value as? String) ?? ""))
        let target = app.descendants(matching: .any)["studio-compression-target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        XCTAssertEqual(Int((target.value as? String) ?? ""), originalBytes / 5)
        let compress = app.buttons["Compresser maintenant"]
        for _ in 0..<4 where !compress.isHittable { app.swipeUp() }
        XCTAssertTrue(compress.waitForExistence(timeout: 10), app.debugDescription)
        compress.tap()
        XCTAssertTrue(app.segmentedControls["qr-compression-compare"].waitForExistence(timeout: 120), app.debugDescription)
    }

    private func outputProof(_ app: XCUIApplication, id: String, fields: Int) throws -> [String] {
        let item = app.staticTexts[id]
        XCTAssertTrue(item.waitForExistence(timeout: 90), app.debugDescription)
        let evidence = item.label.components(separatedBy: "|")
        print("[STUDIO-OUTPUT-QA \(id)] \(item.label)")
        return try XCTUnwrap(evidence.count == fields ? evidence : nil, item.label)
    }

    private func outputSnapshot(_ name: String) {
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }
}

// Real UI paths: no date, no signature, persistent local PDF output.
final class StudioDirectSaveTests: XCTestCase {
    private func openFixture(_ flag: String, language: String = "fr") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", language, "--qr-pdf-form-fixture", flag]
        app.launch()
        let studio = app.tabBars.buttons[language == "ln" ? "Esika ya mosala ya PDF" : "Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 15))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 10))
        fill.tap()
        XCTAssertTrue(app.descendants(matching: .any)["studio-form-page"].firstMatch.waitForExistence(timeout: 15))
        return app
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLingalaDocumentSavingUsesPreferredVocabulary() {
        let app = openFixture("--qr-pdf-fixture-verify-no-edits", language: "ln")
        let save = app.buttons["studio-pdf-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(save.label, "Batela fisyé")
        XCTAssertTrue(save.isEnabled && save.isHittable)
        capture("PDF-lingala-batela-fisye")
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF ebongolami"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["studio-saved-document"].firstMatch.exists)
    }

    func testSaveOriginalWithoutDateOrAnyAnnotation() {
        let app = openFixture("--qr-pdf-fixture-verify-no-edits")
        let save = app.buttons["studio-pdf-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled && save.isHittable, app.debugDescription)
        capture("PDF-original-enregistrement-visible")
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["studio-saved-document"].firstMatch.exists)
        capture("PDF-original-enregistre")
    }

    func testSaveTextOnlyAfterValidation() {
        let app = openFixture("--qr-pdf-fixture-verify-text-only")
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)).tap()
        let input = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.typeText("Camille Test")
        let done = app.buttons["studio-form-manual-done"].firstMatch
        if done.isHittable { done.tap() }
        else { app.buttons["studio-form-manual-confirm"].firstMatch.tap() }
        let save = app.buttons["studio-pdf-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled && save.isHittable)
        capture("PDF-texte-seul-sauvegarde-visible")
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["studio-saved-document"].firstMatch.exists)
        capture("PDF-texte-seul-enregistre")
    }

    // Synthetic one-page document, real native PDF annotations and copy/export path.
    func testReeditMoveAndDeleteValidatedText() throws {
        let app = openFixture("--qr-pdf-fixture-verify-text-reedit")
        var canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        var counter = app.buttons["studio-page-index"]
        let input = app.textViews["studio-form-manual-text"]
        let confirm = app.buttons["studio-form-manual-confirm"].firstMatch
        let modify = app.buttons["studio-text-edit"]
        let remove = app.buttons["studio-text-delete"]
        let selection = app.descendants(matching: .any)["studio-text-selection"].firstMatch
        var save = app.buttons["studio-pdf-save"]
        func count(_ n: Int) {
            let check = NSPredicate { _, _ in
                (counter.value as? String ?? "").contains("text=\(n) ·")
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: check, object: counter)], timeout: 12),
                           .completed, app.debugDescription)
        }
        func waitUntilEditorCloses() {
            let gone = NSPredicate(format: "exists == false")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: gone, object: input)], timeout: 8),
                           .completed, app.debugDescription)
        }
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)).tap()
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.typeText("Camille Test")
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        waitUntilEditorCloses()
        count(1)
        XCTAssertTrue(modify.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(selection.waitForExistence(timeout: 10), app.debugDescription)

        // Tap the same validated annotation: select it instead of creating a blank
        // text field or hiding the drag handle behind a keyboard.
        selection.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5)).tap()
        XCTAssertTrue(modify.isHittable && remove.isHittable)
        XCTAssertFalse(input.exists)
        capture("PDF-texte-valide-selection")

        let initialValue = try XCTUnwrap(counter.value as? String)
        let start = selection.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5))
        start.press(forDuration: 0.10, thenDragTo: start.withOffset(CGVector(dx: 44, dy: 68)))
        let moved = NSPredicate { _, _ in
            let current = counter.value as? String ?? ""
            return current.contains("text=1") && current != initialValue
                && !current.hasSuffix("selected=-")
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: counter)], timeout: 10),
                       .completed, "Un glissement doit déplacer le même bloc: \(String(describing: counter.value))")
        capture("PDF-texte-deplace")
        modify.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(input.value as? String, "Camille Test", "Modifier doit retrouver la saisie existante")
        input.typeText(" II")
        XCTAssertEqual(input.value as? String, "Camille Test II")
        confirm.tap()
        waitUntilEditorCloses()
        count(1)
        XCTAssertTrue(selection.waitForExistence(timeout: 10))
        capture("PDF-texte-reedite")
        let movedFrame = selection.frame
        let oldCanvas = canvas.frame
        XCTAssertTrue(oldCanvas.width > 0 && oldCanvas.height > 0)
        // Save with no date or signature. Export checks the actual reopened bytes,
        // exactly one edited text and changed PDF bounds, preserved source content.
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15), app.debugDescription)
        let reopen = app.buttons["studio-reader-fill-sign"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 8))
        reopen.tap()
        XCTAssertTrue(app.navigationBars["Remplir et signer"].waitForExistence(timeout: 12))
        // SwiftUI retains the earlier editor beneath the preview. Resolve
        // controls on the newest full-screen editor, not duplicate IDs behind it.
        let counters = app.buttons.matching(identifier: "studio-page-index").allElementsBoundByIndex
        counter = try XCTUnwrap(counters.last)
        canvas = try XCTUnwrap(app.descendants(matching: .any).matching(identifier: "studio-form-page").allElementsBoundByIndex.last)
        save = try XCTUnwrap(app.buttons.matching(identifier: "studio-pdf-save").allElementsBoundByIndex.last)
        count(1)
        XCTAssertTrue((counter.value as? String ?? "").hasSuffix("selected=-"), "The reopened editor starts with no selection")
        func reopenedSelected() -> Bool {
            let value = counter.value as? String ?? ""
            return value.contains("text=1 ·") && !value.hasSuffix("selected=-")
        }

        // Re-select the persisted annotation on the reopened PDF. Its canvas
        // may be taller without the contextual toolbar, so account for layout.
        let newCanvas = canvas.frame
        XCTAssertTrue(newCanvas.width > 0 && newCanvas.height > 0)
        let x = (movedFrame.minX + movedFrame.width * 0.18 - oldCanvas.minX) / oldCanvas.width
        let y = (movedFrame.midY - oldCanvas.minY) / oldCanvas.height
        for offset in [CGFloat(0), -0.035, 0.035, -0.075, 0.075, -0.12, 0.12] {
            if reopenedSelected() { break }
            let point = canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: min(0.95, max(0.05, y + offset))))
            point.tap()
            if reopenedSelected() { break }
            if input.exists {
                let cancel = app.buttons["studio-form-manual-cancel"].firstMatch
                if cancel.isHittable { cancel.tap() }
                else { app.buttons["Annuler"].firstMatch.tap() }
                waitUntilEditorCloses()
            }
        }
        XCTAssertTrue(reopenedSelected(), "Le bloc natif dans la copie rouverte doit rester sélectionnable")
        let reopenedModify = try XCTUnwrap(app.buttons.matching(identifier: "studio-text-edit").allElementsBoundByIndex.last)
        XCTAssertTrue(reopenedModify.isHittable)
        reopenedModify.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, "Camille Test II", "La copie doit conserver le texte modifié")
        let cancel = app.buttons["studio-form-manual-cancel"].firstMatch
        if cancel.isHittable { cancel.tap() } else { app.buttons["Annuler"].firstMatch.tap() }
        waitUntilEditorCloses()
        let reopenedRemove = try XCTUnwrap(app.buttons.matching(identifier: "studio-text-delete").allElementsBoundByIndex.last)
        XCTAssertTrue(reopenedRemove.waitForExistence(timeout: 8) && reopenedRemove.isHittable)
        reopenedRemove.tap()
        count(0)
        capture("PDF-texte-supprime-apres-reouverture")
        XCTAssertTrue(save.isHittable)
        save.tap()
        // The second output check compares the actual previous PDF with a new
        // copy that no longer contains that annotation.
        let secondPreview = NSPredicate { _, _ in
            app.navigationBars.matching(identifier: "PDF modifié").allElementsBoundByIndex.last?.isHittable == true && !save.isHittable
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: secondPreview, object: app)], timeout: 15),
                       .completed, app.debugDescription)
        capture("PDF-copie-reeditee-enregistree")
    }

    func testSaveWhileTypingCommitsTextBeforeWriting() {
        let app = openFixture("--qr-pdf-fixture-verify-text-only")
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.24)).tap()
        let input = app.textViews["studio-form-manual-text"]
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.typeText("Camille Test")
        let save = app.buttons["studio-pdf-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled && save.isHittable, app.debugDescription)
        capture("PDF-enregistrer-pendant-saisie")
        save.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["studio-saved-document"].firstMatch.exists)
        capture("PDF-texte-saisi-puis-sauve")
    }
}

// Simulator-only authentication fixture validates actual library UI boundaries.
// Real Face ID and passcode are deliberately left for the physical iPhone test.
final class StudioLibraryProtectionTests: XCTestCase {
    private func openLibrary(_ flag: String, locked: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr",
                               "-qrPermanent.libraryLockEnabled", locked ? "YES" : "NO", flag]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 15))
        studio.tap()
        let library = app.buttons["studio-library-open"]
        for _ in 0..<8 where !library.isHittable { app.swipeUp() }
        XCTAssertTrue(library.isHittable, app.debugDescription)
        library.tap()
        XCTAssertTrue(app.navigationBars["Mes documents"].waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }

    func testLockedLibraryHidesContentAndDeniedAuthStaysLocked() {
        let app = openLibrary("--qr-library-auth-deny")
        let unlock = app.buttons["studio-library-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(unlock.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["Importer"].exists)
        XCTAssertFalse(app.buttons["studio-library-toggle-lock"].exists)
        capture("Mes documents verrouilles")
        unlock.tap()
        XCTAssertTrue(app.staticTexts["Authentification non effectuée. Réessayez si nécessaire."].waitForExistence(timeout: 10))
        XCTAssertTrue(unlock.isHittable)
        XCTAssertFalse(app.buttons["Importer"].exists)
        capture("Authentification refusee aucun fichier visible")
    }

    func testSuccessfulAuthOpensLibraryManualLockAndBackgroundRelock() {
        let app = openLibrary("--qr-library-auth-allow")
        let unlock = app.buttons["studio-library-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(unlock.isHittable, app.debugDescription)
        unlock.tap()
        XCTAssertTrue(app.buttons["Importer"].waitForExistence(timeout: 20), app.debugDescription)
        let lock = app.buttons["studio-library-lock-now"]
        XCTAssertTrue(lock.isHittable)
        capture("Mes documents deverrouilles")
        lock.tap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Importer"].exists)
        unlock.tap()
        XCTAssertTrue(app.buttons["Importer"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(unlock.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Importer"].exists)
        capture("Verrouillage automatique retour application")
    }

    func testOptionDisabledDoesNotBlockNormalLibrary() {
        let app = openLibrary("--qr-library-auth-deny", locked: false)
        XCTAssertTrue(app.buttons["Importer"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["studio-library-unlock"].exists)
        let enable = app.buttons["studio-library-toggle-lock"]
        XCTAssertTrue(enable.isHittable)
        enable.tap()
        XCTAssertTrue(app.staticTexts["Authentification non effectuée. Réessayez si nécessaire."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Importer"].exists)
        capture("Activation refusee verrou reste desactive")
    }
}


final class SettingsTests: XCTestCase {
    private func launchSettings() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr"]
        app.launch()
        let tab = app.tabBars.buttons["Réglages"]
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        tab.tap()
        XCTAssertTrue(app.navigationBars["Réglages"].waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    private func row(_ app: XCUIApplication, _ key: String) -> XCUIElement {
        let element = app.descendants(matching: .any)[key].firstMatch
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 8), "Missing \(key): \(app.debugDescription)")
        XCTAssertTrue(element.isHittable, "Not tappable: \(key)")
        return element
    }

    func testSettingsCloudAndPhotoPermissionsNavigation() {
        let app = launchSettings()
        row(app, "settings.icloud").tap()
        XCTAssertTrue(app.navigationBars["Sauvegarde iCloud"].waitForExistence(timeout: 8))
        // An unsigned simulator must not pretend to have a verified sync.
        let status = app.staticTexts["settings.icloud.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(status.label, "État iCloud non vérifiable")
        XCTAssertTrue(app.buttons["settings.icloud.system"].isEnabled)
        XCTAssertTrue(app.staticTexts["settings.icloud.localcount"].exists)
        app.buttons["settings.icloud.refresh"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        app.navigationBars["Sauvegarde iCloud"].buttons.firstMatch.tap()
        row(app, "settings.photos").tap()
        XCTAssertTrue(app.navigationBars["Accès aux photos"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["settings.photos.status"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["settings.photos.system"].isEnabled)
    }

    func testSettingsContactAndActualVersion() {
        let app = launchSettings()
        row(app, "settings.contact").tap()
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 8))
        let email = app.staticTexts["settings.contact.address"]
        XCTAssertTrue(email.waitForExistence(timeout: 8))
        XCTAssertEqual(email.label, "contact@yaroconsulting.fr")
        XCTAssertTrue(app.buttons["settings.contact.mail"].isEnabled)
        XCTAssertTrue(app.buttons["settings.contact.site"].isEnabled)
        app.buttons["settings.contact.copy"].tap()
        XCTAssertTrue(app.buttons["settings.contact.copy"].label.contains("Adresse copiée"))
        app.navigationBars["Contact"].buttons.firstMatch.tap()
        XCTAssertTrue(row(app, "settings.review").isEnabled)
        XCTAssertTrue(row(app, "settings.otherapps").isEnabled)
        let version = row(app, "settings.version")
        XCTAssertTrue(version.label.contains("2.2 ("), version.label)
        XCTAssertFalse(version.label.contains("1.0"))
        XCTAssertFalse(app.descendants(matching: .any)["settings.widget.future"].exists)
    }

    func testSettingsPrivacyInformationOpens() {
        let app = launchSettings()
        row(app, "settings.privacy").tap()
        XCTAssertTrue(app.navigationBars["Confidentialité"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Vos QR codes sont enregistrés sur l’iPhone. La synchronisation iCloud dépend des réglages de votre compte Apple."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["settings.privacy.policy"].exists)
    }
    func testReviewRequestedExactlyOnceAfterFiveOpenings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let args = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "--qr-review-qa"]
        app.launchArguments = args + ["--qr-review-qa-reset"]
        app.launch()
        let status = app.staticTexts["review-policy-evidence"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label == %@", "openings:1|requested:false"), object:status)], timeout: 10), .completed)
        for count in 2...6 {
            app.terminate()
            app.launchArguments = args
            app.launch()
            let expected = "openings:\(min(count,5))|requested:\(count >= 5)"
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label == %@", expected), object:status)], timeout: 15), .completed, app.debugDescription)
        }
    }

}
