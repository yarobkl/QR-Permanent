import SwiftUI
import CloudKit
import Photos
import UIKit

struct AboutView: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var cloudStatusKey = "État iCloud non vérifiable"
    @State private var checkingCloud = false
    @State private var photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var copiedAddress = false
    @State private var linkFailed = false

    // Public, verified Yaro support and App Store destinations.
    private static let supportAddress = "contact@yaroconsulting.fr"
    private static let supportMail = URL(string: "mailto:contact@yaroconsulting.fr?subject=QR%20Permanent")!
    private static let supportWebsite = URL(string: "https://www.yaroconsulting.fr/")!
    private static let reviewURL = URL(string: "https://apps.apple.com/app/id6834140571?action=write-review")!
    private static let developerURL = URL(string: "https://apps.apple.com/developer/id6829908643")!
    private static let privacyURL = URL(string: "https://qr-permanent-wallet.vercel.app/privacy")!

    private var languageLocale: Locale {
        Locale(identifier: AppLanguage.resolve(selectedLanguage, preferredLanguages: Locale.preferredLanguages).rawValue)
    }

    private func tr(_ key: String) -> String {
        AppLanguage.text(key, locale: languageLocale)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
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
                    NavigationLink {
                        photoSettings
                    } label: {
                        settingsRow("Accès aux photos", symbol: "photo.on.rectangle", color: .blue)
                    }
                    .accessibilityIdentifier("settings.photos")
                }
                Section {
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text(verbatim: tr("Pourquoi vos QR Codes n’expirent jamais"))
                                    .font(.title2.bold())
                                Text(verbatim: tr("Le contenu est encodé directement dans les pixels du QR Code. Il n’y a aucun lien de redirection ni service qui puisse désactiver votre code."))
                                Text(verbatim: tr("Pour un QR Code contenant un lien, la destination doit rester disponible."))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Label(tr("Aucun serveur de redirection"), systemImage: "checkmark.shield")
                                    .foregroundStyle(.green)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                        }
                        .navigationTitle(Text(verbatim: tr("Permanence")))
                        .navigationBarTitleDisplayMode(.inline)
                    } label: { settingsRow("Pourquoi ça n’expire jamais", symbol: "checkmark.shield.fill", color: .green) }
                    .accessibilityIdentifier("settings.permanence")
                    NavigationLink {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                Text(verbatim: tr("Confidentialité"))
                                    .font(.title2.bold())
                                Text(verbatim: tr("Vos QR codes sont enregistrés sur l’iPhone. La synchronisation iCloud dépend des réglages de votre compte Apple."))
                                Text(verbatim: tr("Si vous choisissez Apple Wallet, le contenu nécessaire est transmis temporairement au service de signature afin de créer la carte."))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Button {
                                    openExternal(Self.privacyURL)
                                } label: {
                                    Label(tr("Politique de confidentialité"), systemImage: "arrow.up.right.square")
                                }
                                .accessibilityIdentifier("settings.privacy.policy")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                        }
                        .navigationTitle(Text(verbatim: tr("Confidentialité")))
                        .navigationBarTitleDisplayMode(.inline)
                    } label: { settingsRow("Confidentialité", symbol: "lock.shield.fill", color: .green) }
                    .accessibilityIdentifier("settings.privacy")
                    NavigationLink {
                        cloudSettings
                    } label: {
                        settingsRow("Sauvegarde iCloud", symbol: "icloud.fill", color: .blue)
                    }
                    .accessibilityIdentifier("settings.icloud")
                }
                // No WidgetKit target exists yet. Show the planned feature as
                // information, rather than instructions that cannot work.
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: tr("Widget sur l’écran verrouillé"))
                                .foregroundStyle(.primary)
                            Text(verbatim: tr("Le widget sera disponible dans une prochaine version."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lock.rectangle.on.rectangle")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("settings.widget.future")
                }
                Section {
                    Button {
                        openExternal(Self.reviewURL)
                    } label: {
                        settingsRow("Noter l’app", symbol: "star.fill", color: .yellow)
                    }
                    .accessibilityIdentifier("settings.review")
                    NavigationLink {
                        contactSettings
                    } label: {
                        settingsRow("Contact", symbol: "envelope.fill", color: .blue)
                    }
                    .accessibilityIdentifier("settings.contact")
                    Button {
                        openExternal(Self.developerURL)
                    } label: {
                        settingsRow("Mes autres apps", symbol: "paperplane.fill", color: .purple)
                    }
                    .accessibilityIdentifier("settings.otherapps")
                    LabeledContent {
                        Text(verbatim: appVersion)
                            .accessibilityIdentifier("settings.version")
                    } label: {
                        Text(verbatim: tr("Version"))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(verbatim: tr("Réglages")))
            .alert(Text(verbatim: tr("Impossible d’ouvrir ce lien.")), isPresented: $linkFailed) {
                Button(tr("OK"), role: .cancel) {}
            }
        }
    }

    private var cloudSettings: some View {
        List {
            Section {
                HStack {
                    Text(verbatim: tr("Compte iCloud"))
                    Spacer()
                    if checkingCloud {
                        ProgressView()
                            .accessibilityIdentifier("settings.icloud.checking")
                    } else {
                        Text(verbatim: tr(cloudStatusKey))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("settings.icloud.status")
                    }
                }
                Button(tr("Réessayer")) {
                    Task { await refreshCloudStatus() }
                }
                .disabled(checkingCloud)
                .accessibilityIdentifier("settings.icloud.refresh")
            } footer: {
                Text(verbatim: tr("La disponibilité du compte ne garantit pas la synchronisation. Les QR codes restent enregistrés localement. Les réglages iCloud sont gérés par iOS."))
            }
            Section {
                Button(tr("Ouvrir les réglages")) {
                    openSystemSettings()
                }
                .accessibilityIdentifier("settings.icloud.system")
            } footer: {
                Text(verbatim: tr("Dans les réglages de l’iPhone, ouvrez votre compte Apple puis iCloud pour gérer la synchronisation."))
            }
        }
        .navigationTitle(Text(verbatim: tr("Sauvegarde iCloud")))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            if scenePhase == .active { await refreshCloudStatus() }
        }
    }

    @MainActor
    private func refreshCloudStatus() async {
        guard !checkingCloud else { return }
        checkingCloud = true
        defer { checkingCloud = false }
        // Unsigned simulator QA cannot verify the production CloudKit account.
        // Never represent simulator account availability as a successful sync.
        #if targetEnvironment(simulator)
        cloudStatusKey = "État iCloud non vérifiable"
        #else
        do {
            // MARKETING_VERSION / bundle entitlement uses this same container.
            let status = try await CKContainer(identifier: "iCloud.com.yaroconsulting.qrpermanent").accountStatus()
            switch status {
            case .available: cloudStatusKey = "Compte disponible"
            case .noAccount: cloudStatusKey = "Aucun compte iCloud"
            case .restricted: cloudStatusKey = "Accès iCloud restreint"
            case .couldNotDetermine, .temporarilyUnavailable: cloudStatusKey = "État iCloud non vérifiable"
            @unknown default: cloudStatusKey = "État iCloud non vérifiable"
            }
        } catch {
            if !Task.isCancelled { cloudStatusKey = "État iCloud non vérifiable" }
        }
        #endif
    }

    private var photoStatusKey: String {
        switch photoStatus {
        case .authorized: return "Accès complet"
        case .limited: return "Accès limité aux photos autorisées"
        case .denied, .restricted: return "Accès refusé"
        case .notDetermined: return "Accès non demandé"
        @unknown default: return "Accès non demandé"
        }
    }

    private var photoSettings: some View {
        List {
            Section {
                Text(verbatim: tr(photoStatusKey))
                    .accessibilityIdentifier("settings.photos.status")
                Button(tr("Ouvrir les réglages")) {
                    openSystemSettings()
                }
                .accessibilityIdentifier("settings.photos.system")
            } footer: {
                Text(verbatim: tr("Vous pouvez autoriser seulement certaines photos."))
            }
        }
        .navigationTitle(Text(verbatim: tr("Accès aux photos")))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            if scenePhase == .active {
                photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            }
        }
    }

    private var contactSettings: some View {
        List {
            Section {
                Text(verbatim: Self.supportAddress)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settings.contact.address")
                Button(tr("Écrire au support")) {
                    openExternal(Self.supportMail)
                }
                .accessibilityIdentifier("settings.contact.mail")
                Button {
                    UIPasteboard.general.string = Self.supportAddress
                    copiedAddress = true
                } label: {
                    Label(tr(copiedAddress ? "Adresse copiée" : "Copier"), systemImage: copiedAddress ? "checkmark" : "doc.on.doc")
                }
                .accessibilityIdentifier("settings.contact.copy")
                Button(tr("Site Yaro Consulting")) {
                    openExternal(Self.supportWebsite)
                }
                .accessibilityIdentifier("settings.contact.site")
            }
        }
        .navigationTitle(Text(verbatim: tr("Contact")))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { copiedAddress = false }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            linkFailed = true
            return
        }
        openExternal(url)
    }

    private func openExternal(_ url: URL) {
        openURL(url) { accepted in
            if !accepted {
                Task { @MainActor in linkFailed = true }
            }
        }
    }

    private var languageSettings: some View {
        List {
            Section {
                ForEach(AppLanguage.allCases) { language in
                    let label = language == .system
                        ? tr("Suivre l’iPhone")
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
                Text(verbatim: tr("Choisir la langue"))
            } footer: {
                Text(verbatim: tr("Ce choix ne change pas la langue de l’iPhone. Les écrans système suivent les réglages d’iOS."))
            }
        }
        .navigationTitle(Text(verbatim: tr("Langue")))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func settingsRow(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color, in: RoundedRectangle(cornerRadius: 9))
            Text(verbatim: tr(title)).foregroundStyle(.primary)
        }
        .frame(minHeight: 44)
    }
}
