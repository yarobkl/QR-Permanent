import SwiftUI
import SwiftData

struct CreateView: View {
    var reviewTabActive: Bool = true
    @State private var reviewSaveError = false
    @Environment(\.modelContext) private var modelContext
    @State private var selectedType: QRCodeType = .wifi
    @Environment(\.locale) private var locale
    @State private var title = ""
    @State private var linkContent = ""
    @State private var networkName = ""
    @State private var password = ""
    @State private var security: WiFiSecurity = .wpa
    @State private var hiddenNetwork = false
    @State private var businessCard = BusinessCardDraft()
    @State private var foregroundColor = Color.blue
    @State private var selectedSymbol: String?
    @State private var draftID = UUID()
    @State private var showingSaved = false
    @State private var showingSymbolPicker = false

    private let symbols = ["link", "globe", "wifi", "person.fill", "briefcase.fill", "house.fill"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    QRPreviewCard(image: generatedImage, selectedColor: $foregroundColor)
                    typePicker
                    inputSection
                    Button(action: save) {
                        Text("Enregistrer le QR Code")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValid)
                    if isValid {
                        QRDocumentButton(payload: payload)
                        WalletAction(serial: draftID, payload: payload, category: selectedType, title: title)
                    }
                    Text("Le contenu est encodé directement dans le QR Code. Aucun lien de suivi n’est ajouté.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(Text(verbatim: AppLanguage.text("Nouveau Code", locale: locale)))
            .onChange(of: payload) { _, _ in draftID = UUID() }
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Réinitialiser", systemImage: "arrow.counterclockwise", action: reset)
                    Button("Pictogramme central", systemImage: "square.dashed") { showingSymbolPicker = true }
                    Toggle("Réseau masqué", isOn: $hiddenNetwork)
                } label: { Image(systemName: "ellipsis.circle") }
            } }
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
                                Label(symbolLabel(symbol), systemImage: symbol)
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
            .alert("Enregistrement impossible", isPresented: $reviewSaveError) {
                Button("OK", role: .cancel) {}
            }
        }
        .modifier(QRReviewOpportunity(screenIsReady: reviewTabActive && !showingSaved && !showingSymbolPicker && !reviewSaveError))
    }

    private func symbolLabel(_ symbol: String) -> LocalizedStringKey {
        switch symbol {
        case "link": return "Lien"
        case "globe": return "Globe"
        case "wifi": return "Wi-Fi"
        case "person.fill": return "Contact"
        case "briefcase.fill": return "Travail"
        case "house.fill": return "Maison"
        default: return "Pictogramme"
        }
    }

    private var typePicker: some View {
        Picker("Type", selection: $selectedType) {
            ForEach(QRCodeType.allCases, id: \.self) { type in
                Text(type.title).tag(type)
            }
        }
        .pickerStyle(.segmented)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var inputSection: some View {
        switch selectedType {
        case .link:
            fields {
                field("link") { TextField("https://exemple.com", text: $linkContent)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled() }
                field("pencil") { TextField("Nom (facultatif)", text: $title) }
            }
        case .wifi:
            fields {
                field("wifi") { TextField("Nom du réseau", text: $networkName)
                    .textInputAutocapitalization(.never) }
                field("lock") { SecureField("Mot de passe", text: $password) }
                field("pencil") { TextField("Nom (facultatif)", text: $title) }
                Menu {
                    ForEach(WiFiSecurity.allCases) { option in
                        Button(LocalizedStringKey(option.rawValue)) { security = option }
                    }
                } label: {
                    HStack {
                        Label("Sécurité", systemImage: "lock.fill")
                        Spacer()
                        Text(LocalizedStringKey(security.rawValue)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 42)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11))
            }
        case .businessCard:
            fields {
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

    @ViewBuilder
    private func fields<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 8) {
            content()
        }
    }

    private func field<Content: View>(_ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 24).foregroundStyle(.secondary)
            content()
        }
        .font(.body)
        .padding(.horizontal, 16)
        .frame(minHeight: 42)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11))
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
        case .link: fallbackTitle = AppLanguage.text("Nouveau lien", locale: locale)
        case .wifi: fallbackTitle = networkName
        case .businessCard: fallbackTitle = [businessCard.firstName, businessCard.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let item = QRCodeItem(title: title.isEmpty ? fallbackTitle : title, type: selectedType, payload: payload, foregroundColorHex: foregroundColor.hexString, symbolName: selectedSymbol, imageData: imageData)
        item.id = draftID
        modelContext.insert(item)
        do {
            try modelContext.save()
            draftID = UUID()
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            showingSaved = true
            QRReviewMilestone.shared.recordSuccess()
        } catch {
            modelContext.delete(item)
            reviewSaveError = true
        }
    }

    private func reset() {
        title = ""
        linkContent = ""
        networkName = ""
        password = ""
        security = .wpa
        hiddenNetwork = false
        businessCard = BusinessCardDraft()
        foregroundColor = .blue
        selectedSymbol = nil
    }
}

private struct QRPreviewCard: View {
    let image: UIImage?
    @Binding var selectedColor: Color
    private let colors: [Color] = [.blue, .purple, .pink, .orange, .green]

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(.horizontal, 55).padding(.top, 18)
                } else {
                    ContentUnavailableView("Aperçu du QR Code", systemImage: "qrcode", description: Text("Complétez les informations pour afficher votre code."))
                }
            }
            .frame(height: 204)
            .frame(maxWidth: .infinity)

            HStack(spacing: 16) {
                ForEach(colors.indices, id: \.self) { index in
                    let color = colors[index]
                    Button { selectedColor = color } label: {
                        Circle().fill(color).frame(width: 28, height: 28)
                            .padding(3)
                            .overlay(Circle().stroke(selectedColor == color ? color : .clear, lineWidth: 1.5))
                    }
                    .accessibilityLabel("Couleur \(index + 1)")
                }
            }
            .frame(minHeight: 44)
        }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
    }
}
