import SwiftUI
import SwiftData

@main
struct QRPermanentApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--compression-smoke") {
                Text("Validation PDF")
                    .task { await Task.detached { PDFCompressionSmoke.run() }.value }
            } else {
                RootTabView()
                    .modelContainer(for: QRCodeItem.self)
            }
        }
    }
}
