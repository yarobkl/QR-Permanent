import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
        .modelContainer(for: QRCodeItem.self)
    }
}
