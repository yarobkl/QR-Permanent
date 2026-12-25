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

/// Only non-secret display labels are derived. The encoded QR value remains
/// exactly the original sender payload. Explicit user names take precedence.
enum WalletCardTitle {
    static func resolve(customTitle: String?, payload: String, category: String,
                        fallback: String, legacyUntitled: Set<String> = []) -> String {
        let custom = clean(customTitle ?? "")
        if !custom.isEmpty && !legacyUntitled.contains(custom) { return custom }
        let suggested: String?
        switch category {
        case "wifi": suggested = wifiSSID(payload)
        case "businessCard":
            suggested = vCardField("FN", payload: payload) ?? vCardField("ORG", payload: payload)
        case "link":
            if let components = URLComponents(string: payload.trimmingCharacters(in: .whitespacesAndNewlines)),
               let scheme = components.scheme?.lowercased(), ["https","http"].contains(scheme),
               let host = components.host, !host.isEmpty {
                suggested = host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
            } else { suggested = nil }
        default: suggested = nil
        }
        let candidate = clean(suggested ?? "")
        return candidate.isEmpty ? clean(fallback) : candidate
    }

    private static func clean(_ name: String) -> String {
        var safe = ""
        for scalar in name.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            safe.unicodeScalars.append(scalar)
        }
        return String(safe.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").prefix(80))
    }

    private static func wifiSSID(_ payload: String) -> String? {
        guard payload.hasPrefix("WIFI:") else { return nil }
        var field = ""
        var escaped = false
        for char in payload.dropFirst(5) {
            if escaped { field.append(char); escaped = false }
            else if char == "\\" { escaped = true }
            else if char == ";" {
                if field.hasPrefix("S:") { return String(field.dropFirst(2)) }
                field = ""
            } else { field.append(char) }
        }
        return field.hasPrefix("S:") ? String(field.dropFirst(2)) : nil
    }

    private static func vCardField(_ key: String, payload: String) -> String? {
        guard payload.uppercased().hasPrefix("BEGIN:VCARD") else { return nil }
        for line in payload.split(whereSeparator: { $0.isNewline }) {
            guard line.uppercased().hasPrefix(key + ":") else { continue }
            let value = clean(String(line.dropFirst(key.count + 1))
                .replacingOccurrences(of: "\\n", with: " ")
                .replacingOccurrences(of: "\\;", with: ";")
                .replacingOccurrences(of: "\\,", with: ",")
                .replacingOccurrences(of: "\\\\", with: "\\"))
            if !value.isEmpty { return value }
        }
        return nil
    }
}

struct WalletPassRequest: Encodable {
    let passType = "qrCode"
    let serialNumber: String
    let finish: String
    let title: String?
    let category: String?
    let categoryLabel: String?
    let barcode: Barcode

    struct Barcode: Encodable {
        let format = "PKBarcodeFormatQR"
        let message: String
        let messageEncoding = "utf-8"
    }

    init(serial: UUID, payload: String, finish: WalletPassFinish, title: String? = nil,
         category: String? = nil, categoryLabel: String? = nil) {
        serialNumber = serial.uuidString
        self.finish = finish.rawValue
        self.title = title.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        self.category = category
        self.categoryLabel = categoryLabel
        barcode = Barcode(message: payload)
    }
}

