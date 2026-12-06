import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

private struct OriginalPDFBlock: Identifiable {
    let id: Int
    let box: CGRect
    let size: Float
    let text: String

    // Printed writing guides are not values or editable text fields.
    var isWritingGuide: Bool {
        !text.isEmpty && text.allSatisfy { $0.isWhitespace || ":：._…·•-–—".contains($0) }
    }

    var guidePrefix: String? {
        let spaces: Set<Character> = [" ", "\u{00a0}", "\u{202f}"]
        var end = text.startIndex
        while end < text.endIndex && spaces.contains(text[end]) { text.formIndex(after: &end) }
        if end < text.endIndex && ":：".contains(text[end]) { text.formIndex(after: &end) }
        while end < text.endIndex && spaces.contains(text[end]) { text.formIndex(after: &end) }
        var marks = 0
        for character in text[end...] {
            if character == "…" { marks += 3 }
            else if "._·".contains(character) { marks += 1 }
            else if !spaces.contains(character) { return nil }
        }
        return marks >= 3 ? String(text[..<end]) : nil
    }

    var listText: String {
        let cleaned = text.replacingOccurrences(
            of: #"(?:\s*[:：])?\s*[._…·•]{3,}(?:[ \t]+[._…·•]{2,})*\s*$"#,
            with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? text : cleaned
    }
}

// Adjacent runs can be edited as one candidate; the engine checks the exact
// object span and common style before writing any replacement.
private struct OriginalPDFRow: Identifiable {
    var parts: [OriginalPDFBlock]
    var id: Int { parts[0].id }
    var title: String { parts.map(\.listText).joined() }
    var text: String { parts.map(\.text).joined() }
    var size: Float { parts[0].size }
    var guidePrefix: String? { parts.count == 1 ? parts[0].guidePrefix : nil }
    var box: CGRect { parts.dropFirst().reduce(parts[0].box) { $0.union($1.box) } }

    static func make(_ blocks: [OriginalPDFBlock]) -> [Self] {
        var rows: [Self] = []
        for block in blocks where !block.isWritingGuide {
            if let previous = rows.last?.parts.last,
               rows[rows.count - 1].parts.count < 32,
               block.id == previous.id + 1,
               previous.listText == previous.text, block.listText == block.text,
               let a = previous.text.last, let b = block.text.first,
               a.isLetter, b.isLetter,
               previous.box.width > 0, block.box.width > 0,
               previous.box.height > 0, block.box.height > 0,
               abs(previous.size - block.size) <= 0.5,
               abs(previous.box.midY - block.box.midY) <= max(1, min(previous.box.height, block.box.height) * 0.2),
               block.box.minX >= previous.box.minX,
               abs(block.box.minX - previous.box.maxX) <= max(0.7, CGFloat(previous.size) * 0.13) {
                rows[rows.count - 1].parts.append(block)
            } else {
                rows.append(Self(parts: [block]))
            }
        }
        return rows
    }
}

private final class OriginalPDFScan {
    var blocks: [OriginalPDFBlock] = []
    static func read(_ bytes: Data, page: Int) -> (UInt32, [OriginalPDFBlock]) {
        let own = OriginalPDFScan()
        let status = bytes.withUnsafeBytes { raw in
            qrpdf_inspect(raw.baseAddress, raw.count, Int32(page), { context, block, text, count in
                guard let context, let text else { return }
                let own = Unmanaged<OriginalPDFScan>.fromOpaque(context).takeUnretainedValue()
                let b = block.bounds
                let box = CGRect(x: CGFloat(b.left), y: CGFloat(b.bottom),
                                 width: CGFloat(b.right-b.left), height: CGFloat(b.top-b.bottom))
                let value = String(decoding: UnsafeBufferPointer(start: text, count: count), as: UTF16.self)
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    own.blocks.append(OriginalPDFBlock(id: Int(block.index), box: box, size: block.point_size, text: value))
                }
            }, Unmanaged.passUnretained(own).toOpaque())
        }
        return (UInt32(status.rawValue), own.blocks)
    }
}

struct StudioOriginalPDFView: View {
    @Environment(\.dismiss) private var dismiss
    var source: URL? = nil
    var onExport: ((URL) -> Void)? = nil
    var startingPage: Int = 0
    var returnToEditor = false

    @State private var bytes: Data?
    @State private var pdf: PDFDocument?
    @State private var page = 0
    @State private var blocks: [OriginalPDFBlock] = []
    @State private var selection: OriginalPDFRow?
    @State private var editing: OriginalPDFRow?
    @State private var draft = ""
    @State private var draftEditorGeneration = UUID()
    @State private var draftFailure: String?
    @State private var size = 12.0
    @State private var alignment = 0
    @State private var recolor = false
    @State private var ink: Color = .primary
    @State private var undo: [Data] = []
    @State private var redo: [Data] = []
    @State private var importing = false
    @State private var pagePicker = false
    @State private var ocrOutput: String?
    @State private var showOCR = false
    @State private var showBlocks = false
    @State private var recognizing = false
    @State private var failure: String?
    @State private var export: URL?
    @State private var initial: Data?

    private var rows: [OriginalPDFRow] { OriginalPDFRow.make(blocks) }
    private var guideRows: [OriginalPDFRow] {
        blocks.filter { $0.guidePrefix != nil }.map { OriginalPDFRow(parts: [$0]) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let pdf {
                    VStack(spacing: 0) {
                        StudioOriginalCanvas(document: pdf, index: page, blocks: rows + guideRows, selected: selection,
                            onSelect: { candidate in
                                if let candidate, candidate.guidePrefix != nil || selection?.id == candidate.id { startEditing(candidate) }
                                else { selection = candidate; if candidate != nil { UISelectionFeedbackGenerator().selectionChanged() } }
                            }, onGesture: { block, delta, resize in
                                apply(block, dx: resize ? 0 : Float(delta.width), dy: resize ? 0 : Float(delta.height),
                                      points: resize ? min(144, max(5, block.size * Float(1 + delta.width / max(10, block.box.width)))) : 0)
                            })
                        if let selection {
                            HStack {
                                Button("Modifier", systemImage: "square.and.pencil") { startEditing(selection) }
                                Spacer()
                                Button("Supprimer", systemImage: "trash", role: .destructive) { apply(selection, remove: true) }
                            }.padding(12)
                        } else {
                            Text(blocks.isEmpty ? "Aucun bloc de texte éditable sur cette page." : "Touchez les pointillés pour remplir une ligne, ou un bloc pour modifier son texte.")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }
                        if let export {
                            VStack(spacing: 8) {
                                Label("PDF prêt", systemImage: "checkmark.circle")
                                    .font(.footnote).accessibilityIdentifier("original-pdf-exported")
                                HStack {
                                    StudioLibrarySaveButton(urls: [export], compact: true)
                                    Spacer()
                                    ShareLink(item: export) { Label("Partager", systemImage: "square.and.arrow.up") }
                                }
                            }.padding(12)
                        }
                        HStack(spacing: 18) {
                            Button("Page précédente", systemImage: "chevron.left") { go(page - 1) }.labelStyle(.iconOnly).disabled(page == 0)
                            Button("\(page + 1) / \(pdf.pageCount)") { pagePicker = true }.accessibilityIdentifier("original-pdf-page")
                            Button("Page suivante", systemImage: "chevron.right") { go(page + 1) }.labelStyle(.iconOnly).disabled(page + 1 >= pdf.pageCount)
                            Spacer()
                            Button("Blocs de texte", systemImage: "list.bullet") {
                                selection = nil
                                showBlocks = true
                            }.labelStyle(.iconOnly).disabled(blocks.isEmpty).accessibilityIdentifier("original-pdf-blocks")
                            Button("OCR local", systemImage: "text.viewfinder") { recognize() }.disabled(recognizing)
                        }.padding(12).background(.bar)
                    }
                } else {
                    ContentUnavailableView {
                        Label("Modifier le PDF", systemImage: "doc.text")
                    } description: {
                        Text("Modifiez le texte original lorsque la structure du document le permet.")
                    } actions: {
                        Button("Choisir un PDF") { importing = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Modifier le PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if pdf != nil {
                        Menu {
                            Button("Annuler", systemImage: "arrow.uturn.backward") { travel(back: true) }.disabled(undo.isEmpty)
                            Button("Rétablir", systemImage: "arrow.uturn.forward") { travel(back: false) }.disabled(redo.isEmpty)
                            Button(returnToEditor ? "Appliquer au brouillon" : "Enregistrer ou partager", systemImage: "square.and.arrow.up") { save() }.disabled(bytes == initial)
                            if let export { ShareLink(item: export) { Label("Partager", systemImage: "square.and.arrow.up") } }
                        } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Options de modification") }
                            .accessibilityIdentifier("original-pdf-options")
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
                do { try load(result.get()) } catch { failure = error.localizedDescription }
            }
            .task {
                #if DEBUG && targetEnvironment(simulator)
                let fixtureArgs = ProcessInfo.processInfo.arguments
                let scannedFixture = fixtureArgs.contains("--qr-original-pdf-scan-fixture")
                let guideFixture = fixtureArgs.contains("--qr-original-pdf-guide-fixture")
                if bytes == nil, scannedFixture || guideFixture || fixtureArgs.contains("--qr-original-pdf-fixture") {
                    let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
                    let sample: Data
                    if scannedFixture {
                        let raster = UIGraphicsImageRenderer(size: bounds.size).image { context in
                            context.cgContext.setFillColor(UIColor.white.cgColor)
                            context.cgContext.fill(bounds)
                            let style: [NSAttributedString.Key: Any] = [
                                .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                                .foregroundColor: UIColor.black
                            ]
                            ("FACTURE SCAN 2026" as NSString).draw(at: CGPoint(x: 45, y: 120), withAttributes: style)
                        }
                        sample = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                            context.beginPage()
                            raster.draw(in: bounds)
                        }
                    } else {
                        sample = Self.editableTestPDF(guide: guideFixture)
                    }
                    initial = sample
                    loadSnapshot(sample)
                    return
                }
                #endif
                if let source, bytes == nil {
                    do {
                        try load(source)
                        if let pdf { go(min(max(0, startingPage), pdf.pageCount - 1)) }
                    } catch { failure = error.localizedDescription }
                }
            }
            .sheet(item: $editing) { block in
                NavigationStack {
                    Form {
                        Section(block.guidePrefix != nil ? String(localized: "Ligne à remplir") : String(localized: "Texte original")) {
                            StudioOriginalDraftInput(text: $draft, generation: draftEditorGeneration)
                                .frame(minHeight: 44)
                            Button("Vider le champ") {
                                draft = ""
                                draftEditorGeneration = UUID()
                            }
                            .disabled(draft.isEmpty)
                            .accessibilityIdentifier("original-pdf-clear-input")
                            if let draftFailure {
                                Label(draftFailure, systemImage: "exclamationmark.circle")
                                    .font(.footnote).foregroundStyle(.red)
                                    .accessibilityIdentifier("original-pdf-draft-error")
                            }
                        }
                        if block.guidePrefix == nil {
                            Section("Mise en forme") {
                                Stepper("Taille : \(Int(size)) pt", value: $size, in: 5...144)
                                Picker("Alignement", selection: $alignment) {
                                    Text("Gauche").tag(0); Text("Centré").tag(1); Text("Droite").tag(2)
                                }
                                Toggle("Changer la couleur", isOn: $recolor)
                                if recolor { ColorPicker("Couleur", selection: $ink, supportsOpacity: false) }
                                Text("La police d’origine est conservée. Certaines polices incorporées n’acceptent pas de nouveaux caractères.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onChange(of: draft) { _, _ in draftFailure = nil }
                    .navigationTitle(block.guidePrefix != nil ? String(localized: "Remplir la ligne") : String(localized: "Modifier le bloc"))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Annuler") { editing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Valider") {
                                draftFailure = nil
                                if let prefix = block.guidePrefix {
                                    apply(block, text: prefix + draft.trimmingCharacters(in: .whitespacesAndNewlines),
                                          fromDraft: true)
                                } else {
                                    apply(block, text: draft, points: size == Double(block.size) ? 0 : Float(size),
                                          align: alignment, color: recolor ? UIColor(ink) : nil, fromDraft: true)
                                }
                            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.contains("\n"))
                        }
                    }
                }
            }
            .sheet(isPresented: $pagePicker) {
                NavigationStack {
                    List(0..<(pdf?.pageCount ?? 0), id: \.self) { i in Button("Page \(i + 1)") { go(i); pagePicker = false } }
                        .navigationTitle("Pages").toolbar { Button("Fermer") { pagePicker = false } }
                }
            }
            .sheet(isPresented: $showBlocks, onDismiss: {
                if let selection { startEditing(selection) }
            }) {
                NavigationStack {
                    List {
                        Section {
                            ForEach(rows) { row in
                                blockButton(row, title: row.title)
                                if row.parts.count > 1 {
                                    DisclosureGroup("Modifier un fragment") {
                                        ForEach(row.parts) { block in
                                            blockButton(OriginalPDFRow(parts: [block]), title: block.listText)
                                        }
                                    }
                                }
                            }
                        } footer: {
                            Text("Les fragments compatibles se modifient ensemble.")
                        }
                        if !guideRows.isEmpty {
                            Section("Lignes à remplir") {
                                ForEach(guideRows.indices, id: \.self) { index in
                                    blockButton(guideRows[index], title: String(localized: "Ligne à remplir \(index + 1)"))
                                        .accessibilityIdentifier("original-pdf-guide-\(index)")
                                }
                            }
                        }
                    }
                    .navigationTitle("Blocs de texte")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Fermer") {
                                selection = nil
                                showBlocks = false
                            }
                        }
                    }
                    .interactiveDismissDisabled()
                }
            }
            .sheet(isPresented: $showOCR) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Texte reconnu, non éditable dans l’image du PDF.").font(.subheadline.weight(.semibold))
                            Text(ocrOutput ?? "Aucun texte reconnu.").textSelection(.enabled)
                                .accessibilityIdentifier("original-pdf-recognized-text")
                        }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    }.navigationTitle("Reconnaissance locale").toolbar { Button("Fermer") { showOCR = false } }
                }
            }
            .alert("Édition PDF", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // An editable reference PDF using a standard, non-subset font.
    // UIKit's PDF renderer can emit subset-encoded fonts with different editability.
    private static func editableTestPDF(guide: Bool = false) -> Data {
        let standardStream = "BT /F1 20 Tf 72 430 Td (DATE 2026) Tj ET\nBT /F1 20 Tf 72 375 Td (D) Tj ET\nBT /F1 20 Tf 86.44 375 Td (emeurant) Tj ET\nBT /F1 20 Tf 72 220 Td (UNTOUCHED 0123456789) Tj ET\nBT /F1 12 Tf 72 150 Td (: ....................) Tj ET\n"
        let stream = guide
            ? "BT /F1 14 Tf 50 350 Td (Pr\\351nom) Tj ET\nBT /F1 14 Tf 107 350 Td (: ....................) Tj ET\nBT /F1 14 Tf 220 350 Td (Voisin) Tj ET\n"
            : standardStream
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream"
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = pdf.count
        pdf.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets {
            pdf.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8)
        }
        pdf.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return pdf
    }
    #endif

    private func load(_ url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 50 * 1024 * 1024 {
            throw CocoaError(.fileReadTooLarge)
        }
        let data = try Data(contentsOf: url)
        guard data.count <= 50 * 1024 * 1024, let document = PDFDocument(data: data), !document.isLocked else {
            throw CocoaError(.fileReadCorruptFile)
        }
        initial = data
        loadSnapshot(data, document: document)
    }

    private func loadSnapshot(_ data: Data, document: PDFDocument? = nil) {
        bytes = data
        pdf = document ?? PDFDocument(data: data)
        export = nil
        scan()
    }

    private func blockButton(_ block: OriginalPDFRow, title: String) -> some View {
        Button {
            selection = block
            showBlocks = false
        } label: {
            Text(verbatim: title).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func scan() {
        guard let bytes else { return }
        let (code, found) = OriginalPDFScan.read(bytes, page: page)
        blocks = found
        selection = nil
        if code != 0 { showFailure(code) }
    }

    private func startEditing(_ block: OriginalPDFRow) {
        draftFailure = nil
        draft = block.guidePrefix == nil ? block.text : ""
        size = min(144, max(5, Double(block.size)))
        alignment = 0; recolor = false; editing = block
    }

    private func go(_ index: Int) {
        guard let pdf, (0..<pdf.pageCount).contains(index) else { return }
        page = index; scan()
    }

    private func apply(_ block: OriginalPDFRow, text: String? = nil, remove: Bool = false,
                       dx: Float = 0, dy: Float = 0, points: Float = 0, align: Int = 0, color: UIColor? = nil, fromDraft: Bool = false) {
        guard let old = bytes else { return }
        var cmd = QRPDFEdit()
        cmd.index = Int32(block.id); cmd.remove = remove ? 1 : 0
        cmd.replace_guide = block.guidePrefix != nil ? 1 : 0
        cmd.replace = (text != nil && text != block.text) ? 1 : 0
        cmd.dx = dx; cmd.dy = dy; cmd.point_size = points; cmd.alignment = Int32(align)
        if let color {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
                cmd.set_color = 1; cmd.red = UInt32(min(255, max(0, r*255)).rounded())
                cmd.green = UInt32(min(255, max(0, g*255)).rounded()); cmd.blue = UInt32(min(255, max(0, b*255)).rounded())
            }
        }
        guard remove || cmd.replace != 0 || points > 0 || cmd.set_color != 0 || dx != 0 || dy != 0 || align != 0 else {
            if fromDraft { editing = nil }
            return
        }
        if block.parts.count > 1 && !remove {
            // Moving or formatting a compatible group keeps its full text.
            cmd.replace = 1
        }
        let units = Array((text ?? block.text).utf16) + [0]
        var rawOutput: UnsafeMutablePointer<UInt8>?
        var count = 0
        let status = units.withUnsafeBufferPointer { t in
            cmd.text = t.baseAddress
            return old.withUnsafeBytes { raw in
                qrpdf_edit_group(raw.baseAddress, raw.count, Int32(page), &cmd, Int32(block.parts.count), &rawOutput, &count)
            }
        }
        guard status.rawValue == 0, let rawOutput else { showFailure(UInt32(status.rawValue), inDraft: fromDraft); return }
        defer { qrpdf_free(rawOutput) }
        let updated = Data(bytes: rawOutput, count: count)
        guard let doc = PDFDocument(data: updated), let pdf, doc.pageCount == pdf.pageCount,
              let sourcePage = pdf.page(at: page), let outputPage = doc.page(at: page),
              Self.preservesPageStructure(sourcePage, outputPage) else {
            showFailure(5, inDraft: fromDraft)
            return
        }
        undo.append(old); if undo.count > 3 { undo.removeFirst() }; redo.removeAll()
        if fromDraft { editing = nil }
        loadSnapshot(updated, document: doc)
        selection = remove ? nil : rows.first { $0.id == block.id }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private static func preservesPageStructure(_ source: PDFPage, _ output: PDFPage) -> Bool {
        guard source.rotation == output.rotation,
              source.bounds(for: .mediaBox) == output.bounds(for: .mediaBox),
              source.bounds(for: .cropBox) == output.bounds(for: .cropBox),
              source.annotations.count == output.annotations.count else { return false }
        return zip(source.annotations, output.annotations).allSatisfy { pair in
            let (before, after) = pair
            return before.type == after.type && before.bounds == after.bounds &&
                before.contents == after.contents && before.fieldName == after.fieldName &&
                before.widgetStringValue == after.widgetStringValue
        }
    }

    private func travel(back: Bool) {
        guard let current = bytes else { return }
        if back, let previous = undo.popLast() { redo.append(current); loadSnapshot(previous) }
        if !back, let next = redo.popLast() { undo.append(current); loadSnapshot(next) }
    }

    private func save() {
        guard let bytes, bytes != initial else { return }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let url = folder.appendingPathComponent("PDF-modifie.pdf")
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            guard let stored = try? Data(contentsOf: url), stored == bytes,
                  let reopened = PDFDocument(data: stored), reopened.pageCount == pdf?.pageCount else {
                try? FileManager.default.removeItem(at: folder)
                showFailure(5)
                return
            }
            if let onExport { onExport(url); dismiss() }
            else { export = url }
        } catch { failure = error.localizedDescription }
    }

    private func recognize() {
        guard let source = pdf?.page(at: page), !recognizing else { return }
        let thumbnail = source.thumbnail(of: CGSize(width: 1600, height: 1900), for: .cropBox)
        guard let image = thumbnail.cgImage else { return }
        recognizing = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                do {
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                } catch { return nil as String? }
            }.value
            ocrOutput = result.flatMap { $0.isEmpty ? nil : $0 }
            recognizing = false; showOCR = true
        }
    }

    private func showFailure(_ code: UInt32, inDraft: Bool = false) {
        let message: String
        switch code {
        case 2: message = "Ce PDF est protégé ou contient une signature numérique. Il n’a pas été modifié."
        case 3: message = "Ce bloc ou ces caractères ne peuvent pas être modifiés sans altérer le document."
        case 4: message = "Ce changement ferait déborder ou chevaucher le texte. Réduisez la taille ou changez la position."
        case 5: message = "La modification n’a pas pu être confirmée à la réouverture. Le document est inchangé."
        case 6: message = "Impossible de vérifier ce texte avec la police intégrée au PDF. Le document est inchangé. Essayez d’autres caractères."
        default: message = "Impossible de lire ce PDF dans le mode d’édition."
        }
        if inDraft { draftFailure = message } else { failure = message }
    }
}

// The original PDF editor only accepts a single line. Keep the native
// input synchronized even when a programmatic clear happens during editing.
private struct StudioOriginalDraftInput: UIViewRepresentable {
    @Binding var text: String
    let generation: UUID

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.text = text
        field.placeholder = String(localized: "Texte")
        field.accessibilityLabel = field.placeholder
        field.accessibilityIdentifier = "original-pdf-input"
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let resetting = context.coordinator.parent.generation != generation
        context.coordinator.parent = self
        if resetting {
            // End any marked/composing input before writing the new value.
            context.coordinator.isResetting = true
            defer { context.coordinator.isResetting = false }
            field.unmarkText()
            field.text = text
            field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument)
        } else if field.markedTextRange == nil && field.text != text {
            field.text = text
        }
    }

    final class Coordinator: NSObject {
        var parent: StudioOriginalDraftInput
        var isResetting = false
        init(_ parent: StudioOriginalDraftInput) { self.parent = parent }

        @objc func editingChanged(_ field: UITextField) {
            guard !isResetting, field.markedTextRange == nil else { return }
            let value = field.text ?? ""
            if parent.text != value { parent.text = value }
        }
    }
}

private struct StudioOriginalCanvas: UIViewRepresentable {
    let document: PDFDocument
    let index: Int
    let blocks: [OriginalPDFRow]
    let selected: OriginalPDFRow?
    let onSelect: (OriginalPDFRow?) -> Void
    let onGesture: (OriginalPDFRow, CGSize, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.displayBox = .cropBox
        view.document = document
        view.autoScales = true
        view.accessibilityIdentifier = "original-pdf-canvas"
        let c = context.coordinator
        c.view = view
        view.addSubview(c.border); view.addSubview(c.handle)
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:)))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = c
        tap.require(toFail: pan)
        view.addGestureRecognizer(tap); view.addGestureRecognizer(pan)
        for event in [Notification.Name.PDFViewScaleChanged, .PDFViewPageChanged] {
            NotificationCenter.default.addObserver(c, selector: #selector(Coordinator.viewport(_:)), name: event, object: view)
        }
        c.attachScroll(in: view, prioritize: pan)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        let changed = view.document !== document
        context.coordinator.parent = self
        let priorScale = view.scaleFactor
        if changed { view.document = document; view.autoScales = true }
        if let target = document.page(at: index), view.currentPage !== target { view.go(to: target) }
        if changed && priorScale > view.scaleFactorForSizeToFit && priorScale <= view.maxScaleFactor {
            view.scaleFactor = priorScale
        }
        context.coordinator.render()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: StudioOriginalCanvas
        weak var view: PDFView?
        let border = UIView(), handle = UIView()
        var observer: NSKeyValueObservation?
        var origin: CGRect?
        var resizing = false

        init(_ value: StudioOriginalCanvas) {
            parent = value
            super.init()
            border.layer.borderWidth = 1
            border.layer.borderColor = UIColor.systemTeal.cgColor
            border.isUserInteractionEnabled = false
            handle.backgroundColor = .systemTeal
            handle.layer.cornerRadius = 5
            handle.frame.size = CGSize(width: 10, height: 10)
            handle.isUserInteractionEnabled = false
            border.isHidden = true; handle.isHidden = true
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        func attachScroll(in view: UIView, prioritize pan: UIPanGestureRecognizer) {
            for subview in view.subviews {
                if let scroll = subview as? UIScrollView, observer == nil {
                    scroll.panGestureRecognizer.require(toFail: pan)
                    observer = scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in self?.render() }
                }
                attachScroll(in: subview, prioritize: pan)
            }
        }

        @objc func viewport(_ n: Notification) { render() }

        func render() {
            guard origin == nil, let view, let selected = parent.selected, let page = view.currentPage else {
                if origin == nil { border.isHidden = true; handle.isHidden = true }
                return
            }
            let frame = view.convert(selected.box, from: page).standardized
            border.isHidden = !frame.intersects(view.bounds)
            handle.isHidden = border.isHidden
            setFrame(frame)
        }

        private func setFrame(_ frame: CGRect) {
            guard let view else { return }
            border.frame = frame
            handle.center = CGPoint(x: frame.maxX, y: frame.maxY)
            view.bringSubviewToFront(border); view.bringSubviewToFront(handle)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let view, parent.selected != nil, !border.isHidden else { return false }
            let p = gestureRecognizer.location(in: view)
            let delta = (gestureRecognizer as? UIPanGestureRecognizer)?.translation(in: view) ?? .zero
            return border.frame.insetBy(dx: -8, dy: -9).contains(CGPoint(x: p.x-delta.x, y: p.y-delta.y))
                || handle.frame.insetBy(dx: -14, dy: -14).contains(CGPoint(x: p.x-delta.x, y: p.y-delta.y))
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let page = view.currentPage else { return }
            let p = view.convert(gesture.location(in: view), to: page)
            let hit = parent.blocks.filter { $0.box.insetBy(dx: -3, dy: -4).contains(p) }
                .min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
            parent.onSelect(hit)
        }

        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            guard let view, let page = view.currentPage, let selected = parent.selected else { return }
            let delta = gesture.translation(in: view)
            switch gesture.state {
            case .began:
                origin = border.frame
                let here = gesture.location(in: view)
                resizing = handle.frame.insetBy(dx: -14, dy: -14).contains(CGPoint(x: here.x-delta.x, y: here.y-delta.y))
            case .changed:
                guard let origin else { return }
                if resizing {
                    let ratio = max(0.25, 1 + delta.x/max(10, origin.width))
                    setFrame(CGRect(origin: origin.origin, size: CGSize(width: origin.width*ratio, height: origin.height*ratio)))
                } else { setFrame(origin.offsetBy(dx: delta.x, dy: delta.y)) }
            case .ended:
                let a = view.convert(CGPoint.zero, to: page)
                let b = view.convert(CGPoint(x: delta.x, y: delta.y), to: page)
                origin = nil; render()
                parent.onGesture(selected, CGSize(width: b.x-a.x, height: b.y-a.y), resizing)
            case .cancelled, .failed:
                origin = nil; render()
            default: break
            }
        }
    }
}
