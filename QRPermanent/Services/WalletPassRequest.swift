import Foundation

/// The saved Wallet surface style is separate from the foreground ink used for local QR images.
enum WalletPassFinish: String {
    case blue
    case titanium
    case matteBlack = "matte-black"
    case green

    static func resolve(serial: UUID, finishesJSON: String, isWiFi: Bool) -> WalletPassFinish {
        let finishes = (try? JSONDecoder().decode([String: String].self, from: Data(finishesJSON.utf8))) ?? [:]
        switch finishes[serial.uuidString] {
        // Persistence uses stable, untranslated keys, even when the displayed labels are localized.
        case "Bleu": return .blue
        case "Titane": return .titanium
        case "Noir mat": return .matteBlack
        case "Vert": return .green
        default: return isWiFi ? .blue : .titanium
        }
    }
}

struct WalletPassRequest: Encodable {
    let passType = "qrCode"
    let serialNumber: String
    let finish: String
    let title: String?
    let barcode: Barcode

    struct Barcode: Encodable {
        let format = "PKBarcodeFormatQR"
        let message: String
        let messageEncoding = "utf-8"
    }

    init(serial: UUID, payload: String, finish: WalletPassFinish, title: String? = nil) {
        serialNumber = serial.uuidString
        self.finish = finish.rawValue
        self.title = title.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        barcode = Barcode(message: payload)
    }
}
