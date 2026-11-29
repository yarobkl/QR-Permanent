import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--strong-pdf-smoke") {
                Text("Validation PDF").task {
                    await Task.detached { StrongPDFSmoke.run() }.value
                }
            } else {
                RootTabView().modelContainer(for: QRCodeItem.self)
            }
        }
    }
}
