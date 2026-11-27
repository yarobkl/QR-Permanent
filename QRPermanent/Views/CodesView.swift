import SwiftUI
import SwiftData

struct CodesView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \QRCodeItem.createdAt, order: .reverse) private var codes: [QRCodeItem]
    @State private var searchText = ""
    @AppStorage("walletStacked") private var walletStacked = true
    @State private var expandedID: UUID?
    @AppStorage("walletCardFinishes") private var cardFinishes = ""
    @State private var fullScreenCode: QRCodeItem?
    @State private var reversedID: UUID?
    @State private var selectedCode: QRCodeItem?

    private var filteredCodes: [QRCodeItem] {
        guard !searchText.isEmpty else { return codes }
        return codes.filter { $0.title.localizedCaseInsensitiveContains(searchText) || $0.type.shortTitle.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if codes.isEmpty {
                    ContentUnavailableView("Aucun QR Code enregistré", systemImage: "qrcode", description: Text("Créez votre premier code depuis Nouveau Code."))
                } else if filteredCodes.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else if walletStacked {
                    walletStack
                } else {
                    List {
                        if !favoriteCodes.isEmpty { Section("Favoris") { rows(for: favoriteCodes) } }
                        if !regularCodes.isEmpty { Section { rows(for: regularCodes) } }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Mes Codes")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { walletStacked.toggle() } label: {
                    Image(systemName: walletStacked ? "list.bullet" : "wallet.pass")
                }.accessibilityLabel(walletStacked ? "Afficher la liste" : "Afficher le portefeuille")
            } }
            .searchable(text: $searchText, prompt: "Rechercher un code")
            .sheet(item: $selectedCode) { code in QRCodeDetailView(code: code) }
            .fullScreenCover(item: $fullScreenCode) { code in WalletFullScreen(code: code) }
        }
    }

    private var walletStack: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(filteredCodes.count) codes enregistrés")
                    .foregroundStyle(.secondary)
                VStack(spacing: -18) {
                    ForEach(favoriteCodes + regularCodes) { code in
                        let expanded = expandedID == code.id || (expandedID == nil && code.id == (favoriteCodes + regularCodes).last?.id)
                        Button {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                                expandedID = code.id
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Label(code.title, systemImage: code.type.symbolName)
                                        .font(.headline).lineLimit(1)
                                    Spacer()
                                    Text(code.type.shortTitle).font(.caption)
                                        .padding(8).background(.white.opacity(0.18), in: Capsule())
                                }
                                if expanded && reversedID == code.id {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("Informations").font(.headline)
                                        Text(code.title).font(.title2.bold())
                                        Text(code.type.shortTitle)
                                        Text(code.type == .wifi ? "Réseau Wi-Fi — données privées" : code.type == .link ? code.payload : "Carte professionnelle").lineLimit(3)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                } else if expanded {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(code.type.title).font(.caption)
                                            Text(code.title).font(.title2.bold())
                                            Text("QR Permanent").font(.caption)
                                        }
                                        Spacer()
                                        if let data = code.imageData, let image = UIImage(data: data) {
                                            Image(uiImage: image).interpolation(.none)
                                                .resizable().scaledToFit().frame(width: 108, height: 108)
                                                .padding(8).background(.white, in: RoundedRectangle(cornerRadius: 10))
                                        }
                                    }
                                }
                            }
                            .padding(18)
                            .padding(.bottom, expanded ? 4 : 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: finishColors(code), startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
                            .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                        }
                        .buttonStyle(.plain)
                        .rotation3DEffect(.degrees(expanded && reversedID == code.id ? 4 : 0), axis: (x: 0, y: 1, z: 0))
                        .sensoryFeedback(.selection, trigger: expandedID)
                        .contextMenu {
                            Button("Détails", systemImage: "info.circle") { selectedCode = code }
                            Menu("Finition de la carte") {
                                ForEach(["Bleu", "Titane", "Noir mat", "Vert"], id: \.self) { finish in
                                    Button(finish) { setFinish(finish, for: code) }
                                }
                            }
                            Button(code.isFavorite ? "Retirer des favoris" : "Épingler", systemImage: "star") {
                                code.isFavorite.toggle()
                                code.updatedAt = .now
                                try? modelContext.save()
                            }
                        }
                        if expanded {
                            HStack {
                                if let data = code.imageData, let image = UIImage(data: data) {
                                    ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                                        Label("Partager", systemImage: "square.and.arrow.up")
                                    }
                                }
                                Button {
                                    withAnimation(.easeInOut(duration: 0.3)) { reversedID = reversedID == code.id ? nil : code.id }
                                } label: { Label("Verso", systemImage: "rectangle.on.rectangle") }
                                Button { fullScreenCode = code } label: { Label("Plein écran", systemImage: "arrow.up.left.and.arrow.down.right") }
                                    .disabled(code.imageData == nil)
                            }.font(.caption).buttonStyle(.bordered).padding(.vertical, 24)
                        }
                    }
                }
            }.padding(16)
        }.background(Color(uiColor: .systemGroupedBackground))
    }

    private func finishColors(_ code: QRCodeItem) -> [Color] {
        switch finishes[code.id.uuidString] {
        case "Titane": return [.gray, Color(white: 0.35)]
        case "Noir mat": return [Color(white: 0.22), .black]
        case "Vert": return [Color(red: 0.1, green: 0.48, blue: 0.38), Color(red: 0.03, green: 0.2, blue: 0.16)]
        case "Bleu": return [.blue, Color(red: 0.03, green: 0.15, blue: 0.35)]
        default: return code.type == .wifi ? [.blue, Color(red: 0.03, green: 0.15, blue: 0.35)] : [.gray, .black]
        }
    }
    private var finishes: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(cardFinishes.utf8))) ?? [:]
    }
    private func setFinish(_ finish: String, for code: QRCodeItem) {
        var values = finishes
        values[code.id.uuidString] = finish
        if let data = try? JSONEncoder().encode(values), let string = String(data: data, encoding: .utf8) {
            cardFinishes = string
        }
    }
    private var favoriteCodes: [QRCodeItem] { filteredCodes.filter(\.isFavorite) }
    private var regularCodes: [QRCodeItem] { filteredCodes.filter { !$0.isFavorite } }

    @ViewBuilder
    private func rows(for items: [QRCodeItem]) -> some View {
        ForEach(items) { code in
            Button { selectedCode = code } label: { QRCodeRow(code: code) }
                .buttonStyle(.plain)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        code.isFavorite.toggle()
                        code.updatedAt = .now
                        try? modelContext.save()
                    } label: {
                        Label(code.isFavorite ? "Retirer" : "Épingler", systemImage: code.isFavorite ? "star.slash" : "star")
                    }
                    .tint(.yellow)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        modelContext.delete(code)
                        try? modelContext.save()
                    } label: { Label("Supprimer", systemImage: "trash") }
                    if let data = code.imageData, let image = UIImage(data: data) {
                        ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                            Label("Partager", systemImage: "square.and.arrow.up")
                        }
                        .tint(.blue)
                    }
                }
        }
    }
}

private struct QRCodeRow: View {
    let code: QRCodeItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: code.type.symbolName)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.blue)
            .frame(width: 52, height: 52)
            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 5) {
                Text(code.title).font(.headline).foregroundStyle(.primary)
                Text(code.type == .link ? code.payload : (code.type == .wifi ? "Réseau Wi-Fi" : "Carte Pro"))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if code.isFavorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

private struct WalletFullScreen: View {
    let code: QRCodeItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var previousBrightness: CGFloat?
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(code.title).font(.title.bold())
                if let data = code.imageData, let image = UIImage(data: data) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .padding(24).background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel("QR code de " + code.title)
                }
                Text("Présentez ce code au scanner").foregroundStyle(.secondary)
            }.padding(24)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
        }
        .onAppear { brighten() }
        .onDisappear { restore() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { brighten() } else { restore() }
        }
    }
    private func brighten() {
        guard previousBrightness == nil else { return }
        previousBrightness = UIScreen.main.brightness
        UIScreen.main.brightness = 1
    }
    private func restore() {
        if let previousBrightness {
            UIScreen.main.brightness = previousBrightness
            self.previousBrightness = nil
        }
    }
}
