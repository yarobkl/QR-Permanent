import SwiftUI

struct RootTabView: View {
    var body: some View {
        TabView {
            CreateView()
                .tabItem { Label("Créer", systemImage: "plus.viewfinder") }

            CodesView()
                .tabItem { Label("Mes Codes", systemImage: "qrcode") }

            WalletView()
                .tabItem { Label("Wallet", systemImage: "wallet.pass") }

            AboutView()
                .tabItem { Label("À propos", systemImage: "info.circle") }
        }
    }
}
