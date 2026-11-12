import Foundation

enum WiFiSecurity: String, CaseIterable, Identifiable {
    case wpa = "WPA"
    case wep = "WEP"
    case none = "Aucune"

    var id: String { rawValue }
    var encodedValue: String { self == .none ? "nopass" : rawValue }
}

struct BusinessCardDraft {
    var firstName = ""
    var lastName = ""
    var company = ""
    var jobTitle = ""
    var phone = ""
    var email = ""
    var website = ""
}

enum QRCodePayloadBuilder {
    static func wifi(networkName: String, password: String, security: WiFiSecurity, hidden: Bool) -> String {
        "WIFI:T:\(security.encodedValue);S:\(escapeWiFi(networkName));P:\(escapeWiFi(password));H:\(hidden ? "true" : "false");;"
    }

    static func vCard(from draft: BusinessCardDraft) -> String {
        let fullName = [draft.firstName, draft.lastName].filter { !$0.isEmpty }.joined(separator: " ")
        var lines = ["BEGIN:VCARD", "VERSION:3.0", "N:\(escapeVCard(draft.lastName));\(escapeVCard(draft.firstName));;;", "FN:\(escapeVCard(fullName))"]
        append("ORG", value: draft.company, to: &lines)
        append("TITLE", value: draft.jobTitle, to: &lines)
        append("TEL;TYPE=CELL", value: draft.phone, to: &lines)
        append("EMAIL", value: draft.email, to: &lines)
        append("URL", value: draft.website, to: &lines)
        lines.append("END:VCARD")
        return lines.joined(separator: "\n")
    }

    private static func append(_ key: String, value: String, to lines: inout [String]) {
        guard !value.isEmpty else { return }
        lines.append("\(key):\(escapeVCard(value))")
    }

    private static func escapeWiFi(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ":", with: "\\:")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func escapeVCard(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
