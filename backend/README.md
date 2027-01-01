# Backend WinnerLife

Serveur Express + Socket.IO pour l'application WinnerLife : portefeuille en
francs guinéens (GNF), inscription aux tournois, casino, paris sportifs
football et parties d'échecs arbitrées côté serveur.

## Ce qui est solide, et ce qui ne l'est pas encore

**Solide, testé :**

- persistance PostgreSQL (`src/schema.sql`) avec repli mémoire pour le dev ;
- journal comptable : chaque mouvement de solde est une ligne de
  `transactions`, le solde n'est qu'un cache ;
- clés d'idempotence : rejouer une requête ne débite jamais deux fois ;
- tournois créés uniquement par l'administrateur (`POST /api/admin/tournaments`
  protégé par `x-admin-token`), inscription joueur atomique (verrou sur la
  ligne du tournoi puis sur le portefeuille, plafond propre à chaque tournoi,
  débit des frais dans la même transaction SQL, clé d'idempotence vérifiée sous
  verrou et refusée en `409 idempotency_conflict` si elle appartient à une
  autre opération) ;
- portefeuille cloisonné : un joueur ne peut lire que le sien ;
- codes de connexion à durée de vie limitée, à usage unique, avec délai
  minimum entre deux demandes ;
- **autorité de jeu** : le serveur porte les règles des échecs, valide
  chaque coup, tient l'horloge et décide du résultat. Un client
  ne peut ni jouer hors de son tour, ni déplacer les pièces adverses, ni
  inventer un coup, ni imposer un vainqueur ;
- **KYC outillé** : dossier et pièce justificative reçus par l'API, signature
  réelle du fichier vérifiée, numéro de pièce conservé sous forme d'empreinte,
  file d'attente administrateur et blocage des retraits non vérifiés en
  production ;
- **historique et classement** : parties archivées sans exposer l'état complet,
  statistiques personnelles et classement (3 points par victoire, 1 par nulle) ;
- **casino** : roulette européenne, machine à sous à trois rouleaux, Aviator
  (crash), Mines, Plinko, Roue de la fortune, Penalty Kick, **Ligue virtuelle
  WinnerLife**, **Loto / Tombola** biquotidien et **Jackpot progressif**. Le
  tirage utilise `crypto.randomInt` ou un HMAC scellé, les paiements sont
  calculés côté serveur, chaque pari exige une clé d'idempotence et produit un
  unique mouvement atomique `casino_bet`. Les manches Mines sont persistées
  côté serveur (`startMinesRound`, `getActiveMinesRound`, `mutateCasinoBet`).
  La Ligue virtuelle (`src/virtual_league.js`) simule 8 équipes et 4 matchs
  par journée de 180 s (120 s de paris + 60 s en direct) ; le Loto
  (`src/loto.js`) publie l'empreinte SHA-256 d'une graine avant chaque tirage
  (12:00 et 20:00 UTC) et règle en pari mutuel ; le Jackpot
  (`src/jackpot.js`) prélève 4 % de chaque mise éligible, crédite la cagnotte
  entière au gagnant dans la transaction du pari et trace chaque gain
  (`jackpot_wins`, journal `jackpot`).
- **Aviator autoritaire** : le point de crash est tiré à l'ouverture de la
  manche, son empreinte SHA-256 est publiée, puis la graine est révélée après le
  crash. Le joueur encaisse manuellement ou via une cible automatique ; un
  redémarrage rembourse les mises encore en attente. L'état de la manche, les
  paris et le solde personnalisé sont poussés en temps réel par Socket.IO
  (`src/aviator_realtime.js`, salle `aviator`) ; le polling HTTP reste un
  secours.
- **paris sportifs football** : matchs saisis par l'administration (équipes,
  compétition, heure, marchés 1X2, double chance et total de buts activables
  séparément, cotes et ligne de buts), paris simples et **combinés de 2 à 8
  sélections** (cote produit plafonnée à 1000,00, mise unique), cotes figées
  sur chaque pari, mise débitée à la validation et gain crédité au règlement,
  idempotence des paris, des règlements et des annulations, remboursement des
  mises en attente, journal comptable `football_bet` et audit des opérations
  administrateur ;
- **défis 1v1 P2P sur échecs** (`src/challenges.js`) : un joueur crée un défi
  public avec une mise de 100 à 500 000 GNF (débitée et mise sous séquestre,
  `challenge_escrow`) ; le premier adversaire qui accepte voit sa mise débitée
  et le serveur crée la partie d'échecs (créateur = blancs, adversaire = noirs,
  `gameId` imposé). À la fin de la partie (hook `games.subscribe('finished')`),
  le vainqueur reçoit la cagnotte moins la commission (`challenge_payout`,
  500 bps par défaut via `CHALLENGE_COMMISSION_BPS`, plafonnée à 2000), une
  nulle rembourse les deux mises et un défi non accepté expire au bout de 24 h
  ou peut être annulé par son créateur (`challenge_refund`). Les clés
  d'idempotence sont déterministes (`challenge_refund:<id>:<userId>`,
  `challenge_payout:<id>:<winnerId>`).
- **concours de pronostics football** (`src/pronostics.js`) : l'administrateur
  compose un concours de 1 à 20 matchs de football ouverts devant débuter après
  la clôture, avec frais d'entrée (0 à 100 000 GNF) et dotation (0 à
  100 000 000 GNF). Les joueurs déposent un bulletin 1/X/2 avant la clôture
  (`pronostic_entry`, idempotence obligatoire). Après clôture et règlement de
  tous les matchs du concours, le serveur attribue 3 points par pronostic
  exact, départage les ex æquo par le bulletin le plus ancien puis l'identifiant
  du joueur, ignore les matchs annulés et répartit la dotation (`pronostic_prize`) :
  100 % pour un joueur, 60/40 pour deux, 50/30/20 pour trois et plus (le reste
  revient au premier). L'annulation rembourse les frais (`pronostic_refund`).
  Le classement des autres joueurs n'est exposé qu'une fois le concours réglé.
- **pilotage de l'application joueur** : réglages globaux dans la table
  `app_settings` (ligne unique `default`) : maintenance avec message
  personnalisé, annonce d'accueil, activation individuelle des quinze jeux
  (`chess`, `roulette`, `slots`, `aviator`, `football`, `tournaments`, `mines`,
  `plinko`, `wheel`, `penalty`, `virtual`, `loto`, `jackpot`, `challenges`,
  `pronostics`), affichage de la communauté (`communityEnabled`) et des
  derniers gains (`recentWinnersEnabled`). Quand `communityEnabled` est faux,
  `/api/stats/public` renvoie tous les compteurs à zéro et aucun gagnant ;
  quand `recentWinnersEnabled` est faux, seuls les agrégats sont renvoyés
  (sans `recentWinners`). En
  maintenance, toutes les routes répondent `503 maintenance` sauf les routes
  publiques de configuration (`/api/auth/config`, `/api/settings/public`,
  `/api/stats/public`, `/api/payments/config`, `/api/football/config`,
  `/api/casino/config`, `/api/casino/jackpot`, `/api/casino/loto/state`,
  `/api/challenges/config`, `/api/pronostics/config`, `/api/pronostics`,
  `/api/ads`, `/api/ads/:id/image`), la
  santé (`GET /api/health`) et l'administration (`/api/admin/...`). Un jeu
  désactivé refuse les prises de jeu concernées par `403 game_disabled`
  (roulette, slots, Aviator à la prise de pari uniquement, Mines à l'ouverture
  d'une nouvelle manche uniquement — révéler et encaisser une manche en cours
  restent autorisés —, Plinko, Roue de la fortune, Penalty Kick, Ligue
  virtuelle à la prise de pari, Loto à l'achat de ticket, Jackpot pour
  l'alimentation et le tirage lors des mises éligibles — les gains déjà
  acquis restent versés —, football, tournois, échecs, défis 1v1 à la
  création et à l'acceptation, pronostics au dépôt d'un bulletin) ;
- **publicités de l'application joueur** : table `advertisements` (20
  publicités au maximum) gérée depuis `/api/admin/ads`. Chaque publicité
  combine un titre (80 caractères), un texte (320 caractères), un ordre
  d'affichage (0 à 999), un état actif/brouillon et une image optionnelle
  (JPEG, PNG ou WebP de 2 Mo maximum, type détecté sur les octets, stockée en
  base). `GET /api/ads` n'expose que les publicités actives, sans octets
  d'image : `{ success, ads: [{ id, title, body, sortOrder, hasImage,
  imageUrl }] }` avec un chemin relatif `/ads/<id>/image?v=…`. L'image
  publique (`GET /api/ads/:id/image`, `Cache-Control: public, max-age=300`)
  n'est servie que pour une publicité active ; la route administrateur
  (`GET /api/admin/ads/:id/image`) sert aussi les brouillons. Toute création,
  modification, suppression ou envoi d'image est validé et audité ;

**Pas encore fait — à traiter avant d'encaisser de l'argent réel :**

- **fournisseur SMS à contractualiser** : l'envoi Twilio, Orange SMS API et
  agrégateur HTTP est implémenté, mais aucun compte opérateur n'est encore
  configuré. Sans `SMS_PROVIDER`, la production refuse la connexion (503)
  plutôt que d'exposer un code ;
- **Mobile Money semi-manuel** : le dépôt ouvre le code USSD Orange Money,
  puis le joueur saisit l'identifiant de transaction et un opérateur confirme
  l'encaissement via `/api/admin/transactions/:id/confirm`. Les fonds ne sont
  jamais crédités automatiquement tant que l'API marchand n'est pas branchée ;
- **versement des prix outillé mais manuel** : l'administration clôture le
  tournoi et verse les prix depuis la cagnotte ; le versement automatique sur
  un résultat de partie reste à brancher ;
- **comptes administrateurs nominatifs** : l'administration repose encore sur
  le jeton partagé `ADMIN_TOKEN` (comparaison en temps constant et plafond
  d'échecs par IP) ; le nom d'opérateur du journal d'audit est déclaratif.

## Durcissement sécurité

- **Sessions** : jeton aléatoire de 32 octets (64 caractères hexadécimaux)
  remis une seule fois au client. La base ne conserve que son empreinte
  SHA-256 (`users.auth_token`), jamais le clair. Un seul jeton actif par compte
  (rotation à chaque connexion), expiration `SESSION_TTL_DAYS` (30 jours par
  défaut, `users.auth_expires_at`), révocation immédiate par
  `POST /api/auth/logout` ou par l'administration. Un jeton expiré ou révoqué
  reçoit `401 unauthorized` et l'application purge sa session locale.
- **Codes de connexion** (e-mail, SMS legacy, liaison e-mail) : 6 chiffres
  générés par `crypto.randomInt`, durée de vie 10 min, renvoi espacé,
  comparaison en temps constant, verrouillage définitif du code après 5 échecs
  (`429 too_many_attempts`). S'ajoutent des plafonds d'échecs par IP :
  50 échecs / 10 min sur les vérifications de code et 10 échecs / 15 min sur
  le jeton administrateur. La connexion téléphone Sakitoo conserve son propre
  compteur d'essais.
- **En-têtes HTTP** : suppression de `X-Powered-By`, `X-Content-Type-Options:
  nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy`, `Permissions-Policy`,
  `Cross-Origin-Opener-Policy`, `X-Permitted-Cross-Domain-Policies` et CSP sur
  toutes les réponses (API et build web) ; HSTS en production ou sur connexion
  HTTPS. `Cache-Control: no-store` sur toutes les réponses d'API (les assets
  versionnés du build web gardent leur cache). Les erreurs de parseur JSON
  (corps illisible, trop volumineux) répondent en JSON sans pile d'appels.
- **Débit et CORS** : limiteur par IP (600 requêtes/min par défaut) appliqué à
  `/api` **et** aux alias historiques montés à la racine (`/auth`, `/wallet`,
  `/admin`…), sans compter les fichiers du site. `Access-Control-Allow-Private-Network`
  n'est accordé qu'aux origines en boucle locale (`localhost`, `127.0.0.1`,
  `[::1]`), jamais à un site public même quand `CORS_ORIGINS=*`.
- **Documents KYC** : validation à l'entrée par signature réelle du fichier
  (PNG, JPEG, WebP, PDF uniquement, 4 Mo max) ; à la sortie administrateur, la
  pièce est renvoyée avec un type de la liste blanche, `nosniff`,
  `Cache-Control: private, no-store` et `Content-Security-Policy: default-src
  'none'; sandbox`. Un type hérité non autorisé est refusé (`415`).
- **Application Flutter** : jeton et profil stockés dans `flutter_secure_storage`
  (migration puis suppression des anciennes clés `SharedPreferences`), purge
  locale sur réponse `401`, révocation serveur à la déconnexion. Le HTTP en
  clair est refusé vers un serveur public (HTTPS obligatoire hors boucle
  locale / réseau local). Sauvegarde et transfert Android désactivés
  (`allowBackup="false"`, règles d'extraction vides). WebView limitée aux
  schémas HTTP(S) ; iframe web en bac à sable ; en-têtes de sécurité
  équivalents dans `firebase.json` pour Firebase Hosting.

## Autorité de jeu (échecs)

`src/chess.js` arbitre les échecs : génération des coups légaux, roque, prise
en passant, promotion, échec et mat, pat, règle des 50 coups, triple répétition
et matériel insuffisant. Le perft de référence (20, 400, 8902) est vérifié.
Chaque coup joué reçoit sa notation algébrique (SAN : `Nbd2`, `exd5`, `O-O`,
`e8=Q+`, `Qh4#`). Le client ne reçoit que `{ from, to, promotion? }` et les
coups légaux ; il n'embarque aucune règle.

`src/games.js` gère les parties d'échecs :

- sièges blancs/noirs, coups filtrés par tour et par siège ;
- horloge serveur à échéance absolue (un temps fixe par coup, choisi à la
  création : 30 s à 10 min) ;
- proposition de nulle : `offerDraw`, `respondDraw` (acceptation, refus,
  refus implicite en jouant un coup), nulle par accord mutuel ;
- abandon, forfait après déconnexion durable, revanche avec inversion des
  couleurs, archivage du résultat avec son `gameType` ;
- sauvegarde de chaque état actif (y compris une proposition de nulle en
  attente), rechargée au démarrage avec une horloge neuve pour le joueur au
  trait ;
- la vue envoyée au client ne contient que ce qu'un joueur peut voir : coups
  joués en SAN, coups légaux du camp au trait, jamais l'état moteur complet.

`src/realtime.js` expose le tout en Socket.IO. Le jeton est vérifié à la
connexion : l'identifiant envoyé par le client n'est jamais utilisé.

## Démarrage local

### Option A — base PostgreSQL persistante (recommandé)

Installer une fois l'instance locale (sans droits administrateur) :

```powershell
scripts\setup-postgres-local.bat
```

Puis démarrer le backend avec la base :

```powershell
scripts\start-backend-local.bat
```

Le script démarre PostgreSQL si nécessaire, puis le backend sur le port 3000.
Les comptes, soldes, KYC, tournois et transactions sont conservés dans
`%LOCALAPPDATA%\WinnerLife\pgdata` et survivent aux redémarrages.

Base : `postgresql://winnerlife:winnerlife_local@127.0.0.1:5432/winnerlife`

`/api/health` doit alors renvoyer `"storage":"PostgresStore"`.

### Option B — mémoire (tests uniquement)

```bash
cd backend
npm install
npm start              # stockage en mémoire, perdu au redémarrage
npm test               # tests, mémoire + PostgreSQL (pg-mem)
```

Sous PowerShell, si `npm test` est bloqué par la politique d'exécution,
lancer directement `node --test` depuis `backend/`.

En développement, `EMAIL_DEV_MODE=1` autorise le mode test : le code est
renvoyé dans la réponse (`devCode`) quand aucun fournisseur réel n'est
configuré. En production, aucun code n'est jamais renvoyé à l'application :
configurez Brevo, Resend ou un relais HTTP.

```bash
curl -s -X POST localhost:3000/api/auth/request-email-code \
  -H 'content-type: application/json' -d '{"email":"joueur@example.com"}'
# → sans fournisseur et hors mode test :
#   { "success": false, "code": "email_unavailable", ... }

curl -s -X POST localhost:3000/api/auth/verify-email-code \
  -H 'content-type: application/json' \
  -d '{"email":"joueur@example.com","code":"123456"}'
# → { "success": true, "userId": "...", "token": "...", "email": "..." }
```

### Firebase Authentication (actif)

Le projet Firebase `winnerlife-app` est configuré : la connexion e-mail / mot de
passe remplace l'OTP dans l'application dès que `/api/auth/config` renvoie
`firebaseLoginEnabled: true`. L'OTP reste disponible en secours si
`FIREBASE_PROJECT_ID` est vide.

Le backend vérifie lui-même le jeton : signature RS256 avec les certificats
publics de Google, audience, émetteur, expiration, projet et adresse
`email_verified`. Aucun SDK Firebase n'est requis côté serveur.

```bash
curl -s localhost:3000/api/auth/config
# → { ..., "firebaseLoginEnabled": true, "firebase": { "projectId": "...", "apiKey": "...", "authDomain": "..." } }

curl -s -X POST localhost:3000/api/auth/firebase \
  -H 'content-type: application/json' \
  -d '{"idToken":"<jeton d’identité Firebase>"}'
# → { "success": true, "provider": "firebase", "userId": "...", "token": "..." }
```

Un compte existant qui porte la même adresse e-mail est relié automatiquement
au premier UID Firebase. Si l'adresse est déjà reliée à un autre UID, la
connexion est refusée (`firebase_account_conflict`) : deux identités Firebase
ne partagent jamais un portefeuille. Sans `FIREBASE_PROJECT_ID`, la route
répond `503 firebase_unavailable` et l'OTP continue de fonctionner.

Le client Flutter se trouve dans `lib/services/firebase_auth_client.dart` : il
utilise les API REST Firebase (connexion, inscription, vérification d'adresse,
mot de passe oublié, rafraîchissement du jeton). L'écran de connexion bascule
automatiquement sur e-mail + mot de passe quand Firebase est configuré, sinon
il conserve l'OTP. Guide complet : `../FIREBASE.md`.

### Connexion par téléphone (Sakitoo SMS)

L'écran de connexion propose d'abord le téléphone dès que `/api/auth/config`
renvoie `phoneLoginEnabled: true`, `phoneProvider: "sakitoo"` et
`phoneCodeLength: 6`. Le numéro inconnu crée automatiquement le compte, un
numéro déjà lié rouvre le même compte. La connexion e-mail / mot de passe
(Firebase) reste disponible comme repli quand elle est configurée.

| Route | Rôle |
| --- | --- |
| `POST /api/auth/phone/request-code` `{ phone }` | Envoie un code SMS via Sakitoo, renvoie `challengeId`, `phone`, `expiresIn`, `codeLength`, `maxAttempts`. |
| `POST /api/auth/phone/verify-code` `{ challengeId, code }` | Vérifie le code auprès de Sakitoo et ouvre la session (`token`, `userId`, `phone`, `email`, `isNewAccount`). |
| `POST /api/auth/phone/link/request-code` / `verify-code` | Session requise : rattache un numéro à un compte qui n'en a pas encore (`phone_in_use` / `phone_already_linked` sinon). |
| `POST /api/auth/email/link/request-code` / `verify-code` | Session requise : envoie un code à 6 chiffres par e-mail (Brevo, Resend ou relais HTTP) et rattache l'adresse si le compte n'a pas déjà d'e-mail (`email_in_use` / `email_already_linked` sinon). Sans fournisseur e-mail : `503 email_unavailable`. |

Le défi OTP est conservé côté backend (`phone_otps` : `challengeId` interne et
`provider_otp_id` Sakitoo) ; le code et la clé Sakitoo ne sont jamais stockés
en clair dans l'application ni journalisés. Le backend traduit les erreurs
fournisseur sans relayer le message brut : `429` (+ `Retry-After`) pour les
limites, `400 invalid_phone`, `502 sms_send_failed` et `503 sms_unavailable`.
Un renvoi immédiat (moins de 30 s pour un code de connexion, 60 s pour un code
de liaison e-mail) est refusé côté serveur avec `429 too_many_requests`.

## Variables d'environnement

| Variable | Rôle |
| --- | --- |
| `DATABASE_URL` | Chaîne PostgreSQL. Sans elle : stockage en mémoire (perdu au redémarrage). |
| `ADMIN_TOKEN` | Jeton exigé par les routes `/api/admin/...`. Sans lui, elles répondent 503. |
| `AI_SERVICE_URL` | URL interne du service Python IA (ex. `http://127.0.0.1:8010`). Vide : les routes `/api/admin/ai/*` répondent 503 `ai_disabled` et le reste du backend fonctionne normalement. |
| `AI_SERVICE_TOKEN` | Jeton de service partagé avec le service IA (`Authorization: Bearer`, même valeur que `AI_SERVICE_TOKEN` dans `ai/.env`). Jamais exposé au navigateur. |
| `PAYMENTS_PROVIDER` | Agrégateur de paiements **interne** au backend : `direct` (Orange Money + MTN MoMo), `orange_money`, `mtn_momo` ou `sandbox` (exige `PAYMENTS_ALLOW_SANDBOX=1`). Vide (et sans identifiants opérateurs) : agrégateur désactivé, flux Mobile Money manuel seul et `/api/admin/payments/*` répond 503 `payments_disabled`. `comptwapay` n'est valide qu'avec le service Python (`PAYMENTS_SERVICE_URL`). |
| `PAYMENTS_PUBLIC_URL` | URL publique du backend pour les liens de paiement, pages de retour et webhooks (défaut : `RENDER_EXTERNAL_URL`, sinon `http://127.0.0.1:PORT`). |
| `ORANGE_CLIENT_ID`, `ORANGE_CLIENT_SECRET`, `ORANGE_MERCHANT_KEY`, `ORANGE_WEBHOOK_SECRET` | Identifiants de l'API officielle Orange Money Guinée (Web Payment). `ORANGE_PAYOUT_URL` (optionnel) active les décaissements Orange. |
| `MTN_MOMO_SUBSCRIPTION_KEY`, `MTN_MOMO_API_USER`, `MTN_MOMO_API_KEY` | Identifiants de l'API MTN MoMo Collections (`MTN_MOMO_TARGET_ENVIRONMENT`, `MTN_MOMO_BASE_URL` selon le contrat). Webhooks non signés → statut toujours revérifié auprès de MTN ; pas de décaissement automatique. |
| `SANDBOX_WEBHOOK_SECRET` | Secret HMAC des webhooks sandbox (le mode sandbox exige aussi `PAYMENTS_ALLOW_SANDBOX=1`, jamais en production). |
| `PAYMENTS_SERVICE_URL` | Optionnel : URL du service Python `payments/` (ex. `https://winnerlife-payments.onrender.com`, sans `/api`). **Prioritaire** sur l'agrégateur interne s'il est renseigné. À laisser vide pour utiliser l'agrégateur intégré. |
| `PAYMENTS_SERVICE_TOKEN` | Jeton de service partagé avec le service Python de paiements (`Authorization: Bearer`). Inutile avec l'agrégateur interne (qui appelle `store` directement). Jamais exposé au navigateur. |
| `SMS_LOGIN_ENABLED` | `0` suspend la connexion par SMS (défaut en production) ; `1` la réactive. |
| `SMS_PROVIDER` | Fournisseur SMS : `twilio`, `orange` ou `http`. Requis uniquement si la connexion SMS est réactivée ; sinon `/api/auth/request-code` répond 503. |
| `SMS_DEV_MODE` | Mode test SMS en développement (le code n'est exposé qu'aux tests). |
| `SMS_SENDER_ID` | Identifiant expéditeur par défaut (Twilio `From`, Orange `sender`, agrégateur HTTP). |
| `SMS_TIMEOUT_MS` | Délai maximal d’un appel au fournisseur (défaut 10000). |
| `SAKITOO_API_KEY` | Clé API Sakitoo (`sk_live_…` ou `sk_test_…`), exclusivement côté serveur. Vide : connexion par téléphone désactivée. |
| `SAKITOO_LOGIN_ENABLED` | `0` désactive la connexion par téléphone même si une clé est renseignée. |
| `SAKITOO_APP_NAME` | Nom d'application transmis à Sakitoo (défaut `WinnerLife`). |
| `SAKITOO_TIMEOUT_MS` | Délai maximal d’un appel Sakitoo (défaut 10000). |
| `SAKITOO_SENDER_NAME`, `SAKITOO_TEMPLATE` | Optionnels : nom d'expéditeur validé et modèle de SMS contenant `{CODE}`. |
| `SAKITOO_BASE_URL` | Optionnel, réservé aux tests ou à un proxy (défaut `https://sakitoosms.com`). |
| `EMAIL_PROVIDER` | Fournisseur e-mail : `brevo`, `resend`, `http` ou `dev` (dev interdit en production). Sert aussi aux codes de liaison e-mail. |
| `EMAIL_FROM` | Adresse expéditeur vérifiée chez Brevo/Resend. |
| `EMAIL_FROM_NAME` | Nom affiché de l'expéditeur (défaut `WinnerLife`). |
| `EMAIL_TIMEOUT_MS` | Délai maximal d’un appel e-mail (défaut 10000). |
| `BREVO_API_KEY`, `RESEND_API_KEY` | Clés API des fournisseurs e-mail. |
| `EMAIL_HTTP_URL`, `EMAIL_HTTP_TOKEN` | Relais e-mail HTTP maison : POST JSON `{ to, subject, text, html, from }`. |
| `EMAIL_DEV_MODE` | `1` en local : affiche le code dans l'application quand aucun fournisseur réel n'est configuré. À ne jamais définir en production. |
| `FIREBASE_PROJECT_ID` | Identifiant du projet Firebase. Vide = Firebase désactivé, OTP actif. |
| `FIREBASE_API_KEY` | Clé Web Firebase, exposée dans `/api/auth/config` (ce n'est pas un secret). |
| `FIREBASE_AUTH_DOMAIN` | Domaine d'authentification Firebase (défaut `<projet>.firebaseapp.com`). |
| `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`, `TWILIO_FROM` | Identifiants Twilio. |
| `ORANGE_SMS_CLIENT_ID`, `ORANGE_SMS_CLIENT_SECRET`, `ORANGE_SMS_SENDER`, `ORANGE_SMS_SENDER_NAME` | Identifiants Orange OAuth2, adresse expéditeur technique et nom expéditeur approuvé. |
| `SMS_HTTP_URL`, `SMS_HTTP_TOKEN` | Agrégateur HTTP générique : POST JSON `{ to, message, sender }`. |
| `TRUST_PROXY` | `1` derrière Render/Caddy pour que l’adresse IP du journal d’audit soit celle du client. |
| `CORS_ORIGINS` | Origines autorisées à appeler l'API depuis un navigateur. Vide ou `*` : toutes. Sinon liste séparée par des virgules, ex. `https://winnerlife.gn,https://www.winnerlife.gn`. |
| `SESSION_TTL_DAYS` | Durée de vie d'une session en jours, renouvelée à chaque connexion (défaut `30`). |
| `WEB_APP_DIR` | Dossier du build Flutter web servi à la racine (défaut : `backend/public`). |
| `PORT` | Port d'écoute (Render le fournit automatiquement). |
| `MOVE_TIME_MS` | Temps par coup, en millisecondes (défaut 60000). |
| `CHALLENGE_COMMISSION_BPS` | Commission des défis 1v1 en points de base (défaut `500` = 5 %, plafonnée à 2000 = 20 %). |
| `SIGNUP_BONUS_GNF` | Bonus d'inscription en GNF (5 000 par défaut en production, 0 hors production ; `0` pour désactiver). |
| `DISCONNECT_GRACE_MS` | Délai avant forfait après coupure (défaut 30000). |
| `KYC_REQUIRED` | `1` force la vérification KYC avant tout retrait ; `0` la désactive. Par défaut : activé si `NODE_ENV=production`. |
| `ORANGE_MERCHANT_NUMBER` | Numéro marchand Orange Money utilisé dans le code USSD (défaut : `610828649`). |
| `MTN_MERCHANT_NUMBER` | Numéro marchand MTN, affiché dans les instructions (facultatif). |

Copier `.env.example` vers `.env` pour partir des bonnes valeurs.

## Fournisseur SMS

En production, `SMS_PROVIDER` est obligatoire. Sans fournisseur réel, le
backend répond `503 sms_unavailable` : il ne fabrique jamais un code que le
joueur ne pourrait pas recevoir. Si l'opérateur refuse l'envoi, la réponse est
`502 sms_send_failed`, sans code ni détail technique.

| Fournisseur | Variables |
| --- | --- |
| `twilio` | `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`, `TWILIO_FROM` **ou** `TWILIO_MESSAGING_SERVICE_SID` |
| `orange` | `ORANGE_SMS_CLIENT_ID`, `ORANGE_SMS_CLIENT_SECRET`, `ORANGE_SMS_SENDER`, `ORANGE_SMS_SENDER_NAME` |
| `http` | `SMS_HTTP_URL`, `SMS_HTTP_TOKEN`, `SMS_HTTP_AUTH_HEADER`, `SMS_HTTP_AUTH_SCHEME` |

### Orange SMS API (Guinée)

L'intégration utilise l'API officielle **SMS Africa & Middle East 2.0** :
OAuth 2.0 Client Credentials, jeton mis en cache pendant sa durée de validité,
et renouvellement suivi d'un nouvel essai unique si Orange répond 401.

1. Créer une application sur [Orange Developer](https://developer.orange.com/apis/sms/),
   souscrire à l'offre SMS pour **Guinea Conakry**, puis acheter un bundle.
2. Copier le Client ID et le Client Secret depuis **My Apps**.
3. Configurer `backend/.env` ou les variables du service Render :

   ```env
   SMS_PROVIDER=orange
   ORANGE_SMS_CLIENT_ID=...
   ORANGE_SMS_CLIENT_SECRET=...
   ORANGE_SMS_SENDER=+2240000
   ORANGE_SMS_SENDER_NAME=
   ```

Le numéro expéditeur Guinée documenté par Orange est `+2240000`. Le backend
construit l'adresse d'envoi attendue dans l'URL et le corps (`tel:+2240000`),
ajoute le nom expéditeur s'il est configuré et transmet le destinataire au
format international (`tel:+224…`). Le nom expéditeur est **optionnel** et
doit être demandé via le formulaire Orange ; la validation prend jusqu'à
**5 jours ouvrés** et Orange recommande de ne pas l'utiliser avant confirmation
par email. Tant que `ORANGE_SMS_SENDER_NAME` est vide, seul le numéro est
envoyé. Le code d'authentification reste vérifié par WinnerLife et n'est
jamais renvoyé à l'application.

### Twilio (option internationale, plus chère)

1. Copier `backend/.env.example` vers `backend/.env`.
2. Renseigner `SMS_PROVIDER=twilio`, `TWILIO_ACCOUNT_SID`,
   `TWILIO_AUTH_TOKEN`, puis soit `TWILIO_FROM` (numéro E.164), soit
   `TWILIO_MESSAGING_SERVICE_SID` (`MG...`). Le Messaging Service est
   recommandé pour utiliser un expéditeur alphanumérique.
3. Démarrer avec `scripts\start-backend-local.bat` : le fichier `.env` est
   chargé automatiquement ; le code n'est plus affiché dans l'application.
4. Tester un envoi réel depuis la racine du projet :

   ```powershell
   node --env-file=backend/.env scripts/send-test-sms.js +224610828649
   ```

Si Twilio refuse l'envoi (numéro non vérifié en essai, pays non couvert,
expéditeur invalide), l'API répond `502 sms_send_failed` sans exposer le
détail technique au joueur ; le message exact reste dans les logs serveur.

**Spécificité Guinée** : les expéditeurs internationaux numériques ne sont pas
acceptés par les réseaux MTN et Sotelgui ; il faut un expéditeur alphanumérique
pré-enregistré. Le plus fiable est de créer un Messaging Service Twilio
contenant cet expéditeur, puis de renseigner `TWILIO_MESSAGING_SERVICE_SID`
(`MG...`) au lieu de `TWILIO_FROM`. Les envois vers Orange Guinée peuvent
fonctionner avec un numéro international, mais l'alphanumérique couvre tous les
réseaux.

Le fournisseur `http` envoie un POST JSON `{ "to", "message", "sender" }` à
l'agrégateur configuré. Sans fournisseur réel, l'API répond
`503 sms_unavailable`, y compris en développement. Les demandes envoyées
avec succès apparaissent dans le journal Gestion WinnerLife avec un numéro
masqué ; le code reste réservé au SMS du joueur.

## Application web (PC et iPhone) et CORS

Le backend peut servir le build Flutter web en plus de l'API. Si le dossier
`backend/public` contient un `index.html` (produit par `build-web.bat` ou
`build-web-local.bat` à la racine du projet), il est servi à la racine avec un
repli `index.html` pour les navigations HTML ; les routes `/api/...` inconnues
restent des 404 JSON et le comportement sans dossier web est inchangé.
`WEB_APP_DIR` permet de pointer vers un autre dossier.

- Web servi par le backend : même origine pour la page, l'API et Socket.IO,
  aucun réglage CORS nécessaire.
- Web hébergé ailleurs (Firebase Hosting, Netlify, Render Static…) : régler
  `CORS_ORIGINS` sur les domaines du site. Le middleware (`src/cors.js`) répond
  aux préflights `OPTIONS` (méthodes, en-têtes `Authorization`,
  `Idempotency-Key`, `Content-Type`, en-têtes admin, cache 24 h) et la même
  liste d'origines s'applique à Socket.IO (`cors.origin` + vérification de
  l'en-tête `Origin` à la poignée de main). Sans en-tête `Origin` (application
  native Android/iOS, curl, sondes de santé), la requête passe toujours.
- Les fichiers qui changent à chaque déploiement (`index.html`,
  `flutter_bootstrap.js`, `flutter_service_worker.js`, `manifest.json`,
  `version.json`) sont servis avec `Cache-Control: no-cache`.

## Déploiement sur Render

1. Créer un service **Web** Node (ou appliquer le `render.yaml` à la racine du
   dépôt).
2. Régler la **racine** du service sur `backend/`, la commande de compilation
   sur `npm ci` et la commande de démarrage sur `npm start`.
3. Ajouter la variable `DATABASE_URL` avec l'URL PostgreSQL de Render, et
   `ADMIN_TOKEN` avec un secret long et aléatoire.
4. Redémarrer : le schéma est appliqué automatiquement au démarrage
   (`src/schema.sql`, toutes les instructions sont idempotentes).

Vérifier le déploiement :

```bash
curl -s https://<service>.onrender.com/api/health
# doit renvoyer du JSON, pas une page HTML
```

Une réponse `Cannot GET /api/health` signifie que le service déployé n'exécute
pas ce backend : vérifier la racine (`backend/`) et la commande `npm start`.

Le schéma est réappliqué à chaque démarrage sans risque : il n'utilise que
`create ... if not exists` et un `insert ... on conflict do nothing`.

## API

Authentification : `Authorization: Bearer <jeton>`.
Idempotence : en-tête `Idempotency-Key: <chaîne unique par action>`.

| Méthode | Chemin | Rôle |
| --- | --- | --- |
| `GET` | `/api/health` | État du service et type de stockage. |
| `GET` | `/api/auth/config` | Canaux de connexion disponibles (`emailLoginEnabled`, `smsLoginEnabled`, message de suspension). |
| `GET` | `/api/settings/public` | Réglages publics de l'app joueur : `maintenanceEnabled`, `maintenanceMessage`, `announcement`, `games`, `communityEnabled`, `recentWinnersEnabled`, `updatedAt` (jamais l'auteur de la modification). |
| `GET` | `/api/stats/public` | Preuve sociale réelle : `playersCount`, `betsCount`, `totalWonGNF`, `activeTournaments` et `recentWinners` (noms abrégés prénom + initiale, jamais de contact). Tout est à zéro si `communityEnabled` est faux ; `recentWinners` est vide si `recentWinnersEnabled` est faux. `Cache-Control: no-store`. |
| `GET` | `/api/ads` | Publicités actives triées par ordre d'affichage (`{ success, ads: [{ id, title, body, sortOrder, hasImage, imageUrl }] }`), sans URL externe. Accessible même en maintenance. |
| `GET` | `/api/ads/:id/image` | Image de la publicité (JPEG/PNG/WebP), uniquement si la publicité est active ; `404` sinon. `Cache-Control: public, max-age=300`. |
| `POST` | `/api/auth/request-email-code` | Envoie un code à 6 chiffres par e-mail. |
| `POST` | `/api/auth/verify-email-code` | Valide le code e-mail, renvoie `userId` + `token` + `email`. |
| `POST` | `/api/auth/request-code` | Envoie un code SMS (suspendu par défaut, voir `SMS_LOGIN_ENABLED`). |
| `POST` | `/api/auth/verify-code` | Valide le code SMS, renvoie `userId` + `token`. |
| `POST` | `/api/auth/logout` | Session requise : révoque immédiatement le jeton courant (`{ revoked }`). |
| `GET` | `/api/me` | Profil, e-mail, téléphone, solde et statut KYC du joueur connecté. |
| `GET` | `/api/kyc` | Statut KYC et dernier dossier (sans la pièce). |
| `POST` | `/api/kyc` | Transmet un dossier KYC avec la pièce en base64. |
| `GET` | `/api/wallet/:userId` | Solde. |
| `GET` | `/api/wallet/:userId/transactions` | Journal des mouvements. |
| `GET` | `/api/payments/config` | Numéros marchands Mobile Money (sans secret). |
| `POST` | `/api/wallet/deposit` | Dépôt Mobile Money : renvoie le code USSD et reste « en attente ». |
| `POST` | `/api/wallet/deposits/:id/reference` | Enregistre l'identifiant de la transaction Mobile Money. |
| `POST` | `/api/wallet/withdraw` | Retrait (fonds retenus immédiatement). |
| `GET` | `/api/tournaments` | Tournois et nombre d'inscrits. |
| `GET` | `/api/tournaments/:id` | Détail d'un tournoi. |
| `POST` | `/api/tournaments/:id/join` | Inscription : débite les frais. |
| `POST` | `/api/admin/transactions/:id/confirm` | Confirme un dépôt (jeton admin). |
| `POST` | `/api/admin/transactions/:id/cancel` | Annule et rend les fonds (jeton admin). |
| `POST` | `/api/admin/players/:id/send-login-code` | Génère et envoie le code de connexion par SMS (jeton admin ; le code n'est jamais renvoyé). |
| `GET` | `/api/admin/players/:id` | Fiche complète d'un joueur : `player`, `kyc`, `kycSubmissions`, `transactions`, `footballBets` (paris simples et combinés, avec `match` et `legs`), `footballStats`, `games` (parties d'échecs terminées, en cours ou en attente) (jeton admin). |
| `POST` | `/api/admin/players/:id/balance` | Ajustement manuel de solde : `{ direction: "credit" \| "debit", amountGNF, reason }` + `Idempotency-Key` facultative ; ligne comptable `admin_adjustment`, audit `player.balance_adjust` (jeton admin). |
| `POST` | `/api/admin/players/:id/revoke-sessions` | Invalide le jeton de session du joueur (`{ revoked }`, audit `player.sessions_revoke`) (jeton admin). |
| `GET` | `/api/admin/settings` | Réglages globaux de l'app joueur (`{ settings }`, avec `updatedAt` et `updatedBy`) (jeton admin). |
| `PUT` / `PATCH` | `/api/admin/settings` | Met à jour tout ou partie des réglages (`maintenanceEnabled`, `maintenanceMessage`, `announcement`, `games`, `communityEnabled`, `recentWinnersEnabled`) ; validation stricte `invalid_config` et audit `settings.update` (jeton admin). |
| `GET` | `/api/admin/ads` | Liste complète des publicités, brouillons compris, avec `imageMime`, `imageUrl` et `adminImageUrl` (jeton admin). |
| `POST` | `/api/admin/ads` | Crée une publicité (`title`, `body`, `sortOrder`, `active`, `imageBase64` facultatif) ; 20 publicités au maximum, image JPEG/PNG/WebP ≤ 2 Mo (jeton admin). |
| `PATCH` | `/api/admin/ads/:id` | Modifie une publicité ; `imageBase64` remplace l'image, `removeImage: true` la retire (jeton admin). |
| `DELETE` | `/api/admin/ads/:id` | Supprime une publicité et son image (jeton admin). |
| `GET` | `/api/admin/ads/:id/image` | Image d'une publicité, brouillons inclus ; `Cache-Control: private, max-age=300` (jeton admin). |
| `GET` | `/api/admin/kyc?status=pending` | File d'attente KYC (jeton admin). |
| `GET` | `/api/admin/kyc/:id/document` | Télécharge la pièce justificative (jeton admin ; type de la liste blanche, `nosniff`, CSP `sandbox`). |
| `POST` | `/api/admin/kyc/:id/verify` | Valide un dossier KYC (jeton admin). |
| `POST` | `/api/admin/kyc/:id/reject` | Refuse un dossier, motif obligatoire (jeton admin). |
| `GET` | `/api/admin/audit` | Journal d’audit : filtres `action`, `targetType`, `targetId`, `limit`, `before` (jeton admin). |
| `POST` | `/api/games` | Crée une partie d'échecs (`gameType` vaut `chess` par défaut). |
| `GET` | `/api/games/mine` | Parties en cours et terminées du joueur. |
| `GET` | `/api/games/mine/history` | Parties archivées, sans l'état complet. |
| `GET` | `/api/games/mine/stats` | Bilan du joueur et rang au classement. |
| `GET` | `/api/games/leaderboard` | Classement général. |
| `GET` | `/api/games/open?gameType=chess` | Salon public : parties en attente du type demandé. |
| `GET` | `/api/games/:id` | État courant d'une partie. |
| `POST` | `/api/games/:id/join` | Rejoint une partie (idempotent). |
| `POST` | `/api/games/:id/moves` | Échecs : `{ "move": { "from": 12, "to": 28 } }` (+ `promotion`). |
| `POST` | `/api/games/:id/resign` | Abandonne (victoire à l'adversaire). |
| `POST` | `/api/games/:id/draw` | Nulle : `{ "action": "offer" \| "accept" \| "decline" }`. |
| `POST` | `/api/games/:id/leave` | Annule une partie encore en attente d'adversaire. |
| `POST` | `/api/games/:id/rematch` | Crée une revanche (mêmes joueurs, couleurs inversées). |
| `GET` | `/api/casino/config` | Bornes de mise et tables de gains. |
| `POST` | `/api/casino/roulette/bet` | Tour de roulette : `{ bets: [{ betType, betValue?, amountGNF }] }` (ou pari unique) ; un tirage et un paiement serveur pour tous les paris. |
| `POST` | `/api/casino/slots/spin` | Tourne trois rouleaux et crédite le gain. |
| `GET` | `/api/casino/aviator/state` | Manche, multiplicateur, graine et pari du joueur. |
| `POST` | `/api/casino/aviator/bet` | Engage une mise sur la manche en attente. |
| `POST` | `/api/casino/aviator/cashout` | Encaisse au multiplicateur courant. |
| `POST` | `/api/casino/plinko/drop` | Lâche une bille : `{ amountGNF, risk? }` (`low`, `medium`, `high`) + `Idempotency-Key` ; renvoie le chemin serveur et le multiplicateur de la case. |
| `POST` | `/api/casino/wheel/spin` | Tour de roue de la fortune : `{ amountGNF }` + `Idempotency-Key` ; renvoie l'index du segment et le multiplicateur. |
| `POST` | `/api/casino/penalty/kick` | Penalty : `{ amountGNF, zone }` + `Idempotency-Key` ; renvoie la zone du gardien, l'arrêt ou le but et le gain. |
| `GET` | `/api/casino/mines/active` | Manche Mines en cours du joueur (`round` ou `null`) et solde. |
| `POST` | `/api/casino/mines/start` | Ouvre une manche Mines : `{ amountGNF, mines? }` + `Idempotency-Key` ; tire les positions des mines côté serveur. |
| `POST` | `/api/casino/mines/reveal` | Révèle une case : `{ roundId, cell }` + `Idempotency-Key` ; met à jour la manche (case sûre, mine perdue ou grille complétée). |
| `POST` | `/api/casino/mines/cashout` | Encaisse une manche Mines en cours : `{ roundId }` ; crédite le gain courant. |
| `GET` | `/api/casino/virtual/state` | Ligue WinnerLife : configuration, journée courante (cotes fixes, score et buts déjà survenus), classement sur 30 journées, paris du joueur et solde. |
| `POST` | `/api/casino/virtual/bet` | Pari virtuel : `{ roundId, matchId, selection, amountGNF }` (`home`, `draw`, `away`) + `Idempotency-Key` ; refusé après le coup d'envoi. |
| `GET` | `/api/casino/loto/state` | Loto public : configuration, prochain tirage (empreinte de la graine, cagnotte estimée) et derniers tirages (graine, numéros, tiers, vérifiables). |
| `GET` | `/api/casino/loto/draws/:id/verify` | Vérifie un tirage effectué (409 `draw_not_drawn` sinon) : empreinte, graine et numéros recoupés. |
| `GET` | `/api/casino/loto/tickets/mine` | Tickets Loto du joueur connecté avec leur tirage et le solde. |
| `POST` | `/api/casino/loto/tickets` | Achète un ticket Loto : `{ numbers, amountGNF }` (5 numéros distincts de 1 à 36, 100 à 500 GNF) + `Idempotency-Key`. |
| `GET` | `/api/casino/jackpot` | Jackpot public : cagnotte, dotation de départ, part des mises, chance, jeux éligibles et derniers gagnants (noms abrégés). |
| `GET` | `/api/football/config` | Bornes de mise, marchés et sélections football, limites des combinés (`comboMinLegs`, `comboMaxLegs`, `maxComboOdds`). |
| `GET` | `/api/football/matches` | Matchs publics (`status=upcoming\|open\|closed\|live\|settled\|cancelled\|all`, `limit`). `upcoming` regroupe `open` et `closed` ; `settled` ne renvoie que les matchs réglés depuis moins de 24 h (retirés automatiquement de « Terminés » au-delà). Chaque match expose `live`, `source`, `externalId`, `aiManaged`. |
| `GET` | `/api/football/matches/:id` | Fiche d'un match (cotes, statut, score, issue). |
| `POST` | `/api/football/bets` | Pari football simple : `{ matchId, market, selection, amountGNF }` + `Idempotency-Key`. |
| `POST` | `/api/football/combos` | Pari combiné : `{ selections: [{ matchId, market, selection }], amountGNF }` (2 à 8 sélections, matchs distincts) + `Idempotency-Key`. |
| `GET` | `/api/football/bets/mine` | Paris du joueur connecté (simples et combinés, chaque combiné avec ses `legs`) et solde à jour. |
| `GET` | `/api/challenges/config` | Configuration publique des défis 1v1 : bornes de mise (100 à 500 000 GNF), temps par coup, TTL d'ouverture (24 h), commission et exemple chiffré. |
| `GET` | `/api/challenges` | Défis : `config`, `open` (défis des autres joueurs), `mine` et `balanceGNF` (jeton joueur). |
| `GET` | `/api/challenges/:id` | Détail d'un défi (jeton joueur). |
| `POST` | `/api/challenges` | Crée un défi : `{ stakeGNF, perMoveMs? }` + `Idempotency-Key` ; débite et séquestre la mise du créateur. |
| `POST` | `/api/challenges/:id/accept` | Accepte un défi ouvert : `{ }` + `Idempotency-Key` ; débite la mise de l'adversaire et renvoie `gameId` et `game`. |
| `POST` | `/api/challenges/:id/cancel` | Annule un défi encore ouvert (créateur uniquement) et rembourse sa mise. |
| `GET` | `/api/pronostics/config` | Configuration publique des pronostics : nombre de matchs, frais maximum, points par exact, barème de répartition. |
| `GET` | `/api/pronostics` | Concours publiés (`status`, `limit`) : frais, dotation, clôture et matchs. |
| `GET` | `/api/pronostics/mine` | Bulletins du joueur connecté (statut et titre du concours) et solde. |
| `GET` | `/api/pronostics/:id` | Détail d'un concours, bulletin du joueur (jeton optionnel) et classement uniquement si le concours est réglé. |
| `POST` | `/api/pronostics/:id/entries` | Dépose un bulletin : `{ predictions: { matchId: "home" \| "draw" \| "away" } }` + `Idempotency-Key`. |
| `GET` | `/api/admin/challenges` | Supervision des défis (`status`, `limit`, jeton admin), lecture seule. |
| `GET` | `/api/admin/challenges/:id` | Détail d'un défi (jeton admin). |
| `GET` | `/api/admin/pronostics` | Liste des concours de pronostics (`status`, `limit`, jeton admin). |
| `POST` | `/api/admin/pronostics` | Crée un concours : `{ title, description?, entryFeeGnf, prizePoolGnf, closesAt, matchIds }` ; audit `pronostic.create`. |
| `GET` | `/api/admin/pronostics/:id` | Détail d'un concours avec tous les bulletins (téléphone, points, rang, gain, transactions). |
| `POST` | `/api/admin/pronostics/:id/close` | Clôture les bulletins, idempotent (`duplicated: true`) ; audit `pronostic.close`. |
| `POST` | `/api/admin/pronostics/:id/settle` | Règle le concours (matchs réglés/annulés requis) et verse la dotation ; audit `pronostic.settle`. |
| `POST` | `/api/admin/pronostics/:id/cancel` | Annule le concours et rembourse les frais d'entrée ; audit `pronostic.cancel`. |
| `GET` | `/api/admin/football/matches` | Liste administrateur des matchs (jeton admin), y compris les matchs réglés sortis de la liste publique après 24 h. |
| `POST` | `/api/admin/football/matches` | Crée un match et ses marchés/cotes (jeton admin). |
| `POST` | `/api/admin/football/matches/import` | Import idempotent d'un match IA par `(source, externalId)` ; accepte un état `live` (paris fermés, marchés désactivés). Jeton admin. |
| `PATCH` | `/api/admin/football/matches/:id` | Modifie un match encore `open` (jeton admin). |
| `POST` | `/api/admin/football/matches/:id/live` | Pousse le score courant, la minute et la période d'un match `live` (jeton admin). |
| `GET` | `/api/admin/football/matches/:id/bets` | Paris d'un match avec nom du joueur (jeton admin). |
| `POST` | `/api/admin/football/matches/:id/close` | Ferme les paris d'un match `open` (jeton admin). |
| `POST` | `/api/admin/football/matches/:id/settle` | Règle le match sur un score et crédite les gains (jeton admin ; accepte aussi un match `live`). |
| `POST` | `/api/admin/football/matches/:id/cancel` | Annule le match et rembourse les mises en attente (jeton admin ; accepte aussi un match `live`). |
| `GET` | `/api/admin/ai/status` | Relaie l'état du service IA : version, actif/pause/simulation, dernier et prochain scan, joignabilité du backend, dernier cycle, compétitions suivies (jeton admin). |
| `GET` | `/api/admin/ai/config` | Relaie les réglages complets et les garde-fous du service IA (jeton admin). |
| `PATCH` | `/api/admin/ai/config` | Relaie une modification des réglages IA ; audit `ai.config.update` (jeton admin). |
| `POST` | `/api/admin/ai/pause` | Met l'IA en pause ; audit `ai.pause` (jeton admin). |
| `POST` | `/api/admin/ai/resume` | Reprend l'IA ; audit `ai.resume` (jeton admin). |
| `POST` | `/api/admin/ai/run` | Déclenche un scan manuel ; audit `ai.run` (jeton admin). |
| `GET` | `/api/admin/ai/actions` | Journal des actions IA (`limit`, `action`, `success`) (jeton admin). |
| `GET` | `/api/admin/ai/events` | Événements de match détectés par l'IA (`limit`) (jeton admin). |

Les routes `/api/games/...` exigent un jeton : aucune action de jeu n'est
accordée à un client non identifié.

### Casino : Mines, Plinko, Roue de la fortune, Penalty Kick

Moteurs dans `src/casino.js` (`publicConfig()` expose `mines`, `plinko`,
`wheel`, `penalty`), bornes communes 100 à 500 000 GNF, gain plafonné à
100 000 000 GNF, tirages par `crypto.randomInt` :

- **Mines** : grille 5×5, 1 à 24 mines (3 par défaut), positions tirées par
  Fisher-Yates côté serveur et jamais exposées avant la fin de la manche
  (`minePositions` n'est renvoyé qu'après une perte). Multiplicateur progressif
  `floor(0,97 / P(k cases sûres) × 100) / 100` (minimum 1,01), encaissable à
  tout moment ; révéler la 25ᵉ case sûre (grille complète) encaisse
  automatiquement. Une seule manche active par joueur (`active_round_exists`,
  409). `Idempotency-Key` obligatoire sur `start`, `reveal` et `cashout` :
  rejouer un `reveal` avec la même clé renvoie la réponse initiale
  (`duplicated: true`) sans re-tirer la case. Erreurs : `round_not_found`
  (404), `round_not_active` / `round_lost` (409), `no_picks` (400),
  `cell_already_picked` (409), `invalid_cell` / `invalid_mines` / `invalid_bet`
  (400). `reveal` et `cashout` restent accessibles même si le jeu est coupé
  dans Gestion ; seul `start` est bloqué (`game_disabled`).
- **Plinko** : 12 rangées, 13 cases, chemins gauche/droite tirés par le
  serveur ; tables de multiplicateurs `low`, `medium` (défaut) et `high`
  calibrées pour environ 97 % de retour.
- **Roue de la fortune** : 24 segments (11 ×0, 6 ×1,1, 3 ×1,5, 2 ×2, 1 ×3,
  1 ×5), soit environ 96,25 % de retour ; le serveur renvoie l'index du
  segment.
- **Penalty Kick** : 6 zones (`leftLow`, `centerLow`, `rightLow`, `leftHigh`,
  `centerHigh`, `rightHigh`), plongée du gardien tirée selon les poids 20, 24,
  20, 12, 12, 12 ; gain si la zone du gardien diffère de celle du tir
  (multiplicateurs 1,09 à 1,26, environ 96 % de retour).

Chaque pari est réglé dans un mouvement atomique `casino_bet` (débit et crédit
compris) et renvoie `newBalanceGNF`, `transaction` et `duplicated`.

### Casino : Ligue WinnerLife, Loto / Tombola, Jackpot progressif

- **Ligue WinnerLife** (`src/virtual_league.js`) : 8 équipes, 4 matchs par
  journée, cycle de 180 s (120 s de paris ouverts + 60 s live, réglable par
  `VIRTUAL_BETTING_MS` / `VIRTUAL_LIVE_MS`). Les appariements (méthode du
  cercle) et les cotes fixes en millièmes (forces d'équipe + avantage domicile,
  marge d'environ 8 %, bornées 1,10 à 9,50) sont générés côté serveur. Le
  scénario complet (buts et minutes) reste secret ; `serializeRound` ne révèle
  que les événements dont la minute est écoulée. `POST /api/casino/virtual/bet`
  exige un `Idempotency-Key`, refuse après le coup d'envoi (`betting_closed`)
  et règle les paris au serveur en fin de journée. `GET /api/casino/virtual/state`
  expose le classement calculé sur les 30 dernières journées terminées. Le
  moteur démarre avec le serveur et se rattrape après redémarrage
  (`createVirtualLeagueRunner`).
- **Loto / Tombola** (`src/loto.js`) : deux tirages par jour à 12:00 et 20:00
  UTC (Guinée UTC+0). Grille de 5 numéros distincts parmi 1..36, ticket de 100
  à 500 GNF rattaché au prochain tirage. Avant chaque tirage, le serveur publie
  l'empreinte SHA-256 (`seed_hash`) d'une graine aléatoire de 32 octets ; les
  numéros sont dérivés de façon déterministe (`numbersFromSeed`) et la graine
  n'est révélée qu'après le tirage (`verifyDraw` permet à tous de recouper).
  Répartition en pari mutuel : 50 % des ventes + report (`carry_in`) ; 5/5 =
  60 %, 4/5 = 25 %, 3/5 = 15 % ; les reliquats et la part non gagnée sont
  reportés au tirage suivant (`carry_out`). Les gains sont crédités par le
  journal `transactions` (`kind: 'casino_bet'`, `reference: 'loto'`, clé
  `loto-payout:<ticketId>`). Le Loto n'alimente pas le jackpot.
- **Jackpot progressif** (`src/jackpot.js`) : contribution de 4 % de chaque mise
  éligible (`JACKPOT_CONTRIBUTION_BPS=400`), dotation de départ 10 000 GNF,
  chance de gain 1 sur 2 000 par mise en production
  (`JACKPOT_WIN_CHANCE_ONE_IN` pour régler, 0 hors production par défaut). Le
  gain (cagnotte entière) est crédité dans la même transaction SQL que la mise,
  puis la cagnotte repart de la dotation. Ligne `transactions` `kind: 'jackpot'`
  avec clé `jackpot:<clé idempotence du pari>` et table `jackpot_wins` unique
  `(user_id, bet_key)` : aucun double crédit au rejeu. Intégré à roulette,
  machines à sous, Plinko, Roue, Penalty, Mines, Aviator et Ligue virtuelle ;
  les réponses de pari exposent `jackpot: { contributionGNF, won, prizeGNF,
  poolGNF }`.

### Paris sportifs football

Règles et contrats (`src/football.js`, `src/store.js`, `src/schema.sql`) :

- **Statuts** : un match naît `open`, passe `closed` par la clôture
  administrateur (ou par l'IA), puis `live` lorsqu'un score en direct est
  poussé et enfin `settled` au règlement. Il peut être annulé (`cancelled`)
  tant qu'il n'est pas réglé, y compris en direct. Un match `settled` ou
  `cancelled` n'est jamais rouvert. Seul `open` accepte `PATCH` et `close` ;
  `settle` et `cancel` acceptent `open`, `closed` et `live`. La clôture
  rejouée sur `closed` répond `duplicated: true` ; sur un autre statut,
  `invalid_state` (409). Un match `settled` reste dans la liste publique
  `status=settled` (« Terminés ») pendant 24 h après `settledAt`, puis en
  sort automatiquement ; il n'est jamais supprimé (fiche, paris et liste
  administrateur conservés).
- **Fenêtre de pari** : `POST /api/football/bets` exige un match `open` et
  `now < startsAt`. La fiche publique expose `bettingOpen`, calculé par le
  serveur à chaque réponse.
- **Marchés** : `matchResult` (`home`, `draw`, `away`), `doubleChance`
  (`homeOrDraw`, `homeOrAway`, `drawOrAway`), `totals` (`over`, `under`,
  ligne en demi-buts de 0,5 à 9,5, 2,5 par défaut). Chaque marché est activable
  séparément ; un pari sur un marché non proposé renvoie `market_disabled`
  (400), et un pari sur un match clos ou dont le coup d'envoi est passé
  renvoie `betting_closed` (409).
- **Cotes** : décimales entre 1,01 et 100,00, stockées en millièmes
  (`1,85` → `1850`) et figées sur chaque pari à la validation, avec la ligne
  de buts et un libellé français (`selectionLabel`) indépendant des
  modifications ultérieures du match.
- **Mise et gain** : mise entière de 100 à 500 000 GNF débitée à la
  validation (`transactions.kind = 'football_bet'`, montant `-amountGNF`,
  clé d'idempotence du joueur). Le gain total, mise comprise, vaut
  `Math.round(stakeGNF × oddsMilli / 1000)` et est crédité au règlement avec
  la clé `<pari>:payout` ; un pari perdant est marqué `lost`. Rejouer le même
  `Idempotency-Key` renvoie le pari initial sans nouveau débit.
- **Règlement** : `footballOutcome` compare le score (`homeGoals`,
  `awayGoals`, entiers de 0 à 30) ; `settle` est idempotent si le même score
  est rejoué, refuse un score différent (`match_already_settled`, 409) et
  renvoie `settledBets`, `wonBets`, `lostBets`, `totalPaidGNF`.
- **Annulation** : rembourse chaque pari simple encore `pending` (clé
  `<pari>:refund`, statut `refunded`, `netGNF = 0`), conserve le motif
  facultatif (`reason`, 80 caractères max) et reste idempotente. Un match déjà
  réglé ne peut plus être annulé (`match_already_settled`, 409). Pour les
  combinés en attente, chaque jambe du match passe `void` (cote 1,00) :
  le combiné est perdu s'il a déjà une jambe perdue, sa cote est recalculée
  sur les jambes actives, ou il est remboursé (`refunded`, cote 1,00,
  `netGNF = 0`, clé `<combiné>:refund`) si toutes ses jambes sont annulées.
  La réponse de l'annulation et le détail d'audit exposent `voidedComboLegs`.
- **Combinés** (`POST /api/football/combos`) : 2 à 8 sélections
  (`comboMinLegs = 2`, `comboMaxLegs = 8`), une seule sélection par match
  (`combo_duplicate_match`), marchés `matchResult`, `doubleChance` ou `totals`.
  La cote combinée est le produit exact des cotes en millièmes via `BigInt`,
  arrondi une seule fois au millième le plus proche (`comboOddsMilli`), plafonné
  à 1000,00 (`combo_odds_too_high`). La mise unique (100 à 500 000 GNF) est
  débitée une fois (`transactions.kind = 'football_bet'`, libellé
  `Combiné N sélections`) ; rejouer `Idempotency-Key` renvoie le combiné initial
  (`duplicated: true`) sans second débit. Règlement : gagné seulement si toutes
  les jambes gagnent ; perdu dès qu'une jambe perd, même si d'autres restent
  en attente. Les paris simples et combinés sont sérialisés de façon unifiée
  avec `type: 'single' | 'combo'` et, pour un combiné, `legs` (chaque jambe :
  `matchId`, `position`, `market`, `selection`, `selectionLabel`, `odds`,
  `line`, `status` `pending|won|lost|void`, `settledAt` et `match` résumé).
- **Erreurs** : `invalid_team`, `invalid_competition`, `invalid_starts_at`,
  `invalid_odds`, `invalid_totals_line`, `invalid_markets`,
  `market_disabled`, `missing_odds`, `no_markets`, `invalid_market`,
  `invalid_selection`, `invalid_bet`, `invalid_score`, `invalid_reason`,
  `idempotency_required`, `insufficient_funds`, `invalid_combo`,
  `combo_too_few_legs`, `combo_too_many_legs`, `combo_duplicate_match`,
  `combo_odds_too_high` (400) ; `match_not_found` (404) ;
  `betting_closed`, `match_closed`, `match_cancelled`,
  `match_already_settled`, `invalid_state` (409). Sans jeton admin valide,
  les routes d'administration répondent 403 `forbidden` (503
  `admin_disabled` si `ADMIN_TOKEN` n'est pas configuré).

Alimentation administrateur (V1 manuelle, sans fournisseur de cotes externe).
Créer un match avec les trois marchés (cotes obligatoires pour chaque
sélection activée) :

```bash
curl -X POST "$API/api/admin/football/matches" \
  -H "x-admin-token: $ADMIN_TOKEN" \
  -H "x-admin-actor: admin" \
  -H "Content-Type: application/json" \
  -d '{
    "homeTeam": "Horoya AC",
    "awayTeam": "Hafia FC",
    "competition": "Ligue 1 Guinée",
    "startsAt": "2026-12-21T18:00:00.000Z",
    "markets": { "matchResult": true, "doubleChance": true, "totals": true },
    "totalsLine": 2.5,
    "odds": {
      "home": 1.85, "draw": 3.40, "away": 4.20,
      "homeOrDraw": 1.25, "homeOrAway": 1.45, "drawOrAway": 1.70,
      "over": 1.90, "under": 1.90
    }
  }'
```

`markets` est facultatif à la création (les trois marchés sont activés par
défaut) ; `PATCH /api/admin/football/matches/:id` fusionne les champs fournis
avec l'existant et n'accepte que les matchs encore `open`. Clôturer, régler ou
annuler :

```bash
curl -X POST -H "x-admin-token: $ADMIN_TOKEN" \
  "$API/api/admin/football/matches/$MATCH_ID/close"

curl -X POST -H "x-admin-token: $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{ "homeGoals": 2, "awayGoals": 1 }' \
  "$API/api/admin/football/matches/$MATCH_ID/settle"

curl -X POST -H "x-admin-token: $ADMIN_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{ "reason": "Match reporté" }' \
  "$API/api/admin/football/matches/$MATCH_ID/cancel"
```

Les réponses de création (`201`) et de mise à jour renvoient
`{ success, match, message }` ; la clôture, le règlement et l'annulation
renvoient `duplicated` et les compteurs correspondants.

#### Matchs en direct et import IA

Un match peut être importé par le service IA avec
`POST /api/admin/football/matches/import` (idempotent par couple
`(source, externalId)`, l'IA utilisant `source = 'espn'`). Corps attendu :
`{ source, externalId, aiManaged, homeTeam, awayTeam, homeTeamLogo, awayTeamLogo,
competition, startsAt, markets: { matchResult, doubleChance, totals, handicap,
drawNoBet }, odds: { home, draw, away, homeOrDraw, homeOrAway, drawOrAway, over,
under, handicapHome, handicapAway, drawNoBetHome, drawNoBetAway }, totalsLine,
handicapLine, sport }` ; pour un match déjà en cours, `markets` sont tous
`false`, aucune cote n'est fournie et `live: { homeGoals, awayGoals, minute,
period }` est transmis. `homeTeamLogo` / `awayTeamLogo` sont facultatifs
(`null` ou absents = pas de logo) ; sur `PATCH`, absents ils sont conservés et
`null`/vide les efface. Un match créé par l'IA est marqué `aiManaged`, `source`,
`externalId` ; un match saisi manuellement (`aiManaged: false`) n'est jamais
modifié par l'IA. Un match réglé ou annulé n'est jamais rouvert par un
ré-import.

`POST /api/admin/football/matches/:id/live` pousse
`{ homeGoals, awayGoals, minute, period }` (score 0 à 30, minute 0 à 130,
période 20 caractères max) : le match passe `live` (ou le reste), les marchés
sont fermés et les paris refusés (`betting_closed`), même si le statut était
encore `open`. La fiche publique expose alors `live` (score courant, minute,
période, `updatedAt`) ; le règlement en fin de match se fait par `settle` avec
le score final, qui fige `score` et `result`. Sans `AI_SERVICE_URL`, le
backend reste utilisable et les routes `/api/admin/ai/*` répondent
`503 ai_disabled`.

#### IA autonome (service Python)

Le service IA vit dans `../ai` (FastAPI + httpx + SQLite, port local 8010,
`Authorization: Bearer AI_SERVICE_TOKEN`). Il interroge l'API publique ESPN
(sans clé payante) pour les 25 compétitions de l'onglet Compétition
(21 football : `eng.1`, `fra.1`, `ger.1`, `esp.1`, `ita.1`, `uefa.champions`,
`uefa.europa`, `uefa.europa.conf`, `eng.2`, `eng.fa`, `ita.2`, `esp.2`,
`fra.2`, `ned.1`, `por.1`, `tur.1`, `bel.1`, `sco.1`, `mex.1`, `ksa.1`,
`caf.champions` ; 2 basket : `nba`, `mens-college-basketball` ; 2 football
américain : `nfl`, `college-football`), convertit les cotes américaines en
cotes décimales, dérive la double chance avec marge, puis appelle les routes
admin du backend avec l'en-tête `x-admin-actor: IA WinnerLife`. Les matchs
portent aussi les logos officiels des équipes (`homeTeamLogo`, `awayTeamLogo`,
URL `http(s)` de 500 caractères max validées par `normalizeTeamLogo`, colonnes
`home_team_logo` / `away_team_logo`) exposés dans la liste publique, les fiches
et les paris (`matchSummary`). Le backend demeure l'unique autorité sur les
matchs, cotes, soldes et gains.

Le backend relaie `/api/admin/ai/status`, `/config` (`GET`/`PATCH`), `/pause`,
`/resume`, `/run`, `/actions` et `/events` vers `AI_SERVICE_URL` en ajoutant
`Authorization: Bearer AI_SERVICE_TOKEN` ; le jeton administrateur de Gestion
WinnerLife reste le seul exposé au navigateur. Chaque pause, reprise, scan
manuel ou modification de réglages est inscrit au journal d'audit (`ai.pause`,
`ai.resume`, `ai.run`, `ai.config.update`, cible `ai_service`). Erreurs :
`503 ai_disabled` si `AI_SERVICE_URL` est absent, `503 ai_unavailable` si le
service IA ne répond pas ou dépasse le délai, `502 ai_error` sur erreur
interne du service IA, et relais des erreurs de validation 4xx (`code`,
`error`). Les garde-fous (plafonds de création, fenêtres, cotes min/max,
sur-marge maximale, mode simulation `dry_run`, pause, arrêt d'urgence via
`enabled = false`) se règlent depuis l'écran « IA autonome » de Gestion
WinnerLife ou via `PATCH /api/admin/ai/config`. Le service tourne en
continu (planificateur interne) même quand l'utilisateur dort ou est en
classe.

Côté joueur :

```bash
curl -X POST "$API/api/football/bets" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Idempotency-Key: football-0001" \
  -H "Content-Type: application/json" \
  -d '{ "matchId": "'"$MATCH_ID"'", "market": "totals", "selection": "over", "amountGNF": 1000 }'
# → { success, bet, match, newBalanceGNF, duplicated }

curl -X POST "$API/api/football/combos" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Idempotency-Key: football-combo-0001" \
  -H "Content-Type: application/json" \
  -d '{ "selections": [
        { "matchId": "'"$MATCH_ID"'", "market": "totals", "selection": "over" },
        { "matchId": "'"$MATCH_ID_2"'", "market": "matchResult", "selection": "home" }
      ], "amountGNF": 2000 }'
# → { success, bet, newBalanceGNF, duplicated }
```

Table PostgreSQL : `football_matches` (cotes en millièmes, ligne de buts,
statut, score final, score en direct `live_home_goals`/`live_away_goals`/
`live_minute`/`live_period`/`live_updated_at`, `source` et `external_id`
avec index unique `(source, external_id)`, `ai_managed`, motif
d'annulation), `football_bets` (cote, ligne, libellé et
mise figés, statut, gain, index uniques sur la clé d'idempotence du joueur et
les règlements/remboursements), `football_combo_bets` (cote combinée en
millièmes ≥ 1000 pour permettre le remboursement à 1,00, mise, statut, gain,
clé d'idempotence unique par joueur) et `football_combo_legs` (une ligne par
sélection : marché, libellé, cote ≥ 1,01, ligne, statut `pending|won|lost|void`,
contraintes uniques `(combo_bet_id, match_id)` et `(combo_bet_id, position)`).
Le schéma est réappliqué sans risque au démarrage (`create ... if not exists`).

### Journal d'audit administrateur

Chaque action d'administration sensible (confirmation ou annulation de
paiement, décision KYC, consultation d'une pièce d'identité, blocage ou
déblocage de joueur, ajustement de solde, révocation de sessions,
création/modification/clôture/annulation de tournoi,
création/modification/clôture/règlement/annulation de match de football,
création/clôture/règlement/annulation de concours de pronostics
(`pronostic.create|close|settle|cancel`),
import et suivi en direct d'un match par l'IA, commandes de l'IA autonome
(`ai.config.update`, `ai.pause`, `ai.resume`, `ai.run`, cible `ai_service`,
identifiant `autonomous`), modification des réglages globaux de
l'application joueur) écrit une ligne dans la table `admin_audit_log`
**avant** d'envoyer la réponse. Les échecs sont aussi tracés, avec leur code
d'erreur.

Actions et cibles principales : `player.block` / `player.unblock` /
`player.balance_adjust` / `player.sessions_revoke` (cible `player`),
`football.match.create|update|close|settle|cancel` (cible `football_match`),
`settings.update` (cible `settings`, identifiant `default`, détails : champs
modifiés, état de maintenance avant/après, jeux désactivés, longueur de
l'annonce). Un ajustement de solde enregistre le sens, le montant absolu, le
motif, l'identifiant de la transaction, le nouveau solde et si l'appel était
un rejeu idempotent.

`GET /api/admin/audit?targetType=transaction&action=transaction.confirm&limit=100`
renvoie les entrées les plus récentes. Le journal est en ajout seul : aucune
route ne le modifie ni ne le supprime. L'acteur déclaré vient de l'en-tête
`x-admin-actor` ; l'application de gestion l'encode en pourcentage pour
préserver les accents. Tant que les comptes administrateurs nominatifs ne sont
pas en place, ce nom est **déclaratif** et ne remplace pas un jeton
`ADMIN_TOKEN` long et secret.

### Dépôt Orange Money par USSD

`POST /api/wallet/deposit` crée un dépôt `pending` et renvoie un objet
`payment` avec le numéro marchand et le code à composer, par exemple :

```json
{
  "amountGNF": 25000,
  "operator": "Orange Money",
  "payment": {
    "merchantNumber": "610828649",
    "ussdCode": "*144*1*1*610828649*25000#",
    "referenceRequired": true
  }
}
```

Le joueur ouvre ce code depuis l'application, valide le transfert **dans
l'interface Orange Money**, puis revient saisir l'identifiant de la transaction
via `POST /api/wallet/deposits/:id/reference` :

```json
{ "reference": "OM1234567890" }
```

Règles de sécurité :

- le code secret Orange Money n'est **jamais** demandé par WinnerLife ;
- un identifiant de transaction ne peut être utilisé que pour un seul dépôt
  (index unique partiel sur `transactions.reference`) ;
- une référence déjà enregistrée ne peut plus être remplacée par le joueur ;
- le solde n'est crédité qu'après confirmation par un administrateur, avec
  `POST /api/admin/transactions/:id/confirm`.

En production, remplacez `ORANGE_MERCHANT_NUMBER` par un **compte marchand
dédié**. Un numéro personnel qui reçoit des dépôts de joueurs peut être bloqué
par l'opérateur et pose un problème de conformité.

### Agrégateur de paiements interne (Orange Money / MTN MoMo)

Le backend embarque son propre agrégateur de paiements : **aucune instance
Render supplémentaire et aucune commission d'agrégateur tiers**. Il appelle
directement les API officielles des opérateurs Mobile Money et reste la seule
autorité du portefeuille et du journal `transactions` (mêmes tables
`payments_intents`, `payments_events`, `payments_webhooks`,
`payments_reconciliation_runs` que le service Python).

Sélection du mode au démarrage :

1. `PAYMENTS_SERVICE_URL` renseigné → proxy vers le service Python `payments/`
   (prioritaire, comportement historique).
2. Sinon, si `PAYMENTS_PROVIDER` (ou `PAYMENTS_ALLOW_SANDBOX=1`, ou des
   identifiants Orange/MTN) est présent → **agrégateur interne**.
3. Sinon → agrégateur désactivé : dépôts/retraits en flux Mobile Money manuel,
   `/api/admin/payments/*` répond 503 `payments_disabled`.

| `PAYMENTS_PROVIDER` | Effet |
| --- | --- |
| `direct` | Orange Money + MTN MoMo, routage selon l'opérateur envoyé par le joueur. Un opérateur non configuré retombe en flux manuel (`paymentFallbackReason: provider_not_configured` / `unsupported_operator`) sans erreur côté joueur. |
| `orange_money` | Orange Money seul (dépôts ; retraits automatiques seulement si `ORANGE_PAYOUT_URL` est défini, sinon `payout_not_configured` → retrait manuel). |
| `mtn_momo` | MTN MoMo Collections seul (dépôts ; retraits toujours manuels, `payout_not_configured`). |
| `sandbox` | Page de paiement simulée locale, **uniquement** avec `PAYMENTS_ALLOW_SANDBOX=1`. Crédite de vrais GNF : test temporaire, jamais durablement en production. |

Garanties :

- **Aucun crédit sur un simple retour navigateur** (`/payment/return`,
  `/payment/cancel` sont de simples pages d'information). Seuls un webhook
  signé/vérifié ou un statut officiel confirmé avec le bon montant et la bonne
  devise confirment la transaction (`store.confirmTransaction`), avec audit
  `transaction.auto_confirm` / `transaction.auto_cancel` (acteur « Agrégateur
  de paiements »).
- **Orange Money** : webhooks HMAC-SHA256 (`ORANGE_SIGNATURE_HEADER`, défaut
  `X-Orange-Signature`, secret `ORANGE_WEBHOOK_SECRET`), URL
  `{PAYMENTS_PUBLIC_URL}/webhooks/orange_money`.
- **MTN MoMo** : les webhooks ne sont pas signés et ne sont **jamais crus** :
  chaque notification (callback MTN envoyé en `PUT`, `POST` accepté aussi)
  déclenche une consultation officielle
  `GET /collection/v1_0/requesttopay/{referenceId}` ; seul un statut
  `SUCCESSFUL` avec montant + devise identiques crédite, sinon revue manuelle.
  URL `{PAYMENTS_PUBLIC_URL}/webhooks/mtn_momo` (alias
  `/api/webhooks/mtn_momo`). Si la consultation échoue, le
  webhook est marqué `lookup_failed` et peut être rejoué.
- **Idempotence** : un même webhook rejoué est un doublon sans second crédit ;
  un rappel interne déjà appliqué est idempotent.
- **Repli automatique** : toute erreur de configuration ou passerelle (503,
  réseau, identifiants absents) sur un dépôt/retrait renvoie la réponse Mobile
  Money manuelle habituelle avec `automatic: false` et
  `paymentFallbackReason` (aucune régression joueur).
- **Secrets** : jamais journalisés ni renvoyés ; `/api/admin/payments/status`
  n'expose que les noms de variables manquantes (`providerMissing`,
  `configErrors`, `channels`).

Routes ajoutées par l'agrégateur interne (montées seulement s'il est actif) :

| Méthode | Route | Rôle |
| --- | --- | --- |
| `POST`/`PUT` | `/webhooks/:provider` et `/api/webhooks/:provider` | Webhooks opérateurs (`orange_money`, `mtn_momo`, `sandbox`), corps brut signé/vérifié (`PUT` pour les callbacks MTN). |
| `GET` | `/payment/return`, `/payment/cancel` | Pages HTML de retour navigateur (aucun crédit). |
| `GET`/`POST` | `/sandbox/checkout/:reference` | Page de paiement simulée signée (mode sandbox uniquement). |
| `GET` | `/api/admin/payments/status` | État prêt/configuration/canaux/compteurs/dernier rapprochement (jeton admin). |
| `GET` | `/api/admin/payments/intents`, `/intents/:id` | Liste filtrée et détail (événements) des intentions. |
| `POST` | `/api/admin/payments/intents/:id/reconcile`, `/reconcile`, `/intents/:id/callback`, `/intents/:id/simulate` | Rapprochement manuel, rapprochement global, renvoi de rappel, simulation (sandbox). |
| `GET` | `/api/admin/payments/reconciliation` | Historique des rapprochements. |

Tester sans argent réel : `PAYMENTS_PROVIDER=sandbox`,
`PAYMENTS_ALLOW_SANDBOX=1`, `SANDBOX_WEBHOOK_SECRET=<secret>` puis créer un
dépôt depuis l'application joueur et ouvrir le lien `paymentUrl` (ou simuler
depuis Gestion WinnerLife / `POST /api/admin/payments/intents/:id/simulate`).
Retirer ensuite ces deux variables.

Pour encaisser en réel, il faut obtenir les **comptes marchands** et
identifiants API officiels auprès d'Orange Money Guinée et de MTN MoMo (les
frais opérateurs sur les transactions restent dus à l'opérateur ; il n'y a en
revanche plus de commission d'agrégateur tiers ni d'abonnement Render dédié).
Sans ces identifiants, l'agrégateur reste en mode direct incomplet et bascule
en flux manuel.

### Dossier KYC

`POST /api/kyc` attend un JSON (limite 6 Mo) :

```json
{
  "fullName": "Aïssatou Diallo",
  "dateOfBirth": "1995-04-12",
  "idType": "national_id",
  "idNumber": "CNI-4455667",
  "documentMimeType": "image/jpeg",
  "documentBase64": "/9j/4AAQSkZJRg…"
}
```

Formats acceptés : `image/jpeg`, `image/png`, `image/webp`,
`application/pdf`, 4 Mo maximum. La signature binaire du fichier est vérifiée ;
un fichier renommé est refusé. Le statut est `not_submitted`, `pending`,
`verified` ou `rejected`. Un nouveau dossier n'est accepté qu'après un refus.

Les mêmes routes existent aussi à la racine (`/wallet/...`) pour les
anciennes versions de l'application.

## Événements temps réel

Authentification : `io(url, { auth: { token } })`. Le jeton fait foi ; le
`userId` éventuellement présent dans les charges utiles est ignoré.

| Événement | Sens | Contenu |
| --- | --- | --- |
| `game_create` | client → serveur | `{ gameType?, opponentId?, perMoveMs? }` → ack |
| `game_join` | client → serveur | `{ gameId }` → ack (alias : `join_game`) |
| `game_sync` | client → serveur | `{ gameId }` → renvoie `game_state` |
| `game_move` | client → serveur | `{ gameId, move: { from, to, promotion? } }` (échecs) → ack (alias : `player_move`) |
| `game_resign` | client → serveur | `{ gameId }` → ack |
| `game_draw` | client → serveur | `{ gameId, action: "offer" \| "accept" \| "decline" }` → ack |
| `game_rematch` | client → serveur | `{ gameId }` → ack (état de la nouvelle partie) |
| `game_leave` | client → serveur | `{ gameId }` → ack (partie en attente uniquement) |
| `game_state` | serveur → room | état complet, décidé par le serveur (coups en SAN, nulle en attente) |
| `move_played` | serveur → room | `{ gameId, side, move, moveCount }` |
| `draw_offer` / `draw_declined` | serveur → room | `{ gameId, by, side }` |
| `rematch_created` | serveur → room | `{ gameId, rematchGameId }` |
| `game_over` | serveur → room | `{ gameId, result }` |
| `game_error` | serveur → client | `{ code, message }` (coup refusé, tour, jeton…) |
| `aviator_subscribe` | client → serveur | `{}` → ack ; entre dans la salle `aviator` et renvoie aussitôt `aviator_state` |
| `aviator_unsubscribe` | client → serveur | `{}` → ack ; quitte la salle `aviator` |
| `aviator_state` | serveur → salle | `{ phase, roundId, serverTime, waitingEndsAt, flightStartedAt, growthPerSecond, multiplier?, crashMultiplier?, crashAt?, seedHash, seed?, history, bets, playersCount, totalStakedGNF, myBet?, balanceGNF? }` |
| `aviator_error` | serveur → client | `{ code, message }` (abonnement refusé, erreur interne) |

Toutes les réponses d'ack ont la forme `{ success, game?, code?, message? }`.

L'abonnement `aviator_subscribe` est ouvert sans jeton (données publiques
uniquement). Si la poignée de main porte un jeton valide, chaque
`aviator_state` personnel inclut `myBet` et `balanceGNF` ; le `userId` du
payload n'est jamais utilisé.

