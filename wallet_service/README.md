# Signature Apple Wallet

Depuis ce dossier, dans un environnement Python isolé, installer les dépendances avec `pip install -r requirements.txt`. Injecter les secrets via le gestionnaire de secrets de l’hébergeur. Démarrer avec `gunicorn --bind 127.0.0.1:8000 app:application`. Placer devant le service un proxy HTTPS avec une limite de 16 Kio par requête et une limite de débit. Désactiver les journaux d’accès, la capture des corps et l’APM sur cette route au niveau du proxy et de l’hébergeur. Renouveler les certificats puis redémarrer les workers à chaque rotation.

Les variables attendues sont `PASS_TYPE_ID`, `APPLE_TEAM_ID`, `PASS_P12_BASE64` (certificat Pass Type ID et sa clé privée), `PASS_P12_PASSWORD` et `WWDR_PEM` (intermédiaire Apple ayant signé le certificat, au format PEM multiligne). Vérifier la provenance de cet intermédiaire auprès d’Apple avant de le configurer.

`POST /api/wallet/pass`, Content-Type application/json. Le client conserve un UUID par code. Exemple de corps :

```json
{"passType":"qrCode","serialNumber":"2be1f498-4555-4737-aec0-af396dbfe1ed","barcode":{"format":"PKBarcodeFormatQR","message":"https://exemple.com","messageEncoding":"utf-8"}}
```

La réponse est le paquet binaire signé. L’identité, la présentation et les images de la carte sont imposées par le serveur. Seules les ressources graphiques fixes et l’identité de signature sont mises en cache. Le service traite les contenus dans la mémoire du processus.

Avant le premier envoi depuis l’application, expliquer que la signature transmet le contenu encodé (y compris le mot de passe Wi-Fi ou les coordonnées de la vCard selon le cas) et laisser annuler. Les créations locales fonctionnent hors ligne. La vérification sur iPhone exige un certificat Apple réel.
