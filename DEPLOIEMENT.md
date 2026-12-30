# Mise en service de WinnerLife

Ce document résume les étapes pour tester l'APK local puis passer à un
déploiement réel. Pour GitHub et Render (dépôt propre, services, variables
d'environnement et vérifications), voir `DEPLOIEMENT-GITHUB-RENDER.md`.

Pour permettre à des joueurs distants de jouer, voir
`GUIDE-JEU-A-DISTANCE.md`.

## 1. APK de test local (celui fourni)

L'APK est disponible dans :

- `Bureau\Winnerlife.1.7.apk` (copie du build
  `build\app\outputs\apk\release\app-release.apk`, version `1.7.0+7`)

Taille : 59 149 860 octets (≈ 56,4 Mo) — SHA-256 :
`DF1F713F1205644C602904ABC0BDAEAEC14B29DAB7B2BB29C31EB9906CB555CC`

Cette version inclut la connexion Firebase e-mail / mot de passe (OTP en
secours), le numéro Mobile Money demandé au KYC, le casino en GNF (roulette,
machine à sous, Aviator) et les parties d'échecs en ligne arbitrées côté
serveur. L'APK pointe vers l'adresse LAN détectée lors de sa compilation ; le
backend doit être à jour.

L'APK de gestion n'est plus présent sur le Bureau : le reconstruire avec
`build-apk-local.bat` (voir la section 6). Il pointe vers la même adresse et
utilise le jeton admin local `admin-test`.

Pour PC et iPhone, voir aussi la **version web** (section 4) et
l'**application iOS** (section 5).

Il est compilé avec :

- l'adresse IPv4 LAN du PC, détectée automatiquement par
  `build-apk-local.bat` : API `http://<adresse-LAN>:3000/api` et Socket.IO
  sur `http://<adresse-LAN>:3000` ;
- backend Node avec PostgreSQL local persistant, `EMAIL_DEV_MODE=1` et
  connexion SMS suspendue (`SMS_LOGIN_ENABLED=0`).

L'adresse peut aussi être corrigée dans l'application (bouton **Serveur** sur
la connexion, ou **Paramètres → Serveur API**) sans recompiler l'APK.

Le code de connexion à 6 chiffres s'affiche donc directement dans l'application
après la demande par e-mail (aucun e-mail réel n'est envoyé en local). La
connexion par SMS reste visible mais désactivée. Pour un dépôt, l'application
ouvre le code USSD Orange Money
(`*144*1*1*610828649*<montant>#`), le joueur valide dans l'interface Orange,
puis saisit l'identifiant de la transaction. L'administrateur vérifie ensuite
l'encaissement et confirme :

```powershell
# jeton admin utilisé pour le serveur local : admin-test
curl.exe -X POST -H "x-admin-token: admin-test" `
  http://<adresse-LAN>:3000/api/admin/transactions/<id>/confirm
```

### Préparer le téléphone et le PC

1. Téléphone et PC sur le **même Wi-Fi**.
2. Backend démarré avec PostgreSQL local :
   - **première fois seulement** : double-cliquer sur
     `scripts\setup-postgres-local.bat` (installe PostgreSQL dans le profil
     utilisateur, sans droits administrateur) ;
   - ensuite : double-cliquer sur `scripts\start-backend-local.bat`.

   Le script démarre PostgreSQL puis Node. Il peut aussi être lancé en
   terminal :

   ```powershell
   scripts\setup-postgres-local.bat   # une seule fois
   scripts\start-backend-local.bat
   ```

   La base est stockée dans `%LOCALAPPDATA%\WinnerLife\pgdata` (port 5432,
   écoute sur 127.0.0.1 uniquement). Comptes, soldes, KYC, tournois et
   transactions y restent d'un démarrage à l'autre. Le script local active
   aussi `KYC_REQUIRED=1` et `ADMIN_TOKEN=admin-test`.

   Vérification : `http://<adresse-LAN>:3000/api/health` doit renvoyer
   `"storage":"PostgresStore"`. Si la réponse indique `MemoryStore`, le
   backend a démarré sans `DATABASE_URL` et les données seront perdues.

3. Autoriser le port 3000 : double-cliquer sur
   `scripts\allow-backend-firewall.bat`, accepter l'élévation Windows, puis
   vérifier depuis le navigateur du téléphone :

   `http://<adresse-LAN>:3000/api/health`

   La réponse doit être du JSON (`{"success":true,...}`). Si le navigateur
   affiche un timeout, le pare-feu ou le Wi-Fi bloque la connexion.

4. Installer `app-local.apk` (copie USB, Bluetooth ou `adb install -r`).

> Le script `start-backend-local.bat` démarre désormais PostgreSQL local
> (`%LOCALAPPDATA%\WinnerLife\pgdata`). Les comptes, soldes, KYC et tournois
> survivent aux redémarrages. Pour une base hébergée, renseignez
> `DATABASE_URL` avant de démarrer le backend.

## 2. Déploiement du backend

La procédure détaillée (dépôt GitHub propre, trois services Render, variables
et vérifications) figure dans `DEPLOIEMENT-GITHUB-RENDER.md`. En résumé, le
fichier `render.yaml` décrit les services. Sur Render :

1. créer un service Web depuis le dossier `backend/` du dépôt ;
2. commande de build : `npm ci` ;
3. commande de démarrage : `npm start` ;
4. health check : `/api/health` ;
5. variables minimales :

   | Variable | Valeur |
   | --- | --- |
   | `NODE_ENV` | `production` |
   | `DATABASE_URL` | URL PostgreSQL Render (interne) |
   | `ADMIN_TOKEN` | jeton long et aléatoire |
   | `SMS_LOGIN_ENABLED` | `0` (connexion par e-mail active) |
   | `EMAIL_PROVIDER` | `brevo` ou `resend` — **obligatoire** |
   | `EMAIL_FROM` | adresse expéditeur vérifiée chez Brevo/Resend |
   | `BREVO_API_KEY` / `RESEND_API_KEY` | clé du fournisseur choisi |
   | `FIREBASE_PROJECT_ID` | `winnerlife-app` ; vide = retour à l’OTP |
   | `FIREBASE_API_KEY` | clé Web Firebase, publique |
   | `FIREBASE_AUTH_DOMAIN` | `winnerlife-app.firebaseapp.com` |
   | `TRUST_PROXY` | `1` (adresse IP réelle dans le journal d’audit) |
   | `KYC_REQUIRED` | `1` (ou laisser la valeur par défaut en production) |
   | `ORANGE_MERCHANT_NUMBER` | numéro du compte marchand Orange Money |
   | `CORS_ORIGINS` | facultatif — origines du site web si hébergé ailleurs (voir section 4) ; vide = toutes |
   | `AI_SERVICE_URL` | URL publique du service IA Render, ex. `https://winnerlife-ai.onrender.com` (vide = IA désactivée, `503 ai_disabled`) |
   | `AI_SERVICE_TOKEN` | même secret que `AI_SERVICE_TOKEN` du service IA |

   Le service IA se déploie comme second service Web Render (dossier `ai`,
   build `pip install -r requirements.txt`, démarrage
   `uvicorn app.main:app --host 0.0.0.0 --port $PORT`, health check `/health`).
   Il exige `AI_SERVICE_TOKEN`, `ADMIN_TOKEN` (identique au backend),
   `BACKEND_URL=https://<backend>.onrender.com` et, si un disque persistant est
   monté, `AI_DB_PATH=/var/data/ai.sqlite3`. Sur l'offre gratuite, Render met
   le service en veille : pour un fonctionnement continu (nuit, classe),
   utiliser une instance toujours active (`starter`). Le détail figure dans
   `ai/README.md` et le blueprint `render.yaml`.

6. renseigner la clé du fournisseur e-mail (`BREVO_API_KEY` ou
   `RESEND_API_KEY`) et vérifier l'adresse `EMAIL_FROM` chez ce fournisseur ;
   **ne pas** définir `EMAIL_DEV_MODE` en production. Les variables SMS
   (`TWILIO_*`, `ORANGE_SMS_*`, `SMS_HTTP_*`) restent disponibles pour un retour
   temporaire : passer `SMS_LOGIN_ENABLED=1` et définir `SMS_PROVIDER` ;
7. vérifier `https://<service>.onrender.com/api/health` : la réponse doit être
   du JSON, jamais une page `Cannot GET`. Les champs `email` et `sms` doivent
   indiquer les fournisseurs (`brevo`/`resend` et, si réactivé, `orange`),
   pas `none`. Le champ `firebase` vaut `winnerlife-app` quand
   l’authentification Firebase est active, `none` sinon.

Firebase Authentication est actif en local sur le projet `winnerlife-app` et
branché à l’écran de connexion : e-mail + mot de passe, vérification d’adresse
et mot de passe oublié. Pour le déployer, ajouter les trois variables
`FIREBASE_*` ci-dessus sur Render. Laisser `FIREBASE_PROJECT_ID` vide conserve
l’OTP par e-mail et masque l’écran Firebase : c’est le bouton d’arrêt d’urgence.
Le détail se trouve dans `FIREBASE.md`.

Après déploiement, vérifier depuis un navigateur :

```powershell
(Invoke-WebRequest -Uri "https://<service>.onrender.com/api/health").Content
```

## 3. APK final

Une fois l'API publique opérationnelle, recompiler **sans** les adresses
locales :

```powershell
flutter build apk --release
# ou pour le Play Store :
flutter build appbundle --release
```

L'application utilise alors l'URL Render par défaut. Si le service change,
modifier `lib/services/server_settings.dart` (valeurs par défaut) ; l'adresse
reste aussi modifiable sur le téléphone via **Serveur**.

Pour publier sur le Play Store, créer le keystore et `android/key.properties`
(voir le README) : sans ce fichier, l'APK est signé avec la clé de debug et ne
peut pas être publié.

### Mises à jour de l'application

1. Incrémenter `version` dans `pubspec.yaml`, par exemple `1.7.0+7` →
   `1.7.1+8`. Le nombre après `+` est le `versionCode` Android : il doit
   **toujours augmenter**.
2. Construire l'APK local avec `build-apk-local.bat` (adresse LAN) ou
   `flutter build apk --release` (URL Render par défaut).
3. Installer le nouvel APK **par-dessus** l'ancien : les comptes, soldes, KYC et
   historiques restent dans PostgreSQL.
4. Tant que l'APK est signé avec la clé de debug, la mise à jour ne fonctionne
   qu'avec la même clé. Au passage à une clé de release, désinstaller une fois
   l'ancienne version ; les données serveur ne sont pas perdues.
5. Pour une diffusion large, publier un AAB sur le Play Store : la boutique
   gère la mise à jour et refuse un `versionCode` inférieur ou égal.

Changer la clé Firebase, le projet ou l'adresse du backend ne nécessite pas de
reconstruire l'APK : l'application lit `/api/auth/config` au démarrage et
l'adresse reste modifiable via **Serveur**.

## 4. Version web (PC et iPhone via navigateur)

Le même code Flutter compile en site web : il fonctionne dans le navigateur
d'un PC (Chrome, Edge, Firefox, Safari) et sur iPhone (Safari). Sur iPhone,
**Partager → Sur l'écran d'accueil** ajoute l'icône WinnerLife et ouvre le site
en plein écran, comme une application.

### Build et test local (même Wi-Fi)

1. Construire le site pointé vers le backend local :

   ```powershell
   build-web-local.bat
   ```

   Le script détecte l'adresse LAN du PC, compile `build\web` avec
   `API_BASE_URL=http://<adresse>:3000/api` et `SOCKET_URL=http://<adresse>:3000`,
   puis copie le résultat dans `backend\public`.
2. Démarrer le backend : `scripts\start-backend-local.bat`.
3. Ouvrir sur le PC `http://<adresse>:3000` (ou `http://localhost:3000`) et sur
   l'iPhone `http://<adresse>:3000` (même Wi-Fi, port 3000 autorisé dans le
   pare-feu : `scripts\allow-backend-firewall.bat`).

Le site est servi par le backend lui-même : API, Socket.IO et page web
partagent la même origine, aucun réglage CORS n'est nécessaire.

### Build de production et hébergement

- **Servi par le backend (le plus simple)** : lancer `build-web.bat`. Le build
  utilise l'URL Render par défaut et est copié dans `backend\public`. Après
  redéploiement du backend, le site est disponible à la racine :
  `https://winnerlife-guin-e-2.onrender.com/`. CanvasKit est embarqué dans le
  build (`--no-web-resources-cdn`) pour ne pas dépendre du CDN Google.
- **Hébergé séparément** (Firebase Hosting, Netlify, Render Static…) :
  déployer le contenu de `build\web`, puis renseigner sur le backend
  `CORS_ORIGINS=https://<domaine-du-site>` (plusieurs domaines séparés par des
  virgules). Sans cette variable, toutes les origines sont acceptées ; avec,
  seules les origines listées reçoivent les en-têtes CORS (HTTP et Socket.IO).

> `build-web-local.bat` écrase `backend\public` avec un build local : toujours
> relancer `build-web.bat` avant de redéployer le backend sur Render.

Le bouton **Serveur** de l'écran de connexion (et **Paramètres → Serveur API**)
reste disponible dans le navigateur : l'adresse choisie est conservée dans le
stockage local du navigateur.

Sur PC, la mise en page reste centrée (640 px de large) sur les grands écrans,
la souris fait défiler les listes (clic glissé ou molette) et les jeux
HTML5/WebGL (GDevelop) s'affichent dans une iframe, avec un bouton
« Ouvrir dans un nouvel onglet » si le site du jeu refuse l'intégration.

### Référencement, partage et pages légales

- **URL canonique provisoire** : `https://winnerlife-app.web.app/`. Le jour où
  un nom de domaine officiel est choisi, la remplacer dans `web/index.html`
  (`rel="canonical"`, `og:url`, `og:image`, `twitter:image`), dans
  `web/robots.txt` (ligne `Sitemap:`), dans `web/sitemap.xml` et dans la balise
  `canonical` des quatre pages légales statiques, puis relancer `build-web.bat`.
- **Aperçu des liens** (WhatsApp, Facebook, X…) : `web/og-image.png` (1200×630)
  et les balises Open Graph de `web/index.html`. Remplacer l'image si la marque
  ou le domaine change.
- **Pages légales** : accessibles avant connexion (pied de page de la page démo
  et pages HTML statiques pour les robots), et depuis **Paramètres →
  Informations légales** une fois connecté. Les textes sont des modèles à faire
  valider par un juriste. Pour publier l'immatriculation, le siège et le contact
  réels : renseigner `LegalInfo` dans `lib/screens/legal_screen.dart` **et** les
  pages `web/*.html` (les tests vérifient que `web/mentions-legales.html`
  reprend ces champs), puis relancer `build-web.bat`.
- **Google Search Console** : après le déploiement, ajouter la propriété
  `winnerlife-app.web.app` puis soumettre `https://winnerlife-app.web.app/sitemap.xml`.
- Ne jamais rien publier ni déployer sans validation : ces fichiers sont
  construits dans `build/web` (et copiés dans `backend/public` par
  `build-web.bat`), puis déployés par la procédure d'hébergement habituelle.

## 5. Application iPhone (iOS)

La compilation iOS demande **macOS avec Xcode** (et un compte Apple Developer
pour installer sur un iPhone physique ou publier). Depuis Windows, la version
web ci-dessus permet déjà d'utiliser WinnerLife sur iPhone ; pour l'application
native, transférer le dossier du projet sur un Mac.

1. Sur le Mac, installer Flutter et Xcode, puis :

   ```bash
   cd winnerlife
   flutter pub get
   open ios/Runner.xcworkspace
   ```

   Si Xcode signale l'absence de dépendances CocoaPods, exécuter
   `cd ios && pod install && cd ..` puis rouvrir `Runner.xcworkspace`.

2. Dans Xcode : cible **Runner → Signing & Capabilities**, cocher
   **Automatically manage signing**, choisir son équipe (**Team**) et vérifier
   l'identifiant `gn.winnerlife.app` (le même que l'`applicationId` Android).
   Modifier l'identifiant s'il est déjà pris sur le compte Apple.
3. Brancher l'iPhone (ou choisir un simulateur) puis lancer :

   ```bash
   flutter run -d ios --release
   ```

4. Pour **TestFlight** ou l'App Store : dans Xcode, **Product → Archive**, puis
   **Distribute App** depuis l'organisateur. Renseigner la fiche App Store
   (confidentialité, classification par âge, jeu responsable).

Configuration déjà en place dans `ios/Runner/Info.plist` :

- `CFBundleDisplayName` = WinnerLife ;
- `NSPhotoLibraryUsageDescription` : choix de la photo de la pièce d'identité
  pour le KYC ;
- `ITSAppUsesNonExemptEncryption` = `false` (l'application n'utilise que HTTPS,
  aucun chiffrement propre à déclarer) ;
- `NSAllowsLocalNetworking` : autorise un backend de test en HTTP sur le Wi-Fi
  local ; le backend public reste en HTTPS ;
- `CFBundleShortVersionString` / `CFBundleVersion` suivent la version de
  `pubspec.yaml`.

Pour un build de test pointant vers le backend du PC :

```bash
flutter build ios --release --no-codesign \
  --dart-define=API_BASE_URL=http://<adresse-LAN>:3000/api \
  --dart-define=SOCKET_URL=http://<adresse-LAN>:3000
```

Puis installer avec Xcode. L'adresse reste modifiable dans l'application.

> Depuis Windows, `flutter build ios` / `flutter build ipa` ne sont pas
> disponibles : seule la version web peut être compilée ici ; la configuration
> iOS est déjà prête pour le Mac.

## 6. Application de gestion

Le dossier `..\gestion` contient l'application Android d'administration. Elle
utilise la même API et la même base que l'application joueur.

```powershell
cd ..\gestion
flutter build apk --release `
  --dart-define=API_BASE_URL=http://<adresse-LAN>:3000/api `
  --dart-define=ADMIN_TOKEN=admin-test
```

Le script `build-apk-local.bat` détecte l'adresse LAN et produit directement
l'APK de test. Sans `--dart-define=ADMIN_TOKEN=...`, l'application s'ouvre sur
l'écran **Connexion requise** et demande l'adresse du serveur et le jeton
d'administration avant de donner accès aux tournois et aux autres écrans ; le
jeton n'est conservé qu'en mémoire pendant la session.

L'adresse et le jeton se modifient aussi dans l'écran **Connexion au serveur**
de l'application. Le champ **Opérateur** y renseigne le nom inscrit dans le
journal d'audit. Toute confirmation de paiement, décision KYC, consultation de
pièce, blocage de joueur et opération de tournoi apparaît ensuite dans l'onglet
**Journal**, avec l'auteur déclaré, l'heure et le résultat.

En production, recompiler avec l'URL HTTPS et le jeton `ADMIN_TOKEN` réel du
serveur. Le nom d'opérateur reste **déclaratif** tant que les comptes
administrateurs nominatifs ne sont pas en place : il ne remplace pas la
protection du jeton.

## 7. Avant d'encaisser de l'argent réel

- utiliser l'e-mail comme connexion principale (`EMAIL_PROVIDER=brevo` ou
  `resend`, `EMAIL_FROM` vérifié, `EMAIL_DEV_MODE` absent) et laisser
  `SMS_LOGIN_ENABLED=0` ; l'API Orange peut rester configurée pour un retour
  temporaire (`SMS_PROVIDER=orange`, `ORANGE_SMS_CLIENT_ID`,
  `ORANGE_SMS_CLIENT_SECRET`, `ORANGE_SMS_SENDER=+2240000`) :
  `ORANGE_SMS_SENDER_NAME` est optionnel et ne doit être renseigné qu'après
  validation écrite d'Orange (5 jours ouvrés) ; ne jamais laisser
  `SMS_DEV_MODE` ni `EMAIL_DEV_MODE` en production ;
- ouvrir un **compte marchand Orange Money dédié** et remplacer
  `ORANGE_MERCHANT_NUMBER` (le numéro par défaut est le 610828649) ;
- intégrer l'API marchand et les webhooks signés pour créditer les dépôts
  automatiquement, au lieu de la confirmation manuelle actuelle ;
- remplacer le jeton `ADMIN_TOKEN` partagé par des comptes administrateurs
  nominatifs avec rôles et sessions courtes ; le journal d'audit est déjà en
  place et conservera l'historique ;
- déplacer le jeton de session vers `flutter_secure_storage` et le faire
  expirer côté serveur ;
- ajouter une limitation de débit sur les routes sensibles ;
- stocker les pièces KYC dans un stockage objet chiffré, pas en base64 ;
- auditer les RNG, les cotes, les plafonds de mise et les paiements ;
- ajouter les mentions légales, la limitation d'âge et les outils de jeu
  responsable exigés par la régulation guinéenne.
