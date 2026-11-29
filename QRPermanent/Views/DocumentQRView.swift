import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import Security

struct DocumentQRView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("documentQR.links.v1") private var savedLinks = Data()
    @State private var links: [DocumentQRRecord] = []
    @State private var replacing: DocumentQRRecord?
    @State private var removeCandidate: DocumentQRRecord?
    @State private var picked: DocumentQRInput?
    @State private var selectedLink: DocumentQRRecord?
    @State private var invite = ""
    @State private var confirmed = false
    @State private var importing = false
    @State private var busy = false
    @State private var error: String?

    private var client: DocumentQRClient? { DocumentQRClient.configured }
    private var pickedAction: String { replacing == nil ? "Publier et créer le QR" : "Remplacer et renouveler 15 jours" }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Partagez un PDF à partir d’un seul QR. Une fois hébergé, le document reste accessible 15 jours. Après expiration, vous pouvez importer une nouvelle copie sans changer le QR.")
                    if client == nil {
                        Label("Hébergement non activé dans cette version", systemImage: "lock.shield")
                            .foregroundStyle(.secondary)
                    } else if links.isEmpty {
                        Button("Choisir un PDF", systemImage: "doc.badge.plus") { choose(replacement: nil) }
                    }
                    Text("Les personnes qui scannent peuvent lire et télécharger le PDF, mais pas le modifier. Un document est partagé à la fois : remplacer le PDF conserve le même QR.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if busy { ProgressView("Traitement en cours…") }
                }
                if let picked { consentSection(picked) }
                if !links.isEmpty {
                    Section("Mes liens") {
                        ForEach(links) { record in
                            menu(for: record)
                        }
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Document par QR")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() }.disabled(busy) } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], onCompletion: importPDF)
            .sheet(item: $selectedLink) { record in
                DocumentQRLinkView(record: record)
            }
            .alert("Lien Document par QR", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
            .confirmationDialog("Retirer ce PDF du partage ?", isPresented: Binding(get: { removeCandidate != nil }, set: { if !$0 { removeCandidate = nil } })) {
                Button("Retirer le PDF", role: .destructive) {
                    guard let r = removeCandidate else { return }
                    removeCandidate = nil
                    revoke(r)
                }
            } message: { Text("Le document ne sera plus accessible avec son QR.") }
            .onAppear { links = (try? JSONDecoder().decode([DocumentQRRecord].self, from: savedLinks)) ?? [] }
            .interactiveDismissDisabled(busy)
        }
    }

    private func consentSection(_ item: DocumentQRInput) -> some View {
        Section(replacing == nil ? "Document choisi" : "Nouvelle version du document") {
            if let thumbnail = item.thumbnail {
                HStack {
                    Spacer()
                    Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxHeight: 160)
                        .accessibilityLabel("Aperçu de la première page")
                    Spacer()
                }
            }
            Text(item.name).font(.headline)
            Text(ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file))
                .font(.footnote).foregroundStyle(.secondary)
            if replacing == nil {
                SecureField("Code d’invitation bêta", text: $invite)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if replacing != nil {
                Text("Après l’envoi réussi, la copie en ligne précédente sera retirée. Ton fichier original restera sur l’iPhone.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("N’envoie pas de document sensible. Retirer le lien ne supprime pas les fichiers déjà téléchargés.")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("J’autorise l’hébergement et l’accès au PDF par toute personne ayant le lien ou le QR.", isOn: $confirmed)
            Button(pickedAction) { upload(item) }
                .buttonStyle(.borderedProminent)
                .disabled(!confirmed || (replacing == nil && invite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            Button("Annuler la sélection", role: .cancel) {
                picked = nil
                replacing = nil
                invite = ""
                confirmed = false
            }
        }
    }

    private func menu(for record: DocumentQRRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { selectedLink = record } label: {
                Label(record.title, systemImage: "qrcode")
            }
            Text(record.statusLabel)
                .font(.footnote).foregroundStyle(.secondary)
            Menu("Gérer le document") {
                Button(record.isActive ? "Changer de PDF et renouveler" : "Réactiver le même QR",
                       systemImage: "arrow.clockwise") { choose(replacement: record) }
                    .disabled(client == nil)
                Button("Vérifier l’état du lien", systemImage: "arrow.trianglehead.clockwise") { refresh(record) }
                    .disabled(client == nil)
                if record.isActive {
                    Button("Retirer du partage", systemImage: "trash", role: .destructive) { removeCandidate = record }
                        .disabled(client == nil)
                }
            }
        }
    }

    private func choose(replacement: DocumentQRRecord?) {
        replacing = replacement
        picked = nil
        confirmed = false
        invite = ""
        importing = true
    }

    private func importPDF(_ result: Result<URL, Error>) {
        do {
            let file = try result.get()
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let max = 2 * 1024 * 1024
            let stream = try FileHandle(forReadingFrom: file)
            defer { try? stream.close() }
            var data = Data()
            while data.count <= max {
                let length = min(262_144, max + 1 - data.count)
                guard let next = try stream.read(upToCount: length), !next.isEmpty else { break }
                data.append(next)
            }
            guard data.count <= max else { throw DocumentQRError.message("Le PDF doit faire 2 Mio maximum.") }
            guard let doc = PDFDocument(data: data), !doc.isEncrypted, !doc.isLocked,
                  doc.pageCount > 0, let page = doc.page(at: 0) else {
                throw DocumentQRError.message("Choisis un PDF lisible et sans mot de passe.")
            }
            let thumb = page.thumbnail(of: CGSize(width: 170, height: 215), for: .mediaBox)
            picked = DocumentQRInput(name: file.lastPathComponent, data: data, thumbnail: thumb)
        } catch { self.error = error.localizedDescription }
    }

    private func upload(_ item: DocumentQRInput) {
        guard let client, confirmed, !busy else { return }
        busy = true
        let previous = replacing
        let invitation = invite.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            defer { busy = false }
            do {
                let response: DocumentQRResponse
                if let previous {
                    let token = try DocumentQROwnerKey.read(previous.id)
                    response = try await client.put(previous.id, data: item.data, ownerToken: token)
                    guard response.id == previous.id, response.url == previous.url else {
                        throw DocumentQRError.invalidResponse
                    }
                } else {
                    response = try await client.create(item.data, invite: invitation)
                    guard let token = response.ownerToken else { throw DocumentQRError.invalidResponse }
                    do { try DocumentQROwnerKey.save(token, id: response.id) }
                    catch {
                        try? await client.delete(response.id, ownerToken: token)
                        throw error
                    }
                }
                let record = DocumentQRRecord(id: response.id, url: response.url, title: item.name, expiresAt: response.expiresAt, state: "active")
                links.removeAll { $0.id == record.id }
                links.insert(record, at: 0)
                persist()
                picked = nil
                replacing = nil
                invite = ""
                confirmed = false
                selectedLink = record
            } catch { self.error = error.localizedDescription }
        }
    }

    private func revoke(_ record: DocumentQRRecord) {
        guard let client, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await client.delete(record.id, ownerToken: DocumentQROwnerKey.read(record.id))
                update(DocumentQRRecord(id: record.id, url: record.url, title: record.title,
                                        expiresAt: record.expiresAt, state: "revoked"))
            } catch { self.error = error.localizedDescription }
        }
    }

    private func refresh(_ record: DocumentQRRecord) {
        guard let client, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let token = try DocumentQROwnerKey.read(record.id)
                let response = try await client.status(record.id, ownerToken: token)
                guard response.id == record.id, response.url == record.url else { throw DocumentQRError.invalidResponse }
                update(DocumentQRRecord(id: record.id, url: record.url, title: record.title,
                                        expiresAt: response.expiresAt, state: response.state))
            } catch { self.error = error.localizedDescription }
        }
    }

    private func update(_ record: DocumentQRRecord) {
        guard let index = links.firstIndex(where: { $0.id == record.id }) else { return }
        links[index] = record
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(links) { savedLinks = data }
    }
}

private struct DocumentQRLinkView: View {
    @Environment(\.dismiss) private var dismiss
    let record: DocumentQRRecord
    @State private var png: Data?
    @State private var qr: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if let qr {
                        Image(uiImage: qr).interpolation(.none)
                            .resizable().scaledToFit()
                            .frame(maxWidth: 250).padding(18)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("QR du document")
                    }
                    Text(record.title).font(.headline)
                    if !record.isActive {
                        Text("Ce lien n’est plus actif. Renouvelle-le pour réactiver ce QR.").font(.footnote)
                    }
                    ShareLink(item: record.url) { Label("Partager le lien", systemImage: "link") }
                    if let png {
                        ShareLink(item: QRCodeExport(data: png), preview: SharePreview("QR du document", image: Image(uiImage: qr ?? UIImage()))) {
                            Label("Partager le QR en image", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("QR du document")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .task {
                if let image = try? QRCodeGenerator().makeImage(payload: record.url.absoluteString) {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let margin: CGFloat = 100
                    let size = CGSize(width: image.size.width + 2 * margin, height: image.size.height + 2 * margin)
                    let result = UIGraphicsImageRenderer(size: size, format: format).image { context in
                        UIColor.white.setFill()
                        context.fill(CGRect(origin: .zero, size: size))
                        image.draw(at: CGPoint(x: margin, y: margin))
                    }
                    qr = result
                    png = result.pngData()
                }
            }
        }
    }
}

private struct DocumentQRInput {
    let name: String
    let data: Data
    let thumbnail: UIImage?
}

private struct DocumentQRRecord: Identifiable, Codable {
    let id: String
    let url: URL
    let title: String
    let expiresAt: Date
    let state: String?
    var isActive: Bool { state != "revoked" && state != "expired" && expiresAt > .now }
    var statusLabel: String {
        if state == "revoked" { return "Retiré du partage · QR réutilisable" }
        if !isActive { return "Expiré · QR réutilisable" }
        return "Accès jusqu’au " + expiresAt.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct DocumentQRResponse: Decodable {
    let id: String
    let url: URL
    let ownerToken: String?
    let state: String?
    let expiresAt: Date
    let maxBytes: Int
}

private enum DocumentQRError: LocalizedError {
    case message(String)
    case invalidResponse
    var errorDescription: String? {
        switch self {
        case .message(let value): return value
        case .invalidResponse: return "Le service a renvoyé une réponse inattendue."
        }
    }
}

private struct DocumentQRClient {
    let base: URL
    static var configured: Self? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "DocumentQRBaseURL") as? String,
              let base = URL(string: raw), base.scheme == "https", base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/"
        else { return nil }
        return Self(base: base)
    }

    private var documents: URL { base.appendingPathComponent("api").appendingPathComponent("v1").appendingPathComponent("documents") }

    private func validID(_ id: String) -> Bool {
        id.count >= 12 && id.count <= 100 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    func create(_ data: Data, invite: String) async throws -> DocumentQRResponse {
        try await decode(call(documents, method: "POST", token: invite, data: data, expected: 201))
    }

    func put(_ id: String, data: Data, ownerToken: String) async throws -> DocumentQRResponse {
        guard validID(id) else { throw DocumentQRError.invalidResponse }
        return try await decode(call(documents.appendingPathComponent(id), method: "PUT", token: ownerToken, data: data, expected: 200))
    }

    func status(_ id: String, ownerToken: String) async throws -> DocumentQRResponse {
        guard validID(id) else { throw DocumentQRError.invalidResponse }
        return try await decode(call(documents.appendingPathComponent(id), method: "GET", token: ownerToken, data: nil, expected: 200))
    }

    func delete(_ id: String, ownerToken: String) async throws {
        guard validID(id) else { throw DocumentQRError.invalidResponse }
        _ = try await call(documents.appendingPathComponent(id), method: "DELETE", token: ownerToken, data: nil, expected: 204)
    }

    private func decode(_ data: Data) throws -> DocumentQRResponse {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let c = try value.singleValueContainer()
            let raw = try c.decode(String.self)
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: raw) { return date }
            format.formatOptions = [.withInternetDateTime]
            if let date = format.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid expiry")
        }
        let response = try decoder.decode(DocumentQRResponse.self, from: data)
        guard validID(response.id), response.url.scheme == "https", response.url.host == base.host,
              response.url.port == base.port, response.url.user == nil, response.url.password == nil,
              response.url.query == nil, response.url.fragment == nil, response.url.path == "/d/" + response.id
        else { throw DocumentQRError.invalidResponse }
        return response
    }

    private func call(_ url: URL, method: String, token: String, data: Data?, expected: Int) async throws -> Data {
        guard !token.isEmpty, token.utf8.count <= 2048,
              token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw DocumentQRError.message("Code d’accès invalide.")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let data {
            req.setValue("application/pdf", forHTTPHeaderField: "Content-Type")
            req.setValue("share-link-v1", forHTTPHeaderField: "X-QR-Consent")
            req.httpBody = data
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        let session = URLSession(configuration: config, delegate: DocumentQRNoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (body, result) = try await session.data(for: req)
        guard let http = result as? HTTPURLResponse else { throw DocumentQRError.invalidResponse }
        guard http.statusCode == expected else {
            switch http.statusCode {
            case 401, 403: throw DocumentQRError.message("Accès refusé. Vérifie le code bêta ou les droits de gestion du lien.")
            case 409: throw DocumentQRError.message("Cette invitation a déjà un lien. Utilise sa clé de gestion sur son iPhone d’origine.")
            case 413: throw DocumentQRError.message("Ce PDF dépasse la taille autorisée.")
            case 429, 507: throw DocumentQRError.message("La limite d’hébergement est atteinte. Réessaie plus tard.")
            default: throw DocumentQRError.message("Impossible de terminer cette action. Vérifie ta connexion et réessaie.")
            }
        }
        return body
    }
}

private final class DocumentQRNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum DocumentQROwnerKey {
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "fr.yaro.documentqr.owner.v1",
         kSecAttrAccount as String: id]
    }

    static func save(_ token: String, id: String) throws {
        var fields = query(id)
        fields[kSecValueData as String] = Data(token.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(fields as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw DocumentQRError.message("Impossible d’enregistrer la clé du lien sur cet iPhone.")
        }
    }

    static func read(_ id: String) throws -> String {
        var fields = query(id)
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let token = String(data: data, encoding: .utf8) else {
            throw DocumentQRError.message("La clé de gestion de ce lien n’est pas sur cet iPhone.")
        }
        return token
    }

    static func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}
