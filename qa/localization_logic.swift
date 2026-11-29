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
        assert(AppLanguage.text("Traitement impossible", locale: ln, bundle: bundle) == "Mosala na fisyé elongi té")
        assert(AppLanguage.text("Rechercher un code", locale: ln, bundle: bundle) == "Luka")
        assert(AppLanguage.text("Choisir un PDF", locale: ln, bundle: bundle) == "Poná PDF")
        assert(AppLanguage.text("Scanner un document", locale: ln, bundle: bundle) == "Scanner mokanda")
        assert(AppLanguage.text("Signer un document", locale: ln, bundle: bundle) == "Tya sinyatire")
        assert(AppLanguage.text("Réduire le poids d’un PDF", locale: ln, bundle: bundle) == "Kitisa kilo ya PDF")
        assert(AppLanguage.text("Langue", locale: ln, bundle: bundle) == "Langue")
        assert(AppLanguage.text("Scanner un code QR", locale: ln, bundle: bundle) == "Scanner code QR")
        assert(AppLanguage.text("Copier le lien", locale: ln, bundle: bundle) == "Copier lien")
        assert(AppLanguage.text("Partager le lien", locale: ln, bundle: bundle) == "Kaba lien")
        assert(AppLanguage.text("Texte à ajouter", locale: ln, bundle: bundle) == "Komá texte")
        assert(AppLanguage.text("https://exemple.com", locale: ln, bundle: bundle) == "Tyá lien")
        assert(AppLanguage.text("Plein écran", locale: ln, bundle: bundle) == "Lakisá code QR na ngai")
        assert(AppLanguage.text("Compression en cours…", locale: ln, bundle: bundle) == "Tozali kokitisa kilo ya PDF")
        assert(AppLanguage.text("Poids du PDF réduit", locale: ln, bundle: bundle) == "Kilo ya PDF ekiti")
        assert(AppLanguage.text("Aucune réduction possible avec ce réglage. Le PDF d’origine est conservé.", locale: ln, bundle: bundle) == "Kilo ya PDF ekiti té. Compression ebimisi fisyé ya kilo moke té. Tobateli fisyé ya ebandeli.")
        for language in ["fr", "en", "es", "pt-BR", "ar", "ln"] {
            let locale = Locale(identifier: language)
            let reasons = [
                "Le PDF respecte déjà la taille maximale. L’original est conservé.",
                "Aucune réduction possible avec ce réglage. Le PDF d’origine est conservé.",
                "La compression a échoué. Votre PDF d’origine n’a pas été modifié. Vérifiez le fichier et réessayez."
            ].map { AppLanguage.text($0, locale: locale, bundle: bundle) }
            assert(Set(reasons).count == 3, "Distinct compression outcomes for \(language)")
        }
        assert(AppLanguage.text("Mes Codes", locale: ln, bundle: bundle) == "Ba code QR na ngai")
        assert(AppLanguage.text("Mes cartes", locale: ln, bundle: bundle) == "Ba carte na ngai")
        assert(AppLanguage.text("Ajouter à Apple Wallet", locale: ln, bundle: bundle) == "Tyá na Apple Wallet")
        assert(AppLanguage.text("Choisir la langue", locale: ln, bundle: bundle) == "Poná langue")
        assert(AppLanguage.text("Suivre l’iPhone", locale: ln, bundle: bundle) == "Landá langue ya iPhone")
        print("LOCALIZATION_LOGIC_OK")
    }
}
