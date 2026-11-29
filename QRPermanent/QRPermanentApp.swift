import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue

    var body: some Scene {
        WindowGroup {
            let language = AppLanguage.resolve(selectedLanguage, preferredLanguages: Locale.preferredLanguages)
            RootTabView()
                .environment(\.locale, Locale(identifier: language.rawValue))
                .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .modelContainer(for: QRCodeItem.self)
    }
}
