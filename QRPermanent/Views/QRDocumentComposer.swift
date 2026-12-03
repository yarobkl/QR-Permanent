import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Vision
import UIKit
import CoreTransferable

/// A plain, high-contrast rendering of the original payload, with a four-module quiet zone.
private struct QRDocumentMatrix {
    let count: Int
    let runs: [CGRect]

    init(payload: String) throws {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard !payload.isEmpty, let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent, format: .RGBA8,
                                                    colorSpace: CGColorSpaceCreateDeviceRGB()),
              image.width == image.height, (21...200).contains(image.width), image.bitsPerPixel == 32,
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data),
              CFDataGetLength(data) >= image.bytesPerRow * image.height else {
            throw QRCodeGeneratorError.generationFailed
        }
        let side = image.width
        func dark(_ x: Int, _ y: Int) -> Bool { bytes[y * image.bytesPerRow + x * 4] < 128 }
        // Core Image may already include a border. Strip it, then use an explicit quiet zone.
        let occupied = (0..<side).filter { row in (0..<side).contains { column in dark(column, row) } }
        let columns = (0..<side).filter { column in (0..<side).contains { row in dark(column, row) } }
        guard let top = occupied.first, let bottom = occupied.last,
              let left = columns.first, let right = columns.last,
              bottom - top == right - left, bottom - top >= 20 else {
            throw QRCodeGeneratorError.generationFailed
        }
        count = bottom - top + 9
        var outputRuns: [CGRect] = []
        for y in top...bottom {
            var x = left
            while x <= right {
                if !dark(x, y) { x += 1; continue }
                let start = x
                repeat { x += 1 } while x <= right && dark(x, y)
                outputRuns.append(CGRect(x: CGFloat(start - left + 4), y: CGFloat(y - top + 4),
                                         width: CGFloat(x - start), height: 1))
            }
        }
        runs = outputRuns
    }

    func path(in rect: CGRect) -> CGPath {
        let unit = rect.width / CGFloat(count)
        let path = CGMutablePath()
        for run in runs {
            path.addRect(CGRect(x: rect.minX + run.minX * unit, y: rect.minY + run.minY * unit,
                                width: run.width * unit, height: unit))
        }
        return path
    }

    func draw(_ ctx: CGContext, in rect: CGRect, white: Bool) {
        ctx.saveGState()
        if white { ctx.setFillColor(UIColor.white.cgColor); ctx.fill(rect) }
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.setAllowsAntialiasing(false)
        ctx.addPath(path(in: rect))
        ctx.fillPath()
        ctx.restoreGState()
    }

    var svg: Data {
        let body = runs.map { r in
            "M\(Int(r.minX)) \(Int(r.minY))h\(Int(r.width))v1h-\(Int(r.width))z"
        }.joined()
        return Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="\(count * 16)" height="\(count * 16)" viewBox="0 0 \(count) \(count)" shape-rendering="crispEdges"><path fill="#000" d="\(body)"/></svg>
            """.utf8)
    }
}

private enum QRDocumentSource {
    case pdf(Data)
    case photo(UIImage)

    init(data: Data, isPDF: Bool) throws {
        guard data.count <= 50_000_000 else { throw CocoaError(.fileReadTooLarge) }
        if isPDF {
            guard let doc = PDFDocument(data: data), !doc.isLocked, !doc.isEncrypted,
                  (1...250).contains(doc.pageCount) else { throw CocoaError(.fileReadCorruptFile) }
            self = .pdf(data)
        } else {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 4096
                  ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
            self = .photo(UIImage(cgImage: image))
        }
    }

    // PDF preview, verification and export all use the same normalized CropBox and rotation.
    static func pageSize(_ page: CGPDFPage) throws -> CGSize {
        let box = page.getBoxRect(.cropBox)
        let rotated = page.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        guard size.width.isFinite, size.height.isFinite, (1...16000).contains(size.width),
              (1...16000).contains(size.height) else { throw CocoaError(.fileReadCorruptFile) }
        return size
    }

    static func drawPDF(_ page: CGPDFPage, annotations: [PDFAnnotation], in ctx: CGContext, size: CGSize) {
        ctx.saveGState()
        let box = CGRect(origin: .zero, size: size)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(box)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        for annotation in annotations where annotation.shouldPrint {
            annotation.draw(with: .cropBox, in: ctx)
        }
        ctx.restoreGState()
    }

    func preview(_ index: Int) throws -> UIImage {
        switch self {
        case .photo(let photo): return photo
        case .pdf(let data):
            guard let doc = PDFDocument(data: data), let documentPage = doc.page(at: index), let page = documentPage.pageRef else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let size = try Self.pageSize(page)
            let scale = 1600 / max(size.width, size.height)
            let pixels = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
            return Self.renderer(pixels).image { context in
                context.cgContext.scaleBy(x: scale, y: scale)
                Self.drawPDF(page, annotations: documentPage.annotations, in: context.cgContext, size: size)
            }
        }
    }

    var pageCount: Int {
        if case .pdf(let data) = self { return PDFDocument(data: data)?.pageCount ?? 0 }
        return 1
    }

    static func renderer(_ size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    func output(page index: Int, qr: QRDocumentMatrix, placement: QRDocumentPlacement, white: Bool) throws -> (Data, String) {
        switch self {
        case .photo(let image):
            let size = image.size
            let output = Self.renderer(size).pngData { context in
                image.draw(in: CGRect(origin: .zero, size: size))
                qr.draw(context.cgContext, in: placement.rect(in: size), white: white)
            }
            return (output, "png")
        case .pdf(let data):
            guard let doc = PDFDocument(data: data), let page = doc.page(at: index),
                  let ref = page.pageRef else { throw CocoaError(.fileReadCorruptFile) }
            let size = try Self.pageSize(ref)
            let bounds = CGRect(origin: .zero, size: size)
            let output = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                context.beginPage()
                Self.drawPDF(ref, annotations: page.annotations, in: context.cgContext, size: size)
                qr.draw(context.cgContext, in: placement.rect(in: size), white: white)
            }
            guard let replacementDoc = PDFDocument(data: output),
                  let replacement = replacementDoc.page(at: 0) else { throw CocoaError(.fileWriteUnknown) }
            doc.insert(replacement, at: index + 1)
            doc.removePage(at: index)
            guard let final = doc.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
            return (final, "pdf")
        }
    }
}

private struct QRDocumentPlacement {
    var center = CGPoint(x: 0.5, y: 0.5)
    var scale: CGFloat = 0.26

    func rect(in size: CGSize) -> CGRect {
        let side = min(size.width, size.height) * scale
        return CGRect(x: min(max(center.x * size.width - side / 2, 0), size.width - side),
                      y: min(max(center.y * size.height - side / 2, 0), size.height - side),
                      width: side, height: side)
    }

    func changing(by translation: CGSize, zoom: CGFloat, in size: CGSize) -> Self {
        guard size.width > 0, size.height > 0 else { return self }
        var copy = self
        let origin = rect(in: size)
        copy.center = CGPoint(x: (origin.midX + translation.width) / size.width,
                              y: (origin.midY + translation.height) / size.height)
        copy.scale = min(max(scale * zoom, 0.05), 0.95)
        let bounded = copy.rect(in: size)
        copy.center = CGPoint(x: bounded.midX / size.width, y: bounded.midY / size.height)
        return copy
    }
}

struct QRDocumentButton: View {
    let payload: String
    @State private var showing = false

    var body: some View {
        Button("Ajouter à un document", systemImage: "doc.badge.plus") { showing = true }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("qr-add-to-document")
            .sheet(isPresented: $showing) { QRDocumentComposer(payload: payload) }
    }
}

private struct QRDocumentComposer: View {
    let payload: String
    @Environment(\.dismiss) private var dismiss
    @State private var matrix: QRDocumentMatrix?
    @State private var source: QRDocumentSource?
    @State private var preview: UIImage?
    @State private var page = 0
    @State private var placement = QRDocumentPlacement()
    @State private var white = false
    @State private var placed = true
    @State private var recent = [URL]()
    @State private var pickingFile = false
    @State private var takingPhoto = false
    @State private var chosenPhoto: PhotosPickerItem?
    @State private var loading = false
    @State private var problem = false
    @State private var readable: Bool?
    @State private var export: URL?
    @State private var svg: URL?
    @State private var temporaryFolder: URL?
    @State private var inputName = ""
    @GestureState private var drag: CGSize = .zero
    @GestureState private var zoom: CGFloat = 1

    var body: some View {
        NavigationStack {
            Group {
                if let preview, let matrix { editor(preview, matrix: matrix) }
                else { sources }
            }
            .navigationTitle("Ajouter à un document")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.pdf, .image]) { result in
                guard case .success(let url) = result else { return }
                open(url)
            }
            .sheet(isPresented: $takingPhoto) {
                QRDocumentCamera { photo in
                    takingPhoto = false
                    if let photo {
                        do {
                            let crop = CGRect(origin: .zero, size: photo.size)
                            let factor = min(1, 4096 / max(photo.size.width, photo.size.height))
                            let size = CGSize(width: crop.width * factor, height: crop.height * factor)
                            guard size.width > 0, size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
                            let prepared = QRDocumentSource.renderer(size).image { _ in
                                photo.draw(in: CGRect(origin: .zero, size: size))
                            }
                            try begin(.photo(prepared), named: "")
                        } catch { problem = true }
                    }
                }
                .ignoresSafeArea()
            }
            .alert("Impossible de préparer le document.", isPresented: $problem) {
                Button("OK", role: .cancel) {}
            }
            .task {
                if matrix == nil {
                    do {
                        let value = try QRDocumentMatrix(payload: payload)
                        matrix = value
                        svg = try write(value.svg, named: "QR-Code", ext: "svg")
                    } catch { problem = true }
                }
                recent = ((try? QRStudioDocuments.savedFiles()) ?? [])
                    .filter { ["pdf", "jpg", "jpeg", "png", "heic"].contains($0.pathExtension.lowercased()) }
                    .map { url in (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                    .sorted { $0.1 > $1.1 }.prefix(8).map { $0.0 }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--qr-composer-fixture"),
                   let example = try? makeFixture() {
                    recent.insert(example, at: 0)
                }
                #endif
            }
            .task(id: chosenPhoto) {
                guard let choice = chosenPhoto else { return }
                loading = true
                defer { if !Task.isCancelled { loading = false; chosenPhoto = nil } }
                do {
                    guard let data = try await choice.loadTransferable(type: Data.self) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    guard !Task.isCancelled else { return }
                    try begin(QRDocumentSource(data: data, isPDF: false), named: "")
                } catch { if !Task.isCancelled { problem = true } }
            }
        }
        .onDisappear {
            if let temporaryFolder { try? FileManager.default.removeItem(at: temporaryFolder) }
        }
    }

    private var sources: some View {
        List {
            Section {
                Button("Parcourir Fichiers", systemImage: "folder") { pickingFile = true }
                PhotosPicker(selection: $chosenPhoto, matching: .images) {
                    Label("Choisir une photo", systemImage: "photo")
                }
                Button("Prendre une photo", systemImage: "camera") { takingPhoto = true }
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
            }
            .disabled(loading || matrix == nil)
            Section("Documents récents") {
                if recent.isEmpty {
                    Text("Aucun PDF ni image dans le Studio PDF.").foregroundStyle(.secondary)
                }
                ForEach(recent, id: \.self) { url in
                    Button { open(url) } label: { Label(url.lastPathComponent, systemImage: "doc") }
                        .disabled(loading || matrix == nil)
                }
            }
            if let svg {
                Section {
                    ShareLink(item: svg) { Label("Exporter en SVG transparent", systemImage: "square.and.arrow.up") }
                }
            }
            if loading { ProgressView() }
        }
    }

    private func editor(_ image: UIImage, matrix: QRDocumentMatrix) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                if (source?.pageCount ?? 0) > 1 {
                    HStack {
                        Button { changePage(-1) } label: { Image(systemName: "chevron.backward") }
                            .accessibilityLabel("Page précédente").disabled(page == 0)
                        Spacer()
                        Text("Page \(page + 1) / \(source?.pageCount ?? 1)").monospacedDigit()
                        Spacer()
                        Button { changePage(1) } label: { Image(systemName: "chevron.forward") }
                            .accessibilityIdentifier("qr-document-next")
                            .accessibilityLabel("Page suivante").disabled(page + 1 >= (source?.pageCount ?? 1))
                    }.buttonStyle(.bordered)
                }
                GeometryReader { proxy in
                    let size = proxy.size
                    let current = placement.changing(by: drag, zoom: zoom, in: size)
                    let rect = current.rect(in: size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                            .accessibilityHidden(true)
                        if placed {
                            Canvas { graphics, _ in
                                if white { graphics.fill(Path(rect), with: .color(.white)) }
                                graphics.fill(Path(matrix.path(in: rect)), with: .color(.black))
                            }.allowsHitTesting(false)
                            Rectangle()
                                .fill(.clear)
                                .overlay { Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
                                .frame(width: rect.width, height: rect.height)
                                .contentShape(Rectangle())
                                .position(x: rect.midX, y: rect.midY)
                                .gesture(DragGesture(coordinateSpace: .named("qr-document-canvas"))
                                    .updating($drag) { value, state, _ in state = value.translation }
                                    .onEnded { value in
                                        placement = placement.changing(by: value.translation, zoom: 1, in: size)
                                        invalidate()
                                    })
                                .simultaneousGesture(MagnifyGesture()
                                    .updating($zoom) { value, state, _ in state = value.magnification }
                                    .onEnded { value in
                                        placement = placement.changing(by: .zero, zoom: value.magnification, in: size)
                                        invalidate()
                                    })
                                .accessibilityLabel("Position du QR")
                                .accessibilityAction(named: Text("Recentrer")) { placement = QRDocumentPlacement(); invalidate() }
                        }
                    }.coordinateSpace(name: "qr-document-canvas").clipped()
                }
                .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
                .frame(maxWidth: 520, maxHeight: 540)
                .environment(\.layoutDirection, .leftToRight)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                if placed {
                    Slider(value: Binding(get: { Double(placement.scale) }, set: {
                        placement.scale = CGFloat($0); invalidate()
                    }), in: 0.05...0.95) { Text("Taille du QR") }
                    HStack {
                        Button("Recentrer", systemImage: "scope") { placement = QRDocumentPlacement(); invalidate() }
                        Spacer()
                        Button("Retirer le QR", systemImage: "trash", role: .destructive) { placed = false; invalidate() }
                    }.font(.subheadline)
                    Toggle("Fond blanc", isOn: $white)
                        .onChange(of: white) { _, _ in invalidate() }
                    if case .pdf? = source {
                        Text("La copie PDF est destinée à l’impression. Les liens, champs et signatures numériques de la page modifiée ne sont pas conservés. L’original reste intact.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("Tester le scan", systemImage: "checkmark.viewfinder") { save(matrix, verify: true) }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("qr-document-test-scan")
                    if let readable {
                        Label(LocalizedStringKey(readable ? "QR reconnu sur la copie." : "Scan non confirmé : agrandissez le QR ou activez le fond blanc."),
                              systemImage: readable ? "checkmark.circle" : "exclamationmark.triangle")
                            .font(.footnote)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier(readable ? "qr-document-scan-pass" : "qr-document-scan-fail")
                    }
                    if let export {
                        ShareLink(item: export) { Label("Partager ou enregistrer la copie", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Préparer la copie", systemImage: "doc.badge.plus") { save(matrix, verify: true) }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Replacer le QR", systemImage: "qrcode") { placed = true }
                        .buttonStyle(.borderedProminent)
                }
                Button("Changer de document") { invalidate(); preview = nil; source = nil }
            }.frame(maxWidth: 520).padding()
        }
    }

    private func open(_ url: URL) {
        do {
            let isPDF = url.pathExtension.lowercased() == "pdf"
                || (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .pdf)) == true
            let data = try QRStudioDocuments.read(url)
            try begin(QRDocumentSource(data: data, isPDF: isPDF), named: url.deletingPathExtension().lastPathComponent)
        } catch { problem = true }
    }

    private func begin(_ input: QRDocumentSource, named name: String) throws {
        let first = try input.preview(0)
        source = input; preview = first; inputName = name
        page = 0; placement = QRDocumentPlacement(); white = false; placed = true
        invalidate()
    }

    private func changePage(_ offset: Int) {
        let target = page + offset
        do {
            guard let source, (0..<source.pageCount).contains(target) else { return }
            preview = try source.preview(target)
            page = target
            invalidate()
        } catch { problem = true }
    }

    private func invalidate() {
        // Keep prior shared copies alive until the composer closes.
        readable = nil; export = nil
    }

    private func save(_ matrix: QRDocumentMatrix, verify: Bool) {
        guard let source, placed else { return }
        do {
            let (data, ext) = try source.output(page: page, qr: matrix, placement: placement, white: white)
            if verify {
                let output = try QRDocumentSource(data: data, isPDF: ext == "pdf")
                let verifiedPage = try output.preview(ext == "pdf" ? page : 0)
                guard let pixels = verifiedPage.cgImage else { throw CocoaError(.fileReadCorruptFile) }
                let rect = placement.rect(in: CGSize(width: CGFloat(pixels.width), height: CGFloat(pixels.height))).integral
                let request = VNDetectBarcodesRequest()
                request.symbologies = [.qr]
                // Test only the inserted area; another identical barcode elsewhere must not pass.
                if let crop = pixels.cropping(to: rect) {
                    try? VNImageRequestHandler(cgImage: crop).perform([request])
                    let visionMatch = request.results?.contains { $0.payloadStringValue == payload } ?? false
                    // Core Image is a local fallback on systems where Vision's detector is unavailable.
                    let coreImageMatch = !visionMatch && CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])?.features(in: CIImage(cgImage: crop))
                        .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                        .contains(payload) == true
                    readable = visionMatch || coreImageMatch
                } else { readable = false }
            }
            let stem = inputName.isEmpty ? "QR-Document" : String(inputName.prefix(50)) + "-QR"
            export = try write(data, named: stem, ext: ext)
        } catch { problem = true }
    }

    #if DEBUG
    private func makeFixture() throws -> URL {
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for number in 1...2 {
                context.beginPage()
                ("Fixture page \(number)" as NSString).draw(at: CGPoint(x: 42, y: 64),
                                                              withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        guard let pdf = PDFDocument(data: data), let second = pdf.page(at: 1) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        second.rotation = 90
        second.setBounds(CGRect(x: 18, y: 25, width: 384, height: 550), for: .cropBox)
        guard let output = pdf.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return try write(output, named: "QR fixture", ext: "pdf")
    }
    #endif

    private func write(_ data: Data, named name: String, ext: String) throws -> URL {
        let parent = temporaryFolder ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("QR-Composer-\(UUID().uuidString)", isDirectory: true)
        temporaryFolder = parent
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "-")
        let path = folder.appendingPathComponent(safe).appendingPathExtension(ext)
        try data.write(to: path, options: [.atomic, .completeFileProtection])
        return path
    }
}

private struct QRDocumentCamera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            completion(info[.originalImage] as? UIImage)
        }
    }
}
