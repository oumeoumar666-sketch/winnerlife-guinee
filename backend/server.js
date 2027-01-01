'use strict';

// Point d'entrée du backend WinnerLife.
//
//   npm start                     → stockage en mémoire (développement)
//   DATABASE_URL=postgres://… npm start → PostgreSQL (Render, Supabase, VPS)
//
// Les routes sont montées deux fois : sous /api (chemin officiel) et à la
// racine, pour que les anciennes versions de l'application qui appellent
// /wallet/... continuent de recevoir une vraie réponse au lieu d'un 404.

const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const express = require('express');
const { Server } = require('socket.io');

const { createStore } = require('./src/store');
const { createApi } = require('./src/api');
const { createCors } = require('./src/cors');
const { createRateLimiter } = require('./src/rate_limit');
const { createSecurityHeaders } = require('./src/security');
const { createSmsSenderFromEnv } = require('./src/sms');
const { createEmailSenderFromEnv } = require('./src/email');
const { createSakitooFromEnv } = require('./src/sakitoo');
const { createFirebaseFromEnv } = require('./src/firebase_auth');
const { AviatorEngine, createAviatorRunner } = require('./src/aviator');
const { createAviatorRealtime } = require('./src/aviator_realtime');
const {
  VirtualLeagueEngine,
  createVirtualLeagueRunner,
} = require('./src/virtual_league');
const { LotoEngine, createLotoRunner } = require('./src/loto');
const { GameManager } = require('./src/games');
const { createGamesApi } = require('./src/games_api');
const { attachRealtime } = require('./src/realtime');
const { createAiProxy } = require('./src/ai_proxy');
const { createPaymentsProxy } = require('./src/payments_proxy');
const { createPaymentAggregator } = require('./src/payments_aggregator');
const {
  aggregatorRequested,
  loadAggregatorConfig,
} = require('./src/payments_aggregator_config');
const {
  createPaymentsAggregatorRoutes,
} = require('./src/payments_aggregator_routes');

// Délai de grâce après une coupure : une perte de réseau de quelques secondes
// ne doit pas coûter la partie. Au-delà, le joueur est déclaré forfait.
const DISCONNECT_GRACE_MS = Number(process.env.DISCONNECT_GRACE_MS || 30_000);

// Préfixes exposés par l'API, y compris les alias historiques montés à la
// racine pour les anciennes versions de l'application. Sert à appliquer la
// limitation de débit sans compter les fichiers du build web.
const API_PATH_SEGMENTS = new Set([
  'api',
  'health',
  'auth',
  'settings',
  'stats',
  'me',
  'kyc',
  'payments',
  'wallet',
  'tournaments',
  'challenges',
  'pronostics',
  'ads',
  'casino',
  'football',
  'promo',
  'admin',
  'internal',
  'webhooks',
  'games',
  'payment',
  'sandbox',
]);

function isRateLimitedApiPath(pathname) {
  const first = String(pathname || '/').split('/')[1] || '';
  return API_PATH_SEGMENTS.has(first);
}

/**
 * Construit l'application sans l'écouter (utilisable dans les tests).
 */
async function buildServer(options = {}) {
  const {
    databaseUrl = process.env.DATABASE_URL ?? null,
    pool = null,
    seed = true,
    sms = undefined,
    email = undefined,
    smsLoginEnabled = undefined,
    exposeCodes = false,
    adminToken = process.env.ADMIN_TOKEN ?? null,
    migrateSchema = true,
    requireKyc =
      process.env.KYC_REQUIRED === '1' ||
      (process.env.KYC_REQUIRED !== '0' && process.env.NODE_ENV === 'production'),
    aviator: aviatorOptions = {},
    // Horloge et tirages injectables pour la Ligue virtuelle et le Loto.
    virtual: virtualOptions = {},
    loto: lotoOptions = {},
    // Décision de gain du jackpot injectable (tests déterministes).
    jackpotRoll = null,
    // Commission des défis 1v1 en points de base (500 = 5 % par défaut).
    challengeCommissionBps = process.env.CHALLENGE_COMMISSION_BPS ?? null,
    firebase = undefined,
    firebasePublicConfig = undefined,
    // Client Sakitoo SMS. `undefined` = construit depuis l'environnement
    // (SAKITOO_API_KEY), `null` = connexion par téléphone désactivée.
    sakitoo = undefined,
    // Service d'agrégation de paiements. `undefined` = construit depuis
    // l'environnement (agrégateur interne si PAYMENTS_PROVIDER est défini,
    // sinon proxy vers le service Python si PAYMENTS_SERVICE_URL est fourni) ;
    // `null` = désactivé (flux Mobile Money manuel seul).
    payments = undefined,
    // Environnement lu pour la configuration paiements (tests isolés).
    paymentsEnv = process.env,
    // Jeton protégeant les routes internes appelées par l'agrégateur.
    paymentsServiceToken = process.env.PAYMENTS_SERVICE_TOKEN ?? null,
    // Origines autorisées pour le web (voir src/cors.js). « * » par défaut.
    corsOrigins = process.env.CORS_ORIGINS ?? '*',
    // Limitation de débit des routes /api. `false` la désactive, un objet
    // `{ windowMs, max }` la configure (tests et déploiements dédiés).
    rateLimit = undefined,
    // Plafonds d'échecs (codes OTP faux, jeton admin invalide) : seules les
    // tentatives ratées sont comptées. `false` désactive ces compteurs, un
    // objet `{ windowMs, max }` les ajuste.
    authRateLimit = undefined,
    adminRateLimit = undefined,
    // Build Flutter web servi à la racine s'il existe (backend/public).
    webAppDir = process.env.WEB_APP_DIR ?? path.join(__dirname, 'public'),
  } = options;

  // Le code ne revient jamais à l'application joueur.
  const smsSender = sms === undefined ? createSmsSenderFromEnv() : sms;
  const emailSender =
    email === undefined ? createEmailSenderFromEnv() : email;
  // Connexion par téléphone via Sakitoo SMS : la clé API reste exclusivement
  // côté serveur. Une clé absente ou mal formée désactive simplement ce
  // chemin (la connexion e-mail / Firebase reste disponible), sans jamais
  // journaliser la valeur fournie.
  let sakitooClient = null;
  if (sakitoo === undefined) {
    try {
      sakitooClient = createSakitooFromEnv(process.env);
    } catch (error) {
      console.error('[SAKITOO] configuration ignorée :', error.message);
      sakitooClient = null;
    }
  } else {
    sakitooClient = sakitoo;
  }
  // Firebase Authentication est facultatif. Tant que FIREBASE_PROJECT_ID
  // n'est pas renseigné, le vérificateur est désactivé et l'OTP local reste
  // le seul chemin de connexion.
  const firebaseEnv =
    firebase === undefined ? createFirebaseFromEnv() : null;
  const firebaseVerifier = firebase === undefined ? firebaseEnv.verifier : firebase;
  const firebaseConfig =
    firebasePublicConfig === undefined
      ? firebaseEnv?.publicConfig ?? null
      : firebasePublicConfig;
  // La connexion SMS est bloquée par défaut en production (coût Orange).
  // Elle reste activable par SMS_LOGIN_ENABLED=1 pour les tests ou un retour
  // temporaire. En développement, elle reste disponible sauf SMS_LOGIN_ENABLED=0.
  const allowSmsLogin =
    smsLoginEnabled !== undefined
      ? Boolean(smsLoginEnabled)
      : process.env.SMS_LOGIN_ENABLED === '1' ||
        (process.env.NODE_ENV !== 'production' &&
          process.env.SMS_LOGIN_ENABLED !== '0');
  // Réservé aux tests du backend ; le serveur lancé normalement ne l'active pas.
  const testCodeExposure =
    process.env.NODE_ENV !== 'production' && exposeCodes === true;

  const { store, kind } = await createStore({
    databaseUrl,
    pool,
    seed,
    migrateSchema,
    requireKyc,
    jackpotRoll,
    challengeCommissionBps,
  });

  // Balayage périodique du Lot 3 : expiration des défis ouverts (remboursés)
  // et clôture des concours de pronostics arrivés à échéance.
  const sweepLot3 = async () => {
    try {
      const [challengeSweep, contestSweep] = await Promise.all([
        store.expireOpenChallenges(),
        store.closeDuePronosticContests(),
      ]);
      return { challenges: challengeSweep, contests: contestSweep };
    } catch (error) {
      console.error('[lot3] balayage périodique impossible :', error);
      return null;
    }
  };

  // --- Paiements automatiques --------------------------------------------
  // Priorité au proxy vers le service Python `payments/` s'il est configuré
  // (PAYMENTS_SERVICE_URL). Sinon, si PAYMENTS_PROVIDER (ou des identifiants
  // opérateurs) est défini, l'agrégateur interne prend le relais dans ce même
  // processus : aucune instance Render supplémentaire, aucune commission
  // d'agrégateur tiers. Sans configuration, le flux Mobile Money manuel reste
  // le seul chemin et /api/admin/payments répond 503 payments_disabled.
  let paymentsProxy =
    payments !== undefined
      ? payments
      : createPaymentsProxy({
          baseUrl: paymentsEnv.PAYMENTS_SERVICE_URL,
          token: paymentsEnv.PAYMENTS_SERVICE_TOKEN ?? null,
        });
  let paymentsAggregator = null;
  if (payments === undefined && !paymentsProxy && aggregatorRequested(paymentsEnv)) {
    paymentsAggregator = createPaymentAggregator({
      store,
      config: loadAggregatorConfig(paymentsEnv),
    });
    paymentsProxy = paymentsAggregator;
  }

  const app = express();
  // Ne jamais révéler la pile technologique dans les en-têtes HTTP.
  app.disable('x-powered-by');
  // En-têtes de sécurité communs (API, erreurs et build web).
  app.use(createSecurityHeaders());
  // CORS d'abord : les en-têtes Access-Control-* doivent être posés avant les
  // routes (y compris les réponses d'erreur) et les préflights OPTIONS
  // reçoivent une réponse immédiate.
  const cors = createCors(corsOrigins);
  app.use(cors.middleware);
  // Limitation de débit des appels API. Elle est posée avant les parseurs
  // JSON pour qu'un corps volumineux ne soit jamais analysé au-delà du quota.
  // Les alias historiques montés à la racine (/auth, /wallet, /admin…) sont
  // couverts eux aussi ; les fichiers du build web ne sont pas comptés.
  const apiRateLimit =
    rateLimit === false ? null : createRateLimiter(rateLimit ?? {});
  if (apiRateLimit) {
    app.use((req, res, next) => {
      if (!isRateLimitedApiPath(req.path)) return next();
      return apiRateLimit(req, res, next);
    });
  }
  // Webhooks opérateurs et pages publiques de paiement (retour, sandbox) :
  // montés AVANT le parseur JSON global pour conserver le corps brut
  // (signature HMAC) et rester accessibles même pendant une maintenance.
  // Ces routes n'existent que si l'agrégateur interne est actif.
  if (paymentsAggregator) {
    const paymentsRoutes = createPaymentsAggregatorRoutes(paymentsAggregator);
    app.use(
      ['/webhooks', '/api/webhooks'],
      express.raw({ type: () => true, limit: '64kb' }),
      paymentsRoutes.webhooks,
    );
    app.use(paymentsRoutes.pages);
  }
  // Les pièces KYC peuvent être des photos volumineuses : limite dédiée,
  // appliquée avant le parseur JSON global (32 Ko) qui les rejetterait.
  app.use(['/api/kyc', '/kyc'], express.json({ limit: '6mb' }));
  // Les visuels publicitaires (2 Mo maximum) transitent en base64 depuis
  // Gestion : même limite dédiée avant le parseur JSON global (32 Ko).
  app.use(['/api/admin/ads', '/admin/ads'], express.json({ limit: '4mb' }));
  app.use(express.json({ limit: '32kb' }));

  // Aviator tourne en continu : une manche d'attente, un vol, un crash, puis
  // la manche suivante. Le moteur ne touche jamais au portefeuille lui-même.
  const aviatorEngine = new AviatorEngine({ ...aviatorOptions });
  // Créé dès que Socket.IO est disponible ; le runner et l'API le préviennent
  // sans jamais dépendre de lui (le jeu continue si la diffusion échoue).
  let aviatorRealtime = null;
  const aviatorRunner = createAviatorRunner({
    engine: aviatorEngine,
    store,
    onEvents: (events) => {
      const reason = events.crashed
        ? 'crash'
        : events.newRound
          ? 'new_round'
          : events.startedFlight
            ? 'flight'
            : 'auto_cashout';
      aviatorRealtime?.publish({ reason });
    },
  });

  // Ligue virtuelle et Loto tournent en continu derrière l'API. Les moteurs
  // ne touchent jamais au portefeuille : seul le store règle les paris.
  const virtualLeagueEngine = new VirtualLeagueEngine({ ...virtualOptions });
  const virtualLeagueRunner = createVirtualLeagueRunner({
    engine: virtualLeagueEngine,
    store,
  });
  const lotoEngine = new LotoEngine({ ...lotoOptions });
  const lotoRunner = createLotoRunner({ engine: lotoEngine, store });

  // Service Python d'IA autonome (dossier ai/) : facultatif. Sans
  // AI_SERVICE_URL, les routes /api/admin/ai/... répondent 503 ai_disabled et
  // le reste de l'application fonctionne normalement.
  const aiProxy = createAiProxy({
    baseUrl: process.env.AI_SERVICE_URL,
    token: process.env.AI_SERVICE_TOKEN ?? null,
  });

  // Les parties sont arbitrées par le serveur : le client propose un chemin
  // de coup, le serveur décide s'il est légal et qui a gagné. Créé avant l'API
  // pour que les défis 1v1 puissent ouvrir leur partie d'échecs.
  const games = new GameManager({
    perMoveMs: Number(process.env.MOVE_TIME_MS || 60_000),
    persist: (state) => store.recordGame(state),
  });

  // Règlement automatique des défis à la fin de leur partie d'échecs. Le
  // listener ne bloque jamais le jeu et le store est idempotent.
  games.subscribe((event) => {
    if (event?.type !== 'finished') return;
    Promise.resolve()
      .then(() =>
        store.settleChallengeByGame({
          gameId: event.gameId,
          result: event.result,
        }),
      )
      .catch((error) =>
        console.error('[challenges] règlement du défi impossible :', error),
      );
  });

  // Reprise après redémarrage : les parties non terminées sont rechargées
  // depuis la base avec une horloge neuve. Sans cela, un redéploiement Render
  // effacerait toutes les parties en cours.
  try {
    const active = await store.listActiveGames();
    let restored = 0;
    for (const saved of active) {
      if (games.restore(saved)) restored += 1;
    }
    if (restored > 0) {
      console.log(`[games] ${restored} partie(s) reprise(s) après redémarrage.`);
    }
  } catch (error) {
    // La reprise ne doit jamais empêcher le serveur de démarrer.
    console.error('[games] reprise impossible :', error);
  }

  const api = createApi({
    store,
    games,
    adminToken,
    sms: smsSender,
    email: emailSender,
    smsLoginEnabled: allowSmsLogin,
    exposeCodes: testCodeExposure,
    devCodes: testCodeExposure,
    aviator: aviatorEngine,
    notifyAviator: (payload) => aviatorRealtime?.publish(payload),
    virtualLeague: virtualLeagueEngine,
    lotoEngine,
    firebase: firebaseVerifier,
    firebasePublicConfig: firebaseConfig,
    sakitoo: sakitooClient,
    ai: aiProxy,
    payments: paymentsProxy,
    paymentsServiceToken,
    authRateLimit,
    adminRateLimit,
  });
  app.use('/api', api);
  app.use('/', api);

  // Derrière Render, Caddy ou un autre proxy de confiance, req.ip doit être
  // l'adresse réelle du client pour le journal d'audit.
  if (process.env.TRUST_PROXY === '1') app.set('trust proxy', 1);

  // Le jeu d'échecs peut être fermé depuis Gestion WinnerLife : on refuse
  // alors toute lecture/écriture de partie. La maintenance globale est déjà
  // appliquée en amont par le routeur de l'API (voir src/api.js).
  app.use(['/api/games', '/games'], async (req, res, next) => {
    try {
      const config = await store.getAppConfig();
      if (config.games && config.games.chess === false) {
        return res.status(403).json({
          success: false,
          error: 'Échecs est temporairement désactivé.',
          code: 'game_disabled',
          game: 'chess',
        });
      }
      return next();
    } catch (error) {
      return next(error);
    }
  });

  const gamesApi = createGamesApi({ games, store });
  app.use('/api', gamesApi);
  app.use('/', gamesApi);

  // Application web Flutter : si le dossier contient index.html, il est servi
  // à la racine. Le web et l'API partagent alors la même origine (pas de CORS
  // à configurer). Sans dossier, le comportement reste inchangé : l'API seule.
  const webRoot =
    webAppDir && fs.existsSync(path.join(webAppDir, 'index.html'))
      ? webAppDir
      : null;
  if (webRoot) {
    // Les fichiers qui changent à chaque déploiement ne doivent pas rester en
    // cache ; les assets versionnés peuvent l'être librement.
    const noCache = new Set([
      'index.html',
      'flutter_bootstrap.js',
      'flutter_service_worker.js',
      'manifest.json',
      'version.json',
    ]);
    app.use(
      express.static(webRoot, {
        index: 'index.html',
        setHeaders(res, filePath) {
          if (noCache.has(path.basename(filePath))) {
            res.setHeader('Cache-Control', 'no-cache');
          }
        },
      }),
    );
    // Repli des adresses propres (/settings, /games/...) : seules les
    // navigations de page (Accept: text/html) reçoivent index.html. Une route
    // d'API inconnue reste un 404 JSON, jamais une page HTML.
    app.get(/^\/(?!api(?:\/|$)).*/, (req, res, next) => {
      const accept = String(req.headers.accept || '');
      if (!accept.includes('text/html')) return next();
      res.setHeader('Cache-Control', 'no-cache');
      res.sendFile(path.join(webRoot, 'index.html'));
    });
  }

  app.use((req, res) => {
    res.status(404).json({ success: false, error: 'Route inconnue', code: 'not_found' });
  });

  // Erreurs survenues avant le routeur API (corps JSON trop volumineux ou
  // illisible, par exemple) : réponse JSON sans pile d'appels ni HTML.
  // eslint-disable-next-line no-unused-vars
  app.use((error, req, res, next) => {
    if (res.headersSent) return next(error);
    res.setHeader('Cache-Control', 'no-store');
    if (error?.type === 'entity.too.large') {
      return res.status(413).json({
        success: false,
        error: 'Requête trop volumineuse',
        code: 'payload_too_large',
      });
    }
    if (error?.type === 'entity.parse.failed' || error?.status === 400) {
      return res.status(400).json({
        success: false,
        error: 'Corps de requête JSON invalide',
        code: 'invalid_json',
      });
    }
    if (error?.status === 415) {
      return res.status(415).json({
        success: false,
        error: 'Format de requête non pris en charge',
        code: 'unsupported_media_type',
      });
    }
    console.error('[serveur] erreur non gérée :', error);
    return res.status(500).json({
      success: false,
      error: 'Erreur interne du serveur',
      code: 'internal_error',
    });
  });

  const server = http.createServer(app);
  const io = new Server(server, {
    cors: {
      origin: cors.socketOrigin,
      methods: ['GET', 'POST'],
      allowedHeaders: ['Authorization', 'Content-Type', 'Idempotency-Key'],
    },
    // Les navigateurs n'imposent pas le CORS aux WebSockets : on vérifie
    // aussi Origin à la poignée de main quand CORS_ORIGINS est restreint.
    allowRequest: cors.allowRequest,
  });

  // Chaque action de jeu exige un joueur authentifié. Le jeton est vérifié à
  // la connexion ; l'identifiant envoyé par le client n'est jamais cru.
  const realtime = attachRealtime({
    io,
    games,
    store,
    disconnectGraceMs: DISCONNECT_GRACE_MS,
  });

  // Abonnement Aviator : salle commune, état personnalisé (pari et solde).
  aviatorRealtime = createAviatorRealtime({
    io,
    engine: aviatorEngine,
    store,
  });

  // Démarre Aviator une fois les routes et la diffusion montées : les
  // premières écritures en base ont lieu immédiatement, sans attendre la
  // première connexion, et chaque transition est déjà diffusée.
  await aviatorRunner.boot();
  aviatorRunner.start();
  await virtualLeagueRunner.boot();
  virtualLeagueRunner.start();
  await lotoRunner.boot();
  lotoRunner.start();

  // Lots 3 : premier balayage au démarrage puis toutes les 60 secondes.
  await sweepLot3();
  const lot3SweepTimer = setInterval(sweepLot3, 60_000);
  if (typeof lot3SweepTimer.unref === 'function') lot3SweepTimer.unref();

  // Planificateur de l'agrégateur interne : rappels backend en attente,
  // rapprochement périodique et expiration des dépôts non payés. Sans effet
  // si l'agrégateur est désactivé ou incomplet (repli manuel).
  if (paymentsAggregator) paymentsAggregator.startScheduler();

  server.on('close', () => {
    clearInterval(lot3SweepTimer);
    aviatorRunner.dispose();
    virtualLeagueRunner.dispose();
    lotoRunner.dispose();
    aviatorRealtime?.dispose();
    realtime.dispose();
    games.dispose();
    apiRateLimit?.dispose();
    api.dispose?.();
    paymentsAggregator?.dispose();
  });

  return {
    app,
    server,
    io,
    store,
    games,
    aviator: aviatorEngine,
    aviatorRunner,
    aviatorRealtime,
    virtualLeague: virtualLeagueEngine,
    virtualLeagueRunner,
    lotoEngine,
    lotoRunner,
    kind,
    sms: smsSender,
    email: emailSender,
    smsLoginEnabled: allowSmsLogin,
    firebase: firebaseVerifier,
    sakitoo: sakitooClient,
    payments: paymentsProxy,
    paymentsAggregator,
    cors,
    rateLimit: apiRateLimit,
    webRoot,
  };
}

async function start() {
  // Le serveur lancé normalement n'expose jamais un code OTP au client.
  // L'option exposeCodes reste disponible uniquement pour les tests isolés.
  const built = await buildServer();
  const port = Number(process.env.PORT || 3000);

  if (built.kind === 'memory') {
    console.warn(
      '[DB] Aucune DATABASE_URL : stockage EN MÉMOIRE. ' +
        'Tout est perdu au redémarrage — à ne jamais utiliser pour un tournoi réel.',
    );
  } else {
    console.log('[DB] PostgreSQL connecté, schéma appliqué.');
  }

  if (built.sms) {
    console.log(`[SMS] fournisseur configuré : ${built.sms.name}`);
  } else {
    console.warn(
      '[SMS] aucun fournisseur configuré : /api/auth/request-code répondra ' +
        '503 en production (aucun code ne sera exposé).',
    );
  }

  if (built.email) {
    console.log(`[EMAIL] fournisseur configuré : ${built.email.name}`);
  } else {
    console.warn(
      '[EMAIL] aucun fournisseur configuré : /api/auth/request-email-code ' +
        'répondra 503 (configurez EMAIL_PROVIDER, par exemple brevo).',
    );
  }

  if (built.firebase?.enabled) {
    console.log(
      `[FIREBASE] connexion e-mail + mot de passe active (projet ${built.firebase.projectId}).`,
    );
  } else {
    console.log(
      '[FIREBASE] désactivé : connexion par code e-mail OTP. ' +
        'Renseignez FIREBASE_PROJECT_ID pour activer Firebase Authentication.',
    );
  }

  if (!built.smsLoginEnabled) {
    console.log('[SMS] connexion par SMS désactivée (connexion par e-mail active).');
  }

  if (built.sakitoo) {
    console.log(
      `[SAKITOO] connexion par téléphone active${built.sakitoo.testMode ? ' (clé de test : aucun SMS réel envoyé)' : ''}.`,
    );
  } else {
    console.log(
      '[SAKITOO] connexion par téléphone désactivée : renseignez SAKITOO_API_KEY pour l’activer.',
    );
  }

  if (built.paymentsAggregator) {
    const summary = built.paymentsAggregator.publicConfig();
    if (summary.ready) {
      console.log(
        `[PAYMENTS] agrégateur interne prêt (${summary.provider}, mode ${summary.mode}).`,
      );
    } else {
      const missing = [...summary.configErrors, ...summary.providerMissing];
      console.warn(
        `[PAYMENTS] agrégateur interne incomplet (${summary.provider || 'désactivé'}) : ` +
          `${missing.join(', ') || 'configuration manquante'} — repli Mobile Money manuel.`,
      );
    }
  }

  await new Promise((resolve) => built.server.listen(port, resolve));
  console.log(`WinnerLife backend à l'écoute sur le port ${port} (${built.kind})`);
  if (built.webRoot) {
    console.log(`[WEB] application web servie à la racine depuis ${built.webRoot}`);
  } else {
    console.log(
      '[WEB] aucun build web dans backend/public : API seule. ' +
        'Lancer build-web.bat pour servir aussi le site.',
    );
  }
  return built;
}

if (require.main === module) {
  start().catch((error) => {
    console.error('Démarrage impossible :', error);
    process.exitCode = 1;
  });
}

module.exports = { buildServer, start };
