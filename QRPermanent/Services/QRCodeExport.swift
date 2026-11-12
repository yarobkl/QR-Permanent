import Foundation
import CoreTransferable
import UniformTypeIdentifiers

struct QRCodeExport: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { export in
            export.data
        }
        .suggestedFileName("QR-Code.png")
    }
}
