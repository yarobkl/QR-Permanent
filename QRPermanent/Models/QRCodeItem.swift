import Foundation
import SwiftData
import SwiftUI

enum QRCodeType: String, Codable, CaseIterable {
    case link
    case wifi
    case businessCard

    var title: LocalizedStringKey {
        switch self {
        case .link: "Lien / Réseau"
        case .wifi: "Wi-Fi"
        case .businessCard: "Carte Pro"
        }
    }

    var shortTitle: LocalizedStringKey { LocalizedStringKey(shortTitleKey) }

    var shortTitleKey: String {
        switch self {
        case .link: "Lien"
        case .wifi: "Wi-Fi"
        case .businessCard: "Carte Pro"
        }
    }

    var symbolName: String {
        switch self {
        case .link: "link"
        case .wifi: "wifi"
        case .businessCard: "person.crop.rectangle"
        }
    }
}

enum WalletStatus: String, Codable {
    case notCreated, pending, ready, added, failed
}

@Model
final class QRCodeItem {
    var id: UUID = UUID()
    var title: String = ""
    var typeRawValue: String = ""
    var payload: String = ""
    var foregroundColorHex: String = ""
    var backgroundColorHex: String = ""
    var symbolName: String?
    var isFavorite: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var walletStatusRawValue: String = ""
    @Attribute(.externalStorage) var imageData: Data?

    init(title: String, type: QRCodeType, payload: String,
         foregroundColorHex: String = "000000",
         backgroundColorHex: String = "FFFFFF",
         symbolName: String? = nil,
         imageData: Data? = nil) {
        self.id = UUID()
        self.title = title
        self.typeRawValue = type.rawValue
        self.payload = payload
        self.foregroundColorHex = foregroundColorHex
        self.backgroundColorHex = backgroundColorHex
        self.symbolName = symbolName
        self.isFavorite = false
        self.createdAt = .now
        self.updatedAt = .now
        self.walletStatusRawValue = WalletStatus.notCreated.rawValue
        self.imageData = imageData
    }

    var type: QRCodeType {
        get { QRCodeType(rawValue: typeRawValue) ?? .link }
        set { typeRawValue = newValue.rawValue }
    }

    var walletStatus: WalletStatus {
        get { WalletStatus(rawValue: walletStatusRawValue) ?? .notCreated }
        set { walletStatusRawValue = newValue.rawValue }
    }
}
