# QR Permanent

Application SwiftUI iOS 17+ de création de QR Codes permanents, sans compte, publicité ni abonnement.

## Ouvrir le projet

1. Ouvrir `QRPermanent.xcodeproj` dans Xcode 15 ou une version ultérieure.
2. Sélectionner le target `QR Permanent` puis `Signing & Capabilities`.
3. Choisir son équipe Apple Developer.
4. Lancer l’application sur un simulateur iOS 17 ou un iPhone.

## Fonctions disponibles

- QR Code pour lien ou texte.
- QR Code Wi-Fi standard.
- Carte professionnelle vCard.
- Couleur et pictogramme central.
- Sauvegarde locale avec SwiftData.
- Recherche, favoris et suppression par glissement.
- Plein écran avec luminosité maximale temporaire.
- Partage natif et copie du contenu.
- Mode clair et sombre.

## Activer les services Apple

Les deux configurations de la cible utilisent les droits de `QRPermanent/QRPermanent.entitlements`. SwiftData utilise le premier conteneur déclaré pour la synchronisation privée. Le stockage local reste disponible hors ligne.

1. Dans Apple Developer, associer l’App ID `com.yaroconsulting.qrpermanent` à iCloud (CloudKit), Push Notifications et Wallet. Créer ou sélectionner le conteneur `iCloud.com.yaroconsulting.qrpermanent` et le Pass Type ID `pass.com.yaroconsulting.qrpermanent`. Si l’équipe utilise d’autres identifiants, adapter QR_ICLOUD_ID et QR_PASS_ID dans les réglages de la cible.
2. Choisir la Team dans Xcode et actualiser les profils de développement et de distribution. Contrôler les droits effectifs dans l’archive signée. Le préfixe Wallet provient de l’équipe de signature.
3. Déployer le service décrit dans `wallet_service/README.md` avec le certificat du même Pass Type ID. Ajouter le réglage utilisateur Xcode `QR_WALLET_SIGNING_URL` contenant l’URL HTTPS complète de la route. L’app demande confirmation avant de transmettre le contenu du QR.
4. Installer sur deux appareils connectés au même compte iCloud. Créer un code hors ligne, reconnecter le premier appareil, vérifier l’apparition sur le second, puis tester une modification de favori et une suppression. Avant TestFlight, vérifier et déployer le schéma de développement dans l’environnement de production via CloudKit Console.
5. Tester Wallet sur iPhone depuis Créer puis depuis Mes Codes. Vérifier l’annulation, l’ajout, le scan du pass et la réouverture de l’app après une erreur réseau.

Le widget et l’icône App Store finale restent à réaliser.
