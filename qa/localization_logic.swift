import Foundation

@main
enum LocalizationLogicTests {
    static func main() {
        assert(AppLanguage.resolve("system", preferredLanguages: ["de-DE", "pt-PT"]) == .brazilianPortuguese)
        assert(AppLanguage.resolve("system", preferredLanguages: ["es-MX", "fr-FR"]) == .es)
        assert(AppLanguage.resolve("system", preferredLanguages: ["ar-SA", "en-US"]) == .ar)
        assert(AppLanguage.resolve("system", preferredLanguages: ["ln-CD", "fr-FR"]) == .ln)
        assert(AppLanguage.resolve("system", preferredLanguages: ["de-DE"]) == .fr)
        assert(AppLanguage.resolve("unsupported", preferredLanguages: ["en-GB"]) == .en)
        assert(AppLanguage.resolve("en", preferredLanguages: ["fr-FR"]) == .en)
        assert(AppLanguage.resolve("ln", preferredLanguages: ["ar-SA"]) == .ln)
        assert(AppLanguage.resolve("ar", preferredLanguages: ["fr-FR"]).isRightToLeft)
        assert(!AppLanguage.resolve("ln", preferredLanguages: ["ar-SA"]).isRightToLeft)

        let bundle = Bundle(path: CommandLine.arguments[1])!
        assert(AppLanguage.text("Langue", locale: Locale(identifier: "en"), bundle: bundle) == "Language")
        assert(AppLanguage.text("Langue", locale: Locale(identifier: "es-MX"), bundle: bundle) == "Idioma")
        assert(AppLanguage.text("Fichiers", locale: Locale(identifier: "ar-SA"), bundle: bundle) == "Fichiers")
        assert(AppLanguage.text("Réglages", locale: Locale(identifier: "ar-SA"), bundle: bundle) == "الإعدادات")
        assert(AppLanguage.text("Nouveau Code", locale: Locale(identifier: "pt_BR"), bundle: bundle) == "Novo código")
        let ln = Locale(identifier: "ln-CD")
        assert(AppLanguage.text("Partager le fichier", locale: ln, bundle: bundle) == "Kaba fisyé")
        assert(AppLanguage.text("Enregistrer le fichier", locale: ln, bundle: bundle) == "Batela fisyé")
        assert(AppLanguage.text("Ouvrir le fichier", locale: ln, bundle: bundle) == "Fungolá fisyé")
        assert(AppLanguage.text("Télécharger le fichier", locale: ln, bundle: bundle) == "Zwá fisyé")
        assert(AppLanguage.text("Traitement impossible", locale: ln, bundle: bundle) == "Traitement impossible")
        assert(AppLanguage.text("Rechercher un code", locale: ln, bundle: bundle) == "Luka")
        assert(AppLanguage.text("Choisir un PDF", locale: ln, bundle: bundle) == "Poná PDF")
        assert(AppLanguage.text("Scanner un document", locale: ln, bundle: bundle) == "Skana mokanda")
        assert(AppLanguage.text("Signer un document", locale: ln, bundle: bundle) == "Tya sinyatire")
        assert(AppLanguage.text("Réduire le poids d’un PDF", locale: ln, bundle: bundle) == "Kitisa kilo ya PDF")
        print("LOCALIZATION_LOGIC_OK")
    }
}
