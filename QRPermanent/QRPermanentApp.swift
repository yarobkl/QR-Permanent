import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    var body: some Scene {
        WindowGroup {
            AppLanguageRoot()
        }
        .modelContainer(for: QRCodeItem.self, inMemory: StoreScreenshotFixture.scene != nil)
    }
}

// Observing AppStorage in the view hierarchy refreshes the visible app, not merely
// the Scene on its next creation. Keep its identity to preserve drafts/navigation.
private struct AppLanguageRoot: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue

    var body: some View {
        let language = AppLanguage.resolve(StoreScreenshotFixture.language ?? selectedLanguage, preferredLanguages: Locale.preferredLanguages)
        RootTabView()
            .environment(\.locale, Locale(identifier: language.rawValue))
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}


// QA-only fixture; this file is confined to the screenshot branch.
enum StoreScreenshotFixture {
    static let scene = ProcessInfo.processInfo.environment["QR_STORE_SHOT"]
    static let language = ProcessInfo.processInfo.environment["QR_STORE_LOCALE"]
    static var isFrench: Bool { language == "fr" }
    static var pdfFixture: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Atelier-Nova.pdf")
    }

    static func mark(_ value: String = "ready") {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("qr-store-screenshot-ready")
        try? (value + "\n").write(to: path, atomically: true, encoding: .utf8)
    }
}
