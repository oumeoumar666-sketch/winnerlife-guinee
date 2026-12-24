# Firebase Authentication — activé

La connexion **e-mail + mot de passe** est active sur le projet Firebase
`winnerlife-app`. L’application bascule automatiquement dessus dès que
`/api/auth/config` renvoie `firebaseLoginEnabled: true`. Le code OTP reste le
mode de secours si Firebase est désactivé (variable `FIREBASE_PROJECT_ID`
vide).

## 1. État du projet

| Élément | Valeur |
| --- | --- |
| Projet Firebase | `winnerlife-app` (affiché « WinnerLife ») |
| Numéro de projet | `1036106721284` |
| Fournisseur activé | Authentication → E-mail/Password |
| Domaine d’authentification | `winnerlife-app.firebaseapp.com` |
| Application Android enregistrée | `com.example.winnerlife` (ancien identifiant) |

L’application Flutter utilise aujourd’hui l’identifiant `gn.winnerlife.app`.
L’intégration REST ne dépend **pas** du nom de paquet ni d’un fichier
`google-services.json` : la clé Web et l’identifiant du projet suffisent. Pour
ajouter plus tard les notifications push ou le SDK natif Firebase, créer une
application Android `gn.winnerlife.app` dans la console et télécharger son
`google-services.json`.

La clé Web Firebase n’est pas un secret : elle identifie le projet et peut être
exposée dans l’application. Ne jamais placer dans l’APK une clé de service, un
fichier `serviceAccount.json` ou un secret OAuth.

## 2. Configuration du backend

En local, `backend/.env` contient :

```ini
FIREBASE_PROJECT_ID=winnerlife-app
FIREBASE_API_KEY=AIza...
FIREBASE_AUTH_DOMAIN=winnerlife-app.firebaseapp.com
```

Sur Render, ajouter ces trois variables dans **Environment** puis redéployer.
Vérifier :

```bash
curl -s http://127.0.0.1:3000/api/auth/config
# → "firebaseLoginEnabled": true et le bloc "firebase"
curl -s http://127.0.0.1:3000/api/health
# → "firebase": "winnerlife-app"
```

Sans `FIREBASE_PROJECT_ID`, `firebaseLoginEnabled` vaut `false`, la route
`POST /api/auth/firebase` répond `503 firebase_unavailable` et l’ancien écran
OTP redevient visible. C’est le bouton d’arrêt d’urgence.

## 3. Parcours dans l’application

L’écran `lib/screens/auth_screen.dart` propose trois modes :

1. **Se connecter** — adresse e-mail + mot de passe.
2. **Créer un compte** — mot de passe confirmé, puis Firebase envoie l’e-mail
   de vérification.
3. **Mot de passe oublié** — Firebase envoie un lien de réinitialisation.

Tant que l’adresse n’est pas vérifiée, le backend refuse la session
(`403 firebase_email_unverified`) et l’application propose de renvoyer l’e-mail.
Après vérification, `FirebaseAuthClient.signInWithPassword` obtient un jeton,
puis `ApiService.loginWithFirebase(idToken)` ouvre la session WinnerLife.

## 4. Ce qui est en place

- **Backend** : `backend/src/firebase_auth.js` vérifie la signature RS256 avec
  les certificats publics de Google, l’audience, l’émetteur, l’expiration, le
  projet et `email_verified`. Les certificats sont mis en cache et renouvelés
  lors d’une rotation de clé.
- **Session** : `POST /api/auth/firebase` reçoit `{ "idToken": "..." }`, vérifie
  le jeton, puis renvoie le même format de session que l’OTP
  (`userId`, `token`, `displayName`, `email`, `phone`, `balanceGNF`).
- **Liaison des comptes** : un compte OTP existant qui porte la même adresse
  e-mail est relié automatiquement au premier UID Firebase. Si l’adresse est
  déjà reliée à un autre UID, la connexion est refusée
  (`firebase_account_conflict`). Deux identités Firebase ne partagent jamais un
  portefeuille.
- **Schéma PostgreSQL** : colonne `users.firebase_uid` et index unique partiel
  `users_firebase_uid_unique`.
- **Client Flutter** : `lib/services/firebase_auth_client.dart` gère connexion,
  inscription, vérification d’adresse, mot de passe oublié et rafraîchissement
  du jeton via les API REST officielles de Firebase. Aucun SDK natif ni
  `google-services.json` n’est nécessaire pour cette étape.
- **Échange de session** : `ApiService.loginWithFirebase(idToken)` enregistre la
  session WinnerLife sur l’appareil.

## 5. Vérifications réalisées

```bash
cd backend
node --test test/firebase_auth.test.js test/firebase_api.test.js

cd ..
flutter test test/firebase_auth_client_test.dart test/auth_firebase_screen_test.dart
```

Un test réel a été exécuté contre le projet `winnerlife-app` :

1. inscription d’un compte Firebase temporaire ;
2. refus du backend tant que l’adresse n’est pas vérifiée
   (`firebase_email_unverified`) ;
3. vérification de l’adresse via l’API d’administration ;
4. ouverture d’une session WinnerLife avec un vrai jeton Google ;
5. deuxième connexion sur le même portefeuille ;
6. suppression du compte Firebase et du joueur de test.

## 6. Hébergement web (Firebase Hosting)

L’application joueur Flutter Web est servie par **Firebase Hosting** sur le
site `winnerlife-app` du projet `winnerlife-app` :

| Élément | Valeur |
| --- | --- |
| URL publique | `https://winnerlife-app.web.app` |
| Domaine Firebase | `https://winnerlife-app.firebaseapp.com` |
| Dossier publié | `build/web` (configuré dans `firebase.json`) |
| Projet par défaut | `winnerlife-app` (`.firebaserc`) |

`firebase.json` réécrit toutes les routes vers `/index.html` (application
mono-page) et désactive le cache sur `index.html`, `flutter_bootstrap.js`,
`flutter_service_worker.js`, `manifest.json` et `version.json` afin que chaque
mise en ligne soit prise en compte immédiatement.

Le backend Node et Socket.IO **ne sont pas hébergés sur Firebase** : ils restent
sur Render (`https://winnerlife-guin-e-2.onrender.com`). L’application web
appelle directement l’API Render et ouvre Socket.IO vers cette même origine.

### Mettre à jour le site

```powershell
cd C:\Users\Oumar Camara\StudioProjects\winnerlife
.\build-web.bat
$env:NODE_OPTIONS='--dns-result-order=ipv4first'
firebase.cmd deploy --only hosting --project winnerlife-app --non-interactive
```

`build-web.bat` reconstruit `build/web` et copie le build dans `backend/public`.
La connexion Firebase CLI se fait avec `firebase.cmd login` (compte
`oumeoumar666@gmail.com`).

### Vérifications dans la console Firebase

1. **Build → Hosting** : le site `winnerlife-app` est actif et la dernière
   version est publiée.
2. **Authentication → Settings → Authorized domains** : les domaines
   `winnerlife-app.web.app`, `winnerlife-app.firebaseapp.com` et
   `localhost` doivent être présents pour que la connexion e-mail/mot de passe
   fonctionne depuis le site.
3. Après publication : ouvrir `https://winnerlife-app.web.app`, vérifier que
   l’application charge, que la connexion Firebase aboutit et que les appels
   `/api/...` atteignent bien le backend Render.

## 7. Points de sécurité

- Le backend ne fait jamais confiance au client : le jeton est vérifié avant
  toute écriture en base.
- Le jeton Firebase n’est jamais journalisé ; le journal d’audit ne contient
  que l’adresse masquée et le projet.
- Un jeton Firebase expiré est refusé (`firebase_token_expired`) ; le client
  peut le renouveler avec `FirebaseAuthClient.refresh`.
- La suppression d’un compte Firebase puis la recréation d’un compte avec la
  même adresse produit un nouvel UID : l’ancien compte local reste relié et un
  conflit est renvoyé. Prévoir une procédure de support pour détacher
  `firebase_uid` avant de relier la nouvelle identité.
