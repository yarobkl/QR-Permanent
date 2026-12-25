import SwiftUI
import UIKit
import PassKit
import Vision
import CoreImage

struct QRCodeDetailView: View {
    let code: QRCodeItem
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var showContent = false
    @State private var contentMatches: Bool?
    @State private var previousBrightness = UIScreen.main.brightness

    private var image: UIImage? { code.imageData.flatMap { UIImage(data: $0) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 30) {
                    if let image {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .padding(.horizontal, 18)
                            .padding(.top, 68)
                    }
                    VStack(spacing: 6) {
                        Text(code.title).font(.headline)
                        Text(code.type.shortTitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    WalletAction(serial: code.id, payload: code.payload, category: code.type, title: code.title)
                    Button("Vérifier le contenu du QR", systemImage: "checkmark.viewfinder") {
                        contentMatches = nil
                        showContent = true
                    }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("qr-review-payload")
                    if let data = code.imageData, let image {
                        HStack(spacing: 14) {
                            ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                                actionTile("Partager", symbol: "square.and.arrow.up")
                            }
                            ShareLink(item: QRCodeExport(data: data), preview: SharePreview(code.title, image: Image(uiImage: image))) {
                                actionTile("Sauvegarder", symbol: "square.and.arrow.down")
                            }
                        }
                    }
                    QRDocumentButton(payload: code.payload)
                    Button {
                        UIPasteboard.general.string = code.payload
                    } label: {
                        Label(LocalizedStringKey(code.type == .link ? "Copier le lien" : "Copier le contenu"), systemImage: "doc.on.doc")
                    }
                    .font(.subheadline)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemBackground))
            .navigationTitle(code.title)
            .navigationBarTitleDisplayMode(.inline)
             .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Renommer", systemImage: "pencil") { renaming = true }
                        .accessibilityIdentifier("qr-rename")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Fermer") { dismiss() } }
            }
            .sheet(isPresented: $renaming) { QRRenameSheet(code: code) }
            .sheet(isPresented: $showContent) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let contentMatches {
                                Label(LocalizedStringKey(contentMatches ? "Le QR correspond au contenu enregistré."
                                                         : "Lecture du QR non confirmée. Essayez de le scanner."),
                                      systemImage: contentMatches ? "checkmark.circle" : "exclamationmark.circle")
                                    .font(.subheadline)
                            }
                            Text(verbatim: code.payload).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                    .task {
                        guard let data = code.imageData else { contentMatches = false; return }
                        let payload = code.payload
                        let matches = await Task.detached(priority: .userInitiated) {
                            let request = VNDetectBarcodesRequest()
                            request.symbologies = [.qr]
                            try? VNImageRequestHandler(data: data).perform([request])
                            if request.results?.contains(where: { $0.payloadStringValue == payload }) == true {
                                return true
                            }
                            // Match the exact decoded text even when the primary detector cannot read it.
                            guard let pixels = CIImage(data: data),
                                  let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                           options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return false }
                            return detector.features(in: pixels).contains {
                                ($0 as? CIQRCodeFeature)?.messageString == payload
                            }
                        }.value
                        if !Task.isCancelled { contentMatches = matches }
                    }
                    .navigationTitle("Contenu du QR")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { showContent = false } } }
                }
            }
            .onAppear {
                previousBrightness = UIScreen.main.brightness
                UIScreen.main.brightness = 1
            }
            .onDisappear { UIScreen.main.brightness = previousBrightness }
        }
    }

    private func actionTile(_ title: LocalizedStringKey, symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title2)
            Text(title).font(.body)
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: 76)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}

private struct WalletPassPreview: View {
    let code: QRCodeItem

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "qrcode").font(.title2)
                Text("QR Permanent").font(.headline)
                Spacer()
                Image(systemName: "wallet.pass.fill")
            }
            Spacer(minLength: 12)
            Text(code.title).font(.title2.bold())
            Text("QR Code permanent").font(.subheadline).opacity(0.75)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 210, alignment: .leading)
        .background(LinearGradient(colors: [Color(hex: code.foregroundColorHex), .black], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24))

    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct WalletSheet: Identifiable {
    let id = UUID()
    let controller: PKAddPassesViewController
}

private struct WalletPresenter: UIViewControllerRepresentable {
    let sheet: WalletSheet
    @Environment(\.dismiss) var dismiss

    final class Coordinator: NSObject, PKAddPassesViewControllerDelegate {
        let close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        func addPassesViewControllerDidFinish(_ controller: PKAddPassesViewController) { close() }
    }

    func makeCoordinator() -> Coordinator { Coordinator { dismiss() } }
    func makeUIViewController(context: Context) -> PKAddPassesViewController {
        sheet.controller.delegate = context.coordinator
        return sheet.controller
    }
    func updateUIViewController(_ uiViewController: PKAddPassesViewController, context: Context) {}
}

private struct WalletButton: UIViewRepresentable {
    let action: () -> Void
    let localizedTitle: String

    func makeUIView(context: Context) -> PKAddPassButton {
        let button = PKAddPassButton(addPassButtonStyle: .black)
        return button
    }

    func updateUIView(_ button: PKAddPassButton, context: Context) {
        button.accessibilityLabel = localizedTitle
        let id = UIAction.Identifier("qr.addPass")
        button.removeAction(identifiedBy: id, for: .touchUpInside)
        button.addAction(UIAction(identifier: id) { _ in action() }, for: .touchUpInside)
    }
}

struct WalletAction: View {
    @Environment(\.locale) private var locale
    let serial: UUID
    let payload: String
    let category: QRCodeType
    let title: String
    @AppStorage("walletCardFinishes") private var finishesJSON = ""
    @State private var showingConsent = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var sheet: WalletSheet?
    private var endpoint: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "WalletSigningURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
    private var categoryLabel: String {
        AppLanguage.text(category == .wifi ? "Réseau Wi-Fi" : category.shortTitleKey, locale: locale)
    }
    private var effectiveTitle: String {
        let legacyNames: Set<String> = category == .link ? Set(AppLanguage.allCases.filter { $0 != .system }.map {
            AppLanguage.text("Nouveau lien", locale: Locale(identifier: $0.rawValue))
        }) : []
        return WalletCardTitle.resolve(customTitle: title, payload: payload, category: category.rawValue,
            fallback: categoryLabel, legacyUntitled: legacyNames)
    }
    private var notice: LocalizedStringKey {
        switch category {
        case .wifi: return "Le nom du réseau et son éventuel mot de passe seront transmis au service de signature, le temps de créer la carte."
        case .businessCard: return "Les coordonnées de cette carte seront transmises au service de signature, le temps de créer la carte."
        case .link: return "Le contenu de ce QR Code sera transmis au service de signature, le temps de créer la carte."
        }
    }
    var body: some View {
        VStack(spacing: 8) {
            if endpoint != nil {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 290)
            }
            if endpoint != nil {
                Text("Ajouter à Apple Wallet").font(.subheadline.weight(.semibold))
            }
            WalletButton(action: { showingConsent = true }, localizedTitle: AppLanguage.text("Ajouter à Apple Wallet", locale: locale))
                .frame(width: 152, height: 44)
                .disabled(endpoint == nil || !PKAddPassesViewController.canAddPasses() || busy)
            if busy { ProgressView("Préparation de la carte…") }
            if endpoint == nil { Text("L’ajout à Wallet sera disponible après l’activation du service.").font(.footnote) }
            if let errorMessage { Text(errorMessage).font(.footnote) }
        }
        .confirmationDialog("Ajouter à Apple Wallet", isPresented: $showingConsent, titleVisibility: .visible) {
            Button("Ajouter à Apple Wallet") { Task { await prepare() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            VStack {
                Text(notice)
                Text("Le nom affiché sur la carte sera également transmis.")
                Text(verbatim: effectiveTitle).font(.headline)
            }
        }
        .sheet(item: $sheet) { WalletPresenter(sheet: $0) }
    }

    @MainActor private func prepare() async {
        guard let endpoint, !busy else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let finish = WalletPassFinish.resolve(serial: serial, finishesJSON: finishesJSON, isWiFi: category == .wifi)
            request.httpBody = try JSONEncoder().encode(WalletPassRequest(serial: serial, payload: payload, finish: finish, title: effectiveTitle,
                category: category.rawValue, categoryLabel: categoryLabel))
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.mimeType == "application/vnd.apple.pkpass" else { throw URLError(.badServerResponse) }
            let pass = try PKPass(data: data)
            guard pass.passTypeIdentifier == (Bundle.main.object(forInfoDictionaryKey: "WalletPassType") as? String),
                  pass.serialNumber == serial.uuidString.lowercased(),
                  let controller = PKAddPassesViewController(pass: pass) else { throw URLError(.cannotDecodeContentData) }
            sheet = WalletSheet(controller: controller)
        } catch {
            errorMessage = AppLanguage.text("Impossible de préparer la carte. Vérifiez votre connexion et réessayez.", locale: locale)
        }
    }
}

