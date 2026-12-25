# Agrégateur de paiements WinnerLife (service Python historique)

> **Désormais optionnel.** L'agrégateur de paiements par défaut vit
> directement dans le backend Node (`backend/src/payments_aggregator*.js`,
> `backend/src/payments_provider_*.js`) : il appelle en direct les API
> officielles Orange Money Guinée et MTN MoMo, sans instance Render
> supplémentaire ni commission d'agrégateur tiers. Voir la section
> « Agrégateur de paiements interne » de `backend/README.md`.
>
> Ce service Python reste dans le dépôt (connecteur ComptwaPay, tests) mais
> n'est plus déclaré dans `render.yaml`. Il n'est utilisé que si
> `PAYMENTS_SERVICE_URL` est défini sur le backend, car cette variable est
> prioritaire sur l'agrégateur interne.

Service Python (FastAPI) qui automatise les dépôts et retraits Mobile Money
**sans jamais toucher directement aux soldes** : le backend Node reste
l'unique autorité du portefeuille et du journal `transactions`. Avec
ComptwaPay (fournisseur par défaut), les **dépôts** sont automatisés (MTN
MoMo, Soutra Money, Orange Money, carte) tandis que les **retraits** restent en
validation manuelle (ComptwaPay ne couvre pas encore la Guinée en décaissement) ;
Orange Money reste disponible en variante (dépôts et retraits si
`ORANGE_PAYOUT_URL` est configuré).

```
Joueur Flutter ──► Backend Node ──► Service paiements (ce dossier) ──► ComptwaPay / Orange Money
                       ▲                     │
                       └─── rappel signé ────┘   (confirmation / annulation, avec relances)
                                               ▲
                       webhook opérateur signé ┘
```

## Ce que fait le service

1. Le backend crée la transaction en attente (`pending`) puis appelle
   `POST /deposits` ou `POST /withdrawals` avec `PAYMENTS_SERVICE_TOKEN`.
2. Le service crée une **intention de paiement** (référence `WL-DEP-…` ou
   `WL-WDR-…`, idempotente par `transactionId`) et appelle la passerelle :
   - `sandbox` : lien de paiement simulé (aucun argent réel), page de
     validation locale ;
   - `orange_money` : API officielle Orange Money (jeton OAuth2
     `client_credentials`, création de paiement Web Payment, consultation de
     statut, décaissement configurable) ;
   - `comptwapay` : encaissements ComptwaPay (lien de caisse
     `https://checkout.comptwapay.com/p/pay_…` : MTN MoMo, Soutra Money,
     Orange Money ou carte). ComptwaPay exige des montants en **F CFA (XOF)**
     (100 à 10 000 000) : le dépôt demandé en GNF est converti au taux du jour
     (`GET https://comptwapay.com/api/moyens`, champ `change.gn.taux`) en
     arrondissant au F CFA supérieur, et le montant/la devise XOF du webhook ou
     du statut officiel sont vérifiés puis ramenés en GNF avant de créditer le
     montant exact demandé. ComptwaPay ne verse pas encore de retraits en
     Guinée : les retraits restent en validation manuelle (`payoutConfigured:
     false`, code `payout_not_configured`, repli manuel côté backend).
3. Un paiement n'est **jamais validé sur un simple retour navigateur** : seule
   une notification signée HMAC (`POST /webhooks/comptwapay` — alias
   `/webhooks/comptwa-pay` et `/webhooks/comptwa` —, `/webhooks/orange_money`
   — alias `/webhooks/orange` — ou `/webhooks/sandbox`) ou une consultation de
   statut officielle avec montant et devise identiques fait passer l'intention
   à `succeeded`.
4. Le service appelle alors le backend Node
   (`POST /api/internal/payments/transactions/:id/confirm` ou `/cancel`) avec
   le jeton de service. En cas d'échec réseau, il réessaie avec un délai
   croissant (backoff exponentiel) ; un conflit est signalé en revue manuelle.
5. Un rapprochement périodique interroge l'opérateur pour les intentions en
   attente, expire les demandes de dépôt non payées et place les retraits non
   confirmés en `manual_review`.

## Machine à états

`initiated → pending / processing → succeeded | failed | expired`
(plus `manual_review` en cas d'anomalie : montant incohérent, statut inconnu,
timeout incertain sur un retrait, conflit avec le backend).

- Un dépôt `failed`/`expired` n'est jamais crédité ; un succès opérateur
  tardif est toutefois récupéré et signalé (`late_success_recovered`), sauf
  conflit avec le backend qui part en revue manuelle.
- Un retrait échoué/expiré est annulé côté backend, ce qui **rend les fonds
  retenus** au joueur ; un succès tardif après remboursement part en revue
  manuelle (jamais de double remboursement).
- Un retrait dont l'issue est incertaine (timeout/5xx) n'est jamais remboursé
  automatiquement : `manual_review`.

## Sécurité

- `GET /health` est public (sonde Render). Toutes les routes de service
  (`/status`, `/deposits`, `/withdrawals`, `/intents…`, `/reconcile`) exigent
  `Authorization: Bearer $PAYMENTS_SERVICE_TOKEN`. Seuls les webhooks (signés
  HMAC) et les pages de paiement/retour sont publics.
- Les webhooks sont authentifiés par HMAC-SHA256 du corps brut
  (`X-Orange-Signature` côté Orange, `X-Sandbox-Signature` en sandbox,
  `X-Comptwa-Signature: sha256=<hex>` côté ComptwaPay = HMAC du secret sur
  `X-Comptwa-Horodatage + "." + corps brut`, horodatage refusé au-delà de
  300 s), comparés en temps constant, et dédupliqués par `event_key`
  (`X-Comptwa-Envoi` pour ComptwaPay). L'événement `test` de ComptwaPay est
  accepté sans effet sur les intentions.
- Aucun code secret Mobile Money n'est demandé, stocké ou piloté : pas d'USSD,
  pas de SIM box, pas de lecture de SMS. Le joueur valide exclusivement dans
  l'interface officielle Orange Money.
- Les secrets ne sont jamais renvoyés par l'API ni journalisés ; `/status`
  n'expose que le mode, le fournisseur et les noms de variables manquantes.

## Routes

| Méthode | Route | Auth | Rôle |
| --- | --- | --- | --- |
| GET | `/health` | public | sonde de vie |
| GET | `/status` | service | état, mode, compteurs, dernier rapprochement |
| POST | `/deposits` | service | créer une intention de dépôt |
| POST | `/withdrawals` | service | créer une intention de retrait |
| GET | `/intents` | service | lister/filtrer les intentions |
| GET | `/intents/{id}` | service | détail + événements |
| POST | `/intents/{id}/reconcile` | service | rapprochement manuel |
| POST | `/intents/{id}/callback` | service | renvoyer le rappel au backend |
| POST | `/intents/{id}/simulate` | service | simuler succès/échec (sandbox uniquement) |
| POST | `/reconcile` | service | lancer un rapprochement complet |
| GET | `/reconciliation` | service | historique des rapprochements |
| POST | `/webhooks/{orange_money\|sandbox\|comptwapay}` | signature HMAC | notification opérateur (alias `/webhooks/orange`, `/webhooks/comptwa-pay`, `/webhooks/comptwa` acceptés) |
| GET | `/sandbox/checkout/{reference}` | jeton signé | page de paiement simulée |
| GET | `/payment/return`, `/payment/cancel` | public | pages de retour navigateur |

## Configuration

Voir `.env.example` pour la liste complète commentée. Points clés :

- `PAYMENTS_PROVIDER=sandbox` par défaut dans `.env.example`, mais le mode
  sandbox exige l'opt-in explicite `PAYMENTS_ALLOW_SANDBOX=1` (vide par défaut
  dans `.env.example` et dans `render.yaml`). Sans lui, le service
  refuse les dépôts/retraits (HTTP 503 `provider_not_configured`,
  `missing: ["PAYMENTS_ALLOW_SANDBOX"]`, `payoutConfigured: false`) et le
  backend reste en flux manuel : impossible de créditer de faux GNF par
  accident sur la base de production.
- En `orange_money`, le service refuse les opérations si `ORANGE_CLIENT_ID`,
  `ORANGE_CLIENT_SECRET`, `ORANGE_MERCHANT_KEY` ou `ORANGE_WEBHOOK_SECRET`
  manquent (HTTP 503, `provider_not_configured` avec la liste des variables
  manquantes).
- `ORANGE_NOTIF_URL` vide = `{PAYMENTS_PUBLIC_URL}/webhooks/orange_money`
  (route canonique du webhook Orange ; l'alias `/webhooks/orange` reste
  accepté). Si vous fixez l'URL à la main, elle doit finir par
  `/webhooks/orange_money` ou `/webhooks/orange`.
- `ORANGE_COLLECTION_URL`, `ORANGE_STATUS_URL`, `ORANGE_STATUS_METHOD`,
  `ORANGE_PAYOUT_URL`, `ORANGE_BALANCE_URL`, `ORANGE_RETURN_URL`,
  `ORANGE_CANCEL_URL`, `ORANGE_NOTIF_URL` permettent d'adapter le connecteur
  au contrat Orange Guinée exact sans changer le code. Les valeurs par défaut
  suivent l'API Web Payment v1 (`/orange-money-webpay/gn/v1/...`).
- `ORANGE_PAYOUT_URL` vide = décaissement automatique indisponible : les
  retraits restent en validation manuelle (fallback côté backend).
- `PAYMENTS_BACKEND_TOKEN` permet d'utiliser un jeton distinct de
  `PAYMENTS_SERVICE_TOKEN` pour appeler le backend Node (par défaut, même
  jeton des deux côtés).
- En `comptwapay`, `COMPTWAPAY_API_KEY` et `COMPTWAPAY_WEBHOOK_SECRET` sont
  obligatoires ; sans eux, le service refuse les opérations (HTTP 503
  `provider_not_configured`) et le backend reste en flux manuel. Une clé de
  test (`cpt_test_…`) n'est acceptée qu'avec `COMPTWAPAY_ALLOW_TEST=1`
  explicite (paiements fictifs « réussis », mode `test` affiché dans Gestion) ;
  ne jamais laisser cette option en production.
- `COMPTWAPAY_FRAIS=marchand` (défaut, frais d'encaissement ComptwaPay ~10 % +
  ~5 % opérateur déduits du marchand) ou `client` (ajoutés au montant réglé
  par le joueur).
- `COMPTWAPAY_FIXED_RATE_GNF_PER_XOF` vide ou 0 = taux du jour lu sur
  `COMPTWAPAY_RATES_URL` (`https://comptwapay.com/api/moyens`, cache 10 min) ;
  une valeur positive force un taux fixe. La conversion arrondit au F CFA
  supérieur pour ne jamais créditer plus que le montant payé.
- `COMPTWAPAY_NOTIF_URL` vide = `{PAYMENTS_PUBLIC_URL}/webhooks/comptwapay`.
  C'est l'URL à déclarer dans ComptwaPay → Développeurs → Webhooks (le secret
  affiché par ComptwaPay doit être recopié dans `COMPTWAPAY_WEBHOOK_SECRET`). Le
  rapprochement périodique par `GET /paiements/{id}` sert de filet de sécurité
  si un webhook est manqué.
- Retraits ComptwaPay : non couverts en Guinée → toujours en validation
  manuelle (le backend reçoit `payout_not_configured` en 503 et bascule en
  repli Mobile Money manuel sans erreur pour le joueur).

## Développement et tests

```powershell
cd payments
..\ai\.venv\Scripts\python.exe -m unittest discover -s tests -t . -v
```

Démarrage local (sandbox) :

```powershell
.\run-payments.bat
# Au premier lancement, .env est copié depuis .env.example :
# mettre PAYMENTS_ALLOW_SANDBOX=1 dans payments\.env pour activer la
# simulation locale (jamais sur la base de production), puis relancer.
# http://127.0.0.1:8020/health
# http://127.0.0.1:8020/docs
```

## Déploiement Render (optionnel — non déclaré dans `render.yaml`)

Le service n'est plus déclaré dans `render.yaml` : le blueprint ne déploie
plus que le backend Node (qui embarque l'agrégateur interne) et le service IA.
Ne suivre les étapes ci-dessous que pour revenir volontairement à ce service
Python (plan `starter` recommandé, commission ComptwaPay ou frais opérateurs).

0. Créer manuellement un service Web Render (`winnerlife-payments`, `rootDir:
   payments`, disque persistant `/var/data`, `PAYMENTS_DB_PATH=/var/data/payments.sqlite3`).
1. Vérifier `GET https://winnerlife-payments.onrender.com/health` → `{"status":"ok",...}`.
2. Renseigner côté **backend** `PAYMENTS_SERVICE_URL=https://winnerlife-payments.onrender.com`
   et `PAYMENTS_SERVICE_TOKEN=<jeton long aléatoire>`, puis redéployer le backend.
3. Renseigner côté **service paiements** exactement le même
   `PAYMENTS_SERVICE_TOKEN`, `BACKEND_URL=https://winnerlife-guin-e-2.onrender.com`,
   `PAYMENTS_PUBLIC_URL=https://winnerlife-payments.onrender.com`, puis pour
   ComptwaPay : `PAYMENTS_PROVIDER=comptwapay`, `COMPTWAPAY_API_KEY=<clé
   cpt_live_… du tableau de bord>`, `COMPTWAPAY_WEBHOOK_SECRET=<secret de la
   carte Webhooks>`, `COMPTWAPAY_FRAIS=marchand` (ou `client`). Sans ces clés,
   le service répond 503 `provider_not_configured` et le backend reste en
   Mobile Money manuel.
4. Dans **ComptwaPay → Développeurs → Webhooks**, déclarer l'URL
   `https://winnerlife-payments.onrender.com/webhooks/comptwapay` et copier le
   secret affiché dans `COMPTWAPAY_WEBHOOK_SECRET`. Enregistrer les événements
   `vente.payee` et `vente.echouee`. Utiliser le bouton « Envoyer un essai »
   pour vérifier `GET /status` (compteur `webhooks.total`).
5. Test avec une clé `cpt_test_…` (paiements fictifs, aucun argent réel) :
   ajouter `COMPTWAPAY_ALLOW_TEST=1` dans le tableau de bord Render, créer un
   dépôt depuis le joueur, vérifier le lien `checkout.comptwapay.com`, cliquer
   « Réussir » sur la page de test puis vérifier dans Gestion → Paiements →
   Agrégateur (mode `Test — paiements fictifs`, intention créditée une seule
   fois). Retirer ensuite `COMPTWAPAY_ALLOW_TEST` et remettre la clé live.
6. Variante **Orange Money** : renseigner les identifiants Orange remis par
   Orange Guinée (`ORANGE_CLIENT_ID`, `ORANGE_CLIENT_SECRET`,
   `ORANGE_MERCHANT_KEY`, `ORANGE_WEBHOOK_SECRET`), laisser `ORANGE_NOTIF_URL`
   vide (ou mettre `https://winnerlife-payments.onrender.com/webhooks/orange_money`),
   puis `PAYMENTS_PROVIDER=orange_money`. Sans `ORANGE_PAYOUT_URL`, les
   retraits restent en validation manuelle.
7. Vérifier `GET https://winnerlife-payments.onrender.com/health` (doit
   afficher `"provider":"comptwapay"` et `"mode":"live"`, ou `"mode":"test"`
   avec une clé de test autorisée), puis depuis Gestion WinnerLife → Paiements
   → Agrégateur : état « Production » (ou « Test — paiements fictifs »),
   `providerConfigured: true`, retraits en validation manuelle (ComptwaPay),
   aucun secret affiché.
8. Test sandbox éventuel (facultatif, jamais durablement sur la production) :
   `PAYMENTS_PROVIDER=sandbox` + ajouter `PAYMENTS_ALLOW_SANDBOX=1` dans le
   tableau de bord Render du service paiements. Un dépôt crée un vrai crédit
   GNF dans la base reliée : à réserver à un compte de test, puis retirer
   `PAYMENTS_ALLOW_SANDBOX`.

> `plan: starter` est recommandé : en `free`, le service s'endort après
> 15 minutes sans trafic (le rapprochement périodique s'arrête et le premier
> appel après réveil peut dépasser le délai du proxy).
