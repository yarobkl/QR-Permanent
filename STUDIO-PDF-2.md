# Studio PDF 2.0 — journal technique
Base : build TestFlight 2.1 (25), commit 964bb9a45dfea9085a4ecc9a71882f5d7cae82a9, branche feature/qr-pdf-fill-sign. Cette branche ne remplace ni main ni la version publique.

## Causes et correctifs
- Le PDF et son scroll natif étaient imbriqués dans un ScrollView SwiftUI avec hauteur de 340 pt. Le PDF utilise désormais l'espace flexible ; la planche de signature est indépendante.
- Les recognizers de pincement du document échouaient explicitement au profit d'un pincement d'annotation. Le zoom appartient désormais au PDF, le redimensionnement à la poignée visuelle.
- La saisie ajoutée devait être préparée hors document puis positionnée. Le champ apparaît désormais sur la page ciblée, avec clavier et validation ; les annotations demeurent des annotations.
- L'export est activé après une édition enregistrée et la copie est construite depuis le document en mémoire. Le chemin importé n'est jamais réécrit.
- La navigation préserve le contexte PDFKit et utilise la conversion de repères du PDF affiché plutôt que des coordonnées absolues.
- La signature manuscrite réutilisée reste locale via Keychain, sans certificat numérique.

## Texte original : hors de ce candidat
PDFKit ne réécrit pas les objets textuels d'un flux d'une page existante. Ne pas présenter annotations ou recomposition d'une page comme une édition de ce texte.
Piste à éprouver : PDFium statique via un pont Objective-C++, BSD avec notices transitives, compilation iOS arm64 et iPhone Simulator arm64 sans JS/XFA.
Références : [API d'édition](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/public/fpdf_edit.h), [sauvegarde](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/public/fpdf_save.h), [licence](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/LICENSE).
Première portée possible : PDF non chiffré, non signé, bloc texte unique modifiable, glyphes disponibles et texte compatible avec les limites. Il faut relire la copie avec un moteur indépendant, vérifier retrait de l'ancien texte, apparition du nouveau, rendu des zones non touchées, et hash inchangé de l'original. Les scans, polices incompatibles et PDF signés restent hors périmètre. Ce n'est pas un caviardage sécurisé.

## Preuves attendues
Le workflow QR Studio PDF 2 vérifie le simulateur iPhone 17 et conserve les résultats bruts. Une présence de code ou un test non exécuté n'est pas un résultat.
Appareil physique : zoom et gestes, pression mémoire, mode avion, coffre Keychain, partage/impression, Wallet réel et stockage CloudKit à vérifier à part. Cette branche ne prétend pas ajouter tous les outils décrits dans la mission.

La sortie TestFlight privée reste bloquée tant que la compilation, les tests iPhone 17 et les vérifications de non-régression demandées n’ont pas produit de preuve. La publication App Store nécessite une validation séparée.
