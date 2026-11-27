import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import VisionKit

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
    @State private var scanning = false
    @State private var merging = false
    @State private var compressing = false
    @State private var extracting = false
    @State private var firstPage = 1
    @State private var lastPage = 1
    @State private var report = ""
    @State private var quality = 0.65
    @State private var result: URL?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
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
                    }
                }
                Section("Compression et pages") {
                    Text("Compression par images : le texte sélectionnable, les liens et les signatures numériques ne sont pas conservés.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Slider(value: $quality, in: 0.25...0.85)
                    Button { merging = false; extracting = false; compressing = true; importing = true } label: {
                        tool("Compresser un PDF", "Qualité réglable", "arrow.down.right.and.arrow.up.left")
                    }
                    Stepper("Première page : \(firstPage)", value: $firstPage, in: 1...10000)
                    Stepper("Dernière page : \(lastPage)", value: $lastPage, in: firstPage...max(firstPage, 10000))
                    Button { merging = false; compressing = false; extracting = true; importing = true } label: {
                        tool("Extraire les pages", "Créer un nouveau PDF", "scissors")
                    }
                }
                Section("À venir") {
                    tool("Convertir PDF / Word", "En développement", "arrow.left.arrow.right").foregroundStyle(.secondary)
                    tool("Signer un document", "En développement", "signature").foregroundStyle(.secondary)
                }
            }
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
                            let original = try Data(contentsOf: url)
                            guard doc.pageCount <= 100, original.count <= 50_000_000 else { throw CocoaError(.fileReadTooLarge) }
                            let compressed = try compressedData(doc)
                            let chosen = compressed.count < original.count ? compressed : original
                            try saveData(chosen)
                            report = "\(original.count / 1024) Ko → \(chosen.count / 1024) Ko" + (chosen.count == original.count ? " — original conservé" : "")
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
    private func compressedData(_ document: PDFDocument) throws -> Data {
        let output = PDFDocument()
        for index in 0..<document.pageCount {
            try autoreleasepool {
                guard let page = document.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                let bounds = page.bounds(for: .mediaBox)
                guard bounds.width > 0, bounds.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
                let scale = min(1.5, 1600 / max(bounds.width, bounds.height))
                let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
                let image = page.thumbnail(of: size, for: .mediaBox)
                guard let jpeg = image.jpegData(compressionQuality: quality),
                      let decoded = UIImage(data: jpeg), let newPage = PDFPage(image: decoded) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                output.insert(newPage, at: output.pageCount)
            }
        }
        guard let data = output.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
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
