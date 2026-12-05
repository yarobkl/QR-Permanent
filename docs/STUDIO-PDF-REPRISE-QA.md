# Validation Studio PDF

La branche `qa/studio-pdf-drafts` est réservée à la compilation et aux essais sur simulateur ; elle ne publie ni TestFlight, ni Vercel. Base : build 33 (commit `707fd93`). Yaro IA et CleanUp restent hors du parcours livré.

## Vérification sur iPhone compatible

Avec un PDF fictif de deux pages (champ de formulaire, texte sélectionnable, lien, seconde page scannée), noter le poids et faire une copie de la source avant de commencer.

1. Depuis Fichiers, ouvrir le PDF dans QR Permanent. Vérifier que le fichier est chargé et que « Remplir et signer » et « Réduire le poids » sont proposés. Refaire le test avec un autre fournisseur de fichiers si possible.
2. Choisir Texte, toucher une zone en bas de page, commencer une phrase. Vérifier que la zone reste lisible quand le clavier s’ouvre. Fermer l’app pendant la saisie, relancer et reprendre dans Récents. La dernière page et la phrase non validée doivent revenir.
3. Valider le texte, le déplacer et le redimensionner. Poser une date et la signature sur deux pages. Fermer et reprendre. Retoucher le texte, vérifier les positions, créer une copie, rouvrir cette copie et vérifier qu’elle contient les ajouts.
4. Modifier un bloc de texte du contenu original depuis les outils de Remplir et signer, et vérifier que l’ancien texte est vraiment remplacé. Un scan ne doit pas être présenté comme éditable. Vérifier que les annotations déjà posées, les liens et les champs sont conservés.
5. Avec un PDF scanné, « Réduire le poids » lance directement la compression après sélection : comparer les poids et la lisibilité à taille réelle. Avec un formulaire ou un PDF signé, vérifier que les annotations ne sont pas supprimées et qu’une absence de réduction est annoncée sans ambiguïté. Répéter avec un petit PDF déjà optimisé.
6. Revoir la source octet par octet. Supprimer un brouillon dans Récents et vérifier que ni la source ni une copie exportée ne disparaissent.

N’annoncer un build TestFlight qu’après confirmation de la distribution. Les tests simulateur ne valident pas le menu Partager réel ni le comportement du clavier sur tous les iPhone.
