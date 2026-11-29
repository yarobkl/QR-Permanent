// Appended to the exact release Studio source by QA only to access private routines.
struct StudioRelease24Fixture: View {
    @State private var state = "working"
    @State private var document: PDFDocument?
    @State private var ink: PDFAnnotation?

    var body: some View {
        VStack {
            Text(verbatim: state).accessibilityIdentifier("qa.pdf24.docx")
            if let document, let ink {
                StudioSignatureView(qaDocument: document, qaAnnotation: ink).qaExportForCheck()
            }
        }
        .task {
            guard document == nil else { return }
            do {
                let source = try StudioWordEngine.makePDF("QA studio PDF & edition\nSynthetic offline source")
                let input = try StudioConversionEngine.export(source, ext: "pdf", name: "Fixture-Source")
                let reader = try StudioConversionEngine.pdf(source)
                guard let page = reader.page(at: 0), page.annotations.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let conversion = try StudioConversionEngine.process([input], mode: .pdfToWord)
                guard conversion.urls.count == 1, let file = conversion.urls.first,
                      file.pathExtension == "docx", try Data(contentsOf: input) == source else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try FileManager.default.copyItem(at: file, to: output.appendingPathComponent("qa-result.docx"))
                try source.write(to: output.appendingPathComponent("qa-original.pdf"))
                let mark = PDFAnnotation(bounds: CGRect(x: 72, y: 76, width: 140, height: 60), forType: .ink, withProperties: nil)
                mark.color = .black
                let synthetic = UIBezierPath()
                synthetic.move(to: CGPoint(x: 5, y: 8))
                synthetic.addLine(to: CGPoint(x: 28, y: 49))
                synthetic.addLine(to: CGPoint(x: 48, y: 22))
                synthetic.addLine(to: CGPoint(x: 115, y: 34))
                mark.add(synthetic)
                page.addAnnotation(mark)
                state = "DOCX READY"
                document = reader
                ink = mark
            } catch {
                state = "DOCX FAILED: \(error)"
            }
        }
    }
}

extension StudioSignatureView {
    fileprivate init(qaDocument: PDFDocument, qaAnnotation: PDFAnnotation) {
        _document = State(initialValue: qaDocument)
        _placed = State(initialValue: qaAnnotation)
    }

    fileprivate func qaExportForCheck() -> some View {
        Text(verbatim: output == nil ? "QA ink pending" : "QA ink export")
            .task {
                exportSignedCopy()
                guard let output else { return }
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? FileManager.default.copyItem(at: output, to: docs.appendingPathComponent("qa-signed.pdf"))
            }
    }
}
