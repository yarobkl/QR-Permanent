# Yaro IA · Remplir un PDF depuis le chat : diagnostic

Base : TestFlight **2.1 (32)** = commit `ce4e6f3`, branche `beta/yaro-iphone-diagnostics`.
C'est la seule archive Xcode Cloud (« Bêta Studio PDF », 4 déc. 2026, 14 h 58 UTC) contenant le bouton
« Tester Apple Intelligence ». Numéros recoupés : 25 = `964bb9a`, 26 = `e34c7c1`, 27 = archive de validation `9bf8f67`
(puis 28 à 31 : `310c171` ×2 et `5286b44` ×2). À confirmer d'un coup d'œil dans App Store Connect → TestFlight → build 32 → Commit.

## Ce qui est prouvé (simulateur, CI GitHub macOS)

Journaux CI du 4 déc. (runs 47328423594 à 47338117363, branche `qa/yaro-chat-proof`) :

| Élément | Résultat |
|---|---|
| Disponibilité du modèle (`SystemLanguageModel.default.availability`) | `.available` |
| Étape 1, texte simple (« OK ») | **ÉCHEC** `GenerationError -1 → ModelManagerServices.ModelManagerError 1026` |
| Étape 2, réponse structurée | même échec |
| Étape 3, écriture PDF | jamais atteinte |
| Runtimes | iOS 26.5 (Xcode 26.5) et iOS 27.2 (Xcode 27.2) : même code |

La première étape en échec est la **requête texte simple**, sans PDF ni schéma. Ni le prompt, ni le schéma
`@Generable`, ni le moteur PDF ne sont donc en cause sur le simulateur. Le simulateur délègue le modèle au Mac hôte.
Les machines CI sont virtuelles, et le modèle n'y produit aucune réponse même quand la disponibilité vaut `.available`.
Le job `host-probe` du workflow `yaro-pdf-chat-diagnosis.yml` confirme ce point directement sur l'hôte
(`kern.hv_vmm_present`, puis appel FoundationModels sans application).

**Rien de cela ne vaut pour un iPhone.** Il reste à reproduire sur un appareil réel.

## Procédure minimale sur iPhone (5 min, aucune donnée réelle)

Il faut un iPhone compatible Apple Intelligence (iPhone 15 Pro ou plus récent), avec Apple Intelligence activée et le
modèle téléchargé (Réglages → Apple Intelligence et Siri).

1. Installer le build qui contient ce correctif (ou le build 32 pour l'état actuel).
2. Studio PDF → Remplir et signer → ouvrir n'importe quel PDF → panneau Yaro IA → « Diagnostic de la bêta » →
   « Tester Apple Intelligence ».
3. Recopier le bloc affiché (sélectionnable). Il contient uniquement : version et build, iOS, modèle d'appareil, langue,
   disponibilité, prise en charge de la langue, et pour chaque étape OK/ÉCHEC avec domaine, code et nom de cas :
   - 1. Réponse texte simple
   - 2. Réponse structurée (valeurs → identifiants), avec une demande fictive fixe
   - 3a. Moteur PDF seul (valeurs fixes, sans modèle)
   - 3b. Application au PDF des valeurs du modèle
   - « Première étape en échec : … »
4. Parcours complet : formulaire avec « Nom » et « Adresse ». Écrire « Je m’appelle Alma Démo, j’habite au 12 rue des Lilas »,
   vérifier les propositions (mention « Proposé par Apple Intelligence · sur l’appareil »), Appliquer, Créer une copie,
   rouvrir la copie. En cas d'échec, recopier la ligne « Dernier essai du chat : étape … ».

Version Xcode (Mac + iPhone en USB, build Debug) :

```
xcodebuild test -project QRPermanent.xcodeproj -scheme QRPermanent \
  -destination 'platform=iOS,id=<UDID>' -parallel-testing-enabled NO \
  -only-testing:QRPermanentUITests/YaroParcoursTests/testModelDiagnosticSteps \
  -only-testing:QRPermanentUITests/YaroParcoursTests/testModelScanFrench \
  -only-testing:QRPermanentUITests/YaroParcoursTests/testModelScanEnglish \
  -only-testing:QRPermanentUITests/YaroParcoursTests/testModelScanSpanish \
  -only-testing:QRPermanentUITests/YaroParcoursTests/testModelScanPortuguese
```

Les lignes `[YARO-…]` du journal donnent l'étape et le code. Le contenu des documents n'est jamais journalisé.

## Lecture des codes

| Résultat | Interprétation | Suite à donner |
|---|---|---|
| Indisponible · `appleIntelligenceNotEnabled` / `modelNotReady` | réglage ou téléchargement | activer, attendre le modèle |
| Étape 1 en échec, `ModelManagerError 1026` | le modèle système ne s'exécute pas sur l'appareil | pas un bug de l'app : réessayer après redémarrage et mise à jour d'iOS ; le secours manuel s'applique |
| Étape 1 OK, étape 2 en échec (`unsupportedLanguageOrLocale`, `decodingFailure`, `exceededContextWindowSize`, `guardrailViolation`…) | schéma ou prompt | correctif dans `YaroModel.suggest` |
| Étapes 1 et 2 OK, 3b en échec | écriture PDF | correctif dans le moteur PDF |
| Tout OK, mais le chat échoue | taille du catalogue ou langue du document | comparer la ligne « Dernier essai du chat » |

## Tests

- **Moteur PDF** (`testEngine*`) : seul le modèle est remplacé par une table fixe libellé → valeur, signalée à l'écran
  comme « Proposition de test (sans Apple Intelligence) ». Le reste du parcours est réel : scan, détection
  (Vision/OCR), validation des valeurs, propositions, approbation, écriture, export, réouverture. Le contrôle intégré
  à l'app vérifie la position de chaque valeur, l'absence d'autre ajout, le texte inchangé et l'original identique octet
  pour octet. Couverture : FR, EN, ES, PT (formulaires scannés) et un vrai formulaire public (médiathèque de Schirmeck,
  téléchargé en CI avec SHA-256 fixé, jamais versionné).
- **Modèle Apple** (`testModel*`, `testModelDiagnosticSteps`) : sans aucun substitut. Sur simulateur CI, l'échec 1026
  est attendu. Ces tests ne prouvent quelque chose que sur un iPhone.
- **Secours** (`testModelFailureLeavesManualPaths`) : en cas d'échec du modèle, aucune proposition n'est affichée,
  le message donne le code, et « Me guider » ouvre le premier champ détecté.
