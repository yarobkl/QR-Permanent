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


final class QRDocumentComposerTests: XCTestCase {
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
    func testYaroChatFrenchScan() {
        runRealModelChat("fr", name: "Prénom et nom", address: "Adresse postale",
                         message: "Mon prénom et nom sont Alma Demo. Mon adresse postale est 12 rue Exemple.")
    }
    func testYaroChatEnglishScan() {
        runRealModelChat("en", name: "Full name", address: "Address",
                         message: "My full name is Alma Demo. My address is 12 Example Road.")
    }
    func testYaroChatSpanishScan() {
        runRealModelChat("es", name: "Nombre completo", address: "Dirección postal",
                         message: "Mi nombre completo es Alma Demo. Mi dirección postal es 12 Calle Ejemplo.")
    }
    func testYaroChatPortugueseScan() {
        runRealModelChat("pt", name: "Nome completo", address: "Endereço postal",
                         message: "Meu nome completo é Alma Demo. Meu endereço postal é 12 Rua Exemplo.")
    }

    private func runRealModelChat(_ code: String, name: String, address: String, message: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture",
                               "--qr-yaro-chat-fixture=\(code)"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 12))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 12))
        fill.tap()
        let summary = app.staticTexts["studio-yaro-language-summary"]
        if !summary.waitForExistence(timeout: 12) { app.buttons["studio-yaro-toggle"].tap() }
        XCTAssertTrue(summary.waitForExistence(timeout: 12))
        let status = app.staticTexts["studio-yaro-message"]
        let two = NSPredicate(format: "label CONTAINS %@", "2 zone(s) de texte à vérifier")
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: two, object: status)],
                                     timeout: 35) == .completed, "Vision did not find both empty scan fields (\(code)): \(status.label)")
        XCTAssertTrue(app.staticTexts["studio-yaro-language-ocr"].exists)
        capture("Yaro-\(code)-scan-et-zones")
        let input = app.descendants(matching: .any)["studio-yaro-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10),
                      "Apple Foundation Models unavailable in this simulator for \(code). No mocked or guided substitution. UI: \(app.debugDescription)")
        print("[YARO-CHAT-REAL] \(code) Vision found two zones and actual Foundation Models chat is enabled.")
        input.tap()
        input.typeText(message)
        let send = app.buttons["studio-yaro-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 12))
        send.tap()
        let apply = app.buttons["studio-yaro-apply"]
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let value = status.label
            return apply.exists || (value.contains("[YARO-MODEL-DIAG]") && !value.contains("plain: pending"))
        }, object: nil)
        _ = XCTWaiter.wait(for: [resolved], timeout: 125)
        print("[YARO-CHAT-REAL-STATUS] \(status.label)")
        XCTAssertTrue(apply.exists, "No real Apple Intelligence proposals for \(code): \(status.label)")
        XCTAssertTrue(app.staticTexts["\(name) · Page 1"].exists)
        XCTAssertTrue(app.staticTexts["\(address) · Page 1"].exists)
        capture("Yaro-\(code)-propositions")
        apply.tap()
        let create = app.buttons["Créer une copie"]
        XCTAssertTrue(create.waitForExistence(timeout: 12))
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 18),
                      "Exact model values must reopen in the two matching fields; signature and source stay intact. UI: \(app.debugDescription)")
        capture("Yaro-\(code)-PDF-reouvert")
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
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture"]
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
        let create = app.buttons["Créer une copie"]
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
        let create = app.buttons["Créer une copie"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        create.tap()
        XCTAssertTrue(app.navigationBars["PDF modifié"].waitForExistence(timeout: 12),
                      "The exported PDF must reopen with the exact added text and the original label intact")
        capture("Yaro-static-field-roundtrip")
    }

    func testFillSignDateAndReopenPDFCopy() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
                               "-qrPermanent.uiLanguage", "fr", "--qr-pdf-form-fixture", "--qr-pdf-gallery"]
        app.launch()
        let studio = app.tabBars.buttons["Studio PDF"]
        XCTAssertTrue(studio.waitForExistence(timeout: 10))
        studio.tap()
        let fill = app.buttons["studio-fill-sign"]
        XCTAssertTrue(fill.waitForExistence(timeout: 10))
        fill.tap()
        let fields = app.buttons["studio-form-field-menu"]
        XCTAssertTrue(fields.waitForExistence(timeout: 10))
        fields.tap()
        let field = app.buttons["Nom de démonstration"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        let value = app.descendants(matching: .any)["studio-native-field-value"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        value.tap()
        value.typeText("Camille Test")
        capture("11-Saisie-formulaire")
        app.buttons["Appliquer"].tap()

        app.buttons["Date"].firstMatch.tap()
        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.47, dy: 0.58)).tap()
        capture("12-Date-sur-le-PDF")

        app.buttons["Signature"].firstMatch.tap()
        let useSignature = app.buttons["Utiliser ma signature"]
        XCTAssertTrue(useSignature.waitForExistence(timeout: 10))
        useSignature.tap()
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: 0.68)).tap()
        capture("13-Signature-sur-le-PDF")

        let create = app.buttons["Créer une copie"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let ready = app.navigationBars["PDF modifié"].waitForExistence(timeout: 12)
        capture(ready ? "14-Copie-PDF-verifiee" : "14-Controle-PDF")
        XCTAssertTrue(ready, "The preview opens only after the actual PDF is reopened with the field, date and signature. UI: \(app.debugDescription)")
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

        let create = app.buttons["Créer une copie"]
        XCTAssertTrue(create.waitForExistence(timeout: 12))
        XCTAssertFalse(create.isEnabled, "An untouched fixture must not be reported as a modified copy")
        let signature = app.buttons["Signature"].firstMatch
        XCTAssertTrue(signature.waitForExistence(timeout: 8))
        signature.tap()
        let useSignature = app.buttons["Utiliser ma signature"]
        XCTAssertTrue(useSignature.waitForExistence(timeout: 8))
        useSignature.tap()

        let canvas = app.descendants(matching: .any)["studio-form-page"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        var pages = [1, 2]
        if count > 2 { pages.append(count) }
        for page in pages {
            if page != 1 { goToPage(page, in: app) }
            assertPageCounter(page, total: count, in: app)
            // Portrait placement follows the proven one-page path; rotated pages are shorter.
            let offsets: [Double] = rotatesSecondPage && page == 2 ? [0.30, 0.23, 0.40, 0.54] : [0.68, 0.58, 0.42, 0.28]
            let counter = app.buttons["studio-page-index"]
            for y in offsets {
                canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.66, dy: y)).tap()
                let ink = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    (counter.value as? String ?? "").contains("ink=1")
                }, object: nil)
                if XCTWaiter.wait(for: [ink], timeout: 2) == .completed { break }
            }
            XCTAssertTrue((counter.value as? String ?? "").contains("ink=1"), "A signature must land on page \(page)")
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
        oldBlock.tap()
        let clear = app.buttons["original-pdf-clear-input"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let input = app.descendants(matching: .any)["original-pdf-input"].firstMatch
        XCTAssertTrue(input.exists)
        input.tap()
        input.typeText("DATE 2020")
        app.buttons["Valider"].tap()
        let editError = app.alerts["Édition PDF"]
        XCTAssertFalse(editError.exists, "The editor rejected the replacement: \(editError.debugDescription)")
        guard !editError.exists else { return }
        XCTAssertTrue(blocks.waitForExistence(timeout: 10))
        blocks.tap()
        XCTAssertTrue(app.buttons["DATE 2020"].waitForExistence(timeout: 5))
        XCTAssertFalse(oldBlock.exists)
        XCTAssertTrue(app.buttons["UNTOUCHED 0123456789"].exists)
        app.navigationBars["Blocs de texte"].buttons["Fermer"].tap()
        let options = app.buttons["original-pdf-options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        app.buttons["Créer une copie"].tap()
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
