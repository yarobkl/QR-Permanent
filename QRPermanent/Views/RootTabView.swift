import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import VisionKit
import Vision
import ImageIO
import PencilKit
import QuickLook

struct RootTabView: View {
    var body: some View {
        TabView {
            CreateView()
                .tabItem { Label("Nouveau Code", systemImage: "plus") }

            CodesView()
                .tabItem { Label("Mes Codes", systemImage: "qrcode") }

            PDFStudioView()
                .tabItem { Label("Studio PDF", systemImage: "doc.text") }

            AboutView()
                .tabItem { Label("Réglages", systemImage: "gearshape.fill") }
        }
        .tint(.blue)
    }
}

private struct PDFStudioView: View {
    @State private var importing = false
    @State private var advancedTool: StudioTool?
    @State private var signing = false
    @State private var libraryOpen = false
    @State private var scanning = false
    @State private var merging = false
    @State private var compressing = false
    @State private var extracting = false
    @State private var firstPage = 1
    @State private var lastPage = 1
    @State private var report = ""
    @State private var quality = 0.65
    @State private var compressionMode = 0
    @State private var targetKB = 1000
    @State private var processing = false
    @State private var result: URL?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                Section("Bibliothèque") {
                    Button { libraryOpen = true } label: { tool("Mes documents", "Bibliothèque locale", "folder.fill") }
                }
                Section("Outils PDF") {
                    Button { scanning = true } label: {
                        tool("Scanner un document", "Photo vers PDF", "doc.viewfinder")
                    }.disabled(!VNDocumentCameraViewController.isSupported)
                    Button { compressing = false; extracting = false; merging = true; importing = true } label: {
                        tool("Fusionner des PDF", "Regroupez plusieurs fichiers", "doc.on.doc")
                    }
                    Button { compressing = false; extracting = false; merging = false; importing = true } label: {
                        tool("Ouvrir un PDF", "Importer depuis Fichiers", "folder")
                    }
                }
                if let result {
                    Section("Document prêt") {
                        if !report.isEmpty { Text(report).font(.footnote) }
                        ShareLink(item: result) { Label("Partager ou enregistrer", systemImage: "square.and.arrow.up") }
                        StudioLibrarySaveButton(urls: [result])
                    }
                }
                Section("Compression et pages") {
                    Picker("Mode", selection: $compressionMode) {
                        Text("Préserver le texte").tag(0)
                        Text("Réduire davantage (images)").tag(1)
                        Text("Poids cible (images)").tag(2)
                    }
                    if compressionMode != 0 {
                        Text("Le mode images conserve l’apparence des pages mais peut supprimer le texte sélectionnable, les liens, formulaires et signatures. Ne pas utiliser pour des documents signés.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if compressionMode == 1 {
                            Picker("Qualité", selection: $quality) {
                                Text("Légère").tag(0.85)
                                Text("Équilibrée").tag(0.65)
                                Text("Maximale").tag(0.35)
                            }
                        } else {
                            Stepper("Objectif : \(targetKB) Ko", value: $targetKB, in: 100...10000, step: 100)
                        }
                    } else {
                        Text("Optimisation native des images. L’original reste intact ; une réécriture peut invalider une signature numérique.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if processing { ProgressView("Compression en cours…") }
                    Button { merging = false; extracting = false; compressing = true; importing = true } label: {
                        tool("Compresser un PDF", "Qualité réglable", "arrow.down.right.and.arrow.up.left")
                    }
                    Stepper("Première page : \(firstPage)", value: $firstPage, in: 1...10000)
                    Stepper("Dernière page : \(lastPage)", value: $lastPage, in: firstPage...max(firstPage, 10000))
                    Button { merging = false; compressing = false; extracting = true; importing = true } label: {
                        tool("Extraire les pages", "Créer un nouveau PDF", "scissors")
                    }
                }
                Section("Conversion et reconnaissance") {
                    Button { advancedTool = .ocr } label: { tool("Extraire le texte", "OCR local", "text.viewfinder") }
                    Button { advancedTool = .imagesToPDF } label: { tool("Images vers PDF", "JPG, PNG, HEIC", "photo.on.rectangle") }
                    Button { advancedTool = .pdfToImages } label: { tool("PDF vers images", "Pages en JPEG", "photo") }
                }
                Section("À venir") {
                    tool("Convertir PDF / Word", "En développement", "arrow.left.arrow.right").foregroundStyle(.secondary)
                    Button { signing = true } label: { tool("Signer un document", "Signature manuscrite", "signature") }
                }
            }
            .disabled(processing)
            .listStyle(.insetGrouped)
            .navigationTitle("Studio PDF")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: merging) { response in
                do {
                    let urls = try response.get()
                    guard !urls.isEmpty else { return }
                    report = ""
                    let output = PDFDocument()
                    for url in urls {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        if compressing {
                            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                            guard size <= 50_000_000, doc.pageCount <= 100, !doc.isEncrypted else {
                                throw CocoaError(.fileReadNoPermission)
                            }
                            let original = try Data(contentsOf: url)
                            guard original.count <= 50_000_000 else { throw CocoaError(.fileReadTooLarge) }
                            let mode = compressionMode
                            let selectedQuality = quality
                            let target = targetKB * 1024
                            processing = true
                            Task {
                                defer { processing = false }
                                do {
                                    let compressed = try await Task.detached(priority: .userInitiated) {
                                        try PDFCompressionEngine.compress(original, mode: mode, quality: selectedQuality, target: target)
                                    }.value
                                    let chosen = compressed.count < original.count ? compressed : original
                                    try saveData(chosen)
                                    let percent = 100 - Int(Double(chosen.count) / Double(max(1, original.count)) * 100)
                                    report = "\(original.count / 1024) Ko → \(chosen.count / 1024) Ko (−\(percent) %)"
                                    if chosen.count == original.count { report += " — original conservé" }
                                    if mode == 2 && chosen.count > target { report += " — objectif non atteint" }
                                } catch { self.error = error.localizedDescription }
                            }
                            return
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
                } catch { self.error = error.localizedDescription }
            }
            .sheet(isPresented: $libraryOpen) { StudioLibraryView() }
            .sheet(isPresented: $signing) { StudioSignatureView() }
            .sheet(item: $advancedTool) { mode in StudioConversionView(mode: mode) }
            .sheet(isPresented: $scanning) {
                PDFDocumentScanner { scan in
                    scanning = false
                    guard let scan else { return }
                    do {
                        let document = PDFDocument()
                        for index in 0..<scan.pageCount {
                            guard let page = PDFPage(image: scan.imageOfPage(at: index)) else {
                                throw CocoaError(.fileWriteUnknown)
                            }
                            document.insert(page, at: document.pageCount)
                        }
                        try save(document)
                    } catch { self.error = error.localizedDescription }
                } failure: { failure in
                    scanning = false
                    error = failure.localizedDescription
                }
            }
            .alert("Impossible de traiter le document", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
    private func tool(_ title: String, _ subtitle: String, _ symbol: String) -> some View {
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
    }
    private func saveData(_ data: Data) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        result = url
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
        if mode == 0 {
            let options: [PDFDocumentWriteOption: Any] = [
                .optimizeImagesForScreenOption: true,
                .saveImagesAsJPEGOption: true
            ]
            guard let candidate = document.dataRepresentation(options: options),
                  let verified = PDFDocument(data: candidate),
                  verified.pageCount == document.pageCount,
                  verified.string == document.string else { return original }
            return candidate.count < original.count ? candidate : original
        }
        if mode == 2 && original.count <= target { return original }
        let attempts: [(CGFloat, CGFloat)] = mode == 2
            ? [(1800, 0.85), (1600, 0.65), (1200, 0.55), (900, 0.35), (650, 0.25)]
            : [(quality > 0.8 ? 1800 : quality > 0.5 ? 1400 : 900, CGFloat(quality))]
        var best = original
        for (limit, q) in attempts {
            try Task.checkCancellation()
            let candidate = try rasterize(document, limit: limit, quality: q)
            if candidate.count < best.count { best = candidate }
            if mode == 2 && best.count <= target { break }
        }
        return best
    }

    nonisolated private static func rasterize(_ document: PDFDocument, limit: CGFloat, quality: CGFloat) throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        var failure: Error?
        let data = renderer.pdfData { context in
            for index in 0..<document.pageCount {
                if failure != nil { break }
                autoreleasepool {
                    guard let page = document.page(at: index) else {
                        failure = CocoaError(.fileReadCorruptFile); return
                    }
                    let box = page.bounds(for: .mediaBox)
                    guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0,
                          box.width <= 14400, box.height <= 14400 else {
                        failure = CocoaError(.fileReadCorruptFile); return
                    }
                    let factor = min(2, limit / max(box.width, box.height))
                    let size = CGSize(width: max(1, box.width * factor), height: max(1, box.height * factor))
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let thumbnail = page.thumbnail(of: size, for: .mediaBox)
                    let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                        UIColor.white.setFill()
                        ctx.fill(CGRect(origin: .zero, size: size))
                        thumbnail.draw(in: CGRect(origin: .zero, size: size))
                    }
                    guard let jpeg = image.jpegData(compressionQuality: quality), let decoded = UIImage(data: jpeg) else {
                        failure = CocoaError(.fileWriteUnknown); return
                    }
                    let bounds = CGRect(origin: .zero, size: box.size)
                    context.beginPage(withBounds: bounds, pageInfo: [:])
                    decoded.draw(in: bounds)
                }
            }
        }
        if let failure { throw failure }
        guard let verified = PDFDocument(data: data), verified.pageCount == document.pageCount else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}


private enum StudioTool: String, Identifiable, Sendable {
    case ocr, imagesToPDF, pdfToImages
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ocr: return "Extraire le texte"
        case .imagesToPDF: return "Images vers PDF"
        case .pdfToImages: return "PDF vers images"
        }
    }
}

private struct StudioConversionView: View {
    @Environment(\.dismiss) private var dismiss
    let mode: StudioTool
    @State private var importing = false
    @State private var busy = false
    @State private var error: String?
    @State private var text = ""
    @State private var outputs: [URL] = []
    var body: some View {
        NavigationStack {
            List {
                Button("Choisir les fichiers", systemImage: "folder") { importing = true }.disabled(busy)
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
                            ShareLink(item: url) { Text(url.lastPathComponent) }
                        }
                    }
                }
            }
            .navigationTitle(mode.title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() }.disabled(busy) } }
            .fileImporter(isPresented: $importing, allowedContentTypes: mode == .imagesToPDF ? [.image] : mode == .ocr ? [.pdf, .image] : [.pdf], allowsMultipleSelection: mode == .imagesToPDF) { response in
                do {
                    let urls = try response.get()
                    guard !urls.isEmpty, urls.count <= 30 else { throw CocoaError(.fileReadTooLarge) }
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
                        } catch { self.error = error.localizedDescription }
                    }
                } catch { self.error = error.localizedDescription }
            }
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
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var document: PDFDocument?
    @State private var drawing = PKDrawing()
    @State private var placed: PDFAnnotation?
    @State private var output: URL?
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
                        Text("1. Dessinez votre signature").font(.headline)
                        StudioSignatureCanvas(drawing: $drawing)
                            .frame(height: 130)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.35)) }
                        Button("Effacer le tracé", systemImage: "eraser") {
                            drawing = PKDrawing()
                            removePlacement()
                        }
                        Text("2. Touchez la page pour placer la signature").font(.headline)
                        StudioSignaturePDFView(document: document, drawing: drawing) { annotation, page in
                            removePlacement()
                            page.addAnnotation(annotation)
                            placed = annotation
                        }
                        .frame(height: 340)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.35)) }
                        Text("Faites défiler les pages dans l’aperçu. Touchez de nouveau pour déplacer la signature.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Créer une copie signée", systemImage: "checkmark.seal") {
                            do {
                                guard let data = document.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
                                output = try StudioConversionEngine.export(data, ext: "pdf", name: "Document-signe")
                            } catch { self.error = error.localizedDescription }
                        }.buttonStyle(.borderedProminent).disabled(placed == nil)
                        if let output {
                            ShareLink(item: output) { Label("Partager ou enregistrer la copie", systemImage: "square.and.arrow.up") }
                            StudioLibrarySaveButton(urls: [output])
                        }
                    }
                }.padding()
            }
            .navigationTitle("Signer un PDF")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { response in
                do {
                    let data = try StudioConversionEngine.read(response.get(), remaining: 50_000_000)
                    let imported = try StudioConversionEngine.pdf(data)
                    removePlacement()
                    document = imported
                    drawing = PKDrawing()
                } catch { self.error = error.localizedDescription }
            }
            .alert("Signature impossible", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
        .onChange(of: drawing) { _, _ in removePlacement() }
    }

    private func removePlacement() {
        if let placed { placed.page?.removeAnnotation(placed) }
        placed = nil
        output = nil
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
    let onPlace: (PDFAnnotation, PDFPage) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.document = document
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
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

    final class Coordinator: NSObject {
        var parent: StudioSignaturePDFView
        init(_ parent: StudioSignaturePDFView) { self.parent = parent }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PDFView, !parent.drawing.strokes.isEmpty else { return }
            let tap = gesture.location(in: view)
            guard let page = view.page(for: tap, nearest: false) else { return }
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
                message = "\(outcome.0) document(s) enregistré(s)." + (outcome.1 > 0 ? " \(outcome.1) échec(s)." : "")
            }
        } label: {
            Label(busy ? "Enregistrement…" : "Ajouter à Mes documents", systemImage: "folder.badge.plus")
        }
        .disabled(busy)
        .alert("Bibliothèque", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }
}

private struct StudioLibraryView: View {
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
                    ForEach(["Tous", "PDF", "Word", "Images", "Texte"], id: \.self) { Text($0).tag($0) }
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
                        ShareLink(item: url) { Label("Partager", systemImage: "square.and.arrow.up") }
                        Button("Renommer", systemImage: "pencil") {
                            newName = url.deletingPathExtension().lastPathComponent
                            renaming = url
                        }
                        Button("Supprimer", systemImage: "trash", role: .destructive) { deleting = url }
                    }
                }
            }
            .navigationTitle("Mes documents")
            .searchable(text: $search)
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
                        if failed > 0 { error = "\(failed) fichier(s) non importé(s). Vérifiez leur format et leur taille." }
                    }
                } catch { self.error = error.localizedDescription }
            }
            .alert("Renommer le document", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Nom", text: $newName)
                Button("Annuler", role: .cancel) { renaming = nil }
                Button("Enregistrer") {
                    if let source = renaming {
                        do { try StudioLibrary.rename(source, to: newName); reload() }
                        catch { self.error = error.localizedDescription }
                    }
                    renaming = nil
                }
            }
            .confirmationDialog("Supprimer cette copie locale ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    if let source = deleting {
                        do { try FileManager.default.removeItem(at: source); reload() }
                        catch { self.error = error.localizedDescription }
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
        catch { self.error = error.localizedDescription }
    }
}
