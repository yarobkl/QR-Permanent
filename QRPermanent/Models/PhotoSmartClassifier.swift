import Foundation
#if canImport(Vision) && canImport(CoreGraphics) && canImport(ImageIO)
import Vision
import CoreGraphics
import ImageIO
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Content suggestions, not assertions about whether a file contains a secret.
/// The same asset may independently be a receipt, a document, etc.
enum CleanerSmartCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case documents, passwords, receipts, tickets, identity, banking, messages, notes, web, qrCodes
    case handwriting, illustrations

    var id: String { rawValue }
    var title: String {
        switch self {
        case .documents: return "Documents"
        case .passwords: return "Mots de passe et codes"
        case .receipts: return "Factures et reçus"
        case .tickets: return "Billets et réservations"
        case .identity: return "Pièces d’identité"
        case .banking: return "Informations bancaires"
        case .messages: return "Messages et e-mails"
        case .notes: return "Notes et listes"
        case .web: return "Pages web et liens"
        case .qrCodes: return "Codes QR"
        case .handwriting: return "Écriture manuscrite"
        case .illustrations: return "Illustrations"
        }
    }

    var symbol: String {
        switch self {
        case .documents: return "doc.text"
        case .passwords: return "lock.shield"
        case .receipts: return "receipt"
        case .tickets: return "ticket"
        case .identity: return "person.text.rectangle"
        case .banking: return "creditcard"
        case .messages: return "bubble.left.and.bubble.right"
        case .notes: return "checklist"
        case .web: return "globe"
        case .qrCodes: return "qrcode"
        case .handwriting: return "pencil.and.scribble"
        case .illustrations: return "paintpalette"
        }
    }
}

enum CleanerSmartConfidence: String, Codable, Hashable, Sendable {
    case high, possible
}

/// Only a fixed category label and confidence leave the classification worker.
struct CleanerSmartMatch: Codable, Hashable, Sendable {
    let category: CleanerSmartCategory
    let confidence: CleanerSmartConfidence
}

struct CleanerSmartClassification: Codable, Equatable, Sendable {
    let matches: [CleanerSmartMatch]
    /// True for a successful OCR request, including an image without recognized text,
    /// or when OCR was not requested. Nil/failed/expired input is never a verified zero.
    let ocrSucceeded: Bool
    /// True for successful QR detection or when QR detection was not requested.
    let barcodeSucceeded: Bool
    /// True only when the on-device model returned a valid additional suggestion.
    let usedAppleIntelligence: Bool
    /// Categories requiring a visual classifier and not covered by this
    /// device's available/native model. A zero is not a verified absence.
    let unverifiedVisualCategories: Set<CleanerSmartCategory>

    init(matches: [CleanerSmartMatch], ocrSucceeded: Bool, barcodeSucceeded: Bool,
         usedAppleIntelligence: Bool, unverifiedVisualCategories: Set<CleanerSmartCategory> = []) {
        self.matches = matches
        self.ocrSucceeded = ocrSucceeded
        self.barcodeSucceeded = barcodeSucceeded
        self.usedAppleIntelligence = usedAppleIntelligence
        self.unverifiedVisualCategories = unverifiedVisualCategories
    }

    var categories: Set<CleanerSmartCategory> { Set(matches.map(\.category)) }
    var scanSucceeded: Bool { ocrSucceeded && barcodeSucceeded && unverifiedVisualCategories.isEmpty }
}

/// The only evidence that reaches the optional language model is the fixed
/// vocabulary declared in the rules below. No recognized phrase, value, number,
/// URL, email, password, message, barcode payload, image or observation leaves
/// the OCR operation. Neither the OCR text nor the model session is stored.
private struct CleanerSmartRule {
    let category: CleanerSmartCategory
    let signal: String
    let weight: Int
    let phrases: [String]
}

private struct CleanerSmartEvidence: Sendable {
    var scores: [CleanerSmartCategory: Int] = [:]
    var signals: [CleanerSmartCategory: Set<String>] = [:]

    mutating func add(_ category: CleanerSmartCategory, signal: String, weight: Int) {
        guard signals[category, default: []].insert(signal).inserted else { return }
        scores[category, default: 0] += weight
    }
}

private enum CleanerSmartRules {
    private static func rule(_ category: CleanerSmartCategory, _ signal: String,
                             _ weight: Int, _ phrases: [String]) -> CleanerSmartRule {
        CleanerSmartRule(category: category, signal: signal, weight: weight,
                         phrases: phrases.map { normalize($0) })
    }

    // Fixed multilingual semantic cues. Single generic words have low weight;
    // repeated occurrences of one cue do not inflate confidence.
    private static let rules: [CleanerSmartRule] = [
        rule(.documents, "official paperwork", 3, ["contrat", "convention", "attestation", "certificat", "formulaire", "releve de notes", "bulletin de salaire", "fiche de paie", "official letter", "certificate", "contract agreement", "application form", "payslip", "formulario", "certificado", "contrato", "declaracao", "وثيقة", "شهادة", "عقد"]),
        rule(.documents, "document label", 1, ["document", "fichier pdf", "pdf document", "documento", "rapport", "report", "relatorio"]),
        rule(.documents, "page layout", 1, ["page 1", "page 2", "page 3", "page suivante", "page of", "signature du", "fait a", "signed by", "numero de dossier", "reference dossier", "expediente"]),
        rule(.documents, "invoice paperwork", 1, ["facture", "invoice", "nota fiscal", "factura"]),

        rule(.passwords, "credential label", 2, ["mot de passe", "mots de passe", "password", "passcode", "contrasena", "senha", "passwort", "كلمة المرور", "code secret"]),
        rule(.passwords, "recovery or authentication", 3, ["code de recuperation", "phrase de recuperation", "recovery code", "backup code", "seed phrase", "code de verification", "verification code", "one time password", "code a usage unique", "codigo de verificacion", "codigo de recuperacao", "رمز التحقق", "2fa code", "otp code"]),
        rule(.passwords, "credential page context", 1, ["identifiant", "nom d utilisateur", "username", "se connecter", "sign in", "connexion", "login", "iniciar sesion", "codigo pin", "pin code", "code pin", "authentication"]),
        rule(.passwords, "credential vault", 3, ["gestionnaire de mots de passe", "password manager", "saved passwords", "mots de passe enregistres", "senhas salvas"]),

        rule(.receipts, "receipt or invoice", 3, ["ticket de caisse", "facture", "factura", "invoice", "recu de paiement", "receipt", "sales receipt", "bon de commande", "comprovante de pagamento", "nota fiscal", "recibo", "فاتورة", "إيصال"]),
        rule(.receipts, "amount or taxes", 1, ["total ttc", "montant total", "total a payer", "sous total", "subtotal", "total amount", "amount due", "total to pay", "iva incluido", "tva", "vat", "impuesto", "tax included", "tax paid"]),
        rule(.receipts, "purchase context", 1, ["prix unitaire", "quantite", "quantity", "payment method", "mode de paiement", "rendu monnaie", "merci de votre achat", "thanks for your purchase", "achat", "commande", "purchase", "cashier", "caisse"]),

        rule(.tickets, "transport or entry ticket", 3, ["carte d embarquement", "boarding pass", "e ticket", "billet electronique", "billet de train", "billet d avion", "train ticket", "travel ticket", "event ticket", "ticket de concert", "billete", "tarjeta de embarque", "cartao de embarque", "بطاقة الصعود", "تذكرة"]),
        rule(.tickets, "reservation label", 2, ["confirmation de reservation", "numero de reservation", "booking confirmation", "booking reference", "reservation number", "reservation confirmee", "codigo de reserva"]),
        rule(.tickets, "seat or schedule", 1, ["embarquement", "boarding", "gate", "numero de vol", "flight number", "seat", "siege", "depart", "arrival", "arrivee", "wagon", "voiture", "train", "reservation"]),
        rule(.tickets, "event venue", 1, ["entree", "admission", "concert", "festival", "cinema", "evenement", "event"]),

        rule(.identity, "government identity document", 3, ["carte nationale d identite", "carte d identite", "passeport", "passport", "permis de conduire", "driver license", "driving licence", "titre de sejour", "residence permit", "carte vitale", "acte de naissance", "birth certificate", "documento nacional de identidad", "passaporte", "جواز السفر", "بطاقة الهوية"]),
        rule(.identity, "identity fields", 1, ["date de naissance", "date of birth", "prenom", "given names", "nationalite", "nationality", "lieu de naissance"]),

        rule(.banking, "banking identifier label", 3, ["iban", "releve d identite bancaire", "swift bic", "account number", "routing number", "numero de compte bancaire", "numero de carte bancaire", "numero da conta", "رقم الحساب"]),
        rule(.banking, "bank statement", 3, ["releve bancaire", "bank statement", "extrato bancario", "extracto bancario", "virement bancaire", "bank transfer"]),
        rule(.banking, "card security field", 2, ["cryptogramme visuel", "card security code", "cvv", "cvc", "codigo de seguranca"]),
        rule(.banking, "banking context", 1, ["bic", "rib", "banque", "bank account", "carte bancaire", "credit card", "debit card", "solde", "balance", "beneficiaire", "beneficiary"]),

        rule(.messages, "message application", 2, ["whatsapp", "messenger", "telegram", "signal messenger", "imessage", "messages", "sms", "chat messages", "mensajes", "mensagens"]),
        rule(.messages, "email headers", 2, ["objet du message", "nouveau message", "new message", "mailbox", "boite de reception", "inbox", "reply all", "repondre a tous", "courriel", "correo electronico", "e mail"]),
        rule(.messages, "message actions", 1, ["repondre", "envoyer", "reply", "forward", "transferer", "nouveau message", "message non lu", "unread", "compose", "envie un message"]),

        rule(.notes, "note application", 2, ["nouvelle note", "new note", "notes rapides", "quick note", "apple notes", "bloc notes", "bloc-notes", "notepad"]),
        rule(.notes, "list content", 2, ["liste de courses", "liste de taches", "to do list", "shopping list", "todo list", "checklist", "liste de controle", "lista de tareas", "lista de compras"]),
        rule(.notes, "note or reminder", 1, ["notes", "rappel", "reminder", "a faire", "to do", "taches", "memorandum", "memo", "notas"]),

        rule(.web, "browser or web page", 2, ["site web", "web page", "ouvrir dans safari", "ouvrir dans le navigateur", "open in browser", "search results", "resultats de recherche", "page web", "navigateur", "browser"]),
        rule(.web, "web link context", 1, ["copier le lien", "copy link", "partager le lien", "share link", "adresse web", "website", "lien hypertexte", "hyperlink", "url"]),
    ]

    // Word boundaries are enforced by token normalization. E.g. a name such
    // as "Ribera" must not accidentally match the short banking cue "RIB".
    fileprivate static func normalize(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX"))
        let scalars = folded.unicodeScalars.map { scalar -> String in
            CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
                ? String(scalar) : " "
        }
        return scalars.joined().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func evidence(for text: String, requested: Set<CleanerSmartCategory>,
                         hasQR: Bool) -> CleanerSmartEvidence {
        var result = CleanerSmartEvidence()
        // String contents are in-memory OCR only. Every outbound signal is a
        // fixed constant from this file, regardless of what an image says.
        let bounded = String(text.prefix(32_000))
        let normalized = " " + normalize(bounded) + " "
        for rule in rules where requested.contains(rule.category) {
            if rule.phrases.contains(where: { normalized.contains(" " + $0 + " ") }) {
                result.add(rule.category, signal: rule.signal, weight: rule.weight)
            }
        }
        if requested.contains(.web),
           bounded.range(of: #"(?i)\b(?:https?://|www\.)[^\s<>()]+"#,
                         options: .regularExpression) != nil {
            // Merely the presence of a URL, never its characters.
            result.add(.web, signal: "URL present", weight: 2)
        }
        if requested.contains(.qrCodes) && hasQR {
            result.add(.qrCodes, signal: "Vision verified QR shape", weight: 3)
        }
        return result
    }

    static let visualCategories: Set<CleanerSmartCategory> = [.handwriting, .illustrations]

    /// Use the identifiers actually supported by the installed version of
    /// Vision. Never equate generic "text", "paper" or OCR success with
    /// handwriting; Photos' private media classifications aren't available.
    static func category(forVisualIdentifier identifier: String) -> CleanerSmartCategory? {
        let name = normalize(identifier)
        if ["handwriting", "handwritten", "hand written", "handwritten text",
            "handwritten note", "hand written text", "hand written note",
            "handwritten document", "hand written document", "calligraphy"]
            .contains(name) { return .handwriting }
        if ["illustration", "illustrations", "drawing", "drawings", "line art", "sketch",
            "cartoon", "cartoons", "comic", "comic book", "graphic design", "clip art",
            "digital art", "digital painting", "painting", "diagram"]
            .contains(name) { return .illustrations }
        return nil
    }

    static func matches(_ evidence: CleanerSmartEvidence) -> [CleanerSmartMatch] {
        CleanerSmartCategory.allCases.compactMap { category in
            guard let score = evidence.scores[category], score >= 2 else { return nil }
            return CleanerSmartMatch(category: category, confidence: score >= 3 ? .high : .possible)
        }
    }

    // A weak cue can only introduce a possible suggestion. Never ask an AI to
    // infer credentials, identity or financial data from ambiguous cues.
    static func modelCandidates(_ evidence: CleanerSmartEvidence) -> [CleanerSmartCategory] {
        CleanerSmartCategory.allCases.filter { category in
            evidence.scores[category] == 1 &&
            ![.passwords, .identity, .banking, .qrCodes, .handwriting, .illustrations].contains(category)
        }
    }

    static func modelEvidence(_ evidence: CleanerSmartEvidence,
                              candidates: [CleanerSmartCategory]) -> String {
        guard !candidates.isEmpty else { return "" }
        let primary = candidates.map { category in
            category.rawValue + ": " + (evidence.signals[category] ?? []).sorted().joined(separator: ", ")
        }
        // Corroborate weak suggestions using other fixed semantic cues already
        // found on this selected asset. No value or text substring is emitted.
        let context = CleanerSmartCategory.allCases.filter { category in
            !candidates.contains(category) && (evidence.scores[category] ?? 0) >= 2
        }.map { category in
            "context " + category.rawValue + ": " +
                (evidence.signals[category] ?? []).sorted().joined(separator: ", ")
        }
        return (primary + context).joined(separator: "\n")
    }

    /// Reject commentary, invented identifiers, unselected categories and
    /// mixed responses. An AI match is never classified as high confidence.
    static func parseModelResponse(_ response: String,
                                   candidates: [CleanerSmartCategory]) -> CleanerSmartCategory? {
        let token = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate = CleanerSmartCategory(rawValue: token), candidates.contains(candidate) else { return nil }
        return candidate
    }
}

enum CleanerSmartClassifier {
    /// Deterministic local fallback and testable policy. The text is not retained.
    static func classify(text: String, requested: Set<CleanerSmartCategory>,
                         barcodeDetected: Bool = false) -> CleanerSmartClassification {
        let evidence = CleanerSmartRules.evidence(for: text, requested: requested, hasQR: barcodeDetected)
        return CleanerSmartClassification(matches: CleanerSmartRules.matches(evidence),
            ocrSucceeded: true, barcodeSucceeded: true, usedAppleIntelligence: false,
            unverifiedVisualCategories: requested.intersection(CleanerSmartRules.visualCategories))
    }

    // Tests can inspect the exact sanitized model input and model acceptance
    // policy without invoking Apple Intelligence or retaining recognized text.
    static func visualCategory(identifier: String) -> CleanerSmartCategory? {
        CleanerSmartRules.category(forVisualIdentifier: identifier)
    }

    static func sanitizedModelEvidence(text: String, requested: Set<CleanerSmartCategory>) -> String {
        let evidence = CleanerSmartRules.evidence(for: text, requested: requested, hasQR: false)
        return CleanerSmartRules.modelEvidence(evidence, candidates: CleanerSmartRules.modelCandidates(evidence))
    }

    static func acceptedModelSuggestion(_ response: String, text: String,
                                        requested: Set<CleanerSmartCategory>) -> CleanerSmartMatch? {
        let evidence = CleanerSmartRules.evidence(for: text, requested: requested, hasQR: false)
        guard let category = CleanerSmartRules.parseModelResponse(response,
            candidates: CleanerSmartRules.modelCandidates(evidence)) else { return nil }
        return CleanerSmartMatch(category: category, confidence: .possible)
    }
}

#if canImport(Vision) && canImport(CoreGraphics) && canImport(ImageIO)
/// A single continuation winner keeps failed or slow Vision/AFM requests from
/// blocking the scan indefinitely; expired queued OCR requests are skipped.
private final class CleanerSmartDeadline<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var fallback: Value?

    init(_ continuation: CheckedContinuation<Value, Never>, fallback: Value? = nil) {
        self.continuation = continuation
        self.fallback = fallback
    }

    var pending: Bool {
        lock.lock(); defer { lock.unlock() }
        return continuation != nil
    }

    /// Retain only category evidence if a later visual subrequest stalls.
    func updateFallback(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        guard continuation != nil else { return }
        fallback = value
    }

    func finishFallback() {
        lock.lock()
        let current = continuation
        let value = fallback
        if current != nil && value != nil {
            continuation = nil
            fallback = nil
        }
        lock.unlock()
        if let current, let value { current.resume(returning: value) }
    }

    @discardableResult
    func finish(_ value: Value) -> Bool {
        lock.lock()
        let current = continuation
        continuation = nil
        fallback = nil
        lock.unlock()
        guard let current else { return false }
        current.resume(returning: value)
        return true
    }
}

private struct CleanerSmartVisionResult: Sendable {
    var evidence = CleanerSmartEvidence()
    let ocrSucceeded: Bool
    let barcodeSucceeded: Bool
    var unverifiedVisualCategories: Set<CleanerSmartCategory> = []
}

private let cleanerSmartVisionQueue = DispatchQueue(
    label: "com.yaroconsulting.qrpermanent.smart-ocr", qos: .utility)

/// Avoid retaining an unlimited queue of pixel buffers if an OS model stalls.
/// Callers should use at most four concurrent requests, preferably sequential.
private final class CleanerSmartVisionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var outstanding = 0
    static let shared = CleanerSmartVisionGate()

    func reserve() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard outstanding < 4 else { return false }
        outstanding += 1
        return true
    }

    func release() {
        lock.lock(); defer { lock.unlock() }
        outstanding -= 1
    }
}

/// Avoid invoking a second model concurrently and cache only fixed-vocabulary
/// evidence outcomes for the lifetime of the app process, never OCR data.
private final class CleanerSmartModelGate: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var completed: [String: String] = [:]
    private let maxEntries = 64
    static let shared = CleanerSmartModelGate()

    func cached(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return completed[key]
    }

    func begin() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !running, completed.count < maxEntries else { return false }
        running = true
        return true
    }

    func end(key: String, output: String?) {
        lock.lock(); defer { lock.unlock() }
        // Only the fixed raw category identifier (or the explicit NONE sentinel)
        // is stored; never store the raw response from the model.
        if let output, completed.count < maxEntries { completed[key] = output }
        running = false
    }
}

extension CleanerSmartClassifier {
    /// Call with a readable native image/thumbnail (e.g. maximum side ~1500 px).
    /// The caller loads it via PhotoKit and may opt out of network downloads.
    /// No OCR observations, text or barcode payloads are passed back to the caller.
    static func classify(image: CGImage, requested: Set<CleanerSmartCategory>,
                         preferAppleIntelligence: Bool = true,
                         orientation: CGImagePropertyOrientation = .up) async -> CleanerSmartClassification {
        let visualNeeded = requested.intersection(CleanerSmartRules.visualCategories)
        let needsOCR = requested.contains { $0 != .qrCodes && !visualNeeded.contains($0) }
        let needsQR = requested.contains(.qrCodes)
        let unavailable = CleanerSmartVisionResult(ocrSucceeded: !needsOCR, barcodeSucceeded: !needsQR,
                                                    unverifiedVisualCategories: visualNeeded)
        guard !requested.isEmpty, !Task.isCancelled else {
            return CleanerSmartClassification(matches: [], ocrSucceeded: !needsOCR,
                barcodeSucceeded: !needsQR, usedAppleIntelligence: false,
                unverifiedVisualCategories: visualNeeded)
        }
        let visionGate = CleanerSmartVisionGate.shared
        guard visionGate.reserve() else {
            return CleanerSmartClassification(matches: [], ocrSucceeded: !needsOCR,
                barcodeSucceeded: !needsQR, usedAppleIntelligence: false,
                unverifiedVisualCategories: visualNeeded)
        }
        let result: CleanerSmartVisionResult = await withCheckedContinuation { continuation in
            let once = CleanerSmartDeadline(continuation, fallback: unavailable)
            // The serial queue may still be initializing a Vision model. A separate
            // cap bounds queue waiting; each actual image also gets its own deadline.
            #if targetEnvironment(simulator)
            let processingTimeout = 45.0
            let queueTimeout = 90.0
            #else
            let processingTimeout = 20.0
            let queueTimeout = 65.0
            #endif
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + queueTimeout) {
                once.finishFallback()
            }
            cleanerSmartVisionQueue.async {
                defer { visionGate.release() }
                guard once.pending else { return }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + processingTimeout) {
                    once.finishFallback()
                }
                // OCR text is confined to this closure's stack/lifetime.
                var recognized = ""
                var ocrOK = !needsOCR
                var qrOK = !needsQR
                var hasQR = false
                if needsOCR {
                    func recognize(_ level: VNRequestTextRecognitionLevel) -> String? {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = level
                        request.usesLanguageCorrection = level == .accurate
                        request.automaticallyDetectsLanguage = level == .accurate
                        #if targetEnvironment(simulator)
                        request.automaticallyDetectsLanguage = false
                        let supportedLanguages = (try? request.supportedRecognitionLanguages()) ?? []
                        let preferredLanguages = ["fr-FR", "en-US"].filter { supportedLanguages.contains($0) }
                        if !preferredLanguages.isEmpty { request.recognitionLanguages = preferredLanguages }
                        request.usesCPUOnly = true
                        #elseif os(macOS)
                        request.usesCPUOnly = true
                        #endif
                        let started = Date()
                        do {
                            try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([request])
                            let observations = request.results ?? []
                            #if DEBUG && targetEnvironment(simulator)
                            CleanerStageQA.record("smart-ocr-\(level == .fast ? "fast" : "accurate") lines=\(observations.count) seconds=\(Int(Date().timeIntervalSince(started)))")
                            #endif
                            return observations.prefix(300).compactMap {
                                $0.topCandidates(1).first.map { String($0.string.prefix(200)) }
                            }.joined(separator: "\n")
                        } catch {
                            #if DEBUG && targetEnvironment(simulator)
                            CleanerStageQA.record("smart-ocr-\(level == .fast ? "fast" : "accurate") error-code=\((error as NSError).code)")
                            #endif
                            return nil
                        }
                    }
                    // First pass: native fast OCR. A strong match is already a useful
                    // suggestion. Accurate OCR is reserved for missing/ambiguous cues.
                    let textCategories = requested.subtracting(visualNeeded).subtracting([.qrCodes])
                    if let fast = recognize(.fast) {
                        recognized = fast
                        let fastEvidence = CleanerSmartRules.evidence(for: fast, requested: requested, hasQR: false)
                        let stronglyMatched = Set(CleanerSmartRules.matches(fastEvidence).filter { $0.confidence == .high }.map(\.category))
                        ocrOK = textCategories.isSubset(of: stronglyMatched)
                        once.updateFallback(CleanerSmartVisionResult(evidence: fastEvidence,
                            ocrSucceeded: ocrOK, barcodeSucceeded: qrOK,
                            unverifiedVisualCategories: visualNeeded))
                    }
                    if !ocrOK && once.pending, let accurate = recognize(.accurate) {
                        recognized += "\n" + accurate
                        ocrOK = true
                    }
                }
                var evidence = CleanerSmartRules.evidence(for: recognized, requested: requested, hasQR: false)
                recognized = ""
                once.updateFallback(CleanerSmartVisionResult(evidence: evidence,
                    ocrSucceeded: ocrOK, barcodeSucceeded: qrOK,
                    unverifiedVisualCategories: visualNeeded))
                if needsQR && once.pending {
                    let request = VNDetectBarcodesRequest()
                    request.symbologies = [.qr]
                    #if targetEnvironment(simulator) || os(macOS)
                    request.usesCPUOnly = true
                    #endif
                    do {
                        try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]).perform([request])
                        // Never inspect the barcode's payloadStringValue.
                        hasQR = !(request.results ?? []).isEmpty
                        qrOK = true
                    } catch {}
                }
                if hasQR { evidence.add(.qrCodes, signal: "Vision verified QR shape", weight: 3) }
                once.updateFallback(CleanerSmartVisionResult(evidence: evidence,
                    ocrSucceeded: ocrOK, barcodeSucceeded: qrOK,
                    unverifiedVisualCategories: visualNeeded))
                var unverifiedVisual = visualNeeded
                if !visualNeeded.isEmpty && once.pending {
                    let request = VNClassifyImageRequest()
                    #if targetEnvironment(simulator) || os(macOS)
                    request.usesCPUOnly = true
                    #endif
                    do {
                        let supported = Set(try request.supportedIdentifiers().compactMap {
                            CleanerSmartRules.category(forVisualIdentifier: $0)
                        })
                        if !supported.isDisjoint(with: visualNeeded) {
                            try VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
                                .perform([request])
                            unverifiedVisual.subtract(supported)
                            for result in request.results ?? [] {
                                guard let category = CleanerSmartRules.category(forVisualIdentifier: result.identifier),
                                      visualNeeded.contains(category), result.confidence >= 0.30 else { continue }
                                // No result at any confidence can establish certainty
                                // that a photo contains handwriting; reflect only a suggestion.
                                let weight = result.confidence >= 0.70 ? 3 : 2
                                // Unique signal by category; highest-confidence
                                // observations appear first but don't inflate scores.
                                evidence.add(category, signal: "native image classification", weight: weight)
                            }
                        }
                    } catch {}
                }
                once.finish(CleanerSmartVisionResult(evidence: evidence,
                    ocrSucceeded: ocrOK, barcodeSucceeded: qrOK,
                    unverifiedVisualCategories: unverifiedVisual))
            }
        }
        var matches = CleanerSmartRules.matches(result.evidence)
        var usedAI = false
        if preferAppleIntelligence && result.ocrSucceeded && !Task.isCancelled {
            #if canImport(FoundationModels)
            if #available(iOS 26.0, macOS 26.0, *),
               let category = await onDeviceSuggestion(result.evidence) {
                matches.append(CleanerSmartMatch(category: category, confidence: .possible))
                usedAI = true
            }
            #endif
        }
        return CleanerSmartClassification(matches: matches,
            ocrSucceeded: result.ocrSucceeded, barcodeSucceeded: result.barcodeSucceeded,
            usedAppleIntelligence: usedAI,
            unverifiedVisualCategories: result.unverifiedVisualCategories)
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    private static func onDeviceSuggestion(_ evidence: CleanerSmartEvidence) async -> CleanerSmartCategory? {
        // Apple documents SystemLanguageModel.default as strictly on-device.
        // No PCC, external service or cloud-model fallback is used.
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        let candidates = CleanerSmartRules.modelCandidates(evidence)
        guard !candidates.isEmpty else { return nil }
        let sanitized = CleanerSmartRules.modelEvidence(evidence, candidates: candidates)
        let gate = CleanerSmartModelGate.shared
        if let cached = gate.cached(sanitized) {
            return CleanerSmartRules.parseModelResponse(cached, candidates: candidates)
        }
        guard gate.begin() else { return nil }
        return await withCheckedContinuation { continuation in
            let once = CleanerSmartDeadline(continuation)
            // Deterministic fallback remains snappy if the model is busy or
            // unavailable. Do not start a second request until this one ends.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) {
                once.finish(nil)
            }
            Task.detached(priority: .utility) {
                let allowed = candidates.map(\.rawValue).joined(separator: ", ")
                let instructions = "Return exactly one allowed category identifier if the fixed evidence suggests it, or NONE. Never infer private data, never explain, and do not invent facts."
                let session = LanguageModelSession(instructions: instructions)
                var accepted: CleanerSmartCategory?
                do {
                    let response = try await session.respond(to:
                        "Allowed: \(allowed).\nFixed semantic cues:\n\(sanitized)\nReturn an identifier or NONE.")
                    accepted = CleanerSmartRules.parseModelResponse(response.content, candidates: candidates)
                } catch {
                    // Unsupported language, asset download, or generation
                    // errors all retain the deterministic Vision suggestion.
                }
                gate.end(key: sanitized, output: accepted?.rawValue ?? "NONE")
                once.finish(accepted)
            }
        }
    }
    #endif
}
#endif
