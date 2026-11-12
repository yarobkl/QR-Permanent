import SwiftUI
import SwiftData

struct CreateView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var selectedType: QRCodeType = .link
    @State private var title = ""
    @State private var linkContent = ""
    @State private var networkName = ""
    @State private var password = ""
    @State private var security: WiFiSecurity = .wpa
    @State private var hiddenNetwork = false
    @State private var businessCard = BusinessCardDraft()
    @State private var foregroundColor = Color.black
    @State private var selectedSymbol: String?
    @State private var draftID = UUID()
    @State private var showingSaved = false
    @State private var showingSymbolPicker = false

    private let symbols = ["link", "globe", "wifi", "person.fill", "briefcase.fill", "house.fill"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    QRPreviewCard(image: generatedImage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    Picker("Type", selection: $selectedType) {
                        ForEach(QRCodeType.allCases, id: \.self) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                inputSection

                Section("Personnalisation") {
                    ColorPicker("Couleur principale", selection: $foregroundColor, supportsOpacity: false)
                    Button { showingSymbolPicker = true } label: {
                        HStack {
                            Label("Pictogramme central", systemImage: selectedSymbol ?? "square.dashed")
                            Spacer()
                            Text(selectedSymbol == nil ? "Aucun" : "Sélectionné")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Button(action: save) {
                        Label("Enregistrer le QR Code", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!isValid)

                    WalletAction(serial: draftID, payload: payload, category: selectedType)
                        .disabled(!isValid)
                } footer: {
                    Text("Le contenu est encodé directement dans le QR Code. Aucun lien de suivi n’est ajouté.")
                }
            }
            .navigationTitle("Créer")
            .onChange(of: payload) { _, _ in draftID = UUID() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Réinitialiser", action: reset)
                }
            }
            .sheet(isPresented: $showingSymbolPicker) {
                NavigationStack {
                    List {
                        Button("Aucun pictogramme") {
                            selectedSymbol = nil
                            showingSymbolPicker = false
                        }
                        ForEach(symbols, id: \.self) { symbol in
                            Button {
                                selectedSymbol = symbol
                                showingSymbolPicker = false
                            } label: {
                                Label(symbol, systemImage: symbol)
                            }
                        }
                    }
                    .navigationTitle("Pictogramme")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .presentationDetents([.medium])
            }
            .alert("QR Code enregistré", isPresented: $showingSaved) {
                Button("OK", role: .cancel) { }
            }
        }
    }

    @ViewBuilder
    private var inputSection: some View {
        switch selectedType {
        case .link:
            Section("Destination") {
                TextField("Nom du QR Code", text: $title)
                TextField("https://exemple.com", text: $linkContent)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
            }
        case .wifi:
            Section("Informations du réseau") {
                TextField("Nom du réseau Wi-Fi", text: $networkName)
                    .textInputAutocapitalization(.never)
                SecureField("Mot de passe", text: $password)
                Picker("Sécurité", selection: $security) {
                    ForEach(WiFiSecurity.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                Toggle("Réseau masqué", isOn: $hiddenNetwork)
            }
        case .businessCard:
            Section("Coordonnées professionnelles") {
                TextField("Prénom", text: $businessCard.firstName).textContentType(.givenName)
                TextField("Nom", text: $businessCard.lastName).textContentType(.familyName)
                TextField("Entreprise", text: $businessCard.company).textContentType(.organizationName)
                TextField("Fonction", text: $businessCard.jobTitle)
                TextField("Téléphone", text: $businessCard.phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                TextField("E-mail", text: $businessCard.email).keyboardType(.emailAddress).textInputAutocapitalization(.never).textContentType(.emailAddress)
                TextField("Site web ou réseau social", text: $businessCard.website).keyboardType(.URL).textInputAutocapitalization(.never)
            }
        }
    }

    private var payload: String {
        switch selectedType {
        case .link:
            linkContent.trimmingCharacters(in: .whitespacesAndNewlines)
        case .wifi:
            QRCodePayloadBuilder.wifi(networkName: networkName, password: password, security: security, hidden: hiddenNetwork)
        case .businessCard:
            QRCodePayloadBuilder.vCard(from: businessCard)
        }
    }

    private var isValid: Bool {
        switch selectedType {
        case .link: !linkContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .wifi: !networkName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .businessCard: !businessCard.firstName.isEmpty || !businessCard.lastName.isEmpty || !businessCard.company.isEmpty
        }
    }

    private var generatedImage: UIImage? {
        guard isValid else { return nil }
        return try? QRCodeGenerator().makeImage(payload: payload, foregroundColor: UIColor(foregroundColor), symbolName: selectedSymbol)
    }

    private func save() {
        guard let generatedImage, let imageData = generatedImage.pngData() else { return }
        let fallbackTitle: String
        switch selectedType {
        case .link: fallbackTitle = "Nouveau lien"
        case .wifi: fallbackTitle = networkName
        case .businessCard: fallbackTitle = [businessCard.firstName, businessCard.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let item = QRCodeItem(title: title.isEmpty ? fallbackTitle : title, type: selectedType, payload: payload, foregroundColorHex: foregroundColor.hexString, symbolName: selectedSymbol, imageData: imageData)
        item.id = draftID
        modelContext.insert(item)
        draftID = UUID()
        try? modelContext.save()
        showingSaved = true
    }

    private func reset() {
        title = ""
        linkContent = ""
        networkName = ""
        password = ""
        security = .wpa
        hiddenNetwork = false
        businessCard = BusinessCardDraft()
        foregroundColor = .black
        selectedSymbol = nil
    }
}

private struct QRPreviewCard: View {
    let image: UIImage?

    var body: some View {
        VStack(spacing: 16) {
            Group {
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(22)
                } else {
                    ContentUnavailableView("Aperçu du QR Code", systemImage: "qrcode", description: Text("Complétez les informations pour afficher votre code."))
                }
            }
            .frame(height: 286)
            .frame(maxWidth: .infinity)
            .background(.white, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.08), radius: 16, y: 6)

            Text("Aperçu en temps réel").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
