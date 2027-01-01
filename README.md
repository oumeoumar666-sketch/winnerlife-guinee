# WinnerLife Guinée

Application Flutter de jeux multijoueur et de tournois en francs guinéens
(GNF), avec un backend Node/Express + PostgreSQL. Elle cible Android, le web
(PC et iPhone via le navigateur) et iOS (application native iPhone).

## Fonctionnalités

- disponible sur Android, sur PC dans le navigateur, et sur iPhone (application
  iOS ou site web ajouté à l'écran d'accueil) ;
- connexion ou inscription par e-mail avec code à 6 chiffres (la connexion SMS
  reste présente mais est momentanément suspendue) ;
- session conservée entre deux lancements de l'application ;
- profil réel enrichi : statut KYC, copie des coordonnées, activité football
  (paris gagnés/perdus, mises et bilan) et accès rapide au portefeuille ; solde
  du portefeuille, dépôt Mobile Money par code USSD ouvert depuis
  l'application, puis saisie de l'identifiant de transaction ;
- retrait Mobile Money ;
- historique des transactions ;
- vérification d'identité (KYC) : photo de la pièce envoyée au serveur,
  numéro Mobile Money pour les dépôts/retraits, contrôle par un opérateur,
  retraits bloqués tant que le dossier n'est pas validé (en production) ;
- journal d'audit administrateur : confirmations de paiement, décisions KYC,
  consultations de pièces, blocages et opérations de tournoi horodatés avec
  l'opérateur déclaré et le résultat ;
- historique des parties terminées, statistiques personnelles et classement
  général ;
- tournois d'échecs, de roulette et de machines à sous listés dans
  **Espace jeux → Tournois** et depuis l'accueil : la création, la modification,
  la clôture et l'annulation sont réservées à l'administrateur dans Gestion
  WinnerLife (`POST /api/admin/tournaments`, en-tête `x-admin-token`). Le joueur
  consulte le détail et s'inscrit ; les frais en GNF sont débités une seule
  fois par le serveur (vérification du solde, de la place et clé
  d'idempotence), avec écriture `entry_fee` dans le journal `transactions` ;
- partie d'échecs en ligne arbitrée côté serveur (Socket.IO) : coups, roque,
  prise en passant, promotion, échec et mat et nulles validés par le serveur ;
- casino en GNF : roulette européenne, machine à sous à trois rouleaux,
  Aviator (crash), Mines, Plinko, Roue de la fortune, Penalty Kick, **Ligue
  virtuelle WinnerLife** (4 matchs simulés toutes les 3 minutes), **Loto /
  Tombola** (deux tirages par jour vérifiables) et **Jackpot progressif**
  commun, tirages et paiements calculés côté serveur ;
- **Défis 1v1 sur échecs** : les deux joueurs engagent la même mise (100 à
  500 000 GNF), le serveur séquestre les mises et verse la cagnotte au vainqueur
  (moins 5 % de commission par défaut), nulle remboursée, expiration à 24 h ;
- **Concours de pronostics football** : l'administrateur compose un concours de
  1 à 20 matchs, les joueurs pronostiquent le 1/X/2 avant la clôture (3 points
  par pronostic exact), le serveur répartit la dotation selon le classement et
  ne publie le classement qu'une fois le concours réglé ;
- Aviator en temps réel (Socket.IO) : manche, multiplicateur et paris des
  joueurs diffusés en direct, encaissement automatique personnalisé, mise
  automatique à chaque manche et historique des crashs, avec secours HTTP ;
- paris sportifs multi-sports en GNF : **25 compétitions** (21 football,
  2 basketball, 2 football américain) suivies par l'IA ESPN ou saisies par
  l'administration, logos officiels des équipes sur les cartes, la fiche du
  match, les paris et les combinés, marchés 1X2, double chance, plus/moins,
  handicap et match nul remboursé selon le sport, paris simples et
  **combinés de 2 à 8 matchs** (une seule mise, cote produit plafonnée à
  1000,00), cotes figées et gains réglés côté serveur, mise débitée à la
  validation et remboursée si le match est annulé ;
- onglet Compétition en trois sections (Football 21, Basketball 2, Football
  américain 2) : toucher une compétition ouvre ses matchs ; les compétitions
  d'échecs se jouent dans le jeu Échecs ; aucun espace administrateur dans
  l'application joueur, la gestion reste dans le client séparé
  `StudioProjects/gestion` ;
- interface bleu et blanc : fond clair bleuté, surfaces blanches et accents
  bleus, treize univers illustrés (roulette, échecs, Aviator, machine à sous,
  Mines, Plinko, Roue de la fortune, Penalty Kick, Ligue WinnerLife, Loto /
  Tombola, Jackpot progressif, Défis 1v1 et Concours de pronostics) dont six
  cartes utilisent les visuels fournis dans `assets/games/` (Jackpot, Mines,
  Ligue virtuelle, Plinko, Roue, Penalty) ; l'accueil lit
  `/api/settings/public` et s'adapte aux décisions de Gestion WinnerLife :
  écran de maintenance avec message et bouton « Réessayer », bandeau
  d'annonce, jeux désactivés masqués (y compris les raccourcis et bandeaux
  associés, avec un état vide si aucun jeu n'est disponible).
- preuve sociale réelle : l'accueil visiteur, la connexion et l'accueil joueur
  lisent `/api/stats/public` (joueurs inscrits, paris, gains versés et derniers
  gains abrégés prénom + initiale). Aucun chiffre ni témoignage n'est inventé :
  chaque bloc disparaît quand les compteurs réels sont à zéro ou si l'API ne
  répond pas. Gestion peut couper la communauté (`communityEnabled`) et les
  derniers gains (`recentWinnersEnabled`) : l'application masque alors les
  blocs correspondants, en plus du filtrage serveur.
- publicités : Gestion diffuse des publicités (image optionnelle + texte).
  L'application lit `GET /api/ads` et affiche une bannière compacte sur
  l'accueil visiteur et l'accueil joueur, avec défilement horizontal s'il y en
  a plusieurs. Rien n'est affiché si la liste est vide ou si l'API échoue ;
  une image absente ou en erreur laisse la publicité en texte seul. Les images
  sont toujours servies par le backend (`/ads/<id>/image`), jamais depuis une
  URL externe.

## Structure de l'application

```
lib/
├── main.dart                  # point d'entrée + thème
├── app_router.dart            # table de navigation
├── app_scroll_behavior.dart   # défilement souris/tactile (PC)
├── routes.dart                # noms de routes et arguments typés
├── api_service.dart           # client HTTP + session
├── models/public_app_config.dart  # réglages publics (maintenance, annonce, jeux, preuve sociale)
├── models/public_stats.dart       # statistiques publiques réelles (preuve sociale)
├── models/ad.dart                 # publicités actives (image relative + texte)
├── socket_service.dart        # client temps réel
├── services/
│   ├── session_service.dart   # persistance locale de la session
│   └── server_settings.dart   # adresse du backend modifiable à l'exécution
├── screens/
│   ├── auth_screen.dart
│   ├── kyc_screen.dart
│   ├── main_navigation_screen.dart
│   ├── home_screen.dart
│   ├── competition_screen.dart
│   ├── tournaments_screen.dart        # liste joueur des tournois (tous jeux)
│   ├── tournament_detail_screen.dart
│   ├── game_history_screen.dart
│   ├── leaderboard_screen.dart
│   ├── games_screen.dart
│   ├── game_room_screen.dart
│   ├── embedded_game_screen.dart      # jeu HTML5/WebGL embarqué (WebView / iframe)
│   ├── embedded_game_view*.dart       # vue par plateforme (io / web / stub)
│   ├── wallet_screen.dart
│   ├── profile_screen.dart
│   └── settings_screen.dart
├── game/                      # moteurs et plateaux (échecs en ligne)
├── casino/                    # roulette, slots, Aviator, Mines, Plinko, Roue, Penalty, Ligue, Loto, Jackpot
├── challenges/                # défis 1v1 P2P sur échecs (mise, acceptation, partie)
├── pronostics/                # concours de pronostics football (liste, bulletin 1/X/2, classement)
├── football/                  # paris sportifs : liste, fiche match, modèles
├── theme/app_theme.dart       # palette bleu et blanc et thème Material 3
├── widgets/                   # cartes d'univers, preuve sociale, bannière publicitaire, dialogues
├── assets/games/              # six visuels fournis (jackpot, mines, virtual, plinko, wheel, penalty)
└── utils/formatters.dart      # montants, dates et libellés
```

## PC et iPhone (web et iOS)

### Version web (PC et iPhone via navigateur)

- `build-web-local.bat` : build de test pointant vers le backend local
  (`http://<IP LAN>:3000`), copié dans `backend\public`. Démarrer
  `scripts\start-backend-local.bat`, puis ouvrir `http://<IP LAN>:3000` sur le
  PC ou l'iPhone (même Wi-Fi, port 3000 autorisé).
- `build-web.bat` : build de production (backend Render par défaut), copié
  dans `backend\public`. Une fois le backend redéployé, le site est servi à la
  racine : `https://winnerlife-guin-e-2.onrender.com/`.
- Sur iPhone, Safari propose **Partager → Sur l'écran d'accueil** pour installer
  le site comme une application (icône, plein écran).
- Hébergement séparé (Firebase Hosting, Netlify, Render Static…) : déployer
  `build\web` et renseigner `CORS_ORIGINS` sur le backend avec les domaines du
  site (vide = toutes les origines).
- Référencement et pages légales : `web/index.html` (description, Open Graph,
  `og-image.png` et texte lisible sans JavaScript), `web/robots.txt`,
  `web/sitemap.xml`, `web/legal.css` et les quatre pages statiques
  (`mentions-legales.html`, `conditions-utilisation.html`,
  `politique-confidentialite.html`, `jeu-responsable.html`). Les mêmes textes
  sont consultables dans l'application (pied de page de la page démo avant
  connexion, et **Paramètres → Informations légales**).
- Sur PC, la mise en page reste centrée (640 px de large) sur les grands
  écrans, la souris fait défiler les listes, et les jeux HTML5/WebGL (GDevelop)
  s'affichent dans une iframe avec repli « ouvrir dans un onglet ».

### Application iPhone (iOS)

La compilation iOS exige un Mac avec Xcode (impossible depuis Windows) :

1. Sur le Mac : `flutter pub get`, puis ouvrir `ios/Runner.xcworkspace` dans
   Xcode (ou `flutter run -d ios`).
2. Dans Xcode, cible **Runner → Signing & Capabilities** : choisir son équipe
   (compte Apple Developer) et vérifier l'identifiant `gn.winnerlife.app`
   (identique à l'`applicationId` Android).
3. Brancher l'iPhone (ou choisir un simulateur) et lancer. Pour TestFlight ou
   l'App Store : **Product → Archive**, puis distribuer depuis Organizer.
4. `Info.plist` contient déjà l'autorisation photo (KYC), le nom WinnerLife,
   `ITSAppUsesNonExemptEncryption = false` et `NSAllowsLocalNetworking` pour un
   backend de test en HTTP local.

Détails et dépannage : `DEPLOIEMENT.md` (sections 4 et 5).

## Lancer le projet

```bash
flutter pub get
flutter run
```

Le backend se trouve dans `backend/`. Pour un essai **avec une base
PostgreSQL persistante** (comptes et soldes conservés entre deux démarrages) :

```powershell
scripts\setup-postgres-local.bat   # une seule fois : installe PostgreSQL
scripts\start-backend-local.bat    # démarre PostgreSQL puis le backend
```

Pour lancer uniquement les tests, ou travailler en mémoire :

```bash
cd backend
npm install
npm test         # tests du serveur (ou node --test sous PowerShell)
npm start        # sans DATABASE_URL : stockage mémoire, perdu au redémarrage
```

## Déploiement du backend

Le fichier `render.yaml` décrit trois services Render : le backend + site web
(`backend/`), le service IA (`ai/`) et le service de paiements (`payments/`).
La procédure complète (dépôt GitHub propre, variables Render et vérifications)
est dans `DEPLOIEMENT-GITHUB-RENDER.md`. Après déploiement, l'API doit répondre
en JSON :

```powershell
curl.exe -sS https://<service>.onrender.com/api/health
# → {"success":true,"storage":"PostgresStore",...}
```

Si cette commande renvoie une page HTML `Cannot GET /api/health`, le service
déployé n'exécute **pas** le backend de ce dépôt (mauvaise racine, ancien
déploiement ou service différent). L'application affichera alors
« Le serveur de jeu est introuvable (404) ». Il faut redéployer `backend/`
avec la commande de démarrage `npm start`.

Pour tester l'application contre le serveur local (téléphone et PC sur le
même Wi-Fi), démarrer PostgreSQL et le backend :

```powershell
scripts\setup-postgres-local.bat   # une seule fois
scripts\start-backend-local.bat    # PostgreSQL + Node sur le port 3000
# autoriser le port 3000 sur le réseau privé (une seule fois) :
# double-cliquer sur scripts\allow-backend-firewall.bat et accepter l'élévation
# (ou exécuter la commande ci-dessous dans PowerShell administrateur)
New-NetFirewallRule -DisplayName "WinnerLife 3000" -Direction Inbound `
  -Protocol TCP -LocalPort 3000 -Action Allow -Profile Private
```

Compiler l'APK local avec l'adresse LAN du PC :

```powershell
build-apk-local.bat
```

Le script détecte l'adresse IPv4 active, compile l'API et Socket.IO vers
`http://<adresse>:3000`, puis copie l'APK sur le Bureau
(`Winnerlife.1.7.apk`). Si le réseau change, l'adresse se corrige
aussi dans l'application : bouton **Serveur** sur l'écran de connexion, ou
**Paramètres → Serveur API** une fois connecté. Le réglage est conservé sur
le téléphone ; inutile de recompiler. Changer de serveur déconnecte le joueur
(le jeton appartient à l'ancien serveur).

**Connexion par téléphone (Sakitoo SMS).** L'écran de connexion et
d'inscription (`lib/screens/auth_screen.dart`) propose d'abord le numéro de
téléphone : le backend envoie un code SMS via Sakitoo puis vérifie le code
auprès de Sakitoo. Un numéro inconnu crée automatiquement le compte. La clé API
(`SAKITOO_API_KEY`, `sk_live_…` ou `sk_test_…`) reste exclusivement dans les
variables du backend (Render ou `backend/.env`), jamais dans l'application ni
dans le build web. Sans clé (`SAKITOO_API_KEY` vide ou
`SAKITOO_LOGIN_ENABLED=0`), la connexion par téléphone est désactivée
(`503 sms_unavailable`) et Firebase / e-mail reste le repli. Depuis le profil,
le joueur peut ensuite lier son e-mail et son téléphone à son compte ; le code
de liaison e-mail part via Brevo, Resend ou un relais HTTP (`EMAIL_PROVIDER`,
`EMAIL_FROM`, `BREVO_API_KEY` ou `RESEND_API_KEY`), sans fournisseur la liaison
répond `503 email_unavailable`.

**Firebase Authentication (repli e-mail).** Le projet Firebase
`winnerlife-app` est configuré et la connexion e-mail / mot de passe reste
disponible sur l'écran de connexion (`lib/screens/auth_screen.dart`). Le
backend vérifie lui-même les jetons (`POST /api/auth/firebase`) : signature
RS256, projet, expiration et adresse vérifiée. Le client Flutter
(`lib/services/firebase_auth_client.dart`) gère connexion, inscription,
vérification d'adresse et mot de passe oublié. Le guide détaillé se trouve
dans `FIREBASE.md`.

Sans `--dart-define`, l'application utiliserait le service Render par défaut
(actuellement indisponible).

Pour faire jouer des personnes situées sur des réseaux différents, voir
`GUIDE-JEU-A-DISTANCE.md` : tunnel Cloudflare pour un test immédiat, Render ou
VPS pour une adresse publique stable.

## Tests Flutter

```bash
flutter analyze
flutter test
```

## Parties en ligne (échecs)

Le salon liste les parties d'échecs en attente
(`GET /api/games/open?gameType=chess`). Le créateur choisit la cadence (temps
par coup : 30 s, 1, 3, 5 ou 10 min) et joue les blancs ; son adversaire
rejoint par code ou depuis le salon. Chaque coup est envoyé au serveur, qui
vérifie le tour, la légalité et l'horloge :

- échecs : `{ "move": { "from": 12, "to": 28, "promotion": "Q" } }`
  (`promotion` facultative).

Le plateau d'échecs ne contient aucune règle : il affiche les cases et les
coups légaux renvoyés par le serveur. Le roque, la prise en passant, la
promotion, l'échec et mat et les nulles sont arbitrés côté Node
(`backend/src/chess.js`).

Confort de jeu :

- chronomètre du joueur au trait sur sa barre, liste des coups en notation
  algébrique (SAN), pièces capturées et avantage matériel ;
- proposition de nulle (l'adversaire accepte ou refuse ; jouer un coup vaut
  refus implicite) et revanche en un clic avec inversion des couleurs ;
- annulation possible tant qu'aucun adversaire n'a rejoint la partie.

## Casino

Les écrans de casino utilisent les routes suivantes, toutes protégées par le
jeton de session :

| Jeu | Route | Corps |
| --- | --- | --- |
| Roulette européenne | `POST /api/casino/roulette/bet` | `{ bets: [{ betType, betValue?, amountGNF }, …] }` (ou un pari unique `{ betType, betValue?, amountGNF }`) |
| Machine à sous | `POST /api/casino/slots/spin` | `{ amountGNF }` |
| Aviator — état | `GET /api/casino/aviator/state` | — |
| Aviator — mise | `POST /api/casino/aviator/bet` | `{ amountGNF, autoCashout? }` |
| Aviator — encaissement | `POST /api/casino/aviator/cashout` | — |
| Plinko | `POST /api/casino/plinko/drop` | `{ amountGNF, risk? }` (`low`, `medium` par défaut, ou `high`) |
| Roue de la fortune | `POST /api/casino/wheel/spin` | `{ amountGNF }` |
| Penalty Kick | `POST /api/casino/penalty/kick` | `{ amountGNF, zone }` (`leftLow`, `centerLow`, `rightLow`, `leftHigh`, `centerHigh`, `rightHigh`) |
| Mines — manche active | `GET /api/casino/mines/active` | — |
| Mines — nouvelle manche | `POST /api/casino/mines/start` | `{ amountGNF, mines? }` (1 à 24 mines, 3 par défaut) |
| Mines — révéler une case | `POST /api/casino/mines/reveal` | `{ roundId, cell }` (case 0 à 24) |
| Mines — encaisser | `POST /api/casino/mines/cashout` | `{ roundId }` |
| Ligue WinnerLife — état | `GET /api/casino/virtual/state` | — (configuration, journée, classement, paris et solde) |
| Ligue WinnerLife — pari | `POST /api/casino/virtual/bet` | `{ roundId, matchId, selection, amountGNF }` (`home`, `draw`, `away`) |
| Loto — état public | `GET /api/casino/loto/state` | — (configuration, prochain tirage, derniers résultats) |
| Loto — acheter un ticket | `POST /api/casino/loto/tickets` | `{ numbers, amountGNF }` (5 numéros distincts de 1 à 36, 100 à 500 GNF) |
| Loto — mes tickets | `GET /api/casino/loto/tickets/mine` | — |
| Loto — vérifier un tirage | `GET /api/casino/loto/draws/:id/verify` | — (409 `draw_not_drawn` si le tirage n'a pas eu lieu) |
| Jackpot progressif | `GET /api/casino/jackpot` | — (cagnotte, règles, jeux éligibles, derniers gagnants abrégés) |

`GET /api/casino/config` expose les bornes de mise et les tables de gains
(`mines`, `plinko`, `wheel`, `penalty`) ainsi que les règles publiques du
`jackpot`, de la `virtual` et du `loto`. `GET /api/casino/loto/state` et
`GET /api/casino/jackpot` restent publics même en maintenance.

L'écran **Roulette** reproduit une table européenne complète façon casino en
ligne : roue animée avec bille, tapis 0–36, chances simples (Rouge, Noir, Pair,
Impair, 1-18, 19-36), douzaines et colonnes, jetons de 100 à 25 000 GNF et
historique des derniers tirages. Le joueur pose ses jetons sur autant de cases
qu'il le souhaite (un appui long retire une case) puis lance la roue : le
serveur effectue un seul tirage et règle tous les paris du tour dans un même
mouvement de portefeuille. Un numéro plein paie ×36, une douzaine ou une
colonne ×3, les chances simples ×2 ; le 0 (vert) fait perdre les paris
extérieurs. La mise totale d'un tour est plafonnée à 500 000 GNF.

**Mines** se joue sur une grille de 25 cases : le joueur choisit le nombre de
mines (1 à 24, 3 par défaut) puis révèle les cases une à une. Chaque case sûre
augmente le multiplicateur (environ 97 % de retour), que le joueur peut
encaisser à tout moment ; toucher une mine perd la manche. La manche est
persistée côté serveur (`GET /api/casino/mines/active` la restitue à la
reconnexion) ; révéler et encaisser restent possibles même si l'administration
coupe Mines, pour qu'une manche déjà payée puisse toujours être soldée.

**Plinko** lâche une bille sur 12 rangées (13 cases) : le serveur tire le
chemin complet (gauche/droite à chaque rangée), l'application ne fait
qu'animer la chute. Trois tables de multiplicateurs — faible, moyenne
(par défaut) et élevée — visent environ 97 % de retour.

**Roue de la fortune** compte 24 segments (11 ×0, 6 ×1,1, 3 ×1,5, 2 ×2,
1 ×3 et 1 ×5, soit environ 96,25 % de retour) ; le serveur tire l'index du
segment et l'application fait tourner la roue jusqu'à cette position.

**Penalty Kick** oppose le tir du joueur à la plongée du gardien sur 6 zones
(bas gauche, bas centre, bas droit, haut gauche, haut centre, haut droit) :
le gardien plonge selon des poids serveur (20, 24, 20, 12, 12, 12) et le
multiplicateur de la zone tirée (1,09 à 1,26) n'est versé que si le gardien
n'est pas sur la même zone (environ 96 % de retour).

**Ligue WinnerLife** est une ligue de football virtuelle à 8 équipes : chaque
journée dure 3 minutes (2 minutes de paris ouverts, 1 minute de match en
direct) et compte 4 matchs. Le serveur génère les appariements, les cotes
fixes en millièmes (force des équipes + avantage du terrain, marge d'environ
8 %) et le scénario des buts, révélé minute par minute pendant le direct. Un
pari porte sur l'issue finale d'un match (`home`, `draw`, `away`) et n'est
accepté que pendant la phase ouverte ; le classement cumule les 30 dernières
journées terminées.

**Loto / Tombola** propose deux tirages par jour (12:00 et 20:00 UTC) sur une
grille de 5 numéros parmi 36 ; un ticket coûte de 100 à 500 GNF et rejoint le
prochain tirage. Le serveur publie l'empreinte SHA-256 d'une graine de
32 octets avant le tirage, puis révèle la graine et les numéros après : chacun
peut vérifier que les numéros découlent bien de l'empreinte. Les ventes sont
réparties en pari mutuel : 50 % reversés aux gagnants (5/5 : 60 %, 4/5 : 25 %,
3/5 : 15 %), le reste constituant la cagnotte du tirage suivant (`carry_in`
/ `carry_out`).

**Jackpot progressif** : 4 % de chaque mise éligible (roulette, machine à
sous, Plinko, Roue de la fortune, Penalty Kick, Mines, Aviator, Ligue
WinnerLife — le Loto en est exclu) alimentent une cagnotte commune dotée d'un
capital de départ de 10 000 GNF. À chaque mise éligible, le serveur effectue
un tirage cryptographique (1 chance sur 2 000 par mise en production) ; le
gagnant reçoit la totalité de la cagnotte dans la même transaction que sa mise
et la cagnotte repart du capital de départ. L'écran Jackpot affiche le montant,
les règles, les jeux éligibles et les derniers gagnants avec des noms abrégés ;
un journal `transactions` de type `jackpot` trace chaque gain.

Règles communes :

- mise minimale 100 GNF, maximale 500 000 GNF ; gain maximal 100 000 000 GNF ;
- en-tête `Idempotency-Key` obligatoire : rejouer la même requête renvoie le
  résultat initial sans débiter une seconde fois ;
- le tirage, le point de crash et le paiement sont décidés par le serveur
  (`backend/src/casino.js`, `backend/src/aviator.js`) ;
  l'application ne fait qu'animer le résultat ;
- Aviator publie l'empreinte SHA-256 de la graine avant le vol, révèle la
  graine après le crash et rembourse les mises encore en attente si le serveur
  redémarre ;
- un seul mouvement de portefeuille `casino_bet` par tour de roulette (tous
  les paris réglés ensemble) ou par pari, débit et crédit compris, dans une
  transaction atomique (mémoire ou PostgreSQL) ;
- la roulette est européenne (un seul zéro), la machine à sous a un RTP
  théorique d'environ 96,7 %, Aviator une marge maison de 3 %, Mines et Plinko
  un retour d'environ 97 %, la Roue de la fortune d'environ 96,25 %, Penalty
  Kick d'environ 96 %, le Loto reverse 50 % des ventes en prix et le Jackpot
  progressif est financé par 4 % des mises éligibles (sans surcoût pour le
  joueur) ;
- le gain du Jackpot est crédité en plus du règlement du pari, dans la même
  transaction atomique, et ne peut jamais être crédité deux fois pour une même
  clé d'idempotence (`jackpot_wins`).

### Aviator en temps réel

L'écran Aviator s'abonne à la salle Socket.IO `aviator` (`aviator_subscribe`)
et reçoit `aviator_state` à chaque transition (attente, décollage, crash,
nouvelle manche), à chaque pari et à chaque encaissement — jamais à chaque
tick. Le serveur décide de tout :

- le point de crash et l'heure de décollage sont fixés par le serveur, le
  client ne fait qu'interpoler le multiplicateur entre deux états ;
- l'encaissement automatique est exécuté côté serveur dès que la cible saisie
  (entre 1,01× et 10 000×) est atteinte, y compris au tick de crash ; un
  encaissement manuel arrivé au moment du crash est refusé ;
- l'état personnalisé ajoute `myBet` et `balanceGNF` au joueur dont le jeton
  est valide ; les autres ne voient que les données publiques (manche, paris
  sans identité de compte, historique, graine et empreinte) ;
- la mise automatique par manche est une commodité de l'interface : elle
  déclenche un pari normal à l'ouverture de chaque manche, avec la même clé
  d'idempotence et le même débit serveur ;
- si Socket.IO est indisponible, l'écran retombe sur le polling
  `GET /api/casino/aviator/state` (badge « SECOURS »).

## Paris sportifs (football)

L'écran Jeux propose une section **Paris sportifs** avec une carte
**Football** (`/games/football`), et l'accueil un raccourci **Football**. L'onglet
**Compétition** liste les **25 compétitions** de paris sportifs en trois
sections : **Football** (21 : Premier League, Ligue 1, Bundesliga, LaLiga,
Serie A, Ligue des champions, Ligue Europa, Ligue Conférence, Championship,
FA Cup, Serie B, LaLiga 2, Ligue 2, Eredivisie, Primeira Liga, Süper Lig,
Belgian Pro League, Scottish Premiership, Liga MX, Saudi Pro League et CAF
Champions League), **Basketball** (NBA, NCAA Men’s Basketball) et **Football
américain** (NFL, NCAA Football) ; toucher une compétition ouvre ses matchs
avec le filtre de sport correspondant. Les compétitions d'échecs se trouvent
dans le jeu **Échecs** (salon de partie), pas dans l'onglet Compétition. Les
logos officiels des clubs et équipes fournis par ESPN apparaissent sur les
cartes de match, la fiche, les paris et le combiné (repli neutre sans logo).
Chaque compétition affiche aussi son **emblème officiel** embarqué dans
l'application (`assets/competitions/`, source ESPN) : dans l'onglet
Compétition, le bandeau de filtre, les cartes de match, la fiche match,
l'accueil et la page démo, avec repli sur le code court (ENG, UCL, NBA…) si
l'image manque.

La liste des matchs se filtre par statut (à venir, en direct, ouverts,
clôturés, réglés, annulés), la fiche d'un match affiche les marchés activés
par l'administration et un onglet **Mes paris** suit les paris du joueur
(en attente, gagné, perdu, remboursé). Un match **en direct** (`status =
live`) affiche son score courant et sa minute dans la liste et dans la fiche,
avec la mention « Paris fermés » : les marchés ne sont plus misables au coup
d'envoi, mais les paris déjà engagés restent en attente jusqu'au règlement.
Le score final (`score`) remplace ensuite le score courant une fois le match
réglé.

**Paris combinés** : dans la fiche d'un match, après avoir choisi une cote, le
bouton **Ajouter au combiné** range la sélection dans un panier partagé avec la
liste des matchs (une seule sélection par match — ajouter une autre cote du
même match remplace la précédente —, 8 sélections maximum). Un bandeau
**Combiné : N sélections** apparaît sur la liste et sur la fiche ; il ouvre la
feuille **Mon combiné** (`lib/football/football_combo_sheet.dart`) qui
récapitule les sélections (match, marché, libellé, cote, retrait), affiche la
cote combinée estimée et le gain potentiel, propose le sélecteur de mise
(100 à 500 000 GNF) et valide le combiné en une seule requête idempotente.
L'onglet **Mes paris** détaille chaque combiné : libellé, mise, cote combinée,
statut et, pour chaque jambe, le match, la sélection figée, la cote, le score
final et le statut (`En attente`, `Gagné`, `Perdu`, `Annulé`).

| Route | Accès | Rôle |
| --- | --- | --- |
| `GET /api/football/config` | public | Bornes de mise, marchés, sélections acceptés et limites des combinés (`comboMinLegs`, `comboMaxLegs`, `maxComboOdds`). |
| `GET /api/football/matches?status=upcoming&limit=50` | public | Matchs (`upcoming` = open/closed, `open`, `closed`, `live`, `settled`, `cancelled`, `all`). `settled` ne renvoie que les matchs réglés depuis moins de 24 h (les plus anciens sortent automatiquement de « Terminés »). Chaque match expose `live`, `source`, `externalId`, `aiManaged`. |
| `GET /api/football/matches/:id` | public | Fiche d'un match : cotes, statut, score final et score en direct éventuels, issue. |
| `POST /api/football/bets` | joueur | Engage une mise simple (en-tête `Idempotency-Key` obligatoire). |
| `POST /api/football/combos` | joueur | Engage un pari combiné : `{ selections: [{ matchId, market, selection }], amountGNF }` + `Idempotency-Key` obligatoire. |
| `GET /api/football/bets/mine` | joueur | Paris du joueur (simples et combinés, avec `legs` pour les combinés) et solde à jour. |

Marchés disponibles, activables séparément par match :

- **Résultat 1X2** (`matchResult`) : `home`, `draw`, `away` ;
- **Double chance** (`doubleChance`) : `homeOrDraw`, `homeOrAway`,
  `drawOrAway` ;
- **Total de buts** (`totals`) : `over` ou `under`, sur une ligne en demi-buts
  (0,5 à 9,5 ; 2,5 par défaut).

Règles appliquées par le serveur (`backend/src/football.js`,
`backend/src/store.js`) :

- un match suit `open` → `closed` → `live` → `settled`, ou passe `cancelled`
  (y compris depuis `live`) ; un pari n'est accepté que si le match est `open`
  et avant le coup d'envoi (un match `live` refuse la mise `betting_closed`) ;
- un match `settled` reste affiché dans l'onglet **Terminés** pendant 24 h
  après son règlement, puis en sort automatiquement ; il n'est pas effacé
  (fiche du match, historique **Mes paris** et liste administrateur conservés) ;
- la mise (100 à 500 000 GNF) est débitée immédiatement
  (`transactions.kind = 'football_bet'`) ; rejouer la même requête avec la
  même clé d'idempotence renvoie le pari initial sans second débit ;
- les cotes (1,01 à 100,00) et la ligne de buts sont figées sur chaque pari à
  la validation ; la cote est décimale, le gain total vaut
  `Math.round(mise × cote)` et comprend la mise ;
- au règlement, les paris gagnants sont crédités (`<pari>:payout`) et les
  autres marqués perdus ; un règlement rejoué avec le même score est idempotent,
  un score différent est refusé (409) ;
- l'annulation d'un match rembourse les mises encore en attente
  (`<pari>:refund`) ; rejouer l'annulation est idempotent ;
- **combinés** : 2 à 8 sélections (`comboMinLegs`, `comboMaxLegs`) sur des
  matchs différents (doublon → `combo_duplicate_match`), marchés `matchResult`,
  `doubleChance` ou `totals`. La cote combinée est le produit exact des cotes
  en millièmes arrondi une seule fois au millième (`Math.round`), plafonné à
  1000,00 (`combo_odds_too_high`). La mise unique est débitée une fois
  (`transactions.kind = 'football_bet'`, libellé `Combiné N sélections`) et
  l'idempotence porte sur la clé du joueur. Le combiné est gagné seulement si
  toutes ses jambes gagnent ; il est perdu dès qu'une jambe perd, même si
  d'autres restent en attente. Une jambe sur un match annulé devient `void`
  (cote 1,00) et la cote du combiné est recalculée sur les jambes actives ; si
  toutes les jambes sont annulées, le combiné passe `refunded` (cote 1,00,
  `netGNF = 0`) et la mise est remboursée. Un combiné encore en attente n'est
  remboursé par l'annulation d'un match que si cette annulation vide toutes
  ses jambes.

**Alimentation manuelle et IA autonome** : l'administration peut toujours
créer les matchs, saisir les cotes, clôturer, régler le score ou annuler via
les routes `/api/admin/football/matches...` (en-tête `x-admin-token`, et
`x-admin-actor` pour le journal d'audit). Ces routes ne sont pas exposées dans
l'application joueur : la gestion se fait depuis le client d'administration
`StudioProjects/gestion`. Un **service IA Python séparé** (`ai/`, FastAPI)
lit les matchs réels sur l'API publique ESPN (sans clé payante), crée les
matchs à venir avec leurs cotes, importe les matchs déjà en direct, pousse
score/minute et règle ou annule les matchs. Il n'écrit que via les routes
admin du backend, qui reste l'autorité sur les cotes, soldes et gains ; il se
pilote dans Gestion WinnerLife (écran **IA autonome** : état, pause/reprise,
scan manuel, dernier cycle, réglages et garde-fous, journal des actions et
événements). Voir `ai/README.md` et `backend/README.md`.

## Défis 1v1 et concours de pronostics

Les deux modes sont accessibles depuis l'accueil et l'écran **Jeux** (cartes
**Défis 1v1** et **Concours de pronostics**), et se pilotent dans Gestion
WinnerLife (réglages des jeux `challenges` et `pronostics`, écrans dédiés).

**Défis 1v1 sur échecs** (`lib/challenges/challenges_screen.dart`) : un joueur
choisit une mise (100 à 500 000 GNF) et un temps par coup (5 s à 10 min, 1 min
par défaut) et crée un défi public ; sa mise est débitée et mise sous séquestre
par le serveur. Le premier adversaire qui accepte voit sa propre mise débitée et
le serveur crée la partie d'échecs (créateur = blancs, adversaire = noirs) ;
l'écran ouvre directement la partie en ligne. Le vainqueur reçoit la cagnotte
(2 × mise) moins la commission (5 % par défaut, plafonnée à 20 %) ; en cas de
nulle, les deux mises sont intégralement remboursées ; un défi non accepté
expire au bout de 24 h et rembourse le créateur. Le créateur peut aussi
annuler son défi tant qu'il est ouvert. Tous les mouvements passent par le
journal `transactions` (`challenge_escrow`, `challenge_payout`,
`challenge_refund`) avec des clés d'idempotence déterministes.

**Concours de pronostics football** (`lib/pronostics/pronostics_screen.dart`,
`pronostic_detail_screen.dart`) : l'administrateur compose un concours de 1 à
20 matchs de football encore ouverts aux paris, avec un titre, une description
facultative, des frais d'entrée (0 à 100 000 GNF) et une dotation (0 à
100 000 000 GNF). Les joueurs pronostiquent le 1/X/2 de chaque match avant la
clôture (inscription débitée en `pronostic_entry`, solde vérifié par le
serveur). Après clôture et règlement de tous les matchs, le serveur calcule
3 points par pronostic exact, départage les ex æquo par le bulletin le plus
ancien puis l'identifiant du joueur, ignore les matchs annulés et répartit la
dotation (100 % pour un joueur, 60/40 pour deux, 50/30/20 pour trois et plus ;
le reste éventuel revient au premier) en `pronostic_prize`. Le classement et
les bulletins des autres joueurs ne sont exposés qu'une fois le concours réglé.
En cas d'annulation, chaque frais d'entrée est remboursé (`pronostic_refund`).

| Route | Accès | Rôle |
| --- | --- | --- |
| `GET /api/challenges/config` | public | Bornes de mise, temps par coup, TTL et commission des défis. |
| `GET /api/challenges` | joueur | Configuration, défis ouverts des autres joueurs, mes défis et solde. |
| `GET /api/challenges/:id` | joueur | Détail d'un défi. |
| `POST /api/challenges` | joueur | Crée un défi : `{ stakeGNF, perMoveMs? }` + `Idempotency-Key` obligatoire. |
| `POST /api/challenges/:id/accept` | joueur | Accepte un défi ouvert : débite la mise, crée la partie et renvoie `gameId` + `Idempotency-Key` obligatoire. |
| `POST /api/challenges/:id/cancel` | joueur (créateur) | Annule un défi encore ouvert et rembourse la mise. |
| `GET /api/pronostics/config` | public | Nombre de matchs, frais maximum, points par exact et barème de répartition. |
| `GET /api/pronostics` | public | Concours publiés (`status`, `limit`) avec frais, dotation et matchs. |
| `GET /api/pronostics/mine` | joueur | Mes bulletins (statut et titre du concours) et solde. |
| `GET /api/pronostics/:id` | public (jeton optionnel) | Détail du concours, mon bulletin et classement (vide avant règlement). |
| `POST /api/pronostics/:id/entries` | joueur | Dépose un bulletin : `{ predictions: { matchId: "home" \| "draw" \| "away" } }` + `Idempotency-Key` obligatoire. |

Les routes d'administration correspondantes sont décrites dans
`backend/README.md` (supervision des défis, création/clôture/règlement/
annulation des concours avec audit `pronostic.*`).

## Vérification d'identité (KYC)

L'application envoie le dossier et la photo de la pièce à `POST /api/kyc`.
Le serveur :

- vérifie la signature réelle du fichier (JPEG, PNG, WebP ou PDF, 4 Mo max) ;
- ne conserve jamais le numéro de pièce en clair (empreinte SHA-256 et
  4 derniers caractères) ;
- garde la pièce hors des réponses destinées au joueur ;
- expose une file d'attente à l'administration :

```bash
curl -H "x-admin-token: $ADMIN_TOKEN" \
  https://winnerlife-guin-e-2.onrender.com/api/admin/kyc?status=pending

curl -X POST -H "x-admin-token: $ADMIN_TOKEN" \
  https://winnerlife-guin-e-2.onrender.com/api/admin/kyc/kyc_xxx/verify
```

En production (`NODE_ENV=production`), les retraits sont refusés avec le code
`kyc_required` tant qu'aucun dossier n'est vérifié. En développement, le
blocage est désactivé par défaut ; forcer avec `KYC_REQUIRED=1`, désactiver
avec `KYC_REQUIRED=0`.

## Application de gestion

`StudioProjects/gestion` est le client Android d'administration. Il ne possède
aucune base locale : il lit et écrit la même API et la même base PostgreSQL que
l'application joueur.

Il couvre le tableau de bord, les dépôts et retraits Mobile Money, les tournois,
la file KYC, les **matchs de football** (création, cotes, clôture, règlement,
annulation, paris des joueurs) et le **journal d'audit**. Chaque action sensible
est enregistrée
côté serveur (`GET /api/admin/audit`) avec l'opérateur déclaré dans l'en-tête
`x-admin-actor`, l'heure, la cible et le résultat. Le nom d'opérateur reste
déclaratif tant que les comptes administrateurs nominatifs ne sont pas en
place ; le jeton `ADMIN_TOKEN` reste la vraie protection.

## Signature et publication Android

1. Créer un keystore d'upload :
   `keytool -genkey -v -keystore winnerlife-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias winnerlife`
2. Copier `android/key.properties.example` vers `android/key.properties` et
   renseigner les mots de passe et le chemin du keystore.
3. Compiler : `flutter build appbundle --release`.

Sans `key.properties`, la compilation release retombe sur la clé de debug pour
ne pas bloquer les tests ; elle n'est pas publiable en l'état. L'icône et
l'écran de lancement utilisent `assets/icon/winnerlife_logo.png` et le violet
de la marque.

## Limites connues

- aucun compte opérateur SMS n'est encore configuré : l'envoi Twilio, Orange
  SMS API et agrégateur HTTP est implémenté, mais une instance publique doit
  fournir `SMS_PROVIDER` et ses identifiants avant d'ouvrir les connexions ;
- l'API marchand Mobile Money n'est pas branchée : le dépôt ouvre le code USSD
  Orange Money, puis l'identifiant de transaction est vérifié et le solde
  crédité par un administrateur ;
- le code secret Mobile Money n'est jamais demandé par l'application. Avant
  d'encaisser de l'argent réel, ouvrez un **compte marchand dédié** : le numéro
  configuré par défaut est un numéro personnel ;
- la pièce KYC est stockée en base64 dans PostgreSQL. Pour un volume important,
  la déplacer vers un stockage objet chiffré et ne garder qu'une référence ;
- la sécurité de base est en place : jeton de session haché et expirant
  (30 jours, révocable à la déconnexion), codes de connexion verrouillés après
  5 échecs, limitation de débit par IP, en-têtes de sécurité HTTP et CSP,
  session stockée dans `flutter_secure_storage` (migration automatique depuis
  `shared_preferences`), HTTP public refusé et sauvegarde Android désactivée.
  Voir `backend/README.md` (« Durcissement sécurité ») pour le détail ;
- l'administration repose sur un jeton `ADMIN_TOKEN` partagé ; le nom
  d'opérateur du journal d'audit est déclaratif. Des comptes nominatifs avec
  rôles et sessions courtes restent à ajouter ;
- les paris sportifs football sont alimentés par l'IA autonome (source
  publique ESPN, sans clé payante, avec garde-fous et mode simulation) ou
  manuellement par l'administration ; ils manipulent de l'argent réel : avant
  une ouverture au public, prévoir un cadre d'exploitation agréé, des limites
  de jeu et des outils de jeu responsable. Le service IA tourne localement
  (`ai/`) et le backend relaie ses routes admin ; pour un déploiement public,
  l'héberger sur le même réseau privé que le backend et vérifier la
  disponibilité d'ESPN ;
- les prix de tournoi ne sont pas encore versés automatiquement.
