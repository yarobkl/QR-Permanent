import SwiftUI
import StoreKit

struct AboutView: View {
    @State private var screenshotLanguages = false
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue
    @Environment(\.requestReview) private var requestReview

    private var languageLocale: Locale {
        Locale(identifier: AppLanguage.resolve(StoreScreenshotFixture.language ?? selectedLanguage, preferredLanguages: Locale.preferredLanguages).rawValue)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        languageSettings
                    } label: {
                        settingsRow("Langue", symbol: "globe", color: .blue)
                    }
                    .accessibilityIdentifier("settings.language")
                }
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
                    LabeledContent("1") { Text("Enregistrez votre QR Code") }
                    LabeledContent("2") { Text("Ajoutez le widget depuis Personnaliser") }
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
            .navigationTitle(Text(verbatim: AppLanguage.text("Réglages", locale: languageLocale)))
            .navigationDestination(isPresented: $screenshotLanguages) { languageSettings }
            .task {
                guard StoreScreenshotFixture.scene == "languages" else { return }
                screenshotLanguages = true
                StoreScreenshotFixture.mark()
            }
        }
    }

    private var languageSettings: some View {
        List {
            Section {
                ForEach(AppLanguage.allCases) { language in
                    let label = language == .system
                        ? AppLanguage.text("Suivre l’iPhone", locale: languageLocale)
                        : language.endonym
                    Button {
                        selectedLanguage = language.rawValue
                    } label: {
                        HStack {
                            Text(verbatim: label)
                            Spacer()
                            if (AppLanguage(rawValue: selectedLanguage) ?? .system) == language {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .accessibilityLabel(Text(verbatim: label))
                    .accessibilityAddTraits(selectedLanguage == language.rawValue ? .isSelected : [])
                    .accessibilityIdentifier("settings.language." + language.rawValue)
                }
            } header: {
                Text("Choisir la langue")
            } footer: {
                Text("Ce choix ne change pas la langue de l’iPhone. Les écrans système suivent les réglages d’iOS.")
            }
        }
        .navigationTitle(Text(verbatim: AppLanguage.text("Langue", locale: languageLocale)))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func settingsRow(_ title: LocalizedStringKey, symbol: String, color: Color) -> some View {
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
