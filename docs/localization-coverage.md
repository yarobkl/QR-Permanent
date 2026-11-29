# Localisation de l’application

## Périmètre

Le sélecteur **Réglages → Langue** se base sur les langues préférées de l’iPhone par défaut, garde le choix manuel propre à l’application, et prend en charge l’arabe de droite à gauche. Français, anglais, espagnol, portugais du Brésil, arabe et Lingála.

Les textes concernés sont ceux que QR Permanent fournit : onglets, création de QR (lien, Wi-Fi et contact), liste, présentation et personnalisation des cartes, action Wallet dans l’app, Studio PDF et ses opérations (numériser, fusionner, ouvrir, partager, compresser, extraire, annoter, réécrire, convertir, signer et bibliothèque), résultats, confirmations, messages d’erreur et réglages.

Les écrans et libellés qui appartiennent à iOS (sélecteur de fichiers, feuille native de partage, caméra et autorisations, fiche d’ajout native Wallet, affichage du badge Apple Pay/Wallet, clavier) restent contrôlés par Apple. Le texte descriptif d’autorisation de caméra fourni par l’app existe en six langues ; iOS choisit la version pour l’alerte système. L’app ne traduit pas les fichiers, les liens, les noms de réseaux, les titres saisis ni le contenu d’un QR. La carte émise par le serveur et l’écran Wallet d’iOS sont hors de ce changement. Aucun changement d’App Store Connect n’est effectué.

## Inventaire et contrôle

- Le comptage se fait par clé de traduction unique du catalogue français, pas par occurrence de texte ni par écran. Chaque catalogue comporte les mêmes clés et les mêmes paramètres de format. Les termes communs et exacts approuvés, notamment « Langue », peuvent être identiques entre langues sans être des replis.
- Les intitulés futurs « Scanner code QR », « Kaba lien », « Historique » et « Zwá fisyé » sont dans le glossaire. Le dépôt principal n’a actuellement ni scan QR natif, ni partage d’un lien brut, ni écran d’historique distinct, ni route de téléchargement du prototype de document en ligne. Aucun contrôle factice n’a été ajouté.
- Le texte Lingála mérite une relecture native, notamment pour les avertissements PDF/Wallet et les paragraphes longs. Les entrées exactes indiquées par l’utilisateur sont signalées dans le [tableau de relecture](lingala-review.tsv) ; tout le reste est une proposition, pas une validation native.
- Les tests incluent la parité entre catalogues, les paramètres de format, les libellés Lingála confirmés, la distinction des trois raisons de compression, la logique de choix automatique et l’ouverture de l’écran Langue sur simulateur.
