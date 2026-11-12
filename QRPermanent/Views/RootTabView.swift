import SwiftUI

struct RootTabView: View {
    var body: some View {
        TabView {
            CreateView()
                .tabItem { Label("Nouveau Code", systemImage: "plus") }

            CodesView()
                .tabItem { Label("Mes Codes", systemImage: "qrcode") }

            AboutView()
                .tabItem { Label("Réglages", systemImage: "gearshape.fill") }
        }
        .tint(.blue)
    }
}
