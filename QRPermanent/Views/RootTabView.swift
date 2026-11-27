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
    @State private var result: URL?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                Section("Outils PDF") {
                    Button { scanning = true } label: {
                        tool("Scanner un document", "Photo vers PDF", "doc.viewfinder")
                    }.disabled(!VNDocumentCameraViewController.isSupported)
                    Button { merging = true; importing = true } label: {
                        tool("Fusionner des PDF", "Regroupez plusieurs fichiers", "doc.on.doc")
                    }
                    Button { merging = false; importing = true } label: {
                        tool("Ouvrir un PDF", "Importer depuis Fichiers", "folder")
                    }
                }
                if let result {
                    Section("Document prêt") {
                        ShareLink(item: result) { Label("Partager ou enregistrer", systemImage: "square.and.arrow.up") }
                    }
                }
                Section("À venir") {
                    tool("Compresser un PDF", "En développement", "arrow.down.right.and.arrow.up.left").foregroundStyle(.secondary)
                    tool("Convertir PDF / Word", "En développement", "arrow.left.arrow.right").foregroundStyle(.secondary)
                    tool("Diviser un PDF", "En développement", "scissors").foregroundStyle(.secondary)
                    tool("Signer un document", "En développement", "signature").foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Studio PDF")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf], allowsMultipleSelection: merging) { response in
                do {
                    let urls = try response.get()
                    guard !urls.isEmpty else { return }
                    let output = PDFDocument()
                    for url in urls {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        for index in 0..<doc.pageCount {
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
    private func save(_ document: PDFDocument) throws {
        guard document.pageCount > 0, let data = document.dataRepresentation() else {
            throw CocoaError(.fileWriteUnknown)
        }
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
