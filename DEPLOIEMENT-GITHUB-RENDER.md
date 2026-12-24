# Déploiement GitHub + Render — WinnerLife

Ce guide décrit la mise en ligne du backend Node, du service IA, du service de
paiements et du build web joueur servis depuis `backend/public`.

## 1. État du dépôt distant et stratégie recommandée

Le dépôt GitHub existant `oumeoumar666-sketch/winnerlife-Guin-e` (public,
branche `main`) contient un ancien export à plat :

- le backend est éclaté à la racine (`server.js`, `src/`, `test/`) au lieu du
  dossier `backend/` attendu par `render.yaml` ;
- des paquets `node_modules` sont versionnés à la racine ;
- les bases `ai/data/ai.sqlite3` et `payments/data/payments.sqlite3` sont
  versionnées dans l'historique.

Le projet local, lui, est propre : application Flutter à la racine,
`backend/`, `ai/`, `payments/`, `render.yaml` et `backend/public`.

**Recommandation :** repartir d'un historique Git propre (nouveau commit
initial sans parent) et remplacer `main` sur GitHub, ou créer un nouveau dépôt
dédié. Les nouvelles règles de `.gitignore` excluent secrets, clés, clés
Android, bases SQLite, environnements virtuels, `node_modules` et sauvegardes.

> Les anciennes versions de `ai.sqlite3` / `payments.sqlite3` restent
> accessibles dans l'historique GitHub tant que celui-ci n'est pas remplacé.
> Après remplacement, demander éventuellement à GitHub le nettoyage des
> anciens commits, et vérifier qu'aucun secret n'a été exposé.

## 2. Préparer le dépôt local (déjà fait par l'agent)

```powershell
cd "C:\Users\Oumar Camara\StudioProjects\winnerlife"
git init -b main
git remote add origin https://github.com/oumeoumar666-sketch/winnerlife-Guin-e.git
git add -A
git status --short          # vérifier qu'aucun .env, .sqlite3, .jks n'est listé
git commit -m "WinnerLife : base propre étape 2 (multi-sports, IA ESPN, web)"
```

Avant de committer, reconstruire le web joueur pour que `backend/public` soit à
jour :

```powershell
cmd /c build-web.bat
```

Le build web (`backend/public`, ≈ 41 Mo) est volontairement versionné : sur
Render, le runtime Node ne compile pas Flutter, et le backend sert le site à
la racine.

## 3. Envoyer sur GitHub

### Option A — nouveau dépôt propre (la plus sûre)

1. Créer un dépôt vide sur GitHub (sans README ni `.gitignore`), par exemple
   `winnerlife-platform`.
2. Pousser :

```powershell
git remote set-url origin https://github.com/oumeoumar666-sketch/winnerlife-platform.git
git push -u origin main
```

3. Sur Render, mettre à jour chaque service : **Settings → Build & Deploy →
   Repository** vers le nouveau dépôt (branche `main`), en conservant les noms
   de services et les URL actuelles.

### Option B — remplacer le contenu du dépôt existant

À faire uniquement après confirmation, car cela réécrit l'historique distant :

```powershell
git fetch origin main
git push --force-with-lease origin main
```

Vérifier ensuite sur GitHub que la racine contient bien `backend/`, `ai/`,
`payments/`, `lib/`, `render.yaml`, et plus aucun `node_modules` ni `.sqlite3`.

## 4. Services Render

Le fichier `render.yaml` (Blueprint) déclare trois services Web :

| Service | Dossier racine | Build | Démarrage | Health check |
| --- | --- | --- | --- | --- |
| `winnerlife-guin-e-2` (backend + web) | `backend` | `npm ci` | `npm start` | `/api/health` |
| `winnerlife-ai` (IA autonome) | `ai` | `pip install -r requirements.txt` | `uvicorn app.main:app --host 0.0.0.0 --port $PORT` | `/health` |
| `winnerlife-payments` (paiements) | `payments` | `pip install -r requirements.txt` | `uvicorn app.main:app --host 0.0.0.0 --port $PORT` | `/health` |

- **Nouveau déploiement :** Render → **New → Blueprint** → choisir le dépôt →
  appliquer `render.yaml`.
- **Services existants :** conserver les noms (les URL
  `*.onrender.com` en dépendent) et vérifier pour chacun le dépôt, la branche
  `main`, le **Root Directory**, les commandes et le health check ci-dessus.
- Activer le déploiement automatique sur `main` (ou lancer **Manual Deploy →
  Deploy latest commit** après chaque push).
- Le backend est en `plan: free`. `winnerlife-ai` et `winnerlife-payments` sont
  déclarés en `plan: starter` dans `render.yaml` avec un disque persistant de
  1 Go monté sur `/var/data` (sans lui, SQLite et réglages sont perdus à chaque
  déploiement ; en `free`, le service s'endort et le planificateur s'arrête).

## 5. Variables d'environnement Render (ne jamais les mettre dans Git)

Les variables marquées `sync: false` dans `render.yaml` se saisissent dans le
tableau de bord Render. Les secrets partagés doivent être **identiques** entre
les services concernés.

### Backend `winnerlife-guin-e-2`

| Variable | Valeur / rôle |
| --- | --- |
| `DATABASE_URL` | URL **interne** PostgreSQL Render (obligatoire ; sans elle, stockage mémoire volatile et `MemoryStore` dans `/api/health`) |
| `ADMIN_TOKEN` | jeton long aléatoire ; même valeur que `ADMIN_TOKEN` du service IA |
| `AI_SERVICE_URL` | `https://winnerlife-ai.onrender.com` (déjà dans `render.yaml`) |
| `AI_SERVICE_TOKEN` | jeton long aléatoire, identique à celui de `winnerlife-ai` |
| `PAYMENTS_SERVICE_URL` | `https://winnerlife-payments.onrender.com` (déjà dans `render.yaml`) |
| `PAYMENTS_SERVICE_TOKEN` | jeton long aléatoire, identique à celui de `winnerlife-payments` |
| `EMAIL_PROVIDER` + `EMAIL_FROM` + `BREVO_API_KEY` ou `RESEND_API_KEY` | envoi réel des e-mails (Brevo ou Resend), `EMAIL_FROM` vérifié chez le fournisseur ; ne pas définir `EMAIL_DEV_MODE` en production |
| `FIREBASE_API_KEY` | clé Web Firebase publique (projet `winnerlife-app`) |
| `ORANGE_MERCHANT_NUMBER` | numéro du compte marchand Orange Money dédié |
| `CORS_ORIGINS` | facultatif : origines web autorisées si le site n'est pas servi par le backend ; vide = toutes |

Laisser `SMS_LOGIN_ENABLED=0` (déjà dans `render.yaml`) : la connexion se fait
par e-mail/Firebase. Les variables SMS (`SMS_PROVIDER`, `TWILIO_*`,
`ORANGE_SMS_*`, `SMS_HTTP_*`) restent optionnelles pour un retour temporaire.

### Service IA `winnerlife-ai`

| Variable | Valeur / rôle |
| --- | --- |
| `AI_SERVICE_TOKEN` | même valeur que `AI_SERVICE_TOKEN` du backend |
| `ADMIN_TOKEN` | même valeur que `ADMIN_TOKEN` du backend |
| `BACKEND_URL` | `https://winnerlife-guin-e-2.onrender.com` (sans `/api`) |
| `AI_DB_PATH` | `/var/data/ai.sqlite3` (disque persistant) |
| `AI_DISABLE_SCHEDULER` | `0` |
| `AI_PREMATCH_WINDOW_HOURS` | `168` (valeur initiale) |
| `AI_LEAGUES` | `eng.1,fra.1,ger.1,esp.1,ita.1,uefa.champions,uefa.europa,uefa.europa.conf,nba,nfl,eng.2,eng.fa,ita.2,esp.2,fra.2,ned.1,por.1,tur.1,bel.1,sco.1,mex.1,ksa.1,caf.champions,mens-college-basketball,college-football` (valeur initiale) |

**Important :** la configuration déjà enregistrée dans
`/var/data/ai.sqlite3` est prioritaire sur ces variables d'environnement.
Après le redéploiement, ouvrir **Gestion WinnerLife → IA autonome** et
vérifier :

- **Fenêtre à venir** = **168 h** ;
- les **25 compétitions** cochées (21 football, 2 basket, 2 football
  américain), en plus de la configuration existante si elle ne contient que
  les 8 ou 10 anciennes compétitions ;
- service actif, `dryRun: false`, backend joignable ;
- surveiller `maxMatchesPerCycle` (8 par défaut) et `maxManagedMatches`
  (60 par défaut, 200 max) : le premier cycle avec 25 ligues peut être long
  (25 × 9 jours de scoreboards ESPN, 6 requêtes en parallèle).

ESPN reste une source gratuite sans clé : pas de marché « les deux équipes
marquent », et les cotes NCAA/NFL/Saudi Pro League ne sont pas garanties tous
les jours ; les matchs sans cotes complètes sont ignorés jusqu'au cycle
suivant.

### Service paiements `winnerlife-payments`

| Variable | Valeur / rôle |
| --- | --- |
| `PAYMENTS_SERVICE_TOKEN` | même valeur que `PAYMENTS_SERVICE_TOKEN` du backend |
| `BACKEND_URL` | `https://winnerlife-guin-e-2.onrender.com` (sans `/api`) |
| `PAYMENTS_PUBLIC_URL` | `https://winnerlife-payments.onrender.com` |
| `PAYMENTS_DB_PATH` | `/var/data/payments.sqlite3` (disque persistant) |
| `PAYMENTS_PROVIDER` | `sandbox` tant que l'API Orange Money réelle n'est pas activée |
| `SANDBOX_WEBHOOK_SECRET` | chaîne aléatoire longue |
| `ORANGE_*` (`CLIENT_ID`, `CLIENT_SECRET`, `MERCHANT_KEY`, `WEBHOOK_SECRET`, `NOTIF_URL`, `PAYOUT_URL`, `BALANCE_URL`) | uniquement lors du passage à `orange_money` avec les identifiants officiels Orange |

## 6. Vérifications après déploiement

1. **Backend :**

   ```powershell
   (Invoke-WebRequest "https://winnerlife-guin-e-2.onrender.com/api/health").Content
   ```

   Attendu : JSON `"success":true`, stockage `PostgresStore` (pas
   `MemoryStore`), fournisseurs `email` et `firebase` renseignés.

2. **Site web :** ouvrir `https://winnerlife-guin-e-2.onrender.com/` et vérifier
   la page de connexion, puis un match de football (5 marchés si l'IA/admin les
   fournit) et un match NBA/NFL (résultat à 2 issues, handicap, total en points).

3. **Services IA et paiements :**

   ```powershell
   (Invoke-WebRequest "https://winnerlife-ai.onrender.com/health").Content
   (Invoke-WebRequest "https://winnerlife-payments.onrender.com/health").Content
   ```

4. **Gestion WinnerLife :** renseigner l'URL du backend et l'`ADMIN_TOKEN`,
   vérifier **IA autonome** (statut, réglages ci-dessus), créer un match de test
   si besoin, vérifier les cotes et le règlement (handicap, total, nul
   remboursé).

5. **Ne jamais** coller `ADMIN_TOKEN`, `AI_SERVICE_TOKEN`,
   `PAYMENTS_SERVICE_TOKEN`, les secrets Orange ou un refresh token Firebase
   dans un ticket, un message, un log ou un fichier du dépôt.

## 7. Checklist avant d'encaisser de l'argent réel

- Base PostgreSQL Render active et sauvegardée (`DATABASE_URL` renseignée).
- `PAYMENTS_PROVIDER=sandbox` tant que les identifiants officiels Orange Money
  ne sont pas fournis ; aucune saisie manuelle du code secret Mobile Money.
- `EMAIL_DEV_MODE` et `SMS_DEV_MODE` absents ou à `0` ; `SMS_LOGIN_ENABLED=0`.
- Jetons admin/service longs, distincts et stockés uniquement dans Render.
- Disques persistants montés sur `/var/data` pour l'IA et les paiements.
- `backend/public` reconstruit avec `build-web.bat` avant chaque déploiement.
