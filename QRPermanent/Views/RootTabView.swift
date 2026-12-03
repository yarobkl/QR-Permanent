import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import VisionKit
import Vision
import ImageIO
import PencilKit
import QuickLook
import Compression
import CoreText
import Security

struct RootTabView: View {
    @Environment(\.locale) private var locale
    var body: some View {
        TabView {
            CreateView()
                .tabItem { Label(AppLanguage.text("Nouveau Code", locale: locale), systemImage: "plus") }

            CodesView()
                .tabItem { Label(AppLanguage.text("Mes Codes", locale: locale), systemImage: "qrcode") }

            PDFStudioView()
                .tabItem { Label(AppLanguage.text("Studio PDF", locale: locale), systemImage: "doc.text") }

            AboutView()
                .tabItem { Label(AppLanguage.text("Réglages", locale: locale), systemImage: "gearshape.fill").accessibilityIdentifier("tab.settings") }
        }
        .tint(.blue)
    }
}

private struct PDFStudioView: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importing = false
    @State private var advancedTool: StudioTool?
    @State private var signing = false
    @State private var fillingAndSigning = false
    @State private var libraryOpen = false
    @State private var scanning = false
    @State private var merging = false
    @State private var compressing = false
    @State private var extracting = false
    @State private var firstPage = 1
    @State private var lastPage = 1
    @State private var pendingPDF: PendingPDF?
    @State private var compressionResult: CompressionResult?
    @State private var compressionComparison: StudioCompressionComparison?
    @State private var comparisonInput: URL?
    @State private var documentPreview: URL?
    @State private var openedPDF: StudioOpenedPDF?
    @State private var scannedPDF: StudioOpenedPDF?
    @State private var compressionMode = 0
    @State private var targetKB = 1000
    @State private var customTarget = "1000"

    private var selectedTarget: Int? {
        guard compressionMode == 2 else { return nil }
        let raw = customTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard targetKB != 0 || raw.allSatisfy({ ($0.wholeNumberValue ?? 10) < 10 }) else { return nil }
        let size = targetKB == 0 ? Int(raw.compactMap { $0.wholeNumberValue }.map { String($0) }.joined()) : targetKB
        guard let size, (1...50_000).contains(size) else { return nil }
        return size * 1000
    }
    @State private var processing = false
    @State private var result: URL?
    @State private var error: String?
    @State private var compressionFailed = false
    var body: some View {
        NavigationStack {
            studioList
                .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: merging, onCompletion: handleImport)
                .sheet(isPresented: $libraryOpen) { StudioLibraryView() }
                .sheet(isPresented: $signing) { StudioSignatureView() }
                .sheet(isPresented: $fillingAndSigning) { StudioSignatureView(fillMode: true) }
                .sheet(item: $advancedTool) { mode in StudioConversionView(mode: mode) }
                .sheet(isPresented: $scanning, onDismiss: showScannedPDF) { scannerSheet }
                .sheet(item: $openedPDF) { StudioPDFReader(file: $0) }
                .sheet(item: $compressionComparison, onDismiss: cleanComparisonInput) {
                    StudioCompressionCompareView(comparison: $0)
                }
                .quickLookPreview($documentPreview)
                .alert(LocalizedStringKey(compressionFailed ? "Compression impossible" : "Impossible de traiter le document"), isPresented: errorPresented) {
                    Button("OK") { error = nil; compressionFailed = false }
                } message: {
                    Text(error ?? "")
                }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { error != nil }, set: { if !$0 { error = nil; compressionFailed = false } })
    }

    private var studioList: some View {
        ScrollViewReader { proxy in
            List {
                librarySection
                pdfToolsSection
                documentResultSection
                compressionSection
                conversionSection
                wordAndSignatureSection
            }
            .disabled(processing)
            .listStyle(.insetGrouped)
            .onChange(of: pendingPDF?.url) { _, newValue in
                guard newValue != nil else { return }
                if reduceMotion { proxy.scrollTo("studio-compression", anchor: .top) }
                else { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("studio-compression", anchor: .top) } }
            }
        }
        .navigationTitle(Text(verbatim: AppLanguage.text("Studio PDF", locale: locale)))
    }

    @ViewBuilder
    private var librarySection: some View {
        Section("Bibliothèque") {
            Button { libraryOpen = true } label: { tool("Mes documents", "Bibliothèque locale", "folder.fill") }
        }
    }

    @ViewBuilder
    private var pdfToolsSection: some View {
        Section("Outils PDF") {
            Button { fillingAndSigning = true } label: {
                tool("Remplir et signer", "Champs, signature et date", "character.cursor.ibeam")
            }.accessibilityIdentifier("studio-fill-sign")
            Button { scanning = true } label: {
                tool("Scanner un document", "Photo vers PDF", "doc.viewfinder")
            }.disabled(!VNDocumentCameraViewController.isSupported)
            Button { compressing = false; extracting = false; merging = true; importing = true } label: {
                tool("Fusionner des PDF", "Regroupez plusieurs fichiers", "doc.on.doc")
            }
            Button { compressing = false; extracting = false; merging = false; importing = true } label: {
                tool("Ouvrir le fichier", "Lire, annoter et partager", "folder")
            }
            Button(action: choosePDFForCompression) {
                tool("Réduire le poids d’un PDF", "Aperçu et poids avant validation", "arrow.down.right.and.arrow.up.left")
            }
        }
    }

    @ViewBuilder
    private var documentResultSection: some View {
        if let result {
            Section("Document prêt") {
                if let compressionResult {
                    LabeledContent("Avant", value: pdfSize(compressionResult.originalBytes))
                    LabeledContent("Après", value: pdfSize(compressionResult.outputBytes))
                    if compressionResult.savedBytes > 0 {
                        Text("Poids du PDF réduit").font(.subheadline.weight(.semibold))
                        Text("Économie : \(compressionResult.savedPercent) · \(pdfSize(compressionResult.savedBytes))")
                            .foregroundStyle(.green)
                    } else {
                        Text(LocalizedStringKey(compressionResult.alreadyWithinTarget ? "Le PDF respecte déjà la taille maximale. L’original est conservé." : "Aucune réduction possible avec ce réglage. Le PDF d’origine est conservé."))
                            .foregroundStyle(.secondary)
                    }
                    if compressionResult.missedTarget {
                        Text("La limite de \(pdfSize(compressionResult.targetBytes ?? 0)) n’a pas été atteinte.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button { documentPreview = result } label: {
                        Label(LocalizedStringKey(compressionResult.savedBytes > 0 ? "Voir le PDF compressé" : "Voir le PDF conservé"), systemImage: "eye")
                    }
                }
                if compressionResult == nil {
                    Button { openedPDF = StudioOpenedPDF(url: result, title: AppLanguage.text("Document PDF", locale: locale)) } label: {
                        Label("Ouvrir le document", systemImage: "doc.text.magnifyingglass")
                    }
                }
                ShareLink(item: result) { Label("Partager ou enregistrer", systemImage: "square.and.arrow.up") }
                StudioLibrarySaveButton(urls: [result])
            }
        }
    }

    @ViewBuilder
    private var compressionSection: some View {
        Section("Compression et pages") {
            Picker("Mode", selection: $compressionMode) {
                Text("Compression recommandée").tag(0)
                Text("Taille maximale").tag(2)
                Text("Compression forte · objectif −80 %").tag(3)
            }
            .disabled(processing)

            if compressionMode == 2 {
                Picker("Limite", selection: $targetKB) {
                    Text("500 Ko").tag(500)
                    Text("1 Mo").tag(1000)
                    Text("2 Mo").tag(2000)
                    Text("Autre").tag(0)
                }
                .pickerStyle(.segmented)
                .disabled(processing)
                if targetKB == 0 {
                    HStack {
                        TextField("Taille maximale", text: $customTarget)
                            .keyboardType(.numberPad)
                            .accessibilityLabel("Taille maximale en kilo-octets")
                        Text("Ko").foregroundStyle(.secondary)
                    }
                    .disabled(processing)
                    if selectedTarget == nil {
                        Text("Saisis une taille entre 1 et 50 000 Ko.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }

            if compressionMode == 0 {
                Text("Réduit le poids en privilégiant la lisibilité et le texte sélectionnable. L’original reste intact.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Si nécessaire, les pages peuvent être converties en images. La qualité peut baisser et le texte sélectionnable, les liens et les formulaires peuvent disparaître. Une compression peut invalider une signature numérique.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            compressionControls.id("studio-compression")
            Stepper("Première page : \(firstPage)", value: $firstPage, in: 1...10000)
            Stepper("Dernière page : \(lastPage)", value: $lastPage, in: firstPage...max(firstPage, 10000))
            Button { merging = false; compressing = false; extracting = true; importing = true } label: {
                tool("Extraire les pages", "Créer un nouveau PDF", "scissors")
            }
        }
    }

    @ViewBuilder
    private var compressionControls: some View {
        if let pendingPDF {
            Button { documentPreview = pendingPDF.url } label: {
                HStack(spacing: 12) {
                    Image(uiImage: pendingPDF.thumbnail)
                        .resizable().scaledToFit().frame(width: 56, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pendingPDF.name).font(.headline).lineLimit(2)
                        Text("Poids d’origine : \(pdfSize(pendingPDF.bytes))")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Label("Aperçu du PDF", systemImage: "eye")
                            .font(.footnote)
                    }
                }
            }
            if processing {
                ProgressView("Compression en cours…")
            } else {
                let alreadyWithinLimit = selectedTarget.map { pendingPDF.bytes <= $0 } ?? false
                if alreadyWithinLimit {
                    Text("Ce PDF respecte déjà la taille maximale.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button(LocalizedStringKey(alreadyWithinLimit ? "Utiliser le PDF tel quel" : "Compresser maintenant"), action: startCompression)
                    .fontWeight(.semibold)
                    .disabled(compressionMode == 2 && selectedTarget == nil)
                Button("Annuler la sélection", role: .cancel, action: discardPendingPDF)
            }
        } else {
            Button(action: choosePDFForCompression) {
                tool("Choisir un PDF à compresser", "Aperçu et poids avant validation", "arrow.down.right.and.arrow.up.left")
            }
        }
    }

    private func choosePDFForCompression() {
        merging = false
        extracting = false
        compressing = true
        importing = true
    }

    private struct PendingPDF {
        let url: URL
        let name: String
        let bytes: Int
        let thumbnail: UIImage
    }

    private struct CompressionResult {
        let originalBytes: Int
        let outputBytes: Int
        let targetBytes: Int?
        var missedTarget: Bool { targetBytes.map { outputBytes > $0 } ?? false }
        var alreadyWithinTarget: Bool { targetBytes.map { originalBytes <= $0 } ?? false }
        var savedBytes: Int { max(0, originalBytes - outputBytes) }
        var savedPercent: String {
            (Double(savedBytes) / Double(max(1, originalBytes))).formatted(.percent.precision(.fractionLength(0...1)))
        }
    }

    private func pdfSize(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.includesActualByteCount = true
        return formatter.string(fromByteCount: Int64(bytes))
    }

    private func prepareCompression(_ url: URL) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let maxBytes = 50_000_000
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
            throw CocoaError(.fileReadTooLarge)
        }
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        var data = Data()
        while data.count <= maxBytes {
            let size = min(1_048_576, maxBytes + 1 - data.count)
            guard let chunk = try stream.read(upToCount: size), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
        guard let document = PDFDocument(data: data), !document.isLocked, !document.isEncrypted,
              document.pageCount > 0, let firstPage = document.page(at: 0) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard document.pageCount <= 100 else { throw CocoaError(.fileReadTooLarge) }

        let thumbnail = firstPage.thumbnail(of: CGSize(width: 112, height: 144), for: .mediaBox)
        let component = url.lastPathComponent
        let name = component.isEmpty || component == "." || component == ".." ? "Document.pdf" : component
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let copy = folder.appendingPathComponent(name, isDirectory: false)
        do {
            try data.write(to: copy, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        discardPendingPDF()
        pendingPDF = PendingPDF(url: copy, name: name, bytes: data.count, thumbnail: thumbnail)
        result = nil
        compressionResult = nil
    }

    private func discardPendingPDF() {
        if let pendingPDF {
            try? FileManager.default.removeItem(at: pendingPDF.url.deletingLastPathComponent())
        }
        pendingPDF = nil
    }

    private func cleanComparisonInput() {
        guard let comparisonInput else { return }
        try? FileManager.default.removeItem(at: comparisonInput.deletingLastPathComponent())
        self.comparisonInput = nil
    }

    private func startCompression() {
        guard let pendingPDF, !processing else { return }
        let input = pendingPDF.url
        let mode = compressionMode
        let target = mode == 3 ? max(1, pendingPDF.bytes / 5) : selectedTarget
        guard mode != 2 || target != nil else { return }
        processing = true
        Task { @MainActor in
            defer { processing = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    let original = try Data(contentsOf: input)
                    let optimized = try PDFCompressionEngine.compress(original, mode: mode, quality: 0.65, target: target ?? 0)
                    return optimized.count < original.count ? optimized : original
                }.value
                try saveData(output)
                let outcome = CompressionResult(originalBytes: pendingPDF.bytes, outputBytes: output.count,
                                                targetBytes: target)
                compressionResult = outcome
                if let result {
                    let sizes = AppLanguage.format("Avant : %@ · Après : %@", locale: locale, pdfSize(outcome.originalBytes), pdfSize(outcome.outputBytes))
                    var details = outcome.savedBytes > 0 ? AppLanguage.text("Poids du PDF réduit", locale: locale) + "\n" + AppLanguage.format("Économie : %@ · %@", locale: locale, outcome.savedPercent, pdfSize(outcome.savedBytes)) : AppLanguage.text("Aucune réduction possible avec ce réglage. Le PDF d’origine est conservé.", locale: locale)
                    if outcome.alreadyWithinTarget { details = AppLanguage.text("Le PDF respecte déjà la taille maximale. L’original est conservé.", locale: locale) }
                    if outcome.missedTarget, let target { details += " " + AppLanguage.format("Limite de %@ non atteinte.", locale: locale, pdfSize(target)) }
                    cleanComparisonInput()
                    comparisonInput = input
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { self.pendingPDF = nil }
                    compressionComparison = StudioCompressionComparison(original: input, output: result,
                        title: AppLanguage.text(outcome.savedBytes > 0 ? "PDF compressé" : "PDF conservé", locale: locale),
                        detail: sizes + "\n" + details)
                }
            } catch is CancellationError {
                return
            } catch {
                compressionFailed = true
                self.error = AppLanguage.text("La compression a échoué. Votre PDF d’origine n’a pas été modifié. Vérifiez le fichier et réessayez.", locale: locale)
            }
        }
    }

    @ViewBuilder
    private var conversionSection: some View {
        Section("Conversion et reconnaissance") {
            Button { advancedTool = .ocr } label: { tool("Extraire le texte", "OCR local", "text.viewfinder") }
            Button { advancedTool = .imagesToPDF } label: { tool("Images vers PDF", "JPG, PNG, HEIC", "photo.on.rectangle") }
            Button { advancedTool = .pdfToImages } label: { tool("PDF vers images", "Pages en JPEG", "photo") }
        }
    }

    @ViewBuilder
    private var wordAndSignatureSection: some View {
        Section("Documents Word et signature") {
            Button { advancedTool = .wordToPDF } label: { tool("Word vers PDF", "Conversion du texte DOCX", "doc.richtext") }
            Button { advancedTool = .pdfToWord } label: { tool("PDF vers Word", "Texte éditable DOCX", "doc.text") }
            Button { signing = true } label: { tool("Signer un document", "Signature manuscrite", "signature") }
        }
    }

    private func handleImport(_ response: Result<[URL], Error>) {
        do {
            let urls = try response.get()
            guard let first = urls.first else { return }
            if compressing {
                try prepareCompression(first)
                return
            }
            if !merging && !extracting {
                let data = try StudioConversionEngine.read(first, remaining: 50_000_000)
                _ = try StudioConversionEngine.pdf(data)
                let title = first.deletingPathExtension().lastPathComponent
                let copy = try StudioConversionEngine.export(data, ext: "pdf", name: title.isEmpty ? "Document" : title)
                result = copy
                compressionResult = nil
                openedPDF = StudioOpenedPDF(url: copy, title: title.isEmpty ? AppLanguage.text("Document PDF", locale: locale) : title)
                return
            }
            let output = PDFDocument()
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if extracting && (firstPage > lastPage || lastPage > doc.pageCount) {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let range = extracting ? (firstPage - 1)..<lastPage : 0..<doc.pageCount
                for index in range {
                    guard let page = doc.page(at: index)?.copy() as? PDFPage else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    output.insert(page, at: output.pageCount)
                }
            }
            try save(output)
        } catch { self.error = studioError(error, locale: locale) }
    }

    private var scannerSheet: some View {
        PDFDocumentScanner { scan in
            defer { scanning = false }
            guard let scan else { return }
            do {
                let document = PDFDocument()
                for index in 0..<scan.pageCount {
                    guard let page = PDFPage(image: scan.imageOfPage(at: index)) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    document.insert(page, at: document.pageCount)
                }
                guard let data = document.dataRepresentation(), document.pageCount > 0 else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let url = try StudioConversionEngine.export(data, ext: "pdf", name: "Document-numérisé")
                result = url
                compressionResult = nil
                scannedPDF = StudioOpenedPDF(url: url, title: AppLanguage.text("Document numérisé", locale: locale))
            } catch { self.error = studioError(error, locale: locale) }
        } failure: { failure in
            scanning = false
            error = studioError(failure, locale: locale)
        }
    }

    private func showScannedPDF() {
        guard let scannedPDF else { return }
        self.scannedPDF = nil
        openedPDF = scannedPDF
    }

    private func tool(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.blue).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 8)
    }
    private func save(_ document: PDFDocument) throws {
        guard document.pageCount > 0, let data = document.dataRepresentation() else {
            throw CocoaError(.fileWriteUnknown)
        }
        try saveData(data)
        if let result {
            openedPDF = StudioOpenedPDF(url: result, title: AppLanguage.text(extracting ? "Pages extraites" : "PDF fusionné", locale: locale))
        }
    }
    private func saveData(_ data: Data) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        result = url
        compressionResult = nil
    }
}

private struct StudioCompressionComparison: Identifiable {
    let original: URL
    let output: URL
    let title: String
    let detail: String
    var id: URL { output }
}

private struct StudioCompressionCompareView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var after = true
    @State private var page = 0
    private let original: PDFDocument?
    private let output: PDFDocument?
    let comparison: StudioCompressionComparison

    init(comparison: StudioCompressionComparison) {
        self.comparison = comparison
        original = PDFDocument(url: comparison.original)
        output = PDFDocument(url: comparison.output)
    }

    private var pageCount: Int { min(original?.pageCount ?? 0, output?.pageCount ?? 0) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Text(verbatim: comparison.detail)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                Picker("Comparer la compression", selection: $after) {
                    Text("Avant").tag(false)
                    Text("Après").tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal)
                .accessibilityIdentifier("qr-compression-compare")
                if let document = after ? output : original, pageCount > 0 {
                    Stepper(value: $page, in: 0...(pageCount - 1)) {
                        Text("Page \(page + 1) sur \(pageCount)")
                    }.padding(.horizontal)
                    StudioCompressionPage(document: document, page: page)
                } else {
                    ContentUnavailableView("Impossible de traiter le document", systemImage: "doc")
                }
                StudioLibrarySaveButton(urls: [comparison.output]).padding(.bottom)
            }
            .navigationTitle(comparison.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: comparison.output) {
                        Label("Partager le fichier", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }
}

private struct StudioCompressionPage: UIViewRepresentable {
    let document: PDFDocument
    let page: Int
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.autoScales = true
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document {
            view.document = document
            view.autoScales = true
        }
        if let target = document.page(at: page), view.currentPage !== target { view.go(to: target) }
    }
}

private struct StudioOpenedPDF: Identifiable {
    let url: URL
    let title: String
    let detail: String?
    let others: [URL]
    var id: URL { url }

    init(url: URL, title: String, detail: String? = nil, others: [URL] = []) {
        self.url = url
        self.title = title
        self.detail = detail
        self.others = others
    }
}

private struct StudioPDFReader: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIndex = 0
    @State private var editor: StudioOpenedPDF?
    @State private var pageRewrite: StudioOpenedPDF?
    @State private var fillCopy: StudioOpenedPDF?
    @State private var editedCopy: StudioOpenedPDF?
    let file: StudioOpenedPDF

    @State private var additionalCopies: [URL] = []
    private var files: [URL] { [file.url] + file.others + additionalCopies }
    private var currentURL: URL { files[selectedIndex] }
    private var isEditedCopy: Bool { additionalCopies.contains(currentURL) }
    private func switchToEditedCopy() {
        guard let editedCopy else { return }
        additionalCopies.append(editedCopy.url)
        selectedIndex = files.count - 1
        self.editedCopy = nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isEditedCopy {
                    Text("Copie modifiée. Le PDF d’origine reste intact.").font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                } else if let detail = file.detail {
                    Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                if files.count > 1 {
                    Picker("Document", selection: $selectedIndex) {
                        ForEach(files.indices, id: \.self) { index in
                            Text(files[index].lastPathComponent).tag(index)
                        }
                    }.padding(.horizontal)
                }
                if currentURL.pathExtension.lowercased() == "pdf" {
                    StudioReadOnlyPDFView(url: currentURL)
                } else {
                    StudioQuickLookView(url: currentURL)
                }
            }
            .navigationTitle(isEditedCopy ? AppLanguage.text("PDF modifié", locale: locale) : file.title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $editor, onDismiss: switchToEditedCopy) { editing in
                StudioPDFTextEditor(file: editing) { editedCopy = $0 }
            }
            .sheet(item: $fillCopy) { editing in
                StudioSignatureView(fillMode: true, startingPDF: editing.url)
            }
            .sheet(item: $pageRewrite, onDismiss: switchToEditedCopy) { editing in
                StudioPDFPageRewriteView(file: editing) { editedCopy = $0 }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: currentURL) {
                        Label("Partager le fichier", systemImage: "square.and.arrow.up")
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if currentURL.pathExtension.lowercased() == "pdf" {
                        Menu("Modifier", systemImage: "square.and.pencil") {
                            Button("Remplir et signer", systemImage: "character.cursor.ibeam") {
                                fillCopy = StudioOpenedPDF(url: currentURL, title: file.title)
                            }
                            Button("Annoter le PDF", systemImage: "text.bubble") {
                                editor = StudioOpenedPDF(url: currentURL, title: file.title)
                            }
                            Button("Réécrire le texte d’une page", systemImage: "doc.text.viewfinder") {
                                pageRewrite = StudioOpenedPDF(url: currentURL, title: file.title)
                            }
                        }
                        Spacer()
                    }
                    StudioLibrarySaveButton(urls: [currentURL])
                    if files.count > 1 {
                        Spacer()
                        ShareLink(items: files) { Text("Tout partager") }
                    }
                }
            }
        }
    }
}

private struct StudioPDFTextEditor: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    let file: StudioOpenedPDF
    let onSave: (StudioOpenedPDF) -> Void
    @State private var document: PDFDocument?
    @State private var selection: PDFAnnotation?
    @State private var editRevision = 0
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ajoutez ou modifiez un bloc de texte sur la page. Le texte déjà imprimé dans le PDF et les scans ne sont pas réécrits.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                TextField("Texte à ajouter", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...4).padding(.horizontal)
                if let document {
                    StudioPDFTextCanvas(document: document, text: text, revision: editRevision) { annotation in
                        selection = annotation
                        text = annotation.contents ?? ""
                    }
                    HStack {
                        if selection != nil {
                            Button("Appliquer le texte") { applyText() }
                                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Spacer()
                            Button("Retirer", role: .destructive) {
                                if let selection { selection.page?.removeAnnotation(selection) }
                                selection = nil
                                editRevision += 1
                                text = ""
                            }
                        } else {
                            Text("Saisissez votre texte puis touchez la page.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.padding(.horizontal)
                }
            }
            .navigationTitle("Modifier le PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer") { saveCopy() }.disabled(document == nil) }
            }
            .onAppear {
                if document == nil {
                    document = PDFDocument(url: file.url)
                    if document == nil { error = AppLanguage.text("Impossible d’ouvrir ce PDF.", locale: locale) }
                }
            }
            .alert("Modification impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }

    private func applyText() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            selection?.contents = String(value.prefix(1200))
            editRevision += 1
        }
    }

    private func saveCopy() {
        do {
            applyText()
            guard let data = document?.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
            let output = try StudioConversionEngine.export(data, ext: "pdf", name: "Document-modifie")
            onSave(StudioOpenedPDF(url: output, title: AppLanguage.text("PDF modifié", locale: locale)))
            dismiss()
        } catch { self.error = studioError(error, locale: locale) }
    }
}

private struct StudioPDFPageRewriteView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    let file: StudioOpenedPDF
    let onSave: (StudioOpenedPDF) -> Void
    @State private var original: Data?
    @State private var pages = 1
    @State private var pageNumber = 1
    @State private var text = ""
    @State private var loadedFromScan = false
    @State private var busy = false
    @State private var askReplace = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Cette option reconstruit la page choisie en texte modifiable, puis l’insère dans une copie du PDF. Images, mise en page et annotations de cette page ne sont pas conservées. Le PDF d’origine reste intact.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Stepper("Page \(pageNumber) sur \(pages)", value: $pageNumber, in: 1...pages)
                        .disabled(original == nil)
                    Button("Charger le texte de la page", systemImage: "text.viewfinder", action: loadText)
                        .disabled(original == nil)
                    if busy { ProgressView("Traitement sur l’iPhone…") }
                }
                if !text.isEmpty {
                    Section("Texte à modifier") {
                        if loadedFromScan {
                            Text("Texte lu à partir du scan. Vérifie les erreurs avant de continuer.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        TextEditor(text: $text).frame(minHeight: 220)
                        Button("Remplacer la page dans une copie", systemImage: "doc.on.doc") { askReplace = true }
                            .fontWeight(.semibold)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Réécrire une page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() }.disabled(busy) } }
            .task { await loadOriginal() }
            .onChange(of: pageNumber) { _, _ in text = ""; loadedFromScan = false }
            .confirmationDialog("Créer une copie avec cette page réécrite ?", isPresented: $askReplace, titleVisibility: .visible) {
                Button("Créer la copie") { saveCopy() }
            } message: {
                Text("Les autres pages restent en place. La page réécrite n’aura pas la mise en page originale.")
            }
            .alert("Réécriture impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(busy)
    }

    @MainActor private func loadOriginal() async {
        guard original == nil, !busy else { return }
        busy = true
        defer { busy = false }
        let url = file.url
        do {
            let source = try await Task.detached(priority: .userInitiated) {
                let bytes = try StudioConversionEngine.read(url, remaining: 50_000_000)
                let count = try StudioConversionEngine.pdf(bytes).pageCount
                return (bytes, count)
            }.value
            original = source.0
            pages = source.1
        } catch { self.error = studioError(error, locale: locale) }
    }

    private func loadText() {
        guard let original, !busy else { return }
        let index = pageNumber - 1
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let contents = try await Task.detached(priority: .userInitiated) {
                    let document = try StudioConversionEngine.pdf(original)
                    guard let page = document.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                    let native = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !native.isEmpty { return (native, false) }
                    let recognized = try StudioConversionEngine.recognize(StudioConversionEngine.thumbnail(page))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !recognized.isEmpty else { throw StudioWordError.noText }
                    return (recognized, true)
                }.value
                guard contents.0.utf16.count <= 150_000 else { throw CocoaError(.fileReadTooLarge) }
                text = contents.0
                loadedFromScan = contents.1
            } catch { self.error = studioError(error, locale: locale) }
        }
    }

    private func saveCopy() {
        guard let original, !busy else { return }
        let replacement = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty else { return }
        let index = pageNumber - 1
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let destination = try StudioConversionEngine.pdf(original)
                    let newPages = try StudioConversionEngine.pdf(StudioWordEngine.makePDF(replacement))
                    guard index >= 0, index < destination.pageCount,
                          destination.pageCount - 1 + newPages.pageCount <= 100 else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    destination.removePage(at: index)
                    for i in 0..<newPages.pageCount {
                        guard let copy = newPages.page(at: i)?.copy() as? PDFPage else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        destination.insert(copy, at: index + i)
                    }
                    guard let data = destination.dataRepresentation(),
                          let verified = PDFDocument(data: data), verified.pageCount == destination.pageCount else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    return try StudioConversionEngine.export(data, ext: "pdf", name: "Texte-recrit")
                }.value
                onSave(StudioOpenedPDF(url: url, title: AppLanguage.text("PDF réécrit", locale: locale)))
                dismiss()
            } catch { self.error = studioError(error, locale: locale) }
        }
    }
}

private struct StudioPDFTextCanvas: UIViewRepresentable {
    let document: PDFDocument
    let text: String
    let revision: Int
    let onSelect: (PDFAnnotation) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        if view.document !== document { view.document = document; view.autoScales = true }
        view.documentView?.setNeedsDisplay()
    }

    final class Coordinator: NSObject {
        var parent: StudioPDFTextCanvas
        init(_ parent: StudioPDFTextCanvas) { self.parent = parent }
        @objc func tap(_ sender: UITapGestureRecognizer) {
            guard let view = sender.view as? PDFView else { return }
            let location = sender.location(in: view)
            guard let page = view.page(for: location, nearest: false) else { return }
            let p = view.convert(location, to: page)
            if let existing = page.annotation(at: p), existing.type == "FreeText" {
                parent.onSelect(existing)
                return
            }
            let text = parent.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let box = page.bounds(for: view.displayBox).standardized
            guard box.width > 24, box.height > 24 else { return }
            let width = min(230, box.width - 8)
            let height = min(72, box.height - 8)
            let x = min(max(box.minX + 4, p.x), box.maxX - 4 - width)
            let y = min(max(box.minY + 4, p.y - height), box.maxY - 4 - height)
            let annotation = PDFAnnotation(bounds: CGRect(x: x, y: y, width: width, height: height), forType: .freeText, withProperties: nil)
            annotation.contents = String(text.prefix(1200))
            annotation.font = .systemFont(ofSize: 13)
            annotation.fontColor = .black
            annotation.color = .clear
            page.addAnnotation(annotation)
            view.annotationsChanged(on: page)
            view.documentView?.setNeedsDisplay()
            parent.onSelect(annotation)
        }
    }
}

private struct StudioQuickLookView: UIViewControllerRepresentable {
    let url: URL

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }
}

private struct StudioReadOnlyPDFView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url {
            view.document = PDFDocument(url: url)
            view.autoScales = true
        }
    }
}

private struct PDFDocumentScanner: UIViewControllerRepresentable {
    let completion: (VNDocumentCameraScan?) -> Void
    let failure: (Error) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: PDFDocumentScanner
        init(parent: PDFDocumentScanner) { self.parent = parent }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { parent.completion(scan) }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.completion(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.failure(error) }
    }
}

private enum PDFCompressionEngine {
    nonisolated static func compress(_ original: Data, mode: Int, quality: Double, target: Int) throws -> Data {
        guard let document = PDFDocument(data: original), !document.isLocked, !document.isEncrypted,
              document.pageCount > 0, document.pageCount <= 100 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if mode == 0 { return optimizedWithText(document, original: original) }
        if (mode == 2 || mode == 3) && original.count <= target { return original }
        let attempts: [(CGFloat, CGFloat)]
        if mode == 3 {
            attempts = [(1800, 0.78), (1440, 0.66), (1120, 0.55),
                        (960, 0.45), (800, 0.36), (700, 0.30)]
        } else if mode == 2 {
            attempts = [(1800, 0.85), (1600, 0.65), (1200, 0.55), (900, 0.35), (650, 0.25)]
        } else {
            attempts = [(quality > 0.8 ? 1800 : quality > 0.5 ? 1400 : 900, CGFloat(quality))]
        }
        let aimsForTarget = mode == 2 || mode == 3
        var best = aimsForTarget ? optimizedWithText(document, original: original) : original
        if aimsForTarget && best.count <= target { return best }
        var firstRasterError: Error?
        var hadValidRaster = false
        for (limit, q) in attempts {
            try Task.checkCancellation()
            let candidate: Data
            do { candidate = try rasterize(document, limit: limit, quality: q) }
            catch is CancellationError { throw CancellationError() }
            catch {
                if firstRasterError == nil { firstRasterError = error }
                continue
            }
            hadValidRaster = true
            if candidate.count < best.count { best = candidate }
            if aimsForTarget && best.count <= target { break }
        }
        if !hadValidRaster && best.count >= original.count, let firstRasterError { throw firstRasterError }
        return best
    }

    nonisolated private static func optimizedWithText(_ document: PDFDocument, original: Data) -> Data {
        let options: [PDFDocumentWriteOption: Any] = [
            .optimizeImagesForScreenOption: true,
            .saveImagesAsJPEGOption: true
        ]
        guard let candidate = document.dataRepresentation(options: options), candidate.count < original.count,
              let verified = PDFDocument(data: candidate), verified.pageCount == document.pageCount,
              verified.string == document.string else { return original }
        return candidate
    }

    nonisolated private static func rasterize(_ document: PDFDocument, limit: CGFloat, quality: CGFloat) throws -> Data {
        let buffer = NSMutableData()
        var defaultBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: buffer as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var closed = false
        defer { if !closed { pdf.closePDF() } }
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = document.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                let bounds = page.bounds(for: .mediaBox)
                guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
                      bounds.width <= 14400, bounds.height <= 14400 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let factor = min(2, limit / max(bounds.width, bounds.height))
                let size = CGSize(width: max(1, bounds.width * factor), height: max(1, bounds.height * factor))
                let thumb = page.thumbnail(of: size, for: .mediaBox)
                guard let jpeg = thumb.jpegData(compressionQuality: quality),
                      let provider = CGDataProvider(data: jpeg as CFData),
                      let compressedImage = CGImage(jpegDataProviderSource: provider, decode: nil,
                                                    shouldInterpolate: true, intent: .defaultIntent) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                var box = CGRect(origin: .zero, size: bounds.size)
                let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                pdf.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                pdf.draw(compressedImage, in: box)
                pdf.endPDFPage()
            }
        }
        pdf.closePDF()
        closed = true
        let data = buffer as Data
        guard let candidate = PDFDocument(data: data), candidate.pageCount == document.pageCount else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}


private enum StudioTool: String, Identifiable, Sendable {
    case ocr, imagesToPDF, pdfToImages, wordToPDF, pdfToWord
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .ocr: return "Extraire le texte"
        case .imagesToPDF: return "Images vers PDF"
        case .pdfToImages: return "PDF vers images"
        case .wordToPDF: return "Word vers PDF"
        case .pdfToWord: return "PDF vers Word"
        }
    }
}

private struct StudioConversionView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    let mode: StudioTool
    @State private var importing = false
    @State private var busy = false
    @State private var error: String?
    @State private var text = ""
    @State private var outputs: [URL] = []
    @State private var sourceName: String?
    @State private var convertedPreview: StudioOpenedPDF?
    var body: some View {
        NavigationStack {
            List {
                if mode == .wordToPDF || mode == .pdfToWord {
                    Section {
                        Text("Conversion locale du texte. Les images, tableaux, en-têtes, pieds de page et la mise en page complexe ne sont pas reproduits. Pour les PDF scannés, le texte est reconnu par OCR. L’original reste intact.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("Choisir les fichiers", systemImage: "folder") { importing = true }.disabled(busy)
                if let sourceName { LabeledContent("Original", value: sourceName) }
                if busy { ProgressView("Traitement local…") }
                if !text.isEmpty {
                    Section("Texte reconnu") {
                        Text(text).textSelection(.enabled)
                        ShareLink(item: text) { Label("Partager le texte", systemImage: "square.and.arrow.up") }
                        Button("Copier") { UIPasteboard.general.string = text }
                    }
                }
                if !outputs.isEmpty {
                    Section("Résultats") {
                        ShareLink(items: outputs) { Label("Partager les fichiers", systemImage: "square.and.arrow.up") }
                        StudioLibrarySaveButton(urls: outputs)
                        ForEach(outputs, id: \.self) { url in
                            Button {
                                convertedPreview = StudioOpenedPDF(url: url, title: url.lastPathComponent, detail: sourceName.map { AppLanguage.format("Original : %@", locale: locale, $0) })
                            } label: { Label(url.lastPathComponent, systemImage: "eye") }
                        }
                    }
                }
            }
            .navigationTitle(mode.title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() }.disabled(busy) } }
            .fileImporter(isPresented: $importing, allowedContentTypes: mode == .wordToPDF ? [UTType(filenameExtension: "docx") ?? .data] : mode == .imagesToPDF ? [.image] : mode == .ocr ? [.pdf, .image] : [.pdf], allowsMultipleSelection: mode == .imagesToPDF) { response in
                do {
                    let urls = try response.get()
                    guard let first = urls.first, urls.count <= 30 else { throw CocoaError(.fileReadTooLarge) }
                    let inputLabel = urls.count == 1 ? first.lastPathComponent : AppLanguage.format("%lld fichiers", locale: locale, Int64(urls.count))
                    sourceName = inputLabel
                    let operation = mode
                    busy = true
                    outputs = []
                    text = ""
                    Task {
                        defer { busy = false }
                        do {
                            let outcome = try await Task.detached(priority: .userInitiated) {
                                try StudioConversionEngine.process(urls, mode: operation)
                            }.value
                            text = outcome.text
                            outputs = outcome.urls
                            if let firstOutput = outcome.urls.first {
                                convertedPreview = StudioOpenedPDF(url: firstOutput, title: firstOutput.lastPathComponent,
                                                                   detail: AppLanguage.format("Original : %@", locale: locale, inputLabel),
                                                                   others: Array(outcome.urls.dropFirst()))
                            }
                        } catch { self.error = studioError(error, locale: locale) }
                    }
                } catch { self.error = studioError(error, locale: locale) }
            }
            .sheet(item: $convertedPreview) { StudioPDFReader(file: $0) }
            .alert("Traitement impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(busy)
    }
}

private enum StudioConversionEngine {
    static func read(_ url: URL, remaining: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= remaining else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: url)
        guard data.count <= remaining else { throw CocoaError(.fileReadTooLarge) }
        return data
    }
    static func export(_ data: Data, ext: String, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("QRStudio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name).appendingPathExtension(ext)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
    static func image(_ data: Data) throws -> UIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return UIImage(cgImage: image)
    }
    static func pdf(_ data: Data) throws -> PDFDocument {
        guard let doc = PDFDocument(data: data), !doc.isLocked, !doc.isEncrypted, doc.pageCount > 0, doc.pageCount <= 100 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return doc
    }
    static func thumbnail(_ page: PDFPage) throws -> UIImage {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let scale = min(3, 2400 / max(bounds.width, bounds.height))
        return page.thumbnail(of: CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale)), for: .mediaBox)
    }
    static func recognize(_ image: UIImage) throws -> String {
        guard let cg = image.cgImage else { throw CocoaError(.fileReadCorruptFile) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["fr-FR", "en-US"]
        try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
    static func process(_ urls: [URL], mode: StudioTool) throws -> (text: String, urls: [URL]) {
        var remaining = 50_000_000
        var data: [Data] = []
        for url in urls {
            let item = try read(url, remaining: remaining)
            remaining -= item.count
            data.append(item)
        }
        guard let first = data.first else { throw CocoaError(.fileReadCorruptFile) }
        switch mode {
        case .wordToPDF:
            let text = try StudioWordEngine.readDOCX(first)
            let result = try StudioWordEngine.makePDF(text)
            return ("", [try export(result, ext: "pdf", name: "Document-converti")])
        case .pdfToWord:
            let doc = try pdf(first)
            var pages: [String] = []
            var total = 0
            for index in 0..<doc.pageCount {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let page = doc.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                    let native = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let value = try native.isEmpty ? recognize(thumbnail(page)) : native
                    total += value.utf16.count
                    guard total <= 500_000 else { throw CocoaError(.fileReadTooLarge) }
                    pages.append(value)
                }
            }
            guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw StudioWordError.noText
            }
            return ("", [try export(try StudioWordEngine.makeDOCX(pages), ext: "docx", name: "Document-editable")])
        case .ocr:
            var pages: [String] = []
            if PDFDocument(data: first) != nil {
                let doc = try pdf(first)
                for index in 0..<doc.pageCount {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard let page = doc.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                        let existing = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let value = try existing.isEmpty ? recognize(thumbnail(page)) : existing
                        pages.append("Page \(index + 1)\n\(value)")
                    }
                }
            } else { pages = [try recognize(image(first))] }
            let result = pages.joined(separator: "\n\n")
            return (result.isEmpty ? "Aucun texte reconnu." : result, [])
        case .imagesToPDF:
            let document = PDFDocument()
            for item in data {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let page = PDFPage(image: try image(item)) else { throw CocoaError(.fileWriteUnknown) }
                    document.insert(page, at: document.pageCount)
                }
            }
            guard let result = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
            return ("", [try export(result, ext: "pdf", name: "Images")])
        case .pdfToImages:
            let document = try pdf(first)
            var urls: [URL] = []
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let page = document.page(at: index), let data = try thumbnail(page).jpegData(compressionQuality: 0.9) else { throw CocoaError(.fileWriteUnknown) }
                    urls.append(try export(data, ext: "jpg", name: "Page-\(index + 1)"))
                }
            }
            return ("", urls)
        }
    }
}


private struct StudioSignatureView: View {
    let fillMode: Bool
    let startingPDF: URL?
    init(fillMode: Bool = false, startingPDF: URL? = nil) {
        self.fillMode = fillMode
        self.startingPDF = startingPDF
    }

    private enum FillTool: String, CaseIterable {
        case fields, text, signature, date
        var title: LocalizedStringKey {
            switch self {
            case .fields: return "Champs PDF"
            case .text: return "Texte"
            case .signature: return "Signature"
            case .date: return "Date"
            }
        }
    }

    private struct FieldEdit: Identifiable {
        let id = UUID()
        let annotation: PDFAnnotation
    }

    @State private var tool: FillTool = .fields
    @State private var addedText = ""
    @State private var date = Date()
    @State private var editedForm = false
    @State private var showingSignaturePad = false
    @State private var editingField: FieldEdit?
    @State private var fieldText = ""
    @State private var manualAnnotations: [PDFAnnotation] = []
    @State private var formOutputs: [URL] = []
    #if DEBUG && targetEnvironment(simulator)
    @State private var demoSignature: PKDrawing?
    #endif

    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var document: PDFDocument?
    @State private var drawing = PKDrawing()
    @State private var hasSavedSignature = false
    @State private var placed: PDFAnnotation?
    @State private var placements: [PDFAnnotation] = []
    @State private var output: URL?
    @State private var signedPreview: StudioOpenedPDF?
    @State private var signatureScale = 1.0
    @State private var baseSignatureSize: CGSize?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button("Choisir un PDF", systemImage: "folder") { importing = true }
                        .buttonStyle(.borderedProminent)
                    Text("Signature manuscrite modifiable, sans certificat numérique. La modification d’un PDF déjà signé peut invalider ses signatures numériques.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let document {
                        if fillMode { formToolbar }
                        if !fillMode || (tool == .signature && showingSignaturePad) {
                        Text("1. Dessinez votre signature").font(.headline)
                        StudioSignatureCanvas(drawing: $drawing)
                            .frame(height: 130)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.35)) }
                        Button("Effacer le tracé", systemImage: "eraser") { drawing = PKDrawing() }
                        Menu("Signature sur cet iPhone", systemImage: "lock") {
                            Button("Enregistrer ce tracé", systemImage: "square.and.arrow.down") {
                                do { try StudioSignatureVault.save(drawing); hasSavedSignature = true }
                                catch { self.error = studioError(error, locale: locale) }
                            }.disabled(drawing.strokes.isEmpty)
                            if hasSavedSignature {
                                Button("Réutiliser le tracé", systemImage: "signature") {
                                    do { drawing = try StudioSignatureVault.load() }
                                    catch { self.error = studioError(error, locale: locale) }
                                }
                                Button("Oublier le tracé", systemImage: "trash", role: .destructive) {
                                    do { try StudioSignatureVault.remove(); hasSavedSignature = false }
                                    catch { self.error = studioError(error, locale: locale) }
                                }
                            }
                        }
                        }
                        if !fillMode { Text("2. Placez et déplacez votre signature").font(.headline) }
                        StudioSignaturePDFView(document: document, drawing: drawing, placements: placements,
                                               onPlace: { annotation, page in
                            page.addAnnotation(annotation)
                            placements.append(annotation)
                            select(annotation)
                            output = nil
                        }, onSelect: { annotation in
                            if placed !== annotation { select(annotation) }
                            return signatureScale
                        }, onScale: { scale in
                            signatureScale = min(max(scale, 0.3), 3)
                            if let placed { resizeSignature(placed, scale: signatureScale) }
                        }, onMove: { output = nil }, onOtherTap: fillMode && tool != .signature ? formTap : nil)
                        .frame(height: 340)
                        .accessibilityIdentifier("studio-form-page")
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.35)) }
                        if !fillMode || tool == .signature {
                            Text("Touchez une page pour signer. Glissez la signature pour la déplacer et pincez dessus pour ajuster sa taille.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if tool == .fields {
                            Text("Touchez un champ du formulaire. Pour un PDF scanné, utilisez Texte.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Touchez la page à l’endroit où vous voulez l’ajouter.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if fillMode && !manualAnnotations.isEmpty && (tool == .text || tool == .date) {
                            Button("Annuler le dernier ajout", systemImage: "arrow.uturn.backward") {
                                guard let annotation = manualAnnotations.popLast() else { return }
                                annotation.page?.removeAnnotation(annotation)
                                output = nil
                            }
                        }
                        if placed != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Slider(value: Binding(get: { signatureScale }, set: { scale in
                                    signatureScale = scale
                                    if let selected = self.placed { resizeSignature(selected, scale: scale) }
                                }), in: 0.3...3, step: 0.05) {
                                    Text("Taille de la signature")
                                } minimumValueLabel: {
                                    Image(systemName: "minus")
                                } maximumValueLabel: {
                                    Image(systemName: "plus")
                                }
                                .accessibilityValue("\(Int(signatureScale * 100)) %")
                                Button("Retirer la signature du PDF", systemImage: "trash", role: .destructive) {
                                    removePlacement()
                                }
                            }
                        }
                        if let output {
                            Button(fillMode ? LocalizedStringKey("Voir la copie") : "Voir la copie signée", systemImage: "eye") {
                                signedPreview = StudioOpenedPDF(url: output, title: AppLanguage.text(fillMode ? "PDF modifié" : "Copie signée", locale: locale))
                            }
                            ShareLink(item: output) { Label("Partager ou enregistrer la copie", systemImage: "square.and.arrow.up") }
                            StudioLibrarySaveButton(urls: [output])
                        }
                    }
                }.padding()
            }
            .navigationTitle(fillMode ? LocalizedStringKey("Remplir et signer") : "Signer un PDF")
            .onAppear {
                let saved = try? StudioSignatureVault.load()
                hasSavedSignature = saved != nil
                #if DEBUG
                if document == nil && fillMode && ProcessInfo.processInfo.arguments.contains("--qr-pdf-form-fixture") {
                    makeFormFixture()
                }
                #endif
                if document == nil, let startingPDF {
                    do { try openPDF(startingPDF) }
                    catch { self.error = studioError(error, locale: locale) }
                }
            }
            .onDisappear {
                // A form can contain sensitive personal data; only explicit exports or library saves persist.
                if fillMode {
                    for url in formOutputs { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    formOutputs.removeAll()
                }
            }
            .safeAreaInset(edge: .bottom) {
                if document != nil {
                    Button(fillMode ? LocalizedStringKey("Créer une copie") : "Créer une copie signée",
                           systemImage: "checkmark.seal", action: exportSignedCopy)
                        .buttonStyle(.borderedProminent)
                        .disabled(placements.isEmpty && !editedForm && manualAnnotations.isEmpty)
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(.regularMaterial)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { response in
                do {
                    try openPDF(response.get())
                } catch { self.error = studioError(error, locale: locale) }
            }
            .sheet(item: $signedPreview) { StudioPDFReader(file: $0) }
            .sheet(item: $editingField, onDismiss: { fieldText = "" }) { picked in
                NavigationStack {
                    Form {
                        TextField("Valeur du champ", text: $fieldText, axis: .vertical)
                            .textContentType(nil).autocorrectionDisabled().lineLimit(1...4)
                            .accessibilityIdentifier("studio-native-field-value")
                    }
                    .navigationTitle("Modifier le champ")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Annuler") { editingField = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Appliquer", action: { applyField(picked.annotation) })
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .alert(fillMode ? LocalizedStringKey("Modification impossible") : "Signature impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private var formToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Outil", selection: $tool) {
                ForEach(FillTool.allCases, id: \.self) { option in Text(option.title).tag(option) }
            }.pickerStyle(.segmented)
            switch tool {
            case .fields:
                if let document {
                    let fields = fillableFields(in: document)
                    if !fields.isEmpty {
                        Menu("Choisir un champ", systemImage: "list.bullet") {
                            ForEach(Array(fields.enumerated()), id: \.offset) { _, field in
                                Button {
                                    openField(field)
                                } label: {
                                    if let name = field.fieldName, !name.isEmpty { Text(verbatim: name) }
                                    else { Text("Champ sans nom") }
                                }
                            }
                        }.buttonStyle(.bordered)
                        .accessibilityIdentifier("studio-form-field-menu")
                    }
                }
            case .text:
                TextField("Texte à ajouter", text: $addedText, axis: .vertical)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().lineLimit(1...3)
                    .accessibilityIdentifier("studio-form-manual-text")
            case .date:
                DatePicker("Date à poser", selection: $date, displayedComponents: .date)
            case .signature:
                if hasSavedSignature {
                    Button("Utiliser ma signature", systemImage: "signature") {
                        do {
                            #if DEBUG && targetEnvironment(simulator)
                            if let demoSignature {
                                drawing = demoSignature
                                showingSignaturePad = false
                                return
                            }
                            #endif
                            drawing = try StudioSignatureVault.load()
                            showingSignaturePad = false
                        } catch { self.error = studioError(error, locale: locale) }
                    }.buttonStyle(.bordered)
                }
                Button("Dessiner une signature", systemImage: "pencil.tip") { showingSignaturePad = true }
            }
        }
    }

    private func openPDF(_ url: URL) throws {
        let data = try StudioConversionEngine.read(url, remaining: 50_000_000)
        let imported = try StudioConversionEngine.pdf(data)
        clearPlacements()
        manualAnnotations.removeAll()
        output = nil
        addedText = ""
        editedForm = false
        document = imported
        drawing = PKDrawing()
        showingSignaturePad = false
        tool = .fields
        date = Date()
    }

    private func formTap(_ view: PDFView, _ page: PDFPage, _ tap: CGPoint) {
        let point = view.convert(tap, to: page)
        switch tool {
        case .fields:
            guard let field = page.annotations.reversed().first(where: {
                $0.type == "Widget" && $0.bounds.contains(point) &&
                    $0.widgetFieldType == .text && !$0.isReadOnly && !$0.isPasswordField
            }) else { return }
            openField(field)
        case .text, .date:
            let value = tool == .date
                ? date.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale))
                : addedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return }
            let candidate = String(value.prefix(200))
            let font = UIFont.systemFont(ofSize: 11)
            let measured = (candidate as NSString).size(withAttributes: [.font: font])
            let pageFrame = view.convert(page.bounds(for: view.displayBox), from: page).standardized.insetBy(dx: 4, dy: 4)
            let visible = view.convert(pageFrame, to: page).standardized
            guard pageFrame.width > 20, pageFrame.height > 20, visible.width > 12 else { return }
            let zoom = max(0.1, view.scaleFactor)
            let width = min(pageFrame.width, max(48, min(290, measured.width + 12)) * zoom)
            let height = min(pageFrame.height, (measured.width > 270 ? 46 : 22) * zoom)
            let x = min(max(tap.x, pageFrame.minX), pageFrame.maxX - width)
            let y = min(max(tap.y - height / 2, pageFrame.minY), pageFrame.maxY - height)
            let rect = view.convert(CGRect(x: x, y: y, width: width, height: height), to: page).standardized
            let annotation = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            annotation.contents = candidate
            annotation.font = font
            annotation.fontColor = .black
            annotation.color = .clear
            page.addAnnotation(annotation)
            manualAnnotations.append(annotation)
            if tool == .text { addedText = "" }
            output = nil
            view.annotationsChanged(on: page)
            view.documentView?.setNeedsDisplay()
        case .signature:
            break
        }
    }

    private func openField(_ field: PDFAnnotation) {
        fieldText = field.widgetStringValue ?? ""
        editingField = FieldEdit(annotation: field)
    }

    private func fillableFields(in document: PDFDocument) -> [PDFAnnotation] {
        (0..<document.pageCount).lazy.flatMap { index in
            (document.page(at: index)?.annotations ?? []).filter {
                $0.type == "Widget" && $0.widgetFieldType == .text && !$0.isReadOnly && !$0.isPasswordField
            }
        }.prefix(120).map { $0 }
    }

    private func applyField(_ field: PDFAnnotation) {
        let maximum = field.maximumLength > 0 ? min(field.maximumLength, 2000) : 2000
        let value = String(fieldText.prefix(maximum))
        guard field.widgetStringValue != value else { editingField = nil; return }
        field.widgetStringValue = value
        editedForm = true
        output = nil
        editingField = nil
    }

    private func select(_ annotation: PDFAnnotation) {
        placed = annotation
        baseSignatureSize = annotation.bounds.size
        signatureScale = 1
    }

    private func removePlacement() {
        guard let placed else { return }
        placed.page?.removeAnnotation(placed)
        placements.removeAll { $0 === placed }
        self.placed = nil
        baseSignatureSize = nil
        signatureScale = 1
        output = nil
    }

    private func clearPlacements() {
        for annotation in placements { annotation.page?.removeAnnotation(annotation) }
        placements.removeAll()
        placed = nil
        baseSignatureSize = nil
        signatureScale = 1
        output = nil
    }

    #if DEBUG
    private func makeFormFixture() {
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Formulaire de démonstration" as NSString).draw(at: CGPoint(x: 32, y: 32),
                                                               withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
        }
        guard let pdf = PDFDocument(data: bytes), let page = pdf.page(at: 0) else { return }
        let field = PDFAnnotation(bounds: CGRect(x: 35, y: 445, width: 300, height: 26), forType: .widget,
                                  withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "Nom de démonstration"
        field.widgetStringValue = ""
        field.font = .systemFont(ofSize: 12)
        field.fontColor = .black
        field.backgroundColor = .white
        page.addAnnotation(field)
        document = pdf
        if ProcessInfo.processInfo.arguments.contains("--qr-pdf-gallery") {
            #if targetEnvironment(simulator)
            let points = [CGPoint(x: 8, y: 29), CGPoint(x: 22, y: 6), CGPoint(x: 29, y: 32),
                          CGPoint(x: 40, y: 10), CGPoint(x: 45, y: 28), CGPoint(x: 71, y: 15),
                          CGPoint(x: 88, y: 24), CGPoint(x: 104, y: 14)]
            let controlPoints = points.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) * 0.06,
                              size: CGSize(width: 2, height: 2), opacity: 1, force: 0.5,
                              azimuth: 0, altitude: .pi / 2)
            }
            let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                                  path: PKStrokePath(controlPoints: controlPoints, creationDate: Date()))
            // Unsigned CI simulators cannot reliably use the device-only Keychain.
            // The synthetic stroke remains in memory and follows the real PDF placement/export path.
            demoSignature = PKDrawing(strokes: [stroke])
            hasSavedSignature = true
            #endif
        }
    }
    #endif

    private func exportSignedCopy() {
        do {
            guard let document, (!placements.isEmpty || editedForm || !manualAnnotations.isEmpty),
                  let data = document.dataRepresentation() else {
                throw CocoaError(.fileWriteUnknown)
            }
            #if DEBUG
            if fillMode && ProcessInfo.processInfo.arguments.contains("--qr-pdf-form-fixture") {
                guard let reopened = PDFDocument(data: data),
                      reopened.page(at: 0)?.annotations.contains(where: {
                          $0.fieldName == "Nom de démonstration" && $0.widgetStringValue == "Camille Test"
                      }) == true else { throw CocoaError(.fileWriteUnknown) }
                if ProcessInfo.processInfo.arguments.contains("--qr-pdf-gallery") {
                    let annotations = reopened.page(at: 0)?.annotations ?? []
                    let expectedDate = date.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale))
                    guard annotations.contains(where: { $0.type == "FreeText" && $0.contents == expectedDate }),
                          annotations.contains(where: { $0.type == "Ink" && $0.paths?.isEmpty == false })
                    else { throw CocoaError(.fileWriteUnknown) }
                }
            }
            #endif
            let url = try StudioConversionEngine.export(data, ext: "pdf", name: fillMode ? "Formulaire-complete" : "Document-signe")
            if fillMode { formOutputs.append(url) }
            output = url
            signedPreview = StudioOpenedPDF(url: url, title: AppLanguage.text(fillMode ? "PDF modifié" : "Copie signée", locale: locale))
        } catch { self.error = studioError(error, locale: locale) }
    }

    private func resizeSignature(_ annotation: PDFAnnotation, scale: Double) {
        guard let baseSignatureSize, let page = annotation.page, let inkPaths = annotation.paths,
              baseSignatureSize.width > 0, baseSignatureSize.height > 0 else { return }
        let box = page.bounds(for: .cropBox).standardized
        let old = annotation.bounds
        let effective = min(CGFloat(scale), box.width * 0.94 / baseSignatureSize.width,
                            box.height * 0.94 / baseSignatureSize.height)
        guard effective > 0, old.width > 0, old.height > 0 else { return }
        let width = baseSignatureSize.width * effective
        let height = baseSignatureSize.height * effective
        let x = min(max(old.midX - width / 2, box.minX), box.maxX - width)
        let y = min(max(old.midY - height / 2, box.minY), box.maxY - height)
        let replacement = PDFAnnotation(bounds: CGRect(x: x, y: y, width: width, height: height),
                                        forType: .ink, withProperties: nil)
        replacement.color = annotation.color
        let border = PDFBorder()
        border.lineWidth = max(0.6, min(5, 1.6 * effective))
        replacement.border = border
        let transform = CGAffineTransform(scaleX: width / old.width, y: height / old.height)
        for path in inkPaths {
            if let copy = path.copy() as? UIBezierPath {
                copy.apply(transform)
                replacement.add(copy)
            }
        }
        guard replacement.paths?.isEmpty == false else { return }
        page.removeAnnotation(annotation)
        page.addAnnotation(replacement)
        if let index = placements.firstIndex(where: { $0 === annotation }) { placements[index] = replacement }
        placed = replacement
        output = nil
    }
}

private enum StudioSignatureVault {
    private static let key: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.yaroconsulting.qrpermanent.signature",
        kSecAttrAccount as String: "local-handwritten-signature",
        kSecAttrSynchronizable as String: false
    ]

    static func save(_ drawing: PKDrawing) throws {
        let bytes = drawing.dataRepresentation()
        guard !drawing.strokes.isEmpty, bytes.count <= 256_000 else { throw CocoaError(.fileWriteUnknown) }
        let attributes: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = key.merging(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        } else if status != errSecSuccess { throw CocoaError(.fileWriteUnknown) }
    }

    static func load() throws -> PKDrawing {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data, bytes.count <= 256_000 else { throw CocoaError(.fileReadUnknown) }
        return try PKDrawing(data: bytes)
    }

    static func remove() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CocoaError(.fileWriteUnknown) }
    }
}

private struct StudioSignatureCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PKCanvasView {
        let view = PKCanvasView()
        view.backgroundColor = .white
        view.isOpaque = true
        view.drawingPolicy = .anyInput
        view.tool = PKInkingTool(.pen, color: .black, width: 3)
        view.isScrollEnabled = false
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if uiView.drawing != drawing { uiView.drawing = drawing }
    }
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: StudioSignatureCanvas
        init(_ parent: StudioSignatureCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if parent.drawing != canvasView.drawing { parent.drawing = canvasView.drawing }
        }
    }
}

private struct StudioSignaturePDFView: UIViewRepresentable {
    let document: PDFDocument
    let drawing: PKDrawing
    let placements: [PDFAnnotation]
    let onPlace: (PDFAnnotation, PDFPage) -> Void
    let onSelect: (PDFAnnotation) -> Double
    let onScale: (Double) -> Void
    let onMove: () -> Void
    var onOtherTap: ((PDFView, PDFPage, CGPoint) -> Void)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.document = document
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        let drag = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dragged(_:)))
        drag.maximumNumberOfTouches = 1
        drag.delegate = context.coordinator
        view.addGestureRecognizer(drag)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinched(_:)))
        pinch.delegate = context.coordinator
        view.addGestureRecognizer(pinch)
        tap.require(toFail: drag)
        tap.require(toFail: pinch)
        view.addGestureRecognizer(tap)
        view.layoutIfNeeded()
        context.coordinator.prioritizeGestures(drag, pinch: pinch, in: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        if view.document !== document {
            view.document = document
            view.autoScales = true
        }
        view.documentView?.setNeedsDisplay()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: StudioSignaturePDFView
        private var dragOrigin: CGRect?
        private var draggedAnnotation: PDFAnnotation?
        private var pinchBase: Double?
        init(_ parent: StudioSignaturePDFView) { self.parent = parent }

        func prioritizeGestures(_ drag: UIPanGestureRecognizer, pinch: UIPinchGestureRecognizer, in view: UIView) {
            for child in view.subviews {
                if let scroll = child as? UIScrollView {
                    scroll.panGestureRecognizer.require(toFail: drag)
                    scroll.pinchGestureRecognizer?.require(toFail: pinch)
                }
                prioritizeGestures(drag, pinch: pinch, in: child)
            }
        }

        private func hit(_ point: CGPoint, in view: PDFView, margin: CGFloat = 12) -> PDFAnnotation? {
            parent.placements.reversed().first { annotation in
                guard let page = annotation.page else { return false }
                return view.convert(annotation.bounds, from: page).standardized
                    .insetBy(dx: -margin, dy: -margin).contains(point)
            }
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let view = gesture.view as? PDFView else { return false }
            let point = gesture.location(in: view)
            let delta = (gesture as? UIPanGestureRecognizer)?.translation(in: view) ?? .zero
            return hit(CGPoint(x: point.x - delta.x, y: point.y - delta.y), in: view) != nil
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            guard let view = gesture.view as? PDFView else { return }
            switch gesture.state {
            case .began:
                guard let annotation = hit(gesture.location(in: view), in: view) else { return }
                pinchBase = parent.onSelect(annotation)
            case .ended:
                // Apply once on release so annotation replacement doesn't disrupt the gesture.
                if let pinchBase { parent.onScale(pinchBase * Double(gesture.scale)) }
                pinchBase = nil
            case .failed, .cancelled: pinchBase = nil
            default: break
            }
        }

        @objc func dragged(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? PDFView else { return }
            if gesture.state == .began {
                let p = gesture.location(in: view)
                let delta = gesture.translation(in: view)
                draggedAnnotation = hit(CGPoint(x: p.x - delta.x, y: p.y - delta.y), in: view)
                if let draggedAnnotation { _ = parent.onSelect(draggedAnnotation) }
            }
            guard let annotation = draggedAnnotation, let page = annotation.page else { return }
            switch gesture.state {
            case .began:
                dragOrigin = annotation.bounds
            case .changed, .ended:
                guard let origin = dragOrigin else { return }
                let screen = view.convert(CGPoint(x: origin.midX, y: origin.midY), from: page)
                let movement = gesture.translation(in: view)
                let position = view.convert(CGPoint(x: screen.x + movement.x, y: screen.y + movement.y), to: page)
                let box = page.bounds(for: view.displayBox).standardized
                let x = min(max(position.x - origin.width * 0.5, box.minX), max(box.minX, box.maxX - origin.width))
                let y = min(max(position.y - origin.height * 0.5, box.minY), max(box.minY, box.maxY - origin.height))
                let moved = CGRect(origin: CGPoint(x: x, y: y), size: origin.size)
                if moved != annotation.bounds {
                    // Ink paths remain annotation-local when its page-space bounds move.
                    annotation.bounds = moved
                    view.annotationsChanged(on: page)
                    view.documentView?.setNeedsDisplay()
                    parent.onMove()
                }
                if gesture.state == .ended { dragOrigin = nil; draggedAnnotation = nil }
            case .cancelled, .failed:
                if let dragOrigin { annotation.bounds = dragOrigin }
                view.annotationsChanged(on: page)
                view.documentView?.setNeedsDisplay()
                dragOrigin = nil
                draggedAnnotation = nil
            default: break
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PDFView else { return }
            let tap = gesture.location(in: view)
            guard let page = view.page(for: tap, nearest: false) else { return }
            if let handler = parent.onOtherTap { handler(view, page, tap); return }
            guard !parent.drawing.strokes.isEmpty else { return }
            if let annotation = hit(tap, in: view, margin: 0) { _ = parent.onSelect(annotation); return }
            let source = parent.drawing.bounds
            guard !source.isEmpty, !source.isInfinite, source.width > 0, source.height > 0 else { return }
            let pageRect = view.convert(page.bounds(for: view.displayBox), from: page).standardized.insetBy(dx: 4, dy: 4)
            guard pageRect.width > 20, pageRect.height > 20 else { return }
            let scale = min(pageRect.width * 0.30 / source.width, pageRect.height * 0.18 / source.height)
            let width = source.width * scale
            let height = source.height * scale
            let origin = CGPoint(x: min(max(tap.x - width / 2, pageRect.minX), pageRect.maxX - width),
                                 y: min(max(tap.y - height / 2, pageRect.minY), pageRect.maxY - height))
            let target = CGRect(origin: origin, size: CGSize(width: width, height: height))
            let bounds = view.convert(target, to: page).standardized.insetBy(dx: -3, dy: -3)
            let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            annotation.color = .black
            let border = PDFBorder()
            border.lineWidth = 1.6
            annotation.border = border
            for stroke in parent.drawing.strokes {
                let path = UIBezierPath()
                var first = true
                var last = CGPoint.zero
                for point in stroke.path {
                    let location = point.location.applying(stroke.transform)
                    let screen = CGPoint(x: origin.x + (location.x - source.minX) * scale,
                                         y: origin.y + (location.y - source.minY) * scale)
                    let pagePoint = view.convert(screen, to: page)
                    last = CGPoint(x: pagePoint.x - bounds.minX, y: pagePoint.y - bounds.minY)
                    if first { path.move(to: last); first = false } else { path.addLine(to: last) }
                }
                if !first {
                    if stroke.path.count == 1 { path.addLine(to: CGPoint(x: last.x + 0.1, y: last.y + 0.1)) }
                    annotation.add(path)
                }
            }
            parent.onPlace(annotation, page)
            view.annotationsChanged(on: page)
            view.documentView?.setNeedsDisplay()
        }
    }
}


// Private document library; deliberately independent of the existing QR SwiftData schema.
private enum StudioLibrary {
    static let allowedExtensions: Set<String> = ["pdf", "docx", "txt", "jpg", "jpeg", "png", "heic"]
    static func folder() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = root.appendingPathComponent("QRStudioLibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }
    static func contents() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder(), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            .filter { url in
                let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return info?.isRegularFile == true && info?.isSymbolicLink != true && allowedExtensions.contains(url.pathExtension.lowercased())
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    static func safeName(_ input: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..", !trimmed.hasPrefix("."),
              trimmed.utf8.count <= 160,
              trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return trimmed
    }
    static func save(_ source: URL, name: String? = nil) throws -> URL {
        let ext = source.pathExtension.lowercased()
        guard allowedExtensions.contains(ext) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let base = try safeName(name ?? source.deletingPathExtension().lastPathComponent)
        let directory = try folder()
        let data = try StudioConversionEngine.read(source, remaining: 50_000_000)
        if ext == "pdf", PDFDocument(data: data) == nil { throw CocoaError(.fileReadCorruptFile) }
        // Never replace an existing document, even when the file names match.
        for index in 0..<1000 {
            let suffix = index == 0 ? "" : " (\(index))"
            let destination = directory.appendingPathComponent(base + suffix).appendingPathExtension(ext)
            do {
                try data.write(to: destination, options: [.withoutOverwriting, .completeFileProtection])
                return destination
            } catch {
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                throw error
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
    static func rename(_ source: URL, to proposedName: String) throws {
        let name = try safeName(proposedName)
        let destination = try folder().appendingPathComponent(name).appendingPathExtension(source.pathExtension)
        if destination == source { return }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.moveItem(at: source, to: destination)
    }
}

private struct StudioLibrarySaveButton: View {
    @Environment(\.locale) private var locale
    let urls: [URL]
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        Button {
            busy = true
            let sources = urls
            Task {
                defer { busy = false }
                let outcome = await Task.detached(priority: .userInitiated) {
                    var count = 0
                    var failed = 0
                    for source in sources {
                        do { _ = try StudioLibrary.save(source); count += 1 }
                        catch { failed += 1 }
                    }
                    return (count, failed)
                }.value
                message = AppLanguage.format("%lld document(s) enregistré(s).", locale: locale, Int64(outcome.0)) + (outcome.1 > 0 ? " " + AppLanguage.format("%lld échec(s).", locale: locale, Int64(outcome.1)) : "")
            }
        } label: {
            Label(LocalizedStringKey(busy ? "Enregistrement…" : "Ajouter à Mes documents"), systemImage: "folder.badge.plus")
        }
        .disabled(busy)
        .alert("Bibliothèque", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }
}

private struct StudioLibraryView: View {
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @State private var documents: [URL] = []
    @State private var search = ""
    @State private var category = "Tous"
    @State private var importing = false
    @State private var busy = false
    @State private var preview: URL?
    @State private var renaming: URL?
    @State private var newName = ""
    @State private var deleting: URL?
    @State private var error: String?
    private var filtered: [URL] {
        documents.filter { url in
            let ext = url.pathExtension.lowercased()
            let matchesType = category == "Tous" || (category == "PDF" && ext == "pdf") ||
                (category == "Word" && ext == "docx") ||
                (category == "Images" && ["jpg", "jpeg", "png", "heic"].contains(ext)) ||
                (category == "Texte" && ext == "txt")
            return matchesType && (search.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Type", selection: $category) {
                    ForEach(["Tous", "PDF", "Word", "Images", "Texte"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
                }
                if busy { ProgressView("Importation…") }
                if filtered.isEmpty {
                    ContentUnavailableView("Aucun document", systemImage: "folder", description: Text("Importez un fichier ou ajoutez un résultat du Studio PDF."))
                }
                ForEach(filtered, id: \.self) { url in
                    Button { preview = url } label: {
                        HStack(spacing: 12) {
                            Image(systemName: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "doc")
                                .font(.title2).foregroundStyle(.blue)
                            VStack(alignment: .leading) {
                                Text(url.deletingPathExtension().lastPathComponent).foregroundStyle(.primary)
                                Text(url.pathExtension.uppercased()).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        ShareLink(item: url) { Label("Partager le fichier", systemImage: "square.and.arrow.up") }
                        Button("Renommer", systemImage: "pencil") {
                            newName = url.deletingPathExtension().lastPathComponent
                            renaming = url
                        }
                        Button("Supprimer", systemImage: "trash", role: .destructive) { deleting = url }
                    }
                }
            }
            .navigationTitle("Mes documents")
            .searchable(text: $search, prompt: "Rechercher")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .primaryAction) { Button("Importer", systemImage: "plus") { importing = true }.disabled(busy) }
            }
            .quickLookPreview($preview)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .image, .plainText, UTType(filenameExtension: "docx") ?? .data], allowsMultipleSelection: true) { response in
                do {
                    let urls = try response.get()
                    guard urls.count <= 30 else { throw CocoaError(.fileReadTooLarge) }
                    busy = true
                    Task {
                        defer { busy = false; reload() }
                        let failed = await Task.detached(priority: .userInitiated) {
                            var failures = 0
                            for url in urls {
                                do { _ = try StudioLibrary.save(url) } catch { failures += 1 }
                            }
                            return failures
                        }.value
                        if failed > 0 { error = AppLanguage.format("%lld fichier(s) non importé(s). Vérifiez leur format et leur taille.", locale: locale, Int64(failed)) }
                    }
                } catch { self.error = studioError(error, locale: locale) }
            }
            .alert("Renommer le document", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Nom", text: $newName)
                Button("Annuler", role: .cancel) { renaming = nil }
                Button("Enregistrer") {
                    if let source = renaming {
                        do { try StudioLibrary.rename(source, to: newName); reload() }
                        catch { self.error = studioError(error, locale: locale) }
                    }
                    renaming = nil
                }
            }
            .confirmationDialog("Supprimer cette copie locale ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    if let source = deleting {
                        do { try FileManager.default.removeItem(at: source); reload() }
                        catch { self.error = studioError(error, locale: locale) }
                    }
                    deleting = nil
                }
                Button("Annuler", role: .cancel) { deleting = nil }
            }
            .alert("Bibliothèque", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .onAppear { reload() }
        }
        .interactiveDismissDisabled(busy)
    }

    private func reload() {
        do { documents = try StudioLibrary.contents() }
        catch { self.error = studioError(error, locale: locale) }
    }
}


// Limited, offline text conversion. This deliberately does not claim to
// reproduce Word's layout engine or to preserve embedded media.
private func studioError(_ error: Error, locale: Locale) -> String {
    if let wordError = error as? StudioWordError {
        return AppLanguage.text(wordError.messageKey, locale: locale)
    }
    if let cocoa = error as? CocoaError {
        switch cocoa.code {
        case .fileReadTooLarge:
            return AppLanguage.text("Ce fichier est trop volumineux.", locale: locale)
        case .fileReadCorruptFile, .fileReadUnknownStringEncoding:
            return AppLanguage.text("Le fichier est endommagé, protégé ou dans un format non pris en charge.", locale: locale)
        case .fileReadNoPermission, .fileWriteNoPermission:
            return AppLanguage.text("Impossible d’accéder au fichier. Vérifiez les autorisations puis réessayez.", locale: locale)
        case .fileWriteFileExists:
            return AppLanguage.text("Un fichier porte déjà ce nom.", locale: locale)
        default: break
        }
    }
    return AppLanguage.text("Le traitement a échoué. Réessayez avec un fichier compatible.", locale: locale)
}

private enum StudioWordError: LocalizedError {
    case unsupported, invalidArchive, noText, tooManyPages
    var errorDescription: String? { messageKey }
    var messageKey: String {
        switch self {
        case .unsupported: return "Ce format Word n’est pas pris en charge. Utilisez un DOCX non protégé."
        case .invalidArchive: return "Le fichier DOCX est corrompu ou dépasse les limites de sécurité."
        case .noText: return "Aucun texte exploitable n’a été trouvé."
        case .tooManyPages: return "Le résultat dépasse la limite de 100 pages."
        }
    }
}

private enum StudioWordEngine {
    static func readDOCX(_ data: Data) throws -> String {
        let xml = try StudioZIP.extractDocumentXML(data)
        guard let source = String(data: xml, encoding: .utf8),
              !source.uppercased().contains("<!DOCTYPE"),
              !source.uppercased().contains("<!ENTITY") else { throw StudioWordError.invalidArchive }
        let delegate = StudioWordTextParser()
        let parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.hasBody, !delegate.exceeded else { throw StudioWordError.invalidArchive }
        let result = delegate.paragraphs.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { throw StudioWordError.noText }
        return result
    }

    static func makePDF(_ text: String) throws -> Data {
        guard text.utf16.count <= 500_000 else { throw CocoaError(.fileReadTooLarge) }
        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 11),
            .foregroundColor: UIColor.black
        ])
        let bounds = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let path = CGPath(rect: bounds.insetBy(dx: 42, dy: 42), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        var offset = 0
        var pages = 0
        let result = renderer.pdfData { context in
            while offset < attributed.length && pages < 100 {
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
                let visible = CTFrameGetVisibleStringRange(frame)
                guard visible.length > 0 else { break }
                context.beginPage()
                let cg = context.cgContext
                cg.saveGState()
                cg.textMatrix = .identity
                cg.translateBy(x: 0, y: bounds.height)
                cg.scaleBy(x: 1, y: -1)
                CTFrameDraw(frame, cg)
                cg.restoreGState()
                offset += visible.length
                pages += 1
            }
        }
        guard offset == attributed.length, pages > 0 else { throw StudioWordError.tooManyPages }
        guard let checked = PDFDocument(data: result), checked.pageCount == pages else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    static func makeDOCX(_ pages: [String]) throws -> Data {
        let namespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        var body = ""
        for (index, page) in pages.enumerated() {
            if index > 0 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
            for line in page.components(separatedBy: .newlines) {
                body += "<w:p><w:r><w:t xml:space=\"preserve\">\(escapeXML(line))</w:t></w:r></w:p>"
            }
        }
        let document = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:document xmlns:w=\"\(namespace)\"><w:body>\(body)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"850\" w:right=\"850\" w:bottom=\"850\" w:left=\"850\"/></w:sectPr></w:body></w:document>"
        let types = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"
        let relationships = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>"
        let output = try StudioZIP.make([
            ("[Content_Types].xml", Data(types.utf8)),
            ("_rels/.rels", Data(relationships.utf8)),
            ("word/document.xml", Data(document.utf8))
        ])
        // Verify the actual archive contents before exporting the file.
        guard try StudioZIP.extractDocumentXML(output) == Data(document.utf8) else { throw StudioWordError.invalidArchive }
        return output
    }

    private static func escapeXML(_ value: String) -> String {
        let allowed = value.unicodeScalars.filter {
            let code = $0.value
            return code == 9 || code == 10 || code == 13 ||
                (code >= 32 && code <= 0xD7FF) || (code >= 0xE000 && code <= 0xFFFD) ||
                (code >= 0x10000 && code <= 0x10FFFF)
        }
        return String(String.UnicodeScalarView(allowed))
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

private final class StudioWordTextParser: NSObject, XMLParserDelegate {
    var paragraphs: [String] = []
    var hasBody = false
    var exceeded = false
    private var bodyDepth = 0
    private var paragraphDepth = 0
    private var textDepth = 0
    private var current = ""
    private var total = 0
    private let namespaces: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String: String]) {
        guard let uri = namespaceURI, namespaces.contains(uri) else { return }
        if elementName == "body" { bodyDepth += 1; hasBody = true }
        guard bodyDepth > 0 else { return }
        if elementName == "p" { if paragraphDepth == 0 { current = "" }; paragraphDepth += 1 }
        guard paragraphDepth > 0 else { return }
        if elementName == "t" { textDepth += 1 }
        if elementName == "tab" { append("\t", parser: parser) }
        if elementName == "br" || elementName == "cr" { append("\n", parser: parser) }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if bodyDepth > 0, paragraphDepth > 0, textDepth > 0 { append(string, parser: parser) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let uri = namespaceURI, namespaces.contains(uri) else { return }
        if elementName == "t" { textDepth = max(0, textDepth - 1) }
        if elementName == "p", paragraphDepth > 0 {
            paragraphDepth -= 1
            if paragraphDepth == 0 {
                paragraphs.append(current)
                total += 1
                if total > 500_000 || paragraphs.count > 30_000 { exceeded = true; parser.abortParsing() }
            }
        }
        if elementName == "body" { bodyDepth = max(0, bodyDepth - 1) }
    }
    private func append(_ value: String, parser: XMLParser) {
        total += value.utf16.count
        if total > 500_000 { exceeded = true; parser.abortParsing(); return }
        current += value
    }
}

// Bounded ZIP reader for word/document.xml only; never extracts arbitrary
// paths or expands embedded media. Supports regular ZIP store and DEFLATE.
private enum StudioZIP {
    private static let maximumXML = 8_000_000
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1 }
        return crc
    }
    static func crc(_ data: Data) -> UInt32 {
        var value: UInt32 = 0xFFFFFFFF
        for byte in data { value = (value >> 8) ^ crcTable[Int((value ^ UInt32(byte)) & 0xFF)] }
        return value ^ 0xFFFFFFFF
    }
    private static func u16(_ bytes: [UInt8], _ i: Int) -> Int {
        Int(bytes[i]) | (Int(bytes[i + 1]) << 8)
    }
    private static func u32(_ bytes: [UInt8], _ i: Int) -> Int {
        u16(bytes, i) | (u16(bytes, i + 2) << 16)
    }
    static func extractDocumentXML(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        let size = bytes.count
        guard size >= 22, size <= 50_000_000 else { throw StudioWordError.invalidArchive }
        var end: Int?
        for i in stride(from: size - 22, through: max(0, size - 65_557), by: -1) {
            if u32(bytes, i) == 0x06054B50, i + 22 + u16(bytes, i + 20) == size { end = i; break }
        }
        guard let e = end, u16(bytes, e + 4) == 0, u16(bytes, e + 6) == 0 else { throw StudioWordError.unsupported }
        let entries = u16(bytes, e + 10)
        let centralSize = u32(bytes, e + 12)
        let start = u32(bytes, e + 16)
        guard entries > 0, entries <= 20_000, entries == u16(bytes, e + 8),
              start <= e, centralSize <= e - start else { throw StudioWordError.invalidArchive }
        let limit = start + centralSize
        var position = start
        var found: Data?
        for _ in 0..<entries {
            guard position + 46 <= limit, u32(bytes, position) == 0x02014B50 else { throw StudioWordError.invalidArchive }
            let flags = u16(bytes, position + 8)
            let method = u16(bytes, position + 10)
            let checksum = UInt32(u32(bytes, position + 16))
            let compressed = u32(bytes, position + 20)
            let uncompressed = u32(bytes, position + 24)
            let nameLength = u16(bytes, position + 28)
            let extraLength = u16(bytes, position + 30)
            let commentLength = u16(bytes, position + 32)
            let local = u32(bytes, position + 42)
            let nameStart = position + 46
            let next = nameStart + nameLength + extraLength + commentLength
            guard next <= limit else { throw StudioWordError.invalidArchive }
            let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8)
            position = next
            guard name == "word/document.xml" else { continue }
            guard found == nil, flags & 1 == 0, method == 0 || method == 8,
                  compressed > 0, uncompressed > 0, uncompressed <= maximumXML,
                  local + 30 <= start, u32(bytes, local) == 0x04034B50,
                  u16(bytes, local + 8) == method, u16(bytes, local + 6) & 1 == 0 else { throw StudioWordError.invalidArchive }
            let localNameLength = u16(bytes, local + 26)
            let content = local + 30 + localNameLength + u16(bytes, local + 28)
            guard content <= start, compressed <= start - content,
                  String(bytes: bytes[(local + 30)..<(local + 30 + localNameLength)], encoding: .utf8) == name else { throw StudioWordError.invalidArchive }
            let payload = Data(bytes[content..<(content + compressed)])
            let decoded: Data
            if method == 0 {
                guard compressed == uncompressed else { throw StudioWordError.invalidArchive }
                decoded = payload
            } else {
                // One additional byte distinguishes an oversized stream from an exact fit.
                var buffer = Data(count: uncompressed + 1)
                let capacity = buffer.count
                let written = buffer.withUnsafeMutableBytes { destination in
                    payload.withUnsafeBytes { source in
                        compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                                  source.bindMemory(to: UInt8.self).baseAddress!, payload.count, nil, COMPRESSION_ZLIB)
                    }
                }
                guard written == uncompressed else { throw StudioWordError.invalidArchive }
                decoded = Data(buffer.prefix(written))
            }
            guard crc(decoded) == checksum else { throw StudioWordError.invalidArchive }
            found = decoded
        }
        guard let found else { throw StudioWordError.unsupported }
        return found
    }

    // Write the three Open Packaging Convention parts as ordinary stored ZIP
    // records. No ZIP64 or external relationships are needed for text-only DOCX.
    static func make(_ entries: [(String, Data)]) throws -> Data {
        guard entries.count <= 16 else { throw StudioWordError.invalidArchive }
        var result = Data()
        var central = Data()
        for (name, payload) in entries {
            let key = Data(name.utf8)
            guard key.count <= 255, payload.count <= maximumXML else { throw StudioWordError.invalidArchive }
            let offset = UInt32(result.count), length = UInt32(payload.count), check = crc(payload)
            result.zip32(0x04034B50)
            result.zip16(20); result.zip16(0); result.zip16(0)
            result.zip16(0); result.zip16(33)
            result.zip32(check); result.zip32(length); result.zip32(length)
            result.zip16(UInt16(key.count)); result.zip16(0)
            result.append(key); result.append(payload)
            central.zip32(0x02014B50)
            central.zip16(20); central.zip16(20); central.zip16(0); central.zip16(0)
            central.zip16(0); central.zip16(33)
            central.zip32(check); central.zip32(length); central.zip32(length)
            central.zip16(UInt16(key.count)); central.zip16(0); central.zip16(0)
            central.zip16(0); central.zip16(0); central.zip32(0); central.zip32(offset)
            central.append(key)
        }
        let start = UInt32(result.count)
        result.append(central)
        result.zip32(0x06054B50); result.zip16(0); result.zip16(0)
        result.zip16(UInt16(entries.count)); result.zip16(UInt16(entries.count))
        result.zip32(UInt32(central.count)); result.zip32(start); result.zip16(0)
        return result
    }
}

private extension Data {
    mutating func zip16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
    mutating func zip32(_ value: UInt32) {
        zip16(UInt16(truncatingIfNeeded: value))
        zip16(UInt16(truncatingIfNeeded: value >> 16))
    }
}

// The QR composer shares the Studio's existing local library and bounded file reader.
enum QRStudioDocuments {
    static func savedFiles() throws -> [URL] { try StudioLibrary.contents() }
    static func read(_ url: URL) throws -> Data {
        try StudioConversionEngine.read(url, remaining: 50_000_000)
    }
}
