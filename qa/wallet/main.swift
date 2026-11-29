import Foundation

let serial = UUID(uuidString: "A3811C52-07B5-4A9D-AB9E-F3FE8C760FF2")!
let otherSerial = UUID(uuidString: "5E5299B1-63D3-4CB6-AD05-CEFB891CAD12")!
let payload = "https://example.invalid/synthetic-wallet-qr"
let cases = [("Bleu", "blue"), ("Titane", "titanium"), ("Noir mat", "matte-black"), ("Vert", "green")]

func request(_ value: String, isWiFi: Bool = false) throws -> WalletPassRequest {
    let json = try JSONEncoder().encode([serial.uuidString: value, otherSerial.uuidString: "Noir mat"])
    let finish = WalletPassFinish.resolve(serial: serial, finishesJSON: String(decoding: json, as: UTF8.self), isWiFi: isWiFi)
    return WalletPassRequest(serial: serial, payload: payload, finish: finish)
}

let packets = try cases.map { name, expected in
    let value = try request(name, isWiFi: name != "Bleu")
    precondition(value.finish == expected)
    return value
}
let absent = "{\"\(otherSerial.uuidString)\":\"Vert\"}"
precondition(WalletPassFinish.resolve(serial: serial, finishesJSON: absent, isWiFi: true) == .blue)
precondition(WalletPassFinish.resolve(serial: serial, finishesJSON: absent, isWiFi: false) == .titanium)
precondition(WalletPassFinish.resolve(serial: serial, finishesJSON: "invalid JSON", isWiFi: false) == .titanium)
print(String(decoding: try JSONEncoder().encode(packets), as: UTF8.self))
