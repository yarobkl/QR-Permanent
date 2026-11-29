import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if WalletConsentQA.isEnabled {
                WalletConsentQAFixture()
            } else {
                AppLanguageRoot()
            }
            #else
            AppLanguageRoot()
            #endif
        }
        .modelContainer(for: QRCodeItem.self)
    }
}

// Observing AppStorage in the view hierarchy refreshes the visible app, not merely
// the Scene on its next creation. Keep its identity to preserve drafts/navigation.
private struct AppLanguageRoot: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue

    var body: some View {
        let language = AppLanguage.resolve(selectedLanguage, preferredLanguages: Locale.preferredLanguages)
        RootTabView()
            .environment(\.locale, Locale(identifier: language.rawValue))
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}
