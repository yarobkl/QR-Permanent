import SwiftUI
import SwiftData

struct WalletView: View {
    @Query(sort: \QRCodeItem.updatedAt, order: .reverse) private var codes: [QRCodeItem]
    @State private var selectedCode: QRCodeItem?

    var body: some View {
        NavigationStack {
            Group {
                if codes.isEmpty {
                    ContentUnavailableView("Aucune carte disponible", systemImage: "wallet.pass", description: Text("Enregistrez d’abord un QR Code."))
                } else {
                    List(codes) { code in
                        Button { selectedCode = code } label: { Label(code.title, systemImage: "wallet.pass") }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Mes cartes")
            .sheet(item: $selectedCode) { code in QRCodeDetailView(code: code) }
        }
    }
}
