# Studio PDF : édition du texte original
Base : commit e34c7c15 de QR Permanent 2.1 (26). Branche de développement, hors TestFlight.

## Direction
Apple PDFKit sélectionne le texte existant, affiche les pages et modifie les annotations et champs, mais n’expose pas d’API réécrivant les objets de texte du contenu de page. PDFium est lié comme moteur natif local et permet de modifier l'objet existant puis de régénérer le flux de contenu. Aucun téléversement de PDF. Vision traite l'image d'une page uniquement pour l’OCR à la demande ; l’image n’écrase jamais le PDF et l’OCR n’est pas présenté comme du texte natif.

## Incrément
Mode Modifier le PDF distinct de Remplir et signer ; garde la modification d'annotations et la réécriture de page déjà existantes, sous leurs propres libellés. Candidat limité aux objets texte horizontaux visibles de premier niveau pris en charge. Modifier partiellement une chaîne par le champ de texte ; déplacer, ajuster la taille, recolorer, changer l'ancrage et supprimer l'objet. La reconstruction conserve sa police et refuse un résultat non vérifié. Le filtre géométrique bloque les débordements et nouveaux chevauchements détectés avec les autres objets texte et formulaires XObject. Annuler/rétablir garde trois instantanés ; export en copie locale. OCR reconnu dans une vue distincte. Un formulaire à champs est toujours pris en charge par Remplir et signer. Un PDF verrouillé/chiffré ou comportant une signature numérique est refusé pour l’édition de contenu.

Les polices et styles arbitraires, les vrais paragraphes répartis sur plusieurs objets, les écritures complexes, l’italique/gras/souligné substituables, le reflow et l’édition de texte tracé dans des images/XObjects ne sont pas livrés. Ne pas considérer les tests de collision comme une garantie contre tout chevauchement avec un décor complexe.

## Barrières avant distribution
- Vérifier les en-têtes, licences/mentions et le XCFramework signé, iPhone et simulateur, dépendance épinglée et auditée. Cette branche ne doit pas être distribuée tant que ces points et le contrat utilisateur ne sont pas couverts.
- Exécuter les tests iOS de non-régression du build 26 ; vérifier les signatures et liens après réouverture ; tester sur un iPhone physique.
- Tests moteur indépendants dans Tools/OriginalPDF/verify.py sur six profils synthétiques (CV, contrat, facture, formulaire, scan, rapport 25 pages). Le jeu synthétique n’utilise aucun document personnel. Vérifier la non-régression sur des fichiers plus complexes avant une nouvelle archive.

## Provenance vérifiée pour le candidat iOS
- Le ZIP du XCFramework correspond au SHA-256 déclaré dans `Vendor/QRPdfium/Package.swift`.
- Les 14 sections Mach-O porteuses de données du binaire iPhone arm64 correspondent octet pour octet à celles du binaire amont `chromium/8125`. Les en-têtes de chargement Mach-O ne font pas partie de cette comparaison ; le repackaging change notamment le nom d’installation.
- Les notices de la distribution arm64 et de l’empaqueteur sont intégrées aux ressources de l’app. Vérifier leur présence dans l’archive signée avant distribution. Le framework téléchargé n’est pas signé : contrôler sa signature après incorporation par Xcode et la validation Apple.
- Avec la bibliothèque amont de même version sur Linux, `Tools/OriginalPDF/verify.py` passe les six cas synthétiques. Cela ne remplace ni les tests iOS, ni la validation des polices intégrées, ni la vérification d’une archive signée.

## Reprise de validation
- Pour les polices intégrées, aucun changement non vérifiable n'est accepté. En cas de refus, l'iPhone garde le brouillon ouvert et affiche un motif ; l'original n'est pas touché.
- Le test moteur optionnel avec DejaVu Sans réduit vérifie qu'un nouveau nombre composé de glyphes présents reste éditable, et qu'un caractère absent ne génère pas de copie.
- Avant l'envoi interne, exécuter `bash Tools/verify-signed-qr-archive.sh <bundle-signe.app>` sur macOS. Ce contrôle vérifie le bundle, les binaires iPhone arm64, les notices et la signature de distribution. Il ne distribue rien et ne remplace pas un essai sur iPhone.

## Validation Xcode Cloud sans diffusion
- Le workflow manuel séparé utilise une action Archive iOS, préparation de distribution « None », aucun post-traitement de diffusion et la variable `QR_VALIDATE_ARCHIVE=1`.
- Le script ci_post_xcodebuild.sh exécute la vérification en mode sans distribution : certificat Apple (développement accepté), équipe attendue, arm64 iPhoneOS, signature imbriquée et avis de licence. Un succès ici ne prouve pas une signature de distribution TestFlight. Le contrôle strict par défaut garde l'exigence Apple Distribution pour le futur envoi.
- Le build 27 a compilé et exporté ; le contrôle a révélé que Xcode Cloud fournit un dossier d’export. Le vérificateur ouvre désormais un dossier d’export, un IPA, un bundle ou une archive. S’il dispose de l’export signé Apple Distribution dans Xcode Cloud, il le contrôle strictement sur place, sans envoi.
- Incident TestFlight 29 : dyld ne trouvait pas PDFium au démarrage sur iPhone 16 Plus. Le framework avait passé le contrôle de présence et de signature, mais le binaire ne demandait pas à dyld de chercher dans le répertoire Frameworks de l’app. Les deux configurations de l’app définissent maintenant ce chemin. Le contrôle des archives iPhone vérifie aussi le LC_RPATH de l’app, la dépendance de l’app et le nom d’installation du framework ; la branche Studio PDF applique ce même contrôle à l’export avant la diffusion.
