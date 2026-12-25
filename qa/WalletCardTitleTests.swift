import Foundation

@main
struct WalletCardTitleTests {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            guard condition() else { fatalError(label) }
            count += 1
        }
        let wifi = #"WIFI:T:WPA;S:Cafe\;Guest;P:never-display-me;H:false;;"#
        check(WalletCardTitle.resolve(customTitle: nil, payload: wifi, category: "wifi", fallback: "Wi-Fi") == "Cafe;Guest", "SSID only, escaped semicolon")
        check(!WalletCardTitle.resolve(customTitle: nil, payload: wifi, category: "wifi", fallback: "Wi-Fi").contains("never-display-me"), "password not displayed")
        check(WalletCardTitle.resolve(customTitle: "My custom title", payload: wifi, category: "wifi", fallback: "Wi-Fi") == "My custom title", "explicit name preserved")
        let web = "https://www.example.com/private?token=sample#fragment"
        check(WalletCardTitle.resolve(customTitle: "Nouveau lien", payload: web, category: "link", fallback: "Lien", legacyUntitled: ["Nouveau lien"]) == "example.com", "host only; old placeholder corrected")
        check(WalletCardTitle.resolve(customTitle: "  ", payload: "unstructured private text", category: "link", fallback: "Lien") == "Lien", "no arbitrary payload display")
        let person = "BEGIN:VCARD\nVERSION:3.0\nFN:Camille Test\nEMAIL:test@example.com\nTEL:000\nEND:VCARD"
        check(WalletCardTitle.resolve(customTitle: nil, payload: person, category: "businessCard", fallback: "Carte Pro") == "Camille Test", "vCard full name only")
        let company = "BEGIN:VCARD\nFN:\nORG:Example Co\nTEL:000\nEND:VCARD"
        check(WalletCardTitle.resolve(customTitle: nil, payload: company, category: "businessCard", fallback: "Carte Pro") == "Example Co", "company-only contact")
        check(WalletCardTitle.resolve(customTitle: String(repeating:"A", count: 120),payload:web,category:"link",fallback:"Lien").count == 80, "bounded title")
        let serial = UUID(uuidString: "D8C6D246-45B6-49CA-B828-0EECD873212A")!
        let request = WalletPassRequest(serial: serial, payload: wifi, finish: .blue, title: "Cafe;Guest", category: "wifi", categoryLabel: "Réseau Wi-Fi")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String:Any]
        check(json["title"] as? String == "Cafe;Guest", "name transmitted")
        check(json["category"] as? String == "wifi" && json["categoryLabel"] as? String == "Réseau Wi-Fi", "stable category and localized label")
        let code = json["barcode"] as! [String:Any]
        check(code["message"] as? String == wifi && code["format"] as? String == "PKBarcodeFormatQR", "QR payload and format unchanged")
        check(json["serialNumber"] as? String == serial.uuidString, "serial unchanged")
        let old = WalletPassRequest(serial: serial, payload: web, finish: .titanium)
        let oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String:Any]
        check(oldJSON["category"] == nil && oldJSON["categoryLabel"] == nil, "old client compatibility")
        print("WALLET_CARD_TITLE_OK: \(count) checks")
    }
}
