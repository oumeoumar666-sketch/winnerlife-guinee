'use strict';

// Couche HTTP. Aucune règle métier ici : la validation d'argent et les
// écritures vivent dans src/store.js. Ce fichier ne fait que traduire
// requêtes → appels de store → réponses JSON.

const crypto = require('node:crypto');
const express = require('express');
const { ApiError, normalizePhone } = require('./store');
const casino = require('./casino');
const football = require('./football');
const jackpot = require('./jackpot');
const loto = require('./loto');
const virtualLeagueRules = require('./virtual_league');
const challenges = require('./challenges');
const pronostics = require('./pronostics');
const { toAutoCashoutCents } = require('./aviator');
const { loginSmsMessage } = require('./sms');
const {
  loginEmailSubject,
  loginEmailText,
  loginEmailHtml,
  linkEmailSubject,
  linkEmailText,
  linkEmailHtml,
} = require('./email');
const { SakitooError } = require('./sakitoo');
const { createFailureLimiter } = require('./rate_limit');
const { safeSecretEquals } = require('./security');
const {
  depositInstructions,
  publicPaymentConfig,
} = require('./payments');

function iso(value) {
  if (!value) return null;
  return value instanceof Date ? value.toISOString() : value;
}

/** Trace d'audit : jamais l'adresse e-mail complète dans le journal. */
function maskEmail(email) {
  const [local, domain] = String(email ?? '').split('@');
  if (!domain) return '•••';
  return `${local.slice(0, 1)}•••@${domain}`;
}

/** Trace d'audit : jamais le numéro complet dans le journal. */
function maskPhone(phone) {
  const text = String(phone ?? '');
  if (text.length < 6) return '•••';
  return `${text.slice(0, 3)}•••${text.slice(-2)}`;
}

function serializeTransaction(transaction) {
  return {
    id: transaction.id,
    kind: transaction.kind,
    amountGNF: transaction.amountGNF,
    status: transaction.status,
    reference: transaction.reference ?? null,
    createdAt: iso(transaction.createdAt),
    settledAt: iso(transaction.settledAt),
  };
}

/** Vue administrateur : ajoute le joueur et les coordonnées Mobile Money. */
function serializeAdminTransaction(transaction) {
  return {
    id: transaction.id,
    userId: transaction.userId,
    phone: transaction.phone ?? null,
    displayName: transaction.displayName ?? null,
    kind: transaction.kind,
    amountGNF: transaction.amountGNF,
    status: transaction.status,
    operator: transaction.operator ?? null,
    phoneNumber: transaction.phoneNumber ?? null,
    reference: transaction.reference ?? null,
    createdAt: iso(transaction.createdAt),
    settledAt: iso(transaction.settledAt),
  };
}

/** Vue interne (service de paiements) : identifiants et montants signés. */
function serializeInternalTransaction(transaction) {
  return {
    ...serializeTransaction(transaction),
    userId: transaction.userId ?? null,
    phoneNumber: transaction.phoneNumber ?? null,
    operator: transaction.operator ?? null,
  };
}

function serializePlayer(player) {
  return {
    id: player.id,
    phone: player.phone ?? null,
    email: player.email ?? null,
    displayName: player.displayName,
    balanceGNF: player.balanceGNF,
    kycStatus: player.kycStatus,
    blocked: Boolean(player.blocked),
    blockedReason: player.blockedReason ?? null,
    blockedAt: iso(player.blockedAt),
    createdAt: iso(player.createdAt),
  };
}

function serializeTournamentEntry(entry) {
  return {
    userId: entry.userId,
    displayName: entry.displayName,
    phone: entry.phone,
    balanceGNF: entry.balanceGNF,
    kycStatus: entry.kycStatus,
    paidTransactionId: entry.paidTransactionId ?? null,
    joinedAt: iso(entry.joinedAt),
  };
}

/** Réponse d'un pari : le détail stocké fait foi, même en cas de rejeu. */
function serializeCasinoBet(stored) {
  const payload = {
    success: true,
    ...stored.bet.details,
    duplicated: stored.duplicated,
    newBalanceGNF: stored.balanceGNF,
    transaction: stored.transaction
      ? serializeTransaction(stored.transaction)
      : null,
  };
  if (stored.jackpot !== undefined && stored.jackpot !== null) {
    payload.jackpot = stored.jackpot;
  }
  if (stored.jackpotTransaction) {
    payload.jackpotTransaction = serializeTransaction(stored.jackpotTransaction);
  }
  return payload;
}

/**
 * Vue publique d'une manche de Mines. Les positions des mines ne quittent le
 * serveur qu'une fois la manche perdue ; le gain potentiel est calculé ici à
 * partir de la mise stockée, jamais d'un montant envoyé par le client.
 */
function serializeMinesRound(
  bet,
  {
    transaction = null,
    jackpotTransaction = null,
    duplicated = false,
    balanceGNF = null,
  } = {},
) {
  const details = bet.details ?? {};
  const stakeGNF = bet.stakeGNF;
  const mines = Number(details.mines) || 3;
  const pickedCells = Array.isArray(details.pickedCells)
    ? [...details.pickedCells]
    : [];
  const picks = pickedCells.length;
  const status =
    details.status === 'won' || details.status === 'lost'
      ? details.status
      : 'active';
  const payload = {
    success: true,
    game: 'mines',
    roundId: bet.id,
    status,
    stakeGNF,
    mines,
    gridSize: casino.MINES_GRID_SIZE,
    pickedCells,
    lastReveal: details.lastReveal ?? null,
    multiplier: casino.minesCurrentMultiplier(stakeGNF, mines, picks),
    nextMultiplier:
      status === 'active'
        ? casino.minesNextMultiplier(stakeGNF, mines, picks)
        : null,
    currentPayoutGNF:
      status === 'active'
        ? casino.minesPayoutFor(stakeGNF, mines, picks)
        : status === 'won'
          ? bet.payoutGNF
          : 0,
    nextPayoutGNF:
      status === 'active'
        ? casino.minesNextPayout(stakeGNF, mines, picks)
        : 0,
    payoutGNF: status === 'won' ? bet.payoutGNF : 0,
    netGNF:
      status === 'won'
        ? bet.payoutGNF - stakeGNF
        : status === 'lost'
          ? -stakeGNF
          : 0,
    won: status === 'won',
    newBalanceGNF:
      balanceGNF == null ? bet.balanceAfterGNF : balanceGNF,
    duplicated: Boolean(duplicated),
    transaction: transaction ? serializeTransaction(transaction) : null,
    jackpot: details.jackpot ?? null,
  };
  if (jackpotTransaction) {
    payload.jackpotTransaction = serializeTransaction(jackpotTransaction);
  }
  if (status === 'lost') {
    payload.minePositions = Array.isArray(details.minePositions)
      ? [...details.minePositions]
      : [];
  }
  return payload;
}

/** Pari Aviator relu depuis la base (rejeu idempotent). */
function serializeStoredAviatorBet(bet) {
  if (!bet) return null;
  return {
    id: bet.id,
    stakeGNF: bet.stakeGNF,
    autoCashout:
      bet.autoCashoutCents == null ? null : bet.autoCashoutCents / 100,
    status: bet.status,
    cashoutMultiplier:
      bet.cashoutCents == null ? null : bet.cashoutCents / 100,
    payoutGNF: bet.payoutGNF ?? 0,
    jackpot: bet.jackpot ?? null,
  };
}

/**
 * Tirage Loto tel qu'exposé au public : l'empreinte de la graine est publiée
 * avant le tirage, la graine et les numéros ne le sont qu'après.
 */
function serializeLotoDraw(draw, { sales = null } = {}) {
  if (!draw) return null;
  const drawn = draw.status === 'drawn';
  const salesGNF = drawn
    ? draw.salesGNF
    : Math.max(0, Number(sales?.salesGNF ?? 0));
  const ticketsCount = drawn
    ? null
    : Math.max(0, Number(sales?.ticketsCount ?? 0));
  const prizePoolGNF = drawn
    ? draw.prizePoolGNF
    : draw.carryInGNF +
      Math.floor((salesGNF * loto.PRIZE_POOL_BPS) / 10000);
  return {
    id: draw.id,
    scheduledAt: iso(draw.scheduledAt),
    status: draw.status,
    drawnAt: iso(draw.drawnAt),
    seedHash: draw.seedHash,
    seed: drawn ? draw.seed : null,
    numbers:
      drawn && Array.isArray(draw.numbers) ? [...draw.numbers] : null,
    carryInGNF: draw.carryInGNF,
    salesGNF,
    ticketsCount,
    prizePoolGNF,
    paidGNF: drawn ? draw.paidGNF : 0,
    carryOutGNF: drawn ? draw.carryOutGNF : 0,
    tiers:
      drawn && Array.isArray(draw.tiers)
        ? draw.tiers.map((tier) => ({ ...tier }))
        : null,
  };
}

function serializeLotoTicket(ticket, draw = null) {
  if (!ticket) return null;
  return {
    id: ticket.id,
    drawId: ticket.drawId,
    numbers: [...(ticket.numbers ?? [])],
    stakeGNF: ticket.stakeGNF,
    status: ticket.status,
    matches: ticket.matches ?? 0,
    prizeGNF: ticket.prizeGNF ?? 0,
    createdAt: iso(ticket.createdAt),
    settledAt: iso(ticket.settledAt),
    draw: draw ? serializeLotoDraw(draw) : null,
  };
}

function serializeVirtualBet(bet) {
  if (!bet) return null;
  return {
    id: bet.id,
    roundId: bet.roundId,
    roundNumber: bet.roundNumber ?? null,
    matchId: bet.matchId,
    homeTeam: bet.homeTeam ?? null,
    awayTeam: bet.awayTeam ?? null,
    selection: bet.selection,
    selectionLabel:
      virtualLeagueRules.SELECTION_LABELS[bet.selection] ?? bet.selection,
    oddsMilli: bet.oddsMilli,
    odds: bet.oddsMilli / 1000,
    stakeGNF: bet.stakeGNF,
    status: bet.status,
    payoutGNF: bet.payoutGNF ?? 0,
    netGNF: bet.netGNF ?? 0,
    jackpot: bet.jackpot ?? null,
    createdAt: iso(bet.createdAt),
    settledAt: iso(bet.settledAt),
  };
}

function serializeTournament(tournament) {
  return {
    id: tournament.id,
    name: tournament.name,
    game: tournament.game,
    format: tournament.format,
    entryFeeGNF: tournament.entryFeeGnf,
    maxPlayers: tournament.maxPlayers,
    players: tournament.players,
    rounds: tournament.rounds,
    moveTimeMs: tournament.moveTimeMs,
    status: tournament.status,
    prizePoolGNF: tournament.prizePoolGnf,
    startsAt: iso(tournament.startsAt),
    createdAt: iso(tournament.createdAt),
  };
}

function serializeChallenge(challenge) {
  return challenges.serializeChallenge(challenge);
}

function serializePronosticContest(contest) {
  return pronostics.serializeContest(contest, {
    serializeMatch: football.serializeFootballMatch,
  });
}

function serializePronosticEntry(entry, options = {}) {
  return pronostics.serializeEntry(entry, options);
}

/** Dossier KYC exposé au joueur ou à l'administrateur : jamais la pièce jointe. */
function serializeKyc(submission) {
  if (!submission) return null;
  return {
    id: submission.id,
    userId: submission.userId,
    phone: submission.phone ?? null,
    email: submission.email ?? null,
    displayName: submission.displayName ?? null,
    status: submission.status,
    fullName: submission.fullName,
    dateOfBirth: submission.dateOfBirth,
    idType: submission.idType,
    idNumberLast4: submission.idNumberLast4,
    documentMimeType: submission.documentMimeType,
    rejectionReason: submission.rejectionReason ?? null,
    submittedAt: iso(submission.submittedAt),
    reviewedAt: iso(submission.reviewedAt),
  };
}

/** Configuration globale : vue administrateur (avec l'auteur de la dernière modification). */
function serializeAppConfig(config) {
  return {
    maintenanceEnabled: Boolean(config.maintenanceEnabled),
    maintenanceMessage: config.maintenanceMessage ?? null,
    announcement: config.announcement ?? '',
    communityEnabled: config.communityEnabled !== false,
    recentWinnersEnabled: config.recentWinnersEnabled !== false,
    games: { ...(config.games ?? {}) },
    updatedAt: iso(config.updatedAt),
    updatedBy: config.updatedBy ?? null,
  };
}

/** Configuration globale : vue publique, sans l'identité de l'administrateur. */
function serializePublicAppConfig(config) {
  return {
    maintenanceEnabled: Boolean(config.maintenanceEnabled),
    maintenanceMessage: config.maintenanceMessage ?? null,
    announcement: config.announcement ?? '',
    communityEnabled: config.communityEnabled !== false,
    recentWinnersEnabled: config.recentWinnersEnabled !== false,
    games: { ...(config.games ?? {}) },
    updatedAt: iso(config.updatedAt),
  };
}

/** URL versionnée de l'image d'une publicité (le numéro change à chaque mise à jour). */
function adImageUrl(ad) {
  if (!ad?.hasImage && !ad?.imageMime) return null;
  const stamp = ad.updatedAt ? new Date(ad.updatedAt).getTime() : 0;
  return `/ads/${encodeURIComponent(ad.id)}/image?v=${Number.isFinite(stamp) ? stamp : 0}`;
}

/** Publicité exposée au joueur : aucun octet d'image, seulement son URL contrôlée. */
function serializePublicAd(ad) {
  const hasImage = Boolean(ad.hasImage ?? ad.imageMime);
  return {
    id: ad.id,
    title: ad.title,
    body: ad.body,
    sortOrder: Number(ad.sortOrder ?? 0),
    hasImage,
    imageUrl: hasImage ? adImageUrl(ad) : null,
  };
}

/** URL versionnée de l'image côté administrateur (brouillons compris). */
function adminAdImageUrl(ad) {
  const stamp = ad.updatedAt ? new Date(ad.updatedAt).getTime() : 0;
  return `/admin/ads/${encodeURIComponent(ad.id)}/image?v=${Number.isFinite(stamp) ? stamp : 0}`;
}

/** Publicité vue administrateur (sans les octets de l'image). */
function serializeAd(ad) {
  const hasImage = Boolean(ad.hasImage ?? ad.imageMime);
  return {
    id: ad.id,
    title: ad.title,
    body: ad.body,
    active: ad.active !== false,
    sortOrder: Number(ad.sortOrder ?? 0),
    hasImage,
    imageMime: ad.imageMime ?? null,
    imageUrl: hasImage ? adImageUrl(ad) : null,
    adminImageUrl: hasImage ? adminAdImageUrl(ad) : null,
    createdAt: iso(ad.createdAt),
    updatedAt: iso(ad.updatedAt),
    updatedBy: ad.updatedBy ?? null,
  };
}

/** Envoie une image publicitaire avec un type contrôlé et sans reniflage. */
function sendAdImage(res, image, cacheControl) {
  const mimeType = String(image.mimeType ?? '').toLowerCase();
  if (!['image/jpeg', 'image/png', 'image/webp'].includes(mimeType)) {
    res.status(415).json({
      success: false,
      error: 'Type d’image non pris en charge',
      code: 'unsupported_ad_image',
    });
    return;
  }
  res.set('Content-Type', mimeType);
  res.set('Cache-Control', cacheControl);
  res.set('X-Content-Type-Options', 'nosniff');
  res.set('Content-Security-Policy', "default-src 'none'; sandbox");
  res.send(image.data);
}

/** Partie archivée telle qu'exposée dans la fiche joueur administrateur. */
function serializePlayerGame(game) {
  const toTimestamp = (value) => {
    if (value == null) return null;
    if (value instanceof Date) return value.toISOString();
    if (typeof value === 'number') return new Date(value).toISOString();
    return value;
  };
  return {
    id: game.id,
    game: game.game,
    whiteUserId: game.whiteUserId ?? null,
    blackUserId: game.blackUserId ?? null,
    whiteName: game.whiteName ?? null,
    blackName: game.blackName ?? null,
    resultStatus: game.resultStatus,
    resultReason: game.resultReason,
    winner: game.winner ?? null,
    moveCount: game.moveCount ?? 0,
    startedAt: toTimestamp(game.startedAt),
    finishedAt: toTimestamp(game.finishedAt),
    createdAt: toTimestamp(game.createdAt),
  };
}

function idempotencyKeyOf(req) {
  return req.get('idempotency-key') ?? req.body?.idempotencyKey ?? null;
}

/** Clé d'idempotence obligatoire pour toute action qui engage de l'argent. */
function requiredIdempotencyKeyOf(req) {
  const raw = idempotencyKeyOf(req);
  const key = typeof raw === 'string' ? raw.trim() : '';
  if (!key || key.length > 128) {
    throw new ApiError(
      'idempotency_required',
      'Clé d’idempotence requise pour enregistrer le pari',
    );
  }
  return key;
}

/** Entrée du journal d'audit : jamais le jeton, seulement son porteur déclaré. */
function serializeAuditEntry(entry) {
  return {
    id: entry.id,
    actor: entry.actor,
    action: entry.action,
    targetType: entry.targetType ?? null,
    targetId: entry.targetId ?? null,
    method: entry.method,
    path: entry.path,
    statusCode: entry.statusCode,
    details: entry.details ?? null,
    ip: entry.ip ?? null,
    userAgent: entry.userAgent ?? null,
    createdAt: iso(entry.createdAt),
  };
}

/**
 * @param {object} options
 * @param {object} options.store      couche de données (MemoryStore ou PostgresStore)
 * @param {string|null} options.adminToken jeton des routes d'administration
 * @param {boolean} options.exposeCodes   option réservée aux tests du backend
 * @param {object|null} options.sms       expéditeur SMS (null = non configuré)
 * @param {object|null} options.email     expéditeur e-mail (null = non configuré)
 * @param {boolean} options.smsLoginEnabled  connexion par SMS autorisée
 * @param {object|null} options.firebase  vérificateur Firebase Auth (null = désactivé)
 * @param {object|null} options.firebasePublicConfig configuration publique Firebase
 */
function createApi({
  store,
  adminToken = null,
  exposeCodes = false,
  devCodes = false,
  sms = null,
  email = null,
  smsLoginEnabled = true,
  smsBlockedMessage = 'Connexion indisponible. Réessayez par e-mail.',
  aviator = null,
  // Ligue virtuelle WinnerLife et moteur de calendrier Loto (optionnels pour
  // les tests qui ne montent que le routeur HTTP).
  virtualLeague = null,
  lotoEngine = null,
  // Prévient la diffusion temps réel après une mise ou un encaissement.
  // Facultatif : sans hub, l'API HTTP reste entièrement fonctionnelle.
  notifyAviator = null,
  firebase = null,
  firebasePublicConfig = null,
  // Client Sakitoo SMS (connexion / inscription par téléphone + liaison du
  // numéro). Null quand SAKITOO_API_KEY n'est pas configurée : les routes
  // /auth/phone/... répondent 503 et la connexion par e-mail reste active.
  sakitoo = null,
  // Proxy vers le service Python d'IA autonome (voir src/ai_proxy.js).
  // Null quand AI_SERVICE_URL n'est pas configuré : les routes /admin/ai
  // répondent alors 503 ai_disabled.
  ai = null,
  // Proxy vers le service Python d'agrégation de paiements (payments/).
  // Null quand PAYMENTS_SERVICE_URL n'est pas configuré : les dépôts et
  // retraits restent en flux manuel et /admin/payments répond 503.
  payments = null,
  // Jeton partagé avec le service Python (PAYMENTS_SERVICE_TOKEN) : protège
  // les routes internes /internal/payments/... appelées par l'agrégateur.
  paymentsServiceToken = null,
  // Gestionnaire des parties (échecs) : requis pour ouvrir la partie d'un défi
  // accepté. Null dans les tests qui ne montent que le routeur HTTP.
  games = null,
  // Verrouillage des échecs d'authentification : `false` désactive les
  // compteurs, un objet `{ windowMs, max }` les ajuste.
  authRateLimit = undefined,
  adminRateLimit = undefined,
}) {
  const router = express.Router();

  // Aucune réponse JSON de l'API (soldes, jetons, données personnelles) ne
  // doit rester dans le cache d'un navigateur ou d'un proxy. Le routeur étant
  // aussi monté à la racine pour les alias historiques, on cible uniquement
  // les chemins d'API : les assets du build web gardent leur cache normal.
  // (Même liste que API_PATH_SEGMENTS dans server.js.)
  const API_ROOT_SEGMENTS = new Set([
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
  const isApiRequest = (req) => {
    const base = String(req.baseUrl || '');
    if (base === '/api' || base.endsWith('/api')) return true;
    const first = String(req.path || '/').split('/')[1] || '';
    return API_ROOT_SEGMENTS.has(first);
  };
  router.use((req, res, next) => {
    if (isApiRequest(req)) res.set('Cache-Control', 'no-store');
    next();
  });

  // Plafonds d'échecs par adresse IP : un usage normal n'est jamais compté,
  // seules les tentatives ratées (jeton admin invalide, code OTP faux)
  // remplissent le compteur.
  const adminFailures =
    adminRateLimit === false
      ? null
      : createFailureLimiter({
          windowMs: 15 * 60 * 1000,
          max: 10,
          ...(adminRateLimit ?? {}),
        });
  const authFailures =
    authRateLimit === false
      ? null
      : createFailureLimiter({
          windowMs: 10 * 60 * 1000,
          max: 50,
          ...(authRateLimit ?? {}),
        });

  const tooManyAttempts = (res, retryAfter, message) => {
    if (retryAfter) res.setHeader('Retry-After', String(retryAfter));
    return res.status(429).json({
      success: false,
      error: message,
      code: 'too_many_attempts',
    });
  };

  /** Refuse une vérification de code si cette IP a déjà échoué trop souvent. */
  const guardAuthAttempts = (req, res, next) => {
    if (!authFailures) return next();
    const state = authFailures.check(req);
    if (state.blocked) {
      return tooManyAttempts(
        res,
        state.retryAfter,
        'Trop de tentatives. Réessayez dans quelques minutes.',
      );
    }
    return next();
  };

  /** Note un échec de code (seuls les codes faux sont comptés). */
  const noteAuthFailure = (req, error) => {
    if (!authFailures) return;
    if (
      error instanceof ApiError &&
      (error.code === 'invalid_code' || error.code === 'too_many_attempts')
    ) {
      authFailures.fail(req);
    }
  };

  const announceAviator = (payload) => {
    if (typeof notifyAviator !== 'function') return;
    try {
      const result = notifyAviator(payload);
      if (result && typeof result.catch === 'function') {
        result.catch((error) =>
          console.error('[aviator] diffusion temps réel :', error),
        );
      }
    } catch (error) {
      console.error('[aviator] diffusion temps réel :', error);
    }
  };

  const requireAuth = async (req, res, next) => {
    try {
      const header = req.get('authorization') ?? '';
      const token = header.toLowerCase().startsWith('bearer ')
        ? header.slice(7).trim()
        : null;
      const user = await store.findUserByToken(token);
      if (!user) {
        return res.status(401).json({
          success: false,
          error: 'Authentification requise',
          code: 'unauthorized',
        });
      }
      if (user.blocked) {
        return res.status(403).json({
          success: false,
          error: 'Ce compte est bloqué. Contactez le support.',
          code: 'account_blocked',
        });
      }
      req.user = user;
      return next();
    } catch (error) {
      return next(error);
    }
  };

  /** Identifie le joueur s'il fournit un jeton valide, sans l'exiger. */
  const optionalAuth = async (req, res, next) => {
    try {
      const header = req.get('authorization') ?? '';
      const token = header.toLowerCase().startsWith('bearer ')
        ? header.slice(7).trim()
        : null;
      if (!token) return next();
      const user = await store.findUserByToken(token);
      if (user && !user.blocked) req.user = user;
      return next();
    } catch (error) {
      return next(error);
    }
  };

  const requireSelf = (req, res, next) => {
    if (req.params.userId && req.params.userId !== req.user.id) {
      return res.status(403).json({
        success: false,
        error: 'Accès refusé : ce portefeuille n\'est pas le vôtre',
        code: 'forbidden',
      });
    }
    return next();
  };

  const requireAdmin = (req, res, next) => {
    if (!adminToken) {
      return res.status(503).json({
        success: false,
        error: 'Administration désactivée (ADMIN_TOKEN non configuré)',
        code: 'admin_disabled',
      });
    }
    if (adminFailures) {
      const state = adminFailures.check(req);
      if (state.blocked) {
        return tooManyAttempts(
          res,
          state.retryAfter,
          'Trop de tentatives administrateur. Réessayez plus tard.',
        );
      }
    }
    const provided = String(req.get('x-admin-token') ?? '');
    if (!safeSecretEquals(provided, adminToken)) {
      adminFailures?.fail(req);
      return res.status(403).json({
        success: false,
        error: 'Jeton administrateur invalide',
        code: 'forbidden',
      });
    }
    adminFailures?.reset(req);
    return next();
  };

  const adminActor = (req) => {
    // L'en-tête HTTP est limité à l'ASCII : l'application l'envoie encodé en
    // pourcentage, ce qui préserve les accents. Un client qui envoie du texte
    // brut reste accepté.
    const raw = String(req.get('x-admin-actor') ?? '').trim();
    let declared = raw;
    if (raw.includes('%')) {
      try {
        declared = decodeURIComponent(raw);
      } catch {
        declared = raw;
      }
    }
    return [...(declared || 'admin')
      .replace(/[\u0000-\u001f\u007f]/g, ' ')]
      .slice(0, 80)
      .join('');
  };

  /**
   * Prépare une entrée d'audit pour une route d'administration. La route doit
   * appeler `recordAudit` avant d'envoyer sa réponse : une confirmation ne peut
   * pas réussir sans trace. Le gestionnaire d'erreurs écrit aussi les échecs.
   */
  const auditAdmin = (
    action,
    targetType,
    {
      targetId = (req) => req.params?.id ?? null,
      details = null,
    } = {},
  ) => {
    return (req, res, next) => {
      res.locals.audit = {
        action,
        targetType,
        targetId: targetId(req) ?? null,
        actor: adminActor(req),
        details,
      };
      next();
    };
  };

  const recordAudit = async (
    req,
    res,
    { details = undefined, statusCode = undefined } = {},
  ) => {
    const meta = res.locals.audit;
    if (!meta) return null;
    try {
      return await store.recordAdminAudit({
        actor: meta.actor,
        action: meta.action,
        targetType: meta.targetType,
        targetId: meta.targetId,
        method: req.method,
        path: req.originalUrl,
        statusCode: statusCode ?? res.statusCode,
        details: details === undefined ? meta.details : details,
        ip: req.ip ?? null,
        userAgent: req.get('user-agent') ?? null,
      });
    } catch (error) {
      // Le journal ne doit jamais bloquer une opération métier déjà validée.
      console.error('[audit] écriture impossible :', error.message);
      return null;
    }
  };

  // --- Pilotage global : maintenance et activation des jeux ---------------
  //
  // Les réglages viennent de Gestion WinnerLife (table `app_settings`). Les
  // routes publiques de configuration restent accessibles pendant une
  // maintenance pour que l'application joueur puisse afficher le message ;
  // l'administration n'est jamais bloquée.

  const PUBLIC_DURING_MAINTENANCE = new Set([
    '/health',
    '/auth/config',
    '/settings/public',
    '/stats/public',
    '/ads',
    '/payments/config',
    '/football/config',
    '/casino/config',
    '/casino/jackpot',
    '/casino/loto/state',
    '/challenges/config',
    '/pronostics/config',
    '/pronostics',
  ]);

  router.use(async (req, res, next) => {
    try {
      if (req.path === '/admin' || req.path.startsWith('/admin/')) return next();
      // Les rappels internes de l'agrégateur de paiements (protégés par leur
      // propre jeton de service) doivent aboutir même en maintenance, sinon
      // un dépôt payé pendant la maintenance ne serait jamais crédité.
      if (req.path.startsWith('/internal/payments/')) return next();
      if (
        req.method === 'GET' &&
        (PUBLIC_DURING_MAINTENANCE.has(req.path) ||
          req.path.startsWith('/ads/'))
      ) {
        return next();
      }
      const config = await store.getAppConfig();
      if (!config.maintenanceEnabled) return next();
      return res.status(503).json({
        success: false,
        error:
          config.maintenanceMessage ||
          'L’application est momentanément en maintenance.',
        code: 'maintenance',
      });
    } catch (error) {
      return next(error);
    }
  });

  const GAME_LABELS = {
    football: 'Paris sportifs',
    roulette: 'Roulette',
    slots: 'Machines à sous',
    aviator: 'Aviator',
    mines: 'Mines',
    plinko: 'Plinko',
    wheel: 'Roue de la fortune',
    penalty: 'Penalty Kick',
    virtual: 'Ligue WinnerLife',
    loto: 'Loto / Tombola',
    jackpot: 'Jackpot progressif',
    chess: 'Échecs',
    tournaments: 'Tournois',
    challenges: 'Défis 1v1',
    pronostics: 'Concours de pronostics',
  };

  /** Refuse l'action quand l'administrateur a désactivé le jeu concerné. */
  const requireGame = (key) => async (req, res, next) => {
    try {
      const config = await store.getAppConfig();
      // La configuration est attachée à la requête : les routes de jeu
      // savent ainsi si la cagnotte du jackpot progressif est active.
      req.appConfig = config;
      if (config.games && config.games[key] === false) {
        return res.status(403).json({
          success: false,
          error: `${GAME_LABELS[key] ?? 'Ce jeu'} est temporairement désactivé.`,
          code: 'game_disabled',
          game: key,
        });
      }
      return next();
    } catch (error) {
      return next(error);
    }
  };

  /** Le jackpot n'est alimenté et gagné que si l'admin l'a activé. */
  const jackpotEnabledFor = (req) =>
    Boolean(req.appConfig?.games?.jackpot);

  router.get('/health', (req, res) => {
    res.json({
      success: true,
      storage: store.constructor.name,
      sms: sms?.name ?? 'none',
      email: email?.name ?? 'none',
      firebase: firebase?.enabled ? firebase.projectId : 'none',
      // Indique seulement si l'agrégateur de paiements est configuré côté
      // backend (PAYMENTS_SERVICE_URL + PAYMENTS_SERVICE_TOKEN), sans secret.
      payments: paymentsConfigured() ? 'configured' : 'disabled',
      smsLoginEnabled: Boolean(smsLoginEnabled),
      devCodes,
      time: new Date().toISOString(),
    });
  });

  // --- Configuration publique de la connexion -----------------------------

  router.get('/auth/config', (req, res) => {
    res.json({
      success: true,
      // La connexion par e-mail remplace le SMS, trop coûteux.
      emailLoginEnabled: true,
      smsLoginEnabled: Boolean(smsLoginEnabled),
      smsBlockedMessage,
      codeLength: 6,
      // Connexion / inscription par téléphone via Sakitoo SMS. Désactivée
      // tant que SAKITOO_API_KEY n'est pas configurée côté backend.
      phoneLoginEnabled: Boolean(sakitoo),
      phoneProvider: sakitoo ? 'sakitoo' : null,
      phoneCodeLength: sakitoo?.codeLength ?? 6,
      // Firebase Authentication est optionnel : tant que le projet n'est pas
      // configuré, l'application conserve la connexion par code OTP.
      firebaseLoginEnabled: Boolean(firebase?.enabled),
      firebase: firebase?.enabled ? firebasePublicConfig : null,
    });
  });

  // Réglages globaux décidés par l'administration : l'application joueur les
  // lit au démarrage pour afficher l'annonce, un éventuel bandeau de
  // maintenance et masquer/désactiver les jeux fermés. Aucune donnée sensible.
  router.get('/settings/public', async (req, res, next) => {
    try {
      const config = await store.getAppConfig();
      res.json({ success: true, ...serializePublicAppConfig(config) });
    } catch (error) {
      next(error);
    }
  });

  // Preuve sociale publique : nombre de joueurs, paris et gains réels, avec
  // les derniers gains abrégés (prénom + initiale, aucun contact). Aucun
  // chiffre n'est simulé : la page se rabat sur ses arguments de confiance
  // quand la communauté est encore vide.
  router.get('/stats/public', async (req, res, next) => {
    try {
      const stats = await store.getPublicStats();
      res.set('Cache-Control', 'no-store');
      res.json({ success: true, ...stats });
    } catch (error) {
      next(error);
    }
  });

  // --- Publicités publiques (image et texte) ------------------------------
  //
  // Seules les publicités actives sont exposées. L'image est servie par une
  // route dédiée avec un type contrôlé (JPEG, PNG ou WebP) ; une publicité
  // désactivée ne laisse fuiter ni son texte ni son image.

  router.get('/ads', async (req, res, next) => {
    try {
      const ads = await store.listAds({ activeOnly: true });
      res.json({ success: true, ads: ads.map(serializePublicAd) });
    } catch (error) {
      next(error);
    }
  });

  router.get('/ads/:id/image', async (req, res, next) => {
    try {
      const image = await store.getAdImage(req.params.id, { activeOnly: true });
      sendAdImage(res, image, 'public, max-age=300');
    } catch (error) {
      next(error);
    }
  });

  // --- Authentification par e-mail ----------------------------------------

  router.post('/auth/request-email-code', async (req, res, next) => {
    try {
      const realSender = email && email.name !== 'dev' ? email : null;
      const allowDev =
        process.env.NODE_ENV !== 'production' &&
        process.env.EMAIL_DEV_MODE === '1';
      if (!realSender && !exposeCodes && !allowDev) {
        return res.status(503).json({
          success: false,
          error: 'Envoi d’e-mail indisponible. Réessayez plus tard.',
          code: 'email_unavailable',
        });
      }

      const { email: address, code } = await store.requestEmailLoginCode(
        req.body?.email,
      );

      if (realSender) {
        try {
          await realSender.send({
            to: address,
            subject: loginEmailSubject(),
            text: loginEmailText(code),
            html: loginEmailHtml(code),
          });
        } catch (error) {
          console.error('[email] envoi impossible :', error.message);
          return res.status(502).json({
            success: false,
            error: 'L’e-mail n’a pas pu être envoyé. Réessayez dans un instant.',
            code: 'email_send_failed',
          });
        }
      }

      try {
        await store.recordAdminAudit({
          actor: 'système',
          action: 'auth.email_requested',
          targetType: 'auth',
          targetId: maskEmail(address),
          method: 'POST',
          path: '/auth/request-email-code',
          statusCode: 200,
          details: { email: maskEmail(address), channel: 'EMAIL' },
        });
      } catch (error) {
        console.error('[audit] notification e-mail impossible :', error.message);
      }

      const response = {
        success: true,
        email: address,
        message: realSender ? 'Code envoyé par e-mail' : 'Mode test backend',
      };
      if ((exposeCodes || allowDev) && !realSender) response.devCode = code;
      res.json(response);
    } catch (error) {
      next(error);
    }
  });

  router.post('/auth/verify-email-code', guardAuthAttempts, async (req, res, next) => {
    try {
      const result = await store.verifyEmailLoginCode(
        req.body?.email,
        req.body?.code,
      );
      res.json({ success: true, ...result });
    } catch (error) {
      noteAuthFailure(req, error);
      next(error);
    }
  });

  // --- Connexion, inscription et liaison par téléphone (Sakitoo SMS) -------
  //
  // La clé Sakitoo ne vit que sur le serveur. L'application demande un code
  // (challengeId), puis le vérifie : le backend confirme le code auprès de
  // Sakitoo avant de créer/ouvrir la session. Aucun code n'est stocké ici.
  // Un numéro inconnu crée automatiquement un compte (inscription).

  const PHONE_RESEND_COOLDOWN_MS = 30 * 1000;

  const recordAuthAudit = async ({ action, targetId, auditPath, details }) => {
    try {
      await store.recordAdminAudit({
        actor: 'système',
        action,
        targetType: 'auth',
        targetId,
        method: 'POST',
        path: auditPath,
        statusCode: 200,
        details,
      });
    } catch (error) {
      console.error('[audit] événement de connexion non journalisé :', error.message);
    }
  };

  const smsUnavailable = (res) =>
    res.status(503).json({
      success: false,
      error: 'Le service SMS est momentanément indisponible. Réessayez plus tard.',
      code: 'sms_unavailable',
    });

  /**
   * Traduit une erreur Sakitoo en réponse HTTP neutre. La clé et les détails
   * techniques restent côté serveur ; le message fournisseur n'est pas relayé.
   */
  const sendSakitooFailure = (res, error, action) => {
    const status = Number(error.status) || 0;
    const code = error.code ?? null;
    const retryAfter = error.retryAfter ?? null;
    if (
      status === 429 ||
      ['RATE_LIMIT', 'RATE_LIMIT_DAY', 'OTP_PHONE_LIMIT', 'OTP_PHONE_LOCKED'].includes(code)
    ) {
      if (retryAfter) res.setHeader('Retry-After', String(retryAfter));
      let message = 'Trop de demandes de code. Réessayez dans un instant.';
      let outCode = 'too_many_requests';
      if (code === 'OTP_PHONE_LOCKED') {
        message = 'Trop de tentatives pour ce numéro. Réessayez dans quelques minutes.';
        outCode = 'otp_phone_locked';
      } else if (code === 'OTP_PHONE_LIMIT') {
        message = 'Trop de codes demandés pour ce numéro. Réessayez dans quelques minutes.';
        outCode = 'otp_phone_limit';
      } else if (code === 'RATE_LIMIT_DAY') {
        message =
          'La limite quotidienne de SMS est atteinte. Réessayez demain ou utilisez la connexion par e-mail.';
        outCode = 'sms_daily_limit';
      }
      return res.status(429).json({
        success: false,
        error: message,
        code: outCode,
        ...(retryAfter ? { retryAfter } : {}),
      });
    }
    if (status === 400 && code === 'PHONE_INVALID') {
      return res.status(400).json({
        success: false,
        error: 'Numéro de téléphone invalide.',
        code: 'invalid_phone',
      });
    }
    if (status === 422) {
      console.warn(`[sakitoo] ${action} : envoi refusé (HTTP 422, ${code ?? 'SEND_FAILED'})`);
      return res.status(502).json({
        success: false,
        error: 'Le SMS n’a pas pu être envoyé. Réessayez dans un instant.',
        code: 'sms_send_failed',
      });
    }
    console.warn(
      `[sakitoo] ${action} : service indisponible (${status ? `HTTP ${status}` : 'réseau'}, ${code ?? 'inconnu'})`,
    );
    return smsUnavailable(res);
  };

  const sendPhoneChallenge = async (
    req,
    res,
    { purpose, userId = null, auditPath },
  ) => {
    if (!sakitoo) return smsUnavailable(res);
    const phone = normalizePhone(req.body?.phone);

    if (purpose === 'login') {
      const existing = await store.findUserByPhone(phone);
      if (existing?.blocked) {
        throw new ApiError(
          'account_blocked',
          'Ce compte est bloqué. Contactez le support.',
          403,
        );
      }
    } else {
      if (req.user.linkedPhone === phone) {
        throw new ApiError(
          'phone_already_linked',
          'Ce numéro est déjà associé à votre compte.',
          400,
        );
      }
      if (req.user.linkedPhone) {
        throw new ApiError(
          'phone_already_linked',
          'Un autre numéro est déjà associé à votre compte.',
          409,
        );
      }
      const owner = await store.findUserByPhone(phone);
      if (owner && owner.id !== req.user.id) {
        throw new ApiError(
          'phone_in_use',
          'Ce numéro est déjà associé à un autre compte.',
          409,
        );
      }
    }

    // Délai de renvoi local (Sakitoo applique aussi le sien, ~30 s).
    const latest = await store.latestPhoneOtpForPhone(phone);
    if (latest && latest.purpose === purpose) {
      const elapsed = Date.now() - new Date(latest.createdAt).getTime();
      const sameOwner = purpose === 'login' || latest.userId === userId;
      if (sameOwner && elapsed >= 0 && elapsed < PHONE_RESEND_COOLDOWN_MS) {
        const waitSeconds = Math.max(
          1,
          Math.ceil((PHONE_RESEND_COOLDOWN_MS - elapsed) / 1000),
        );
        res.setHeader('Retry-After', String(waitSeconds));
        return res.status(429).json({
          success: false,
          error:
            'Un code vient d’être envoyé. Patientez quelques secondes avant de redemander.',
          code: 'too_many_requests',
          retryAfter: waitSeconds,
        });
      }
    }

    let sent;
    try {
      sent = await sakitoo.sendOtp(phone, {
        idempotencyKey: crypto.randomUUID(),
      });
    } catch (error) {
      if (error instanceof SakitooError) {
        return sendSakitooFailure(res, error, `${purpose}_send`);
      }
      throw error;
    }

    const challenge = await store.createPhoneOtpChallenge({
      userId,
      purpose,
      phone,
      provider: 'sakitoo',
      providerOtpId: sent.otpId,
      expiresAt: new Date(Date.now() + sent.expiresIn * 1000),
    });

    await recordAuthAudit({
      action:
        purpose === 'login'
          ? 'auth.phone_requested'
          : 'auth.phone_link_requested',
      targetId: maskPhone(phone),
      auditPath,
      details: {
        phone: maskPhone(phone),
        channel: 'SAKITOO_SMS',
        test: sent.test === true,
      },
    });

    return res.json({
      success: true,
      challengeId: challenge.id,
      phone,
      expiresIn: sent.expiresIn,
      codeLength: sakitoo.codeLength,
      maxAttempts: sent.maxAttempts,
      message: 'Code envoyé par SMS',
      ...(sent.test ? { testMode: true } : {}),
    });
  };

  const verifyPhoneChallenge = async (res, { req, challenge }) => {
    if (!sakitoo) {
      smsUnavailable(res);
      return null;
    }
    if (challenge.consumedAt) {
      res.status(400).json({
        success: false,
        error: 'Ce code a déjà été utilisé. Demandez un nouveau code.',
        code: 'code_already_used',
      });
      return null;
    }
    if (new Date(challenge.expiresAt).getTime() <= Date.now()) {
      await store.consumePhoneOtpChallenge(challenge.id);
      res.status(400).json({
        success: false,
        error: 'Ce code a expiré. Demandez un nouveau code.',
        code: 'code_expired',
      });
      return null;
    }
    const code = String(req.body?.code ?? '').trim();
    const expectedLength = Number(sakitoo.codeLength) || 6;
    if (!new RegExp(`^\\d{${expectedLength}}$`).test(code)) {
      res.status(400).json({
        success: false,
        error: 'Code incorrect.',
        code: 'invalid_code',
      });
      return null;
    }

    let result;
    try {
      result = await sakitoo.verifyOtp(challenge.providerOtpId, code);
    } catch (error) {
      if (error instanceof SakitooError) {
        sendSakitooFailure(res, error, 'verify');
        return null;
      }
      throw error;
    }

    if (!result.valid) {
      const reason = result.reason ?? null;
      if (reason === 'expire') {
        await store.consumePhoneOtpChallenge(challenge.id);
        res.status(400).json({
          success: false,
          error: 'Ce code a expiré. Demandez un nouveau code.',
          code: 'code_expired',
        });
        return null;
      }
      if (reason === 'deja_utilise') {
        await store.consumePhoneOtpChallenge(challenge.id);
        res.status(400).json({
          success: false,
          error: 'Ce code a déjà été utilisé. Demandez un nouveau code.',
          code: 'code_already_used',
        });
        return null;
      }
      if (reason === 'trop_d_essais') {
        await store.consumePhoneOtpChallenge(challenge.id);
        res.setHeader('Retry-After', '900');
        res.status(429).json({
          success: false,
          error:
            'Trop de tentatives. Demandez un nouveau code dans quelques minutes.',
          code: 'too_many_attempts',
          retryAfter: 900,
        });
        return null;
      }
      const attemptsLeft = Number.isInteger(result.attemptsLeft)
        ? result.attemptsLeft
        : null;
      res.status(400).json({
        success: false,
        error:
          attemptsLeft === 0
            ? 'Code incorrect. Demandez un nouveau code.'
            : 'Code incorrect.',
        code: 'invalid_code',
        ...(attemptsLeft !== null ? { attemptsLeft } : {}),
      });
      return null;
    }

    const consumed = await store.consumePhoneOtpChallenge(challenge.id);
    if (!consumed) {
      res.status(400).json({
        success: false,
        error: 'Ce code a déjà été utilisé. Demandez un nouveau code.',
        code: 'code_already_used',
      });
      return null;
    }
    return { phone: challenge.phone };
  };

  router.post('/auth/phone/request-code', async (req, res, next) => {
    try {
      await sendPhoneChallenge(req, res, {
        purpose: 'login',
        auditPath: '/auth/phone/request-code',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/auth/phone/verify-code', async (req, res, next) => {
    try {
      if (!sakitoo) return smsUnavailable(res);
      const challengeId = String(req.body?.challengeId ?? '').trim();
      const challenge = challengeId
        ? await store.getPhoneOtpChallenge(challengeId)
        : null;
      if (!challenge || challenge.purpose !== 'login') {
        return res.status(400).json({
          success: false,
          error: 'Demande de code introuvable. Demandez un nouveau code.',
          code: 'challenge_not_found',
        });
      }
      const verified = await verifyPhoneChallenge(res, { req, challenge });
      if (!verified) return undefined;

      const result = await store.completePhoneLogin(verified.phone);
      await recordAuthAudit({
        action: 'auth.phone_login',
        targetId: maskPhone(verified.phone),
        auditPath: '/auth/phone/verify-code',
        details: {
          phone: maskPhone(verified.phone),
          channel: 'SAKITOO_SMS',
          newAccount: result.isNewAccount === true,
        },
      });
      return res.json({ success: true, provider: 'sakitoo', ...result });
    } catch (error) {
      return next(error);
    }
  });

  // Rattachement d'un numéro (ou d'une adresse e-mail) à un compte déjà
  // connecté. La vérification prouve la possession AVANT toute écriture.

  router.post(
    '/auth/phone/link/request-code',
    requireAuth,
    async (req, res, next) => {
      try {
        await sendPhoneChallenge(req, res, {
          purpose: 'link_phone',
          userId: req.user.id,
          auditPath: '/auth/phone/link/request-code',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/auth/phone/link/verify-code',
    requireAuth,
    async (req, res, next) => {
      try {
        if (!sakitoo) return smsUnavailable(res);
        const challengeId = String(req.body?.challengeId ?? '').trim();
        const challenge = challengeId
          ? await store.getPhoneOtpChallenge(challengeId)
          : null;
        if (
          !challenge ||
          challenge.purpose !== 'link_phone' ||
          challenge.userId !== req.user.id
        ) {
          return res.status(400).json({
            success: false,
            error: 'Demande de code introuvable. Demandez un nouveau code.',
            code: 'challenge_not_found',
          });
        }
        const verified = await verifyPhoneChallenge(res, { req, challenge });
        if (!verified) return undefined;

        const linked = await store.linkPhoneToUser({
          userId: req.user.id,
          phone: verified.phone,
        });
        await recordAuthAudit({
          action: 'auth.phone_linked',
          targetId: maskPhone(linked.phone),
          auditPath: '/auth/phone/link/verify-code',
          details: { phone: maskPhone(linked.phone) },
        });
        return res.json({
          success: true,
          userId: linked.userId,
          phone: linked.phone,
          email: linked.email ?? null,
        });
      } catch (error) {
        return next(error);
      }
    },
  );

  router.post(
    '/auth/email/link/request-code',
    requireAuth,
    async (req, res, next) => {
      try {
        const realSender = email && email.name !== 'dev' ? email : null;
        const allowDev =
          process.env.NODE_ENV !== 'production' &&
          process.env.EMAIL_DEV_MODE === '1';
        if (!realSender && !exposeCodes && !allowDev) {
          return res.status(503).json({
            success: false,
            error: 'Envoi d’e-mail indisponible. Réessayez plus tard.',
            code: 'email_unavailable',
          });
        }

        const { email: address, code } = await store.requestEmailLinkCode(
          req.user.id,
          req.body?.email,
        );

        if (realSender) {
          try {
            await realSender.send({
              to: address,
              subject: linkEmailSubject(),
              text: linkEmailText(code),
              html: linkEmailHtml(code),
            });
          } catch (error) {
            console.error(
              '[email] envoi du code de liaison impossible :',
              error.message,
            );
            return res.status(502).json({
              success: false,
              error:
                'L’e-mail n’a pas pu être envoyé. Réessayez dans un instant.',
              code: 'email_send_failed',
            });
          }
        }

        await recordAuthAudit({
          action: 'auth.email_link_requested',
          targetId: maskEmail(address),
          auditPath: '/auth/email/link/request-code',
          details: { email: maskEmail(address), channel: 'EMAIL' },
        });

        const response = {
          success: true,
          email: address,
          message: realSender
            ? 'Code envoyé par e-mail'
            : 'Mode test backend',
        };
        if ((exposeCodes || allowDev) && !realSender) response.devCode = code;
        return res.json(response);
      } catch (error) {
        return next(error);
      }
    },
  );

  router.post(
    '/auth/email/link/verify-code',
    guardAuthAttempts,
    requireAuth,
    async (req, res, next) => {
      try {
        const result = await store.verifyEmailLinkCode(
          req.user.id,
          req.body?.email,
          req.body?.code,
        );
        await recordAuthAudit({
          action: 'auth.email_linked',
          targetId: maskEmail(result.email),
          auditPath: '/auth/email/link/verify-code',
          details: { email: maskEmail(result.email) },
        });
        return res.json({
          success: true,
          userId: result.userId,
          email: result.email,
        });
      } catch (error) {
        noteAuthFailure(req, error);
        return next(error);
      }
    },
  );

  // --- Authentification Firebase (e-mail + mot de passe) -------------------
  //
  // Le client obtient un jeton d'identité auprès de Firebase, puis l'échange
  // ici contre une session WinnerLife. Le backend vérifie la signature, le
  // projet, l'expiration et l'adresse vérifiée avant toute écriture.
  router.post('/auth/firebase', async (req, res, next) => {
    try {
      if (!firebase?.enabled) {
        return res.status(503).json({
          success: false,
          error: 'La connexion Firebase n’est pas configurée.',
          code: 'firebase_unavailable',
        });
      }

      const identity = await firebase.verify(req.body?.idToken);
      const result = await store.loginWithFirebase(identity);

      try {
        await store.recordAdminAudit({
          actor: 'système',
          action: 'auth.firebase_login',
          targetType: 'auth',
          targetId: maskEmail(result.email),
          method: 'POST',
          path: '/auth/firebase',
          statusCode: 200,
          details: {
            email: maskEmail(result.email),
            channel: 'FIREBASE',
            firebaseProject: identity.projectId,
          },
        });
      } catch (error) {
        console.error('[audit] connexion Firebase non journalisée :', error.message);
      }

      return res.json({
        success: true,
        provider: 'firebase',
        ...result,
      });
    } catch (error) {
      return next(error);
    }
  });

  // --- Authentification par SMS (conservée, désactivable) -----------------

  router.post('/auth/request-code', async (req, res, next) => {
    try {
      const realSender = sms && sms.name !== 'dev' ? sms : null;
      // Même si SMS_DEV_MODE traîne dans l'environnement, la production ne
      // doit jamais renvoyer un code OTP au client.
      const allowDev =
        process.env.NODE_ENV !== 'production' &&
        process.env.SMS_DEV_MODE === '1';
      if (!realSender && !exposeCodes && !allowDev) {
        // Échec fermé : sans fournisseur réel, on n'invente pas un code que le
        // joueur ne pourrait jamais recevoir.
        return res.status(503).json({
          success: false,
          error: 'Envoi de SMS indisponible. Réessayez plus tard.',
          code: 'sms_unavailable',
        });
      }

      if (!smsLoginEnabled) {
        return res.status(403).json({
          success: false,
          error: smsBlockedMessage,
          code: 'sms_disabled',
        });
      }

      const { phone, code } = await store.requestLoginCode(req.body?.phone);

      if (realSender) {
        try {
          await realSender.send({ to: phone, message: loginSmsMessage(code) });
        } catch (error) {
          // Le détail technique reste dans les logs serveur : la réponse au
          // joueur ne doit pas révéler la configuration du fournisseur.
          console.error('[sms] envoi impossible :', error.message);
          return res.status(502).json({
            success: false,
            error: 'Le SMS n’a pas pu être envoyé. Réessayez dans un instant.',
            code: 'sms_send_failed',
          });
        }
      }

      // L'espace de gestion reçoit une trace de la demande, jamais le code ni
      // le numéro complet. La notification est visible dans le journal admin.
      try {
        await store.recordAdminAudit({
          actor: 'système',
          action: 'auth.sms_requested',
          targetType: 'auth',
          targetId: `${phone.slice(0, 3)}•••${phone.slice(-2)}`,
          method: 'POST',
          path: '/auth/request-code',
          statusCode: 200,
          details: { phone: `${phone.slice(0, 3)}•••${phone.slice(-2)}`, channel: 'SMS' },
        });
      } catch (error) {
        console.error('[audit] notification SMS impossible :', error.message);
      }

      const response = {
        success: true,
        phone,
        message: realSender
          ? 'Code envoyé par SMS'
          : 'Mode test backend',
      };
      if ((exposeCodes || allowDev) && !realSender) response.devCode = code;
      res.json(response);
    } catch (error) {
      next(error);
    }
  });

  router.post('/auth/verify-code', guardAuthAttempts, async (req, res, next) => {
    try {
      const result = await store.verifyLoginCode(req.body?.phone, req.body?.code);
      res.json({ success: true, ...result });
    } catch (error) {
      noteAuthFailure(req, error);
      next(error);
    }
  });

  // Déconnexion : révoque le jeton côté serveur (une copie volée devient
  // inutilisable immédiatement), même si l'application a déjà effacé le sien.
  router.post('/auth/logout', requireAuth, async (req, res, next) => {
    try {
      const result = await store.revokePlayerSessions(req.user.id);
      return res.json({ success: true, revoked: result.revoked !== false });
    } catch (error) {
      return next(error);
    }
  });

  router.get('/me', requireAuth, (req, res) => {
    res.json({
      success: true,
      userId: req.user.id,
      phone: req.user.phone ?? null,
      linkedPhone: req.user.linkedPhone ?? null,
      email: req.user.email ?? null,
      displayName: req.user.displayName,
      balanceGNF: req.user.balanceGNF,
      kycStatus: req.user.kycStatus ?? 'not_submitted',
    });
  });

  // --- Vérification d'identité (KYC) --------------------------------------

  router.get('/kyc', requireAuth, async (req, res, next) => {
    try {
      const submission = await store.getKycSubmission(req.user.id);
      res.json({
        success: true,
        kycStatus: submission?.status ?? 'not_submitted',
        submission: serializeKyc(submission),
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/kyc', requireAuth, async (req, res, next) => {
    try {
      const submission = await store.submitKyc({
        userId: req.user.id,
        phone: req.body?.phone,
        fullName: req.body?.fullName,
        dateOfBirth: req.body?.dateOfBirth,
        idType: req.body?.idType,
        idNumber: req.body?.idNumber,
        documentMimeType: req.body?.documentMimeType,
        documentBase64: req.body?.documentBase64,
      });
      res.status(201).json({
        success: true,
        kycStatus: submission.status,
        submission: serializeKyc(submission),
        message: 'Dossier transmis : en attente de vérification',
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Agrégateur de paiements : routes internes ---------------------------
  //
  // Appelées uniquement par le service Python `payments/` avec le jeton
  // PAYMENTS_SERVICE_TOKEN (jamais par le navigateur). Le service y demande
  // la confirmation (dépôt crédité / retrait payé) ou l'annulation d'une
  // transaction ; le backend reste l'unique autorité du portefeuille.

  const paymentsConfigured = () =>
    Boolean(payments) && payments.tokenConfigured !== false;

  const requirePaymentsService = (req, res, next) => {
    if (!paymentsServiceToken) {
      return res.status(503).json({
        success: false,
        error:
          'Intégration paiements désactivée : PAYMENTS_SERVICE_TOKEN non configuré côté backend.',
        code: 'payments_service_disabled',
      });
    }
    const provided = String(req.get('authorization') ?? '');
    const expected = `Bearer ${paymentsServiceToken}`;
    let allowed = false;
    if (provided.length === expected.length) {
      try {
        allowed = crypto.timingSafeEqual(
          Buffer.from(provided),
          Buffer.from(expected),
        );
      } catch {
        allowed = false;
      }
    }
    if (!allowed) {
      return res.status(401).json({
        success: false,
        error: 'Jeton de service paiements invalide ou absent',
        code: 'unauthorized',
      });
    }
    return next();
  };

  const validateInternalPayment = (transaction, body) => {
    const payload = body && typeof body === 'object' ? body : {};
    const declaredKind =
      payload.kind === undefined || payload.kind === null
        ? null
        : String(payload.kind).trim();
    if (declaredKind && declaredKind !== transaction.kind) {
      throw new ApiError(
        'kind_mismatch',
        'Le type de transaction ne correspond pas à l’opération demandée',
        409,
      );
    }
    if (payload.amountGNF !== undefined && payload.amountGNF !== null) {
      const expected = Math.abs(Number(transaction.amountGNF));
      const provided = Number(payload.amountGNF);
      if (!Number.isFinite(provided) || provided !== expected) {
        throw new ApiError(
          'amount_mismatch',
          'Le montant transmis ne correspond pas à la transaction',
          409,
        );
      }
    }
    return payload;
  };

  router.get(
    '/internal/payments/transactions/:id',
    requirePaymentsService,
    async (req, res, next) => {
      try {
        const transaction = await store.getTransaction(req.params.id);
        res.json({
          success: true,
          transaction: serializeInternalTransaction(transaction),
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/internal/payments/transactions/:id/confirm',
    requirePaymentsService,
    async (req, res, next) => {
      try {
        const transaction = await store.getTransaction(req.params.id);
        const payload = validateInternalPayment(transaction, req.body);
        res.locals.audit = {
          action: 'transaction.auto_confirm',
          targetType: 'transaction',
          targetId: transaction.id,
          actor: 'Agrégateur de paiements',
          details: {
            intentId: payload.intentId ?? null,
            reference: payload.reference ?? null,
            providerRef: payload.providerRef ?? null,
          },
        };
        if (transaction.status === 'completed') {
          const balanceGNF = await store.getWallet(transaction.userId);
          await recordAudit(req, res, {
            details: {
              ...res.locals.audit.details,
              duplicated: true,
              kind: transaction.kind,
              amountGNF: transaction.amountGNF,
              status: transaction.status,
              newBalanceGNF: balanceGNF,
            },
          });
          return res.json({
            success: true,
            duplicated: true,
            transaction: serializeInternalTransaction(transaction),
            newBalanceGNF: balanceGNF,
          });
        }
        if (transaction.status !== 'pending') {
          throw new ApiError(
            'invalid_state',
            'Cette transaction a déjà été annulée',
            409,
          );
        }
        const result = await store.confirmTransaction(transaction.id);
        const balanceGNF =
          result.balanceGNF ?? (await store.getWallet(transaction.userId));
        await recordAudit(req, res, {
          details: {
            ...res.locals.audit.details,
            duplicated: false,
            kind: result.transaction.kind,
            amountGNF: result.transaction.amountGNF,
            status: result.transaction.status,
            newBalanceGNF: balanceGNF,
          },
        });
        return res.json({
          success: true,
          duplicated: false,
          transaction: serializeInternalTransaction(result.transaction),
          newBalanceGNF: balanceGNF,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/internal/payments/transactions/:id/cancel',
    requirePaymentsService,
    async (req, res, next) => {
      try {
        const transaction = await store.getTransaction(req.params.id);
        const payload = validateInternalPayment(transaction, req.body);
        const reason =
          String(payload.reason ?? '').trim().slice(0, 300) || null;
        res.locals.audit = {
          action: 'transaction.auto_cancel',
          targetType: 'transaction',
          targetId: transaction.id,
          actor: 'Agrégateur de paiements',
          details: {
            intentId: payload.intentId ?? null,
            reference: payload.reference ?? null,
            providerRef: payload.providerRef ?? null,
            reason,
          },
        };
        if (transaction.status === 'cancelled') {
          const balanceGNF = await store.getWallet(transaction.userId);
          await recordAudit(req, res, {
            details: {
              ...res.locals.audit.details,
              duplicated: true,
              kind: transaction.kind,
              amountGNF: transaction.amountGNF,
              status: transaction.status,
              newBalanceGNF: balanceGNF,
            },
          });
          return res.json({
            success: true,
            duplicated: true,
            transaction: serializeInternalTransaction(transaction),
            newBalanceGNF: balanceGNF,
          });
        }
        if (transaction.status !== 'pending') {
          throw new ApiError(
            'invalid_state',
            'Cette transaction a déjà été confirmée',
            409,
          );
        }
        const result = await store.cancelTransaction(transaction.id);
        const balanceGNF =
          result.balanceGNF ?? (await store.getWallet(transaction.userId));
        await recordAudit(req, res, {
          details: {
            ...res.locals.audit.details,
            duplicated: false,
            kind: result.transaction.kind,
            amountGNF: result.transaction.amountGNF,
            status: result.transaction.status,
            newBalanceGNF: balanceGNF,
          },
        });
        return res.json({
          success: true,
          duplicated: false,
          transaction: serializeInternalTransaction(result.transaction),
          newBalanceGNF: balanceGNF,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Paiements Mobile Money ---------------------------------------------

  // Configuration publique : numéros marchands et disponibilité du code
  // USSD. Aucun secret n'y figure.
  router.get('/payments/config', (req, res) => {
    res.json({ success: true, ...publicPaymentConfig() });
  });

  // --- Portefeuille -------------------------------------------------------

  router.get('/wallet/:userId', requireAuth, requireSelf, async (req, res, next) => {
    try {
      const balanceGNF = await store.getWallet(req.params.userId);
      res.json({ success: true, userId: req.params.userId, balanceGNF });
    } catch (error) {
      next(error);
    }
  });

  router.get(
    '/wallet/:userId/transactions',
    requireAuth,
    requireSelf,
    async (req, res, next) => {
      try {
        const transactions = await store.listTransactions(req.params.userId);
        res.json({ success: true, transactions: transactions.map(serializeTransaction) });
      } catch (error) {
        next(error);
      }
    },
  );

  const walletBalance = async (userId) => {
    try {
      return await store.getWallet(userId);
    } catch {
      return null;
    }
  };

  const refreshWalletTransaction = async (transactionId) => {
    try {
      return await store.getTransaction(transactionId);
    } catch {
      return null;
    }
  };

  /**
   * Réponse d'un dépôt : flux automatique via l'agrégateur quand il est
   * configuré et que la passerelle accepte l'intention ; sinon repli sur les
   * instructions Mobile Money manuelles (code USSD + référence).
   */
  const buildDepositResponse = async (req, transaction, duplicated) => {
    const manualMessage = duplicated
      ? 'Ce dépôt a déjà été enregistré'
      : 'Dépôt enregistré : effectuez le transfert Mobile Money puis indiquez l’identifiant de la transaction';
    const response = {
      success: true,
      status: transaction.status,
      transactionId: transaction.id,
      reference: transaction.reference ?? null,
      newBalanceGNF: await walletBalance(req.user.id),
      duplicated,
      automatic: false,
      paymentStatus: 'manual',
      paymentUrl: null,
      paymentIntentId: null,
      paymentReference: null,
      paymentProvider: null,
      paymentExpiresAt: null,
      paymentInstructions: [],
      paymentError: null,
      payment: depositInstructions({
        operator: transaction.operator,
        amountGNF: transaction.amountGNF,
      }),
      message: manualMessage,
    };
    if (transaction.status !== 'pending' || !paymentsConfigured()) {
      return response;
    }
    let result;
    try {
      result = await payments.createDeposit({
        transactionId: transaction.id,
        userId: req.user.id,
        amountGNF: Math.abs(Number(transaction.amountGNF)),
        currency: 'GNF',
        phoneNumber: transaction.phoneNumber ?? undefined,
        operator: transaction.operator ?? undefined,
      });
    } catch (error) {
      if (!(error instanceof ApiError)) {
        console.error(
          '[payments] initiation dépôt automatique impossible :',
          error?.message ?? error,
        );
      }
      return {
        ...response,
        paymentFallbackReason:
          error instanceof ApiError ? error.code : 'payments_error',
      };
    }
    const intent = result?.intent ?? null;
    if (!intent) {
      return { ...response, paymentFallbackReason: 'invalid_response' };
    }
    if (
      !['pending', 'processing', 'succeeded', 'manual_review'].includes(
        intent.status,
      )
    ) {
      return {
        ...response,
        paymentStatus: intent.status ?? 'failed',
        paymentIntentId: intent.id ?? null,
        paymentReference: intent.reference ?? null,
        paymentError:
          intent.failureMessage ?? 'Le paiement automatique n’a pas pu être initié.',
        paymentFallbackReason: intent.failureCode ?? 'provider_failed',
      };
    }
    const current = (await refreshWalletTransaction(transaction.id)) ?? transaction;
    const balance = await walletBalance(req.user.id);
    const messages = {
      succeeded: 'Dépôt crédité automatiquement sur votre portefeuille',
      processing: 'Paiement en cours de traitement par l’opérateur',
      manual_review:
        intent.failureMessage ?? 'Paiement en cours de vérification manuelle',
      pending: result?.duplicated
        ? 'Ce dépôt est déjà en attente de paiement : ouvrez la page de paiement pour finaliser'
        : 'Dépôt automatique créé : ouvrez la page de paiement pour confirmer le débit Mobile Money',
    };
    return {
      ...response,
      status: current.status,
      newBalanceGNF: balance,
      automatic: true,
      paymentStatus: intent.status,
      paymentUrl: intent.paymentUrl ?? null,
      paymentIntentId: intent.id ?? null,
      paymentReference: intent.reference ?? null,
      paymentProvider: intent.provider ?? null,
      paymentExpiresAt: intent.expiresAt ?? null,
      paymentInstructions: Array.isArray(intent.instructions)
        ? intent.instructions
        : [],
      paymentError: intent.failureMessage ?? null,
      message: messages[intent.status] ?? messages.pending,
    };
  };

  /**
   * Réponse d'un retrait : les fonds sont déjà retenus par createWithdrawal.
   * En automatique, la passerelle verse le montant ou annule (le backend
   * recrédite alors le joueur via la route interne de cancel).
   */
  const buildWithdrawalResponse = async (req, transaction, duplicated) => {
    const response = {
      success: true,
      status: transaction.status,
      transactionId: transaction.id,
      newBalanceGNF: await walletBalance(req.user.id),
      duplicated,
      automatic: false,
      paymentStatus: 'manual',
      paymentIntentId: null,
      paymentReference: null,
      paymentProvider: null,
      paymentInstructions: [],
      paymentError: null,
      message: duplicated
        ? 'Ce retrait a déjà été enregistré'
        : 'Retrait en cours de traitement',
    };
    if (transaction.status !== 'pending' || !paymentsConfigured()) {
      return response;
    }
    let result;
    try {
      result = await payments.createWithdrawal({
        transactionId: transaction.id,
        userId: req.user.id,
        amountGNF: Math.abs(Number(transaction.amountGNF)),
        currency: 'GNF',
        phoneNumber: transaction.phoneNumber ?? undefined,
        // Opérateur facultatif : l'application joueur ne l'envoie pas encore ;
        // l'agrégateur interne s'en sert pour router le décaissement (Orange
        // Money uniquement) et retomber en validation manuelle sinon.
        operator: req.body?.operator ?? undefined,
      });
    } catch (error) {
      if (!(error instanceof ApiError)) {
        console.error(
          '[payments] initiation retrait automatique impossible :',
          error?.message ?? error,
        );
      }
      return {
        ...response,
        paymentFallbackReason:
          error instanceof ApiError ? error.code : 'payments_error',
      };
    }
    const intent = result?.intent ?? null;
    if (!intent) {
      return { ...response, paymentFallbackReason: 'invalid_response' };
    }
    const current = (await refreshWalletTransaction(transaction.id)) ?? transaction;
    const balance = await walletBalance(req.user.id);
    const automatic = ['pending', 'processing', 'succeeded', 'manual_review'].includes(
      intent.status,
    );
    if (!automatic) {
      const refunded = current.status === 'cancelled';
      return {
        ...response,
        status: current.status,
        newBalanceGNF: balance,
        automatic: true,
        paymentStatus: intent.status ?? 'failed',
        paymentIntentId: intent.id ?? null,
        paymentReference: intent.reference ?? null,
        paymentProvider: intent.provider ?? null,
        paymentError: intent.failureMessage ?? 'Retrait refusé par l’opérateur',
        message: refunded
          ? 'Retrait refusé par l’opérateur : le montant a été recrédité sur votre portefeuille'
          : 'Retrait refusé par l’opérateur',
      };
    }
    const messages = {
      succeeded: 'Retrait payé automatiquement par l’opérateur',
      processing:
        'Retrait transmis automatiquement à l’opérateur : traitement en cours',
      pending:
        'Retrait transmis automatiquement à l’opérateur : traitement en cours',
      manual_review:
        intent.failureMessage ?? 'Retrait en cours de vérification manuelle',
    };
    return {
      ...response,
      status: current.status,
      newBalanceGNF: balance,
      automatic: true,
      paymentStatus: intent.status,
      paymentIntentId: intent.id ?? null,
      paymentReference: intent.reference ?? null,
      paymentProvider: intent.provider ?? null,
      paymentInstructions: Array.isArray(intent.instructions)
        ? intent.instructions
        : [],
      paymentError: intent.failureMessage ?? null,
      message: messages[intent.status] ?? messages.processing,
    };
  };

  router.post('/wallet/deposit', requireAuth, async (req, res, next) => {
    try {
      const amount = Number(req.body?.amountGNF);
      const result = await store.createDeposit({
        userId: req.user.id,
        amountGNF: amount,
        operator: req.body?.operator,
        phoneNumber: req.body?.phoneNumber,
        idempotencyKey: idempotencyKeyOf(req),
      });
      res.json(
        await buildDepositResponse(req, result.transaction, result.duplicated),
      );
    } catch (error) {
      next(error);
    }
  });

  router.post('/wallet/deposits/:id/reference', requireAuth, async (req, res, next) => {
    try {
      const transaction = await store.attachDepositReference({
        userId: req.user.id,
        depositId: req.params.id,
        reference: req.body?.reference,
      });
      res.json({
        success: true,
        status: transaction.status,
        transactionId: transaction.id,
        reference: transaction.reference,
        message:
          'Référence enregistrée. Un administrateur va vérifier le paiement avant de créditer votre compte.',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/wallet/withdraw', requireAuth, async (req, res, next) => {
    try {
      const result = await store.createWithdrawal({
        userId: req.user.id,
        amountGNF: Number(req.body?.amountGNF),
        phoneNumber: req.body?.phoneNumber,
        idempotencyKey: idempotencyKeyOf(req),
      });
      res.json(
        await buildWithdrawalResponse(
          req,
          result.transaction,
          result.duplicated,
        ),
      );
    } catch (error) {
      next(error);
    }
  });

  // --- Tournois -----------------------------------------------------------

  router.get('/tournaments', async (req, res, next) => {
    try {
      const tournaments = await store.listTournaments();
      res.json({ success: true, tournaments: tournaments.map(serializeTournament) });
    } catch (error) {
      next(error);
    }
  });

  router.get('/tournaments/:id', async (req, res, next) => {
    try {
      const tournament = await store.getTournament(req.params.id);
      res.json({ success: true, tournament: serializeTournament(tournament) });
    } catch (error) {
      next(error);
    }
  });

  router.post('/tournaments/:id/join', requireAuth, requireGame('tournaments'), async (req, res, next) => {
    try {
      const result = await store.joinTournament({
        userId: req.user.id,
        tournamentId: req.params.id,
        idempotencyKey: idempotencyKeyOf(req),
      });
      res.json({
        success: true,
        duplicated: result.duplicated,
        newBalanceGNF: result.balanceGNF,
        transaction: serializeTransaction(result.transaction),
        tournament: serializeTournament(result.tournament),
        message: result.duplicated
          ? 'Inscription déjà enregistrée'
          : `Inscription validée (${result.tournament.players}/${result.tournament.maxPlayers})`,
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Défis 1v1 P2P sur échecs (Lot 3) ----------------------------------

  /** Ouvre la partie d'échecs d'un défi accepté, avec compensation en cas d'échec. */
  const ensureChallengeGame = async (challenge) => {
    if (!challenge?.gameId) return null;
    if (!games) {
      try {
        await store.refundAcceptedChallenge({
          challengeId: challenge.id,
          gameId: challenge.gameId,
        });
      } catch (error) {
        console.error('[challenges] remboursement impossible :', error);
      }
      throw new ApiError(
        'games_unavailable',
        'Le service des parties est momentanément indisponible',
        503,
      );
    }
    if (games.hasGame(challenge.gameId)) {
      return games.getGame(challenge.gameId);
    }
    if (challenge.status !== 'playing') return null;
    try {
      return games.createGame({
        gameId: challenge.gameId,
        gameType: 'chess',
        whiteUserId: challenge.creatorId,
        blackUserId: challenge.opponentId,
        perMoveMs: challenge.perMoveMs,
      });
    } catch (error) {
      try {
        await store.refundAcceptedChallenge({
          challengeId: challenge.id,
          gameId: challenge.gameId,
        });
      } catch (refundError) {
        console.error('[challenges] remboursement impossible :', refundError);
      }
      throw new ApiError(
        error?.code ?? 'challenge_game_failed',
        error?.message ?? 'Impossible de démarrer la partie du défi',
        error?.httpStatus ?? 503,
      );
    }
  };

  router.get('/challenges/config', (req, res) => {
    res.json({ success: true, ...store.getChallengeConfig() });
  });

  router.get(
    '/challenges',
    requireAuth,
    requireGame('challenges'),
    async (req, res, next) => {
      try {
        const [open, mine, balanceGNF] = await Promise.all([
          store.listOpenChallenges({
            excludeUserId: req.user.id,
            limit: req.query.limit,
          }),
          store.listUserChallenges(req.user.id, { limit: req.query.limit }),
          store.getWallet(req.user.id),
        ]);
        res.json({
          success: true,
          config: store.getChallengeConfig(),
          open: open.map(serializeChallenge),
          mine: mine.map(serializeChallenge),
          balanceGNF,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.get(
    '/challenges/:id',
    requireAuth,
    requireGame('challenges'),
    async (req, res, next) => {
      try {
        const challenge = await store.getChallenge(req.params.id);
        res.json({ success: true, challenge: serializeChallenge(challenge) });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/challenges',
    requireAuth,
    requireGame('challenges'),
    requireGame('chess'),
    async (req, res, next) => {
      try {
        const result = await store.createChallenge({
          creatorId: req.user.id,
          stakeGNF: req.body?.stakeGNF,
          perMoveMs: req.body?.perMoveMs,
          idempotencyKey: requiredIdempotencyKeyOf(req),
        });
        res.status(result.duplicated ? 200 : 201).json({
          success: true,
          duplicated: result.duplicated,
          challenge: serializeChallenge(result.challenge),
          transaction: serializeTransaction(result.transaction),
          balanceGNF: result.balanceGNF,
          newBalanceGNF: result.balanceGNF,
          message: result.duplicated
            ? 'Défi déjà créé'
            : 'Défi créé : en attente d’un adversaire',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/challenges/:id/accept',
    requireAuth,
    requireGame('challenges'),
    requireGame('chess'),
    async (req, res, next) => {
      try {
        const result = await store.acceptChallenge({
          challengeId: req.params.id,
          userId: req.user.id,
          idempotencyKey: requiredIdempotencyKeyOf(req),
        });
        const game = await ensureChallengeGame(result.challenge);
        res.status(result.duplicated ? 200 : 201).json({
          success: true,
          duplicated: result.duplicated,
          challenge: serializeChallenge(result.challenge),
          gameId: result.challenge.gameId ?? null,
          game: game ?? null,
          transaction: serializeTransaction(result.transaction),
          balanceGNF: result.balanceGNF,
          newBalanceGNF: result.balanceGNF,
          message: result.duplicated
            ? 'Défi déjà accepté'
            : 'Défi accepté : la partie commence',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // Annulation d'un défi ouvert : le remboursement créateur reste possible
  // même si le jeu a été coupé entre-temps.
  router.post(
    '/challenges/:id/cancel',
    requireAuth,
    async (req, res, next) => {
      try {
        const result = await store.cancelChallenge({
          challengeId: req.params.id,
          userId: req.user.id,
        });
        res.json({
          success: true,
          challenge: serializeChallenge(result.challenge),
          transaction: serializeTransaction(result.transaction),
          refundedGNF: result.refundedGNF,
          balanceGNF: result.balanceGNF,
          newBalanceGNF: result.balanceGNF,
          message: 'Défi annulé et mise remboursée',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Casino -------------------------------------------------------------

  router.get('/casino/config', (req, res) => {
    res.json({
      success: true,
      ...casino.publicConfig(),
      aviator: aviator ? aviator.config : null,
      jackpot: jackpot.publicConfig(),
      virtual: virtualLeague
        ? virtualLeague.config
        : virtualLeagueRules.publicConfig(),
      loto: loto.publicConfig(),
    });
  });

  // Cagnotte du jackpot progressif : montant public, règles et derniers
  // gagnants (noms abrégés, aucun contact).
  router.get('/casino/jackpot', async (req, res, next) => {
    try {
      const [state, wins] = await Promise.all([
        store.getJackpotState(),
        store.listJackpotWins(10),
      ]);
      res.json({
        success: true,
        ...jackpot.publicConfig(),
        poolGNF: state.poolGNF,
        seedGNF: state.seedGNF,
        updatedAt: iso(state.updatedAt),
        winners: wins.map((win) => ({
          name: win.name,
          game: win.game,
          gameLabel: win.gameLabel,
          prizeGNF: win.prizeGNF,
          createdAt: iso(win.createdAt),
        })),
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/roulette/bet', requireAuth, requireGame('roulette'), async (req, res, next) => {
    try {
      const outcome = casino.playRoulette(req.body);
      const stored = await store.placeCasinoBet({
        userId: req.user.id,
        amountGNF: outcome.stakeGNF,
        payoutGNF: outcome.payoutGNF,
        game: 'roulette',
        details: outcome,
        idempotencyKey: idempotencyKeyOf(req),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(serializeCasinoBet(stored));
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/slots/spin', requireAuth, requireGame('slots'), async (req, res, next) => {
    try {
      const outcome = casino.playSlots(req.body);
      const stored = await store.placeCasinoBet({
        userId: req.user.id,
        amountGNF: outcome.stakeGNF,
        payoutGNF: outcome.payoutGNF,
        game: 'slots',
        details: outcome,
        idempotencyKey: idempotencyKeyOf(req),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(serializeCasinoBet(stored));
    } catch (error) {
      next(error);
    }
  });

  // --- Lot 1 : Plinko, Roue de la fortune, Penalty Kick ------------------

  router.post('/casino/plinko/drop', requireAuth, requireGame('plinko'), async (req, res, next) => {
    try {
      const outcome = casino.playPlinko(req.body);
      const stored = await store.placeCasinoBet({
        userId: req.user.id,
        amountGNF: outcome.stakeGNF,
        payoutGNF: outcome.payoutGNF,
        game: 'plinko',
        details: outcome,
        idempotencyKey: idempotencyKeyOf(req),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(serializeCasinoBet(stored));
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/wheel/spin', requireAuth, requireGame('wheel'), async (req, res, next) => {
    try {
      const outcome = casino.playWheel(req.body);
      const stored = await store.placeCasinoBet({
        userId: req.user.id,
        amountGNF: outcome.stakeGNF,
        payoutGNF: outcome.payoutGNF,
        game: 'wheel',
        details: outcome,
        idempotencyKey: idempotencyKeyOf(req),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(serializeCasinoBet(stored));
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/penalty/kick', requireAuth, requireGame('penalty'), async (req, res, next) => {
    try {
      const outcome = casino.playPenalty(req.body);
      const stored = await store.placeCasinoBet({
        userId: req.user.id,
        amountGNF: outcome.stakeGNF,
        payoutGNF: outcome.payoutGNF,
        game: 'penalty',
        details: outcome,
        idempotencyKey: idempotencyKeyOf(req),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(serializeCasinoBet(stored));
    } catch (error) {
      next(error);
    }
  });

  // --- Mines (manche persistée côté serveur) -----------------------------

  router.get('/casino/mines/active', requireAuth, async (req, res, next) => {
    try {
      const balanceGNF = await store.getWallet(req.user.id);
      const bet = await store.getActiveMinesRound(req.user.id);
      if (!bet) {
        res.json({ success: true, round: null, balanceGNF });
        return;
      }
      res.json({
        success: true,
        round: serializeMinesRound(bet, { balanceGNF }),
        balanceGNF,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/mines/start', requireAuth, requireGame('mines'), async (req, res, next) => {
    try {
      const key = requiredIdempotencyKeyOf(req);
      const round = casino.createMinesRound(req.body);
      const stored = await store.startMinesRound({
        userId: req.user.id,
        amountGNF: round.stakeGNF,
        details: {
          game: 'mines',
          status: 'active',
          stakeGNF: round.stakeGNF,
          mines: round.mines,
          minePositions: round.minePositions,
          pickedCells: [],
          lastRevealKey: null,
          lastReveal: null,
        },
        idempotencyKey: key,
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json(
        serializeMinesRound(stored.bet, {
          transaction: stored.transaction,
          jackpotTransaction: stored.jackpotTransaction,
          duplicated: stored.duplicated,
          balanceGNF: stored.balanceGNF,
        }),
      );
    } catch (error) {
      next(error);
    }
  });

  // Révéler et encaisser restent possibles même si l'admin coupe Mines : une
  // manche déjà ouverte doit toujours pouvoir être soldée (le joueur a payé).
  router.post('/casino/mines/reveal', requireAuth, async (req, res, next) => {
    try {
      const key = requiredIdempotencyKeyOf(req);
      const roundId = String(req.body?.roundId ?? '').trim();
      if (!roundId) {
        throw new ApiError('round_not_found', 'Manche introuvable', 404);
      }
      const stored = await store.mutateCasinoBet({
        userId: req.user.id,
        betId: roundId,
        resolve: (bet) => {
          if (bet.game !== 'mines') {
            throw new ApiError('round_not_found', 'Manche introuvable', 404);
          }
          const details = bet.details ?? {};
          if (details.lastRevealKey && details.lastRevealKey === key) {
            return { duplicated: true };
          }
          if (details.status !== 'active') {
            throw new ApiError(
              'round_not_active',
              'Cette manche est terminée',
              409,
            );
          }
          const step = casino.minesRevealStep(
            {
              stakeGNF: bet.stakeGNF,
              mines: details.mines,
              minePositions: details.minePositions,
              pickedCells: details.pickedCells,
            },
            req.body?.cell,
          );
          const cell = casino.validateMinesCell(req.body?.cell);
          const nextDetails = {
            ...details,
            pickedCells: step.pickedCells,
            status: step.hitMine
              ? 'lost'
              : step.completed
                ? 'won'
                : 'active',
            lastRevealKey: key,
            lastReveal: { cell, hitMine: step.hitMine },
          };
          if (step.hitMine) nextDetails.hitCell = cell;
          return {
            details: nextDetails,
            payoutGNF: step.completed ? step.payoutGNF : 0,
            transactionKey: `mines-payout:${bet.id}`,
          };
        },
      });
      res.json(
        serializeMinesRound(stored.bet, {
          transaction: stored.transaction,
          duplicated: stored.duplicated,
          balanceGNF: stored.balanceGNF,
        }),
      );
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/mines/cashout', requireAuth, async (req, res, next) => {
    try {
      const roundId = String(req.body?.roundId ?? '').trim();
      if (!roundId) {
        throw new ApiError('round_not_found', 'Manche introuvable', 404);
      }
      const stored = await store.mutateCasinoBet({
        userId: req.user.id,
        betId: roundId,
        resolve: (bet) => {
          if (bet.game !== 'mines') {
            throw new ApiError('round_not_found', 'Manche introuvable', 404);
          }
          const details = bet.details ?? {};
          if (details.status === 'won') {
            return { duplicated: true };
          }
          if (details.status !== 'active') {
            throw new ApiError('round_lost', 'La manche est perdue', 409);
          }
          const picked = Array.isArray(details.pickedCells)
            ? details.pickedCells
            : [];
          if (picked.length === 0) {
            throw new ApiError(
              'no_picks',
              'Révélez au moins une case avant d’encaisser',
            );
          }
          const payoutGNF = casino.minesPayoutFor(
            bet.stakeGNF,
            details.mines,
            picked.length,
          );
          return {
            details: {
              ...details,
              status: 'won',
              settledWith: 'cashout',
            },
            payoutGNF,
            transactionKey: `mines-payout:${bet.id}`,
          };
        },
      });
      res.json(
        serializeMinesRound(stored.bet, {
          transaction: stored.transaction,
          duplicated: stored.duplicated,
          balanceGNF: stored.balanceGNF,
        }),
      );
    } catch (error) {
      next(error);
    }
  });

  // --- Aviator (crash) ---------------------------------------------------

  router.get('/casino/aviator/state', requireAuth, async (req, res, next) => {
    try {
      if (!aviator) {
        throw new ApiError(
          'aviator_unavailable',
          'Aviator est momentanément indisponible',
          503,
        );
      }
      const snapshot = aviator.snapshot(aviator.now(), req.user.id);
      const balanceGNF = await store.getWallet(req.user.id);
      res.json({ success: true, ...snapshot, balanceGNF });
    } catch (error) {
      next(error);
    }
  });

  // Seule la prise de pari est fermée quand Aviator est désactivé : les
  // joueurs déjà en vol doivent pouvoir encaisser leur gain.
  router.post('/casino/aviator/bet', requireAuth, requireGame('aviator'), async (req, res, next) => {
    try {
      if (!aviator) {
        throw new ApiError(
          'aviator_unavailable',
          'Aviator est momentanément indisponible',
          503,
        );
      }
      const key = idempotencyKeyOf(req);
      const replayPayload = async (bet) => {
        const jackpotTransaction = await store.findJackpotTransaction(
          req.user.id,
          key,
        );
        return {
          success: true,
          bet: serializeStoredAviatorBet(bet),
          roundId: bet.roundId,
          newBalanceGNF: bet.balanceAfterGNF,
          duplicated: true,
          phase: aviator.phase,
          jackpot: bet.jackpot ?? null,
          jackpotTransaction: jackpotTransaction
            ? serializeTransaction(jackpotTransaction)
            : null,
        };
      };
      const existing = await store.findAviatorBetByKey(req.user.id, key);
      if (existing) {
        return res.json(await replayPayload(existing));
      }

      const autoCashoutCents = toAutoCashoutCents(req.body?.autoCashout);
      let placed;
      try {
        placed = aviator.placeBet({
          userId: req.user.id,
          name: req.user.displayName,
          stakeGNF: req.body?.amountGNF,
          autoCashoutCents,
        });
      } catch (error) {
        // Deux clics simultanés : le second retrouve le pari déjà validé.
        if (error.code === 'bet_exists') {
          const fallback = await store.findAviatorBetByKey(req.user.id, key);
          if (fallback) {
            return res.json(await replayPayload(fallback));
          }
        }
        throw error;
      }

      let stored;
      try {
        stored = await store.placeAviatorBet({
          userId: req.user.id,
          roundId: aviator.roundId,
          betId: placed.id,
          amountGNF: placed.stakeGNF,
          autoCashoutCents,
          idempotencyKey: key,
          jackpotEnabled: jackpotEnabledFor(req),
        });
      } catch (error) {
        aviator.removeBet(req.user.id);
        throw error;
      }

      if (stored.duplicated) {
        // Une requête concurrente a déjà enregistré ce pari : on aligne
        // l'identifiant en mémoire sur celui de la base.
        placed.id = stored.bet.id;
      }
      if (!stored.duplicated) {
        announceAviator({ reason: 'bet', userId: req.user.id });
      }
      res.json({
        success: true,
        bet: {
          ...serializeStoredAviatorBet(stored.bet),
          name: placed.name,
        },
        roundId: stored.bet.roundId,
        newBalanceGNF: stored.balanceGNF,
        duplicated: stored.duplicated,
        phase: aviator.phase,
        jackpot: stored.jackpot ?? null,
        jackpotTransaction: stored.jackpotTransaction
          ? serializeTransaction(stored.jackpotTransaction)
          : null,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/aviator/cashout', requireAuth, async (req, res, next) => {
    let quote = null;
    try {
      if (!aviator) {
        throw new ApiError(
          'aviator_unavailable',
          'Aviator est momentanément indisponible',
          503,
        );
      }
      quote = aviator.cashOut(req.user.id);
      if (quote.duplicated) {
        return res.json({
          success: true,
          duplicated: true,
          betId: quote.betId,
          multiplier: quote.cashoutCents / 100,
          payoutGNF: quote.payoutGNF,
          newBalanceGNF: await store.getWallet(req.user.id),
          phase: aviator.phase,
        });
      }

      const stored = await store.settleAviatorBet({
        betId: quote.betId,
        cashoutCents: quote.cashoutCents,
        payoutGNF: quote.payoutGNF,
      });
      aviator.confirmCashout(quote.betId);
      if (!stored.duplicated) {
        announceAviator({ reason: 'cashout', userId: req.user.id });
      }
      res.json({
        success: true,
        duplicated: stored.duplicated,
        betId: quote.betId,
        stakeGNF: quote.stakeGNF,
        multiplier: quote.cashoutCents / 100,
        payoutGNF: quote.payoutGNF,
        newBalanceGNF: stored.balanceGNF,
        transaction: stored.transaction
          ? serializeTransaction(stored.transaction)
          : null,
        phase: aviator.phase,
      });
    } catch (error) {
      if (quote && !quote.duplicated) {
        aviator.cancelCashout(quote.betId);
      }
      next(error);
    }
  });

  // --- Lot 2 : Ligue virtuelle WinnerLife --------------------------------

  // Classement cumulé sur les 30 dernières journées terminées.
  const virtualStandings = async () => {
    const rounds = await store.listVirtualRounds({
      limit: 30,
      finishedOnly: true,
    });
    const matches = [];
    for (const round of rounds) {
      for (const match of round.matches ?? []) {
        matches.push({
          homeTeam: match.homeTeam,
          awayTeam: match.awayTeam,
          homeGoals: match.homeGoals,
          awayGoals: match.awayGoals,
        });
      }
    }
    return virtualLeagueRules.computeStandings(matches);
  };

  router.get('/casino/virtual/state', requireAuth, requireGame('virtual'), async (req, res, next) => {
    try {
      if (!virtualLeague) {
        throw new ApiError(
          'virtual_unavailable',
          'La Ligue WinnerLife est momentanément indisponible',
          503,
        );
      }
      const [round, standings, bets, balanceGNF] = await Promise.all([
        Promise.resolve(virtualLeague.serializeCurrent(virtualLeague.now())),
        virtualStandings(),
        store.listVirtualBetsByUser(req.user.id, { limit: 20 }),
        store.getWallet(req.user.id),
      ]);
      res.json({
        success: true,
        config: virtualLeague.config,
        round,
        standings,
        bets: bets.map(serializeVirtualBet),
        balanceGNF,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/virtual/bet', requireAuth, requireGame('virtual'), async (req, res, next) => {
    try {
      if (!virtualLeague) {
        throw new ApiError(
          'virtual_unavailable',
          'La Ligue WinnerLife est momentanément indisponible',
          503,
        );
      }
      const key = requiredIdempotencyKeyOf(req);
      const stored = await store.placeVirtualBet({
        userId: req.user.id,
        roundId: req.body?.roundId,
        matchId: req.body?.matchId,
        selection: req.body?.selection,
        amountGNF: req.body?.amountGNF,
        idempotencyKey: key,
        nowMs: virtualLeague.now(),
        jackpotEnabled: jackpotEnabledFor(req),
      });
      res.json({
        success: true,
        duplicated: stored.duplicated,
        bet: serializeVirtualBet(stored.bet),
        newBalanceGNF: stored.balanceGNF,
        transaction: stored.transaction
          ? serializeTransaction(stored.transaction)
          : null,
        jackpot: stored.jackpot ?? null,
        jackpotTransaction: stored.jackpotTransaction
          ? serializeTransaction(stored.jackpotTransaction)
          : null,
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Lot 2 : Loto / Tombola biquotidien --------------------------------

  router.get('/casino/loto/state', async (req, res, next) => {
    try {
      if (lotoEngine) {
        await lotoEngine.processDue(store);
        await lotoEngine.ensureUpcoming(store);
      }
      const nowMs = lotoEngine ? lotoEngine.now() : Date.now();
      const upcoming = await store.getUpcomingLotoDraw(nowMs);
      const upcomingSales = upcoming
        ? await store.getLotoDrawSales(upcoming.id)
        : null;
      const drawn = await store.listDrawnLotoDraws(10);
      res.json({
        success: true,
        config: loto.publicConfig(),
        upcoming: serializeLotoDraw(upcoming, { sales: upcomingSales }),
        recent: drawn.map((draw) => serializeLotoDraw(draw)),
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/casino/loto/draws/:id/verify', async (req, res, next) => {
    try {
      const draw = await store.getLotoDraw(req.params.id);
      if (!draw) {
        throw new ApiError('draw_not_found', 'Tirage introuvable', 404);
      }
      if (draw.status !== 'drawn') {
        throw new ApiError(
          'draw_not_drawn',
          'Le tirage n’a pas encore eu lieu',
          409,
        );
      }
      res.json({
        success: true,
        drawId: draw.id,
        drawnAt: iso(draw.drawnAt),
        seed: draw.seed,
        seedHash: draw.seedHash,
        numbers: [...(draw.numbers ?? [])],
        valid: loto.verifyDraw({
          seed: draw.seed,
          seedHash: draw.seedHash,
          numbers: draw.numbers,
        }),
        draw: serializeLotoDraw(draw),
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/casino/loto/tickets/mine', requireAuth, async (req, res, next) => {
    try {
      const tickets = await store.listLotoTicketsByUser(req.user.id, {
        limit: req.query.limit,
      });
      const draws = new Map();
      const serialized = [];
      for (const ticket of tickets) {
        let draw = draws.get(ticket.drawId);
        if (draw === undefined) {
          draw = await store.getLotoDraw(ticket.drawId);
          draws.set(ticket.drawId, draw);
        }
        serialized.push(serializeLotoTicket(ticket, draw));
      }
      const balanceGNF = await store.getWallet(req.user.id);
      res.json({ success: true, tickets: serialized, balanceGNF });
    } catch (error) {
      next(error);
    }
  });

  router.post('/casino/loto/tickets', requireAuth, requireGame('loto'), async (req, res, next) => {
    try {
      const key = requiredIdempotencyKeyOf(req);
      const nowMs = lotoEngine ? lotoEngine.now() : Date.now();
      const place = () =>
        store.placeLotoTicket({
          userId: req.user.id,
          numbers: req.body?.numbers,
          stakeGNF: req.body?.amountGNF ?? req.body?.stakeGNF,
          idempotencyKey: key,
          nowMs,
        });
      let stored;
      try {
        stored = await place();
      } catch (error) {
        if (error?.code === 'loto_unavailable' && lotoEngine) {
          await lotoEngine.ensureUpcoming(store);
          stored = await place();
        } else {
          throw error;
        }
      }
      let sales = null;
      if (stored.draw && stored.draw.status !== 'drawn') {
        sales = await store.getLotoDrawSales(stored.draw.id);
      }
      res.json({
        success: true,
        duplicated: stored.duplicated,
        ticket: serializeLotoTicket(stored.ticket, stored.draw),
        draw: serializeLotoDraw(stored.draw, { sales }),
        newBalanceGNF: stored.balanceGNF,
        transaction: stored.transaction
          ? serializeTransaction(stored.transaction)
          : null,
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Paris sportifs football -------------------------------------------

  router.get('/football/config', (req, res) => {
    res.json({ success: true, ...football.publicConfig() });
  });

  router.get('/football/matches', requireGame('football'), async (req, res, next) => {
    try {
      const matches = await store.listFootballMatches({
        status: req.query.status ?? null,
        limit: req.query.limit,
        sport: req.query.sport ?? null,
      });
      res.json({
        success: true,
        matches: matches.map(football.serializeFootballMatch),
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/football/matches/:id', requireGame('football'), async (req, res, next) => {
    try {
      const match = await store.getFootballMatch(req.params.id);
      if (!match) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      res.json({ success: true, match: football.serializeFootballMatch(match) });
    } catch (error) {
      next(error);
    }
  });

  router.get('/football/bets/mine', requireAuth, async (req, res, next) => {
    try {
      const entries = await store.listFootballBetsByUser(req.user.id, {
        limit: req.query.limit,
      });
      const balanceGNF = await store.getWallet(req.user.id);
      res.json({
        success: true,
        bets: entries.map(({ bet, match, matches }) =>
          football.serializeFootballBet(bet, {
            match,
            matchesById: matches,
            cashoutOfferGNF: football.cashoutOfferGNF({
              bet,
              match,
              matchesById: matches,
            }),
          }),
        ),
        balanceGNF,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/football/bets', requireAuth, requireGame('football'), async (req, res, next) => {
    try {
      const stored = await store.placeFootballBet({
        userId: req.user.id,
        matchId: req.body?.matchId,
        market: req.body?.market,
        selection: req.body?.selection,
        amountGNF: req.body?.amountGNF,
        idempotencyKey: idempotencyKeyOf(req),
      });
      res.json({
        success: true,
        bet: football.serializeFootballBet(stored.bet),
        match: football.serializeFootballMatch(stored.match),
        newBalanceGNF: stored.balanceGNF,
        duplicated: stored.duplicated,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/football/combos', requireAuth, requireGame('football'), async (req, res, next) => {
    try {
      const stored = await store.placeFootballCombo({
        userId: req.user.id,
        selections: req.body?.selections,
        amountGNF: req.body?.amountGNF,
        idempotencyKey: idempotencyKeyOf(req),
      });
      res.json({
        success: true,
        bet: football.serializeFootballBet(stored.bet, {
          matchesById: stored.matches,
        }),
        newBalanceGNF: stored.balanceGNF,
        duplicated: stored.duplicated,
      });
    } catch (error) {
      next(error);
    }
  });

  // Cashout d'un pari football (simple ou combiné) en attente : le serveur
  // recalcule l'offre au moment de l'encaissement, jamais le client.
  router.post(
    '/football/bets/:id/cashout',
    requireAuth,
    requireGame('football'),
    async (req, res, next) => {
      try {
        const stored = await store.cashoutFootballBet({
          userId: req.user.id,
          betId: req.params.id,
          idempotencyKey: idempotencyKeyOf(req),
        });
        res.json({
          success: true,
          bet: football.serializeFootballBet(stored.bet, {
            match: stored.match,
            matchesById: stored.matches,
          }),
          amountGNF: stored.bet.payoutGNF,
          newBalanceGNF: stored.balanceGNF,
          balanceGNF: stored.balanceGNF,
          transaction: stored.transaction
            ? serializeTransaction(stored.transaction)
            : null,
          duplicated: stored.duplicated,
          message: stored.duplicated
            ? 'Pari déjà encaissé'
            : 'Pari encaissé (cashout)',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Concours de pronostics football (Lot 3) ---------------------------

  router.get('/pronostics/config', (req, res) => {
    res.json({ success: true, ...pronostics.publicConfig() });
  });

  router.get(
    '/pronostics',
    requireGame('pronostics'),
    async (req, res, next) => {
      try {
        const contests = await store.listPronosticContests({
          status: req.query.status ?? null,
          limit: req.query.limit,
        });
        res.json({
          success: true,
          config: pronostics.publicConfig(),
          contests: contests.map(serializePronosticContest),
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.get(
    '/pronostics/mine',
    requireAuth,
    requireGame('pronostics'),
    async (req, res, next) => {
      try {
        const entries = await store.listMyPronosticEntries(req.user.id, {
          limit: req.query.limit,
        });
        const balanceGNF = await store.getWallet(req.user.id);
        res.json({
          success: true,
          entries: entries.map((entry) => ({
            ...serializePronosticEntry(entry),
            contestStatus: entry.contestStatus,
            contestTitle: entry.contestTitle,
          })),
          balanceGNF,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.get(
    '/pronostics/:id',
    requireGame('pronostics'),
    optionalAuth,
    async (req, res, next) => {
      try {
        const contest = await store.getPronosticContest(req.params.id);
        let myEntry = null;
        if (req.user) {
          const entry = await store.getPronosticEntry({
            contestId: contest.id,
            userId: req.user.id,
          });
          myEntry = entry ? serializePronosticEntry(entry) : null;
        }
        // Les pronostics des autres joueurs ne sont dévoilés qu'après le
        // règlement : avant, seul le sien est visible.
        const settled = contest.status === 'settled';
        const leaderboard = settled
          ? (await store.listPronosticEntries(contest.id)).map((entry) =>
              serializePronosticEntry(entry),
            )
          : [];
        res.json({
          success: true,
          config: pronostics.publicConfig(),
          contest: serializePronosticContest(contest),
          myEntry,
          leaderboard,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/pronostics/:id/entries',
    requireAuth,
    requireGame('pronostics'),
    async (req, res, next) => {
      try {
        const result = await store.enterPronosticContest({
          contestId: req.params.id,
          userId: req.user.id,
          predictions: req.body?.predictions,
          idempotencyKey: requiredIdempotencyKeyOf(req),
        });
        res.status(result.duplicated ? 200 : 201).json({
          success: true,
          duplicated: result.duplicated,
          contest: serializePronosticContest(result.contest),
          entry: serializePronosticEntry(result.entry),
          transaction: result.transaction
            ? serializeTransaction(result.transaction)
            : null,
          balanceGNF: result.balanceGNF,
          newBalanceGNF: result.balanceGNF,
          message: result.duplicated
            ? 'Bulletin déjà enregistré'
            : 'Bulletin enregistré',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // Code promo : un joueur connecté saisit un code actif pour recevoir un
  // crédit unique sur son portefeuille (journalisé en `promo_code`).
  router.post('/promo/redeem', requireAuth, async (req, res, next) => {
    try {
      const result = await store.redeemPromoCode(req.user.id, req.body?.code);
      res.json({
        success: true,
        promo: result.promo,
        amountGNF: result.promo.amountGNF,
        balanceGNF: result.balanceGNF,
        newBalanceGNF: result.balanceGNF,
        transaction: serializeTransaction(result.transaction),
        message: `Code promo appliqué : +${result.promo.amountGNF} GNF`,
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Administration (confirmation des paiements Mobile Money) -----------

  router.post('/admin/transactions/:id/confirm', requireAdmin, auditAdmin('transaction.confirm', 'transaction'), async (req, res, next) => {
    try {
      const result = await store.confirmTransaction(req.params.id);
      await recordAudit(req, res, {
        details: {
          kind: result.transaction.kind,
          amountGNF: result.transaction.amountGNF,
          status: result.transaction.status,
          newBalanceGNF: result.balanceGNF,
        },
      });
      res.json({
        success: true,
        transaction: serializeTransaction(result.transaction),
        newBalanceGNF: result.balanceGNF,
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/transactions/:id/cancel', requireAdmin, auditAdmin('transaction.cancel', 'transaction'), async (req, res, next) => {
    try {
      const result = await store.cancelTransaction(req.params.id);
      await recordAudit(req, res, {
        details: {
          kind: result.transaction.kind,
          amountGNF: result.transaction.amountGNF,
          status: result.transaction.status,
          newBalanceGNF: result.balanceGNF,
        },
      });
      res.json({
        success: true,
        transaction: serializeTransaction(result.transaction),
        newBalanceGNF: result.balanceGNF,
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Administration KYC -------------------------------------------------

  router.get('/admin/kyc', requireAdmin, async (req, res, next) => {
    try {
      const status = ['pending', 'verified', 'rejected'].includes(req.query.status)
        ? req.query.status
        : null;
      const submissions = await store.listKycSubmissions({
        status,
        limit: req.query.limit,
      });
      res.json({
        success: true,
        submissions: submissions.map(serializeKyc),
      });
    } catch (error) {
      next(error);
    }
  });

  // Seuls les types contrôlés à la soumission (signature réelle du fichier)
  // peuvent être renvoyés. Le document est isolé (sandbox CSP, nosniff) pour
  // qu'un contenu inattendu ne puisse jamais s'exécuter dans le navigateur.
  const KYC_DOCUMENT_EXTENSIONS = new Map([
    ['image/jpeg', 'jpg'],
    ['image/png', 'png'],
    ['image/webp', 'webp'],
    ['application/pdf', 'pdf'],
  ]);

  router.get('/admin/kyc/:id/document', requireAdmin, auditAdmin('kyc.document.view', 'kyc'), async (req, res, next) => {
    try {
      const document = await store.getKycDocument(req.params.id);
      const mimeType = String(document.mimeType ?? '').toLowerCase();
      const extension = KYC_DOCUMENT_EXTENSIONS.get(mimeType);
      if (!extension) {
        return res.status(415).json({
          success: false,
          error: 'Type de pièce justificative non pris en charge',
          code: 'unsupported_kyc_document',
        });
      }
      await recordAudit(req, res, {
        details: { mimeType, bytes: document.data?.length ?? 0 },
      });
      res.set('Content-Type', mimeType);
      res.set(
        'Content-Disposition',
        `inline; filename="piece-identite.${extension}"`,
      );
      res.set('Cache-Control', 'private, no-store');
      res.set('X-Content-Type-Options', 'nosniff');
      res.set('Content-Security-Policy', "default-src 'none'; sandbox");
      res.send(document.data);
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/kyc/:id/verify', requireAdmin, auditAdmin('kyc.verify', 'kyc'), async (req, res, next) => {
    try {
      const submission = await store.reviewKyc(req.params.id, {
        decision: 'verified',
      });
      await recordAudit(req, res, {
        details: { status: submission.status, userId: submission.userId ?? null },
      });
      res.json({
        success: true,
        kycStatus: submission.status,
        submission: serializeKyc(submission),
        message: 'Identité vérifiée',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/kyc/:id/reject', requireAdmin, auditAdmin('kyc.reject', 'kyc'), async (req, res, next) => {
    try {
      const submission = await store.reviewKyc(req.params.id, {
        decision: 'rejected',
        reason: req.body?.reason,
      });
      await recordAudit(req, res, {
        details: {
          status: submission.status,
          userId: submission.userId ?? null,
          reason: submission.rejectionReason ?? null,
        },
      });
      res.json({
        success: true,
        kycStatus: submission.status,
        submission: serializeKyc(submission),
        message: 'Dossier rejeté',
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Administration : tableau de bord et joueurs ------------------------

  router.get('/admin/stats', requireAdmin, async (req, res, next) => {
    try {
      const stats = await store.getAdminStats();
      res.json({ success: true, stats });
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/transactions', requireAdmin, async (req, res, next) => {
    try {
      const status = ['pending', 'completed', 'cancelled'].includes(req.query.status)
        ? req.query.status
        : null;
      const transactions = await store.listAllTransactions({
        status,
        kind: req.query.kind || null,
        userId: req.query.userId || null,
        limit: req.query.limit,
      });
      res.json({
        success: true,
        transactions: transactions.map(serializeAdminTransaction),
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/players', requireAdmin, async (req, res, next) => {
    try {
      const players = await store.listPlayers({
        search: req.query.search || null,
        limit: req.query.limit,
      });
      res.json({ success: true, players: players.map(serializePlayer) });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/players/:id/block', requireAdmin, auditAdmin('player.block', 'player'), async (req, res, next) => {
    try {
      const player = await store.setPlayerBlocked(req.params.id, {
        blocked: true,
        reason: req.body?.reason,
      });
      await recordAudit(req, res, {
        details: { reason: player.blockedReason ?? null, blocked: player.blocked },
      });
      res.json({
        success: true,
        player: serializePlayer(player),
        message: 'Compte bloqué',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/players/:id/unblock', requireAdmin, auditAdmin('player.unblock', 'player'), async (req, res, next) => {
    try {
      const player = await store.setPlayerBlocked(req.params.id, { blocked: false });
      await recordAudit(req, res, { details: { blocked: false } });
      res.json({
        success: true,
        player: serializePlayer(player),
        message: 'Compte débloqué',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/players/:id/send-login-code',
    requireAdmin,
    auditAdmin('auth.sms_sent', 'auth', {
      targetId: (req) => req.params.id,
    }),
    async (req, res, next) => {
      try {
        const matches = await store.listPlayers({ search: req.params.id, limit: 100 });
        const player = matches.find((candidate) => candidate.id === req.params.id);
        if (!player) {
          return res.status(404).json({
            success: false,
            error: 'Joueur introuvable',
            code: 'user_not_found',
          });
        }
        if (player.blocked) {
          return res.status(403).json({
            success: false,
            error: 'Ce compte est bloqué.',
            code: 'account_blocked',
          });
        }
        const realSender = sms && sms.name !== 'dev' ? sms : null;
        if (!realSender) {
          return res.status(503).json({
            success: false,
            error: 'Envoi de SMS indisponible. Configurez un fournisseur SMS.',
            code: 'sms_unavailable',
          });
        }

        const { phone, code } = await store.requestLoginCode(player.phone);
        try {
          await realSender.send({ to: phone, message: loginSmsMessage(code) });
        } catch (error) {
          console.error('[sms] envoi admin impossible :', error.message);
          return res.status(502).json({
            success: false,
            error: 'Le SMS n’a pas pu être envoyé. Réessayez plus tard.',
            code: 'sms_send_failed',
          });
        }

        await recordAudit(req, res, {
          details: {
            phone: `${phone.slice(0, 3)}•••${phone.slice(-2)}`,
            channel: 'SMS',
            codeExposed: false,
          },
        });
        res.json({
          success: true,
          message: `Code envoyé par SMS à ${phone.slice(0, 3)}•••${phone.slice(-2)}`,
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // Fiche complète d'un joueur : identité, KYC, portefeuille, transactions,
  // paris football et historique des parties d'échecs.
  router.get('/admin/players/:id', requireAdmin, async (req, res, next) => {
    try {
      const detail = await store.getPlayerDetail(req.params.id, {
        limit: req.query.limit,
      });
      res.json({
        success: true,
        player: serializePlayer(detail.player),
        kyc: serializeKyc(detail.kyc),
        kycSubmissions: detail.kycSubmissions.map(serializeKyc),
        transactions: detail.transactions.map(serializeAdminTransaction),
        footballBets: detail.footballBets.map(({ bet, match, matches }) =>
          football.serializeFootballBet(bet, { match, matchesById: matches }),
        ),
        footballStats: detail.footballStats,
        games: detail.games.map(serializePlayerGame),
      });
    } catch (error) {
      next(error);
    }
  });

  // Ajustement manuel de solde : crédit ou débit motivé, idempotent, toujours
  // tracé dans le journal comptable (`admin_adjustment`) et dans l'audit.
  router.post(
    '/admin/players/:id/balance',
    requireAdmin,
    auditAdmin('player.balance_adjust', 'player'),
    async (req, res, next) => {
      try {
        const direction = req.body?.direction;
        const result = await store.adjustPlayerBalance({
          userId: req.params.id,
          direction,
          amountGNF: req.body?.amountGNF,
          reason: req.body?.reason,
          idempotencyKey: idempotencyKeyOf(req),
        });
        const player = await store.getPlayer(req.params.id);
        const transaction = serializeAdminTransaction({
          ...result.transaction,
          phone: player.phone,
          displayName: player.displayName,
        });
        await recordAudit(req, res, {
          details: {
            direction: direction === 'debit' ? 'debit' : 'credit',
            amountGNF: Math.abs(result.transaction.amountGNF),
            reason: result.transaction.reference ?? null,
            transactionId: result.transaction.id,
            newBalanceGNF: result.balanceGNF,
            duplicated: result.duplicated,
          },
        });
        res.json({
          success: true,
          transaction,
          newBalanceGNF: result.balanceGNF,
          balanceGNF: result.balanceGNF,
          duplicated: result.duplicated,
          message: result.duplicated
            ? 'Ajustement déjà enregistré'
            : direction === 'debit'
              ? 'Solde débité'
              : 'Solde crédité',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // Déconnecte le joueur partout : son jeton de session devient invalide.
  router.post(
    '/admin/players/:id/revoke-sessions',
    requireAdmin,
    auditAdmin('player.sessions_revoke', 'player'),
    async (req, res, next) => {
      try {
        const result = await store.revokePlayerSessions(req.params.id);
        await recordAudit(req, res, { details: { revoked: result.revoked } });
        res.json({
          success: true,
          revoked: result.revoked,
          message: result.revoked
            ? 'Sessions révoquées : le joueur devra se reconnecter'
            : 'Aucune session active à révoquer',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : tournois -----------------------------------------

  router.post('/admin/tournaments', requireAdmin, auditAdmin('tournament.create', 'tournament'), async (req, res, next) => {
    try {
      const tournament = await store.createTournament(req.body ?? {});
      await recordAudit(req, res, {
        statusCode: 201,
        details: {
          name: tournament.name,
          game: tournament.game,
          entryFeeGNF: tournament.entryFeeGnf,
          prizePoolGNF: tournament.prizePoolGnf,
        },
      });
      res.status(201).json({
        success: true,
        tournament: serializeTournament(tournament),
        message: 'Tournoi créé',
      });
    } catch (error) {
      next(error);
    }
  });

  router.patch('/admin/tournaments/:id', requireAdmin, auditAdmin('tournament.update', 'tournament'), async (req, res, next) => {
    try {
      const tournament = await store.updateTournament(req.params.id, req.body ?? {});
      await recordAudit(req, res, {
        details: {
          fields: Object.keys(req.body ?? {}),
          status: tournament.status,
        },
      });
      res.json({
        success: true,
        tournament: serializeTournament(tournament),
        message: 'Tournoi mis à jour',
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/tournaments/:id/entries', requireAdmin, async (req, res, next) => {
    try {
      const entries = await store.listTournamentEntries(req.params.id);
      res.json({
        success: true,
        entries: entries.map(serializeTournamentEntry),
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/tournaments/:id/settle', requireAdmin, auditAdmin('tournament.settle', 'tournament'), async (req, res, next) => {
    try {
      const result = await store.settleTournament(req.params.id, {
        winners: Array.isArray(req.body?.winners) ? req.body.winners : [],
      });
      await recordAudit(req, res, {
        details: {
          winners: Array.isArray(req.body?.winners) ? req.body.winners.length : 0,
          totalPaidGNF: result.totalPaidGNF,
          remainingPrizePoolGNF: result.remainingPrizePoolGNF,
        },
      });
      res.json({
        success: true,
        tournament: serializeTournament(result.tournament),
        payouts: result.payouts,
        totalPaidGNF: result.totalPaidGNF,
        remainingPrizePoolGNF: result.remainingPrizePoolGNF,
        message: 'Tournoi clôturé et prix versés',
      });
    } catch (error) {
      next(error);
    }
  });

  router.post('/admin/tournaments/:id/cancel', requireAdmin, auditAdmin('tournament.cancel', 'tournament'), async (req, res, next) => {
    try {
      const result = await store.cancelTournament(req.params.id);
      await recordAudit(req, res, {
        details: {
          refunds: Array.isArray(result.refunds) ? result.refunds.length : 0,
          refundedGNF: result.refundedGNF,
        },
      });
      res.json({
        success: true,
        tournament: serializeTournament(result.tournament),
        refunds: result.refunds,
        refundedGNF: result.refundedGNF,
        message: 'Tournoi annulé et inscriptions remboursées',
      });
    } catch (error) {
      next(error);
    }
  });

  // --- Administration : défis 1v1 et concours de pronostics (Lot 3) -------

  router.get('/admin/challenges', requireAdmin, async (req, res, next) => {
    try {
      const list = await store.listAllChallenges({
        status: req.query.status ?? null,
        limit: req.query.limit,
      });
      res.json({
        success: true,
        config: store.getChallengeConfig(),
        challenges: list.map(serializeChallenge),
      });
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/challenges/:id', requireAdmin, async (req, res, next) => {
    try {
      const challenge = await store.getChallenge(req.params.id);
      res.json({ success: true, challenge: serializeChallenge(challenge) });
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/pronostics', requireAdmin, async (req, res, next) => {
    try {
      const contests = await store.listPronosticContests({
        status: req.query.status ?? null,
        limit: req.query.limit,
        includeCancelled: true,
      });
      res.json({
        success: true,
        config: pronostics.publicConfig(),
        contests: contests.map(serializePronosticContest),
      });
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/pronostics',
    requireAdmin,
    auditAdmin('pronostic.create', 'pronostic_contest'),
    async (req, res, next) => {
      try {
        const contest = await store.createPronosticContest(req.body ?? {});
        if (res.locals.audit) res.locals.audit.targetId = contest.id;
        await recordAudit(req, res, {
          statusCode: 201,
          details: {
            title: contest.title,
            entryFeeGnf: contest.entryFeeGnf,
            prizePoolGnf: contest.prizePoolGnf,
            closesAt: iso(contest.closesAt),
            matches: contest.matches.map((match) => match.id),
          },
        });
        res.status(201).json({
          success: true,
          contest: serializePronosticContest(contest),
          message: 'Concours de pronostics créé',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.get('/admin/pronostics/:id', requireAdmin, async (req, res, next) => {
    try {
      const contest = await store.getPronosticContest(req.params.id);
      const entries = await store.listPronosticEntries(contest.id);
      res.json({
        success: true,
        config: pronostics.publicConfig(),
        contest: serializePronosticContest(contest),
        entries: entries.map((entry) =>
          serializePronosticEntry(entry, { admin: true }),
        ),
      });
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/pronostics/:id/close',
    requireAdmin,
    auditAdmin('pronostic.close', 'pronostic_contest'),
    async (req, res, next) => {
      try {
        const result = await store.closePronosticContest(req.params.id);
        await recordAudit(req, res, {
          details: {
            status: result.contest.status,
            duplicated: result.duplicated,
          },
        });
        res.json({
          success: true,
          duplicated: result.duplicated,
          contest: serializePronosticContest(result.contest),
          message: result.duplicated
            ? 'Concours déjà clôturé'
            : 'Concours clôturé',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/pronostics/:id/settle',
    requireAdmin,
    auditAdmin('pronostic.settle', 'pronostic_contest'),
    async (req, res, next) => {
      try {
        const result = await store.settlePronosticContest(req.params.id);
        await recordAudit(req, res, {
          details: {
            entriesCount: result.entriesCount,
            prizePoolGNF: result.prizePoolGNF,
            totalPaidGNF: result.totalPaidGNF,
            payouts: result.payouts.map((payout) => ({
              userId: payout.userId,
              rank: payout.rank,
              amountGNF: payout.amountGNF,
            })),
          },
        });
        res.json({
          success: true,
          contest: serializePronosticContest(result.contest),
          payouts: result.payouts,
          entriesCount: result.entriesCount,
          prizePoolGNF: result.prizePoolGNF,
          totalPaidGNF: result.totalPaidGNF,
          message: 'Concours réglé et prix versés',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/pronostics/:id/cancel',
    requireAdmin,
    auditAdmin('pronostic.cancel', 'pronostic_contest'),
    async (req, res, next) => {
      try {
        const result = await store.cancelPronosticContest(req.params.id);
        await recordAudit(req, res, {
          details: {
            refunds: result.refunds.length,
            refundedGNF: result.refundedGNF,
          },
        });
        res.json({
          success: true,
          contest: serializePronosticContest(result.contest),
          refunds: result.refunds,
          refundedGNF: result.refundedGNF,
          message: 'Concours annulé et frais d’entrée remboursés',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : paris sportifs football ---------------------------

  router.get('/admin/football/matches', requireAdmin, async (req, res, next) => {
    try {
      const matches = await store.listFootballMatches({
        status: req.query.status ?? 'all',
        limit: req.query.limit,
        sport: req.query.sport ?? null,
        // L'administration garde tout l'historique des matchs réglés, même
        // après leur sortie de la liste publique « Terminés » (24 h).
        includeArchivedSettled: true,
      });
      res.json({
        success: true,
        matches: matches.map(football.serializeFootballMatch),
      });
    } catch (error) {
      next(error);
    }
  });

  // Import idempotent d'un match par le service IA (source externe) : créé
  // s'il est inconnu, mis à jour tant qu'il est ouvert, jamais rouvert une
  // fois réglé ou annulé. `startsAt` peut être passé pour un match en direct.
  router.post(
    '/admin/football/matches/import',
    requireAdmin,
    auditAdmin('football.match.import', 'football_match'),
    async (req, res, next) => {
      try {
        const result = await store.importFootballMatch(req.body ?? {});
        if (res.locals.audit) res.locals.audit.targetId = result.match.id;
        await recordAudit(req, res, {
          statusCode: result.created ? 201 : 200,
          details: {
            source: result.match.source,
            externalId: result.match.externalId,
            sport: result.match.sport,
            created: result.created,
            homeTeam: result.match.homeTeam,
            awayTeam: result.match.awayTeam,
            status: result.match.status,
            startsAt: iso(result.match.startsAt),
            aiManaged: Boolean(result.match.aiManaged),
            live: result.match.live
              ? {
                  homeGoals: result.match.live.homeGoals,
                  awayGoals: result.match.live.awayGoals,
                  minute: result.match.live.minute,
                }
              : null,
          },
        });
        res.status(result.created ? 201 : 200).json({
          success: true,
          match: football.serializeFootballMatch(result.match),
          created: result.created,
          message: result.created ? 'Match importé' : 'Match importé (mis à jour)',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/football/matches',
    requireAdmin,
    auditAdmin('football.match.create', 'football_match'),
    async (req, res, next) => {
      try {
        const match = await store.createFootballMatch(req.body ?? {});
        if (res.locals.audit) res.locals.audit.targetId = match.id;
        await recordAudit(req, res, {
          statusCode: 201,
          details: {
            sport: match.sport,
            homeTeam: match.homeTeam,
            awayTeam: match.awayTeam,
            startsAt: iso(match.startsAt),
            markets: {
              matchResult: match.markets.matchResult,
              doubleChance: match.markets.doubleChance,
              totals: match.markets.totals,
              handicap: match.markets.handicap,
              drawNoBet: match.markets.drawNoBet,
              btts: match.markets.btts,
              oddEven: match.markets.oddEven,
              firstHalfResult: match.markets.firstHalfResult,
              goalsBands: match.markets.goalsBands,
            },
            liveBettingEnabled: match.liveBettingEnabled,
            cashoutEnabled: match.cashoutEnabled,
          },
        });
        res.status(201).json({
          success: true,
          match: football.serializeFootballMatch(match),
          message: 'Match créé',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.patch(
    '/admin/football/matches/:id',
    requireAdmin,
    auditAdmin('football.match.update', 'football_match'),
    async (req, res, next) => {
      try {
        const match = await store.updateFootballMatch(
          req.params.id,
          req.body ?? {},
        );
        await recordAudit(req, res, {
          details: {
            fields: Object.keys(req.body ?? {}),
            status: match.status,
          },
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(match),
          message: 'Match mis à jour',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.get(
    '/admin/football/matches/:id/bets',
    requireAdmin,
    async (req, res, next) => {
      try {
        const match = await store.getFootballMatch(req.params.id);
        if (!match) {
          throw new ApiError('match_not_found', 'Match inconnu', 404);
        }
        const entries = await store.listFootballBetsByMatch(req.params.id, {
          limit: req.query.limit,
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(match),
          bets: entries.map(({ bet, displayName, match, matches }) => ({
            ...football.serializeFootballBet(bet, {
              match,
              matchesById: matches,
              cashoutOfferGNF: football.cashoutOfferGNF({
                bet,
                match,
                matchesById: matches,
              }),
            }),
            displayName: displayName ?? null,
          })),
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/football/matches/:id/close',
    requireAdmin,
    auditAdmin('football.match.close', 'football_match'),
    async (req, res, next) => {
      try {
        const result = await store.closeFootballMatch(req.params.id);
        await recordAudit(req, res, {
          details: {
            status: result.match.status,
            duplicated: result.duplicated,
          },
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(result.match),
          duplicated: result.duplicated,
          message: result.duplicated
            ? 'Match déjà clôturé'
            : 'Match clôturé : paris fermés',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/football/matches/:id/settle',
    requireAdmin,
    auditAdmin('football.match.settle', 'football_match'),
    async (req, res, next) => {
      try {
        const result = await store.settleFootballMatch(req.params.id, {
          homeGoals: req.body?.homeGoals,
          awayGoals: req.body?.awayGoals,
          halfTimeHomeGoals: req.body?.halfTimeHomeGoals,
          halfTimeAwayGoals: req.body?.halfTimeAwayGoals,
        });
        await recordAudit(req, res, {
          details: {
            score: result.match.score,
            halfTimeScore: result.match.halfTimeScore ?? null,
            settledBets: result.settledBets,
            wonBets: result.wonBets,
            lostBets: result.lostBets,
            refundedBets: result.refundedBets ?? 0,
            refundedGNF: result.refundedGNF ?? 0,
            voidedComboLegs: result.voidedComboLegs ?? 0,
            totalPaidGNF: result.totalPayoutGNF,
            duplicated: result.duplicated,
          },
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(result.match),
          settledBets: result.settledBets,
          wonBets: result.wonBets,
          lostBets: result.lostBets,
          refundedBets: result.refundedBets ?? 0,
          refundedGNF: result.refundedGNF ?? 0,
          voidedComboLegs: result.voidedComboLegs ?? 0,
          totalPaidGNF: result.totalPayoutGNF,
          duplicated: result.duplicated,
          message: result.duplicated
            ? 'Match déjà réglé avec ce score'
            : 'Match réglé et gains crédités',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/football/matches/:id/cancel',
    requireAdmin,
    auditAdmin('football.match.cancel', 'football_match'),
    async (req, res, next) => {
      try {
        const result = await store.cancelFootballMatch(req.params.id, {
          reason: req.body?.reason ?? null,
        });
        await recordAudit(req, res, {
          details: {
            refundedBets: result.refundedBets,
            refundedGNF: result.refundedGNF,
            voidedComboLegs: result.voidedComboLegs ?? 0,
            duplicated: result.duplicated,
            reason: result.match.cancelReason ?? null,
          },
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(result.match),
          refundedBets: result.refundedBets,
          refundedGNF: result.refundedGNF,
          voidedComboLegs: result.voidedComboLegs ?? 0,
          duplicated: result.duplicated,
          message: result.duplicated
            ? 'Match déjà annulé'
            : 'Match annulé et mises remboursées',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // Score en direct poussé par le service IA : ferme les paris et expose le
  // score courant au joueur sans toucher aux soldes ni aux paris en attente.
  router.post(
    '/admin/football/matches/:id/live',
    requireAdmin,
    auditAdmin('football.match.live', 'football_match'),
    async (req, res, next) => {
      try {
        const result = await store.setFootballMatchLive(
          req.params.id,
          req.body ?? {},
        );
        await recordAudit(req, res, {
          details: {
            status: result.match.status,
            live: result.match.live
              ? {
                  homeGoals: result.match.live.homeGoals,
                  awayGoals: result.match.live.awayGoals,
                  minute: result.match.live.minute,
                  period: result.match.live.period,
                }
              : null,
          },
        });
        res.json({
          success: true,
          match: football.serializeFootballMatch(result.match),
          message: 'Score en direct mis à jour',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : codes promo ---------------------------------------

  router.get('/admin/promos', requireAdmin, async (req, res, next) => {
    try {
      const promos = await store.listPromoCodes();
      res.json({ success: true, promos });
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/promos',
    requireAdmin,
    auditAdmin('promo.create', 'promo'),
    async (req, res, next) => {
      try {
        const promo = await store.createPromoCode(req.body ?? {});
        if (res.locals.audit) res.locals.audit.targetId = promo.code;
        await recordAudit(req, res, {
          statusCode: 201,
          details: {
            code: promo.code,
            amountGNF: promo.amountGNF,
            maxRedemptions: promo.maxRedemptions,
            active: promo.active,
            expiresAt: iso(promo.expiresAt),
          },
        });
        res.status(201).json({
          success: true,
          promo,
          message: 'Code promo créé',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.patch(
    '/admin/promos/:code',
    requireAdmin,
    auditAdmin('promo.update', 'promo'),
    async (req, res, next) => {
      try {
        const promo = await store.updatePromoCode(
          req.params.code,
          req.body ?? {},
        );
        if (res.locals.audit) res.locals.audit.targetId = promo.code;
        await recordAudit(req, res, {
          details: {
            code: promo.code,
            amountGNF: promo.amountGNF,
            maxRedemptions: promo.maxRedemptions,
            active: promo.active,
            expiresAt: iso(promo.expiresAt),
          },
        });
        res.json({
          success: true,
          promo,
          message: 'Code promo mis à jour',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : IA autonome (service Python séparé) ---------------
  //
  // Les routes /api/admin/ai/... relaient vers le service Python
  // (AI_SERVICE_URL) avec le jeton de service. Le jeton administrateur de
  // Gestion WinnerLife reste le seul exposé au navigateur ; chaque action de
  // contrôle (pause, reprise, scan, réglages) est inscrite au journal d'audit.

  const aiDisabled = (res) =>
    res.status(503).json({
      success: false,
      error:
        'Service IA autonome non configuré (AI_SERVICE_URL absent côté backend).',
      code: 'ai_disabled',
    });

  router.get('/admin/ai/status', requireAdmin, async (req, res, next) => {
    if (!ai) return aiDisabled(res);
    try {
      res.json(await ai.status());
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/ai/actions', requireAdmin, async (req, res, next) => {
    if (!ai) return aiDisabled(res);
    try {
      res.json(
        await ai.actions({
          limit: req.query.limit,
          action: req.query.action,
          success: req.query.success,
        }),
      );
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/ai/events', requireAdmin, async (req, res, next) => {
    if (!ai) return aiDisabled(res);
    try {
      res.json(await ai.events({ limit: req.query.limit }));
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/ai/config', requireAdmin, async (req, res, next) => {
    if (!ai) return aiDisabled(res);
    try {
      res.json(await ai.getConfig());
    } catch (error) {
      next(error);
    }
  });

  router.patch(
    '/admin/ai/config',
    requireAdmin,
    auditAdmin('ai.config.update', 'ai_service', {
      targetId: () => 'autonomous',
    }),
    async (req, res, next) => {
      if (!ai) return aiDisabled(res);
      try {
        const result = await ai.updateConfig(req.body ?? {});
        await recordAudit(req, res, {
          details: {
            fields: Object.keys(req.body ?? {}),
            config: result.config ?? result,
          },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/ai/pause',
    requireAdmin,
    auditAdmin('ai.pause', 'ai_service', {
      targetId: () => 'autonomous',
    }),
    async (req, res, next) => {
      if (!ai) return aiDisabled(res);
      try {
        const result = await ai.pause();
        await recordAudit(req, res, {
          details: { paused: result.paused ?? true },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/ai/resume',
    requireAdmin,
    auditAdmin('ai.resume', 'ai_service', {
      targetId: () => 'autonomous',
    }),
    async (req, res, next) => {
      if (!ai) return aiDisabled(res);
      try {
        const result = await ai.resume();
        await recordAudit(req, res, {
          details: { paused: result.paused ?? false },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/ai/run',
    requireAdmin,
    auditAdmin('ai.run', 'ai_service', {
      targetId: () => 'autonomous',
    }),
    async (req, res, next) => {
      if (!ai) return aiDisabled(res);
      try {
        const result = await ai.run();
        await recordAudit(req, res, {
          details: { started: Boolean(result.started) },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : agrégateur de paiements (service Python) ----------
  //
  // Les routes /api/admin/payments/... relaient vers le service Python
  // (PAYMENTS_SERVICE_URL) avec le jeton PAYMENTS_SERVICE_TOKEN. Le jeton
  // administrateur de Gestion reste le seul exposé au navigateur ; chaque
  // action (rapprochement, renvoi de rappel, simulation sandbox) est inscrite
  // au journal d'audit.

  const paymentsDisabled = (res) =>
    res.status(503).json({
      success: false,
      error:
        payments && payments.tokenConfigured === false
          ? 'Service d’agrégation de paiements non configuré : PAYMENTS_SERVICE_TOKEN manquant côté backend.'
          : 'Service d’agrégation de paiements non configuré (PAYMENTS_SERVICE_URL absent côté backend).',
      code: 'payments_disabled',
    });

  const requirePayments = (req, res, next) => {
    if (!paymentsConfigured()) return paymentsDisabled(res);
    return next();
  };

  router.get('/admin/payments/status', requireAdmin, requirePayments, async (req, res, next) => {
    try {
      res.json(await payments.status());
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/payments/intents', requireAdmin, requirePayments, async (req, res, next) => {
    try {
      res.json(
        await payments.listIntents({
          kind: req.query.kind || null,
          status: req.query.status || null,
          callbackStatus: req.query.callbackStatus || null,
          limit: req.query.limit || null,
          offset: req.query.offset || null,
        }),
      );
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/payments/intents/:id', requireAdmin, requirePayments, async (req, res, next) => {
    try {
      res.json(await payments.getIntent(req.params.id));
    } catch (error) {
      next(error);
    }
  });

  router.get('/admin/payments/reconciliation', requireAdmin, requirePayments, async (req, res, next) => {
    try {
      res.json(await payments.reconciliationRuns({ limit: req.query.limit || null }));
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/payments/reconcile',
    requireAdmin,
    requirePayments,
    auditAdmin('payments.reconcile.run', 'payments_service', {
      targetId: () => 'all',
    }),
    async (req, res, next) => {
      try {
        const result = await payments.reconcileAll();
        const run = result?.run ?? {};
        await recordAudit(req, res, {
          details: {
            runId: run.id ?? null,
            checked: Number(run.checked) || 0,
            updated: Number(run.updated) || 0,
            manualReview: Number(run.manualReview) || 0,
            errors: Number(run.errors) || 0,
          },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/payments/intents/:id/reconcile',
    requireAdmin,
    requirePayments,
    auditAdmin('payments.intent.reconcile', 'payment_intent'),
    async (req, res, next) => {
      try {
        const result = await payments.reconcileIntent(req.params.id);
        const intent = result?.intent ?? null;
        await recordAudit(req, res, {
          details: {
            reference: intent?.reference ?? null,
            transactionId: intent?.transactionId ?? null,
            status: intent?.status ?? null,
            callbackStatus: intent?.callbackStatus ?? null,
          },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/payments/intents/:id/callback',
    requireAdmin,
    requirePayments,
    auditAdmin('payments.callback.resend', 'payment_intent'),
    async (req, res, next) => {
      try {
        const result = await payments.resendCallback(req.params.id);
        const intent = result?.intent ?? null;
        await recordAudit(req, res, {
          details: {
            reference: intent?.reference ?? null,
            status: intent?.status ?? null,
            callbackStatus: intent?.callbackStatus ?? null,
            callbackAttempts: Number(intent?.callbackAttempts) || 0,
            callbackLastError: intent?.callbackLastError ?? null,
          },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  router.post(
    '/admin/payments/intents/:id/simulate',
    requireAdmin,
    requirePayments,
    auditAdmin('payments.intent.simulate', 'payment_intent'),
    async (req, res, next) => {
      try {
        const outcome = String(req.body?.outcome ?? '').trim().toLowerCase();
        const result = await payments.simulateIntent(req.params.id, outcome);
        await recordAudit(req, res, {
          details: {
            outcome,
            result: result?.result ?? null,
            reference: result?.intent?.reference ?? null,
            status: result?.intent?.status ?? null,
          },
        });
        res.json(result);
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : réglages globaux de l'application joueur ----------

  router.get('/admin/settings', requireAdmin, async (req, res, next) => {
    try {
      const config = await store.getAppConfig();
      res.json({ success: true, settings: serializeAppConfig(config) });
    } catch (error) {
      next(error);
    }
  });

  const updateSettingsHandler = async (req, res, next) => {
    try {
      const before = await store.getAppConfig();
      const config = await store.updateAppConfig(req.body ?? {}, {
        updatedBy: adminActor(req),
      });
      const disabledGames = Object.entries(config.games)
        .filter(([, enabled]) => enabled === false)
        .map(([key]) => key);
      await recordAudit(req, res, {
        details: {
          fields: Object.keys(req.body ?? {}),
          maintenanceEnabled: config.maintenanceEnabled,
          previousMaintenanceEnabled: Boolean(before.maintenanceEnabled),
          communityEnabled: config.communityEnabled !== false,
          recentWinnersEnabled: config.recentWinnersEnabled !== false,
          disabledGames,
          announcementLength: (config.announcement ?? '').length,
        },
      });
      res.json({
        success: true,
        settings: serializeAppConfig(config),
        message: config.maintenanceEnabled
          ? 'Réglages enregistrés : maintenance activée'
          : 'Réglages enregistrés',
      });
    } catch (error) {
      next(error);
    }
  };

  router.put(
    '/admin/settings',
    requireAdmin,
    auditAdmin('settings.update', 'settings', {
      targetId: () => 'default',
    }),
    updateSettingsHandler,
  );
  router.patch(
    '/admin/settings',
    requireAdmin,
    auditAdmin('settings.update', 'settings', {
      targetId: () => 'default',
    }),
    updateSettingsHandler,
  );

  // --- Administration : publicités (image et texte) -----------------------

  router.get('/admin/ads', requireAdmin, async (req, res, next) => {
    try {
      const ads = await store.listAds();
      res.json({ success: true, ads: ads.map(serializeAd) });
    } catch (error) {
      next(error);
    }
  });

  // Aperçu admin : sert aussi l'image des publicités désactivées, jamais
  // exposée par la route publique.
  router.get('/admin/ads/:id/image', requireAdmin, async (req, res, next) => {
    try {
      const image = await store.getAdImage(req.params.id, { activeOnly: false });
      sendAdImage(res, image, 'private, max-age=300');
    } catch (error) {
      next(error);
    }
  });

  router.post(
    '/admin/ads',
    requireAdmin,
    auditAdmin('ads.create', 'ad'),
    async (req, res, next) => {
      try {
        const ad = await store.createAd(req.body ?? {}, {
          updatedBy: adminActor(req),
        });
        if (res.locals.audit) res.locals.audit.targetId = ad.id;
        await recordAudit(req, res, {
          details: {
            title: ad.title,
            active: ad.active,
            hasImage: ad.hasImage,
          },
        });
        res.status(201).json({
          success: true,
          ad: serializeAd(ad),
          message: 'Publicité créée',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.patch(
    '/admin/ads/:id',
    requireAdmin,
    auditAdmin('ads.update', 'ad'),
    async (req, res, next) => {
      try {
        const ad = await store.updateAd(req.params.id, req.body ?? {}, {
          updatedBy: adminActor(req),
        });
        await recordAudit(req, res, {
          details: {
            fields: Object.keys(req.body ?? {}),
            title: ad.title,
            active: ad.active,
            hasImage: ad.hasImage,
          },
        });
        res.json({
          success: true,
          ad: serializeAd(ad),
          message: 'Publicité mise à jour',
        });
      } catch (error) {
        next(error);
      }
    },
  );

  router.delete(
    '/admin/ads/:id',
    requireAdmin,
    auditAdmin('ads.delete', 'ad'),
    async (req, res, next) => {
      try {
        const ad = await store.deleteAd(req.params.id);
        await recordAudit(req, res, {
          details: { title: ad.title },
        });
        res.json({ success: true, deletedId: ad.id, message: 'Publicité supprimée' });
      } catch (error) {
        next(error);
      }
    },
  );

  // --- Administration : journal d'audit -----------------------------------

  router.get('/admin/audit', requireAdmin, auditAdmin('audit.view', 'audit'), async (req, res, next) => {
    try {
      const entries = await store.listAdminAudit({
        action: req.query.action || null,
        targetType: req.query.targetType || null,
        targetId: req.query.targetId || null,
        limit: req.query.limit,
        before: req.query.before || null,
      });
      await recordAudit(req, res, {
        details: {
          action: req.query.action || null,
          targetType: req.query.targetType || null,
          targetId: req.query.targetId || null,
          count: entries.length,
        },
      });
      res.json({ success: true, entries: entries.map(serializeAuditEntry) });
    } catch (error) {
      next(error);
    }
  });

  // --- Erreurs ------------------------------------------------------------

  // eslint-disable-next-line no-unused-vars
  router.use(async (error, req, res, next) => {
    if (error?.type === 'entity.parse.failed') {
      await recordAudit(req, res, {
        statusCode: 400,
        details: { error: { code: 'invalid_json', message: 'Corps JSON invalide' } },
      });
      return res.status(400).json({
        success: false,
        error: 'Corps de requête JSON invalide',
        code: 'invalid_json',
      });
    }
    if (error instanceof ApiError) {
      await recordAudit(req, res, {
        statusCode: error.httpStatus,
        details: { error: { code: error.code, message: error.message } },
      });
      return res.status(error.httpStatus).json({
        success: false,
        error: error.message,
        code: error.code,
      });
    }
    await recordAudit(req, res, {
      statusCode: 500,
      details: { error: { code: 'internal_error', message: 'Erreur interne' } },
    });
    console.error('[API] erreur inattendue:', error);
    return res.status(500).json({
      success: false,
      error: 'Erreur interne du serveur',
      code: 'internal_error',
    });
  });

  router.dispose = () => {
    adminFailures?.dispose();
    authFailures?.dispose();
  };

  return router;
}

module.exports = { createApi, serializeKyc, serializeTournament, serializeTransaction };
