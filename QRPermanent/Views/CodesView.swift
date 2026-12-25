import SwiftUI
import SwiftData

struct CodesView: View {
    @Environment(\.locale) private var locale
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \QRCodeItem.createdAt, order: .reverse) private var codes: [QRCodeItem]
    @State private var searchText = ""
    @AppStorage("walletStacked") private var walletStacked = true
    @State private var expandedID: UUID?
    @AppStorage("walletCardFinishes") private var cardFinishes = ""
    @AppStorage("walletCardSymbols") private var cardSymbols = ""
    @State private var customizingCode: QRCodeItem?
    @State private var fullScreenCode: QRCodeItem?
    @State private var reversedID: UUID?
    @State private var renamingCode: QRCodeItem?
    @State private var selectedCode: QRCodeItem?

    private var filteredCodes: [QRCodeItem] {
        guard !searchText.isEmpty else { return codes }
        return codes.filter { $0.title.localizedCaseInsensitiveContains(searchText) || AppLanguage.text($0.type.shortTitleKey, locale: locale).localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if codes.isEmpty {
                    ContentUnavailableView("Aucun QR Code enregistré", systemImage: "qrcode", description: Text("Créez votre premier code depuis Nouveau Code."))
                } else if filteredCodes.isEmpty {
                    ContentUnavailableView("Aucun résultat", systemImage: "magnifyingglass", description: Text("Essaie un autre terme de recherche."))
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
            .navigationTitle(Text(verbatim: AppLanguage.text("Mes Codes", locale: locale)))
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { walletStacked.toggle() } label: {
                    Image(systemName: walletStacked ? "list.bullet" : "wallet.pass")
                }.accessibilityLabel(Text(LocalizedStringKey(walletStacked ? "Afficher la liste" : "Afficher le portefeuille")))
            } }
            .searchable(text: $searchText, prompt: "Rechercher un code")
            .sheet(item: $renamingCode) { QRRenameSheet(code: $0) }
            .sheet(item: $selectedCode) { code in QRCodeDetailView(code: code) }
            .sheet(item: $customizingCode) { code in
                WalletCustomizationView(
                    title: code.title,
                    initialFinish: finishes[code.id.uuidString] ?? (code.type == .wifi ? "Bleu" : "Titane"),
                    initialSymbol: symbols[code.id.uuidString] ?? "",
                    defaultSymbol: code.type.symbolName
                ) { finish, symbol in
                    setFinish(finish, for: code)
                    setSymbol(symbol, for: code)
                }
            }
            .fullScreenCover(item: $fullScreenCode) { code in WalletFullScreen(code: code) }
        }
    }

    private var walletStack: some View {
        let ordered = favoriteCodes + regularCodes
        let activeID = ordered.contains(where: { $0.id == expandedID }) ? expandedID : ordered.last?.id
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(filteredCodes.count) codes enregistrés")
                    .foregroundStyle(.secondary)
                VStack(spacing: -18) {
                    ForEach(ordered) { code in
                        let expanded = activeID == code.id
                        let reversed = expanded && reversedID == code.id
                        VStack(spacing: 10) {
                            Button {
                                if expanded {
                                    selectedCode = code
                                    return
                                }
                                withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.82)) {
                                    expandedID = code.id
                                    reversedID = nil
                                }
                            } label: {
                                if expanded {
                                    WalletFlipCard(angle: reversed ? 180 : 0,
                                                   front: walletFace(code, expanded: true, back: false),
                                                   back: walletFace(code, expanded: true, back: true))
                                } else {
                                    walletFace(code, expanded: false, back: false)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: code.title + ", " + AppLanguage.text(code.type.shortTitleKey, locale: locale)))
                            .accessibilityValue(Text(LocalizedStringKey(expanded ? (reversed ? "Verso" : "Recto") : "Carte empilée")))
                            .accessibilityAddTraits(expanded ? .isSelected : [])
                            .contextMenu {
                                Button("Renommer", systemImage: "pencil") { renamingCode = code }
                                Button("Détails", systemImage: "info.circle") { selectedCode = code }
                                Button("Personnaliser", systemImage: "paintbrush") { customizingCode = code }
                                Menu("Finition de la carte") {
                                    ForEach(["Bleu", "Titane", "Noir mat", "Vert"], id: \.self) { finish in
                                        Button(LocalizedStringKey(finish)) { setFinish(finish, for: code) }
                                    }
                                }
                                Button(LocalizedStringKey(code.isFavorite ? "Retirer des favoris" : "Épingler"), systemImage: "star") {
                                    code.isFavorite.toggle()
                                    code.updatedAt = .now
                                    try? modelContext.save()
                                }
                            }
                            if expanded {
                                ViewThatFits(in: .horizontal) {
                                    HStack { walletActions(code, reversed: reversed) }
                                    VStack(alignment: .leading) { walletActions(code, reversed: reversed) }
                                }
                                .font(.subheadline)
                                .buttonStyle(.bordered)
                                WalletAction(serial: code.id, payload: code.payload, category: code.type, title: code.title)
                                    .padding(.bottom, 30)
                            }
                        }
                    }
                }
            }.padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .sensoryFeedback(.selection, trigger: activeID)
        .sensoryFeedback(.selection, trigger: reversedID)
    }

    private func walletFace(_ code: QRCodeItem, expanded: Bool, back: Bool) -> some View {
        Group {
            if expanded {
                GeometryReader { geo in
                    cardContent(code, expanded: true, back: back, qrSide: min(136, geo.size.width * 0.38, geo.size.height * 0.57))
                        .padding(14)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                        .clipped()
                }
                .aspectRatio(85.60 / 56.0, contentMode: .fit)
                .frame(maxWidth: 356)
            } else {
                cardContent(code, expanded: false, back: false, qrSide: 0)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 22)
                    .frame(maxWidth: 356, alignment: .topLeading)
            }
        }
        .foregroundStyle(.white)
        .background(LinearGradient(colors: finishColors(code), startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
        .frame(maxWidth: .infinity)
    }

    private func cardContent(_ code: QRCodeItem, expanded: Bool, back: Bool, qrSide: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(code.title, systemImage: symbols[code.id.uuidString] ?? code.type.symbolName)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 6)
                Text(code.type.shortTitle).font(.caption2)
                    .padding(5).background(.white.opacity(0.18), in: Capsule())
            }
            if expanded {
                Spacer(minLength: 4)
                if back {
                    Text("Informations").font(.headline)
                    (code.type == .link ? Text(verbatim: code.payload) : Text(LocalizedStringKey(code.type == .wifi ? "Réseau Wi-Fi — données privées" : "Carte professionnelle")))
                        .font(.subheadline).lineLimit(3).minimumScaleFactor(0.8)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(code.type.title).font(.caption2)
                            Text(code.title).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                            Text("QR Permanent").font(.caption2)
                        }
                        Spacer(minLength: 5)
                        if let data = code.imageData, let image = UIImage(data: data) {
                            Image(uiImage: image).interpolation(.none)
                                .resizable().scaledToFit().frame(width: qrSide, height: qrSide)
                                .padding(7).background(.white, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel(Text("QR code de \(code.title)"))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func walletActions(_ code: QRCodeItem, reversed: Bool) -> some View {
        if let data = code.imageData, let image = UIImage(data: data) {
            ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                Label("Partager", systemImage: "square.and.arrow.up")
            }
        }
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.48)) {
                expandedID = code.id
                reversedID = reversed ? nil : code.id
            }
        } label: {
            Label(LocalizedStringKey(reversed ? "Recto" : "Verso"), systemImage: "rectangle.on.rectangle")
        }
        Button { customizingCode = code } label: { Label("Style", systemImage: "paintbrush") }
        Button { fullScreenCode = code } label: {
            Label("Plein écran", systemImage: "arrow.up.left.and.arrow.down.right")
        }.disabled(code.payload.isEmpty)
        .accessibilityIdentifier("wallet-open-fullscreen")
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
    private var symbols: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(cardSymbols.utf8))) ?? [:]
    }
    private func setSymbol(_ symbol: String, for code: QRCodeItem) {
        var values = symbols
        values[code.id.uuidString] = symbol.isEmpty ? nil : symbol
        if let data = try? JSONEncoder().encode(values), let string = String(data: data, encoding: .utf8) { cardSymbols = string }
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
                        Label(LocalizedStringKey(code.isFavorite ? "Retirer" : "Épingler"), systemImage: code.isFavorite ? "star.slash" : "star")
                    }
                    .tint(.yellow)
                }
                .contextMenu { Button("Renommer", systemImage: "pencil") { renamingCode = code } }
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

// Both faces occupy the same space. At 90 degrees the visible face
// switches, and the back rotates from -90 to 0 rather than appearing mirrored.
private struct WalletFlipCard<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let front: Front
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        ZStack {
            front
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .opacity(angle < 90 ? 1 : 0)
                .accessibilityHidden(angle >= 90)
            back
                .rotation3DEffect(.degrees(angle - 180), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .opacity(angle >= 90 ? 1 : 0)
                .accessibilityHidden(angle < 90)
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
                (code.type == .link ? Text(verbatim: code.payload) : Text(LocalizedStringKey(code.type == .wifi ? "Réseau Wi-Fi" : "Carte Pro")))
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
    @Environment(\.locale) private var locale
    @State private var previousBrightness: CGFloat?
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(verbatim: WalletCardTitle.resolve(customTitle: code.title, payload: code.payload,
                    category: code.type.rawValue, fallback: AppLanguage.text(code.type.shortTitleKey, locale: locale)))
                    .font(.title.bold())
                // Full-screen scanning favors contrast and quiet zone. This is a
                // local rendition; it does not modify the stored QR payload.
                if let image = try? QRCodeGenerator().makeImage(payload: code.payload,
                    foregroundColor: UIColor.black, symbolName: nil, size: 1200) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityLabel(Text("QR code de \(code.title)"))
                        .accessibilityIdentifier("wallet-qr-fullscreen")
                }
                Text("Présentez ce code au scanner").foregroundStyle(.secondary)
            }.padding(16)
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

private struct WalletCustomizationView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let defaultSymbol: String
    let onSave: (String, String) -> Void
    @State private var finish: String
    @State private var symbol: String
    private let choices = [
        ("", "Par défaut"), ("link", "Lien"), ("wifi", "Wi-Fi"), ("person.crop.circle", "Contact"),
        ("briefcase", "Travail"), ("house", "Maison"), ("globe", "Web"), ("heart", "Favori"),
        ("star", "Étoile"), ("building.2", "Entreprise"), ("cart", "Commerce"), ("qrcode", "QR")
    ]
    init(title: String, initialFinish: String, initialSymbol: String, defaultSymbol: String, onSave: @escaping (String, String) -> Void) {
        self.title = title
        self.defaultSymbol = defaultSymbol
        self.onSave = onSave
        _finish = State(initialValue: initialFinish)
        _symbol = State(initialValue: initialSymbol)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Aperçu") {
                    Label(title, systemImage: symbol.isEmpty ? defaultSymbol : symbol)
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, minHeight: 110)
                        .foregroundStyle(.white)
                        .background(LinearGradient(colors: previewColors, startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
                }
                Section("Finition") {
                    Picker("Style", selection: $finish) {
                        ForEach(["Bleu", "Titane", "Noir mat", "Vert"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
                    }
                }
                Section("Pictogramme") {
                    ForEach(choices.indices, id: \.self) { index in
                        let choice = choices[index]
                        Button {
                            symbol = choice.0
                        } label: {
                            HStack {
                                Label(LocalizedStringKey(choice.1), systemImage: choice.0.isEmpty ? defaultSymbol : choice.0)
                                Spacer()
                                if symbol == choice.0 { Image(systemName: "checkmark") }
                            }
                        }.foregroundStyle(.primary)
                    }
                }
            }
            .navigationTitle("Personnaliser")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { onSave(finish, symbol); dismiss() } }
            }
        }
        .sensoryFeedback(.selection, trigger: symbol)
    }
    private var previewColors: [Color] {
        switch finish {
        case "Titane": return [.gray, Color(white: 0.35)]
        case "Noir mat": return [Color(white: 0.22), .black]
        case "Vert": return [Color(red: 0.1, green: 0.48, blue: 0.38), Color(red: 0.03, green: 0.2, blue: 0.16)]
        default: return [.blue, Color(red: 0.03, green: 0.15, blue: 0.35)]
        }
    }
}

struct QRRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @FocusState private var focused: Bool
    @State private var draft: String
    @State private var failed = false
    let code: QRCodeItem

    init(code: QRCodeItem) {
        self.code = code
        _draft = State(initialValue: code.title)
    }

    private var name: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Nom du QR", text: $draft)
                    .focused($focused)
                    .accessibilityIdentifier("qr-rename-input")
                    .submitLabel(.done).onSubmit(save)
                Text("Le contenu du QR ne change pas. Pour actualiser une carte déjà dans Wallet, ajoutez-la de nouveau.")
                    .font(.footnote).foregroundStyle(.secondary)
                if failed { Text("Impossible d’enregistrer le nom.").foregroundStyle(.secondary) }
            }
            .navigationTitle("Renommer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", action: save).disabled(name.isEmpty || name.count > 80)
                        .accessibilityIdentifier("qr-rename-save")
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard !name.isEmpty, name.count <= 80 else { return }
        guard name != code.title else { dismiss(); return }
        let previous = code.title
        let date = code.updatedAt
        code.title = name
        code.updatedAt = .now
        do { try context.save(); dismiss() }
        catch { code.title = previous; code.updatedAt = date; failed = true }
    }
}

