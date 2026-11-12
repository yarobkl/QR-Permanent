import SwiftUI
import StoreKit

struct AboutView: View {
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        NavigationStack {
            List {
                Section("Pourquoi vos QR Codes n’expirent jamais") {
                    Text("Le contenu est encodé directement dans les pixels du QR Code. Tant que l’information reste valide, le code reste utilisable.")
                    Label("Aucun serveur de redirection", systemImage: "checkmark.shield")
                }
                Section("Confidentialité") {
                    Label("Aucune donnée collectée", systemImage: "lock.shield")
                    Label("Aucun compte requis", systemImage: "person.crop.circle.badge.xmark")
                    Label("Aucune publicité", systemImage: "nosign")
                    Text("Vos codes sont enregistrés sur l’iPhone et synchronisés avec votre iCloud privé lorsque celui-ci est disponible. Si vous choisissez Wallet, le contenu du code est transmis au service qui signe la carte.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Widget sur l’écran verrouillé") {
                    LabeledContent("1", value: "Enregistrez votre QR Code")
                    LabeledContent("2", value: "Ajoutez le widget depuis Personnaliser")
                    Text("Le widget sera disponible dans une prochaine version.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("Application") {
                    Button("Noter l’application sur l’App Store") { requestReview() }
                    LabeledContent("Version", value: "1.0")
                }
                Section("Découvrir mes autres créations") {
                    Link(destination: URL(string: "https://yaroconsulting.fr")!) { Label("Yaro Consulting", systemImage: "safari") }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("À propos")
        }
    }
}
