import SwiftUI
import StoreKit

struct AboutView: View {
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("Pourquoi vos QR Codes n’expirent jamais")
                                    .font(.title2.bold())
                                Text("Le contenu est encodé directement dans les pixels du QR Code. Il n’y a aucun lien de redirection ni service qui puisse désactiver votre code.")
                                Label("Aucun serveur de redirection", systemImage: "checkmark.shield")
                                    .foregroundStyle(.green)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                        }
                        .navigationTitle("Permanence")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: { settingsRow("Pourquoi ça n’expire jamais", symbol: "checkmark.shield.fill", color: .green) }
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text("Confidentialité")
                                    .font(.title2.bold())
                                Text("Aucune donnée n’est collectée. Vos codes sont enregistrés sur l’iPhone et synchronisés avec votre compte iCloud privé lorsque celui-ci est disponible.")
                                Text("Si vous choisissez Apple Wallet, le contenu nécessaire est transmis temporairement au service de signature afin de créer la carte.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                        }
                        .navigationTitle("Confidentialité")
                        .navigationBarTitleDisplayMode(.inline)
                    } label: { settingsRow("0 donnée collectée", symbol: "lock.shield.fill", color: .green) }
                    settingsRow("Sauvegarde iCloud", symbol: "icloud.fill", color: .blue)
                }
                Section("Widget sur l’écran verrouillé") {
                    LabeledContent("1", value: "Enregistrez votre QR Code")
                    LabeledContent("2", value: "Ajoutez le widget depuis Personnaliser")
                    Text("Le widget sera disponible dans une prochaine version.").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        requestReview()
                    } label: {
                        settingsRow("Noter l’app", symbol: "star.fill", color: .yellow)
                    }
                    Link(destination: URL(string: "mailto:")!) {
                        settingsRow("Contact", symbol: "envelope.fill", color: .blue)
                    }
                    Link(destination: URL(string: "https://yaroconsulting.fr")!) {
                        settingsRow("Mes autres apps", symbol: "paperplane.fill", color: .purple)
                    }
                    LabeledContent("Version", value: "1.0")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Réglages")
        }
    }

    private func settingsRow(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color, in: RoundedRectangle(cornerRadius: 9))
            Text(title).foregroundStyle(.primary)
        }
        .frame(minHeight: 44)
    }
}
