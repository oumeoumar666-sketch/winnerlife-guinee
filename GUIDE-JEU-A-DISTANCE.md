# Jouer à distance avec WinnerLife

Le backend local (`<adresse-LAN>:3000`) n'est joignable que sur le même
Wi-Fi. Pour que deux joueurs situés dans des villes différentes jouent
ensemble, le backend doit être accessible sur Internet en **HTTPS/WSS**, avec
une base PostgreSQL qui reste allumée.

Le serveur reste l'autorité : il valide les coups, débite les mises, tire les
résultats et crédite les gains. Les deux applications (joueur et gestion)
utilisent la même URL publique.

```
Joueur 1 ─┐
          ├── HTTPS / WSS ──► Backend public ──► PostgreSQL hébergé
Joueur 2 ─┘                        ▲
                                   │
                    Application de gestion
```

## Option 1 — Test rapide avec Cloudflare Tunnel

Objectif : faire jouer deux personnes distantes aujourd'hui, sans domaine ni
hébergeur. Le PC doit rester allumé et connecté.

1. Démarrer PostgreSQL et le backend :

   ```powershell
   scripts\setup-postgres-local.bat   # une seule fois
   scripts\start-backend-local.bat
   ```

2. Installer `cloudflared`, puis ouvrir le tunnel :

   ```powershell
   winget install --id Cloudflare.cloudflared
   cloudflared tunnel --url http://localhost:3000
   ```

3. Noter l'URL affichée, par exemple
   `https://exemple-rapide.trycloudflare.com`.

4. Compiler l'APK joueur avec cette URL :

   ```powershell
   flutter build apk --release `
     --dart-define=API_BASE_URL=https://exemple-rapide.trycloudflare.com/api `
     --dart-define=SOCKET_URL=https://exemple-rapide.trycloudflare.com
   ```

5. Compiler l'APK de gestion avec la même URL :

   ```powershell
   cd ..\gestion
   flutter build apk --release `
     --dart-define=API_BASE_URL=https://exemple-rapide.trycloudflare.com/api `
     --dart-define=ADMIN_TOKEN=<jeton Secret>
   ```

   Le jeton doit être identique à `ADMIN_TOKEN` du backend.

6. Envoyer l'APK aux joueurs. Ils peuvent utiliser les données mobiles.

Limites :

- l'URL change à chaque redémarrage du tunnel ;
- le PC et le tunnel doivent rester actifs ;
- pas de garantie de disponibilité ;
- adapté aux tests, pas à une exploitation commerciale.

Pour une URL stable, créer un **tunnel nommé** Cloudflare avec un nom de
domaine, ou passer à l'option 2 ou 3.

## Option 2 — Render + PostgreSQL

Le dépôt contient déjà `render.yaml`.

1. Créer un compte Render et un PostgreSQL (région proche : Francfort).
2. Créer le service Web depuis le dépôt, racine `backend/` :
   - build : `npm ci`
   - start : `npm start`
   - health check : `/api/health`
3. Renseigner les variables :

   | Variable | Valeur |
   | --- | --- |
   | `DATABASE_URL` | URL interne Render PostgreSQL |
   | `ADMIN_TOKEN` | jeton long et aléatoire |
   | `SMS_LOGIN_ENABLED` | `0` (connexion par e-mail active) |
   | `EMAIL_PROVIDER` | `brevo` ou `resend` — obligatoire |
   | `EMAIL_FROM` | adresse expéditeur vérifiée |
   | `BREVO_API_KEY` ou `RESEND_API_KEY` | clé du fournisseur e-mail |
   | `SMS_SENDER_ID` | nom d’expéditeur affiché |
   | `TRUST_PROXY` | `1` |
   | `KYC_REQUIRED` | `1` |
   | `ORANGE_MERCHANT_NUMBER` | compte marchand Orange Money |
   | `NODE_ENV` | `production` |

4. Renseigner la clé du fournisseur e-mail et vérifier l'adresse `EMAIL_FROM`
   chez Brevo/Resend. **Ne pas** définir `EMAIL_DEV_MODE` en production. Sans
   fournisseur, la demande de code répond 503 : c'est volontaire, aucun code ne
   doit revenir dans la réponse HTTP. Les variables SMS (`ORANGE_SMS_*`,
   `TWILIO_*`, `SMS_HTTP_*`) restent disponibles pour un retour temporaire via
   `SMS_LOGIN_ENABLED=1`.
5. Vérifier :

   ```powershell
   curl.exe -sS https://<service>.onrender.com/api/health
   # → {"success":true,"storage":"PostgresStore",...}
   ```

6. Recompiler les deux APK avec l'URL HTTPS Render.

Points d'attention :

- le plan gratuit met le service en veille : la première connexion est lente
  et les parties en cours peuvent être interrompues ;
- vérifier la durée de vie du PostgreSQL gratuit ;
- choisir une région européenne pour limiter la latence depuis la Guinée.

## Option 3 — VPS avec nom de domaine

Solution la plus stable pour une vraie exploitation.

1. VPS Ubuntu (OVH, Contabo, Hetzner…) avec un nom de domaine, par exemple
   `api.winnerlife.gn`.
2. Installer Node.js 20, PostgreSQL et Caddy.
3. Créer la base et un utilisateur dédié :

   ```bash
   sudo -u postgres createuser winnerlife -P
   sudo -u postgres createdb winnerlife -O winnerlife
   ```

4. Lancer le backend avec les variables d'environnement, via `systemd` :

   ```ini
   [Unit]
   Description=WinnerLife backend
   After=network.target postgresql.service

   [Service]
   WorkingDirectory=/opt/winnerlife/backend
   ExecStart=/usr/bin/node server.js
   Restart=always
   Environment=NODE_ENV=production
   Environment=PORT=3000
   Environment=KYC_REQUIRED=1
   Environment=DATABASE_URL=postgresql://winnerlife:motdepasse@127.0.0.1:5432/winnerlife
   Environment=ADMIN_TOKEN=jeton-long-et-secret
   Environment=ORANGE_MERCHANT_NUMBER=compte-marchand

   [Install]
   WantedBy=multi-user.target
   ```

5. Reverse proxy HTTPS avec Caddy (WebSocket inclus automatiquement) :

   ```caddyfile
   api.winnerlife.gn {
       reverse_proxy 127.0.0.1:3000
   }
   ```

6. Ouvrir seulement les ports 80 et 443 ; garder PostgreSQL et Node sur
   `127.0.0.1`.
7. Sauvegarder la base régulièrement :

   ```bash
   pg_dump -U winnerlife winnerlife > sauvegarde-$(date +%F).sql
   ```

## Migrer les données locales vers l'hébergeur

La base locale contient déjà les comptes et les soldes de test. Pour la
transférer :

```powershell
# Sur le PC, exporter
& "$env:LOCALAPPDATA\WinnerLife\pgsql\bin\pg_dump.exe" `
  -h 127.0.0.1 -U winnerlife -d winnerlife -F c -f winnerlife.dump
```

Puis importer sur le serveur avec `pg_restore`, et pointer `DATABASE_URL` vers
la nouvelle base. Le schéma est aussi appliqué automatiquement au démarrage
du backend.

## Compiler les APK pour une adresse publique

Joueur :

```powershell
flutter build apk --release `
  --dart-define=API_BASE_URL=https://api.winnerlife.gn/api `
  --dart-define=SOCKET_URL=https://api.winnerlife.gn
```

Gestion :

```powershell
cd ..\gestion
flutter build apk --release `
  --dart-define=API_BASE_URL=https://api.winnerlife.gn/api `
  --dart-define=ADMIN_TOKEN=<jeton long et secret> `
  --dart-define="ADMIN_OPERATOR=Nom de l’opérateur"
```

Ne pas réutiliser `admin-test` en production : le jeton est embarqué dans
l'APK de gestion et peut être extrait. Garder cet APK privé et prévoir des
comptes administrateurs nominatifs par la suite. Le journal d'audit enregistre
déjà chaque action avec l'opérateur déclaré ; ce nom n'est pas authentifié
tant que ces comptes ne sont pas en place.

## Vérifier une partie à distance

1. Les deux joueurs installent le même APK public.
2. Chacun se connecte avec son numéro de téléphone et le code reçu par SMS
   (Sakitoo) ou avec son adresse e-mail.
3. Le joueur 1 crée une partie d'échecs et communique le code.
4. Le joueur 2 rejoint avec ce code.
5. Vérifier que les coups passent, que l'horloge tourne et que la partie
   terminée apparaît dans l'historique des deux comptes.

Le mode développement (`EMAIL_DEV_MODE=1` en local) affiche le code dans
l'application : à réserver aux tests de confiance, jamais à une instance
publique. En production, configurez un fournisseur e-mail réel ; sans lui, la
liaison d'e-mail est refusée (`503 email_unavailable`) au lieu d'exposer un
code. La connexion par téléphone utilise Sakitoo (`SAKITOO_API_KEY` côté
serveur uniquement) ; sans clé, elle répond `503 sms_unavailable` et la
connexion Firebase / e-mail reste le repli. La connexion SMS Orange historique
reste suspendue (`SMS_LOGIN_ENABLED=0`).
