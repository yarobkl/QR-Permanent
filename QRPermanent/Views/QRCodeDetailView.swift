import SwiftUI
import UIKit
import PassKit
#if DEBUG && targetEnvironment(simulator)
import Combine
#endif

struct QRCodeDetailView: View {
    let code: QRCodeItem
    @Environment(\.dismiss) private var dismiss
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
                    WalletAction(serial: code.id, payload: code.payload, category: code.type)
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
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fermer") { dismiss() } } }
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
        button.accessibilityIdentifier = "wallet.add"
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
    @AppStorage("walletCardFinishes") private var finishesJSON = ""
    @State private var showingConsent = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var sheet: WalletSheet?
    private var endpoint: URL? {
        #if DEBUG && targetEnvironment(simulator)
        if WalletConsentQA.isEnabled { return URL(string: "https://wallet-consent-fixture.invalid/pass") }
        #endif
        guard let value = Bundle.main.object(forInfoDictionaryKey: "WalletSigningURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }
    private var supportsAddingPasses: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if WalletConsentQA.isEnabled { return true }
        #endif
        return PKAddPassesViewController.canAddPasses()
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
                .disabled(endpoint == nil || !supportsAddingPasses || busy)
            if busy { ProgressView("Préparation de la carte…") }
            if endpoint == nil { Text("L’ajout à Wallet sera disponible après l’activation du service.").font(.footnote) }
            if let errorMessage { Text(errorMessage).font(.footnote) }
        }
        .confirmationDialog("Ajouter à Apple Wallet", isPresented: $showingConsent, titleVisibility: .visible) {
            Button("Ajouter à Apple Wallet") { Task { await prepare() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(notice)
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
        #if DEBUG && targetEnvironment(simulator)
        if WalletConsentQA.isEnabled { config.protocolClasses = [WalletConsentQA.ReceiptProtocol.self] }
        #endif
        let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let finish = WalletPassFinish.resolve(serial: serial, finishesJSON: finishesJSON, isWiFi: category == .wifi)
            request.httpBody = try JSONEncoder().encode(WalletPassRequest(serial: serial, payload: payload, finish: finish))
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

#if DEBUG && targetEnvironment(simulator)
// Hermetic simulator fixture only. It cannot sign passes or send the QR to a network host.
enum WalletConsentQA {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--wallet-consent-qa") }
    static let transfer = Notification.Name("wallet.consent.qa.transfer")

    final class ReceiptProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            if request.httpMethod == "POST", request.url?.host == "wallet-consent-fixture.invalid" {
                NotificationCenter.default.post(name: WalletConsentQA.transfer, object: nil)
            }
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
        }

        override func stopLoading() {}
    }
}

struct WalletConsentQAFixture: View {
    private let serial = UUID(uuidString: "8D07A09B-C200-4848-B1EC-C8ED2703297A")!
    @State private var requestCount = 0

    var body: some View {
        VStack(spacing: 18) {
            WalletAction(serial: serial, payload: "WIFI:T:WPA;S:Synthetic QA;P:fake-demo-only;;", category: .wifi)
            Text(verbatim: String(requestCount)).accessibilityIdentifier("wallet.qa.transfers")
        }
        .environment(\.locale, Locale(identifier: "fr"))
        .onReceive(NotificationCenter.default.publisher(for: WalletConsentQA.transfer).receive(on: RunLoop.main)) { _ in
            requestCount += 1
        }
    }
}
#endif
