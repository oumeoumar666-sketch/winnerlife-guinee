'use strict';

// Couche de données de WinnerLife.
//
// Deux implémentations derrière exactement la même interface :
//   - PostgresStore : la vraie base (Render Postgres, Supabase, VPS…).
//   - MemoryStore   : repli en mémoire, pour développer et tester sans base.
//
// Toute la logique d'argent est ici et nulle part ailleurs : le solde est un
// cache, le journal `transactions` est la vérité comptable, et chaque débit
// ou crédit passe par une transaction SQL (ou une opération atomique en
// mémoire) pour qu'un plantage ne laisse jamais un solde faux.

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const { normalizePaymentReference } = require('./payments');
// Erreur métier commune, convertie en réponse HTTP par la couche API.
const { ApiError } = require('./errors');
const { safeSecretEquals } = require('./security');
const football = require('./football');
const promo = require('./promo');
const jackpot = require('./jackpot');
const loto = require('./loto');
const virtualLeague = require('./virtual_league');
const challenges = require('./challenges');
const pronostics = require('./pronostics');

const PHONE_RE = /^\+?[0-9]{6,20}$/;
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

/** Normalise un numéro guinéen (+224 62X XX XX XX → 22462XXXXXX). */
function normalizePhone(raw) {
  const cleaned = String(raw ?? '').replace(/[\s.\-()]/g, '');
  const withPrefix = cleaned.startsWith('+224') ? cleaned.slice(4) : cleaned;
  const digits = withPrefix.replace(/^0+/, '');
  if (!/^[0-9]{6,15}$/.test(digits)) {
    throw new ApiError('invalid_phone', 'Numéro de téléphone invalide');
  }
  return `+224${digits}`;
}

/** Normalise une adresse e-mail utilisée comme identifiant de connexion. */
function normalizeEmail(raw) {
  const email = String(raw ?? '').trim().toLowerCase();
  if (email.length < 5 || email.length > 254 || !EMAIL_RE.test(email)) {
    throw new ApiError('invalid_email', 'Adresse e-mail invalide');
  }
  return email;
}

/** Valide un montant en GNF (entier strict, jamais de flottant). */
function toGnf(value, { min = 1, max = 100000000 } = {}) {
  const amount = Number(value);
  if (!Number.isInteger(amount) || amount < min || amount > max) {
    throw new ApiError('invalid_amount', 'Montant invalide');
  }
  return amount;
}

function newId(prefix) {
  return `${prefix}_${crypto.randomUUID()}`;
}

/** Clé d'idempotence obligatoire pour tout pari (jamais de double débit). */
function normalizeIdempotencyKey(value) {
  const key = typeof value === 'string' ? value.trim() : '';
  if (!key || key.length > 128) {
    throw new ApiError(
      'idempotency_required',
      'Clé d’idempotence requise pour enregistrer le pari',
    );
  }
  return key;
}

function hashCode(phone, code) {
  return crypto.createHash('sha256').update(`${phone}:${code}`).digest('hex');
}

/**
 * Empreinte d'un jeton de session : la base ne conserve jamais le jeton en
 * clair, seule son empreinte SHA-256 permet de le vérifier.
 */
function hashAuthToken(token) {
  return crypto.createHash('sha256').update(String(token)).digest('hex');
}

/** Compare un code saisi à l'empreinte enregistrée, en temps constant. */
function codeMatches(expectedHash, owner, code) {
  return safeSecretEquals(String(expectedHash ?? ''), hashCode(owner, code));
}

const CODE_TTL_MS = 10 * 60 * 1000;
const CODE_COOLDOWN_MS = 60 * 1000;
// Même délai de renvoi que Sakitoo (~30 s) pour un code téléphone.
const PHONE_CODE_COOLDOWN_MS = 30 * 1000;
// Au-delà de cinq codes faux, le code est verrouillé jusqu'à expiration ou
// jusqu'à la demande d'un nouveau code.
const MAX_CODE_ATTEMPTS = 5;
// Durée de vie d'une session, renouvelée à chaque connexion réussie.
const SESSION_TTL_MS = (() => {
  const days = Number(process.env.SESSION_TTL_DAYS ?? 30);
  return (Number.isFinite(days) && days > 0 ? days : 30) * 24 * 60 * 60 * 1000;
})();

function codeLockedError() {
  return new ApiError(
    'too_many_attempts',
    'Trop de tentatives. Demandez un nouveau code.',
    429,
  );
}

function accountBlockedError() {
  return new ApiError(
    'account_blocked',
    'Ce compte est bloqué. Contactez le support.',
    403,
  );
}

// Le journal d'audit en mémoire est borné : en production, PostgreSQL conserve
// l'historique complet. En développement, 5 000 entrées suffisent à contrôler.
const ADMIN_AUDIT_MAX_MEMORY = 5000;
const ADMIN_AUDIT_MAX_LIMIT = 500;

function displayNameFor(phone) {
  return `Joueur ${phone.slice(-4)}`;
}

function displayNameForEmail(email) {
  const local = String(email).split('@')[0].replace(/[^A-Za-z0-9._-]/g, '');
  return local ? `Joueur ${local.slice(0, 24)}` : 'Joueur WinnerLife';
}

// Libellés publics des jeux de casino pour le fil des gains récents.
const PUBLIC_CASINO_LABELS = {
  roulette: 'Roulette',
  slots: 'Machine à sous',
  aviator: 'Aviator',
  mines: 'Mines',
  plinko: 'Plinko',
  wheel: 'Roue de la fortune',
  penalty: 'Penalty Kick',
  virtual: 'Ligue WinnerLife',
  loto: 'Loto',
  jackpot: 'Jackpot',
};

/**
 * Nom public abrégé d'un gagnant : jamais de contact, ni de nom complet.
 * Les pseudos générés (« Joueur 1234 ») sont conservés tels quels ; un nom
 * civil est réduit au prénom suivi de l'initiale (« Mamadou D. »).
 */
function publicWinnerName(displayName) {
  const raw = String(displayName ?? '')
    .replace(/\s+/g, ' ')
    .trim();
  if (!raw) return 'Joueur WinnerLife';
  if (/^Joueur\b/i.test(raw)) return raw.slice(0, 24);
  const parts = raw.split(' ');
  if (parts.length === 1) return parts[0].slice(0, 18);
  const first = parts[0].slice(0, 16);
  const last = parts[parts.length - 1].slice(0, 1).toUpperCase();
  return `${first} ${last}.`;
}

function publicCasinoLabel(game) {
  return PUBLIC_CASINO_LABELS[String(game ?? '').toLowerCase()] ?? 'Casino';
}

const PUBLIC_WINNERS_LIMIT = 8;

// ---------------------------------------------------------------------------
// Validation des dossiers KYC
// ---------------------------------------------------------------------------

const KYC_ID_TYPES = new Set([
  'national_id',
  'passport',
  'driving_license',
  'consular_card',
]);

const KYC_DOCUMENT_MIME_TYPES = new Set([
  'image/jpeg',
  'image/png',
  'image/webp',
  'application/pdf',
]);

const KYC_MAX_DOCUMENT_BYTES = 4 * 1024 * 1024;

// ---------------------------------------------------------------------------
// Validation des tournois (administration)
// ---------------------------------------------------------------------------

const TOURNAMENT_GAMES = new Set([
  'chess',
  'roulette',
  'slots',
]);
const TOURNAMENT_FORMATS = new Set(['swiss', 'knockout', 'round_robin']);
const TOURNAMENT_EDITABLE_STATUSES = new Set(['open', 'running']);

// ---------------------------------------------------------------------------
// Configuration globale de l'application joueur (pilotée par Gestion)
// ---------------------------------------------------------------------------

const APP_GAME_KEYS = Object.freeze([
  'chess',
  'roulette',
  'slots',
  'aviator',
  'mines',
  'plinko',
  'wheel',
  'penalty',
  'virtual',
  'loto',
  'jackpot',
  'football',
  'tournaments',
  'challenges',
  'pronostics',
]);

const DEFAULT_MAINTENANCE_MESSAGE =
  'L’application est momentanément en maintenance. Revenez dans quelques instants.';

function defaultAppGames() {
  const games = {};
  for (const key of APP_GAME_KEYS) games[key] = true;
  return games;
}

function defaultAppConfig() {
  return {
    maintenanceEnabled: false,
    maintenanceMessage: DEFAULT_MAINTENANCE_MESSAGE,
    announcement: '',
    // Preuve sociale : la communauté (chiffres agrégés) et les derniers gains
    // (gagnants abrégés) sont affichés par défaut, coupables depuis Gestion.
    communityEnabled: true,
    recentWinnersEnabled: true,
    games: defaultAppGames(),
  };
}

function normalizeAppText(raw, { max, label }) {
  if (raw == null) return '';
  if (typeof raw !== 'string') {
    throw new ApiError('invalid_config', `${label} invalide`);
  }
  const text = raw.replace(/\s+/g, ' ').trim();
  if (text.length > max || /[\u0000-\u001f\u007f]/.test(text)) {
    throw new ApiError(
      'invalid_config',
      `${label} invalide (${max} caractères maximum)`,
    );
  }
  return text;
}

/**
 * Fusionne une mise à jour partielle de la configuration avec l'existante.
 * Seuls les champs fournis sont modifiés ; les clés inconnues sont refusées.
 */
function resolveAppConfig(input, previous = null) {
  if (input == null || typeof input !== 'object' || Array.isArray(input)) {
    throw new ApiError('invalid_config', 'Configuration invalide');
  }
  const allowed = new Set([
    'maintenanceEnabled',
    'maintenanceMessage',
    'announcement',
    'communityEnabled',
    'recentWinnersEnabled',
    'games',
  ]);
  for (const key of Object.keys(input)) {
    if (!allowed.has(key)) {
      throw new ApiError(
        'invalid_config',
        `Champ de configuration inconnu : ${key}`,
      );
    }
  }
  const base = previous ?? defaultAppConfig();
  const output = {
    maintenanceEnabled: Boolean(base.maintenanceEnabled),
    maintenanceMessage:
      base.maintenanceMessage || DEFAULT_MAINTENANCE_MESSAGE,
    announcement: base.announcement || '',
    communityEnabled: base.communityEnabled !== false,
    recentWinnersEnabled: base.recentWinnersEnabled !== false,
    games: { ...defaultAppGames(), ...(base.games ?? {}) },
  };
  if (input.maintenanceEnabled !== undefined) {
    if (typeof input.maintenanceEnabled !== 'boolean') {
      throw new ApiError(
        'invalid_config',
        'maintenanceEnabled doit valoir true ou false',
      );
    }
    output.maintenanceEnabled = input.maintenanceEnabled;
  }
  for (const key of ['communityEnabled', 'recentWinnersEnabled']) {
    if (input[key] === undefined) continue;
    if (typeof input[key] !== 'boolean') {
      throw new ApiError(
        'invalid_config',
        `${key} doit valoir true ou false`,
      );
    }
    output[key] = input[key];
  }
  if (input.maintenanceMessage !== undefined) {
    const message = normalizeAppText(input.maintenanceMessage, {
      max: 300,
      label: 'Message de maintenance',
    });
    output.maintenanceMessage = message || DEFAULT_MAINTENANCE_MESSAGE;
  }
  if (input.announcement !== undefined) {
    output.announcement = normalizeAppText(input.announcement, {
      max: 280,
      label: 'Annonce',
    });
  }
  if (input.games !== undefined) {
    if (
      input.games === null ||
      typeof input.games !== 'object' ||
      Array.isArray(input.games)
    ) {
      throw new ApiError('invalid_config', 'Activation des jeux invalide');
    }
    for (const [key, value] of Object.entries(input.games)) {
      if (!APP_GAME_KEYS.includes(key)) {
        throw new ApiError('invalid_config', `Jeu inconnu : ${key}`);
      }
      if (typeof value !== 'boolean') {
        throw new ApiError(
          'invalid_config',
          `Le jeu ${key} doit valoir true ou false`,
        );
      }
      output.games[key] = value;
    }
  }
  return output;
}

// ---------------------------------------------------------------------------
// Publicités affichées dans l'application joueur (gérées depuis Gestion)
// ---------------------------------------------------------------------------

const AD_MAX_COUNT = 20;
const AD_TITLE_MAX = 80;
const AD_BODY_MAX = 320;
const AD_MAX_IMAGE_BYTES = 2 * 1024 * 1024;
const AD_IMAGE_MIME_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);

function normalizeAdText(raw, { max, label, required = false }) {
  if (raw == null) {
    if (required) throw new ApiError('invalid_ad', `${label} obligatoire`);
    return '';
  }
  if (typeof raw !== 'string') {
    throw new ApiError('invalid_ad', `${label} invalide`);
  }
  const text = raw.replace(/\s+/g, ' ').trim();
  if (
    (required && !text) ||
    text.length > max ||
    /[\u0000-\u001f\u007f]/.test(text)
  ) {
    throw new ApiError(
      'invalid_ad',
      required && !text
        ? `${label} obligatoire`
        : `${label} invalide (${max} caractères maximum)`,
    );
  }
  return text;
}

/** Décode et vérifie une image publicitaire (signature réelle du fichier). */
function parseAdImageBase64(raw) {
  if (typeof raw !== 'string') {
    throw new ApiError('invalid_ad_image', 'Image publicitaire invalide');
  }
  const cleaned = raw
    .replace(/^data:[^;]+;base64,/, '')
    .replace(/\s/g, '');
  if (
    cleaned.length < 16 ||
    cleaned.length > Math.ceil((AD_MAX_IMAGE_BYTES * 4) / 3) + 4 ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(cleaned)
  ) {
    throw new ApiError(
      'invalid_ad_image',
      'Image publicitaire invalide ou trop volumineuse (2 Mo maximum)',
    );
  }
  const buffer = Buffer.from(cleaned, 'base64');
  if (buffer.length < 16 || buffer.length > AD_MAX_IMAGE_BYTES) {
    throw new ApiError(
      'invalid_ad_image',
      'Image publicitaire vide ou trop volumineuse (2 Mo maximum)',
    );
  }
  const imageMime = sniffDocumentMime(buffer);
  if (!imageMime || !AD_IMAGE_MIME_TYPES.has(imageMime)) {
    throw new ApiError(
      'invalid_ad_image_type',
      'Format d’image accepté : JPEG, PNG ou WebP',
    );
  }
  return { imageMime, imageBase64: buffer.toString('base64') };
}

/**
 * Valide une création ou une modification partielle de publicité. Les champs
 * inconnus sont refusés ; titre et texte sont obligatoires à la création.
 */
function resolveAdInput(input, { create = false } = {}) {
  if (input == null || typeof input !== 'object' || Array.isArray(input)) {
    throw new ApiError('invalid_ad', 'Publicité invalide');
  }
  const allowed = new Set([
    'title',
    'body',
    'active',
    'sortOrder',
    'imageBase64',
    'removeImage',
  ]);
  for (const key of Object.keys(input)) {
    if (!allowed.has(key)) {
      throw new ApiError('invalid_ad', `Champ publicitaire inconnu : ${key}`);
    }
  }
  const output = {};
  if (create || input.title !== undefined) {
    output.title = normalizeAdText(input.title, {
      max: AD_TITLE_MAX,
      label: 'Titre',
      required: true,
    });
  }
  if (create || input.body !== undefined) {
    output.body = normalizeAdText(input.body, {
      max: AD_BODY_MAX,
      label: 'Texte',
      required: true,
    });
  }
  if (input.active !== undefined) {
    if (typeof input.active !== 'boolean') {
      throw new ApiError('invalid_ad', 'active doit valoir true ou false');
    }
    output.active = input.active;
  } else if (create) {
    output.active = true;
  }
  if (input.sortOrder !== undefined) {
    const order = Number(input.sortOrder);
    if (!Number.isInteger(order) || order < 0 || order > 999) {
      throw new ApiError('invalid_ad', 'Ordre d’affichage invalide (0 à 999)');
    }
    output.sortOrder = order;
  } else if (create) {
    output.sortOrder = 0;
  }
  const hasImageReplacement =
    input.imageBase64 !== undefined &&
    input.imageBase64 !== null &&
    input.imageBase64 !== '';
  if (input.removeImage !== undefined && typeof input.removeImage !== 'boolean') {
    throw new ApiError('invalid_ad', 'removeImage doit valoir true ou false');
  }
  if (hasImageReplacement && input.removeImage === true) {
    throw new ApiError(
      'invalid_ad',
      'Impossible de remplacer et supprimer l’image en même temps',
    );
  }
  if (hasImageReplacement) {
    Object.assign(output, parseAdImageBase64(input.imageBase64));
  } else if (input.removeImage === true) {
    output.removeImage = true;
  }
  return output;
}

/** Vue allégée d'une publicité (jamais les octets de l'image en liste). */
function adSummary(ad) {
  return {
    id: ad.id,
    title: ad.title,
    body: ad.body,
    active: ad.active !== false,
    sortOrder: Number.isInteger(Number(ad.sortOrder)) ? Number(ad.sortOrder) : 0,
    imageMime: ad.imageMime ?? null,
    hasImage: Boolean(ad.hasImage ?? ad.imageMime ?? ad.imageBase64),
    createdAt: ad.createdAt ?? null,
    updatedAt: ad.updatedAt ?? null,
    updatedBy: ad.updatedBy ?? null,
  };
}

/** Motif obligatoire et borné pour tout ajustement manuel de solde. */
function normalizeAdjustmentReason(raw) {
  if (typeof raw !== 'string') {
    throw new ApiError('missing_reason', 'Motif de l’ajustement obligatoire');
  }
  const text = raw.replace(/\s+/g, ' ').trim();
  if (
    text.length < 3 ||
    text.length > 200 ||
    /[\u0000-\u001f\u007f]/.test(text)
  ) {
    throw new ApiError(
      'invalid_reason',
      'Motif invalide (3 à 200 caractères)',
    );
  }
  return text;
}

function normalizeAdjustmentKey(raw) {
  if (raw == null) return null;
  const key = String(raw).trim();
  if (!key) return null;
  if (key.length > 128) {
    throw new ApiError('invalid_idempotency_key', 'Clé d’idempotence invalide');
  }
  return key;
}

function clampLimit(value, fallback = 100, max = 500) {
  const number = Number(value);
  if (!Number.isFinite(number) || number <= 0) return fallback;
  return Math.max(1, Math.min(Math.floor(number), max));
}

function toIntegerInRange(value, { min, max, code, message }) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) {
    throw new ApiError(code, message);
  }
  return number;
}

function parseStartsAt(value) {
  if (value === null || value === undefined || value === '') return null;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) {
    throw new ApiError('invalid_starts_at', 'Date de début invalide');
  }
  return date;
}

/**
 * Valide les champs d'un tournoi. `requireName` distingue la création d'une
 * modification partielle : en modification, seuls les champs fournis sont
 * contrôlés et renvoyés.
 */
function validateTournamentFields(input, { requireName = true } = {}) {
  const source = input ?? {};
  const output = {};
  const provided = (key) => source[key] !== undefined;

  if (requireName || provided('name')) {
    const name = String(source.name ?? '').trim();
    if (name.length < 3 || name.length > 120) {
      throw new ApiError('invalid_name', 'Nom du tournoi invalide (3 à 120 caractères)');
    }
    output.name = name;
  }

  if (requireName || provided('game')) {
    const game = String(source.game ?? 'chess').trim();
    if (!TOURNAMENT_GAMES.has(game)) {
      throw new ApiError('invalid_game', 'Jeu du tournoi inconnu');
    }
    output.game = game;
  }

  if (requireName || provided('format')) {
    const format = String(source.format ?? 'swiss').trim();
    if (!TOURNAMENT_FORMATS.has(format)) {
      throw new ApiError('invalid_format', 'Format de tournoi inconnu');
    }
    output.format = format;
  }

  if (requireName || provided('entryFeeGnf')) {
    output.entryFeeGnf = toIntegerInRange(source.entryFeeGnf ?? 0, {
      min: 0,
      max: 100000000,
      code: 'invalid_entry_fee',
      message: 'Frais d’entrée invalides',
    });
  }

  if (requireName || provided('maxPlayers')) {
    output.maxPlayers = toIntegerInRange(source.maxPlayers ?? 32, {
      min: 2,
      max: 256,
      code: 'invalid_max_players',
      message: 'Nombre de joueurs invalide (2 à 256)',
    });
  }

  if (requireName || provided('rounds')) {
    output.rounds = toIntegerInRange(source.rounds ?? 5, {
      min: 1,
      max: 20,
      code: 'invalid_rounds',
      message: 'Nombre de rondes invalide (1 à 20)',
    });
  }

  if (requireName || provided('moveTimeMs')) {
    output.moveTimeMs = toIntegerInRange(source.moveTimeMs ?? 60000, {
      min: 5000,
      max: 3600000,
      code: 'invalid_move_time',
      message: 'Temps par coup invalide',
    });
  }

  if (requireName || provided('prizePoolGnf')) {
    output.prizePoolGnf = toIntegerInRange(source.prizePoolGnf ?? 0, {
      min: 0,
      max: 100000000,
      code: 'invalid_prize_pool',
      message: 'Cagnotte invalide',
    });
  }

  if (requireName || provided('startsAt')) {
    output.startsAt = parseStartsAt(source.startsAt);
  }

  return output;
}

/** Vérifie la signature réelle du fichier, pas seulement le type annoncé. */
function sniffDocumentMime(buffer) {
  if (buffer.length >= 3 && buffer[0] === 0xff && buffer[1] === 0xd8 && buffer[2] === 0xff) {
    return 'image/jpeg';
  }
  if (
    buffer.length >= 8 &&
    buffer.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
  ) {
    return 'image/png';
  }
  if (
    buffer.length >= 12 &&
    buffer.toString('ascii', 0, 4) === 'RIFF' &&
    buffer.toString('ascii', 8, 12) === 'WEBP'
  ) {
    return 'image/webp';
  }
  if (buffer.length >= 5 && buffer.toString('ascii', 0, 5) === '%PDF-') {
    return 'application/pdf';
  }
  return null;
}

function validateBirthDate(value) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(value ?? '').trim());
  if (!match) {
    throw new ApiError('invalid_birth_date', 'Date de naissance invalide (AAAA-MM-JJ)');
  }
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const date = new Date(Date.UTC(year, month - 1, day));
  if (
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== month - 1 ||
    date.getUTCDate() !== day
  ) {
    throw new ApiError('invalid_birth_date', 'Date de naissance invalide');
  }
  const now = new Date();
  let age = now.getUTCFullYear() - year;
  if (
    now.getUTCMonth() < month - 1 ||
    (now.getUTCMonth() === month - 1 && now.getUTCDate() < day)
  ) {
    age -= 1;
  }
  if (age < 18) {
    throw new ApiError('kyc_underage', 'Vous devez avoir au moins 18 ans');
  }
  if (age > 120) {
    throw new ApiError('invalid_birth_date', 'Date de naissance invalide');
  }
  return `${match[1]}-${match[2]}-${match[3]}`;
}

/**
 * Valide et normalise un dossier KYC. Le numéro de pièce n'est jamais
 * conservé en clair : seule son empreinte SHA-256 et ses 4 derniers
 * caractères sont stockés, assez pour un contrôle et un recoupement.
 */
function validateKycInput(input = {}) {
  const fullName = String(input.fullName ?? '').trim().replace(/\s+/g, ' ');
  if (
    fullName.length < 3 ||
    fullName.length > 120 ||
    !/^[\p{L}][\p{L}\s'’.-]*$/u.test(fullName)
  ) {
    throw new ApiError('invalid_full_name', 'Nom et prénom(s) invalides');
  }

  // Numéro Mobile Money utilisé pour les dépôts et les retraits. Il est
  // saisi au KYC car un compte ouvert par e-mail n'a pas de téléphone.
  const phone = normalizePhone(input.phone);

  const dateOfBirth = validateBirthDate(input.dateOfBirth);

  const idType = String(input.idType ?? '').trim();
  if (!KYC_ID_TYPES.has(idType)) {
    throw new ApiError('invalid_id_type', 'Type de pièce d\'identité invalide');
  }

  const idNumber = String(input.idNumber ?? '').trim();
  if (idNumber.length < 4 || idNumber.length > 40 || !/^[A-Za-z0-9/ -]+$/.test(idNumber)) {
    throw new ApiError('invalid_id_number', 'Numéro de pièce invalide');
  }
  const compactIdNumber = idNumber.replace(/[\s-]/g, '').toUpperCase();

  const rawDocument = String(input.documentBase64 ?? '').replace(
    /^data:[^;]+;base64,/,
    '',
  ).replace(/\s/g, '');
  if (
    rawDocument.length < 16 ||
    rawDocument.length > Math.ceil((KYC_MAX_DOCUMENT_BYTES * 4) / 3) + 4 ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(rawDocument)
  ) {
    throw new ApiError(
      'invalid_document',
      'Pièce justificative manquante ou trop volumineuse (4 Mo maximum)',
    );
  }
  const document = Buffer.from(rawDocument, 'base64');
  if (document.length < 100 || document.length > KYC_MAX_DOCUMENT_BYTES) {
    throw new ApiError(
      'invalid_document',
      'Pièce justificative vide ou trop volumineuse (4 Mo maximum)',
    );
  }
  const documentMimeType = sniffDocumentMime(document);
  if (
    !documentMimeType ||
    !KYC_DOCUMENT_MIME_TYPES.has(documentMimeType) ||
    (input.documentMimeType && input.documentMimeType !== documentMimeType)
  ) {
    throw new ApiError(
      'invalid_document_type',
      'Format accepté : photo JPEG, PNG, WebP ou PDF',
    );
  }

  return {
    phone,
    fullName,
    dateOfBirth,
    idType,
    idNumberHash: crypto.createHash('sha256').update(compactIdNumber).digest('hex'),
    idNumberLast4: compactIdNumber.slice(-4),
    documentMimeType,
    documentBase64: document.toString('base64'),
  };
}

// ---------------------------------------------------------------------------
// Implémentation mémoire
// ---------------------------------------------------------------------------

class MemoryStore {
  constructor({
    seed = true,
    clock = () => Date.now(),
    requireKyc = false,
    jackpotRoll = null,
    challengeCommissionBps = null,
  } = {}) {
    this.clock = clock;
    this.requireKyc = requireKyc;
    this.jackpotRoll = jackpotRoll;
    this.challengeCommissionBps =
      challengeCommissionBps === null || challengeCommissionBps === undefined
        ? challenges.resolveCommissionBps()
        : challenges.resolveCommissionBps(challengeCommissionBps);
    this.users = new Map();
    this.usersByPhone = new Map();
    this.usersByEmail = new Map();
    this.wallets = new Map();
    this.transactions = new Map();
    this.casinoBets = new Map();
    this.aviatorRounds = new Map();
    this.aviatorBets = new Map();
    this.aviatorBetKeys = new Map();
    this.aviatorRoundUsers = new Map();
    this.virtualRounds = new Map();
    this.virtualBets = new Map();
    this.virtualBetKeys = new Map();
    this.lotoDraws = new Map();
    this.lotoTickets = new Map();
    this.lotoTicketKeys = new Map();
    this.jackpot = {
      poolGNF: jackpot.SEED_GNF,
      seedGNF: jackpot.SEED_GNF,
      updatedAt: null,
    };
    this.jackpotWins = [];
    this.footballMatches = new Map();
    this.footballBets = new Map();
    this.footballBetKeys = new Map();
    this.footballComboBets = new Map();
    this.footballComboKeys = new Map();
    this.promoCodes = new Map();
    this.promoRedemptions = new Map();
    this.tournaments = new Map();
    this.entries = new Map();
    this.challenges = new Map();
    this.pronosticContests = new Map();
    this.pronosticContestMatches = new Map();
    this.pronosticEntries = new Map();
    this.games = new Map();
    this.kycSubmissions = new Map();
    this.loginCodes = new Map();
    this.emailLoginCodes = new Map();
    this.phoneOtps = new Map();
    this.emailLinkCodes = new Map();
    this.blockedPlayers = new Map();
    this.adminAudit = [];
    this.appConfig = null;
    this.ads = new Map();
    if (seed) this._seedTournament();
  }

  _seedTournament() {
    this.tournaments.set('chess_tournoi_1', {
      id: 'chess_tournoi_1',
      name: 'Échecs — Tournoi Pro',
      game: 'chess',
      format: 'swiss',
      entryFeeGnf: 10000,
      maxPlayers: 32,
      rounds: 5,
      moveTimeMs: 60000,
      status: 'open',
      prizePoolGnf: 0,
      startsAt: null,
      createdAt: new Date(this.clock()),
    });
  }

  _requireUser(userId) {
    const user = this.users.get(userId);
    if (!user) throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    return user;
  }

  /**
   * Ouvre une session : jeton aléatoire remis une seule fois au client,
   * empreinte stockée côté serveur avec une date d'expiration. Un seul jeton
   * actif par compte (une nouvelle connexion remplace le précédent).
   */
  _issueSession(user) {
    const token = crypto.randomBytes(32).toString('hex');
    user.authToken = hashAuthToken(token);
    user.authExpiresAt = new Date(this.clock() + SESSION_TTL_MS);
    return token;
  }

  _getOrCreateUser(phone) {
    const existingId = this.usersByPhone.get(phone);
    if (existingId) return this.users.get(existingId);
    const user = {
      id: newId('user'),
      phone,
      email: null,
      displayName: displayNameFor(phone),
      authToken: null,
      firebaseUid: null,
      createdAt: new Date(this.clock()),
    };
    this.users.set(user.id, user);
    this.usersByPhone.set(phone, user.id);
    this.wallets.set(user.id, 0);
    this._grantSignupBonus(user.id, user.createdAt);
    return user;
  }

  _getOrCreateUserByEmail(email) {
    const existingId = this.usersByEmail.get(email);
    if (existingId) return this.users.get(existingId);
    const user = {
      id: newId('user'),
      phone: null,
      email,
      displayName: displayNameForEmail(email),
      authToken: null,
      firebaseUid: null,
      createdAt: new Date(this.clock()),
    };
    this.users.set(user.id, user);
    this.usersByEmail.set(email, user.id);
    this.wallets.set(user.id, 0);
    this._grantSignupBonus(user.id, user.createdAt);
    return user;
  }

  /**
   * Bonus d'inscription unique crédité à la création d'un compte (montant
   * configuré par SIGNUP_BONUS_GNF, 0 par défaut hors production). Le crédit
   * passe par le journal `transactions` avec une clé d'idempotence unique.
   */
  _grantSignupBonus(userId, now = new Date(this.clock())) {
    const amountGNF = promo.resolveSignupBonusGnf();
    if (!amountGNF) return null;
    if (this._findTransactionByKey(userId, 'signup_bonus')) return null;
    const balanceAfterGNF = (this.wallets.get(userId) ?? 0) + amountGNF;
    this.wallets.set(userId, balanceAfterGNF);
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'signup_bonus',
      amountGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'signup',
      idempotencyKey: 'signup_bonus',
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    return transaction;
  }

  _findTransactionByKey(userId, key) {
    if (!key) return null;
    for (const tx of this.transactions.values()) {
      if (tx.userId === userId && tx.idempotencyKey === key) return tx;
    }
    return null;
  }

  async requestLoginCode(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const existingId = this.usersByPhone.get(phone);
    if (existingId && this.blockedPlayers.has(existingId)) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const last = this.loginCodes.get(phone);
    if (last && this.clock() - last.createdAt.getTime() < CODE_COOLDOWN_MS) {
      throw new ApiError(
        'too_many_requests',
        'Un code a déjà été envoyé, patientez une minute',
        429,
      );
    }
    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    this.loginCodes.set(phone, {
      codeHash: hashCode(phone, code),
      expiresAt: new Date(this.clock() + CODE_TTL_MS),
      createdAt: new Date(this.clock()),
      consumed: false,
      attempts: 0,
    });
    return { phone, code };
  }

  async verifyLoginCode(phoneRaw, code) {
    const phone = normalizePhone(phoneRaw);
    const record = this.loginCodes.get(phone);
    const now = this.clock();
    if (!record || record.consumed || record.expiresAt.getTime() <= now) {
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 401);
    }
    if ((record.attempts ?? 0) >= MAX_CODE_ATTEMPTS) {
      throw codeLockedError();
    }
    if (!codeMatches(record.codeHash, phone, String(code ?? '').trim())) {
      record.attempts = (record.attempts ?? 0) + 1;
      if (record.attempts >= MAX_CODE_ATTEMPTS) throw codeLockedError();
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 401);
    }
    record.consumed = true;
    const user = this._getOrCreateUser(phone);
    if (this.blockedPlayers.has(user.id)) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const token = this._issueSession(user);
    return {
      userId: user.id,
      token,
      displayName: user.displayName,
      phone: user.phone,
      email: user.email ?? null,
      balanceGNF: this.wallets.get(user.id),
    };
  }

  async requestEmailLoginCode(emailRaw) {
    const email = normalizeEmail(emailRaw);
    const existingId = this.usersByEmail.get(email);
    if (existingId && this.blockedPlayers.has(existingId)) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const last = this.emailLoginCodes.get(email);
    if (last && this.clock() - last.createdAt.getTime() < CODE_COOLDOWN_MS) {
      throw new ApiError(
        'too_many_requests',
        'Un code a déjà été envoyé, patientez une minute',
        429,
      );
    }
    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    this.emailLoginCodes.set(email, {
      codeHash: hashCode(email, code),
      expiresAt: new Date(this.clock() + CODE_TTL_MS),
      createdAt: new Date(this.clock()),
      consumed: false,
      attempts: 0,
    });
    return { email, code };
  }

  async verifyEmailLoginCode(emailRaw, code) {
    const email = normalizeEmail(emailRaw);
    const record = this.emailLoginCodes.get(email);
    const now = this.clock();
    if (!record || record.consumed || record.expiresAt.getTime() <= now) {
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 401);
    }
    if ((record.attempts ?? 0) >= MAX_CODE_ATTEMPTS) {
      throw codeLockedError();
    }
    if (!codeMatches(record.codeHash, email, String(code ?? '').trim())) {
      record.attempts = (record.attempts ?? 0) + 1;
      if (record.attempts >= MAX_CODE_ATTEMPTS) throw codeLockedError();
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 401);
    }
    record.consumed = true;
    const user = this._getOrCreateUserByEmail(email);
    if (this.blockedPlayers.has(user.id)) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const token = this._issueSession(user);
    return {
      userId: user.id,
      token,
      displayName: user.displayName,
      email,
      phone: user.phone ?? null,
      balanceGNF: this.wallets.get(user.id),
    };
  }

  // --- Connexion par téléphone (Sakitoo SMS) et liaison d'identifiants ----

  async findUserByPhone(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const existingId = this.usersByPhone.get(phone);
    if (!existingId) return null;
    const user = this.users.get(existingId);
    if (!user) return null;
    return {
      id: user.id,
      phone: user.phone ?? null,
      email: user.email ?? null,
      displayName: user.displayName,
      blocked: this.blockedPlayers.has(user.id),
    };
  }

  async findUserByEmail(emailRaw) {
    const email = normalizeEmail(emailRaw);
    const existingId = this.usersByEmail.get(email);
    if (!existingId) return null;
    const user = this.users.get(existingId);
    if (!user) return null;
    return {
      id: user.id,
      phone: user.phone ?? null,
      email: user.email ?? null,
      displayName: user.displayName,
      blocked: this.blockedPlayers.has(user.id),
    };
  }

  async createPhoneOtpChallenge({
    userId = null,
    purpose,
    phone: phoneRaw,
    provider = 'sakitoo',
    providerOtpId,
    expiresAt,
  }) {
    const phone = normalizePhone(phoneRaw);
    const now = this.clock();
    for (const existing of this.phoneOtps.values()) {
      if (
        existing.phone === phone &&
        existing.purpose === purpose &&
        (existing.userId ?? null) === (userId ?? null) &&
        existing.consumedAt == null
      ) {
        existing.consumedAt = new Date(now);
      }
    }
    const challenge = {
      id: newId('potp'),
      userId: userId ?? null,
      purpose,
      phone,
      provider,
      providerOtpId: String(providerOtpId ?? ''),
      expiresAt: expiresAt instanceof Date ? expiresAt : new Date(expiresAt),
      consumedAt: null,
      createdAt: new Date(now),
    };
    this.phoneOtps.set(challenge.id, challenge);
    return { ...challenge };
  }

  async getPhoneOtpChallenge(id) {
    const challenge = this.phoneOtps.get(String(id ?? ''));
    return challenge ? { ...challenge } : null;
  }

  async latestPhoneOtpForPhone(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    let latest = null;
    for (const challenge of this.phoneOtps.values()) {
      if (challenge.phone !== phone) continue;
      if (
        !latest ||
        challenge.createdAt.getTime() > latest.createdAt.getTime()
      ) {
        latest = challenge;
      }
    }
    return latest ? { ...latest } : null;
  }

  /** Marque un défi comme utilisé (ou fermé) ; false s'il l'était déjà. */
  async consumePhoneOtpChallenge(id) {
    const challenge = this.phoneOtps.get(String(id ?? ''));
    if (!challenge || challenge.consumedAt != null) return false;
    challenge.consumedAt = new Date(this.clock());
    return true;
  }

  /**
   * Ouvre une session après vérification d'un code Sakitoo : retrouve le
   * compte lié au numéro ou le crée (inscription automatique par téléphone).
   */
  async completePhoneLogin(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const existingId = this.usersByPhone.get(phone);
    if (existingId && this.blockedPlayers.has(existingId)) {
      throw accountBlockedError();
    }
    const isNewAccount = !existingId;
    const user = this._getOrCreateUser(phone);
    if (this.blockedPlayers.has(user.id)) throw accountBlockedError();
    const token = this._issueSession(user);
    return {
      userId: user.id,
      token,
      displayName: user.displayName,
      phone: user.phone,
      email: user.email ?? null,
      balanceGNF: this.wallets.get(user.id) ?? 0,
      isNewAccount,
    };
  }

  /** Rattache un numéro vérifié à un compte (connexion par téléphone ensuite). */
  async linkPhoneToUser({ userId, phone: phoneRaw }) {
    const phone = normalizePhone(phoneRaw);
    const user = this._requireUser(userId);
    if (this.blockedPlayers.has(user.id)) throw accountBlockedError();
    const ownerId = this.usersByPhone.get(phone);
    if (ownerId && ownerId !== user.id) {
      throw new ApiError(
        'phone_in_use',
        'Ce numéro est déjà associé à un autre compte.',
        409,
      );
    }
    if (user.phone && user.phone !== phone) {
      throw new ApiError(
        'phone_already_linked',
        'Un autre numéro est déjà associé à votre compte.',
        409,
      );
    }
    if (user.phone !== phone) {
      user.phone = phone;
      this.usersByPhone.set(phone, user.id);
    }
    return { userId: user.id, phone: user.phone, email: user.email ?? null };
  }

  async requestEmailLinkCode(userId, emailRaw) {
    const email = normalizeEmail(emailRaw);
    const user = this._requireUser(userId);
    if (this.blockedPlayers.has(user.id)) throw accountBlockedError();
    if (user.email === email) {
      throw new ApiError(
        'email_already_linked',
        'Cette adresse e-mail est déjà associée à votre compte.',
        400,
      );
    }
    if (user.email) {
      throw new ApiError(
        'email_already_linked',
        'Une autre adresse e-mail est déjà associée à votre compte.',
        409,
      );
    }
    const ownerId = this.usersByEmail.get(email);
    if (ownerId && ownerId !== user.id) {
      throw new ApiError(
        'email_in_use',
        'Cette adresse e-mail est déjà utilisée par un autre compte.',
        409,
      );
    }
    const now = this.clock();
    for (const record of this.emailLinkCodes.values()) {
      if (
        record.userId === user.id &&
        now - record.createdAt.getTime() < CODE_COOLDOWN_MS
      ) {
        throw new ApiError(
          'too_many_requests',
          'Un code a déjà été envoyé, patientez une minute',
          429,
        );
      }
    }
    for (const record of this.emailLinkCodes.values()) {
      if (record.userId === user.id && record.consumedAt == null) {
        record.consumedAt = new Date(now);
      }
    }
    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    const record = {
      id: newId('elink'),
      userId: user.id,
      email,
      codeHash: hashCode(email, code),
      expiresAt: new Date(now + CODE_TTL_MS),
      consumedAt: null,
      createdAt: new Date(now),
      attempts: 0,
    };
    this.emailLinkCodes.set(record.id, record);
    return { email, code };
  }

  async verifyEmailLinkCode(userId, emailRaw, codeRaw) {
    const email = normalizeEmail(emailRaw);
    const code = String(codeRaw ?? '').trim();
    const user = this._requireUser(userId);
    if (this.blockedPlayers.has(user.id)) throw accountBlockedError();
    if (user.email && user.email !== email) {
      throw new ApiError(
        'email_already_linked',
        'Une autre adresse e-mail est déjà associée à votre compte.',
        409,
      );
    }
    const now = this.clock();
    let match = null;
    for (const record of this.emailLinkCodes.values()) {
      if (
        record.userId === user.id &&
        record.email === email &&
        record.consumedAt == null &&
        record.expiresAt.getTime() > now &&
        (!match || record.createdAt.getTime() > match.createdAt.getTime())
      ) {
        match = record;
      }
    }
    if (!match) {
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 400);
    }
    if ((match.attempts ?? 0) >= MAX_CODE_ATTEMPTS) {
      throw codeLockedError();
    }
    if (!codeMatches(match.codeHash, email, code)) {
      match.attempts = (match.attempts ?? 0) + 1;
      if (match.attempts >= MAX_CODE_ATTEMPTS) throw codeLockedError();
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', 400);
    }
    const ownerId = this.usersByEmail.get(email);
    if (ownerId && ownerId !== user.id) {
      throw new ApiError(
        'email_in_use',
        'Cette adresse e-mail est déjà utilisée par un autre compte.',
        409,
      );
    }
    match.consumedAt = new Date(now);
    user.email = email;
    this.usersByEmail.set(email, user.id);
    return { userId: user.id, email: user.email };
  }

  async findUserByToken(token) {
    if (!token) return null;
    const candidate = hashAuthToken(token);
    for (const user of this.users.values()) {
      if (!user.authToken) continue;
      if (!safeSecretEquals(user.authToken, candidate)) continue;
      if (
        !user.authExpiresAt ||
        user.authExpiresAt.getTime() <= this.clock()
      ) {
        // Session expirée : le jeton est invalidé au passage.
        user.authToken = null;
        user.authExpiresAt = null;
        return null;
      }
      const latestKyc = this._latestKyc(user.id);
      return {
        id: user.id,
        phone: user.phone ?? latestKyc?.phone ?? null,
        linkedPhone: user.phone ?? null,
        email: user.email ?? null,
        displayName: user.displayName,
        balanceGNF: this.wallets.get(user.id) ?? 0,
        kycStatus: latestKyc?.status ?? 'not_submitted',
        blocked: this.blockedPlayers.has(user.id),
      };
    }
    return null;
  }

  /**
   * Ouvre une session après vérification d'un jeton Firebase.
   *
   * - un compte déjà relié par `firebaseUid` est retrouvé directement ;
   * - sinon, on relie le compte local qui porte la même adresse e-mail ;
   * - sinon, un nouveau compte joueur est créé.
   *
   * Relier un e-mail déjà utilisé par un autre UID Firebase est refusé : sans
   * cela, deux identités Firebase pourraient accéder au même portefeuille.
   */
  async loginWithFirebase({ uid, email, displayName }) {
    const firebaseUid = String(uid ?? '').trim();
    if (!firebaseUid) {
      throw new ApiError('invalid_firebase_token', 'Jeton Firebase invalide', 401);
    }
    const address = normalizeEmail(email);

    let user = null;
    for (const candidate of this.users.values()) {
      if (candidate.firebaseUid === firebaseUid) {
        user = candidate;
        break;
      }
    }
    if (!user) {
      const existingId = this.usersByEmail.get(address);
      if (existingId) {
        user = this.users.get(existingId);
        if (user.firebaseUid && user.firebaseUid !== firebaseUid) {
          throw new ApiError(
            'firebase_account_conflict',
            'Cette adresse e-mail est déjà reliée à un autre compte Firebase.',
            403,
          );
        }
        user.firebaseUid = firebaseUid;
      }
    }

    if (user) {
      if (this.blockedPlayers.has(user.id)) {
        throw new ApiError(
          'account_blocked',
          'Ce compte est bloqué. Contactez le support.',
          403,
        );
      }
    } else {
      user = {
        id: newId('user'),
        phone: null,
        email: address,
        displayName:
          String(displayName ?? '').trim() || displayNameForEmail(address),
        authToken: null,
        firebaseUid,
        createdAt: new Date(this.clock()),
      };
      this.users.set(user.id, user);
      this.usersByEmail.set(address, user.id);
      this.wallets.set(user.id, 0);
      this._grantSignupBonus(user.id, user.createdAt);
    }

    const token = this._issueSession(user);
    return {
      userId: user.id,
      token,
      displayName: user.displayName,
      email: user.email ?? address,
      phone: user.phone ?? null,
      balanceGNF: this.wallets.get(user.id) ?? 0,
    };
  }

  async getWallet(userId) {
    this._requireUser(userId);
    return this.wallets.get(userId) ?? 0;
  }

  async listTransactions(userId, { limit = 50 } = {}) {
    this._requireUser(userId);
    return [...this.transactions.values()]
      .filter((tx) => tx.userId === userId)
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, limit);
  }

  // --- Administration ----------------------------------------------------

  _playerView(user) {
    const block = this.blockedPlayers.get(user.id);
    const kyc = this._latestKyc(user.id);
    return {
      id: user.id,
      phone: user.phone ?? kyc?.phone ?? null,
      email: user.email ?? null,
      displayName: user.displayName,
      balanceGNF: this.wallets.get(user.id) ?? 0,
      kycStatus: kyc?.status ?? 'not_submitted',
      blocked: Boolean(block),
      blockedReason: block?.reason ?? null,
      blockedAt: block?.blockedAt ?? null,
      createdAt: user.createdAt,
    };
  }

  async listPlayers({ search = null, limit = 100 } = {}) {
    const needle = String(search ?? '').trim().toLowerCase();
    return [...this.users.values()]
      .filter((user) => {
        if (!needle) return true;
        return (
          (user.phone ?? '').toLowerCase().includes(needle) ||
          (user.email ?? '').toLowerCase().includes(needle) ||
          user.displayName.toLowerCase().includes(needle) ||
          user.id.toLowerCase().includes(needle)
        );
      })
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit))
      .map((user) => this._playerView(user));
  }

  async setPlayerBlocked(userId, { blocked, reason = null } = {}) {
    const user = this._requireUser(userId);
    if (blocked) {
      const existing = this.blockedPlayers.get(userId);
      this.blockedPlayers.set(userId, {
        reason:
          String(reason ?? existing?.reason ?? '')
            .trim()
            .slice(0, 500) || null,
        blockedAt: existing?.blockedAt ?? new Date(this.clock()),
      });
    } else {
      this.blockedPlayers.delete(userId);
    }
    return this._playerView(user);
  }

  async getPlayer(userId) {
    const user = this._requireUser(userId);
    return this._playerView(user);
  }

  /**
   * Ajustement manuel de solde par l'administration (credit ou debit motivé).
   * Écrit toujours une ligne `transactions` (kind `admin_adjustment`) pour que
   * le journal comptable reste la vérité, et accepte une clé d'idempotence
   * pour qu'un rejeu réseau ne crédite/débite jamais deux fois.
   */
  async adjustPlayerBalance({
    userId,
    direction,
    amountGNF,
    reason,
    idempotencyKey = null,
  }) {
    this._requireUser(userId);
    if (direction !== 'credit' && direction !== 'debit') {
      throw new ApiError(
        'invalid_direction',
        'Sens de l’ajustement invalide (credit ou debit)',
      );
    }
    const amount = toGnf(amountGNF);
    const note = normalizeAdjustmentReason(reason);
    const key = normalizeAdjustmentKey(idempotencyKey);

    const duplicate = this._findTransactionByKey(userId, key);
    if (duplicate) {
      return {
        transaction: duplicate,
        balanceGNF: this.wallets.get(userId) ?? 0,
        duplicated: true,
      };
    }

    const balance = this.wallets.get(userId) ?? 0;
    if (direction === 'debit' && balance < amount) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant pour ce débit');
    }
    const signed = direction === 'credit' ? amount : -amount;
    const balanceAfter = balance + signed;
    this.wallets.set(userId, balanceAfter);
    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'admin_adjustment',
      amountGNF: signed,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: note,
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    return { transaction, balanceGNF: balanceAfter, duplicated: false };
  }

  async revokePlayerSessions(userId) {
    const user = this._requireUser(userId);
    const revoked = Boolean(user.authToken);
    user.authToken = null;
    user.authExpiresAt = null;
    return { revoked };
  }

  async getPlayerDetail(userId, { limit = 25 } = {}) {
    const user = this._requireUser(userId);
    const player = this._playerView(user);
    const kycSubmissions = [...this.kycSubmissions.values()]
      .filter((submission) => submission.userId === userId)
      .sort((a, b) => b.submittedAt - a.submittedAt)
      .slice(0, 10)
      .map((submission) => ({
        ...submission,
        phone: submission.phone ?? user.phone ?? null,
        email: user.email ?? null,
        displayName: user.displayName,
      }));
    const transactions = await this.listAllTransactions({ userId, limit });
    const footballBets = await this.listFootballBetsByUser(userId, { limit });
    const allBets = [
      ...this.footballBets.values(),
      ...this.footballComboBets.values(),
    ].filter((bet) => bet.userId === userId);
    const footballStats = {
      totalBets: allBets.length,
      pendingBets: allBets.filter((bet) => bet.status === 'pending').length,
      wonBets: allBets.filter((bet) => bet.status === 'won').length,
      lostBets: allBets.filter((bet) => bet.status === 'lost').length,
      refundedBets: allBets.filter((bet) => bet.status === 'refunded').length,
      stakesGNF: allBets.reduce((sum, bet) => sum + bet.stakeGNF, 0),
      payoutsGNF: allBets.reduce((sum, bet) => sum + (bet.payoutGNF ?? 0), 0),
      netGNF: allBets.reduce((sum, bet) => sum + (bet.netGNF ?? 0), 0),
    };
    const games = await this.listPlayerGames(userId, { limit: 15 });
    return {
      player,
      kyc: kycSubmissions[0] ?? null,
      kycSubmissions,
      transactions,
      footballBets,
      footballStats,
      games,
    };
  }

  async listAllTransactions({ status = null, kind = null, userId = null, limit = 100 } = {}) {
    return [...this.transactions.values()]
      .filter(
        (tx) =>
          (!status || tx.status === status) &&
          (!kind || tx.kind === kind) &&
          (!userId || tx.userId === userId),
      )
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit))
      .map((tx) => {
        const user = this.users.get(tx.userId);
        return {
          ...tx,
          phone: user?.phone ?? null,
          displayName: user?.displayName ?? null,
        };
      });
  }

  async getTransaction(transactionId) {
    const transaction = this.transactions.get(transactionId);
    if (!transaction) {
      throw new ApiError('transaction_not_found', 'Opération inconnue', 404);
    }
    return transaction;
  }

  async getAdminStats() {
    let totalDepositsGNF = 0;
    let totalWithdrawalsGNF = 0;
    let entryFeesGNF = 0;
    let prizesPaidGNF = 0;
    let pendingTransactions = 0;
    let pendingWithdrawals = 0;
    let pendingDeposits = 0;
    let pendingWithdrawalsGNF = 0;
    let pendingDepositsGNF = 0;
    const operators = new Map();

    for (const tx of this.transactions.values()) {
      if (tx.status === 'pending') {
        pendingTransactions += 1;
        if (tx.kind === 'withdrawal') {
          pendingWithdrawals += 1;
          pendingWithdrawalsGNF += Math.abs(tx.amountGNF);
        }
        if (tx.kind === 'deposit') {
          pendingDeposits += 1;
          pendingDepositsGNF += tx.amountGNF;
        }
      }
      if (tx.status !== 'completed') continue;
      if (tx.kind === 'deposit') {
        totalDepositsGNF += tx.amountGNF;
        const key = tx.operator ?? 'Inconnu';
        const current = operators.get(key) ?? {
          operator: key,
          depositsGNF: 0,
          count: 0,
        };
        current.depositsGNF += tx.amountGNF;
        current.count += 1;
        operators.set(key, current);
      } else if (tx.kind === 'withdrawal') {
        totalWithdrawalsGNF += Math.abs(tx.amountGNF);
      } else if (tx.kind === 'entry_fee') {
        entryFeesGNF += Math.abs(tx.amountGNF);
      } else if (tx.kind === 'tournament_prize') {
        prizesPaidGNF += tx.amountGNF;
      }
    }

    let casinoStakesGNF = 0;
    let casinoPayoutsGNF = 0;
    for (const bet of this.casinoBets.values()) {
      casinoStakesGNF += bet.stakeGNF;
      casinoPayoutsGNF += bet.payoutGNF;
    }
    for (const bet of this.aviatorBets.values()) {
      // Les manches remboursées après un redémarrage ne sont ni une mise ni
      // un gain : elles ne doivent pas gonfler le chiffre d'affaires.
      if (bet.status === 'refunded') continue;
      casinoStakesGNF += bet.stakeGNF;
      casinoPayoutsGNF += bet.payoutGNF;
    }

    const casinoRevenueGNF = casinoStakesGNF - casinoPayoutsGNF;
    const tournaments = [...this.tournaments.values()];
    return {
      players: this.users.size,
      activeTournaments: tournaments.filter(
        (tournament) => tournament.status === 'open' || tournament.status === 'running',
      ).length,
      totalTournaments: tournaments.length,
      pendingKyc: [...this.kycSubmissions.values()].filter(
        (submission) => submission.status === 'pending',
      ).length,
      pendingTransactions,
      pendingWithdrawals,
      pendingDeposits,
      pendingWithdrawalsGNF,
      pendingDepositsGNF,
      totalDepositsGNF,
      totalWithdrawalsGNF,
      casinoStakesGNF,
      casinoPayoutsGNF,
      casinoRevenueGNF,
      entryFeesGNF,
      prizesPaidGNF,
      totalVolumeGNF: casinoStakesGNF + entryFeesGNF,
      commissionGNF: casinoRevenueGNF + entryFeesGNF - prizesPaidGNF,
      operators: [...operators.values()].sort(
        (a, b) => b.depositsGNF - a.depositsGNF,
      ),
    };
  }

  /**
   * Statistiques publiques réelles pour la preuve sociale de l'application :
   * aucun chiffre n'est inventé et aucun contact n'est exposé. Seuls des
   * gagnants récents abrégés (prénom + initiale) sont publiés.
   */
  async getPublicStats({ recentLimit = 6 } = {}) {
    const now = new Date(this.clock());
    const config = await this.getAppConfig();
    if (config.communityEnabled === false) {
      return {
        playersCount: 0,
        betsCount: 0,
        totalWonGNF: 0,
        activeTournaments: 0,
        recentWinners: [],
        generatedAt: now.toISOString(),
      };
    }
    const recentWinnersEnabled = config.recentWinnersEnabled !== false;
    const limit = clampLimit(recentLimit, 6, PUBLIC_WINNERS_LIMIT);
    const winners = [];
    let betsCount = 0;
    let totalWonGNF = 0;

    const addWinner = (userId, label, category, amountGNF, at) => {
      if (!recentWinnersEnabled) return;
      const amount = Number(amountGNF);
      if (!Number.isFinite(amount) || amount <= 0) return;
      winners.push({
        name: publicWinnerName(this.users.get(userId)?.displayName),
        label,
        category,
        amountGNF: amount,
        at: new Date(at ?? now),
      });
    };

    for (const bet of this.footballBets.values()) {
      betsCount += 1;
      if (
        (bet.status === 'won' || bet.status === 'cashed_out') &&
        bet.payoutGNF > 0
      ) {
        totalWonGNF += bet.payoutGNF;
        addWinner(
          bet.userId,
          bet.selectionLabel || 'Pari football',
          'football',
          bet.payoutGNF,
          bet.settledAt ?? bet.createdAt,
        );
      }
    }
    for (const bet of this.footballComboBets.values()) {
      betsCount += 1;
      if (
        (bet.status === 'won' || bet.status === 'cashed_out') &&
        bet.payoutGNF > 0
      ) {
        totalWonGNF += bet.payoutGNF;
        addWinner(
          bet.userId,
          bet.selectionLabel || 'Pari combiné',
          'football',
          bet.payoutGNF,
          bet.settledAt ?? bet.createdAt,
        );
      }
    }
    for (const bet of this.casinoBets.values()) {
      betsCount += 1;
      if (bet.payoutGNF > 0) {
        totalWonGNF += bet.payoutGNF;
        if (bet.payoutGNF > bet.stakeGNF) {
          addWinner(
            bet.userId,
            publicCasinoLabel(bet.game),
            'casino',
            bet.payoutGNF,
            bet.createdAt,
          );
        }
      }
    }
    for (const bet of this.aviatorBets.values()) {
      if (bet.status === 'refunded') continue;
      betsCount += 1;
      if (bet.status === 'won' && bet.payoutGNF > 0) {
        totalWonGNF += bet.payoutGNF;
        addWinner(
          bet.userId,
          'Aviator',
          'casino',
          bet.payoutGNF,
          bet.settledAt ?? bet.createdAt,
        );
      }
    }
    for (const tx of this.transactions.values()) {
      if (
        tx.kind === 'tournament_prize' &&
        tx.status === 'completed' &&
        tx.amountGNF > 0
      ) {
        totalWonGNF += tx.amountGNF;
        addWinner(
          tx.userId,
          'Tournoi d’échecs',
          'tournament',
          tx.amountGNF,
          tx.settledAt ?? tx.createdAt,
        );
      }
    }

    winners.sort((a, b) => b.at.getTime() - a.at.getTime());
    return {
      playersCount: this.users.size,
      betsCount,
      totalWonGNF,
      activeTournaments: [...this.tournaments.values()].filter(
        (tournament) =>
          tournament.status === 'open' || tournament.status === 'running',
      ).length,
      recentWinners: winners.slice(0, limit).map((winner) => ({
        ...winner,
        at: winner.at.toISOString(),
      })),
      generatedAt: now.toISOString(),
    };
  }

  // --- Configuration globale de l'application joueur ----------------------

  async getAppConfig() {
    const stored = this.appConfig;
    if (!stored) {
      return { ...defaultAppConfig(), updatedAt: null, updatedBy: null };
    }
    return {
      ...defaultAppConfig(),
      ...stored,
      games: { ...defaultAppGames(), ...(stored.games ?? {}) },
    };
  }

  async updateAppConfig(input, { updatedBy = null } = {}) {
    const current = await this.getAppConfig();
    const next = resolveAppConfig(input, current);
    const actor = updatedBy ? String(updatedBy).slice(0, 80) : null;
    this.appConfig = {
      ...next,
      games: { ...next.games },
      updatedAt: new Date(this.clock()),
      updatedBy: actor,
    };
    return {
      ...this.appConfig,
      games: { ...this.appConfig.games },
    };
  }

  // --- Publicités ---------------------------------------------------------

  async listAds({ activeOnly = false } = {}) {
    return [...this.ads.values()]
      .filter((ad) => !activeOnly || ad.active !== false)
      .sort(
        (a, b) =>
          a.sortOrder - b.sortOrder ||
          new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime(),
      )
      .map(adSummary);
  }

  async getAd(adId) {
    const ad = this.ads.get(adId);
    if (!ad) throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    return adSummary(ad);
  }

  async createAd(input, { updatedBy = null } = {}) {
    if (this.ads.size >= AD_MAX_COUNT) {
      throw new ApiError(
        'too_many_ads',
        `Nombre maximal de publicités atteint (${AD_MAX_COUNT})`,
        409,
      );
    }
    const data = resolveAdInput(input, { create: true });
    const actor = updatedBy ? String(updatedBy).slice(0, 80) : null;
    const now = new Date(this.clock());
    const ad = {
      id: newId('ad'),
      title: data.title,
      body: data.body,
      active: data.active !== false,
      sortOrder: data.sortOrder ?? 0,
      imageMime: data.imageMime ?? null,
      imageBase64: data.imageBase64 ?? null,
      createdAt: now,
      updatedAt: now,
      updatedBy: actor,
    };
    this.ads.set(ad.id, ad);
    return adSummary(ad);
  }

  async updateAd(adId, input, { updatedBy = null } = {}) {
    const ad = this.ads.get(adId);
    if (!ad) throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    const data = resolveAdInput(input, { create: false });
    if (Object.keys(data).length === 0) {
      throw new ApiError('invalid_ad', 'Aucune modification fournie');
    }
    if (data.title !== undefined) ad.title = data.title;
    if (data.body !== undefined) ad.body = data.body;
    if (data.active !== undefined) ad.active = data.active;
    if (data.sortOrder !== undefined) ad.sortOrder = data.sortOrder;
    if (data.imageMime) {
      ad.imageMime = data.imageMime;
      ad.imageBase64 = data.imageBase64;
    } else if (data.removeImage) {
      ad.imageMime = null;
      ad.imageBase64 = null;
    }
    ad.updatedAt = new Date(this.clock());
    ad.updatedBy = updatedBy ? String(updatedBy).slice(0, 80) : null;
    return adSummary(ad);
  }

  async deleteAd(adId) {
    const ad = this.ads.get(adId);
    if (!ad) throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    this.ads.delete(adId);
    return adSummary(ad);
  }

  async getAdImage(adId, { activeOnly = false } = {}) {
    const ad = this.ads.get(adId);
    if (
      !ad ||
      (activeOnly && ad.active === false) ||
      !ad.imageMime ||
      !ad.imageBase64
    ) {
      throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    }
    return {
      mimeType: ad.imageMime,
      data: Buffer.from(ad.imageBase64, 'base64'),
    };
  }

  // --- Journal d'audit ----------------------------------------------------

  async recordAdminAudit({
    actor,
    action,
    targetType = null,
    targetId = null,
    method,
    path,
    statusCode,
    details = null,
    ip = null,
    userAgent = null,
  }) {
    const entry = {
      id: newId('audit'),
      actor: String(actor ?? 'admin').trim().slice(0, 80) || 'admin',
      action: String(action ?? '').trim().slice(0, 80),
      targetType: targetType ? String(targetType).slice(0, 40) : null,
      targetId: targetId ? String(targetId).slice(0, 120) : null,
      method: String(method ?? 'GET').toUpperCase().slice(0, 10),
      path: String(path ?? '').slice(0, 300),
      statusCode: Number.isInteger(Number(statusCode)) ? Number(statusCode) : 0,
      details: details ?? null,
      ip: ip ? String(ip).slice(0, 80) : null,
      userAgent: userAgent ? String(userAgent).slice(0, 300) : null,
      createdAt: new Date(this.clock()),
    };
    this.adminAudit.unshift(entry);
    if (this.adminAudit.length > ADMIN_AUDIT_MAX_MEMORY) {
      this.adminAudit.length = ADMIN_AUDIT_MAX_MEMORY;
    }
    return entry;
  }

  async listAdminAudit({
    action = null,
    targetType = null,
    targetId = null,
    limit = 100,
    before = null,
  } = {}) {
    const beforeTime = before ? new Date(before).getTime() : null;
    const hasBefore = beforeTime !== null && !Number.isNaN(beforeTime);
    return this.adminAudit
      .filter((entry) => {
        if (action && entry.action !== action) return false;
        if (targetType && entry.targetType !== targetType) return false;
        if (targetId && entry.targetId !== targetId) return false;
        if (hasBefore && entry.createdAt.getTime() >= beforeTime) return false;
        return true;
      })
      .slice(0, clampLimit(limit, 100, ADMIN_AUDIT_MAX_LIMIT));
  }

  // --- Jackpot progressif -------------------------------------------------

  _jackpotShouldWin(info) {
    if (typeof this.jackpotRoll === 'function') {
      return Boolean(this.jackpotRoll(info));
    }
    const denominator = jackpot.winChanceOneIn();
    if (denominator < 1) return false;
    return jackpot.rollWin({ denominator });
  }

  _applyJackpotMemory({ userId, stakeGNF, game, key, enabled }) {
    if (!enabled) return { jackpot: null, transaction: null };
    const now = new Date(this.clock());
    const contributionGNF = jackpot.contributionFor(stakeGNF);
    const poolWithContribution = this.jackpot.poolGNF + contributionGNF;
    const won = this._jackpotShouldWin({
      userId,
      game,
      stakeGNF,
      key,
      poolGNF: poolWithContribution,
    });
    if (!won) {
      this.jackpot.poolGNF = poolWithContribution;
      this.jackpot.updatedAt = now;
      return {
        jackpot: {
          contributionGNF,
          won: false,
          prizeGNF: 0,
          poolGNF: poolWithContribution,
        },
        transaction: null,
      };
    }
    const prizeGNF = poolWithContribution;
    const poolAfter = this.jackpot.seedGNF;
    this.jackpot.poolGNF = poolAfter;
    this.jackpot.updatedAt = now;
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'jackpot',
      amountGNF: prizeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: game,
      idempotencyKey: `jackpot:${key}`,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    this.jackpotWins.unshift({
      id: newId('jwin'),
      userId,
      betKey: key,
      game,
      stakeGNF,
      prizeGNF,
      transactionId: transaction.id,
      createdAt: now,
    });
    return {
      jackpot: { contributionGNF, won: true, prizeGNF, poolGNF: poolAfter },
      transaction,
    };
  }

  _findJackpotTransactionMemory(userId, key) {
    const wanted = `jackpot:${key}`;
    for (const tx of this.transactions.values()) {
      if (
        tx.userId === userId &&
        tx.kind === 'jackpot' &&
        tx.idempotencyKey === wanted
      ) {
        return tx;
      }
    }
    return null;
  }

  async findJackpotTransaction(userId, betKey) {
    const raw = typeof betKey === 'string' ? betKey.trim() : '';
    if (!raw) return null;
    return this._findJackpotTransactionMemory(userId, raw);
  }

  async getJackpotState() {
    return {
      poolGNF: this.jackpot.poolGNF,
      seedGNF: this.jackpot.seedGNF,
      updatedAt: this.jackpot.updatedAt,
    };
  }

  async listJackpotWins(limit = 10) {
    const max = clampLimit(limit, 10, 50);
    return this.jackpotWins.slice(0, max).map((win) => ({
      id: win.id,
      userId: win.userId,
      name: publicWinnerName(this.users.get(win.userId)?.displayName),
      game: win.game,
      gameLabel: publicCasinoLabel(win.game),
      prizeGNF: win.prizeGNF,
      transactionId: win.transactionId,
      createdAt: win.createdAt,
    }));
  }

  /**
   * Enregistre un pari de casino de façon atomique : débit de la mise, crédit
   * du gain et journal comptable en une seule opération. La clé d'idempotence
   * empêche qu'un retry réseau débite deux fois.
   */
  async placeCasinoBet({
    userId,
    amountGNF,
    payoutGNF,
    game,
    details,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    const stakeGNF = toGnf(amountGNF);
    const payout = Number(payoutGNF);
    if (!Number.isSafeInteger(payout) || payout < 0) {
      throw new ApiError('invalid_payout', 'Gain invalide');
    }
    const key = normalizeIdempotencyKey(idempotencyKey);
    const gameCode = String(game ?? '').trim();
    if (!gameCode) throw new ApiError('invalid_game', 'Jeu inconnu');
    this._requireUser(userId);

    const existing = this.casinoBets.get(`${userId}:${key}`);
    if (existing) {
      return {
        bet: existing,
        transaction: this.transactions.get(existing.transactionId),
        jackpot: existing.details?.jackpot ?? null,
        jackpotTransaction: this._findJackpotTransactionMemory(userId, key),
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }

    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }

    const jackpotResult = this._applyJackpotMemory({
      userId,
      stakeGNF,
      game: gameCode,
      key,
      enabled: jackpotEnabled,
    });
    const jackpotPrizeGNF = jackpotResult.jackpot?.prizeGNF ?? 0;
    const netGNF = payout - stakeGNF;
    const balanceAfterGNF = balance + netGNF + jackpotPrizeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'casino_bet',
      amountGNF: netGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: gameCode,
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const storedDetails = JSON.parse(JSON.stringify(details ?? {}));
    if (jackpotResult.jackpot) storedDetails.jackpot = jackpotResult.jackpot;
    const bet = {
      id: newId('bet'),
      userId,
      game: gameCode,
      stakeGNF,
      payoutGNF: payout,
      netGNF,
      balanceAfterGNF,
      details: storedDetails,
      transactionId: transaction.id,
      idempotencyKey: key,
      createdAt: now,
    };
    this.casinoBets.set(`${userId}:${key}`, bet);
    return {
      bet,
      transaction,
      jackpot: jackpotResult.jackpot,
      jackpotTransaction: jackpotResult.transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  /**
   * Ouvre une manche de Mines : débite la mise, journalise le débit et garde
   * l'état de la grille (positions des mines incluses, jamais renvoyées au
   * client avant la fin de la manche). Une seule manche active par joueur.
   */
  async startMinesRound({
    userId,
    amountGNF,
    details,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    const stakeGNF = toGnf(amountGNF);
    const key = normalizeIdempotencyKey(idempotencyKey);
    this._requireUser(userId);

    const existing = this.casinoBets.get(`${userId}:${key}`);
    if (existing) {
      return {
        bet: existing,
        transaction: this.transactions.get(existing.transactionId),
        jackpot: existing.details?.jackpot ?? null,
        jackpotTransaction: this._findJackpotTransactionMemory(userId, key),
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }

    for (const bet of this.casinoBets.values()) {
      if (
        bet.userId === userId &&
        bet.game === 'mines' &&
        bet.details?.status === 'active'
      ) {
        throw new ApiError(
          'active_round_exists',
          'Une manche de Mines est déjà en cours',
          409,
        );
      }
    }

    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }

    const jackpotResult = this._applyJackpotMemory({
      userId,
      stakeGNF,
      game: 'mines',
      key,
      enabled: jackpotEnabled,
    });
    const jackpotPrizeGNF = jackpotResult.jackpot?.prizeGNF ?? 0;
    const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'casino_bet',
      amountGNF: -stakeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'mines',
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const storedDetails = JSON.parse(JSON.stringify(details ?? {}));
    if (jackpotResult.jackpot) storedDetails.jackpot = jackpotResult.jackpot;
    const bet = {
      id: newId('bet'),
      userId,
      game: 'mines',
      stakeGNF,
      payoutGNF: 0,
      netGNF: -stakeGNF,
      balanceAfterGNF,
      details: storedDetails,
      transactionId: transaction.id,
      idempotencyKey: key,
      createdAt: now,
    };
    this.casinoBets.set(`${userId}:${key}`, bet);
    return {
      bet,
      transaction,
      jackpot: jackpotResult.jackpot,
      jackpotTransaction: jackpotResult.transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  async getActiveMinesRound(userId) {
    for (const bet of this.casinoBets.values()) {
      if (
        bet.userId === userId &&
        bet.game === 'mines' &&
        bet.details?.status === 'active'
      ) {
        return bet;
      }
    }
    return null;
  }

  /**
   * Applique une transition atomique à un pari de casino existant (Mines) :
   * `resolve` reçoit une copie du pari et renvoie soit `{ duplicated: true }`
   * (rejeu idempotent), soit `{ details, payoutGNF, transactionKey }`. Un gain
   * positif crédite le portefeuille et écrit une ligne `transactions` dans la
   * même opération que la mise à jour de la manche.
   */
  async mutateCasinoBet({ userId, betId, resolve }) {
    this._requireUser(userId);
    let bet = null;
    for (const candidate of this.casinoBets.values()) {
      if (candidate.id === betId && candidate.userId === userId) {
        bet = candidate;
        break;
      }
    }
    if (!bet) {
      throw new ApiError('round_not_found', 'Manche introuvable', 404);
    }

    const view = {
      ...bet,
      details: JSON.parse(JSON.stringify(bet.details ?? {})),
    };
    const plan = resolve(view);
    if (!plan || typeof plan !== 'object') {
      throw new Error('Plan de règlement invalide');
    }
    if (plan.duplicated) {
      return {
        bet,
        transaction: null,
        balanceGNF: bet.balanceAfterGNF,
        duplicated: true,
      };
    }

    const payoutGNF = Number(plan.payoutGNF ?? 0);
    if (!Number.isSafeInteger(payoutGNF) || payoutGNF < 0) {
      throw new ApiError('invalid_payout', 'Gain invalide');
    }
    const nextDetails = JSON.parse(JSON.stringify(plan.details ?? {}));
    const currentBalance = this.wallets.get(userId) ?? bet.balanceAfterGNF;

    if (payoutGNF > 0) {
      const newBalance = currentBalance + payoutGNF;
      this.wallets.set(userId, newBalance);
      const now = new Date(this.clock());
      const transactionKey = normalizeIdempotencyKey(
        plan.transactionKey ?? `casino-payout:${bet.id}`,
      );
      const transaction = {
        id: newId('tx'),
        userId,
        kind: 'casino_bet',
        amountGNF: payoutGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: bet.game,
        idempotencyKey: transactionKey,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      bet.payoutGNF = payoutGNF;
      bet.netGNF = payoutGNF - bet.stakeGNF;
      bet.balanceAfterGNF = newBalance;
      bet.details = nextDetails;
      return {
        bet,
        transaction,
        balanceGNF: newBalance,
        duplicated: false,
      };
    }

    bet.details = nextDetails;
    return {
      bet,
      transaction: null,
      balanceGNF: currentBalance,
      duplicated: false,
    };
  }

  // --- Aviator ----------------------------------------------------------

  _findAviatorBetByKey(userId, key) {
    const betId = this.aviatorBetKeys.get(`${userId}:${key}`);
    return betId ? this.aviatorBets.get(betId) ?? null : null;
  }

  async createAviatorRound(round) {
    const record = {
      id: round.id,
      seed: round.seed,
      seedHash: round.seedHash,
      crashCents: Number(round.crashCents),
      status: 'waiting',
      waitingStartedAt: new Date(round.waitingStartedAt ?? this.clock()),
      flightStartedAt: null,
      crashedAt: null,
      createdAt: new Date(this.clock()),
    };
    this.aviatorRounds.set(record.id, record);
    return record;
  }

  async recordAviatorFlight(roundId, at) {
    const round = this.aviatorRounds.get(roundId);
    if (!round) return null;
    round.status = 'flying';
    round.flightStartedAt = at instanceof Date ? at : new Date(at);
    return round;
  }

  async recordAviatorCrash(roundId, { crashCents, crashedAt } = {}) {
    const round = this.aviatorRounds.get(roundId);
    if (!round) return null;
    round.status = 'crashed';
    if (Number.isInteger(crashCents)) round.crashCents = crashCents;
    round.crashedAt =
      crashedAt instanceof Date ? crashedAt : new Date(crashedAt ?? this.clock());
    return round;
  }

  async closeStaleAviatorRounds() {
    let closed = 0;
    for (const round of this.aviatorRounds.values()) {
      if (round.status === 'waiting' || round.status === 'flying') {
        round.status = 'interrupted';
        closed += 1;
      }
    }
    return closed;
  }

  async recentAviatorRounds(limit = 20) {
    return [...this.aviatorRounds.values()]
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit, 20, 100))
      .map((round) => ({ ...round }));
  }

  async findAviatorBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    return this._findAviatorBetByKey(userId, key);
  }

  async placeAviatorBet({
    userId,
    roundId,
    betId,
    amountGNF,
    autoCashoutCents = null,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const existing = this._findAviatorBetByKey(userId, key);
    if (existing) {
      return {
        bet: existing,
        transaction: this.transactions.get(existing.transactionId) ?? null,
        jackpot: existing.jackpot ?? null,
        jackpotTransaction: this._findJackpotTransactionMemory(userId, key),
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }
    const roundKey = `${roundId}:${userId}`;
    if (this.aviatorRoundUsers.has(roundKey)) {
      throw new ApiError(
        'bet_exists',
        'Un seul pari par manche. Attendez la prochaine.',
        409,
      );
    }
    const stakeGNF = Number(amountGNF);
    if (
      !Number.isInteger(stakeGNF) ||
      stakeGNF < 100 ||
      stakeGNF > 500000
    ) {
      throw new ApiError('invalid_bet', 'Mise invalide : 100 à 500 000 GNF');
    }
    const auto =
      autoCashoutCents == null ? null : Math.round(Number(autoCashoutCents));
    if (
      auto != null &&
      (!Number.isInteger(auto) || auto < 101 || auto > 1000000)
    ) {
      throw new ApiError('invalid_auto_cashout', 'Encaissement automatique invalide');
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    const jackpotResult = this._applyJackpotMemory({
      userId,
      stakeGNF,
      game: 'aviator',
      key,
      enabled: jackpotEnabled,
    });
    const jackpotPrizeGNF = jackpotResult.jackpot?.prizeGNF ?? 0;
    const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'casino_bet',
      amountGNF: -stakeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'aviator',
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const bet = {
      id: betId ?? newId('avbet'),
      roundId,
      userId,
      stakeGNF,
      autoCashoutCents: auto,
      status: 'pending',
      cashoutCents: null,
      payoutGNF: 0,
      netGNF: -stakeGNF,
      balanceAfterGNF,
      transactionId: transaction.id,
      payoutTransactionId: null,
      idempotencyKey: key,
      jackpot: jackpotResult.jackpot,
      createdAt: now,
      settledAt: null,
    };
    this.aviatorBets.set(bet.id, bet);
    this.aviatorBetKeys.set(`${userId}:${key}`, bet.id);
    this.aviatorRoundUsers.set(roundKey, bet.id);
    return {
      bet,
      transaction,
      jackpot: jackpotResult.jackpot,
      jackpotTransaction: jackpotResult.transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  async settleAviatorBet({ betId, cashoutCents, payoutGNF }) {
    const bet = this.aviatorBets.get(betId);
    if (!bet) throw new ApiError('bet_not_found', 'Pari introuvable', 404);
    if (bet.status === 'won') {
      return {
        bet,
        transaction: bet.payoutTransactionId
          ? this.transactions.get(bet.payoutTransactionId) ?? null
          : null,
        balanceGNF: bet.balanceAfterGNF,
        duplicated: true,
      };
    }
    if (bet.status !== 'pending' && bet.status !== 'settling') {
      throw new ApiError('bet_closed', 'Ce pari est déjà réglé', 409);
    }
    const payout = Number(payoutGNF);
    if (!Number.isSafeInteger(payout) || payout < 0) {
      throw new ApiError('invalid_payout', 'Gain invalide');
    }
    const cents = Number(cashoutCents);
    if (!Number.isInteger(cents) || cents < 100) {
      throw new ApiError('invalid_payout', 'Multiplicateur invalide');
    }
    const balance = this.wallets.get(bet.userId) ?? 0;
    const balanceAfterGNF = balance + payout;
    this.wallets.set(bet.userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId: bet.userId,
      kind: 'casino_bet',
      amountGNF: payout,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'aviator',
      idempotencyKey: `${betId}:cashout`,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    bet.status = 'won';
    bet.cashoutCents = cents;
    bet.payoutGNF = payout;
    bet.netGNF = payout - bet.stakeGNF;
    bet.balanceAfterGNF = balanceAfterGNF;
    bet.payoutTransactionId = transaction.id;
    bet.settledAt = now;
    return { bet, transaction, balanceGNF: balanceAfterGNF, duplicated: false };
  }

  async loseAviatorBets(roundId) {
    let lost = 0;
    const now = new Date(this.clock());
    for (const bet of this.aviatorBets.values()) {
      if (bet.roundId !== roundId || bet.status !== 'pending') continue;
      bet.status = 'lost';
      bet.settledAt = now;
      lost += 1;
    }
    return lost;
  }

  async refundPendingAviatorBets() {
    let refunded = 0;
    const now = new Date(this.clock());
    for (const bet of this.aviatorBets.values()) {
      if (bet.status !== 'pending') continue;
      const balance = this.wallets.get(bet.userId) ?? 0;
      const balanceAfterGNF = balance + bet.stakeGNF;
      this.wallets.set(bet.userId, balanceAfterGNF);
      const transaction = {
        id: newId('tx'),
        userId: bet.userId,
        kind: 'casino_bet',
        amountGNF: bet.stakeGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: 'aviator',
        idempotencyKey: `${bet.id}:refund`,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      bet.status = 'refunded';
      bet.payoutGNF = bet.stakeGNF;
      bet.netGNF = 0;
      bet.balanceAfterGNF = balanceAfterGNF;
      bet.payoutTransactionId = transaction.id;
      bet.settledAt = now;
      refunded += 1;
    }
    return refunded;
  }

  // --- Ligue virtuelle WinnerLife ----------------------------------------

  _cloneVirtualRound(round) {
    if (!round) return null;
    return {
      ...round,
      createdAt: new Date(round.createdAt),
      startsAt: new Date(round.startsAt),
      endsAt: new Date(round.endsAt),
      settledAt: round.settledAt ? new Date(round.settledAt) : null,
      matches: (round.matches ?? []).map((match) => ({
        ...match,
        events: (match.events ?? []).map((event) => ({ ...event })),
      })),
    };
  }

  _mapVirtualBetMemory(bet) {
    if (!bet) return null;
    const round = this.virtualRounds.get(bet.roundId) ?? null;
    const match =
      round?.matches.find((candidate) => candidate.id === bet.matchId) ?? null;
    return {
      ...bet,
      jackpot: bet.jackpot ? { ...bet.jackpot } : null,
      roundNumber: round?.number ?? null,
      homeTeam: match?.homeTeam ?? null,
      awayTeam: match?.awayTeam ?? null,
    };
  }

  async createVirtualRound(round) {
    if (!round || !round.id) throw new Error('Journée virtuelle invalide');
    const record = {
      id: round.id,
      number: Number(round.number),
      status: 'open',
      createdAt: new Date(round.createdAt ?? this.clock()),
      startsAt: new Date(round.startsAt),
      endsAt: new Date(round.endsAt),
      settledAt: null,
      matches: (round.matches ?? []).map((match, index) => ({
        id: match.id,
        position: Number.isInteger(match.position) ? match.position : index,
        homeTeam: match.homeTeam,
        awayTeam: match.awayTeam,
        homeOddsMilli: Number(match.homeOddsMilli),
        drawOddsMilli: Number(match.drawOddsMilli),
        awayOddsMilli: Number(match.awayOddsMilli),
        status: 'scheduled',
        homeGoals: Number(match.homeGoals ?? 0),
        awayGoals: Number(match.awayGoals ?? 0),
        events: Array.isArray(match.events)
          ? match.events.map((event) => ({
              minute: Number(event.minute),
              side: event.side,
            }))
          : [],
      })),
    };
    this.virtualRounds.set(record.id, record);
    return this._cloneVirtualRound(record);
  }

  async latestVirtualRound() {
    let latest = null;
    for (const round of this.virtualRounds.values()) {
      if (!latest || round.number > latest.number) latest = round;
    }
    return this._cloneVirtualRound(latest);
  }

  async listVirtualRounds({ limit = 30, finishedOnly = true } = {}) {
    return [...this.virtualRounds.values()]
      .filter((round) => !finishedOnly || round.status === 'finished')
      .sort((a, b) => b.number - a.number)
      .slice(0, clampLimit(limit, 30, 100))
      .map((round) => this._cloneVirtualRound(round));
  }

  _findVirtualBetByKey(userId, key) {
    const betId = this.virtualBetKeys.get(`${userId}:${key}`);
    return betId ? this.virtualBets.get(betId) ?? null : null;
  }

  async findVirtualBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const bet = this._findVirtualBetByKey(userId, key);
    return bet ? this._mapVirtualBetMemory(bet) : null;
  }

  async listVirtualBetsByUser(userId, { limit = 20 } = {}) {
    return [...this.virtualBets.values()]
      .filter((bet) => bet.userId === userId)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .slice(0, clampLimit(limit, 20, 100))
      .map((bet) => this._mapVirtualBetMemory(bet));
  }

  async placeVirtualBet({
    userId,
    roundId,
    matchId,
    selection,
    amountGNF,
    idempotencyKey,
    nowMs = this.clock(),
    jackpotEnabled = false,
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const existing = this._findVirtualBetByKey(userId, key);
    if (existing) {
      return {
        bet: this._mapVirtualBetMemory(existing),
        transaction: this.transactions.get(existing.transactionId) ?? null,
        jackpot: existing.jackpot ?? null,
        jackpotTransaction: this._findJackpotTransactionMemory(userId, key),
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }
    const stakeGNF = Number(amountGNF);
    if (
      !Number.isInteger(stakeGNF) ||
      stakeGNF < virtualLeague.MIN_STAKE_GNF ||
      stakeGNF > virtualLeague.MAX_STAKE_GNF
    ) {
      throw new ApiError('invalid_bet', 'Mise invalide : 100 à 500 000 GNF');
    }
    const side = String(selection ?? '').trim();
    if (!virtualLeague.SELECTIONS.includes(side)) {
      throw new ApiError('invalid_selection', 'Sélection invalide');
    }
    const round = this.virtualRounds.get(String(roundId ?? ''));
    if (!round) {
      throw new ApiError('round_not_found', 'Journée introuvable', 404);
    }
    const now = Number(nowMs);
    if (
      round.status !== 'open' ||
      !Number.isFinite(now) ||
      now >= round.startsAt.getTime()
    ) {
      throw new ApiError(
        'betting_closed',
        'Les paris sont fermés pour cette journée',
        409,
      );
    }
    const match = round.matches.find(
      (candidate) => candidate.id === String(matchId ?? ''),
    );
    if (!match) {
      throw new ApiError('match_not_found', 'Match introuvable', 404);
    }
    const oddsMilli =
      side === 'home'
        ? match.homeOddsMilli
        : side === 'draw'
          ? match.drawOddsMilli
          : match.awayOddsMilli;
    if (!Number.isInteger(oddsMilli) || oddsMilli < 100) {
      throw new Error('Cote virtuelle invalide');
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    const jackpotResult = this._applyJackpotMemory({
      userId,
      stakeGNF,
      game: 'virtual',
      key,
      enabled: jackpotEnabled,
    });
    const jackpotPrizeGNF = jackpotResult.jackpot?.prizeGNF ?? 0;
    const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const createdAt = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'casino_bet',
      amountGNF: -stakeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'virtual',
      idempotencyKey: key,
      createdAt,
      settledAt: createdAt,
    };
    this.transactions.set(transaction.id, transaction);

    const bet = {
      id: newId('vbet'),
      roundId: round.id,
      matchId: match.id,
      userId,
      selection: side,
      oddsMilli,
      stakeGNF,
      status: 'pending',
      payoutGNF: 0,
      netGNF: -stakeGNF,
      balanceAfterGNF,
      transactionId: transaction.id,
      payoutTransactionId: null,
      idempotencyKey: key,
      jackpot: jackpotResult.jackpot,
      createdAt,
      settledAt: null,
    };
    this.virtualBets.set(bet.id, bet);
    this.virtualBetKeys.set(`${userId}:${key}`, bet.id);
    return {
      bet: this._mapVirtualBetMemory(bet),
      transaction,
      jackpot: jackpotResult.jackpot,
      jackpotTransaction: jackpotResult.transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  async settleVirtualRound({ roundId, settledAt = this.clock() }) {
    const round = this.virtualRounds.get(String(roundId ?? ''));
    if (!round) {
      throw new ApiError('round_not_found', 'Journée introuvable', 404);
    }
    if (round.status === 'finished') {
      return {
        round: this._cloneVirtualRound(round),
        settled: 0,
        won: 0,
        lost: 0,
        paidGNF: 0,
        duplicated: true,
      };
    }
    const now = settledAt instanceof Date ? settledAt : new Date(settledAt);
    const outcomes = new Map(
      round.matches.map((match) => [match.id, virtualLeague.outcomeOf(match)]),
    );
    let wonCount = 0;
    let lostCount = 0;
    let paidGNF = 0;
    for (const bet of this.virtualBets.values()) {
      if (bet.roundId !== round.id || bet.status !== 'pending') continue;
      const outcome = outcomes.get(bet.matchId);
      const won = outcome === bet.selection;
      if (won) {
        const payoutGNF = Math.floor((bet.stakeGNF * bet.oddsMilli) / 1000);
        const currentBalance = this.wallets.get(bet.userId) ?? 0;
        const newBalance = currentBalance + payoutGNF;
        this.wallets.set(bet.userId, newBalance);
        const tx = {
          id: newId('tx'),
          userId: bet.userId,
          kind: 'casino_bet',
          amountGNF: payoutGNF,
          status: 'completed',
          operator: null,
          phoneNumber: null,
          reference: 'virtual',
          idempotencyKey: `virtual-payout:${bet.id}`,
          createdAt: now,
          settledAt: now,
        };
        this.transactions.set(tx.id, tx);
        bet.status = 'won';
        bet.payoutGNF = payoutGNF;
        bet.netGNF = payoutGNF - bet.stakeGNF;
        bet.balanceAfterGNF = newBalance;
        bet.payoutTransactionId = tx.id;
        bet.settledAt = now;
        wonCount += 1;
        paidGNF += payoutGNF;
      } else {
        bet.status = 'lost';
        bet.settledAt = now;
        lostCount += 1;
      }
    }
    round.status = 'finished';
    round.settledAt = now;
    for (const match of round.matches) match.status = 'finished';
    return {
      round: this._cloneVirtualRound(round),
      settled: wonCount + lostCount,
      won: wonCount,
      lost: lostCount,
      paidGNF,
      duplicated: false,
    };
  }

  // --- Loto / Tombola biquotidien ----------------------------------------

  _cloneLotoDraw(draw) {
    if (!draw) return null;
    return {
      ...draw,
      scheduledAt: new Date(draw.scheduledAt),
      createdAt: new Date(draw.createdAt),
      drawnAt: draw.drawnAt ? new Date(draw.drawnAt) : null,
      numbers: Array.isArray(draw.numbers) ? [...draw.numbers] : null,
      tiers: Array.isArray(draw.tiers)
        ? draw.tiers.map((tier) => ({ ...tier }))
        : null,
    };
  }

  _cloneLotoTicket(ticket) {
    if (!ticket) return null;
    return {
      ...ticket,
      numbers: [...(ticket.numbers ?? [])],
      createdAt: new Date(ticket.createdAt),
      settledAt: ticket.settledAt ? new Date(ticket.settledAt) : null,
    };
  }

  _latestLotoCarryOut() {
    const drawn = [...this.lotoDraws.values()]
      .filter((draw) => draw.status === 'drawn')
      .sort((a, b) => b.scheduledAt.getTime() - a.scheduledAt.getTime());
    return drawn.length ? drawn[0].carryOutGNF : 0;
  }

  async createLotoDraw({
    id,
    scheduledAt,
    seed,
    seedHash,
    carryInGNF = null,
  }) {
    if (this.lotoDraws.has(id)) {
      throw new ApiError('duplicate_draw', 'Tirage déjà programmé', 409);
    }
    const carryIn =
      Number.isSafeInteger(carryInGNF) && carryInGNF >= 0
        ? carryInGNF
        : this._latestLotoCarryOut();
    const draw = {
      id,
      scheduledAt: new Date(scheduledAt),
      status: 'open',
      seed,
      seedHash,
      numbers: null,
      carryInGNF: carryIn,
      salesGNF: 0,
      prizePoolGNF: 0,
      paidGNF: 0,
      carryOutGNF: 0,
      tiers: null,
      drawnAt: null,
      createdAt: new Date(this.clock()),
    };
    this.lotoDraws.set(draw.id, draw);
    return this._cloneLotoDraw(draw);
  }

  async getLotoDraw(id) {
    return this._cloneLotoDraw(this.lotoDraws.get(String(id ?? '')) ?? null);
  }

  async listDueLotoDraws(now = Date.now()) {
    const at = now instanceof Date ? now.getTime() : new Date(now).getTime();
    return [...this.lotoDraws.values()]
      .filter(
        (draw) =>
          draw.status === 'open' && draw.scheduledAt.getTime() <= at,
      )
      .sort((a, b) => a.scheduledAt.getTime() - b.scheduledAt.getTime())
      .map((draw) => this._cloneLotoDraw(draw));
  }

  async getUpcomingLotoDraw(now = Date.now()) {
    const at = now instanceof Date ? now.getTime() : new Date(now).getTime();
    const upcoming = [...this.lotoDraws.values()]
      .filter(
        (draw) =>
          draw.status === 'open' && draw.scheduledAt.getTime() > at,
      )
      .sort((a, b) => a.scheduledAt.getTime() - b.scheduledAt.getTime());
    return upcoming.length ? this._cloneLotoDraw(upcoming[0]) : null;
  }

  async listDrawnLotoDraws(limit = 10) {
    return [...this.lotoDraws.values()]
      .filter((draw) => draw.status === 'drawn')
      .sort((a, b) => b.scheduledAt.getTime() - a.scheduledAt.getTime())
      .slice(0, clampLimit(limit, 10, 50))
      .map((draw) => this._cloneLotoDraw(draw));
  }

  async getLotoDrawSales(drawId) {
    let salesGNF = 0;
    let ticketsCount = 0;
    for (const ticket of this.lotoTickets.values()) {
      if (ticket.drawId !== drawId) continue;
      salesGNF += ticket.stakeGNF;
      ticketsCount += 1;
    }
    return { salesGNF, ticketsCount };
  }

  _findLotoTicketByKey(userId, key) {
    const ticketId = this.lotoTicketKeys.get(`${userId}:${key}`);
    return ticketId ? this.lotoTickets.get(ticketId) ?? null : null;
  }

  async findLotoTicketByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const ticket = this._findLotoTicketByKey(userId, key);
    return ticket ? this._cloneLotoTicket(ticket) : null;
  }

  async placeLotoTicket({
    userId,
    numbers,
    stakeGNF,
    idempotencyKey,
    nowMs = this.clock(),
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const existing = this._findLotoTicketByKey(userId, key);
    if (existing) {
      const transaction = this.transactions.get(existing.transactionId) ?? null;
      const draw = this.lotoDraws.get(existing.drawId) ?? null;
      return {
        ticket: this._cloneLotoTicket(existing),
        draw: this._cloneLotoDraw(draw),
        transaction,
        balanceGNF: this.wallets.get(userId) ?? 0,
        duplicated: true,
      };
    }
    const picked = loto.normalizeTicketNumbers(numbers);
    const stake = loto.normalizeTicketStake(stakeGNF);
    const at = nowMs instanceof Date ? nowMs.getTime() : Number(nowMs);
    const nowDate = new Date(Number.isFinite(at) ? at : this.clock());
    const upcoming = [...this.lotoDraws.values()]
      .filter(
        (draw) =>
          draw.status === 'open' && draw.scheduledAt.getTime() > nowDate.getTime(),
      )
      .sort((a, b) => a.scheduledAt.getTime() - b.scheduledAt.getTime());
    if (!upcoming.length) {
      throw new ApiError(
        'loto_unavailable',
        'Aucun tirage ouvert pour le moment',
        409,
      );
    }
    const draw = upcoming[0];
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stake) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    const balanceAfterGNF = balance - stake;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'casino_bet',
      amountGNF: -stake,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'loto',
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const ticket = {
      id: newId('loto_ticket'),
      drawId: draw.id,
      userId,
      numbers: picked,
      stakeGNF: stake,
      status: 'pending',
      matches: 0,
      prizeGNF: 0,
      transactionId: transaction.id,
      payoutTransactionId: null,
      idempotencyKey: key,
      createdAt: now,
      settledAt: null,
    };
    this.lotoTickets.set(ticket.id, ticket);
    this.lotoTicketKeys.set(`${userId}:${key}`, ticket.id);
    return {
      ticket: this._cloneLotoTicket(ticket),
      draw: this._cloneLotoDraw(draw),
      transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  async listLotoTicketsByUser(userId, { limit = 30 } = {}) {
    return [...this.lotoTickets.values()]
      .filter((ticket) => ticket.userId === userId)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .slice(0, clampLimit(limit, 30, 100))
      .map((ticket) => this._cloneLotoTicket(ticket));
  }

  async settleLotoDraw({ drawId, numbers, drawnAt = this.clock() }) {
    const draw = this.lotoDraws.get(String(drawId ?? ''));
    if (!draw) {
      throw new ApiError('draw_not_found', 'Tirage introuvable', 404);
    }
    if (draw.status === 'drawn') {
      return {
        draw: this._cloneLotoDraw(draw),
        tickets: [],
        salesGNF: draw.salesGNF,
        prizePoolGNF: draw.prizePoolGNF,
        paidGNF: draw.paidGNF,
        carryOutGNF: draw.carryOutGNF,
        tiers: draw.tiers ?? [],
        duplicated: true,
      };
    }
    const drawNumbers = loto.normalizeTicketNumbers(numbers);
    const tickets = [...this.lotoTickets.values()]
      .filter((ticket) => ticket.drawId === draw.id)
      .sort((a, b) => a.createdAt.getTime() - b.createdAt.getTime());
    const settlement = loto.computeLotoSettlement({
      tickets: tickets.map((ticket) => ({
        id: ticket.id,
        numbers: ticket.numbers,
        stakeGNF: ticket.stakeGNF,
      })),
      carryInGNF: draw.carryInGNF,
      drawNumbers,
    });
    const settledById = new Map(
      settlement.tickets.map((entry) => [entry.id, entry]),
    );
    const now = drawnAt instanceof Date ? drawnAt : new Date(drawnAt);
    const settledTickets = [];
    for (const ticket of tickets) {
      const outcome = settledById.get(ticket.id);
      const prizeGNF = outcome?.prizeGNF ?? 0;
      ticket.matches = outcome?.matches ?? 0;
      ticket.prizeGNF = prizeGNF;
      ticket.status = prizeGNF > 0 ? 'won' : 'lost';
      ticket.settledAt = now;
      if (prizeGNF > 0) {
        const currentBalance = this.wallets.get(ticket.userId) ?? 0;
        const newBalance = currentBalance + prizeGNF;
        this.wallets.set(ticket.userId, newBalance);
        const tx = {
          id: newId('tx'),
          userId: ticket.userId,
          kind: 'casino_bet',
          amountGNF: prizeGNF,
          status: 'completed',
          operator: null,
          phoneNumber: null,
          reference: 'loto',
          idempotencyKey: `loto-payout:${ticket.id}`,
          createdAt: now,
          settledAt: now,
        };
        this.transactions.set(tx.id, tx);
        ticket.payoutTransactionId = tx.id;
      }
      settledTickets.push(this._cloneLotoTicket(ticket));
    }
    draw.status = 'drawn';
    draw.numbers = [...drawNumbers];
    draw.salesGNF = settlement.salesGNF;
    draw.prizePoolGNF = settlement.prizePoolGNF;
    draw.paidGNF = settlement.paidGNF;
    draw.carryOutGNF = settlement.carryOutGNF;
    draw.tiers = settlement.tiers.map((tier) => ({ ...tier }));
    draw.drawnAt = now;
    return {
      draw: this._cloneLotoDraw(draw),
      tickets: settledTickets,
      salesGNF: draw.salesGNF,
      prizePoolGNF: draw.prizePoolGNF,
      paidGNF: draw.paidGNF,
      carryOutGNF: draw.carryOutGNF,
      tiers: draw.tiers,
      duplicated: false,
    };
  }

  async createDeposit({ userId, amountGNF, operator, phoneNumber, idempotencyKey }) {
    const amount = toGnf(amountGNF);
    this._requireUser(userId);
    const duplicate = this._findTransactionByKey(userId, idempotencyKey);
    if (duplicate) {
      return { transaction: duplicate, balanceGNF: this.wallets.get(userId), duplicated: true };
    }
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'deposit',
      amountGNF: amount,
      status: 'pending',
      operator: operator ?? null,
      phoneNumber: phoneNumber ?? null,
      reference: null,
      idempotencyKey: idempotencyKey ?? null,
      createdAt: new Date(this.clock()),
      settledAt: null,
    };
    this.transactions.set(transaction.id, transaction);
    return { transaction, balanceGNF: this.wallets.get(userId), duplicated: false };
  }

  /**
   * Enregistre l'identifiant de la transaction Mobile Money d'un dépôt.
   *
   * Un même identifiant ne peut pas servir à deux dépôts : c'est la première
   * protection contre la réutilisation d'un paiement déjà crédité. Une
   * référence déjà enregistrée ne peut plus être remplacée par le joueur.
   */
  async attachDepositReference({ userId, depositId, reference }) {
    const normalized = normalizePaymentReference(reference);
    if (!normalized) {
      throw new ApiError(
        'invalid_reference',
        'Identifiant de transaction Mobile Money invalide',
      );
    }
    const transaction = this.transactions.get(depositId);
    if (!transaction || transaction.userId !== userId) {
      throw new ApiError('deposit_not_found', 'Dépôt inconnu', 404);
    }
    if (transaction.kind !== 'deposit') {
      throw new ApiError('invalid_kind', 'Cette opération n’est pas un dépôt');
    }
    if (transaction.status !== 'pending') {
      throw new ApiError('invalid_state', 'Ce dépôt a déjà été traité', 409);
    }
    if (transaction.reference) {
      if (transaction.reference === normalized) return transaction;
      throw new ApiError(
        'reference_locked',
        'Une référence est déjà enregistrée pour ce dépôt',
        409,
      );
    }
    const reused = [...this.transactions.values()].some(
      (tx) =>
        tx.id !== depositId &&
        tx.kind === 'deposit' &&
        tx.reference === normalized,
    );
    if (reused) {
      throw new ApiError(
        'duplicate_reference',
        'Cet identifiant de transaction est déjà utilisé',
        409,
      );
    }
    transaction.reference = normalized;
    return transaction;
  }

  async createWithdrawal({ userId, amountGNF, phoneNumber, idempotencyKey }) {
    const amount = toGnf(amountGNF);
    this._requireUser(userId);
    const duplicate = this._findTransactionByKey(userId, idempotencyKey);
    if (duplicate) {
      return { transaction: duplicate, balanceGNF: this.wallets.get(userId), duplicated: true };
    }
    if (this.requireKyc && this._latestKyc(userId)?.status !== 'verified') {
      throw new ApiError(
        'kyc_required',
        'Vérifiez votre identité (KYC) avant de demander un retrait',
        403,
      );
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < amount) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    // Les fonds sont retenus immédiatement : ils ne peuvent pas être joués
    // pendant que le retrait est en attente de validation.
    this.wallets.set(userId, balance - amount);
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'withdrawal',
      amountGNF: -amount,
      status: 'pending',
      operator: null,
      phoneNumber: phoneNumber ?? null,
      reference: null,
      idempotencyKey: idempotencyKey ?? null,
      createdAt: new Date(this.clock()),
      settledAt: null,
    };
    this.transactions.set(transaction.id, transaction);
    return { transaction, balanceGNF: this.wallets.get(userId), duplicated: false };
  }

  async confirmTransaction(transactionId) {
    const transaction = this.transactions.get(transactionId);
    if (!transaction) throw new ApiError('transaction_not_found', 'Opération inconnue', 404);
    if (transaction.status !== 'pending') {
      throw new ApiError('invalid_state', 'Opération déjà traitée', 409);
    }
    if (transaction.amountGNF > 0) {
      this.wallets.set(transaction.userId, (this.wallets.get(transaction.userId) ?? 0) + transaction.amountGNF);
    }
    transaction.status = 'completed';
    transaction.settledAt = new Date(this.clock());
    return { transaction, balanceGNF: this.wallets.get(transaction.userId) };
  }

  async cancelTransaction(transactionId) {
    const transaction = this.transactions.get(transactionId);
    if (!transaction) throw new ApiError('transaction_not_found', 'Opération inconnue', 404);
    if (transaction.status !== 'pending') {
      throw new ApiError('invalid_state', 'Opération déjà traitée', 409);
    }
    // Un retrait annulé rend les fonds retenus.
    if (transaction.amountGNF < 0) {
      this.wallets.set(transaction.userId, (this.wallets.get(transaction.userId) ?? 0) - transaction.amountGNF);
    }
    transaction.status = 'cancelled';
    transaction.settledAt = new Date(this.clock());
    return { transaction, balanceGNF: this.wallets.get(transaction.userId) };
  }

  // --- KYC ---------------------------------------------------------------

  _latestKyc(userId) {
    let latest = null;
    for (const submission of this.kycSubmissions.values()) {
      if (submission.userId !== userId) continue;
      if (!latest || submission.submittedAt >= latest.submittedAt) {
        latest = submission;
      }
    }
    return latest;
  }

  async getKycStatus(userId) {
    this._requireUser(userId);
    return this._latestKyc(userId)?.status ?? 'not_submitted';
  }

  async getKycSubmission(userId) {
    this._requireUser(userId);
    return this._latestKyc(userId);
  }

  async submitKyc({ userId, ...input }) {
    this._requireUser(userId);
    const current = this._latestKyc(userId);
    if (current?.status === 'pending') {
      throw new ApiError(
        'kyc_pending',
        'Votre dossier est déjà en cours de vérification',
        409,
      );
    }
    if (current?.status === 'verified') {
      throw new ApiError(
        'kyc_already_verified',
        'Votre identité est déjà vérifiée',
        409,
      );
    }
    const validated = validateKycInput(input);
    const submission = {
      id: newId('kyc'),
      userId,
      ...validated,
      status: 'pending',
      rejectionReason: null,
      submittedAt: new Date(this.clock()),
      reviewedAt: null,
    };
    this.kycSubmissions.set(submission.id, submission);
    return submission;
  }

  async listKycSubmissions({ status = null, limit = 100 } = {}) {
    return [...this.kycSubmissions.values()]
      .filter((submission) => !status || submission.status === status)
      .sort((a, b) => a.submittedAt - b.submittedAt)
      .slice(0, Math.max(1, Math.min(Number(limit) || 100, 200)))
      .map((submission) => {
        const user = this.users.get(submission.userId);
        return {
          ...submission,
          phone: submission.phone ?? user?.phone ?? null,
          email: user?.email ?? null,
          displayName: user?.displayName ?? null,
        };
      });
  }

  async getKycDocument(submissionId) {
    const submission = this.kycSubmissions.get(submissionId);
    if (!submission) {
      throw new ApiError('kyc_not_found', 'Dossier KYC inconnu', 404);
    }
    return {
      mimeType: submission.documentMimeType,
      data: Buffer.from(submission.documentBase64, 'base64'),
    };
  }

  async reviewKyc(submissionId, { decision, reason = null } = {}) {
    if (decision !== 'verified' && decision !== 'rejected') {
      throw new ApiError('invalid_decision', 'Décision invalide');
    }
    const submission = this.kycSubmissions.get(submissionId);
    if (!submission) {
      throw new ApiError('kyc_not_found', 'Dossier KYC inconnu', 404);
    }
    if (submission.status !== 'pending') {
      throw new ApiError('kyc_already_reviewed', 'Dossier déjà traité', 409);
    }
    if (decision === 'rejected' && !String(reason ?? '').trim()) {
      throw new ApiError('missing_reason', 'Motif de refus obligatoire');
    }
    submission.status = decision;
    submission.rejectionReason =
      decision === 'rejected' ? String(reason).trim().slice(0, 500) : null;
    submission.reviewedAt = new Date(this.clock());
    return submission;
  }

  // --- Classement et statistiques ---------------------------------------

  _playerStatsFor(userId) {
    const user = this.users.get(userId);
    let wins = 0;
    let draws = 0;
    let losses = 0;
    let games = 0;
    for (const game of this.games.values()) {
      if (!game.finishedAt) continue;
      if (game.whiteUserId !== userId && game.blackUserId !== userId) continue;
      games += 1;
      if (game.resultStatus === 'draw') {
        draws += 1;
        continue;
      }
      const side = game.whiteUserId === userId ? 'white' : 'black';
      if (game.winner === side) wins += 1;
      else losses += 1;
    }
    return {
      userId,
      displayName: user?.displayName ?? 'Joueur',
      games,
      wins,
      draws,
      losses,
      points: wins * 3 + draws,
    };
  }

  async getPlayerStats(userId) {
    this._requireUser(userId);
    return this._playerStatsFor(userId);
  }

  async listLeaderboard({ limit = 20 } = {}) {
    const rows = [...this.users.keys()]
      .map((userId) => this._playerStatsFor(userId))
      .filter((row) => row.games > 0)
      .sort(
        (a, b) =>
          b.points - a.points ||
          b.wins - a.wins ||
          a.games - b.games ||
          a.displayName.localeCompare(b.displayName),
      )
      .slice(0, Math.max(1, Math.min(Number(limit) || 20, 200)))
      .map((row, index) => ({ ...row, rank: index + 1 }));
    return rows;
  }

  async listTournaments() {
    return [...this.tournaments.values()]
      .map((t) => ({ ...t, players: this._countEntries(t.id) }))
      .sort((a, b) => b.createdAt - a.createdAt);
  }

  /**
   * Archive une partie terminée. L'écriture est un `upsert` : rejouer la même
   * archive ne crée pas de doublon.
   */
  async recordGame(state) {
    const game = {
      id: state.gameId,
      game: state.gameType ?? 'chess',
      whiteUserId: state.players?.white ?? null,
      blackUserId: state.players?.black ?? null,
      resultStatus: state.result?.status ?? 'playing',
      resultReason: state.result?.reason ?? 'none',
      winner: state.result?.winner ?? null,
      moveCount: state.result?.moveCount ?? state.moveCount ?? 0,
      startedAt: state.startedAt ?? null,
      finishedAt: state.finishedAt ?? null,
      state,
      createdAt: state.createdAt ?? this.clock(),
    };
    this.games.set(game.id, game);
    return game;
  }

  /** Supprime une partie jamais jouée (en attente annulée ou expirée). */
  async deleteGame(gameId) {
    return this.games.delete(String(gameId));
  }

  async listGames(userId, { limit = 20 } = {}) {
    return [...this.games.values()]
      .filter(
        (game) =>
          game.finishedAt &&
          (game.whiteUserId === userId || game.blackUserId === userId),
      )
      .sort((a, b) => (b.finishedAt ?? b.createdAt) - (a.finishedAt ?? a.createdAt))
      .slice(0, limit)
      .map((game) => ({
        ...game,
        whiteName: this.users.get(game.whiteUserId)?.displayName ?? null,
        blackName: this.users.get(game.blackUserId)?.displayName ?? null,
      }));
  }

  /**
   * Toutes les parties d'un joueur (terminées, en cours ou en attente), de la
   * plus récente à la plus ancienne, pour la fiche joueur administrateur.
   */
  async listPlayerGames(userId, { limit = 20 } = {}) {
    return [...this.games.values()]
      .filter(
        (game) => game.whiteUserId === userId || game.blackUserId === userId,
      )
      .sort(
        (a, b) =>
          (b.finishedAt ?? b.createdAt) - (a.finishedAt ?? a.createdAt) ||
          b.createdAt - a.createdAt,
      )
      .slice(0, Math.max(1, Math.min(Number(limit) || 20, 100)))
      .map((game) => ({
        ...game,
        whiteName: this.users.get(game.whiteUserId)?.displayName ?? null,
        blackName: this.users.get(game.blackUserId)?.displayName ?? null,
      }));
  }

  /**
   * Parties encore actives (non terminées). Au démarrage, elles sont
   * rechargées dans le gestionnaire de jeu pour survivre à un redémarrage.
   */
  async listActiveGames() {
    return [...this.games.values()]
      .filter((game) => !game.finishedAt)
      .sort((a, b) => a.createdAt - b.createdAt);
  }

  async getGame(gameId) {
    const game = this.games.get(gameId);
    if (!game) throw new ApiError('game_not_found', 'Partie inconnue', 404);
    return game;
  }

  _countEntries(tournamentId) {
    let count = 0;
    for (const key of this.entries.keys()) {
      if (key.startsWith(`${tournamentId}|`)) count += 1;
    }
    return count;
  }

  async getTournament(tournamentId) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    return { ...tournament, players: this._countEntries(tournamentId) };
  }

  async joinTournament({ userId, tournamentId, idempotencyKey }) {
    this._requireUser(userId);
    const duplicate = this._findTransactionByKey(userId, idempotencyKey);
    if (duplicate) {
      if (duplicate.kind !== 'entry_fee' || duplicate.reference !== tournamentId) {
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      return {
        tournament: await this.getTournament(tournamentId),
        transaction: duplicate,
        balanceGNF: this.wallets.get(userId),
        duplicated: true,
      };
    }
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    if (tournament.status !== 'open') {
      throw new ApiError('tournament_closed', 'Les inscriptions sont fermées', 409);
    }
    const entryKey = `${tournamentId}|${userId}`;
    if (this.entries.has(entryKey)) {
      throw new ApiError('already_joined', 'Vous êtes déjà inscrit à ce tournoi', 409);
    }
    if (this._countEntries(tournamentId) >= tournament.maxPlayers) {
      throw new ApiError('tournament_full', 'Le tournoi est complet', 409);
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < tournament.entryFeeGnf) {
      throw new ApiError(
        'insufficient_funds',
        `Solde insuffisant (${tournament.entryFeeGnf} GNF requis)`,
      );
    }

    this.wallets.set(userId, balance - tournament.entryFeeGnf);
    tournament.prizePoolGnf += tournament.entryFeeGnf;
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'entry_fee',
      amountGNF: -tournament.entryFeeGnf,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: tournamentId,
      idempotencyKey: idempotencyKey ?? null,
      createdAt: new Date(this.clock()),
      settledAt: new Date(this.clock()),
    };
    this.transactions.set(transaction.id, transaction);
    this.entries.set(entryKey, {
      id: newId('entry'),
      tournamentId,
      userId,
      paidTransactionId: transaction.id,
      createdAt: new Date(this.clock()),
    });

    return {
      tournament: await this.getTournament(tournamentId),
      transaction,
      balanceGNF: this.wallets.get(userId),
      duplicated: false,
    };
  }

  // --- Administration des tournois ---------------------------------------

  async createTournament(input) {
    const fields = validateTournamentFields(input, { requireName: true });
    const tournament = {
      id: newId('tournament'),
      name: fields.name,
      game: fields.game,
      format: fields.format,
      entryFeeGnf: fields.entryFeeGnf,
      maxPlayers: fields.maxPlayers,
      rounds: fields.rounds,
      moveTimeMs: fields.moveTimeMs,
      status: 'open',
      prizePoolGnf: fields.prizePoolGnf,
      startsAt: fields.startsAt,
      createdAt: new Date(this.clock()),
    };
    this.tournaments.set(tournament.id, tournament);
    return this.getTournament(tournament.id);
  }

  async updateTournament(tournamentId, input) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    const fields = validateTournamentFields(input, { requireName: false });
    const players = this._countEntries(tournamentId);

    if (input?.status !== undefined) {
      const status = String(input.status);
      if (!TOURNAMENT_EDITABLE_STATUSES.has(status)) {
        throw new ApiError(
          'invalid_status',
          'Utilisez la clôture ou l’annulation pour terminer un tournoi',
        );
      }
      fields.status = status;
    }

    if (Object.keys(fields).length === 0) {
      throw new ApiError('no_changes', 'Aucune modification fournie');
    }
    if (
      players > 0 &&
      ((fields.entryFeeGnf !== undefined && fields.entryFeeGnf !== tournament.entryFeeGnf) ||
        (fields.maxPlayers !== undefined && fields.maxPlayers < players))
    ) {
      throw new ApiError(
        'tournament_started',
        'Les inscriptions ont commencé : frais et capacité ne sont plus modifiables',
        409,
      );
    }

    Object.assign(tournament, fields);
    return this.getTournament(tournamentId);
  }

  async listTournamentEntries(tournamentId) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    const rows = [];
    for (const entry of this.entries.values()) {
      if (entry.tournamentId !== tournamentId) continue;
      const user = this.users.get(entry.userId);
      rows.push({
        userId: entry.userId,
        displayName: user?.displayName ?? 'Joueur',
        phone: user?.phone ?? null,
        balanceGNF: this.wallets.get(entry.userId) ?? 0,
        kycStatus: this._latestKyc(entry.userId)?.status ?? 'not_submitted',
        paidTransactionId: entry.paidTransactionId,
        joinedAt: entry.createdAt,
      });
    }
    return rows.sort((a, b) => a.joinedAt - b.joinedAt);
  }

  async settleTournament(tournamentId, { winners } = {}) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    if (tournament.status === 'finished') {
      throw new ApiError('tournament_finished', 'Tournoi déjà clôturé', 409);
    }
    if (tournament.status === 'cancelled') {
      throw new ApiError('tournament_cancelled', 'Tournoi annulé', 409);
    }
    if (!Array.isArray(winners) || winners.length === 0) {
      throw new ApiError('invalid_winners', 'Indiquez au moins un gagnant');
    }

    const seen = new Set();
    let totalPaidGNF = 0;
    for (const winner of winners) {
      const userId = String(winner?.userId ?? '');
      const amountGNF = Number(winner?.amountGNF);
      if (!userId || seen.has(userId)) {
        throw new ApiError('invalid_winners', 'Gagnant en double ou identifiant manquant');
      }
      if (!Number.isSafeInteger(amountGNF) || amountGNF <= 0) {
        throw new ApiError('invalid_prize', 'Montant du prix invalide');
      }
      if (!this.entries.has(`${tournamentId}|${userId}`)) {
        throw new ApiError(
          'player_not_registered',
          'Un gagnant ne participe pas à ce tournoi',
        );
      }
      seen.add(userId);
      totalPaidGNF += amountGNF;
    }
    if (totalPaidGNF > tournament.prizePoolGnf) {
      throw new ApiError(
        'prize_exceeds_pool',
        `La cagnotte disponible est de ${tournament.prizePoolGnf} GNF`,
      );
    }

    const payouts = [];
    const now = new Date(this.clock());
    for (const winner of winners) {
      const userId = String(winner.userId);
      const amountGNF = Number(winner.amountGNF);
      const transaction = {
        id: newId('tx'),
        userId,
        kind: 'tournament_prize',
        amountGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: tournamentId,
        idempotencyKey: null,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      this.wallets.set(userId, (this.wallets.get(userId) ?? 0) + amountGNF);
      payouts.push({ userId, amountGNF, transactionId: transaction.id });
    }
    tournament.status = 'finished';

    return {
      tournament: await this.getTournament(tournamentId),
      payouts,
      totalPaidGNF,
      remainingPrizePoolGNF: tournament.prizePoolGnf - totalPaidGNF,
    };
  }

  async cancelTournament(tournamentId) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    if (tournament.status === 'finished') {
      throw new ApiError('tournament_finished', 'Tournoi déjà clôturé', 409);
    }
    if (tournament.status === 'cancelled') {
      throw new ApiError('tournament_cancelled', 'Tournoi déjà annulé', 409);
    }

    const refunds = [];
    const now = new Date(this.clock());
    let refundedGNF = 0;
    for (const entry of this.entries.values()) {
      if (entry.tournamentId !== tournamentId) continue;
      const paid = this.transactions.get(entry.paidTransactionId);
      const amountGNF = paid ? Math.abs(paid.amountGNF) : 0;
      if (amountGNF <= 0) continue;
      const transaction = {
        id: newId('tx'),
        userId: entry.userId,
        kind: 'entry_refund',
        amountGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: tournamentId,
        idempotencyKey: null,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      this.wallets.set(
        entry.userId,
        (this.wallets.get(entry.userId) ?? 0) + amountGNF,
      );
      refundedGNF += amountGNF;
      refunds.push({
        userId: entry.userId,
        amountGNF,
        transactionId: transaction.id,
      });
    }
    tournament.status = 'cancelled';

    return {
      tournament: await this.getTournament(tournamentId),
      refunds,
      refundedGNF,
    };
  }

  /**
   * Rembourse un inscrit non retenu sur la grille de départ d'une course.
   * Utilisé par la compétition 3D avant le lancement de la première manche.
   */
  async refundTournamentEntry(tournamentId, userId) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    if (tournament.status !== 'open') {
      throw new ApiError('tournament_started', 'Les inscriptions sont closes', 409);
    }
    const key = `${tournamentId}|${userId}`;
    const entry = this.entries.get(key);
    if (!entry) {
      throw new ApiError('player_not_registered', 'Ce joueur n’est pas inscrit', 404);
    }
    const paid = this.transactions.get(entry.paidTransactionId);
    const amountGNF = paid ? Math.abs(paid.amountGNF) : 0;
    let transactionId = null;
    if (amountGNF > 0) {
      const now = new Date(this.clock());
      const transaction = {
        id: newId('tx'),
        userId,
        kind: 'entry_refund',
        amountGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: tournamentId,
        idempotencyKey: null,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      this.wallets.set(userId, (this.wallets.get(userId) ?? 0) + amountGNF);
      tournament.prizePoolGnf = Math.max(0, tournament.prizePoolGnf - amountGNF);
      transactionId = transaction.id;
    }
    this.entries.delete(key);
    return { userId, amountGNF, transactionId };
  }

  /** Clôture sans versement (tournoi gratuit sans cagnotte). */
  async closeTournament(tournamentId) {
    const tournament = this.tournaments.get(tournamentId);
    if (!tournament) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    if (tournament.status === 'cancelled') {
      throw new ApiError('tournament_cancelled', 'Tournoi annulé', 409);
    }
    tournament.status = 'finished';
    return this.getTournament(tournamentId);
  }

  // --- Défis 1v1 P2P (Lot 3) ---------------------------------------------

  getChallengeConfig() {
    return challenges.publicConfig({ commissionBps: this.challengeCommissionBps });
  }

  _memoryRecordTransaction({
    userId,
    kind,
    amountGNF,
    reference = null,
    idempotencyKey = null,
    now = new Date(this.clock()),
  }) {
    const transaction = {
      id: newId('tx'),
      userId,
      kind,
      amountGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference,
      idempotencyKey,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    return transaction;
  }

  _challengeView(challenge) {
    if (!challenge) return null;
    const nameOf = (id) =>
      id ? this.users.get(id)?.displayName ?? 'Joueur' : null;
    return {
      ...challenge,
      creatorName: nameOf(challenge.creatorId),
      opponentName: nameOf(challenge.opponentId),
      winnerName: nameOf(challenge.winnerId),
    };
  }

  /** Rembourse la mise d'un joueur pour un défi (clé déterministe). */
  _refundChallengeStake(challenge, userId, now) {
    const key = `challenge_refund:${challenge.id}:${userId}`;
    const existing = this._findTransactionByKey(userId, key);
    if (existing) return { transaction: existing, duplicated: true };
    const transaction = this._memoryRecordTransaction({
      userId,
      kind: 'challenge_refund',
      amountGNF: challenge.stakeGNF,
      reference: challenge.id,
      idempotencyKey: key,
      now,
    });
    this.wallets.set(userId, (this.wallets.get(userId) ?? 0) + challenge.stakeGNF);
    return { transaction, duplicated: false };
  }

  async createChallenge({ creatorId, stakeGNF, perMoveMs, idempotencyKey }) {
    this._requireUser(creatorId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const stake = challenges.validateStakeGNF(stakeGNF);
    const moveTime = challenges.validatePerMoveMs(perMoveMs);

    const duplicate = this._findTransactionByKey(creatorId, key);
    if (duplicate) {
      const existing =
        duplicate.kind === 'challenge_escrow' && duplicate.reference
          ? this.challenges.get(duplicate.reference)
          : null;
      if (
        !existing ||
        existing.creatorId !== creatorId ||
        existing.createdTxId !== duplicate.id
      ) {
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      return {
        challenge: this._challengeView(existing),
        transaction: duplicate,
        balanceGNF: this.wallets.get(creatorId) ?? 0,
        duplicated: true,
      };
    }

    const balance = this.wallets.get(creatorId) ?? 0;
    if (balance < stake) {
      throw new ApiError(
        'insufficient_funds',
        `Solde insuffisant (${stake} GNF requis)`,
      );
    }
    const now = new Date(this.clock());
    const id = newId('challenge');
    const transaction = this._memoryRecordTransaction({
      userId: creatorId,
      kind: 'challenge_escrow',
      amountGNF: -stake,
      reference: id,
      idempotencyKey: key,
      now,
    });
    this.wallets.set(creatorId, balance - stake);
    const challenge = {
      id,
      creatorId,
      opponentId: null,
      stakeGNF: stake,
      perMoveMs: moveTime,
      commissionBps: this.challengeCommissionBps,
      status: 'open',
      gameId: null,
      winnerId: null,
      result: null,
      payoutGNF: 0,
      commissionGNF: 0,
      createdTxId: transaction.id,
      acceptTxId: null,
      payoutTxId: null,
      createdAt: now,
      acceptedAt: null,
      finishedAt: null,
      expiresAt: challenges.openExpiresAt(now.getTime()),
    };
    this.challenges.set(id, challenge);
    return {
      challenge: this._challengeView(challenge),
      transaction,
      balanceGNF: this.wallets.get(creatorId) ?? 0,
      duplicated: false,
    };
  }

  async getChallenge(challengeId) {
    await this.expireOpenChallenges();
    const challenge = this.challenges.get(String(challengeId ?? ''));
    if (!challenge) throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
    return this._challengeView(challenge);
  }

  async listOpenChallenges({ excludeUserId = null, limit = 50 } = {}) {
    await this.expireOpenChallenges();
    return [...this.challenges.values()]
      .filter(
        (challenge) =>
          challenge.status === 'open' && challenge.creatorId !== excludeUserId,
      )
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit, 50, 100))
      .map((challenge) => this._challengeView(challenge));
  }

  async listUserChallenges(userId, { limit = 50 } = {}) {
    await this.expireOpenChallenges();
    return [...this.challenges.values()]
      .filter(
        (challenge) =>
          challenge.creatorId === userId || challenge.opponentId === userId,
      )
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit, 50, 100))
      .map((challenge) => this._challengeView(challenge));
  }

  async listAllChallenges({ status = null, limit = 100 } = {}) {
    await this.expireOpenChallenges();
    const filter = status && status !== 'all' ? String(status) : null;
    if (filter && !challenges.CHALLENGE_STATUSES.includes(filter)) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    return [...this.challenges.values()]
      .filter((challenge) => !filter || challenge.status === filter)
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, clampLimit(limit, 100, 500))
      .map((challenge) => this._challengeView(challenge));
  }

  async listChallengesByStatus(status) {
    return [...this.challenges.values()]
      .filter((challenge) => challenge.status === status)
      .map((challenge) => this._challengeView(challenge));
  }

  async acceptChallenge({ challengeId, userId, idempotencyKey }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const id = String(challengeId ?? '');
    const duplicate = this._findTransactionByKey(userId, key);
    if (duplicate) {
      if (duplicate.kind !== 'challenge_escrow' || duplicate.reference !== id) {
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      const existing = this.challenges.get(id);
      if (!existing || existing.acceptTxId !== duplicate.id) {
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      if (existing.status === 'cancelled' || existing.status === 'expired') {
        throw new ApiError('challenge_cancelled', 'Ce défi a été annulé', 409);
      }
      return {
        challenge: this._challengeView(existing),
        transaction: duplicate,
        balanceGNF: this.wallets.get(userId) ?? 0,
        duplicated: true,
      };
    }

    const challenge = this.challenges.get(id);
    if (!challenge) throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
    if (challenge.creatorId === userId) {
      throw new ApiError(
        'cannot_accept_own_challenge',
        'Vous ne pouvez pas accepter votre propre défi',
        409,
      );
    }
    if (challenge.status === 'open' && challenges.isExpired(challenge, this.clock())) {
      await this.expireOpenChallenges();
      throw new ApiError('challenge_expired', 'Ce défi a expiré', 409);
    }
    if (challenge.status !== 'open') {
      throw new ApiError('challenge_not_open', 'Ce défi n’est plus ouvert', 409);
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < challenge.stakeGNF) {
      throw new ApiError(
        'insufficient_funds',
        `Solde insuffisant (${challenge.stakeGNF} GNF requis)`,
      );
    }
    const now = new Date(this.clock());
    const transaction = this._memoryRecordTransaction({
      userId,
      kind: 'challenge_escrow',
      amountGNF: -challenge.stakeGNF,
      reference: challenge.id,
      idempotencyKey: key,
      now,
    });
    this.wallets.set(userId, balance - challenge.stakeGNF);
    challenge.opponentId = userId;
    challenge.status = 'playing';
    challenge.acceptedAt = now;
    challenge.acceptTxId = transaction.id;
    challenge.gameId = newId('game');
    return {
      challenge: this._challengeView(challenge),
      transaction,
      balanceGNF: this.wallets.get(userId) ?? 0,
      duplicated: false,
    };
  }

  async cancelChallenge({ challengeId, userId }) {
    this._requireUser(userId);
    const challenge = this.challenges.get(String(challengeId ?? ''));
    if (!challenge) throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
    if (challenge.creatorId !== userId) {
      throw new ApiError(
        'forbidden',
        'Seul le créateur peut annuler ce défi',
        403,
      );
    }
    if (challenge.status === 'open' && challenges.isExpired(challenge, this.clock())) {
      await this.expireOpenChallenges();
      throw new ApiError('challenge_expired', 'Ce défi a expiré', 409);
    }
    if (challenge.status !== 'open') {
      throw new ApiError('challenge_not_open', 'Ce défi n’est plus ouvert', 409);
    }
    const now = new Date(this.clock());
    const { transaction } = this._refundChallengeStake(
      challenge,
      userId,
      now,
    );
    challenge.status = 'cancelled';
    challenge.result = 'cancelled';
    challenge.finishedAt = now;
    challenge.payoutGNF = challenge.stakeGNF;
    challenge.payoutTxId = transaction.id;
    return {
      challenge: this._challengeView(challenge),
      transaction,
      refundedGNF: challenge.stakeGNF,
      balanceGNF: this.wallets.get(userId) ?? 0,
    };
  }

  async expireOpenChallenges({ now = this.clock() } = {}) {
    const at = new Date(now);
    let expired = 0;
    let refundedGNF = 0;
    for (const challenge of this.challenges.values()) {
      if (challenge.status !== 'open') continue;
      if (!challenges.isExpired(challenge, at.getTime())) continue;
      const { transaction, duplicated } = this._refundChallengeStake(
        challenge,
        challenge.creatorId,
        at,
      );
      challenge.status = 'expired';
      challenge.result = 'expired';
      challenge.finishedAt = at;
      challenge.payoutGNF = challenge.stakeGNF;
      challenge.payoutTxId = transaction.id;
      expired += 1;
      if (!duplicated) refundedGNF += challenge.stakeGNF;
    }
    return { expired, refundedGNF };
  }

  /** Compensation : la partie n'a pas pu démarrer, les deux mises sont rendues. */
  async refundAcceptedChallenge({ challengeId, gameId = null } = {}) {
    const challenge = this.challenges.get(String(challengeId ?? ''));
    if (!challenge) throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
    if (gameId && challenge.gameId && challenge.gameId !== gameId) {
      throw new ApiError(
        'challenge_game_mismatch',
        'Partie inattendue pour ce défi',
        409,
      );
    }
    if (challenge.status !== 'playing') {
      return {
        challenge: this._challengeView(challenge),
        refunds: [],
        refundedGNF: 0,
        duplicated: true,
      };
    }
    const now = new Date(this.clock());
    const refunds = [];
    for (const playerId of [challenge.creatorId, challenge.opponentId]) {
      if (!playerId) continue;
      const { transaction, duplicated } = this._refundChallengeStake(
        challenge,
        playerId,
        now,
      );
      if (!duplicated) {
        refunds.push({
          userId: playerId,
          amountGNF: challenge.stakeGNF,
          transactionId: transaction.id,
        });
      }
    }
    const refundedGNF = refunds.reduce((sum, item) => sum + item.amountGNF, 0);
    challenge.status = 'cancelled';
    challenge.result = 'cancelled';
    challenge.finishedAt = now;
    challenge.payoutGNF = refundedGNF;
    challenge.payoutTxId = refunds[0]?.transactionId ?? null;
    return {
      challenge: this._challengeView(challenge),
      refunds,
      refundedGNF,
      duplicated: false,
    };
  }

  /**
   * Règle un défi à la fin de sa partie d'échecs. Idempotent : rejouer le
   * même résultat ne crédite jamais deux fois. Renvoie `null` si la partie
   * n'est pas un défi (partie amicale).
   */
  async settleChallengeByGame({ gameId, result } = {}) {
    const id = String(gameId ?? '');
    let challenge = null;
    for (const item of this.challenges.values()) {
      if (item.gameId === id) {
        challenge = item;
        break;
      }
    }
    if (!challenge) return null;
    if (challenge.status === 'finished') {
      return {
        challenge: this._challengeView(challenge),
        transaction: challenge.payoutTxId
          ? this.transactions.get(challenge.payoutTxId) ?? null
          : null,
        refunds: [],
        duplicated: true,
      };
    }
    if (challenge.status !== 'playing') {
      return {
        challenge: this._challengeView(challenge),
        transaction: null,
        refunds: [],
        duplicated: true,
      };
    }
    const now = new Date(this.clock());
    const outcome = challenges.resultForGame(result, challenge);
    if (outcome.result === 'draw') {
      const refunds = [];
      let firstTransaction = null;
      for (const playerId of [challenge.creatorId, challenge.opponentId]) {
        if (!playerId) continue;
        const { transaction, duplicated } = this._refundChallengeStake(
          challenge,
          playerId,
          now,
        );
        if (!firstTransaction) firstTransaction = transaction;
        if (!duplicated) {
          refunds.push({
            userId: playerId,
            amountGNF: challenge.stakeGNF,
            transactionId: transaction.id,
          });
        }
      }
      challenge.status = 'finished';
      challenge.result = 'draw';
      challenge.winnerId = null;
      challenge.finishedAt = now;
      challenge.payoutGNF = refunds.reduce(
        (sum, item) => sum + item.amountGNF,
        0,
      );
      challenge.commissionGNF = 0;
      challenge.payoutTxId = firstTransaction?.id ?? null;
      return {
        challenge: this._challengeView(challenge),
        transaction: firstTransaction,
        refunds,
        duplicated: false,
      };
    }

    const winnerId = outcome.winnerId;
    const commission = challenges.commissionGNF(
      challenge.stakeGNF,
      challenge.commissionBps,
    );
    const payout = challenges.winnerPayoutGNF(
      challenge.stakeGNF,
      challenge.commissionBps,
    );
    const key = `challenge_payout:${challenge.id}:${winnerId}`;
    let transaction = this._findTransactionByKey(winnerId, key);
    if (!transaction) {
      transaction = this._memoryRecordTransaction({
        userId: winnerId,
        kind: 'challenge_payout',
        amountGNF: payout,
        reference: challenge.id,
        idempotencyKey: key,
        now,
      });
      this.wallets.set(winnerId, (this.wallets.get(winnerId) ?? 0) + payout);
    }
    challenge.status = 'finished';
    challenge.result = outcome.result;
    challenge.winnerId = winnerId;
    challenge.finishedAt = now;
    challenge.payoutGNF = payout;
    challenge.commissionGNF = commission;
    challenge.payoutTxId = transaction.id;
    return {
      challenge: this._challengeView(challenge),
      transaction,
      refunds: [],
      duplicated: false,
    };
  }

  // --- Concours de pronostics football (Lot 3) ----------------------------

  _contestMatchIds(contestId) {
    return this.pronosticContestMatches.get(contestId) ?? [];
  }

  _contestEffectiveStatus(contest, nowMs = this.clock()) {
    if (!contest) return null;
    if (
      contest.status === 'open' &&
      new Date(contest.closesAt).getTime() <= nowMs
    ) {
      return 'closed';
    }
    return contest.status;
  }

  _countPronosticEntries(contestId) {
    let count = 0;
    for (const entry of this.pronosticEntries.values()) {
      if (entry.contestId === contestId) count += 1;
    }
    return count;
  }

  _pronosticContestView(contest) {
    if (!contest) return null;
    const matches = this._contestMatchIds(contest.id)
      .map((matchId) => this.footballMatches.get(matchId))
      .filter(Boolean)
      .map((match) => this._presentFootballMatch(match));
    return {
      ...contest,
      status: this._contestEffectiveStatus(contest),
      entriesCount: this._countPronosticEntries(contest.id),
      matches,
    };
  }

  _pronosticEntryView(entry) {
    if (!entry) return null;
    const user = this.users.get(entry.userId);
    return {
      ...entry,
      displayName: user?.displayName ?? 'Joueur',
      phone: user?.phone ?? null,
    };
  }

  async createPronosticContest(input) {
    const fields = pronostics.validateContestInput(input, { now: this.clock() });
    for (const matchId of fields.matchIds) {
      const match = this.footballMatches.get(matchId);
      if (!match) {
        throw new ApiError('match_not_found', `Match inconnu : ${matchId}`, 404);
      }
      if (football.normalizeSport(match.sport) !== 'football') {
        throw new ApiError(
          'invalid_match',
          'Seuls les matchs de football peuvent figurer dans un concours de pronostics',
        );
      }
      if (match.status !== 'open') {
        throw new ApiError(
          'invalid_match',
          'Chaque match du concours doit être ouvert aux paris',
        );
      }
      if (new Date(match.startsAt).getTime() <= fields.closesAt.getTime()) {
        throw new ApiError(
          'invalid_match',
          'Chaque match doit débuter après la clôture du concours',
        );
      }
    }
    const now = new Date(this.clock());
    const id = newId('pronostic');
    const contest = {
      id,
      title: fields.title,
      description: fields.description,
      entryFeeGnf: fields.entryFeeGnf,
      prizePoolGnf: fields.prizePoolGnf,
      status: 'open',
      closesAt: fields.closesAt,
      createdAt: now,
      closedAt: null,
      settledAt: null,
      cancelledAt: null,
    };
    this.pronosticContests.set(id, contest);
    this.pronosticContestMatches.set(id, [...fields.matchIds]);
    return this._pronosticContestView(contest);
  }

  async listPronosticContests({
    status = null,
    limit = 50,
    includeCancelled = false,
  } = {}) {
    const filter = status && status !== 'all' ? String(status) : null;
    if (filter && !pronostics.PRONOSTIC_STATUSES.includes(filter)) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    let rows = [...this.pronosticContests.values()].map((contest) =>
      this._pronosticContestView(contest),
    );
    if (filter) {
      rows = rows.filter((contest) => contest.status === filter);
    } else if (!includeCancelled) {
      rows = rows.filter((contest) => contest.status !== 'cancelled');
    }
    const order = { open: 0, closed: 1, settled: 2, cancelled: 3 };
    rows.sort((a, b) => {
      const delta = (order[a.status] ?? 9) - (order[b.status] ?? 9);
      if (delta !== 0) return delta;
      if (a.status === 'open') {
        return new Date(a.closesAt).getTime() - new Date(b.closesAt).getTime();
      }
      return new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime();
    });
    return rows.slice(0, clampLimit(limit, 50, 100));
  }

  async getPronosticContest(contestId) {
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    return this._pronosticContestView(contest);
  }

  async enterPronosticContest({
    contestId,
    userId,
    predictions,
    idempotencyKey,
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);

    const previousByKey = [...this.pronosticEntries.values()].find(
      (entry) => entry.userId === userId && entry.idempotencyKey === key,
    );
    if (previousByKey) {
      if (previousByKey.contestId !== contest.id) {
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      return {
        contest: this._pronosticContestView(contest),
        entry: this._pronosticEntryView(previousByKey),
        transaction: previousByKey.transactionId
          ? this.transactions.get(previousByKey.transactionId) ?? null
          : null,
        balanceGNF: this.wallets.get(userId) ?? 0,
        duplicated: true,
      };
    }
    if (this._findTransactionByKey(userId, key)) {
      throw new ApiError(
        'idempotency_conflict',
        'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
        409,
      );
    }

    if (
      this._contestEffectiveStatus(contest) !== 'open' ||
      new Date(contest.closesAt).getTime() <= this.clock()
    ) {
      throw new ApiError(
        'contest_closed',
        'Les inscriptions à ce concours sont closes',
        409,
      );
    }
    const matchIds = this._contestMatchIds(contest.id);
    const normalized = pronostics.validatePredictions(predictions, matchIds);
    const already = [...this.pronosticEntries.values()].find(
      (entry) => entry.contestId === contest.id && entry.userId === userId,
    );
    if (already) {
      throw new ApiError(
        'already_entered',
        'Vous participez déjà à ce concours',
        409,
      );
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < contest.entryFeeGnf) {
      throw new ApiError(
        'insufficient_funds',
        `Solde insuffisant (${contest.entryFeeGnf} GNF requis)`,
      );
    }
    const now = new Date(this.clock());
    let transaction = null;
    if (contest.entryFeeGnf > 0) {
      transaction = this._memoryRecordTransaction({
        userId,
        kind: 'pronostic_entry',
        amountGNF: -contest.entryFeeGnf,
        reference: contest.id,
        idempotencyKey: key,
        now,
      });
      this.wallets.set(userId, balance - contest.entryFeeGnf);
      contest.prizePoolGnf += contest.entryFeeGnf;
    }
    const entry = {
      id: newId('pronostic_entry'),
      contestId: contest.id,
      userId,
      predictions: normalized,
      points: 0,
      correctCount: 0,
      rank: null,
      payoutGnf: 0,
      transactionId: transaction?.id ?? null,
      payoutTransactionId: null,
      idempotencyKey: key,
      createdAt: now,
    };
    this.pronosticEntries.set(entry.id, entry);
    return {
      contest: this._pronosticContestView(contest),
      entry: this._pronosticEntryView(entry),
      transaction,
      balanceGNF: this.wallets.get(userId) ?? 0,
      duplicated: false,
    };
  }

  async listMyPronosticEntries(userId, { limit = 50 } = {}) {
    this._requireUser(userId);
    return [...this.pronosticEntries.values()]
      .filter((entry) => entry.userId === userId)
      .sort((a, b) => new Date(b.createdAt) - new Date(a.createdAt))
      .slice(0, clampLimit(limit, 50, 100))
      .map((entry) => {
        const contest = this.pronosticContests.get(entry.contestId);
        return {
          ...this._pronosticEntryView(entry),
          contestStatus: contest
            ? this._contestEffectiveStatus(contest)
            : 'cancelled',
          contestTitle: contest?.title ?? 'Concours',
        };
      });
  }

  async getPronosticEntry({ contestId, userId } = {}) {
    const entry = [...this.pronosticEntries.values()].find(
      (item) => item.contestId === String(contestId ?? '') && item.userId === userId,
    );
    return entry ? this._pronosticEntryView(entry) : null;
  }

  async listPronosticEntries(contestId) {
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    return [...this.pronosticEntries.values()]
      .filter((entry) => entry.contestId === contest.id)
      .map((entry) => this._pronosticEntryView(entry))
      .sort((a, b) => {
        const ar = a.rank ?? Number.MAX_SAFE_INTEGER;
        const br = b.rank ?? Number.MAX_SAFE_INTEGER;
        if (ar !== br) return ar - br;
        if (b.points !== a.points) return b.points - a.points;
        const delta =
          new Date(a.createdAt).getTime() - new Date(b.createdAt).getTime();
        if (delta !== 0) return delta;
        return String(a.userId).localeCompare(String(b.userId));
      });
  }

  async closePronosticContest(contestId) {
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    if (contest.status === 'settled') {
      throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
    }
    if (contest.status === 'cancelled') {
      throw new ApiError('contest_cancelled', 'Concours annulé', 409);
    }
    if (contest.status === 'closed') {
      return { contest: this._pronosticContestView(contest), duplicated: true };
    }
    const now = new Date(this.clock());
    contest.status = 'closed';
    contest.closedAt = now;
    return { contest: this._pronosticContestView(contest), duplicated: false };
  }

  async closeDuePronosticContests({ now = this.clock() } = {}) {
    const at = new Date(now);
    let closed = 0;
    for (const contest of this.pronosticContests.values()) {
      if (contest.status !== 'open') continue;
      if (new Date(contest.closesAt).getTime() > at.getTime()) continue;
      contest.status = 'closed';
      contest.closedAt = at;
      closed += 1;
    }
    return { closed };
  }

  async settlePronosticContest(contestId) {
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    if (contest.status === 'settled') {
      throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
    }
    if (contest.status === 'cancelled') {
      throw new ApiError('contest_cancelled', 'Concours annulé', 409);
    }
    const nowMs = this.clock();
    const now = new Date(nowMs);
    if (new Date(contest.closesAt).getTime() > nowMs) {
      throw new ApiError(
        'contest_not_closed',
        'Le concours n’est pas encore clôturé',
        409,
      );
    }
    if (contest.status === 'open') {
      contest.status = 'closed';
      contest.closedAt = new Date(contest.closesAt);
    }
    const matchIds = this._contestMatchIds(contest.id);
    const results = [];
    const unresolved = [];
    for (const matchId of matchIds) {
      const match = this.footballMatches.get(matchId);
      if (!match) {
        unresolved.push(matchId);
        continue;
      }
      if (match.status === 'settled' || match.status === 'cancelled') {
        results.push({
          id: matchId,
          status: match.status,
          score: match.score ?? null,
        });
      } else {
        unresolved.push(matchId);
      }
    }
    if (unresolved.length > 0) {
      throw new ApiError(
        'matches_not_settled',
        `Tous les matchs ne sont pas réglés (${unresolved.length} restant(s))`,
        409,
      );
    }
    const settledResults = results.filter(
      (item) =>
        item.status === 'settled' && pronostics.matchOutcome(item.score),
    );
    if (settledResults.length === 0) {
      throw new ApiError(
        'no_settled_matches',
        'Aucun match n’a de résultat : annulez le concours pour rembourser les frais d’entrée',
        409,
      );
    }
    const rawEntries = [...this.pronosticEntries.values()].filter(
      (entry) => entry.contestId === contest.id,
    );
    const ranked = pronostics.rankEntries(
      rawEntries.map((entry) => this._pronosticEntryView(entry)),
      results,
    );
    const payouts = pronostics.computePayouts(contest.prizePoolGnf, ranked);
    for (const payout of payouts) {
      const entry = rawEntries.find((item) => item.id === payout.entryId);
      if (!entry || payout.amountGNF <= 0) continue;
      const key = `pronostic_prize:${contest.id}:${entry.userId}`;
      let transaction = this._findTransactionByKey(entry.userId, key);
      if (!transaction) {
        transaction = this._memoryRecordTransaction({
          userId: entry.userId,
          kind: 'pronostic_prize',
          amountGNF: payout.amountGNF,
          reference: contest.id,
          idempotencyKey: key,
          now,
        });
        this.wallets.set(
          entry.userId,
          (this.wallets.get(entry.userId) ?? 0) + payout.amountGNF,
        );
      }
      entry.payoutGnf = payout.amountGNF;
      entry.payoutTransactionId = transaction.id;
    }
    for (const item of ranked) {
      const entry = rawEntries.find((candidate) => candidate.id === item.id);
      if (!entry) continue;
      entry.points = item.points;
      entry.correctCount = item.correctCount;
      entry.rank = item.rank;
    }
    contest.status = 'settled';
    contest.settledAt = now;
    const totalPaidGNF = payouts.reduce(
      (sum, payout) => sum + payout.amountGNF,
      0,
    );
    return {
      contest: this._pronosticContestView(contest),
      payouts,
      entriesCount: rawEntries.length,
      totalPaidGNF,
      prizePoolGNF: contest.prizePoolGnf,
    };
  }

  async cancelPronosticContest(contestId) {
    const contest = this.pronosticContests.get(String(contestId ?? ''));
    if (!contest) throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    if (contest.status === 'settled') {
      throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
    }
    if (contest.status === 'cancelled') {
      throw new ApiError('contest_cancelled', 'Concours déjà annulé', 409);
    }
    const now = new Date(this.clock());
    const refunds = [];
    let refundedGNF = 0;
    for (const entry of this.pronosticEntries.values()) {
      if (entry.contestId !== contest.id) continue;
      if (contest.entryFeeGnf <= 0) continue;
      const paid = entry.transactionId
        ? this.transactions.get(entry.transactionId)
        : null;
      const amountGNF = paid ? Math.abs(paid.amountGNF) : contest.entryFeeGnf;
      if (amountGNF <= 0) continue;
      const key = `pronostic_refund:${contest.id}:${entry.userId}`;
      let transaction = this._findTransactionByKey(entry.userId, key);
      if (!transaction) {
        transaction = this._memoryRecordTransaction({
          userId: entry.userId,
          kind: 'pronostic_refund',
          amountGNF,
          reference: contest.id,
          idempotencyKey: key,
          now,
        });
        this.wallets.set(
          entry.userId,
          (this.wallets.get(entry.userId) ?? 0) + amountGNF,
        );
        refundedGNF += amountGNF;
        refunds.push({ userId: entry.userId, amountGNF, transactionId: transaction.id });
      }
    }
    contest.status = 'cancelled';
    contest.cancelledAt = now;
    return {
      contest: this._pronosticContestView(contest),
      refunds,
      refundedGNF,
    };
  }

  // --- Football (paris sportifs) -----------------------------------------

  _presentFootballMatch(match) {
    if (!match) return null;
    const now = this.clock();
    const liveOpen =
      match.status === 'live' && Boolean(match.liveBettingEnabled);
    return {
      ...match,
      bettingOpen:
        (match.status === 'open' && now < match.startsAt.getTime()) ||
        liveOpen,
    };
  }

  _findFootballBetByKey(userId, key) {
    const id = this.footballBetKeys.get(`${userId}:${key}`);
    return id ? this.footballBets.get(id) ?? null : null;
  }

  _findFootballComboByKey(userId, key) {
    const id = this.footballComboKeys.get(`${userId}:${key}`);
    return id ? this.footballComboBets.get(id) ?? null : null;
  }

  _footballComboPresentEntry(bet) {
    const matches = new Map();
    for (const leg of bet.legs) {
      const match = this.footballMatches.get(leg.matchId);
      if (match) matches.set(match.id, this._presentFootballMatch(match));
    }
    return { bet, match: null, matches };
  }

  /**
   * Clôture éventuelle d'un combiné en attente après résolution d'une jambe :
   * - une jambe perdue => combiné perdu immédiatement ;
   * - des jambes encore en attente => cote recalculée sans les jambes annulées ;
   * - toutes les jambes gagnées/annulées => gain sur les seules jambes gagnantes,
   *   ou remboursement de la mise si toutes les jambes ont été annulées.
   */
  _finalizeFootballCombo(bet, now, settledByMatchId) {
    if (bet.status !== 'pending') {
      return { settled: false, outcome: bet.status, payoutGNF: 0 };
    }
    if (bet.legs.some((leg) => leg.status === 'lost')) {
      bet.status = 'lost';
      bet.payoutGNF = 0;
      bet.netGNF = -bet.stakeGNF;
      bet.settledAt = now;
      bet.settledByMatchId = settledByMatchId;
      return { settled: true, outcome: 'lost', payoutGNF: 0 };
    }
    const active = bet.legs.filter((leg) => leg.status !== 'void');
    bet.oddsMilli = football.comboOddsMilli(active);
    if (bet.legs.some((leg) => leg.status === 'pending')) {
      return { settled: false, outcome: 'pending', payoutGNF: 0 };
    }
    const wonLegs = bet.legs.filter((leg) => leg.status === 'won');
    const balance = this.wallets.get(bet.userId) ?? 0;
    if (wonLegs.length === 0) {
      bet.oddsMilli = 1000;
      const balanceAfterGNF = balance + bet.stakeGNF;
      this.wallets.set(bet.userId, balanceAfterGNF);
      const transaction = {
        id: newId('tx'),
        userId: bet.userId,
        kind: 'football_bet',
        amountGNF: bet.stakeGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: 'football',
        idempotencyKey: `${bet.id}:refund`,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      bet.status = 'refunded';
      bet.payoutGNF = bet.stakeGNF;
      bet.netGNF = 0;
      bet.balanceAfterGNF = balanceAfterGNF;
      bet.payoutTransactionId = transaction.id;
      bet.settledAt = now;
      bet.settledByMatchId = settledByMatchId;
      return {
        settled: true,
        outcome: 'refunded',
        payoutGNF: bet.stakeGNF,
      };
    }
    const effectiveOddsMilli = football.comboOddsMilli(wonLegs);
    bet.oddsMilli = effectiveOddsMilli;
    const payout = football.footballPayoutGNF(bet.stakeGNF, effectiveOddsMilli);
    const balanceAfterGNF = balance + payout;
    this.wallets.set(bet.userId, balanceAfterGNF);
    const transaction = {
      id: newId('tx'),
      userId: bet.userId,
      kind: 'football_bet',
      amountGNF: payout,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'football',
      idempotencyKey: `${bet.id}:payout`,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    bet.status = 'won';
    bet.payoutGNF = payout;
    bet.netGNF = payout - bet.stakeGNF;
    bet.balanceAfterGNF = balanceAfterGNF;
    bet.payoutTransactionId = transaction.id;
    bet.settledAt = now;
    bet.settledByMatchId = settledByMatchId;
    return { settled: true, outcome: 'won', payoutGNF: payout };
  }

  _footballRefundSummary(matchId) {
    let refundedBets = 0;
    let refundedGNF = 0;
    let voidedComboLegs = 0;
    for (const bet of this.footballBets.values()) {
      if (bet.matchId !== matchId || bet.status !== 'refunded') continue;
      refundedBets += 1;
      refundedGNF += bet.stakeGNF;
    }
    for (const combo of this.footballComboBets.values()) {
      if (
        combo.legs.some(
          (leg) => leg.matchId === matchId && leg.status === 'void',
        )
      ) {
        voidedComboLegs += 1;
      }
      if (combo.settledByMatchId !== matchId || combo.status !== 'refunded') {
        continue;
      }
      refundedBets += 1;
      refundedGNF += combo.stakeGNF;
    }
    return { refundedBets, refundedGNF, voidedComboLegs };
  }

  _footballSettlementSummary(match) {
    let wonBets = 0;
    let lostBets = 0;
    let refundedBets = 0;
    let refundedGNF = 0;
    let totalPayoutGNF = 0;
    for (const bet of this.footballBets.values()) {
      if (bet.matchId !== match.id) continue;
      if (bet.status === 'won') {
        wonBets += 1;
        totalPayoutGNF += bet.payoutGNF;
      } else if (bet.status === 'lost') {
        lostBets += 1;
      } else if (bet.status === 'refunded') {
        refundedBets += 1;
        refundedGNF += bet.payoutGNF ?? bet.stakeGNF;
      }
    }
    for (const combo of this.footballComboBets.values()) {
      if (combo.settledByMatchId !== match.id) continue;
      if (combo.status === 'won') {
        wonBets += 1;
        totalPayoutGNF += combo.payoutGNF;
      } else if (combo.status === 'lost') {
        lostBets += 1;
      } else if (combo.status === 'refunded') {
        refundedBets += 1;
        refundedGNF += combo.payoutGNF ?? combo.stakeGNF;
      }
    }
    let voidedComboLegs = 0;
    for (const combo of this.footballComboBets.values()) {
      if (
        combo.legs.some(
          (leg) => leg.matchId === match.id && leg.status === 'void',
        )
      ) {
        voidedComboLegs += 1;
      }
    }
    return {
      match: this._presentFootballMatch(match),
      settledBets: wonBets + lostBets,
      wonBets,
      lostBets,
      refundedBets,
      refundedGNF,
      voidedComboLegs,
      totalPayoutGNF,
    };
  }

  async createFootballMatch(input = {}) {
    const fields = football.resolveMatchFields(input, { now: this.clock() });
    const now = new Date(this.clock());
    const match = {
      id: newId('match'),
      ...fields,
      status: 'open',
      live: null,
      source: null,
      externalId: null,
      aiManaged: false,
      score: null,
      halfTimeScore: null,
      createdAt: now,
      updatedAt: now,
      closedAt: null,
      settledAt: null,
      cancelledAt: null,
      cancelReason: null,
    };
    this.footballMatches.set(match.id, match);
    return this._presentFootballMatch(match);
  }

  /** Retrouve un match importé par sa source et son identifiant externe. */
  _findFootballMatchByExternal(source, externalId) {
    if (!source || !externalId) return null;
    for (const match of this.footballMatches.values()) {
      if (match.source === source && match.externalId === externalId) {
        return match;
      }
    }
    return null;
  }

  /**
   * Import idempotent d'un match venu du service IA (source externe) :
   * - inconnu → créé ouvert (ou en direct si `live` est fourni) ;
   * - ouvert → équipes, horaire et cotes sont actualisés ;
   * - en direct → l'état live est mis à jour ; un match réglé ou annulé
   *   n'est jamais rouvert.
   * `startsAt` peut être passé (match découvert en direct).
   */
  async importFootballMatch(input = {}) {
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du match invalides');
    }
    const source = football.normalizeSource(input.source);
    const externalId = football.normalizeExternalId(input.externalId);
    if (!source || !externalId) {
      throw new ApiError(
        'invalid_source',
        'Source et identifiant externe requis pour un match importé',
      );
    }
    const existing = this._findFootballMatchByExternal(source, externalId);
    const now = new Date(this.clock());
    if (
      existing &&
      input.sport !== undefined &&
      input.sport !== null &&
      football.normalizeSport(input.sport) !==
        football.normalizeSport(existing.sport)
    ) {
      throw new ApiError(
        'invalid_sport',
        'Le sport d’un match ne peut pas être modifié',
      );
    }
    const liveSport = football.normalizeSport(
      input.sport ?? existing?.sport ?? 'football',
    );
    const live =
      input.live === undefined || input.live === null
        ? null
        : football.normalizeLiveState(input.live, {
            now: this.clock(),
            sport: liveSport,
          });
    if (existing) {
      if (existing.status === 'open') {
        const fields = football.resolveMatchFields(input, {
          previous: existing,
          now: this.clock(),
          allowPastStartsAt: true,
          allowEmptyMarkets: true,
        });
        Object.assign(existing, fields);
      }
      if (live && existing.status !== 'settled' && existing.status !== 'cancelled') {
        for (const key of ['liveBettingEnabled', 'cashoutEnabled']) {
          if (input[key] !== undefined && typeof input[key] !== 'boolean') {
            throw new ApiError('invalid_body', `${key} doit valoir true ou false`);
          }
        }
        const scoreChanged = Boolean(
          existing.live &&
            (existing.live.homeGoals !== live.homeGoals ||
              existing.live.awayGoals !== live.awayGoals),
        );
        if (input.liveBettingEnabled !== undefined) {
          existing.liveBettingEnabled = input.liveBettingEnabled;
        } else if (scoreChanged) {
          existing.liveBettingEnabled = false;
        }
        if (input.cashoutEnabled !== undefined) {
          existing.cashoutEnabled = input.cashoutEnabled;
        }
        existing.status = 'live';
        existing.closedAt = existing.closedAt ?? now;
        existing.live = live;
      }
      existing.updatedAt = now;
      return { match: this._presentFootballMatch(existing), created: false };
    }
    const fields = football.resolveMatchFields(input, {
      now: this.clock(),
      allowPastStartsAt: true,
      allowEmptyMarkets: true,
    });
    let status = 'open';
    let closedAt = null;
    if (live) {
      status = 'live';
      closedAt = now;
    } else if (fields.startsAt.getTime() <= now.getTime()) {
      status = 'closed';
      closedAt = now;
    }
    const match = {
      id: newId('match'),
      ...fields,
      status,
      live,
      source,
      externalId,
      aiManaged: input.aiManaged !== false,
      score: null,
      halfTimeScore: null,
      createdAt: now,
      updatedAt: now,
      closedAt,
      settledAt: null,
      cancelledAt: null,
      cancelReason: null,
    };
    this.footballMatches.set(match.id, match);
    return { match: this._presentFootballMatch(match), created: true };
  }

  /**
   * Pousse le score en direct d'un match. Les paris live ne restent ouverts
   * que si `liveBettingEnabled` est actif ; tout changement de score les
   * suspend automatiquement, sauf réactivation explicite dans la requête.
   */
  async setFootballMatchLive(matchId, input = {}) {
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    if (match.status === 'settled') {
      throw new ApiError(
        'match_already_settled',
        'Ce match est déjà réglé',
        409,
      );
    }
    if (match.status === 'cancelled') {
      throw new ApiError('match_cancelled', 'Ce match a été annulé', 409);
    }
    for (const key of ['liveBettingEnabled', 'cashoutEnabled']) {
      if (input[key] !== undefined && typeof input[key] !== 'boolean') {
        throw new ApiError('invalid_body', `${key} doit valoir true ou false`);
      }
    }
    const now = new Date(this.clock());
    const live = football.normalizeLiveState(input, {
      now: this.clock(),
      sport: match.sport,
    });
    const scoreChanged = Boolean(
      match.live &&
        (match.live.homeGoals !== live.homeGoals ||
          match.live.awayGoals !== live.awayGoals),
    );
    if (input.liveBettingEnabled !== undefined) {
      match.liveBettingEnabled = input.liveBettingEnabled;
    } else if (scoreChanged) {
      match.liveBettingEnabled = false;
    }
    if (input.cashoutEnabled !== undefined) {
      match.cashoutEnabled = input.cashoutEnabled;
    }
    match.status = 'live';
    match.closedAt = match.closedAt ?? now;
    match.live = live;
    match.updatedAt = now;
    return { match: this._presentFootballMatch(match), duplicated: false };
  }

  async updateFootballMatch(matchId, input = {}) {
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    const body =
      input == null || typeof input !== 'object' || Array.isArray(input)
        ? {}
        : input;
    const live = match.status === 'live';
    if (match.status !== 'open' && !live) {
      throw new ApiError(
        'match_closed',
        'Seul un match ouvert aux paris peut être modifié',
        409,
      );
    }
    if (live) {
      // En direct, seuls les interrupteurs live/cashout sont modifiables :
      // équipes, horaire et marchés restent figés.
      const allowed = new Set(['liveBettingEnabled', 'cashoutEnabled']);
      if (Object.keys(body).some((key) => !allowed.has(key))) {
        throw new ApiError(
          'match_closed',
          'Seul un match ouvert aux paris peut être modifié',
          409,
        );
      }
    }
    const fields = football.resolveMatchFields(body, {
      previous: match,
      now: this.clock(),
    });
    if (live) {
      match.liveBettingEnabled = fields.liveBettingEnabled;
      match.cashoutEnabled = fields.cashoutEnabled;
    } else {
      Object.assign(match, fields);
    }
    match.updatedAt = new Date(this.clock());
    return this._presentFootballMatch(match);
  }

  async getFootballMatch(matchId) {
    return this._presentFootballMatch(
      this.footballMatches.get(String(matchId ?? '')),
    );
  }

  async listFootballMatches({
    status = null,
    limit = 50,
    sport = null,
    includeArchivedSettled = false,
  } = {}) {
    const filter = status && status !== 'all' ? String(status) : null;
    if (
      filter &&
      !['upcoming', 'open', 'closed', 'live', 'settled', 'cancelled'].includes(
        filter,
      )
    ) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    const sportFilter =
      sport && sport !== 'all' ? football.normalizeSport(sport) : null;
    const settledCutoff =
      filter === 'settled' && !includeArchivedSettled
        ? this.clock() - football.FOOTBALL_SETTLED_VISIBLE_MS
        : null;
    const matches = [...this.footballMatches.values()].filter((match) => {
      if (
        sportFilter &&
        football.normalizeSport(match.sport) !== sportFilter
      ) {
        return false;
      }
      if (filter === 'upcoming') {
        return match.status === 'open' || match.status === 'closed';
      }
      if (filter === 'settled') {
        if (match.status !== 'settled') return false;
        if (settledCutoff != null) {
          const at = (match.settledAt ?? match.updatedAt).getTime();
          if (at <= settledCutoff) return false;
        }
        return true;
      }
      return !filter || match.status === filter;
    });
    if (
      filter === 'upcoming' ||
      filter === 'open' ||
      filter === 'closed' ||
      filter === 'live'
    ) {
      matches.sort((a, b) => a.startsAt.getTime() - b.startsAt.getTime());
    } else if (filter === 'settled' || filter === 'cancelled') {
      const at = (entry) =>
        (entry.settledAt ?? entry.cancelledAt ?? entry.updatedAt).getTime();
      matches.sort((a, b) => at(b) - at(a));
    } else {
      matches.sort((a, b) => b.startsAt.getTime() - a.startsAt.getTime());
    }
    return matches
      .slice(0, clampLimit(limit, 50, 100))
      .map((match) => this._presentFootballMatch(match));
  }

  async closeFootballMatch(matchId) {
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    if (match.status === 'closed') {
      return { match: this._presentFootballMatch(match), duplicated: true };
    }
    if (match.status !== 'open') {
      throw new ApiError(
        'invalid_state',
        'Ce match ne peut plus être clôturé',
        409,
      );
    }
    const now = new Date(this.clock());
    match.status = 'closed';
    match.closedAt = now;
    match.updatedAt = now;
    return { match: this._presentFootballMatch(match), duplicated: false };
  }

  async placeFootballBet({
    userId,
    matchId,
    market,
    selection,
    amountGNF,
    idempotencyKey,
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const existing = this._findFootballBetByKey(userId, key);
    if (existing) {
      return {
        bet: existing,
        match: this._presentFootballMatch(
          this.footballMatches.get(existing.matchId),
        ),
        transaction: null,
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    if (!this._presentFootballMatch(match).bettingOpen) {
      throw new ApiError(
        'betting_closed',
        'Les paris sont fermés pour ce match',
        409,
      );
    }
    const isLive = match.status === 'live';
    const normalized = football.normalizeBetSelection(market, selection, {
      sport: match.sport,
    });
    const marketCode = normalized.market;
    const selectionCode = normalized.selection;
    const oddsKey = football.oddsKeyFor(marketCode, selectionCode);
    const oddsMilli = match.markets[marketCode]
      ? match.markets.oddsMilli[oddsKey]
      : null;
    if (oddsMilli == null) {
      throw new ApiError(
        'market_disabled',
        'Ce marché n’est pas proposé pour ce match',
      );
    }
    const stakeGNF = football.normalizeBetAmount(amountGNF);
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    const balanceAfterGNF = balance - stakeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'football_bet',
      amountGNF: -stakeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'football',
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const lineMilli = football.selectionLineMilliFor(
      match.markets,
      marketCode,
      selectionCode,
    );
    const bet = {
      id: newId('fbbet'),
      matchId: match.id,
      userId,
      market: marketCode,
      selection: selectionCode,
      selectionLabel: football.selectionLabel(
        { market: marketCode, selection: selectionCode, lineMilli },
        match,
      ),
      oddsMilli,
      lineMilli,
      stakeGNF,
      status: 'pending',
      payoutGNF: 0,
      netGNF: -stakeGNF,
      balanceAfterGNF,
      isLive,
      transactionId: transaction.id,
      payoutTransactionId: null,
      idempotencyKey: key,
      createdAt: now,
      settledAt: null,
    };
    this.footballBets.set(bet.id, bet);
    this.footballBetKeys.set(`${userId}:${key}`, bet.id);
    return {
      bet,
      match: this._presentFootballMatch(match),
      transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  /**
   * Enregistre un pari combiné : 2 à 8 sélections sur des matchs différents,
   * une seule mise débitée, cotes et libellés figés depuis l'état serveur.
   */
  async placeFootballCombo({
    userId,
    selections,
    amountGNF,
    idempotencyKey,
  }) {
    this._requireUser(userId);
    const key = normalizeIdempotencyKey(idempotencyKey);
    const existing = this._findFootballComboByKey(userId, key);
    if (existing) {
      return {
        ...this._footballComboPresentEntry(existing),
        transaction: null,
        balanceGNF: existing.balanceAfterGNF,
        duplicated: true,
      };
    }
    const normalized = football.normalizeComboSelections(selections);
    const stakeGNF = football.normalizeBetAmount(amountGNF);
    const legs = [];
    let comboIsLive = false;
    for (const [position, item] of normalized.entries()) {
      const match = this.footballMatches.get(item.matchId);
      if (!match) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      if (!this._presentFootballMatch(match).bettingOpen) {
        throw new ApiError(
          'betting_closed',
          'Les paris sont fermés pour ce match',
          409,
        );
      }
      if (match.status === 'live') comboIsLive = true;
      const checked = football.normalizeBetSelection(item.market, item.selection, {
        sport: match.sport,
      });
      const oddsKey = football.oddsKeyFor(checked.market, checked.selection);
      const oddsMilli = match.markets[checked.market]
        ? match.markets.oddsMilli[oddsKey]
        : null;
      if (oddsMilli == null) {
        throw new ApiError(
          'market_disabled',
          'Ce marché n’est pas proposé pour ce match',
        );
      }
      const lineMilli = football.selectionLineMilliFor(
        match.markets,
        checked.market,
        checked.selection,
      );
      legs.push({
        matchId: match.id,
        position,
        market: checked.market,
        selection: checked.selection,
        selectionLabel: football.selectionLabel(
          {
            market: checked.market,
            selection: checked.selection,
            lineMilli,
          },
          match,
        ),
        oddsMilli,
        lineMilli,
        status: 'pending',
        settledAt: null,
      });
    }
    const oddsMilli = football.comboOddsMilli(legs);
    if (oddsMilli > football.FOOTBALL_MAX_COMBO_ODDS_MILLI) {
      throw new ApiError(
        'combo_odds_too_high',
        'Cote combinée trop élevée (maximum 1000,00)',
        400,
      );
    }
    const balance = this.wallets.get(userId) ?? 0;
    if (balance < stakeGNF) {
      throw new ApiError('insufficient_funds', 'Solde insuffisant');
    }
    const balanceAfterGNF = balance - stakeGNF;
    this.wallets.set(userId, balanceAfterGNF);

    const now = new Date(this.clock());
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'football_bet',
      amountGNF: -stakeGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'football',
      idempotencyKey: key,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);

    const bet = {
      id: newId('fbcombo'),
      type: 'combo',
      userId,
      selectionLabel: football.comboSelectionLabel(legs.length),
      legs,
      oddsMilli,
      stakeGNF,
      status: 'pending',
      payoutGNF: 0,
      netGNF: -stakeGNF,
      balanceAfterGNF,
      isLive: comboIsLive,
      transactionId: transaction.id,
      payoutTransactionId: null,
      idempotencyKey: key,
      createdAt: now,
      settledAt: null,
      settledByMatchId: null,
    };
    this.footballComboBets.set(bet.id, bet);
    this.footballComboKeys.set(`${userId}:${key}`, bet.id);
    return {
      ...this._footballComboPresentEntry(bet),
      transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  async findFootballBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    return (
      this._findFootballBetByKey(userId, key) ??
      this._findFootballComboByKey(userId, key)
    );
  }

  async listFootballBetsByUser(userId, { limit = 50 } = {}) {
    const singles = [...this.footballBets.values()]
      .filter((bet) => bet.userId === userId)
      .map((bet) => ({
        bet,
        match: this._presentFootballMatch(
          this.footballMatches.get(bet.matchId),
        ),
      }));
    const combos = [...this.footballComboBets.values()]
      .filter((bet) => bet.userId === userId)
      .map((bet) => this._footballComboPresentEntry(bet));
    return [...singles, ...combos]
      .sort((a, b) => b.bet.createdAt.getTime() - a.bet.createdAt.getTime())
      .slice(0, clampLimit(limit, 50, 100));
  }

  async listFootballBetsByMatch(matchId, { limit = 200 } = {}) {
    const singles = [...this.footballBets.values()]
      .filter((bet) => bet.matchId === matchId)
      .map((bet) => ({
        bet,
        displayName: this.users.get(bet.userId)?.displayName ?? null,
      }));
    const combos = [...this.footballComboBets.values()]
      .filter((bet) => bet.legs.some((leg) => leg.matchId === matchId))
      .map((bet) => ({
        ...this._footballComboPresentEntry(bet),
        displayName: this.users.get(bet.userId)?.displayName ?? null,
      }));
    return [...singles, ...combos]
      .sort((a, b) => b.bet.createdAt.getTime() - a.bet.createdAt.getTime())
      .slice(0, clampLimit(limit, 200, 500));
  }

  async settleFootballMatch(
    matchId,
    { homeGoals, awayGoals, halfTimeHomeGoals, halfTimeAwayGoals } = {},
  ) {
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    if (match.status === 'cancelled') {
      throw new ApiError('match_cancelled', 'Ce match a été annulé', 409);
    }
    const score = football.validateScore(homeGoals, awayGoals, {
      sport: match.sport,
    });
    const halfTimeScore = football.normalizeHalfTimeScore(
      halfTimeHomeGoals,
      halfTimeAwayGoals,
      score,
      { sport: match.sport },
    );
    const settleOptions = { halfTimeScore };
    if (match.status === 'settled') {
      if (
        match.score &&
        match.score.homeGoals === score.homeGoals &&
        match.score.awayGoals === score.awayGoals
      ) {
        return { ...this._footballSettlementSummary(match), duplicated: true };
      }
      throw new ApiError(
        'match_already_settled',
        'Ce match est déjà réglé avec un autre score',
        409,
      );
    }
    const now = new Date(this.clock());
    let wonBets = 0;
    let lostBets = 0;
    let refundedBets = 0;
    let refundedGNF = 0;
    let totalPayoutGNF = 0;
    for (const bet of this.footballBets.values()) {
      if (bet.matchId !== matchId || bet.status !== 'pending') continue;
      const outcome = football.selectionOutcome(bet, score, settleOptions);
      if (outcome === 'won') {
        const payout = football.footballPayoutGNF(bet.stakeGNF, bet.oddsMilli);
        const balance = this.wallets.get(bet.userId) ?? 0;
        const balanceAfterGNF = balance + payout;
        this.wallets.set(bet.userId, balanceAfterGNF);
        const transaction = {
          id: newId('tx'),
          userId: bet.userId,
          kind: 'football_bet',
          amountGNF: payout,
          status: 'completed',
          operator: null,
          phoneNumber: null,
          reference: 'football',
          idempotencyKey: `${bet.id}:payout`,
          createdAt: now,
          settledAt: now,
        };
        this.transactions.set(transaction.id, transaction);
        bet.status = 'won';
        bet.payoutGNF = payout;
        bet.netGNF = payout - bet.stakeGNF;
        bet.balanceAfterGNF = balanceAfterGNF;
        bet.payoutTransactionId = transaction.id;
        bet.settledAt = now;
        wonBets += 1;
        totalPayoutGNF += payout;
      } else if (outcome === 'void') {
        // Push (handicap ou total sur la ligne) ou nul sur un pari remis à
        // zéro : la mise est remboursée, le pari est clos en « refunded ».
        const balance = this.wallets.get(bet.userId) ?? 0;
        const balanceAfterGNF = balance + bet.stakeGNF;
        this.wallets.set(bet.userId, balanceAfterGNF);
        const transaction = {
          id: newId('tx'),
          userId: bet.userId,
          kind: 'football_bet',
          amountGNF: bet.stakeGNF,
          status: 'completed',
          operator: null,
          phoneNumber: null,
          reference: 'football',
          idempotencyKey: `${bet.id}:refund`,
          createdAt: now,
          settledAt: now,
        };
        this.transactions.set(transaction.id, transaction);
        bet.status = 'refunded';
        bet.payoutGNF = bet.stakeGNF;
        bet.netGNF = 0;
        bet.balanceAfterGNF = balanceAfterGNF;
        bet.payoutTransactionId = transaction.id;
        bet.settledAt = now;
        refundedBets += 1;
        refundedGNF += bet.stakeGNF;
      } else {
        bet.status = 'lost';
        bet.payoutGNF = 0;
        bet.netGNF = -bet.stakeGNF;
        bet.settledAt = now;
        lostBets += 1;
      }
    }
    for (const combo of this.footballComboBets.values()) {
      const leg = combo.legs.find((entry) => entry.matchId === matchId);
      if (!leg || leg.status !== 'pending') continue;
      leg.status = football.selectionOutcome(leg, score, settleOptions);
      leg.settledAt = now;
      if (combo.status !== 'pending') continue;
      const result = this._finalizeFootballCombo(combo, now, matchId);
      if (!result.settled) continue;
      if (result.outcome === 'lost') {
        lostBets += 1;
      } else if (result.outcome === 'won') {
        wonBets += 1;
        totalPayoutGNF += result.payoutGNF;
      } else if (result.outcome === 'refunded') {
        refundedBets += 1;
        refundedGNF += result.payoutGNF;
      }
    }
    let voidedComboLegs = 0;
    for (const combo of this.footballComboBets.values()) {
      if (
        combo.legs.some(
          (leg) => leg.matchId === matchId && leg.status === 'void',
        )
      ) {
        voidedComboLegs += 1;
      }
    }
    match.status = 'settled';
    match.score = score;
    match.halfTimeScore = halfTimeScore;
    match.liveBettingEnabled = false;
    match.settledAt = now;
    match.updatedAt = now;
    return {
      match: this._presentFootballMatch(match),
      settledBets: wonBets + lostBets,
      wonBets,
      lostBets,
      refundedBets,
      refundedGNF,
      voidedComboLegs,
      totalPayoutGNF,
      duplicated: false,
    };
  }

  async cancelFootballMatch(matchId, { reason = null } = {}) {
    const match = this.footballMatches.get(String(matchId ?? ''));
    if (!match) throw new ApiError('match_not_found', 'Match inconnu', 404);
    if (match.status === 'settled') {
      throw new ApiError(
        'match_already_settled',
        'Un match réglé ne peut plus être annulé',
        409,
      );
    }
    const cancelReason = football.normalizeCancelReason(reason);
    if (match.status === 'cancelled') {
      return {
        match: this._presentFootballMatch(match),
        ...this._footballRefundSummary(match.id),
        duplicated: true,
      };
    }
    const now = new Date(this.clock());
    let refundedBets = 0;
    let refundedGNF = 0;
    for (const bet of this.footballBets.values()) {
      if (bet.matchId !== match.id || bet.status !== 'pending') continue;
      const balance = this.wallets.get(bet.userId) ?? 0;
      const balanceAfterGNF = balance + bet.stakeGNF;
      this.wallets.set(bet.userId, balanceAfterGNF);
      const transaction = {
        id: newId('tx'),
        userId: bet.userId,
        kind: 'football_bet',
        amountGNF: bet.stakeGNF,
        status: 'completed',
        operator: null,
        phoneNumber: null,
        reference: 'football',
        idempotencyKey: `${bet.id}:refund`,
        createdAt: now,
        settledAt: now,
      };
      this.transactions.set(transaction.id, transaction);
      bet.status = 'refunded';
      bet.payoutGNF = bet.stakeGNF;
      bet.netGNF = 0;
      bet.balanceAfterGNF = balanceAfterGNF;
      bet.payoutTransactionId = transaction.id;
      bet.settledAt = now;
      refundedBets += 1;
      refundedGNF += bet.stakeGNF;
    }
    for (const combo of this.footballComboBets.values()) {
      const leg = combo.legs.find((entry) => entry.matchId === match.id);
      if (!leg || leg.status !== 'pending') continue;
      leg.status = 'void';
      leg.settledAt = now;
      if (combo.status !== 'pending') continue;
      const result = this._finalizeFootballCombo(combo, now, match.id);
      if (result.outcome === 'refunded') {
        refundedBets += 1;
        refundedGNF += result.payoutGNF;
      }
    }
    let voidedComboLegs = 0;
    for (const combo of this.footballComboBets.values()) {
      if (
        combo.legs.some(
          (leg) => leg.matchId === match.id && leg.status === 'void',
        )
      ) {
        voidedComboLegs += 1;
      }
    }
    match.status = 'cancelled';
    match.liveBettingEnabled = false;
    match.cancelledAt = now;
    match.cancelReason = cancelReason;
    match.updatedAt = now;
    return {
      match: this._presentFootballMatch(match),
      refundedBets,
      refundedGNF,
      voidedComboLegs,
      duplicated: false,
    };
  }

  /**
   * Cashout d'un pari simple ou combiné en attente : le serveur seul calcule
   * l'offre à partir de l'état courant des matchs et crédite le portefeuille
   * dans une transaction `football_cashout`. Un second appel renvoie l'état
   * déjà encaissé (idempotent).
   */
  async cashoutFootballBet({ userId, betId, idempotencyKey } = {}) {
    this._requireUser(userId);
    const id = String(betId ?? '');
    const single = this.footballBets.get(id) ?? null;
    const combo = single ? null : this.footballComboBets.get(id) ?? null;
    const bet = single ?? combo;
    if (!bet || bet.userId !== userId) {
      throw new ApiError('bet_not_found', 'Pari inconnu', 404);
    }
    const rawKey =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    const key = rawKey.slice(0, 100);
    const present = (target) => {
      if (!single) return this._footballComboPresentEntry(target);
      return {
        bet: target,
        match: this._presentFootballMatch(
          this.footballMatches.get(target.matchId),
        ),
      };
    };
    if (bet.status === 'cashed_out') {
      const transaction = bet.payoutTransactionId
        ? this.transactions.get(bet.payoutTransactionId) ?? null
        : null;
      return {
        ...present(bet),
        transaction: transaction ?? null,
        balanceGNF: bet.balanceAfterGNF,
        duplicated: true,
      };
    }
    if (bet.status !== 'pending') {
      throw new ApiError(
        'bet_not_cashable',
        'Ce pari n’est plus en attente : cashout impossible',
        409,
      );
    }
    const match = single ? this.footballMatches.get(bet.matchId) ?? null : null;
    const matches = single
      ? null
      : new Map(
          bet.legs
            .map((leg) => this.footballMatches.get(leg.matchId))
            .filter(Boolean)
            .map((entry) => [entry.id, entry]),
        );
    const offer = football.cashoutOfferGNF({
      bet,
      match,
      matchesById: matches,
    });
    if (!offer) {
      throw new ApiError(
        'cashout_unavailable',
        'Le cashout n’est pas disponible pour ce pari',
        409,
      );
    }
    const now = new Date(this.clock());
    const balanceAfterGNF = (this.wallets.get(userId) ?? 0) + offer;
    this.wallets.set(userId, balanceAfterGNF);
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'football_cashout',
      amountGNF: offer,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: 'football',
      idempotencyKey: key ? `cashout:${bet.id}:${key}` : `cashout:${bet.id}`,
      createdAt: now,
      settledAt: now,
    };
    this.transactions.set(transaction.id, transaction);
    bet.status = 'cashed_out';
    bet.payoutGNF = offer;
    bet.netGNF = offer - bet.stakeGNF;
    bet.balanceAfterGNF = balanceAfterGNF;
    bet.payoutTransactionId = transaction.id;
    bet.settledAt = now;
    return {
      ...present(bet),
      transaction,
      balanceGNF: balanceAfterGNF,
      duplicated: false,
    };
  }

  // --- Codes promo et bonus d'inscription --------------------------------

  _presentPromo(promoCode) {
    if (!promoCode) return null;
    const now = this.clock();
    return {
      code: promoCode.code,
      amountGNF: promoCode.amountGNF,
      maxRedemptions: promoCode.maxRedemptions ?? null,
      redemptionCount: promoCode.redemptionCount ?? 0,
      active: Boolean(promoCode.active),
      expired: promo.isPromoExpired(promoCode, now),
      expiresAt: promoCode.expiresAt ?? null,
      createdAt: promoCode.createdAt,
      updatedAt: promoCode.updatedAt,
    };
  }

  async createPromoCode(input = {}) {
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du code promo invalides');
    }
    const amountGNF = promo.normalizePromoAmountGnf(input.amountGNF);
    const maxRedemptions = promo.normalizeMaxRedemptions(
      input.maxRedemptions,
    );
    const active =
      input.active === undefined ? true : promo.normalizePromoActive(input.active);
    const expiresAt = promo.normalizePromoExpiresAt(input.expiresAt, {
      now: this.clock(),
    });
    let code;
    if (input.code !== undefined && input.code !== null && input.code !== '') {
      code = promo.normalizePromoCode(input.code);
      if (this.promoCodes.has(code)) {
        throw new ApiError(
          'promo_exists',
          'Ce code promo existe déjà',
          409,
        );
      }
    } else {
      do {
        code = promo.generatePromoCode();
      } while (this.promoCodes.has(code));
    }
    const now = new Date(this.clock());
    const record = {
      code,
      amountGNF,
      maxRedemptions,
      redemptionCount: 0,
      active,
      expiresAt,
      createdAt: now,
      updatedAt: now,
    };
    this.promoCodes.set(code, record);
    return this._presentPromo(record);
  }

  async listPromoCodes() {
    return [...this.promoCodes.values()]
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
      .map((record) => this._presentPromo(record));
  }

  async updatePromoCode(rawCode, input = {}) {
    const code = promo.normalizePromoCode(rawCode);
    const record = this.promoCodes.get(code);
    if (!record) {
      throw new ApiError('promo_not_found', 'Code promo inconnu', 404);
    }
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du code promo invalides');
    }
    const next = { ...record };
    if (input.amountGNF !== undefined) {
      next.amountGNF = promo.normalizePromoAmountGnf(input.amountGNF);
    }
    if (input.maxRedemptions !== undefined) {
      next.maxRedemptions = promo.normalizeMaxRedemptions(
        input.maxRedemptions,
      );
    }
    if (input.active !== undefined) {
      next.active = promo.normalizePromoActive(input.active);
    }
    if (input.expiresAt !== undefined) {
      next.expiresAt = promo.normalizePromoExpiresAt(input.expiresAt, {
        now: this.clock(),
        allowPast: true,
      });
    }
    next.updatedAt = new Date(this.clock());
    this.promoCodes.set(code, next);
    return this._presentPromo(next);
  }

  async redeemPromoCode(userId, rawCode) {
    this._requireUser(userId);
    const code = promo.normalizePromoCode(rawCode);
    const record = this.promoCodes.get(code);
    if (!record) {
      throw new ApiError('promo_not_found', 'Code promo inconnu', 404);
    }
    const now = this.clock();
    if (!record.active) {
      throw new ApiError('promo_inactive', 'Ce code promo n’est plus actif', 409);
    }
    if (promo.isPromoExpired(record, now)) {
      throw new ApiError('promo_expired', 'Ce code promo a expiré', 409);
    }
    const redemptionKey = `${userId}:${code}`;
    if (this.promoRedemptions.has(redemptionKey)) {
      throw new ApiError(
        'promo_already_redeemed',
        'Vous avez déjà utilisé ce code promo',
        409,
      );
    }
    if (
      record.maxRedemptions != null &&
      record.redemptionCount >= record.maxRedemptions
    ) {
      throw new ApiError(
        'promo_exhausted',
        'Ce code promo a atteint son nombre maximal d’utilisations',
        409,
      );
    }
    const at = new Date(now);
    const balanceAfterGNF = (this.wallets.get(userId) ?? 0) + record.amountGNF;
    this.wallets.set(userId, balanceAfterGNF);
    const transaction = {
      id: newId('tx'),
      userId,
      kind: 'promo_code',
      amountGNF: record.amountGNF,
      status: 'completed',
      operator: null,
      phoneNumber: null,
      reference: code,
      idempotencyKey: `promo:${code}`,
      createdAt: at,
      settledAt: at,
    };
    this.transactions.set(transaction.id, transaction);
    this.promoRedemptions.set(redemptionKey, {
      id: newId('promo_redemption'),
      code,
      userId,
      amountGNF: record.amountGNF,
      transactionId: transaction.id,
      createdAt: at,
    });
    record.redemptionCount += 1;
    record.updatedAt = at;
    return {
      promo: this._presentPromo(record),
      transaction,
      balanceGNF: balanceAfterGNF,
    };
  }
}

// ---------------------------------------------------------------------------
// Implémentation PostgreSQL
// ---------------------------------------------------------------------------

async function withTransaction(pool, work) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await work(client);
    await client.query('COMMIT');
    return result;
  } catch (error) {
    try {
      await client.query('ROLLBACK');
    } catch {
      // Le rollback peut échouer si la connexion est morte : on remonte
      // l'erreur d'origine, plus utile.
    }
    throw error;
  } finally {
    client.release();
  }
}

class PostgresStore {
  constructor(
    pool,
    { requireKyc = false, jackpotRoll = null, challengeCommissionBps = null } = {},
  ) {
    this.pool = pool;
    this.requireKyc = requireKyc;
    this.jackpotRoll = jackpotRoll;
    this.challengeCommissionBps =
      challengeCommissionBps === null || challengeCommissionBps === undefined
        ? challenges.resolveCommissionBps()
        : challenges.resolveCommissionBps(challengeCommissionBps);
  }

  _mapTournament(row, players) {
    return {
      id: row.id,
      name: row.name,
      game: row.game,
      format: row.format,
      entryFeeGnf: Number(row.entry_fee_gnf),
      maxPlayers: row.max_players,
      rounds: row.rounds,
      moveTimeMs: row.move_time_ms,
      status: row.status,
      prizePoolGnf: Number(row.prize_pool_gnf),
      startsAt: row.starts_at,
      createdAt: row.created_at,
      players,
    };
  }

  async requestLoginCode(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const blocked = await this.pool.query(
      `select 1 from users u
         join player_blocks b on b.user_id = u.id
        where u.phone = $1`,
      [phone],
    );
    if (blocked.rowCount) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const last = await this.pool.query(
      'select created_at from login_codes where phone = $1 order by created_at desc limit 1',
      [phone],
    );
    if (last.rowCount && Date.now() - new Date(last.rows[0].created_at).getTime() < CODE_COOLDOWN_MS) {
      throw new ApiError('too_many_requests', 'Un code a déjà été envoyé, patientez une minute', 429);
    }
    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    await this.pool.query(
      'insert into login_codes (id, phone, code_hash, expires_at) values ($1, $2, $3, $4)',
      [newId('code'), phone, hashCode(phone, code), new Date(Date.now() + CODE_TTL_MS)],
    );
    return { phone, code };
  }

  /**
   * Vérifie et consomme un code de connexion sous verrou de ligne : le
   * compteur d'échecs ne peut pas être contourné par des requêtes simultanées.
   * Les échecs sont validés (commit) pour que le compteur soit conservé.
   * `column` n'est jamais une donnée externe (toujours 'phone' ou 'email').
   */
  async _verifyStoredLoginCode(column, address, code, errorStatus) {
    const result = await withTransaction(this.pool, async (client) => {
      const latest = await client.query(
        `select id, code_hash, attempts from login_codes
          where ${column} = $1 and consumed_at is null and expires_at > now()
          order by created_at desc limit 1
          for update`,
        [address],
      );
      if (!latest.rowCount) return { failure: 'invalid' };
      const candidate = latest.rows[0];
      if ((candidate.attempts ?? 0) >= MAX_CODE_ATTEMPTS) {
        return { failure: 'locked' };
      }
      if (!codeMatches(candidate.code_hash, address, String(code ?? '').trim())) {
        const nextAttempts = (candidate.attempts ?? 0) + 1;
        await client.query('update login_codes set attempts = $1 where id = $2', [
          nextAttempts,
          candidate.id,
        ]);
        return {
          failure: nextAttempts >= MAX_CODE_ATTEMPTS ? 'locked' : 'invalid',
        };
      }
      await client.query('update login_codes set consumed_at = now() where id = $1', [
        candidate.id,
      ]);
      return { ok: true };
    });
    if (result.failure === 'locked') throw codeLockedError();
    if (result.failure === 'invalid') {
      throw new ApiError('invalid_code', 'Code incorrect ou expiré', errorStatus);
    }
  }

  async verifyLoginCode(phoneRaw, code) {
    const phone = normalizePhone(phoneRaw);
    await this._verifyStoredLoginCode('phone', phone, code, 401);

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query('select * from users where phone = $1', [phone]);
      let user = existing.rows[0];
      if (user) {
        const blocked = await client.query(
          'select 1 from player_blocks where user_id = $1',
          [user.id],
        );
        if (blocked.rowCount) {
          throw new ApiError(
            'account_blocked',
            'Ce compte est bloqué. Contactez le support.',
            403,
          );
        }
      }
      if (!user) {
        const id = newId('user');
        await client.query(
          'insert into users (id, phone, display_name) values ($1, $2, $3)',
          [id, phone, displayNameFor(phone)],
        );
        await client.query('insert into wallets (user_id, balance_gnf) values ($1, 0)', [id]);
        await this._grantSignupBonus(client, id);
        const created = await client.query('select * from users where id = $1', [id]);
        user = created.rows[0];
      }
      const token = crypto.randomBytes(32).toString('hex');
      await client.query(
        'update users set auth_token = $1, auth_expires_at = $2 where id = $3',
        [hashAuthToken(token), new Date(Date.now() + SESSION_TTL_MS), user.id],
      );
      const wallet = await client.query('select balance_gnf from wallets where user_id = $1', [
        user.id,
      ]);
      return {
        userId: user.id,
        token,
        displayName: user.display_name,
        phone: user.phone ?? null,
        email: user.email ?? null,
        balanceGNF: Number(wallet.rows[0]?.balance_gnf ?? 0),
      };
    });
  }

  async requestEmailLoginCode(emailRaw) {
    const email = normalizeEmail(emailRaw);
    const blocked = await this.pool.query(
      `select 1 from users u
         join player_blocks b on b.user_id = u.id
        where u.email = $1`,
      [email],
    );
    if (blocked.rowCount) {
      throw new ApiError('account_blocked', 'Ce compte est bloqué. Contactez le support.', 403);
    }
    const last = await this.pool.query(
      'select created_at from login_codes where email = $1 order by created_at desc limit 1',
      [email],
    );
    if (last.rowCount && Date.now() - new Date(last.rows[0].created_at).getTime() < CODE_COOLDOWN_MS) {
      throw new ApiError('too_many_requests', 'Un code a déjà été envoyé, patientez une minute', 429);
    }
    const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
    await this.pool.query(
      'insert into login_codes (id, email, code_hash, expires_at) values ($1, $2, $3, $4)',
      [newId('code'), email, hashCode(email, code), new Date(Date.now() + CODE_TTL_MS)],
    );
    return { email, code };
  }

  async verifyEmailLoginCode(emailRaw, code) {
    const email = normalizeEmail(emailRaw);
    await this._verifyStoredLoginCode('email', email, code, 401);

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query('select * from users where email = $1', [email]);
      let user = existing.rows[0];
      if (user) {
        const blocked = await client.query(
          'select 1 from player_blocks where user_id = $1',
          [user.id],
        );
        if (blocked.rowCount) {
          throw new ApiError(
            'account_blocked',
            'Ce compte est bloqué. Contactez le support.',
            403,
          );
        }
      }
      if (!user) {
        const id = newId('user');
        await client.query(
          'insert into users (id, email, display_name) values ($1, $2, $3)',
          [id, email, displayNameForEmail(email)],
        );
        await client.query('insert into wallets (user_id, balance_gnf) values ($1, 0)', [id]);
        await this._grantSignupBonus(client, id);
        const created = await client.query('select * from users where id = $1', [id]);
        user = created.rows[0];
      }
      const token = crypto.randomBytes(32).toString('hex');
      await client.query(
        'update users set auth_token = $1, auth_expires_at = $2 where id = $3',
        [hashAuthToken(token), new Date(Date.now() + SESSION_TTL_MS), user.id],
      );
      const wallet = await client.query('select balance_gnf from wallets where user_id = $1', [
        user.id,
      ]);
      return {
        userId: user.id,
        token,
        displayName: user.display_name,
        email,
        phone: user.phone ?? null,
        balanceGNF: Number(wallet.rows[0]?.balance_gnf ?? 0),
      };
    });
  }

  /**
   * Session après vérification d'un jeton Firebase (e-mail + mot de passe).
   * La liaison se fait par UID Firebase, puis par e-mail ; un conflit d'UID
   * est refusé pour ne jamais partager un portefeuille entre deux identités.
   */
  async loginWithFirebase({ uid, email, displayName }) {
    const firebaseUid = String(uid ?? '').trim();
    if (!firebaseUid) {
      throw new ApiError('invalid_firebase_token', 'Jeton Firebase invalide', 401);
    }
    const address = normalizeEmail(email);

    return withTransaction(this.pool, async (client) => {
      let user = (
        await client.query(
          'select * from users where firebase_uid = $1 for update',
          [firebaseUid],
        )
      ).rows[0];

      if (!user) {
        user = (
          await client.query('select * from users where email = $1 for update', [
            address,
          ])
        ).rows[0];
        if (user) {
          if (user.firebase_uid && user.firebase_uid !== firebaseUid) {
            throw new ApiError(
              'firebase_account_conflict',
              'Cette adresse e-mail est déjà reliée à un autre compte Firebase.',
              403,
            );
          }
          await client.query(
            'update users set firebase_uid = $1 where id = $2',
            [firebaseUid, user.id],
          );
          user.firebase_uid = firebaseUid;
        }
      }

      if (user) {
        const blocked = await client.query(
          'select 1 from player_blocks where user_id = $1',
          [user.id],
        );
        if (blocked.rowCount) {
          throw new ApiError(
            'account_blocked',
            'Ce compte est bloqué. Contactez le support.',
            403,
          );
        }
      } else {
        const id = newId('user');
        const created = await client.query(
          `insert into users (id, email, display_name, firebase_uid)
           values ($1, $2, $3, $4)
           returning *`,
          [
            id,
            address,
            String(displayName ?? '').trim() || displayNameForEmail(address),
            firebaseUid,
          ],
        );
        user = created.rows[0];
        await client.query(
          'insert into wallets (user_id, balance_gnf) values ($1, 0)',
          [id],
        );
        await this._grantSignupBonus(client, id);
      }

      const token = crypto.randomBytes(32).toString('hex');
      await client.query(
        'update users set auth_token = $1, auth_expires_at = $2 where id = $3',
        [hashAuthToken(token), new Date(Date.now() + SESSION_TTL_MS), user.id],
      );
      const wallet = await client.query(
        'select balance_gnf from wallets where user_id = $1',
        [user.id],
      );
      return {
        userId: user.id,
        token,
        displayName: user.display_name,
        email: user.email ?? address,
        phone: user.phone ?? null,
        balanceGNF: Number(wallet.rows[0]?.balance_gnf ?? 0),
      };
    });
  }

  // --- Connexion par téléphone (Sakitoo SMS) et liaison d'identifiants ----

  _mapPhoneOtp(row) {
    if (!row) return null;
    const toDate = (value) =>
      value instanceof Date ? value : new Date(value);
    return {
      id: row.id,
      userId: row.user_id ?? null,
      purpose: row.purpose,
      phone: row.phone,
      provider: row.provider,
      providerOtpId: row.provider_otp_id,
      expiresAt: toDate(row.expires_at),
      consumedAt: row.consumed_at ? toDate(row.consumed_at) : null,
      createdAt: toDate(row.created_at),
    };
  }

  async findUserByPhone(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const result = await this.pool.query(
      `select u.id, u.phone, u.email, u.display_name, b.user_id as blocked_user_id
         from users u
         left join player_blocks b on b.user_id = u.id
        where u.phone = $1
        limit 1`,
      [phone],
    );
    if (!result.rowCount) return null;
    const row = result.rows[0];
    return {
      id: row.id,
      phone: row.phone ?? null,
      email: row.email ?? null,
      displayName: row.display_name,
      blocked: Boolean(row.blocked_user_id),
    };
  }

  async findUserByEmail(emailRaw) {
    const email = normalizeEmail(emailRaw);
    const result = await this.pool.query(
      `select u.id, u.phone, u.email, u.display_name, b.user_id as blocked_user_id
         from users u
         left join player_blocks b on b.user_id = u.id
        where u.email = $1
        limit 1`,
      [email],
    );
    if (!result.rowCount) return null;
    const row = result.rows[0];
    return {
      id: row.id,
      phone: row.phone ?? null,
      email: row.email ?? null,
      displayName: row.display_name,
      blocked: Boolean(row.blocked_user_id),
    };
  }

  async createPhoneOtpChallenge({
    userId = null,
    purpose,
    phone: phoneRaw,
    provider = 'sakitoo',
    providerOtpId,
    expiresAt,
  }) {
    const phone = normalizePhone(phoneRaw);
    return withTransaction(this.pool, async (client) => {
      // Un nouveau code remplace les précédents encore ouverts pour le même
      // usage et le même demandeur : un ancien code ne doit plus pouvoir
      // ouvrir de session, sans qu'un tiers puisse annuler un défi voisin.
      if (userId == null) {
        await client.query(
          `update phone_otps set consumed_at = now()
            where phone = $1 and purpose = $2
              and user_id is null and consumed_at is null`,
          [phone, purpose],
        );
      } else {
        await client.query(
          `update phone_otps set consumed_at = now()
            where phone = $1 and purpose = $2
              and user_id = $3 and consumed_at is null`,
          [phone, purpose, userId],
        );
      }
      const inserted = await client.query(
        `insert into phone_otps
           (id, user_id, purpose, phone, provider, provider_otp_id, expires_at)
         values ($1, $2, $3, $4, $5, $6, $7)
         returning *`,
        [
          newId('potp'),
          userId ?? null,
          purpose,
          phone,
          provider,
          String(providerOtpId ?? ''),
          expiresAt,
        ],
      );
      return this._mapPhoneOtp(inserted.rows[0]);
    });
  }

  async getPhoneOtpChallenge(id) {
    const result = await this.pool.query(
      'select * from phone_otps where id = $1',
      [String(id ?? '')],
    );
    return result.rowCount ? this._mapPhoneOtp(result.rows[0]) : null;
  }

  async latestPhoneOtpForPhone(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const result = await this.pool.query(
      `select * from phone_otps where phone = $1
        order by created_at desc limit 1`,
      [phone],
    );
    return result.rowCount ? this._mapPhoneOtp(result.rows[0]) : null;
  }

  async consumePhoneOtpChallenge(id) {
    const result = await this.pool.query(
      `update phone_otps set consumed_at = now()
        where id = $1 and consumed_at is null`,
      [String(id ?? '')],
    );
    return result.rowCount > 0;
  }

  async completePhoneLogin(phoneRaw) {
    const phone = normalizePhone(phoneRaw);
    const work = () =>
      withTransaction(this.pool, async (client) => {
        let user = (
          await client.query('select * from users where phone = $1 for update', [
            phone,
          ])
        ).rows[0];
        let isNewAccount = false;
        if (user) {
          const blocked = await client.query(
            'select 1 from player_blocks where user_id = $1',
            [user.id],
          );
          if (blocked.rowCount) throw accountBlockedError();
        } else {
          const id = newId('user');
          const created = await client.query(
            `insert into users (id, phone, display_name)
             values ($1, $2, $3)
             returning *`,
            [id, phone, displayNameFor(phone)],
          );
          user = created.rows[0];
          await client.query(
            'insert into wallets (user_id, balance_gnf) values ($1, 0)',
            [id],
          );
          await this._grantSignupBonus(client, id);
          isNewAccount = true;
        }
        const token = crypto.randomBytes(32).toString('hex');
        await client.query(
          'update users set auth_token = $1, auth_expires_at = $2 where id = $3',
          [hashAuthToken(token), new Date(Date.now() + SESSION_TTL_MS), user.id],
        );
        const wallet = await client.query(
          'select balance_gnf from wallets where user_id = $1',
          [user.id],
        );
        return {
          userId: user.id,
          token,
          displayName: user.display_name,
          phone: user.phone ?? null,
          email: user.email ?? null,
          balanceGNF: Number(wallet.rows[0]?.balance_gnf ?? 0),
          isNewAccount,
        };
      });
    try {
      return await work();
    } catch (error) {
      // Course entre deux premières connexions du même numéro : la seconde
      // retrouve le compte créé par la première.
      if (error?.code === '23505') return work();
      throw error;
    }
  }

  async linkPhoneToUser({ userId, phone: phoneRaw }) {
    const phone = normalizePhone(phoneRaw);
    try {
      return await withTransaction(this.pool, async (client) => {
        const found = await client.query(
          'select * from users where id = $1 for update',
          [userId],
        );
        const user = found.rows[0];
        if (!user) {
          throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
        }
        const blocked = await client.query(
          'select 1 from player_blocks where user_id = $1',
          [user.id],
        );
        if (blocked.rowCount) throw accountBlockedError();
        const owner = await client.query(
          'select id from users where phone = $1 and id <> $2',
          [phone, user.id],
        );
        if (owner.rowCount) {
          throw new ApiError(
            'phone_in_use',
            'Ce numéro est déjà associé à un autre compte.',
            409,
          );
        }
        if (user.phone && user.phone !== phone) {
          throw new ApiError(
            'phone_already_linked',
            'Un autre numéro est déjà associé à votre compte.',
            409,
          );
        }
        if (user.phone !== phone) {
          await client.query('update users set phone = $1 where id = $2', [
            phone,
            user.id,
          ]);
        }
        return { userId: user.id, phone, email: user.email ?? null };
      });
    } catch (error) {
      if (error?.code === '23505') {
        throw new ApiError(
          'phone_in_use',
          'Ce numéro est déjà associé à un autre compte.',
          409,
        );
      }
      throw error;
    }
  }

  async requestEmailLinkCode(userId, emailRaw) {
    const email = normalizeEmail(emailRaw);
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from users where id = $1 for update',
        [userId],
      );
      const user = found.rows[0];
      if (!user) {
        throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
      }
      const blocked = await client.query(
        'select 1 from player_blocks where user_id = $1',
        [user.id],
      );
      if (blocked.rowCount) throw accountBlockedError();
      if (user.email === email) {
        throw new ApiError(
          'email_already_linked',
          'Cette adresse e-mail est déjà associée à votre compte.',
          400,
        );
      }
      if (user.email) {
        throw new ApiError(
          'email_already_linked',
          'Une autre adresse e-mail est déjà associée à votre compte.',
          409,
        );
      }
      const owner = await client.query(
        'select id from users where email = $1 and id <> $2',
        [email, user.id],
      );
      if (owner.rowCount) {
        throw new ApiError(
          'email_in_use',
          'Cette adresse e-mail est déjà utilisée par un autre compte.',
          409,
        );
      }
      const last = await client.query(
        `select created_at from email_link_codes
          where user_id = $1 order by created_at desc limit 1`,
        [user.id],
      );
      if (
        last.rowCount &&
        Date.now() - new Date(last.rows[0].created_at).getTime() <
          CODE_COOLDOWN_MS
      ) {
        throw new ApiError(
          'too_many_requests',
          'Un code a déjà été envoyé, patientez une minute',
          429,
        );
      }
      await client.query(
        `update email_link_codes set consumed_at = now()
          where user_id = $1 and consumed_at is null`,
        [user.id],
      );
      const code = String(crypto.randomInt(0, 1000000)).padStart(6, '0');
      await client.query(
        `insert into email_link_codes
           (id, user_id, email, code_hash, expires_at)
         values ($1, $2, $3, $4, $5)`,
        [
          newId('elink'),
          user.id,
          email,
          hashCode(email, code),
          new Date(Date.now() + CODE_TTL_MS),
        ],
      );
      return { email, code };
    });
  }

  async verifyEmailLinkCode(userId, emailRaw, codeRaw) {
    const email = normalizeEmail(emailRaw);
    const code = String(codeRaw ?? '').trim();
    try {
      const result = await withTransaction(this.pool, async (client) => {
        const found = await client.query(
          'select * from users where id = $1 for update',
          [userId],
        );
        const user = found.rows[0];
        if (!user) {
          throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
        }
        const blocked = await client.query(
          'select 1 from player_blocks where user_id = $1',
          [user.id],
        );
        if (blocked.rowCount) throw accountBlockedError();
        if (user.email && user.email !== email) {
          throw new ApiError(
            'email_already_linked',
            'Une autre adresse e-mail est déjà associée à votre compte.',
            409,
          );
        }
        const latest = await client.query(
          `select id, code_hash, attempts from email_link_codes
            where user_id = $1 and email = $2
              and consumed_at is null and expires_at > now()
            order by created_at desc limit 1
            for update`,
          [user.id, email],
        );
        if (!latest.rowCount) {
          throw new ApiError('invalid_code', 'Code incorrect ou expiré', 400);
        }
        const candidate = latest.rows[0];
        if ((candidate.attempts ?? 0) >= MAX_CODE_ATTEMPTS) {
          // La transaction est validée : l'état verrouillé persiste.
          return { failure: 'locked' };
        }
        if (!codeMatches(candidate.code_hash, email, code)) {
          const nextAttempts = (candidate.attempts ?? 0) + 1;
          await client.query(
            'update email_link_codes set attempts = $1 where id = $2',
            [nextAttempts, candidate.id],
          );
          // Ne jamais lever ici : l'incrément doit être conservé (commit).
          return {
            failure: nextAttempts >= MAX_CODE_ATTEMPTS ? 'locked' : 'invalid',
          };
        }
        const owner = await client.query(
          'select id from users where email = $1 and id <> $2',
          [email, user.id],
        );
        if (owner.rowCount) {
          throw new ApiError(
            'email_in_use',
            'Cette adresse e-mail est déjà utilisée par un autre compte.',
            409,
          );
        }
        await client.query(
          'update email_link_codes set consumed_at = now() where id = $1',
          [candidate.id],
        );
        await client.query('update users set email = $1 where id = $2', [
          email,
          user.id,
        ]);
        return { userId: user.id, email };
      });
      if (result?.failure === 'locked') throw codeLockedError();
      if (result?.failure === 'invalid') {
        throw new ApiError('invalid_code', 'Code incorrect ou expiré', 400);
      }
      return result;
    } catch (error) {
      if (error?.code === '23505') {
        throw new ApiError(
          'email_in_use',
          'Cette adresse e-mail est déjà utilisée par un autre compte.',
          409,
        );
      }
      throw error;
    }
  }

  async findUserByToken(token) {
    if (!token) return null;
    const result = await this.pool.query(
      `select u.id, u.phone, u.email, u.display_name, w.balance_gnf, b.user_id as blocked_user_id
         from users u
         join wallets w on w.user_id = u.id
         left join player_blocks b on b.user_id = u.id
        where u.auth_token = $1
          and u.auth_expires_at > now()`,
      [hashAuthToken(token)],
    );
    if (!result.rowCount) return null;
    const row = result.rows[0];
    // Requête séparée plutôt qu'une sous-requête corrélée : compatible avec
    // PostgreSQL comme avec pg-mem, et l'index (user_id, submitted_at) suffit.
    const kyc = await this.pool.query(
      `select status, phone from kyc_submissions
        where user_id = $1
        order by submitted_at desc
        limit 1`,
      [row.id],
    );
    return {
      id: row.id,
      phone: row.phone ?? kyc.rows[0]?.phone ?? null,
      linkedPhone: row.phone ?? null,
      email: row.email ?? null,
      displayName: row.display_name,
      balanceGNF: Number(row.balance_gnf),
      kycStatus: kyc.rows[0]?.status ?? 'not_submitted',
      blocked: Boolean(row.blocked_user_id),
    };
  }

  async getWallet(userId) {
    const result = await this.pool.query('select balance_gnf from wallets where user_id = $1', [
      userId,
    ]);
    if (!result.rowCount) throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    return Number(result.rows[0].balance_gnf);
  }

  async listTransactions(userId, { limit = 50 } = {}) {
    const result = await this.pool.query(
      `select * from transactions where user_id = $1 order by created_at desc limit $2`,
      [userId, limit],
    );
    return result.rows.map((row) => ({
      id: row.id,
      userId: row.user_id,
      kind: row.kind,
      amountGNF: Number(row.amount_gnf),
      status: row.status,
      operator: row.operator,
      phoneNumber: row.phone_number,
      reference: row.reference,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
      settledAt: row.settled_at,
    }));
  }

  // --- Administration ----------------------------------------------------

  async listPlayers({ search = null, limit = 100 } = {}) {
    const needle = String(search ?? '').trim().toLowerCase();
    const values = [];
    let where = '';
    if (needle) {
      values.push(`%${needle}%`);
      where =
        'where (lower(u.phone) like $1 or lower(u.email) like $1 or lower(u.display_name) like $1 or lower(u.id) like $1)';
    }
    values.push(clampLimit(limit));
    const result = await this.pool.query(
      `select u.id, u.phone, u.email, u.display_name, u.created_at,
              coalesce(w.balance_gnf, 0) as balance_gnf,
              b.reason as blocked_reason, b.blocked_at
         from users u
         left join wallets w on w.user_id = u.id
         left join player_blocks b on b.user_id = u.id
         ${where}
        order by u.created_at desc
        limit $${values.length}`,
      values,
    );

    // Dernier dossier KYC par joueur, calculé en JavaScript pour rester
    // compatible avec pg-mem (pas de jointure latérale).
    const kyc = await this.pool.query(
      'select user_id, status, phone, submitted_at from kyc_submissions order by submitted_at asc',
    );
    const latestKyc = new Map();
    for (const row of kyc.rows) {
      latestKyc.set(row.user_id, { status: row.status, phone: row.phone });
    }

    return result.rows.map((row) => {
      const latest = latestKyc.get(row.id);
      return {
        id: row.id,
        phone: row.phone ?? latest?.phone ?? null,
        email: row.email ?? null,
        displayName: row.display_name,
        balanceGNF: Number(row.balance_gnf),
        kycStatus: latest?.status ?? 'not_submitted',
        blocked: row.blocked_at != null,
        blockedReason: row.blocked_reason ?? null,
        blockedAt: row.blocked_at ?? null,
        createdAt: row.created_at,
      };
    });
  }

  async setPlayerBlocked(userId, { blocked, reason = null } = {}) {
    const user = await this.pool.query('select id from users where id = $1', [userId]);
    if (!user.rowCount) {
      throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    }
    if (blocked) {
      await this.pool.query('delete from player_blocks where user_id = $1', [userId]);
      await this.pool.query(
        'insert into player_blocks (user_id, reason) values ($1, $2)',
        [userId, String(reason ?? '').trim().slice(0, 500) || null],
      );
    } else {
      await this.pool.query('delete from player_blocks where user_id = $1', [userId]);
    }
    const players = await this.listPlayers({ search: userId, limit: 1 });
    return players[0];
  }

  async getPlayer(userId) {
    const result = await this.pool.query(
      `select u.id, u.phone, u.email, u.display_name, u.created_at,
              coalesce(w.balance_gnf, 0) as balance_gnf,
              b.reason as blocked_reason, b.blocked_at
         from users u
         left join wallets w on w.user_id = u.id
         left join player_blocks b on b.user_id = u.id
        where u.id = $1`,
      [userId],
    );
    if (!result.rowCount) {
      throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    }
    const row = result.rows[0];
    const kyc = await this.pool.query(
      `select status, phone from kyc_submissions
        where user_id = $1
        order by submitted_at desc
        limit 1`,
      [userId],
    );
    return {
      id: row.id,
      phone: row.phone ?? kyc.rows[0]?.phone ?? null,
      email: row.email ?? null,
      displayName: row.display_name,
      balanceGNF: Number(row.balance_gnf),
      kycStatus: kyc.rows[0]?.status ?? 'not_submitted',
      blocked: row.blocked_at != null,
      blockedReason: row.blocked_reason ?? null,
      blockedAt: row.blocked_at ?? null,
      createdAt: row.created_at,
    };
  }

  async adjustPlayerBalance({
    userId,
    direction,
    amountGNF,
    reason,
    idempotencyKey = null,
  }) {
    if (direction !== 'credit' && direction !== 'debit') {
      throw new ApiError(
        'invalid_direction',
        'Sens de l’ajustement invalide (credit ou debit)',
      );
    }
    const amount = toGnf(amountGNF);
    const note = normalizeAdjustmentReason(reason);
    const key = normalizeAdjustmentKey(idempotencyKey);
    return withTransaction(this.pool, async (client) => {
      const duplicate = await this._findTransactionByKey(client, userId, key);
      const balance = await this._lockWallet(client, userId);
      if (duplicate) {
        return { transaction: duplicate, balanceGNF: balance, duplicated: true };
      }
      if (direction === 'debit' && balance < amount) {
        throw new ApiError(
          'insufficient_funds',
          'Solde insuffisant pour ce débit',
        );
      }
      const signed = direction === 'credit' ? amount : -amount;
      const balanceAfter = balance + signed;
      await client.query(
        'update wallets set balance_gnf = $1::bigint, updated_at = now() where user_id = $2',
        [balanceAfter, userId],
      );
      const inserted = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference,
            idempotency_key, settled_at)
         values ($1, $2, 'admin_adjustment', $3::bigint, 'completed', $4, $5, now())
         returning *`,
        [newId('tx'), userId, signed, note, key],
      );
      return {
        transaction: this._mapTransaction(inserted.rows[0]),
        balanceGNF: balanceAfter,
        duplicated: false,
      };
    });
  }

  async revokePlayerSessions(userId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select auth_token from users where id = $1 for update',
        [userId],
      );
      if (!found.rowCount) {
        throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
      }
      const revoked = Boolean(found.rows[0].auth_token);
      await client.query(
        'update users set auth_token = null, auth_expires_at = null where id = $1',
        [userId],
      );
      return { revoked };
    });
  }

  async getPlayerDetail(userId, { limit = 25 } = {}) {
    const player = await this.getPlayer(userId);
    const kycResult = await this.pool.query(
      `select k.*, u.phone as account_phone, u.email, u.display_name
         from kyc_submissions k
         join users u on u.id = k.user_id
        where k.user_id = $1
        order by k.submitted_at desc
        limit 10`,
      [userId],
    );
    const kycSubmissions = kycResult.rows.map((row) => this._mapKyc(row));
    const transactions = await this.listAllTransactions({ userId, limit });
    const footballBets = await this.listFootballBetsByUser(userId, { limit });
    const statsResult = await this.pool.query(
      `select count(*) as total_bets,
              coalesce(sum(case when status = 'pending' then 1 else 0 end), 0) as pending_bets,
              coalesce(sum(case when status = 'won' then 1 else 0 end), 0) as won_bets,
              coalesce(sum(case when status = 'lost' then 1 else 0 end), 0) as lost_bets,
              coalesce(sum(case when status = 'refunded' then 1 else 0 end), 0) as refunded_bets,
              coalesce(sum(stake_gnf), 0) as stakes,
              coalesce(sum(payout_gnf), 0) as payouts,
              coalesce(sum(net_gnf), 0) as net
         from (
           select status, stake_gnf, payout_gnf, net_gnf
             from football_bets where user_id = $1
           union all
           select status, stake_gnf, payout_gnf, net_gnf
             from football_combo_bets where user_id = $1
         ) football_all_bets`,
      [userId],
    );
    const row = statsResult.rows[0] ?? {};
    const footballStats = {
      totalBets: Number(row.total_bets ?? 0),
      pendingBets: Number(row.pending_bets ?? 0),
      wonBets: Number(row.won_bets ?? 0),
      lostBets: Number(row.lost_bets ?? 0),
      refundedBets: Number(row.refunded_bets ?? 0),
      stakesGNF: Number(row.stakes ?? 0),
      payoutsGNF: Number(row.payouts ?? 0),
      netGNF: Number(row.net ?? 0),
    };
    const games = await this.listPlayerGames(userId, { limit: 15 });
    return {
      player,
      kyc: kycSubmissions[0] ?? null,
      kycSubmissions,
      transactions,
      footballBets,
      footballStats,
      games,
    };
  }

  async listAllTransactions({ status = null, kind = null, userId = null, limit = 100 } = {}) {
    const values = [];
    const where = [];
    if (status) {
      values.push(status);
      where.push(`t.status = $${values.length}`);
    }
    if (kind) {
      values.push(kind);
      where.push(`t.kind = $${values.length}`);
    }
    if (userId) {
      values.push(userId);
      where.push(`t.user_id = $${values.length}`);
    }
    values.push(clampLimit(limit));
    const result = await this.pool.query(
      `select t.*, u.phone, u.display_name
         from transactions t
         join users u on u.id = t.user_id
         ${where.length ? `where ${where.join(' and ')}` : ''}
        order by t.created_at desc
        limit $${values.length}`,
      values,
    );
    return result.rows.map((row) => ({
      ...this._mapTransaction(row),
      phone: row.phone,
      displayName: row.display_name,
    }));
  }

  async getAdminStats() {
    const result = await this.pool.query(
      `select
         (select count(*) from users) as players,
         (select count(*) from tournaments where status in ('open', 'running')) as active_tournaments,
         (select count(*) from tournaments) as total_tournaments,
         (select count(*) from kyc_submissions where status = 'pending') as pending_kyc,
         (select count(*) from transactions where status = 'pending') as pending_transactions,
         (select count(*) from transactions where kind = 'withdrawal' and status = 'pending') as pending_withdrawals,
         (select count(*) from transactions where kind = 'deposit' and status = 'pending') as pending_deposits,
         (select coalesce(sum(amount_gnf), 0) from transactions where kind = 'deposit' and status = 'completed') as total_deposits,
         (select coalesce(sum(-amount_gnf), 0) from transactions where kind = 'withdrawal' and status = 'completed') as total_withdrawals,
         (select coalesce(sum(stake_gnf), 0) from casino_bets) as casino_stakes,
         (select coalesce(sum(payout_gnf), 0) from casino_bets) as casino_payouts,
         (select coalesce(sum(stake_gnf), 0) from aviator_bets where status <> 'refunded') as aviator_stakes,
         (select coalesce(sum(payout_gnf), 0) from aviator_bets where status <> 'refunded') as aviator_payouts,
         (select coalesce(sum(-amount_gnf), 0) from transactions where kind = 'entry_fee' and status = 'completed') as entry_fees,
         (select coalesce(sum(amount_gnf), 0) from transactions where kind = 'tournament_prize' and status = 'completed') as prizes_paid,
         (select coalesce(sum(-amount_gnf), 0) from transactions where kind = 'withdrawal' and status = 'pending') as pending_withdrawals_gnf,
         (select coalesce(sum(amount_gnf), 0) from transactions where kind = 'deposit' and status = 'pending') as pending_deposits_gnf`,
    );
    const row = result.rows[0] ?? {};
    const operatorsResult = await this.pool.query(
      `select operator, count(*) as count, coalesce(sum(amount_gnf), 0) as total
         from transactions
        where kind = 'deposit' and status = 'completed'
        group by operator`,
    );
    const operators = operatorsResult.rows
      .map((operator) => ({
        operator: operator.operator ?? 'Inconnu',
        depositsGNF: Number(operator.total),
        count: Number(operator.count),
      }))
      .sort((a, b) => b.depositsGNF - a.depositsGNF);

    const casinoStakesGNF =
      Number(row.casino_stakes) + Number(row.aviator_stakes ?? 0);
    const casinoPayoutsGNF =
      Number(row.casino_payouts) + Number(row.aviator_payouts ?? 0);
    const entryFeesGNF = Number(row.entry_fees);
    const prizesPaidGNF = Number(row.prizes_paid);
    const casinoRevenueGNF = casinoStakesGNF - casinoPayoutsGNF;
    return {
      players: Number(row.players),
      activeTournaments: Number(row.active_tournaments),
      totalTournaments: Number(row.total_tournaments),
      pendingKyc: Number(row.pending_kyc),
      pendingTransactions: Number(row.pending_transactions),
      pendingWithdrawals: Number(row.pending_withdrawals),
      pendingDeposits: Number(row.pending_deposits),
      pendingWithdrawalsGNF: Number(row.pending_withdrawals_gnf),
      pendingDepositsGNF: Number(row.pending_deposits_gnf),
      totalDepositsGNF: Number(row.total_deposits),
      totalWithdrawalsGNF: Number(row.total_withdrawals),
      casinoStakesGNF,
      casinoPayoutsGNF,
      casinoRevenueGNF,
      entryFeesGNF,
      prizesPaidGNF,
      totalVolumeGNF: casinoStakesGNF + entryFeesGNF,
      commissionGNF: casinoRevenueGNF + entryFeesGNF - prizesPaidGNF,
      operators,
    };
  }

  /**
   * Statistiques publiques réelles (mêmes règles que MemoryStore) : agrégats
   * sans donner accès aux comptes, et derniers gains abrégés.
   */
  async getPublicStats({ recentLimit = 6 } = {}) {
    const config = await this.getAppConfig();
    if (config.communityEnabled === false) {
      return {
        playersCount: 0,
        betsCount: 0,
        totalWonGNF: 0,
        activeTournaments: 0,
        recentWinners: [],
        generatedAt: new Date().toISOString(),
      };
    }
    const recentWinnersEnabled = config.recentWinnersEnabled !== false;
    const limit = clampLimit(recentLimit, 6, PUBLIC_WINNERS_LIMIT);
    const summary = await this.pool.query(
      `select
         (select count(*) from users) as players,
         (select count(*) from football_bets) as football_singles,
         (select count(*) from football_combo_bets) as football_combos,
         (select count(*) from casino_bets) as casino_bets,
         (select count(*) from aviator_bets where status <> 'refunded') as aviator_bets,
         (select count(*) from tournaments where status in ('open', 'running')) as active_tournaments,
         (select coalesce(sum(payout_gnf), 0) from football_bets
           where status in ('won', 'cashed_out') and payout_gnf > 0) as football_won,
         (select coalesce(sum(payout_gnf), 0) from football_combo_bets
           where status in ('won', 'cashed_out') and payout_gnf > 0) as combo_won,
         (select coalesce(sum(payout_gnf), 0) from casino_bets) as casino_won,
         (select coalesce(sum(payout_gnf), 0) from aviator_bets where status = 'won') as aviator_won,
         (select coalesce(sum(amount_gnf), 0) from transactions
           where kind = 'tournament_prize' and status = 'completed' and amount_gnf > 0) as prizes_won`,
    );
    const row = summary.rows[0] ?? {};
    const totalWonGNF =
      Number(row.football_won ?? 0) +
      Number(row.combo_won ?? 0) +
      Number(row.casino_won ?? 0) +
      Number(row.aviator_won ?? 0) +
      Number(row.prizes_won ?? 0);

    let recentWinners = [];
    if (recentWinnersEnabled) {
      const winnersResult = await this.pool.query(
        `select * from (
           select u.display_name, b.selection_label as label,
                  'football' as category, b.payout_gnf as amount,
                  coalesce(b.settled_at, b.created_at) as at
             from football_bets b
             join users u on u.id = b.user_id
            where b.status in ('won', 'cashed_out') and b.payout_gnf > 0
           union all
           select u.display_name, c.selection_label as label,
                  'football' as category, c.payout_gnf as amount,
                  coalesce(c.settled_at, c.created_at) as at
             from football_combo_bets c
             join users u on u.id = c.user_id
            where c.status in ('won', 'cashed_out') and c.payout_gnf > 0
           union all
           select u.display_name, cb.game as label,
                  'casino' as category, cb.payout_gnf as amount,
                  cb.created_at as at
             from casino_bets cb
             join users u on u.id = cb.user_id
            where cb.payout_gnf > cb.stake_gnf
           union all
           select u.display_name, 'Aviator' as label,
                  'casino' as category, ab.payout_gnf as amount,
                  coalesce(ab.settled_at, ab.created_at) as at
             from aviator_bets ab
             join users u on u.id = ab.user_id
            where ab.status = 'won' and ab.payout_gnf > 0
           union all
           select u.display_name, 'Tournoi d’échecs' as label,
                  'tournament' as category, t.amount_gnf as amount,
                  coalesce(t.settled_at, t.created_at) as at
             from transactions t
             join users u on u.id = t.user_id
            where t.kind = 'tournament_prize'
              and t.status = 'completed'
              and t.amount_gnf > 0
         ) recent
         order by at desc
         limit $1`,
        [limit],
      );
      recentWinners = winnersResult.rows.map((winner) => ({
        name: publicWinnerName(winner.display_name),
        label:
          winner.category === 'casino'
            ? publicCasinoLabel(winner.label)
            : winner.label,
        category: winner.category,
        amountGNF: Number(winner.amount),
        at: winner.at ? new Date(winner.at).toISOString() : null,
      }));
    }

    return {
      playersCount: Number(row.players ?? 0),
      betsCount:
        Number(row.football_singles ?? 0) +
        Number(row.football_combos ?? 0) +
        Number(row.casino_bets ?? 0) +
        Number(row.aviator_bets ?? 0),
      totalWonGNF,
      activeTournaments: Number(row.active_tournaments ?? 0),
      recentWinners,
      generatedAt: new Date().toISOString(),
    };
  }

  // --- Configuration globale de l'application joueur ----------------------

  _mapAppConfig(row) {
    let games = {};
    if (row?.games) {
      if (typeof row.games === 'string') {
        try {
          games = JSON.parse(row.games);
        } catch {
          games = {};
        }
      } else if (typeof row.games === 'object') {
        games = row.games;
      }
    }
    return {
      maintenanceEnabled: Boolean(row?.maintenance_enabled),
      maintenanceMessage:
        row?.maintenance_message || DEFAULT_MAINTENANCE_MESSAGE,
      announcement: row?.announcement || '',
      communityEnabled: row ? row.community_enabled !== false : true,
      recentWinnersEnabled: row ? row.recent_winners_enabled !== false : true,
      games: { ...defaultAppGames(), ...games },
      updatedAt: row?.updated_at ?? null,
      updatedBy: row?.updated_by ?? null,
    };
  }

  async getAppConfig() {
    const result = await this.pool.query(
      "select * from app_settings where id = 'default'",
    );
    if (!result.rowCount) {
      return { ...defaultAppConfig(), updatedAt: null, updatedBy: null };
    }
    return this._mapAppConfig(result.rows[0]);
  }

  async updateAppConfig(input, { updatedBy = null } = {}) {
    const current = await this.getAppConfig();
    const next = resolveAppConfig(input, current);
    const actor = updatedBy ? String(updatedBy).slice(0, 80) : null;
    const result = await this.pool.query(
      `insert into app_settings
         (id, maintenance_enabled, maintenance_message, announcement,
          community_enabled, recent_winners_enabled, games, updated_at, updated_by)
       values ('default', $1, $2, $3, $4, $5, $6::jsonb, now(), $7)
       on conflict (id) do update set
         maintenance_enabled = excluded.maintenance_enabled,
         maintenance_message = excluded.maintenance_message,
         announcement = excluded.announcement,
         community_enabled = excluded.community_enabled,
         recent_winners_enabled = excluded.recent_winners_enabled,
         games = excluded.games,
         updated_at = now(),
         updated_by = excluded.updated_by
       returning *`,
      [
        next.maintenanceEnabled,
        next.maintenanceMessage,
        next.announcement,
        next.communityEnabled !== false,
        next.recentWinnersEnabled !== false,
        JSON.stringify(next.games),
        actor,
      ],
    );
    return this._mapAppConfig(result.rows[0]);
  }

  // --- Publicités ---------------------------------------------------------

  _mapAd(row) {
    return adSummary({
      id: row.id,
      title: row.title,
      body: row.body,
      active: Boolean(row.active),
      sortOrder: Number(row.sort_order ?? 0),
      imageMime: row.image_mime ?? null,
      hasImage: Boolean(row.image_mime),
      createdAt: row.created_at ?? null,
      updatedAt: row.updated_at ?? null,
      updatedBy: row.updated_by ?? null,
    });
  }

  async listAds({ activeOnly = false } = {}) {
    const result = await this.pool.query(
      `select id, title, body, active, sort_order, image_mime,
              created_at, updated_at, updated_by
         from advertisements
         ${activeOnly ? 'where active = true' : ''}
         order by sort_order asc, created_at desc`,
    );
    return result.rows.map((row) => this._mapAd(row));
  }

  async getAd(adId) {
    const result = await this.pool.query(
      `select id, title, body, active, sort_order, image_mime,
              created_at, updated_at, updated_by
         from advertisements where id = $1`,
      [adId],
    );
    if (!result.rowCount) {
      throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    }
    return this._mapAd(result.rows[0]);
  }

  async createAd(input, { updatedBy = null } = {}) {
    const data = resolveAdInput(input, { create: true });
    const count = await this.pool.query(
      'select count(*) as total from advertisements',
    );
    if (Number(count.rows[0]?.total ?? 0) >= AD_MAX_COUNT) {
      throw new ApiError(
        'too_many_ads',
        `Nombre maximal de publicités atteint (${AD_MAX_COUNT})`,
        409,
      );
    }
    const actor = updatedBy ? String(updatedBy).slice(0, 80) : null;
    const result = await this.pool.query(
      `insert into advertisements
         (id, title, body, active, sort_order, image_mime, image_data,
          created_at, updated_at, updated_by)
       values ($1, $2, $3, $4, $5, $6, $7, now(), now(), $8)
       returning id, title, body, active, sort_order, image_mime,
                 created_at, updated_at, updated_by`,
      [
        newId('ad'),
        data.title,
        data.body,
        data.active !== false,
        data.sortOrder ?? 0,
        data.imageMime ?? null,
        data.imageBase64 ?? null,
        actor,
      ],
    );
    return this._mapAd(result.rows[0]);
  }

  async updateAd(adId, input, { updatedBy = null } = {}) {
    const existing = await this.pool.query(
      'select id from advertisements where id = $1',
      [adId],
    );
    if (!existing.rowCount) {
      throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    }
    const data = resolveAdInput(input, { create: false });
    if (Object.keys(data).length === 0) {
      throw new ApiError('invalid_ad', 'Aucune modification fournie');
    }
    const values = [];
    const sets = [];
    const push = (column, value) => {
      values.push(value);
      sets.push(`${column} = $${values.length}`);
    };
    if (data.title !== undefined) push('title', data.title);
    if (data.body !== undefined) push('body', data.body);
    if (data.active !== undefined) push('active', data.active);
    if (data.sortOrder !== undefined) push('sort_order', data.sortOrder);
    if (data.imageMime) {
      push('image_mime', data.imageMime);
      push('image_data', data.imageBase64);
    } else if (data.removeImage) {
      sets.push('image_mime = null');
      sets.push('image_data = null');
    }
    push('updated_at', new Date());
    values.push(updatedBy ? String(updatedBy).slice(0, 80) : null);
    sets.push(`updated_by = $${values.length}`);
    values.push(adId);
    const result = await this.pool.query(
      `update advertisements set ${sets.join(', ')}
        where id = $${values.length}
        returning id, title, body, active, sort_order, image_mime,
                  created_at, updated_at, updated_by`,
      values,
    );
    return this._mapAd(result.rows[0]);
  }

  async deleteAd(adId) {
    const result = await this.pool.query(
      `delete from advertisements where id = $1
        returning id, title, body, active, sort_order, image_mime,
                  created_at, updated_at, updated_by`,
      [adId],
    );
    if (!result.rowCount) {
      throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    }
    return this._mapAd(result.rows[0]);
  }

  async getAdImage(adId, { activeOnly = false } = {}) {
    const result = await this.pool.query(
      'select image_mime, image_data, active from advertisements where id = $1',
      [adId],
    );
    const row = result.rows[0];
    if (
      !row ||
      (activeOnly && !row.active) ||
      !row.image_mime ||
      !row.image_data
    ) {
      throw new ApiError('ad_not_found', 'Publicité inconnue', 404);
    }
    return {
      mimeType: row.image_mime,
      data: Buffer.from(row.image_data, 'base64'),
    };
  }

  // --- Journal d'audit ----------------------------------------------------

  async recordAdminAudit({
    actor,
    action,
    targetType = null,
    targetId = null,
    method,
    path,
    statusCode,
    details = null,
    ip = null,
    userAgent = null,
  }) {
    const id = newId('audit');
    const result = await this.pool.query(
      `insert into admin_audit_log
         (id, actor, action, target_type, target_id, method, path,
          status_code, details, ip, user_agent)
       values ($1, $2, $3, $4, $5, $6, $7, $8::int, $9::jsonb, $10, $11)
       returning created_at`,
      [
        id,
        String(actor ?? 'admin').trim().slice(0, 80) || 'admin',
        String(action ?? '').trim().slice(0, 80),
        targetType ? String(targetType).slice(0, 40) : null,
        targetId ? String(targetId).slice(0, 120) : null,
        String(method ?? 'GET').toUpperCase().slice(0, 10),
        String(path ?? '').slice(0, 300),
        Number.isInteger(Number(statusCode)) ? Number(statusCode) : 0,
        details == null ? null : JSON.stringify(details),
        ip ? String(ip).slice(0, 80) : null,
        userAgent ? String(userAgent).slice(0, 300) : null,
      ],
    );
    return {
      id,
      actor: String(actor ?? 'admin').trim().slice(0, 80) || 'admin',
      action: String(action ?? '').trim().slice(0, 80),
      targetType: targetType ? String(targetType).slice(0, 40) : null,
      targetId: targetId ? String(targetId).slice(0, 120) : null,
      method: String(method ?? 'GET').toUpperCase().slice(0, 10),
      path: String(path ?? '').slice(0, 300),
      statusCode: Number(statusCode) || 0,
      details: details ?? null,
      ip: ip ? String(ip).slice(0, 80) : null,
      userAgent: userAgent ? String(userAgent).slice(0, 300) : null,
      createdAt: result.rows[0]?.created_at ?? new Date(),
    };
  }

  async listAdminAudit({
    action = null,
    targetType = null,
    targetId = null,
    limit = 100,
    before = null,
  } = {}) {
    const values = [];
    const conditions = [];
    if (action) {
      values.push(action);
      conditions.push(`action = $${values.length}`);
    }
    if (targetType) {
      values.push(targetType);
      conditions.push(`target_type = $${values.length}`);
    }
    if (targetId) {
      values.push(targetId);
      conditions.push(`target_id = $${values.length}`);
    }
    const beforeDate = before ? new Date(before) : null;
    if (beforeDate && !Number.isNaN(beforeDate.getTime())) {
      values.push(beforeDate.toISOString());
      conditions.push(`created_at < $${values.length}::timestamptz`);
    }
    values.push(clampLimit(limit, 100, ADMIN_AUDIT_MAX_LIMIT));
    const result = await this.pool.query(
      `select *
         from admin_audit_log
        ${conditions.length ? `where ${conditions.join(' and ')}` : ''}
        order by created_at desc, id desc
        limit $${values.length}`,
      values,
    );
    return result.rows.map((row) => this._mapAdminAudit(row));
  }

  _mapAdminAudit(row) {
    let details = row.details ?? null;
    if (typeof details === 'string') {
      try {
        details = JSON.parse(details);
      } catch {
        details = null;
      }
    }
    return {
      id: row.id,
      actor: row.actor,
      action: row.action,
      targetType: row.target_type ?? null,
      targetId: row.target_id ?? null,
      method: row.method,
      path: row.path,
      statusCode: Number(row.status_code),
      details,
      ip: row.ip ?? null,
      userAgent: row.user_agent ?? null,
      createdAt: row.created_at,
    };
  }

  async placeCasinoBet({
    userId,
    amountGNF,
    payoutGNF,
    game,
    details,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    const stakeGNF = toGnf(amountGNF);
    const payout = Number(payoutGNF);
    if (!Number.isSafeInteger(payout) || payout < 0) {
      throw new ApiError('invalid_payout', 'Gain invalide');
    }
    const key = normalizeIdempotencyKey(idempotencyKey);
    const gameCode = String(game ?? '').trim();
    if (!gameCode) throw new ApiError('invalid_game', 'Jeu inconnu');

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query(
        'select * from casino_bets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (existing.rowCount) {
        const bet = this._mapCasinoBet(existing.rows[0]);
        const transaction = await client.query(
          'select * from transactions where id = $1',
          [bet.transactionId],
        );
        const jackpotTransaction = await this._findJackpotTransaction(
          client,
          userId,
          key,
        );
        return {
          bet,
          transaction: transaction.rowCount
            ? this._mapTransaction(transaction.rows[0])
            : null,
          jackpot: bet.details?.jackpot ?? null,
          jackpotTransaction,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }

      const balance = await this._lockWallet(client, userId);
      if (balance < stakeGNF) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }

      const jp = await this._applyJackpotTx(client, {
        userId,
        stakeGNF,
        game: gameCode,
        key,
        enabled: jackpotEnabled,
      });
      const jackpotPrizeGNF = jp.jackpot?.prizeGNF ?? 0;
      const netGNF = payout - stakeGNF;
      const balanceAfterGNF = balance + netGNF + jackpotPrizeGNF;
      await client.query(
        `update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
          where user_id = $2`,
        [netGNF + jackpotPrizeGNF, userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', $4, $5, now())
         returning *`,
        [transactionId, userId, netGNF, gameCode, key],
      );

      const storedDetails = { ...(details ?? {}) };
      if (jp.jackpot) storedDetails.jackpot = jp.jackpot;
      const betId = newId('bet');
      const insertedBet = await client.query(
        `insert into casino_bets
           (id, user_id, game, stake_gnf, payout_gnf, net_gnf, balance_after_gnf,
            details, transaction_id, idempotency_key)
         values ($1, $2, $3, $4::bigint, $5::bigint, $6::bigint, $7::bigint,
                 $8::jsonb, $9, $10)
         returning *`,
        [
          betId,
          userId,
          gameCode,
          stakeGNF,
          payout,
          netGNF,
          balanceAfterGNF,
          JSON.stringify(storedDetails),
          transactionId,
          key,
        ],
      );

      return {
        bet: this._mapCasinoBet(insertedBet.rows[0]),
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        jackpot: jp.jackpot,
        jackpotTransaction: jp.transaction,
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  /**
   * Ouvre une manche de Mines : verrouille le portefeuille, refuse une seconde
   * manche active, débite la mise et écrit la ligne `transactions` dans la
   * même transaction SQL.
   */
  async startMinesRound({
    userId,
    amountGNF,
    details,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    const stakeGNF = toGnf(amountGNF);
    const key = normalizeIdempotencyKey(idempotencyKey);

    return withTransaction(this.pool, async (client) => {
      const balance = await this._lockWallet(client, userId);

      const existing = await client.query(
        'select * from casino_bets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (existing.rowCount) {
        const bet = this._mapCasinoBet(existing.rows[0]);
        const transaction = await client.query(
          'select * from transactions where id = $1',
          [bet.transactionId],
        );
        const jackpotTransaction = await this._findJackpotTransaction(
          client,
          userId,
          key,
        );
        return {
          bet,
          transaction: transaction.rowCount
            ? this._mapTransaction(transaction.rows[0])
            : null,
          jackpot: bet.details?.jackpot ?? null,
          jackpotTransaction,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }

      const minesRows = await client.query(
        "select id, details from casino_bets where user_id = $1 and game = 'mines'",
        [userId],
      );
      for (const row of minesRows.rows) {
        let stored = row.details;
        if (typeof stored === 'string') {
          try {
            stored = JSON.parse(stored);
          } catch (_) {
            stored = {};
          }
        }
        if (stored && stored.status === 'active') {
          throw new ApiError(
            'active_round_exists',
            'Une manche de Mines est déjà en cours',
            409,
          );
        }
      }

      if (balance < stakeGNF) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }
      const jp = await this._applyJackpotTx(client, {
        userId,
        stakeGNF,
        game: 'mines',
        key,
        enabled: jackpotEnabled,
      });
      const jackpotPrizeGNF = jp.jackpot?.prizeGNF ?? 0;
      const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
      await client.query(
        `update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
          where user_id = $2`,
        [-stakeGNF + jackpotPrizeGNF, userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'mines', $4, now())
         returning *`,
        [transactionId, userId, -stakeGNF, key],
      );

      const storedDetails = { ...(details ?? {}) };
      if (jp.jackpot) storedDetails.jackpot = jp.jackpot;
      const betId = newId('bet');
      const insertedBet = await client.query(
        `insert into casino_bets
           (id, user_id, game, stake_gnf, payout_gnf, net_gnf, balance_after_gnf,
            details, transaction_id, idempotency_key)
         values ($1, $2, 'mines', $3::bigint, 0, $4::bigint, $5::bigint,
                 $6::jsonb, $7, $8)
         returning *`,
        [
          betId,
          userId,
          stakeGNF,
          -stakeGNF,
          balanceAfterGNF,
          JSON.stringify(storedDetails),
          transactionId,
          key,
        ],
      );

      return {
        bet: this._mapCasinoBet(insertedBet.rows[0]),
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        jackpot: jp.jackpot,
        jackpotTransaction: jp.transaction,
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  async getActiveMinesRound(userId) {
    const result = await this.pool.query(
      "select * from casino_bets where user_id = $1 and game = 'mines' order by created_at desc",
      [userId],
    );
    for (const row of result.rows) {
      const bet = this._mapCasinoBet(row);
      if (bet.details?.status === 'active') return bet;
    }
    return null;
  }

  /**
   * Applique une transition atomique à une manche : verrouille le portefeuille
   * puis la ligne `casino_bets` (`for update`), appelle `resolve` sur une copie
   * du pari et crédite l'éventuel gain avec sa ligne `transactions`.
   */
  async mutateCasinoBet({ userId, betId, resolve }) {
    return withTransaction(this.pool, async (client) => {
      const balance = await this._lockWallet(client, userId);
      const found = await client.query(
        'select * from casino_bets where id = $1 and user_id = $2 for update',
        [betId, userId],
      );
      if (!found.rowCount) {
        throw new ApiError('round_not_found', 'Manche introuvable', 404);
      }
      const bet = this._mapCasinoBet(found.rows[0]);
      const plan = resolve(bet);
      if (!plan || typeof plan !== 'object') {
        throw new Error('Plan de règlement invalide');
      }
      if (plan.duplicated) {
        return {
          bet,
          transaction: null,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }

      const payoutGNF = Number(plan.payoutGNF ?? 0);
      if (!Number.isSafeInteger(payoutGNF) || payoutGNF < 0) {
        throw new ApiError('invalid_payout', 'Gain invalide');
      }
      const detailsJson = JSON.stringify(plan.details ?? {});

      if (payoutGNF > 0) {
        const newBalance = balance + payoutGNF;
        await client.query(
          `update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [payoutGNF, userId],
        );
        const transactionKey = normalizeIdempotencyKey(
          plan.transactionKey ?? `casino-payout:${bet.id}`,
        );
        const insertedTransaction = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
           values ($1, $2, 'casino_bet', $3::bigint, 'completed', $4, $5, now())
           returning *`,
          [newId('tx'), userId, payoutGNF, bet.game, transactionKey],
        );
        const updated = await client.query(
          `update casino_bets
              set payout_gnf = $1::bigint,
                  net_gnf = $2::bigint,
                  balance_after_gnf = $3::bigint,
                  details = $4::jsonb
            where id = $5
            returning *`,
          [
            payoutGNF,
            payoutGNF - bet.stakeGNF,
            newBalance,
            detailsJson,
            bet.id,
          ],
        );
        return {
          bet: this._mapCasinoBet(updated.rows[0]),
          transaction: this._mapTransaction(insertedTransaction.rows[0]),
          balanceGNF: newBalance,
          duplicated: false,
        };
      }

      const updated = await client.query(
        'update casino_bets set details = $1::jsonb where id = $2 returning *',
        [detailsJson, bet.id],
      );
      return {
        bet: this._mapCasinoBet(updated.rows[0]),
        transaction: null,
        balanceGNF: balance,
        duplicated: false,
      };
    });
  }

  // --- Aviator ----------------------------------------------------------

  _mapAviatorBet(row) {
    let jackpot = row.jackpot ?? null;
    if (typeof jackpot === 'string') {
      try {
        jackpot = JSON.parse(jackpot);
      } catch (_) {
        jackpot = null;
      }
    }
    return {
      id: row.id,
      roundId: row.round_id,
      userId: row.user_id,
      stakeGNF: Number(row.stake_gnf),
      autoCashoutCents:
        row.auto_cashout_cents == null
          ? null
          : Number(row.auto_cashout_cents),
      status: row.status,
      cashoutCents:
        row.cashout_cents == null ? null : Number(row.cashout_cents),
      payoutGNF: Number(row.payout_gnf),
      netGNF: Number(row.net_gnf),
      balanceAfterGNF: Number(row.balance_after_gnf),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      jackpot,
      createdAt: row.created_at,
      settledAt: row.settled_at,
    };
  }

  async createAviatorRound(round) {
    const result = await this.pool.query(
      `insert into aviator_rounds
         (id, seed, seed_hash, crash_cents, status, waiting_started_at)
       values ($1, $2, $3, $4, 'waiting', $5)
       on conflict (id) do nothing
       returning *`,
      [
        round.id,
        round.seed,
        round.seedHash,
        Number(round.crashCents),
        round.waitingStartedAt instanceof Date
          ? round.waitingStartedAt
          : new Date(round.waitingStartedAt ?? Date.now()),
      ],
    );
    return result.rowCount ? result.rows[0] : null;
  }

  async recordAviatorFlight(roundId, at) {
    await this.pool.query(
      `update aviator_rounds
          set status = 'flying', flight_started_at = $2
        where id = $1`,
      [roundId, at instanceof Date ? at : new Date(at)],
    );
  }

  async recordAviatorCrash(roundId, { crashCents, crashedAt } = {}) {
    await this.pool.query(
      `update aviator_rounds
          set status = 'crashed',
              crash_cents = coalesce($2, crash_cents),
              crashed_at = $3
        where id = $1`,
      [
        roundId,
        Number.isInteger(crashCents) ? crashCents : null,
        crashedAt instanceof Date ? crashedAt : new Date(crashedAt ?? Date.now()),
      ],
    );
  }

  async closeStaleAviatorRounds() {
    const result = await this.pool.query(
      `update aviator_rounds
          set status = 'interrupted'
        where status in ('waiting', 'flying')`,
    );
    return result.rowCount ?? 0;
  }

  async recentAviatorRounds(limit = 20) {
    const result = await this.pool.query(
      `select * from aviator_rounds
        order by created_at desc
        limit $1`,
      [clampLimit(limit, 20, 100)],
    );
    return result.rows.map((row) => ({
      id: row.id,
      seed: row.seed,
      seedHash: row.seed_hash,
      crashCents: Number(row.crash_cents),
      status: row.status,
      waitingStartedAt: row.waiting_started_at,
      flightStartedAt: row.flight_started_at,
      crashedAt: row.crashed_at,
      createdAt: row.created_at,
    }));
  }

  async findAviatorBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const result = await this.pool.query(
      'select * from aviator_bets where user_id = $1 and idempotency_key = $2',
      [userId, key],
    );
    return result.rowCount ? this._mapAviatorBet(result.rows[0]) : null;
  }

  async placeAviatorBet({
    userId,
    roundId,
    betId,
    amountGNF,
    autoCashoutCents = null,
    idempotencyKey,
    jackpotEnabled = false,
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    const stakeGNF = Number(amountGNF);
    if (!Number.isInteger(stakeGNF) || stakeGNF < 100 || stakeGNF > 500000) {
      throw new ApiError('invalid_bet', 'Mise invalide : 100 à 500 000 GNF');
    }
    const auto =
      autoCashoutCents == null ? null : Math.round(Number(autoCashoutCents));
    if (
      auto != null &&
      (!Number.isInteger(auto) || auto < 101 || auto > 1000000)
    ) {
      throw new ApiError(
        'invalid_auto_cashout',
        'Encaissement automatique invalide',
      );
    }

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query(
        'select * from aviator_bets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (existing.rowCount) {
        const bet = this._mapAviatorBet(existing.rows[0]);
        const transaction = await client.query(
          'select * from transactions where id = $1',
          [bet.transactionId],
        );
        const jackpotTransaction = await this._findJackpotTransaction(
          client,
          userId,
          key,
        );
        return {
          bet,
          transaction: transaction.rowCount
            ? this._mapTransaction(transaction.rows[0])
            : null,
          jackpot: bet.jackpot ?? null,
          jackpotTransaction,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }

      const sameRound = await client.query(
        'select 1 from aviator_bets where round_id = $1 and user_id = $2',
        [roundId, userId],
      );
      if (sameRound.rowCount) {
        throw new ApiError(
          'bet_exists',
          'Un seul pari par manche. Attendez la prochaine.',
          409,
        );
      }

      const balance = await this._lockWallet(client, userId);
      if (balance < stakeGNF) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }
      const jp = await this._applyJackpotTx(client, {
        userId,
        stakeGNF,
        game: 'aviator',
        key,
        enabled: jackpotEnabled,
      });
      const jackpotPrizeGNF = jp.jackpot?.prizeGNF ?? 0;
      const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
          where user_id = $2`,
        [-stakeGNF + jackpotPrizeGNF, userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'aviator', $4, now())
         returning *`,
        [transactionId, userId, -stakeGNF, key],
      );

      const id = betId ?? newId('avbet');
      const inserted = await client.query(
        `insert into aviator_bets
           (id, round_id, user_id, stake_gnf, auto_cashout_cents, status,
            payout_gnf, net_gnf, balance_after_gnf, transaction_id,
            idempotency_key, jackpot)
         values ($1, $2, $3, $4::bigint, $5, 'pending',
                 0, $6::bigint, $7::bigint, $8, $9, $10::jsonb)
         returning *`,
        [
          id,
          roundId,
          userId,
          stakeGNF,
          auto,
          -stakeGNF,
          balanceAfterGNF,
          transactionId,
          key,
          jp.jackpot ? JSON.stringify(jp.jackpot) : null,
        ],
      );

      return {
        bet: this._mapAviatorBet(inserted.rows[0]),
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        jackpot: jp.jackpot,
        jackpotTransaction: jp.transaction,
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  async settleAviatorBet({ betId, cashoutCents, payoutGNF }) {
    const payout = Number(payoutGNF);
    if (!Number.isSafeInteger(payout) || payout < 0) {
      throw new ApiError('invalid_payout', 'Gain invalide');
    }
    const cents = Number(cashoutCents);
    if (!Number.isInteger(cents) || cents < 100) {
      throw new ApiError('invalid_payout', 'Multiplicateur invalide');
    }

    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from aviator_bets where id = $1 for update',
        [betId],
      );
      if (!found.rowCount) {
        throw new ApiError('bet_not_found', 'Pari introuvable', 404);
      }
      const bet = this._mapAviatorBet(found.rows[0]);
      if (bet.status === 'won') {
        let transaction = null;
        if (bet.payoutTransactionId) {
          const existing = await client.query(
            'select * from transactions where id = $1',
            [bet.payoutTransactionId],
          );
          transaction = existing.rowCount
            ? this._mapTransaction(existing.rows[0])
            : null;
        }
        return {
          bet,
          transaction,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }
      if (bet.status !== 'pending' && bet.status !== 'settling') {
        throw new ApiError('bet_closed', 'Ce pari est déjà réglé', 409);
      }

      const balance = await this._lockWallet(client, bet.userId);
      const balanceAfterGNF = balance + payout;
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
          where user_id = $2`,
        [payout, bet.userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'aviator', $4, now())
         returning *`,
        [transactionId, bet.userId, payout, `${betId}:cashout`],
      );

      const updated = await client.query(
        `update aviator_bets
            set status = 'won',
                cashout_cents = $2,
                payout_gnf = $3::bigint,
                net_gnf = $3::bigint - stake_gnf,
                balance_after_gnf = $4::bigint,
                payout_transaction_id = $5,
                settled_at = now()
          where id = $1
          returning *`,
        [betId, cents, payout, balanceAfterGNF, transactionId],
      );

      return {
        bet: this._mapAviatorBet(updated.rows[0]),
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  async loseAviatorBets(roundId) {
    const result = await this.pool.query(
      `update aviator_bets
          set status = 'lost', settled_at = now()
        where round_id = $1 and status = 'pending'`,
      [roundId],
    );
    return result.rowCount ?? 0;
  }

  async refundPendingAviatorBets() {
    return withTransaction(this.pool, async (client) => {
      const pending = await client.query(
        `select * from aviator_bets where status = 'pending' for update`,
      );
      let refunded = 0;
      for (const row of pending.rows) {
        const bet = this._mapAviatorBet(row);
        const balance = await this._lockWallet(client, bet.userId);
        const balanceAfterGNF = balance + bet.stakeGNF;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [bet.stakeGNF, bet.userId],
        );
        const transactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
           values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'aviator', $4, now())`,
          [transactionId, bet.userId, bet.stakeGNF, `${bet.id}:refund`],
        );
        await client.query(
          `update aviator_bets
              set status = 'refunded',
                  payout_gnf = stake_gnf,
                  net_gnf = 0,
                  balance_after_gnf = $2::bigint,
                  payout_transaction_id = $3,
                  settled_at = now()
            where id = $1`,
          [bet.id, balanceAfterGNF, transactionId],
        );
        refunded += 1;
      }
      return refunded;
    });
  }

  // --- Jackpot progressif -------------------------------------------------

  _jackpotShouldWin(info) {
    if (typeof this.jackpotRoll === 'function') {
      return Boolean(this.jackpotRoll(info));
    }
    const denominator = jackpot.winChanceOneIn();
    if (denominator < 1) return false;
    return jackpot.rollWin({ denominator });
  }

  async _lockJackpotState(client) {
    let result = await client.query(
      "select pool_gnf, seed_gnf from jackpot_state where id = 'default' for update",
    );
    if (!result.rowCount) {
      await client.query(
        `insert into jackpot_state (id, pool_gnf, seed_gnf)
         values ('default', $1::bigint, $1::bigint)
         on conflict (id) do nothing`,
        [jackpot.SEED_GNF],
      );
      result = await client.query(
        "select pool_gnf, seed_gnf from jackpot_state where id = 'default' for update",
      );
    }
    const row = result.rows[0];
    return {
      poolGNF: Number(row.pool_gnf),
      seedGNF: Number(row.seed_gnf),
    };
  }

  async _applyJackpotTx(client, { userId, stakeGNF, game, key, enabled }) {
    if (!enabled) return { jackpot: null, transaction: null };
    const state = await this._lockJackpotState(client);
    const contributionGNF = jackpot.contributionFor(stakeGNF);
    const poolWithContribution = state.poolGNF + contributionGNF;
    const won = this._jackpotShouldWin({
      userId,
      game,
      stakeGNF,
      key,
      poolGNF: poolWithContribution,
    });
    if (!won) {
      await client.query(
        "update jackpot_state set pool_gnf = $1::bigint, updated_at = now() where id = 'default'",
        [poolWithContribution],
      );
      return {
        jackpot: {
          contributionGNF,
          won: false,
          prizeGNF: 0,
          poolGNF: poolWithContribution,
        },
        transaction: null,
      };
    }
    const prizeGNF = poolWithContribution;
    const poolAfter = state.seedGNF;
    const transactionId = newId('tx');
    const inserted = await client.query(
      `insert into transactions
         (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
       values ($1, $2, 'jackpot', $3::bigint, 'completed', $4, $5, now())
       returning *`,
      [transactionId, userId, prizeGNF, game, `jackpot:${key}`],
    );
    await client.query(
      `insert into jackpot_wins
         (id, user_id, bet_key, game, stake_gnf, prize_gnf, transaction_id)
       values ($1, $2, $3, $4, $5::bigint, $6::bigint, $7)`,
      [newId('jwin'), userId, key, game, stakeGNF, prizeGNF, transactionId],
    );
    await client.query(
      "update jackpot_state set pool_gnf = $1::bigint, updated_at = now() where id = 'default'",
      [poolAfter],
    );
    return {
      jackpot: {
        contributionGNF,
        won: true,
        prizeGNF,
        poolGNF: poolAfter,
      },
      transaction: this._mapTransaction(inserted.rows[0]),
    };
  }

  async _findJackpotTransaction(client, userId, key) {
    const result = await client.query(
      "select * from transactions where user_id = $1 and kind = 'jackpot' and idempotency_key = $2",
      [userId, `jackpot:${key}`],
    );
    return result.rowCount ? this._mapTransaction(result.rows[0]) : null;
  }

  async findJackpotTransaction(userId, betKey) {
    const raw = typeof betKey === 'string' ? betKey.trim() : '';
    if (!raw) return null;
    return this._findJackpotTransaction(this.pool, userId, raw);
  }

  async getJackpotState() {
    let result = await this.pool.query(
      "select pool_gnf, seed_gnf, updated_at from jackpot_state where id = 'default'",
    );
    if (!result.rowCount) {
      await this.pool.query(
        `insert into jackpot_state (id, pool_gnf, seed_gnf)
         values ('default', $1::bigint, $1::bigint)
         on conflict (id) do nothing`,
        [jackpot.SEED_GNF],
      );
      result = await this.pool.query(
        "select pool_gnf, seed_gnf, updated_at from jackpot_state where id = 'default'",
      );
    }
    const row = result.rows[0];
    return {
      poolGNF: Number(row.pool_gnf),
      seedGNF: Number(row.seed_gnf),
      updatedAt: row.updated_at ?? null,
    };
  }

  async listJackpotWins(limit = 10) {
    const result = await this.pool.query(
      `select w.*, u.display_name
         from jackpot_wins w
         join users u on u.id = w.user_id
        order by w.created_at desc, w.id desc
        limit $1`,
      [clampLimit(limit, 10, 50)],
    );
    return result.rows.map((row) => ({
      id: row.id,
      userId: row.user_id,
      name: publicWinnerName(row.display_name),
      game: row.game,
      gameLabel: publicCasinoLabel(row.game),
      prizeGNF: Number(row.prize_gnf),
      transactionId: row.transaction_id ?? null,
      createdAt: row.created_at,
    }));
  }

  // --- Ligue virtuelle WinnerLife ----------------------------------------

  _mapVirtualMatch(row) {
    let events = row.events ?? [];
    if (typeof events === 'string') {
      try {
        events = JSON.parse(events);
      } catch (_) {
        events = [];
      }
    }
    return {
      id: row.id,
      roundId: row.round_id,
      position: Number(row.position),
      homeTeam: row.home_team,
      awayTeam: row.away_team,
      homeOddsMilli: Number(row.home_odds_milli),
      drawOddsMilli: Number(row.draw_odds_milli),
      awayOddsMilli: Number(row.away_odds_milli),
      status: row.status,
      homeGoals: Number(row.home_goals ?? 0),
      awayGoals: Number(row.away_goals ?? 0),
      events: Array.isArray(events)
        ? events.map((event) => ({
            minute: Number(event.minute),
            side: event.side,
          }))
        : [],
    };
  }

  _mapVirtualRound(row, matches) {
    return {
      id: row.id,
      number: Number(row.round_number),
      status: row.status,
      createdAt: row.created_at,
      startsAt: row.starts_at,
      endsAt: row.ends_at,
      settledAt: row.settled_at ?? null,
      matches: matches ?? [],
    };
  }

  _mapVirtualBet(row) {
    let jackpot = row.jackpot ?? null;
    if (typeof jackpot === 'string') {
      try {
        jackpot = JSON.parse(jackpot);
      } catch (_) {
        jackpot = null;
      }
    }
    return {
      id: row.id,
      roundId: row.round_id,
      matchId: row.match_id,
      userId: row.user_id,
      selection: row.selection,
      oddsMilli: Number(row.odds_milli),
      stakeGNF: Number(row.stake_gnf),
      status: row.status,
      payoutGNF: Number(row.payout_gnf),
      netGNF: Number(row.net_gnf),
      balanceAfterGNF: Number(row.balance_after_gnf),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      jackpot,
      createdAt: row.created_at,
      settledAt: row.settled_at ?? null,
      roundNumber:
        row.round_number == null ? null : Number(row.round_number),
      homeTeam: row.home_team ?? null,
      awayTeam: row.away_team ?? null,
    };
  }

  async _loadVirtualMatches(client, roundId) {
    const result = await client.query(
      'select * from virtual_matches where round_id = $1 order by position asc, id asc',
      [roundId],
    );
    return result.rows.map((row) => this._mapVirtualMatch(row));
  }

  async createVirtualRound(round) {
    if (!round || !round.id) throw new Error('Journée virtuelle invalide');
    return withTransaction(this.pool, async (client) => {
      const toDate = (value, fallback) => {
        if (value instanceof Date) return value;
        const parsed = value == null ? new Date(fallback) : new Date(value);
        return parsed;
      };
      const inserted = await client.query(
        `insert into virtual_rounds
           (id, round_number, status, created_at, starts_at, ends_at)
         values ($1, $2, 'open', $3, $4, $5)
         on conflict (id) do nothing
         returning *`,
        [
          round.id,
          Number(round.number),
          toDate(round.createdAt, Date.now()),
          toDate(round.startsAt, Date.now()),
          toDate(round.endsAt, Date.now()),
        ],
      );
      if (inserted.rowCount) {
        const matches = round.matches ?? [];
        for (let index = 0; index < matches.length; index += 1) {
          const match = matches[index];
          await client.query(
            `insert into virtual_matches
               (id, round_id, position, home_team, away_team, home_odds_milli,
                draw_odds_milli, away_odds_milli, status, home_goals,
                away_goals, events)
             values ($1, $2, $3, $4, $5, $6, $7, $8, 'scheduled', $9, $10, $11::jsonb)
             on conflict (id) do nothing`,
            [
              match.id,
              round.id,
              Number.isInteger(match.position) ? match.position : index,
              match.homeTeam,
              match.awayTeam,
              Number(match.homeOddsMilli),
              Number(match.drawOddsMilli),
              Number(match.awayOddsMilli),
              Number(match.homeGoals ?? 0),
              Number(match.awayGoals ?? 0),
              JSON.stringify(match.events ?? []),
            ],
          );
        }
      }
      const rowResult = await client.query(
        'select * from virtual_rounds where id = $1',
        [round.id],
      );
      const matchRows = await client.query(
        'select * from virtual_matches where round_id = $1 order by position asc, id asc',
        [round.id],
      );
      return this._mapVirtualRound(
        rowResult.rows[0],
        matchRows.rows.map((row) => this._mapVirtualMatch(row)),
      );
    });
  }

  async latestVirtualRound() {
    const result = await this.pool.query(
      'select * from virtual_rounds order by round_number desc limit 1',
    );
    if (!result.rowCount) return null;
    const matches = await this._loadVirtualMatches(
      this.pool,
      result.rows[0].id,
    );
    return this._mapVirtualRound(result.rows[0], matches);
  }

  async listVirtualRounds({ limit = 30, finishedOnly = true } = {}) {
    const result = await this.pool.query(
      `select * from virtual_rounds
        ${finishedOnly ? "where status = 'finished'" : ''}
        order by round_number desc
        limit $1`,
      [clampLimit(limit, 30, 100)],
    );
    const rounds = [];
    for (const row of result.rows) {
      const matches = await this._loadVirtualMatches(this.pool, row.id);
      rounds.push(this._mapVirtualRound(row, matches));
    }
    return rounds;
  }

  async findVirtualBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const result = await this.pool.query(
      `select b.*, r.round_number, m.home_team, m.away_team
         from virtual_bets b
         join virtual_rounds r on r.id = b.round_id
         join virtual_matches m on m.id = b.match_id
        where b.user_id = $1 and b.idempotency_key = $2`,
      [userId, key],
    );
    return result.rowCount ? this._mapVirtualBet(result.rows[0]) : null;
  }

  async listVirtualBetsByUser(userId, { limit = 20 } = {}) {
    const result = await this.pool.query(
      `select b.*, r.round_number, m.home_team, m.away_team
         from virtual_bets b
         join virtual_rounds r on r.id = b.round_id
         join virtual_matches m on m.id = b.match_id
        where b.user_id = $1
        order by b.created_at desc, b.id desc
        limit $2`,
      [userId, clampLimit(limit, 20, 100)],
    );
    return result.rows.map((row) => this._mapVirtualBet(row));
  }

  async placeVirtualBet({
    userId,
    roundId,
    matchId,
    selection,
    amountGNF,
    idempotencyKey,
    nowMs = Date.now(),
    jackpotEnabled = false,
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    const stakeGNF = Number(amountGNF);
    if (
      !Number.isInteger(stakeGNF) ||
      stakeGNF < virtualLeague.MIN_STAKE_GNF ||
      stakeGNF > virtualLeague.MAX_STAKE_GNF
    ) {
      throw new ApiError('invalid_bet', 'Mise invalide : 100 à 500 000 GNF');
    }
    const side = String(selection ?? '').trim();
    if (!virtualLeague.SELECTIONS.includes(side)) {
      throw new ApiError('invalid_selection', 'Sélection invalide');
    }
    const at = Number(nowMs);
    if (!Number.isFinite(at)) {
      throw new ApiError('betting_closed', 'Les paris sont fermés', 409);
    }

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query(
        `select b.*, r.round_number, m.home_team, m.away_team
           from virtual_bets b
           join virtual_rounds r on r.id = b.round_id
           join virtual_matches m on m.id = b.match_id
          where b.user_id = $1 and b.idempotency_key = $2`,
        [userId, key],
      );
      if (existing.rowCount) {
        const bet = this._mapVirtualBet(existing.rows[0]);
        const transaction = await client.query(
          'select * from transactions where id = $1',
          [bet.transactionId],
        );
        const jackpotTransaction = await this._findJackpotTransaction(
          client,
          userId,
          key,
        );
        return {
          bet,
          transaction: transaction.rowCount
            ? this._mapTransaction(transaction.rows[0])
            : null,
          jackpot: bet.jackpot ?? null,
          jackpotTransaction,
          balanceGNF: bet.balanceAfterGNF,
          duplicated: true,
        };
      }

      const roundResult = await client.query(
        'select * from virtual_rounds where id = $1',
        [String(roundId ?? '')],
      );
      if (!roundResult.rowCount) {
        throw new ApiError('round_not_found', 'Journée introuvable', 404);
      }
      const roundRow = roundResult.rows[0];
      const startsAtMs = new Date(roundRow.starts_at).getTime();
      if (roundRow.status !== 'open' || !(at < startsAtMs)) {
        throw new ApiError(
          'betting_closed',
          'Les paris sont fermés pour cette journée',
          409,
        );
      }
      const matchResult = await client.query(
        'select * from virtual_matches where id = $1 and round_id = $2',
        [String(matchId ?? ''), roundRow.id],
      );
      if (!matchResult.rowCount) {
        throw new ApiError('match_not_found', 'Match introuvable', 404);
      }
      const matchRow = matchResult.rows[0];
      const oddsMilli =
        side === 'home'
          ? Number(matchRow.home_odds_milli)
          : side === 'draw'
            ? Number(matchRow.draw_odds_milli)
            : Number(matchRow.away_odds_milli);
      if (!Number.isInteger(oddsMilli) || oddsMilli < 100) {
        throw new Error('Cote virtuelle invalide');
      }

      const balance = await this._lockWallet(client, userId);
      if (balance < stakeGNF) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }
      const jp = await this._applyJackpotTx(client, {
        userId,
        stakeGNF,
        game: 'virtual',
        key,
        enabled: jackpotEnabled,
      });
      const jackpotPrizeGNF = jp.jackpot?.prizeGNF ?? 0;
      const balanceAfterGNF = balance - stakeGNF + jackpotPrizeGNF;
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
          where user_id = $2`,
        [-stakeGNF + jackpotPrizeGNF, userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'virtual', $4, now())
         returning *`,
        [transactionId, userId, -stakeGNF, key],
      );

      const inserted = await client.query(
        `insert into virtual_bets
           (id, round_id, match_id, user_id, selection, odds_milli, stake_gnf,
            status, payout_gnf, net_gnf, balance_after_gnf, transaction_id,
            idempotency_key, jackpot)
         values ($1, $2, $3, $4, $5, $6, $7::bigint, 'pending', 0, $8::bigint,
                 $9::bigint, $10, $11, $12::jsonb)
         returning *`,
        [
          newId('vbet'),
          roundRow.id,
          matchRow.id,
          userId,
          side,
          oddsMilli,
          stakeGNF,
          -stakeGNF,
          balanceAfterGNF,
          transactionId,
          key,
          jp.jackpot ? JSON.stringify(jp.jackpot) : null,
        ],
      );
      const bet = this._mapVirtualBet(inserted.rows[0]);
      bet.roundNumber = Number(roundRow.round_number);
      bet.homeTeam = matchRow.home_team;
      bet.awayTeam = matchRow.away_team;
      return {
        bet,
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        jackpot: jp.jackpot,
        jackpotTransaction: jp.transaction,
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  async settleVirtualRound({ roundId, settledAt = Date.now() }) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from virtual_rounds where id = $1 for update',
        [String(roundId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('round_not_found', 'Journée introuvable', 404);
      }
      const matches = await this._loadVirtualMatches(client, found.rows[0].id);
      const round = this._mapVirtualRound(found.rows[0], matches);
      if (round.status === 'finished') {
        return {
          round,
          settled: 0,
          won: 0,
          lost: 0,
          paidGNF: 0,
          duplicated: true,
        };
      }
      const now =
        settledAt instanceof Date ? settledAt : new Date(settledAt ?? Date.now());
      const outcomes = new Map(
        matches.map((match) => [match.id, virtualLeague.outcomeOf(match)]),
      );
      const pending = await client.query(
        `select * from virtual_bets
          where round_id = $1 and status = 'pending'
          order by created_at asc, id asc`,
        [round.id],
      );
      let wonCount = 0;
      let lostCount = 0;
      let paidGNF = 0;
      for (const row of pending.rows) {
        const bet = this._mapVirtualBet(row);
        if (outcomes.get(bet.matchId) === bet.selection) {
          const payoutGNF = Math.floor((bet.stakeGNF * bet.oddsMilli) / 1000);
          const balance = await this._lockWallet(client, bet.userId);
          const newBalance = balance + payoutGNF;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [payoutGNF, bet.userId],
          );
          const payoutTransactionId = newId('tx');
          await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
             values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'virtual', $4, $5)`,
            [
              payoutTransactionId,
              bet.userId,
              payoutGNF,
              `virtual-payout:${bet.id}`,
              now,
            ],
          );
          await client.query(
            `update virtual_bets
                set status = 'won',
                    payout_gnf = $2::bigint,
                    net_gnf = $2::bigint - stake_gnf,
                    balance_after_gnf = $3::bigint,
                    payout_transaction_id = $4,
                    settled_at = $5
              where id = $1`,
            [bet.id, payoutGNF, newBalance, payoutTransactionId, now],
          );
          wonCount += 1;
          paidGNF += payoutGNF;
        } else {
          await client.query(
            "update virtual_bets set status = 'lost', settled_at = $2 where id = $1",
            [bet.id, now],
          );
          lostCount += 1;
        }
      }
      await client.query(
        "update virtual_matches set status = 'finished' where round_id = $1",
        [round.id],
      );
      await client.query(
        "update virtual_rounds set status = 'finished', settled_at = $2 where id = $1",
        [round.id, now],
      );
      const updatedRound = await client.query(
        'select * from virtual_rounds where id = $1',
        [round.id],
      );
      const updatedMatches = await this._loadVirtualMatches(client, round.id);
      return {
        round: this._mapVirtualRound(updatedRound.rows[0], updatedMatches),
        settled: wonCount + lostCount,
        won: wonCount,
        lost: lostCount,
        paidGNF,
        duplicated: false,
      };
    });
  }

  // --- Loto / Tombola biquotidien ----------------------------------------

  _mapLotoDraw(row) {
    let numbers = row.numbers ?? null;
    if (typeof numbers === 'string') {
      try {
        numbers = JSON.parse(numbers);
      } catch (_) {
        numbers = null;
      }
    }
    let tiers = row.tiers ?? null;
    if (typeof tiers === 'string') {
      try {
        tiers = JSON.parse(tiers);
      } catch (_) {
        tiers = null;
      }
    }
    return {
      id: row.id,
      scheduledAt: row.scheduled_at,
      status: row.status,
      seed: row.seed,
      seedHash: row.seed_hash,
      numbers: Array.isArray(numbers) ? numbers.map(Number) : null,
      carryInGNF: Number(row.carry_in_gnf),
      salesGNF: Number(row.sales_gnf),
      prizePoolGNF: Number(row.prize_pool_gnf),
      paidGNF: Number(row.paid_gnf),
      carryOutGNF: Number(row.carry_out_gnf),
      tiers: Array.isArray(tiers) ? tiers : null,
      drawnAt: row.drawn_at ?? null,
      createdAt: row.created_at,
    };
  }

  _mapLotoTicket(row) {
    let numbers = row.numbers ?? [];
    if (typeof numbers === 'string') {
      try {
        numbers = JSON.parse(numbers);
      } catch (_) {
        numbers = [];
      }
    }
    return {
      id: row.id,
      drawId: row.draw_id,
      userId: row.user_id,
      numbers: Array.isArray(numbers) ? numbers.map(Number) : [],
      stakeGNF: Number(row.stake_gnf),
      status: row.status,
      matches: Number(row.matches ?? 0),
      prizeGNF: Number(row.prize_gnf),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
      settledAt: row.settled_at ?? null,
    };
  }

  async createLotoDraw({
    id,
    scheduledAt,
    seed,
    seedHash,
    carryInGNF = null,
  }) {
    return withTransaction(this.pool, async (client) => {
      let carryIn =
        Number.isSafeInteger(carryInGNF) && carryInGNF >= 0
          ? carryInGNF
          : null;
      if (carryIn == null) {
        const previous = await client.query(
          "select carry_out_gnf from loto_draws where status = 'drawn' order by scheduled_at desc limit 1",
        );
        carryIn = previous.rowCount
          ? Number(previous.rows[0].carry_out_gnf)
          : 0;
      }
      try {
        const inserted = await client.query(
          `insert into loto_draws
             (id, scheduled_at, status, seed, seed_hash, carry_in_gnf)
           values ($1, $2, 'open', $3, $4, $5::bigint)
           returning *`,
          [
            id,
            scheduledAt instanceof Date ? scheduledAt : new Date(scheduledAt),
            seed,
            seedHash,
            carryIn,
          ],
        );
        return this._mapLotoDraw(inserted.rows[0]);
      } catch (error) {
        if (error && error.code === '23505') {
          throw new ApiError('duplicate_draw', 'Tirage déjà programmé', 409);
        }
        throw error;
      }
    });
  }

  async getLotoDraw(id) {
    const result = await this.pool.query(
      'select * from loto_draws where id = $1',
      [String(id ?? '')],
    );
    return result.rowCount ? this._mapLotoDraw(result.rows[0]) : null;
  }

  async listDueLotoDraws(now = Date.now()) {
    const at = now instanceof Date ? now : new Date(now);
    const result = await this.pool.query(
      `select * from loto_draws
        where status = 'open' and scheduled_at <= $1
        order by scheduled_at asc`,
      [at],
    );
    return result.rows.map((row) => this._mapLotoDraw(row));
  }

  async getUpcomingLotoDraw(now = Date.now()) {
    const at = now instanceof Date ? now : new Date(now);
    const result = await this.pool.query(
      `select * from loto_draws
        where status = 'open' and scheduled_at > $1
        order by scheduled_at asc
        limit 1`,
      [at],
    );
    return result.rowCount ? this._mapLotoDraw(result.rows[0]) : null;
  }

  async listDrawnLotoDraws(limit = 10) {
    const result = await this.pool.query(
      `select * from loto_draws
        where status = 'drawn'
        order by scheduled_at desc
        limit $1`,
      [clampLimit(limit, 10, 50)],
    );
    return result.rows.map((row) => this._mapLotoDraw(row));
  }

  async getLotoDrawSales(drawId) {
    const result = await this.pool.query(
      `select count(*) as tickets_count,
              coalesce(sum(stake_gnf), 0) as sales_gnf
         from loto_tickets
        where draw_id = $1`,
      [String(drawId ?? '')],
    );
    const row = result.rows[0] ?? {};
    return {
      ticketsCount: Number(row.tickets_count ?? 0),
      salesGNF: Number(row.sales_gnf ?? 0),
    };
  }

  async findLotoTicketByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const result = await this.pool.query(
      'select * from loto_tickets where user_id = $1 and idempotency_key = $2',
      [userId, key],
    );
    return result.rowCount ? this._mapLotoTicket(result.rows[0]) : null;
  }

  async placeLotoTicket({
    userId,
    numbers,
    stakeGNF,
    idempotencyKey,
    nowMs = Date.now(),
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    const at = nowMs instanceof Date ? nowMs.getTime() : Number(nowMs);
    const nowDate = new Date(Number.isFinite(at) ? at : Date.now());

    return withTransaction(this.pool, async (client) => {
      const existing = await client.query(
        'select * from loto_tickets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (existing.rowCount) {
        const ticket = this._mapLotoTicket(existing.rows[0]);
        const transaction = await client.query(
          'select * from transactions where id = $1',
          [ticket.transactionId],
        );
        const drawResult = await client.query(
          'select * from loto_draws where id = $1',
          [ticket.drawId],
        );
        const walletResult = await client.query(
          'select balance_gnf from wallets where user_id = $1',
          [userId],
        );
        return {
          ticket,
          draw: drawResult.rowCount
            ? this._mapLotoDraw(drawResult.rows[0])
            : null,
          transaction: transaction.rowCount
            ? this._mapTransaction(transaction.rows[0])
            : null,
          balanceGNF: walletResult.rowCount
            ? Number(walletResult.rows[0].balance_gnf)
            : 0,
          duplicated: true,
        };
      }

      const picked = loto.normalizeTicketNumbers(numbers);
      const stake = loto.normalizeTicketStake(stakeGNF);
      const upcomingResult = await client.query(
        `select * from loto_draws
          where status = 'open' and scheduled_at > $1
          order by scheduled_at asc
          for update`,
        [nowDate],
      );
      if (!upcomingResult.rowCount) {
        throw new ApiError(
          'loto_unavailable',
          'Aucun tirage ouvert pour le moment',
          409,
        );
      }
      const draw = this._mapLotoDraw(upcomingResult.rows[0]);
      const balance = await this._lockWallet(client, userId);
      if (balance < stake) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }
      const balanceAfterGNF = balance - stake;
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
          where user_id = $2`,
        [stake, userId],
      );

      const transactionId = newId('tx');
      const insertedTransaction = await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'loto', $4, now())
         returning *`,
        [transactionId, userId, -stake, key],
      );

      const insertedTicket = await client.query(
        `insert into loto_tickets
           (id, draw_id, user_id, numbers, stake_gnf, status, matches, prize_gnf,
            transaction_id, idempotency_key)
         values ($1, $2, $3, $4::jsonb, $5::bigint, 'pending', 0, 0, $6, $7)
         returning *`,
        [
          newId('loto_ticket'),
          draw.id,
          userId,
          JSON.stringify(picked),
          stake,
          transactionId,
          key,
        ],
      );
      return {
        ticket: this._mapLotoTicket(insertedTicket.rows[0]),
        draw,
        transaction: this._mapTransaction(insertedTransaction.rows[0]),
        balanceGNF: balanceAfterGNF,
        duplicated: false,
      };
    });
  }

  async listLotoTicketsByUser(userId, { limit = 30 } = {}) {
    const result = await this.pool.query(
      `select * from loto_tickets
        where user_id = $1
        order by created_at desc, id desc
        limit $2`,
      [userId, clampLimit(limit, 30, 100)],
    );
    return result.rows.map((row) => this._mapLotoTicket(row));
  }

  async settleLotoDraw({ drawId, numbers, drawnAt = Date.now() }) {
    const drawNumbers = loto.normalizeTicketNumbers(numbers);
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from loto_draws where id = $1 for update',
        [String(drawId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('draw_not_found', 'Tirage introuvable', 404);
      }
      const draw = this._mapLotoDraw(found.rows[0]);
      if (draw.status === 'drawn') {
        return {
          draw,
          tickets: [],
          salesGNF: draw.salesGNF,
          prizePoolGNF: draw.prizePoolGNF,
          paidGNF: draw.paidGNF,
          carryOutGNF: draw.carryOutGNF,
          tiers: draw.tiers ?? [],
          duplicated: true,
        };
      }
      const ticketRows = await client.query(
        `select * from loto_tickets
          where draw_id = $1
          order by created_at asc, id asc`,
        [draw.id],
      );
      const tickets = ticketRows.rows.map((row) => this._mapLotoTicket(row));
      const settlement = loto.computeLotoSettlement({
        tickets: tickets.map((ticket) => ({
          id: ticket.id,
          numbers: ticket.numbers,
          stakeGNF: ticket.stakeGNF,
        })),
        carryInGNF: draw.carryInGNF,
        drawNumbers,
      });
      const settledById = new Map(
        settlement.tickets.map((entry) => [entry.id, entry]),
      );
      const now =
        drawnAt instanceof Date ? drawnAt : new Date(drawnAt ?? Date.now());
      const settledTickets = [];
      for (const ticket of tickets) {
        const outcome = settledById.get(ticket.id);
        const prizeGNF = outcome?.prizeGNF ?? 0;
        const matches = outcome?.matches ?? 0;
        if (prizeGNF > 0) {
          const balance = await this._lockWallet(client, ticket.userId);
          const newBalance = balance + prizeGNF;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [prizeGNF, ticket.userId],
          );
          const payoutTransactionId = newId('tx');
          await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
             values ($1, $2, 'casino_bet', $3::bigint, 'completed', 'loto', $4, $5)`,
            [
              payoutTransactionId,
              ticket.userId,
              prizeGNF,
              `loto-payout:${ticket.id}`,
              now,
            ],
          );
          const updated = await client.query(
            `update loto_tickets
                set status = 'won',
                    matches = $2,
                    prize_gnf = $3::bigint,
                    payout_transaction_id = $4,
                    settled_at = $5
              where id = $1
              returning *`,
            [ticket.id, matches, prizeGNF, payoutTransactionId, now],
          );
          settledTickets.push(this._mapLotoTicket(updated.rows[0]));
        } else {
          const updated = await client.query(
            `update loto_tickets
                set status = 'lost',
                    matches = $2,
                    prize_gnf = 0,
                    settled_at = $3
              where id = $1
              returning *`,
            [ticket.id, matches, now],
          );
          settledTickets.push(this._mapLotoTicket(updated.rows[0]));
        }
      }
      const updatedDraw = await client.query(
        `update loto_draws
            set status = 'drawn',
                numbers = $2::jsonb,
                drawn_at = $3,
                sales_gnf = $4::bigint,
                prize_pool_gnf = $5::bigint,
                paid_gnf = $6::bigint,
                carry_out_gnf = $7::bigint,
                tiers = $8::jsonb
          where id = $1
          returning *`,
        [
          draw.id,
          JSON.stringify(drawNumbers),
          now,
          settlement.salesGNF,
          settlement.prizePoolGNF,
          settlement.paidGNF,
          settlement.carryOutGNF,
          JSON.stringify(settlement.tiers),
        ],
      );
      return {
        draw: this._mapLotoDraw(updatedDraw.rows[0]),
        tickets: settledTickets,
        salesGNF: settlement.salesGNF,
        prizePoolGNF: settlement.prizePoolGNF,
        paidGNF: settlement.paidGNF,
        carryOutGNF: settlement.carryOutGNF,
        tiers: settlement.tiers,
        duplicated: false,
      };
    });
  }

  _mapCasinoBet(row) {
    let details = row.details;
    if (typeof details === 'string') {
      try {
        details = JSON.parse(details);
      } catch (_) {
        details = {};
      }
    }
    return {
      id: row.id,
      userId: row.user_id,
      game: row.game,
      stakeGNF: Number(row.stake_gnf),
      payoutGNF: Number(row.payout_gnf),
      netGNF: Number(row.net_gnf),
      balanceAfterGNF: Number(row.balance_after_gnf),
      details: details ?? {},
      transactionId: row.transaction_id,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
    };
  }

  async _findTransactionByKey(client, userId, key) {
    if (!key) return null;
    const result = await client.query(
      'select * from transactions where user_id = $1 and idempotency_key = $2',
      [userId, key],
    );
    if (!result.rowCount) return null;
    return this._mapTransaction(result.rows[0]);
  }

  _mapTransaction(row) {
    return {
      id: row.id,
      userId: row.user_id,
      kind: row.kind,
      amountGNF: Number(row.amount_gnf),
      status: row.status,
      operator: row.operator,
      phoneNumber: row.phone_number,
      reference: row.reference,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
      settledAt: row.settled_at,
    };
  }

  async createDeposit({ userId, amountGNF, operator, phoneNumber, idempotencyKey }) {
    const amount = toGnf(amountGNF);
    return withTransaction(this.pool, async (client) => {
      const duplicate = await this._findTransactionByKey(client, userId, idempotencyKey);
      const balance = await this._lockWallet(client, userId);
      if (duplicate) return { transaction: duplicate, balanceGNF: balance, duplicated: true };

      const id = newId('tx');
      const inserted = await client.query(
        `insert into transactions (id, user_id, kind, amount_gnf, status, operator, phone_number, idempotency_key)
         values ($1, $2, 'deposit', $3::bigint, 'pending', $4, $5, $6) returning *`,
        [id, userId, amount, operator ?? null, phoneNumber ?? null, idempotencyKey ?? null],
      );
      return {
        transaction: this._mapTransaction(inserted.rows[0]),
        balanceGNF: balance,
        duplicated: false,
      };
    });
  }

  async attachDepositReference({ userId, depositId, reference }) {
    const normalized = normalizePaymentReference(reference);
    if (!normalized) {
      throw new ApiError(
        'invalid_reference',
        'Identifiant de transaction Mobile Money invalide',
      );
    }
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        `select * from transactions
          where id = $1 and user_id = $2
          for update`,
        [depositId, userId],
      );
      const row = found.rows[0];
      if (!row) throw new ApiError('deposit_not_found', 'Dépôt inconnu', 404);
      if (row.kind !== 'deposit') {
        throw new ApiError('invalid_kind', 'Cette opération n’est pas un dépôt');
      }
      if (row.status !== 'pending') {
        throw new ApiError('invalid_state', 'Ce dépôt a déjà été traité', 409);
      }
      if (row.reference) {
        if (row.reference === normalized) return this._mapTransaction(row);
        throw new ApiError(
          'reference_locked',
          'Une référence est déjà enregistrée pour ce dépôt',
          409,
        );
      }

      const reused = await client.query(
        `select id from transactions
          where kind = 'deposit' and reference = $1 and id <> $2
          limit 1`,
        [normalized, depositId],
      );
      if (reused.rowCount) {
        throw new ApiError(
          'duplicate_reference',
          'Cet identifiant de transaction est déjà utilisé',
          409,
        );
      }

      try {
        const updated = await client.query(
          `update transactions set reference = $1 where id = $2 returning *`,
          [normalized, depositId],
        );
        return this._mapTransaction(updated.rows[0]);
      } catch (error) {
        // Filet de sécurité si deux requêtes concurrentes passent le contrôle
        // ci-dessus : l'index unique partiel refuse la seconde écriture.
        if (error?.code === '23505') {
          throw new ApiError(
            'duplicate_reference',
            'Cet identifiant de transaction est déjà utilisé',
            409,
          );
        }
        throw error;
      }
    });
  }

  async createWithdrawal({ userId, amountGNF, phoneNumber, idempotencyKey }) {
    const amount = toGnf(amountGNF);
    return withTransaction(this.pool, async (client) => {
      const duplicate = await this._findTransactionByKey(client, userId, idempotencyKey);
      const balance = await this._lockWallet(client, userId);
      if (duplicate) return { transaction: duplicate, balanceGNF: balance, duplicated: true };
      if (this.requireKyc) {
        const kyc = await client.query(
          `select status from kyc_submissions
            where user_id = $1
            order by submitted_at desc
            limit 1`,
          [userId],
        );
        if (kyc.rows[0]?.status !== 'verified') {
          throw new ApiError(
            'kyc_required',
            'Vérifiez votre identité (KYC) avant de demander un retrait',
            403,
          );
        }
      }
      if (balance < amount) {
        throw new ApiError('insufficient_funds', 'Solde insuffisant');
      }

      await client.query(
        'update wallets set balance_gnf = balance_gnf - $1::bigint, updated_at = now() where user_id = $2',
        [amount, userId],
      );
      const inserted = await client.query(
        `insert into transactions (id, user_id, kind, amount_gnf, status, phone_number, idempotency_key)
         values ($1, $2, 'withdrawal', $3::bigint, 'pending', $4, $5) returning *`,
        [newId('tx'), userId, -amount, phoneNumber ?? null, idempotencyKey ?? null],
      );
      return {
        transaction: this._mapTransaction(inserted.rows[0]),
        balanceGNF: balance - amount,
        duplicated: false,
      };
    });
  }

  async _lockWallet(client, userId) {
    const result = await client.query(
      'select balance_gnf from wallets where user_id = $1 for update',
      [userId],
    );
    if (!result.rowCount) throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    return Number(result.rows[0].balance_gnf);
  }

  async _settle(transactionId, action) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from transactions where id = $1 for update',
        [transactionId],
      );
      if (!found.rowCount) {
        throw new ApiError('transaction_not_found', 'Opération inconnue', 404);
      }
      const row = found.rows[0];
      if (row.status !== 'pending') {
        throw new ApiError('invalid_state', 'Opération déjà traitée', 409);
      }
      const amount = Number(row.amount_gnf);
      if (action === 'confirm' && amount > 0) {
        await client.query(
          'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
          [amount, row.user_id],
        );
      }
      if (action === 'cancel' && amount < 0) {
        await client.query(
          'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
          [-amount, row.user_id],
        );
      }
      const updated = await client.query(
        `update transactions set status = $1, settled_at = now() where id = $2 returning *`,
        [action === 'confirm' ? 'completed' : 'cancelled', transactionId],
      );
      const wallet = await client.query('select balance_gnf from wallets where user_id = $1', [
        row.user_id,
      ]);
      return {
        transaction: this._mapTransaction(updated.rows[0]),
        balanceGNF: Number(wallet.rows[0].balance_gnf),
      };
    });
  }

  confirmTransaction(transactionId) {
    return this._settle(transactionId, 'confirm');
  }

  cancelTransaction(transactionId) {
    return this._settle(transactionId, 'cancel');
  }

  async getTransaction(transactionId) {
    const result = await this.pool.query(
      'select * from transactions where id = $1',
      [transactionId],
    );
    if (!result.rowCount) {
      throw new ApiError('transaction_not_found', 'Opération inconnue', 404);
    }
    return this._mapTransaction(result.rows[0]);
  }

  /** Archive une partie terminée (upsert : rejouer l'archive est sans effet). */
  async recordGame(state) {
    const toTimestamp = (ms) => (Number.isFinite(ms) ? new Date(ms) : null);
    const values = [
      state.gameId,
      state.gameType ?? 'chess',
      state.players?.white ?? null,
      state.players?.black ?? null,
      state.result?.status ?? 'playing',
      state.result?.reason ?? 'none',
      state.result?.winner ?? null,
      state.result?.moveCount ?? state.moveCount ?? 0,
      toTimestamp(state.startedAt),
      toTimestamp(state.finishedAt),
      JSON.stringify(state),
    ];
    const result = await this.pool.query(
      `insert into games
         (id, game, white_user_id, black_user_id, result_status, result_reason,
          winner, move_count, started_at, finished_at, state)
       values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11::jsonb)
       on conflict (id) do update set
         result_status = excluded.result_status,
         result_reason = excluded.result_reason,
         winner        = excluded.winner,
         move_count    = excluded.move_count,
         finished_at   = excluded.finished_at,
         state         = excluded.state
       returning *`,
      values,
    );
    return this._mapGame(result.rows[0]);
  }

  /** Supprime une partie jamais jouée (en attente annulée ou expirée). */
  async deleteGame(gameId) {
    const result = await this.pool.query('delete from games where id = $1', [
      String(gameId),
    ]);
    return result.rowCount > 0;
  }

  async listGames(userId, { limit = 20 } = {}) {
    const result = await this.pool.query(
      `select g.*, wu.display_name as white_name, bu.display_name as black_name
         from games g
         left join users wu on wu.id = g.white_user_id
         left join users bu on bu.id = g.black_user_id
        where g.finished_at is not null
          and (g.white_user_id = $1 or g.black_user_id = $1)
        order by g.finished_at desc nulls last, g.created_at desc
        limit $2`,
      [userId, Math.max(1, Math.min(Number(limit) || 20, 100))],
    );
    return result.rows.map((row) => this._mapGame(row));
  }

  /**
   * Toutes les parties d'un joueur (terminées, en cours ou en attente), de la
   * plus récente à la plus ancienne, pour la fiche joueur administrateur.
   */
  async listPlayerGames(userId, { limit = 20 } = {}) {
    const result = await this.pool.query(
      `select g.*, wu.display_name as white_name, bu.display_name as black_name
         from games g
         left join users wu on wu.id = g.white_user_id
         left join users bu on bu.id = g.black_user_id
        where g.white_user_id = $1 or g.black_user_id = $1
        order by coalesce(g.finished_at, g.created_at) desc, g.created_at desc
        limit $2`,
      [userId, Math.max(1, Math.min(Number(limit) || 20, 100))],
    );
    return result.rows.map((row) => this._mapGame(row));
  }

  /**
   * Parties non terminées, pour la reprise après redémarrage. On ne renvoie
   * que celles qui ont un état sérialisé exploitable.
   */
  async listActiveGames() {
    const result = await this.pool.query(
      `select * from games
        where finished_at is null
        order by created_at asc`,
    );
    return result.rows.map((row) => this._mapGame(row));
  }

  async getGame(gameId) {
    const result = await this.pool.query('select * from games where id = $1', [gameId]);
    if (!result.rowCount) throw new ApiError('game_not_found', 'Partie inconnue', 404);
    return this._mapGame(result.rows[0]);
  }

  _mapGame(row) {
    return {
      id: row.id,
      game: row.game,
      whiteUserId: row.white_user_id,
      blackUserId: row.black_user_id,
      whiteName: row.white_name ?? null,
      blackName: row.black_name ?? null,
      resultStatus: row.result_status,
      resultReason: row.result_reason,
      winner: row.winner,
      moveCount: Number(row.move_count),
      startedAt: row.started_at instanceof Date ? row.started_at.getTime() : row.started_at,
      finishedAt: row.finished_at instanceof Date ? row.finished_at.getTime() : row.finished_at,
      state: row.state,
      createdAt: row.created_at instanceof Date ? row.created_at.getTime() : row.created_at,
    };
  }

  // --- KYC ---------------------------------------------------------------

  _mapKyc(row) {
    const birthDate =
      row.date_of_birth instanceof Date
        ? row.date_of_birth.toISOString().slice(0, 10)
        : String(row.date_of_birth ?? '').slice(0, 10);
    return {
      id: row.id,
      userId: row.user_id,
      fullName: row.full_name,
      dateOfBirth: birthDate,
      idType: row.id_type,
      idNumberHash: row.id_number_hash,
      idNumberLast4: row.id_number_last4,
      documentMimeType: row.document_mime,
      documentBase64: row.document_data,
      status: row.status,
      rejectionReason: row.rejection_reason,
      submittedAt: row.submitted_at,
      reviewedAt: row.reviewed_at,
      phone: row.phone ?? row.account_phone ?? null,
      email: row.email ?? null,
      displayName: row.display_name ?? null,
    };
  }

  async getKycStatus(userId) {
    const result = await this.pool.query(
      `select status from kyc_submissions
        where user_id = $1
        order by submitted_at desc
        limit 1`,
      [userId],
    );
    return result.rows[0]?.status ?? 'not_submitted';
  }

  async getKycSubmission(userId) {
    const result = await this.pool.query(
      `select * from kyc_submissions
        where user_id = $1
        order by submitted_at desc
        limit 1`,
      [userId],
    );
    return result.rowCount ? this._mapKyc(result.rows[0]) : null;
  }

  async submitKyc({ userId, ...input }) {
    const validated = validateKycInput(input);
    return withTransaction(this.pool, async (client) => {
      const user = await client.query('select id from users where id = $1 for update', [
        userId,
      ]);
      if (!user.rowCount) {
        throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
      }
      const latest = await client.query(
        `select status from kyc_submissions
          where user_id = $1
          order by submitted_at desc
          limit 1
          for update`,
        [userId],
      );
      const status = latest.rows[0]?.status;
      if (status === 'pending') {
        throw new ApiError(
          'kyc_pending',
          'Votre dossier est déjà en cours de vérification',
          409,
        );
      }
      if (status === 'verified') {
        throw new ApiError(
          'kyc_already_verified',
          'Votre identité est déjà vérifiée',
          409,
        );
      }
      const inserted = await client.query(
        `insert into kyc_submissions
           (id, user_id, phone, full_name, date_of_birth, id_type, id_number_hash,
            id_number_last4, document_mime, document_data)
         values ($1, $2, $3, $4, $5::date, $6, $7, $8, $9, $10)
         returning *`,
        [
          newId('kyc'),
          userId,
          validated.phone,
          validated.fullName,
          validated.dateOfBirth,
          validated.idType,
          validated.idNumberHash,
          validated.idNumberLast4,
          validated.documentMimeType,
          validated.documentBase64,
        ],
      );
      return this._mapKyc(inserted.rows[0]);
    });
  }

  async listKycSubmissions({ status = null, limit = 100 } = {}) {
    const values = [];
    let where = '';
    if (status) {
      values.push(status);
      where = 'where k.status = $1';
    }
    values.push(Math.max(1, Math.min(Number(limit) || 100, 200)));
    const result = await this.pool.query(
      `select k.*, u.phone as account_phone, u.email, u.display_name
         from kyc_submissions k
         join users u on u.id = k.user_id
         ${where}
        order by k.submitted_at asc
        limit $${values.length}`,
      values,
    );
    return result.rows.map((row) => this._mapKyc(row));
  }

  async getKycDocument(submissionId) {
    const result = await this.pool.query(
      'select document_mime, document_data from kyc_submissions where id = $1',
      [submissionId],
    );
    if (!result.rowCount) {
      throw new ApiError('kyc_not_found', 'Dossier KYC inconnu', 404);
    }
    return {
      mimeType: result.rows[0].document_mime,
      data: Buffer.from(result.rows[0].document_data, 'base64'),
    };
  }

  async reviewKyc(submissionId, { decision, reason = null } = {}) {
    if (decision !== 'verified' && decision !== 'rejected') {
      throw new ApiError('invalid_decision', 'Décision invalide');
    }
    if (decision === 'rejected' && !String(reason ?? '').trim()) {
      throw new ApiError('missing_reason', 'Motif de refus obligatoire');
    }
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from kyc_submissions where id = $1 for update',
        [submissionId],
      );
      if (!found.rowCount) {
        throw new ApiError('kyc_not_found', 'Dossier KYC inconnu', 404);
      }
      if (found.rows[0].status !== 'pending') {
        throw new ApiError('kyc_already_reviewed', 'Dossier déjà traité', 409);
      }
      const updated = await client.query(
        `update kyc_submissions
            set status = $1,
                rejection_reason = $2,
                reviewed_at = now()
          where id = $3
          returning *`,
        [
          decision,
          decision === 'rejected' ? String(reason).trim().slice(0, 500) : null,
          submissionId,
        ],
      );
      return this._mapKyc(updated.rows[0]);
    });
  }

  // --- Classement et statistiques ---------------------------------------

  async getPlayerStats(userId) {
    const user = await this.pool.query('select display_name from users where id = $1', [
      userId,
    ]);
    if (!user.rowCount) {
      throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
    }
    const result = await this.pool.query(
      `select
         count(g.id) as games,
         coalesce(sum(case
           when (g.winner = 'white' and g.white_user_id = $1)
             or (g.winner = 'black' and g.black_user_id = $1)
           then 1 else 0 end), 0) as wins,
         coalesce(sum(case
           when g.result_status = 'draw' then 1 else 0 end), 0) as draws,
         coalesce(sum(case
           when g.result_status <> 'draw' and g.winner is not null
             and not ((g.winner = 'white' and g.white_user_id = $1)
               or (g.winner = 'black' and g.black_user_id = $1))
           then 1 else 0 end), 0) as losses
       from games g
      where g.finished_at is not null
        and (g.white_user_id = $1 or g.black_user_id = $1)`,
      [userId],
    );
    const row = result.rows[0];
    const wins = Number(row.wins);
    const draws = Number(row.draws);
    return {
      userId,
      displayName: user.rows[0].display_name,
      games: Number(row.games),
      wins,
      draws,
      losses: Number(row.losses),
      points: wins * 3 + draws,
    };
  }

  async listLeaderboard({ limit = 20 } = {}) {
    const result = await this.pool.query(
      `select
         u.id as user_id,
         u.display_name,
         count(g.id) as games,
         coalesce(sum(case
           when (g.winner = 'white' and g.white_user_id = u.id)
             or (g.winner = 'black' and g.black_user_id = u.id)
           then 1 else 0 end), 0) as wins,
         coalesce(sum(case
           when g.result_status = 'draw' then 1 else 0 end), 0) as draws,
         coalesce(sum(case
           when g.result_status <> 'draw' and g.winner is not null
             and not ((g.winner = 'white' and g.white_user_id = u.id)
               or (g.winner = 'black' and g.black_user_id = u.id))
           then 1 else 0 end), 0) as losses
       from users u
       join games g
         on (g.white_user_id = u.id or g.black_user_id = u.id)
        and g.finished_at is not null
      group by u.id, u.display_name
      order by wins desc, draws desc, games asc, u.display_name asc
      limit $1`,
      [Math.max(1, Math.min(Number(limit) || 20, 200))],
    );
    return result.rows.map((row, index) => {
      const wins = Number(row.wins);
      const draws = Number(row.draws);
      return {
        userId: row.user_id,
        displayName: row.display_name,
        games: Number(row.games),
        wins,
        draws,
        losses: Number(row.losses),
        points: wins * 3 + draws,
        rank: index + 1,
      };
    });
  }

  async listTournaments() {
    // Deux requêtes plutôt qu'une sous-requête corrélée : plus lisible et
    // portable d'un moteur PostgreSQL à l'autre.
    const tournaments = await this.pool.query(
      'select * from tournaments order by created_at desc',
    );
    const counts = await this.pool.query(
      'select tournament_id, count(*) as players from tournament_entries group by tournament_id',
    );
    const playersById = new Map(
      counts.rows.map((row) => [row.tournament_id, Number(row.players)]),
    );
    return tournaments.rows.map((row) =>
      this._mapTournament(row, playersById.get(row.id) ?? 0),
    );
  }

  async getTournament(tournamentId) {
    const result = await this.pool.query('select * from tournaments where id = $1', [
      tournamentId,
    ]);
    if (!result.rowCount) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    const count = await this.pool.query(
      'select count(*) as players from tournament_entries where tournament_id = $1',
      [tournamentId],
    );
    return this._mapTournament(result.rows[0], Number(count.rows[0].players));
  }

  async joinTournament({ userId, tournamentId, idempotencyKey }) {
    try {
      return await withTransaction(this.pool, async (client) => {
        // Le verrou sur la ligne du tournoi sérialise les inscriptions : deux
        // joueurs qui cliquent en même temps ne peuvent pas dépasser la capacité.
        const found = await client.query(
          'select * from tournaments where id = $1 for update',
          [tournamentId],
        );
        if (!found.rowCount) throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
        // Le verrou du portefeuille sérialise toutes les opérations d'argent du
        // joueur, y compris deux inscriptions simultanées à deux tournois avec
        // la même clé d'idempotence.
        const balance = await this._lockWallet(client, userId);

        const duplicate = await this._findTransactionByKey(client, userId, idempotencyKey);
        if (duplicate) {
          if (
            duplicate.kind !== 'entry_fee' ||
            duplicate.reference !== tournamentId
          ) {
            throw new ApiError(
              'idempotency_conflict',
              'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
              409,
            );
          }
          const count = await client.query(
            'select count(*) as total from tournament_entries where tournament_id = $1',
            [tournamentId],
          );
          return {
            tournament: this._mapTournament(found.rows[0], Number(count.rows[0].total)),
            transaction: duplicate,
            balanceGNF: balance,
            duplicated: true,
          };
        }

        const tournament = this._mapTournament(found.rows[0], 0);
        if (tournament.status !== 'open') {
          throw new ApiError('tournament_closed', 'Les inscriptions sont fermées', 409);
        }
        const already = await client.query(
          'select id from tournament_entries where tournament_id = $1 and user_id = $2',
          [tournamentId, userId],
        );
        if (already.rowCount) {
          throw new ApiError('already_joined', 'Vous êtes déjà inscrit à ce tournoi', 409);
        }
        const count = await client.query(
          'select count(*) as total from tournament_entries where tournament_id = $1',
          [tournamentId],
        );
        const players = Number(count.rows[0].total);
        if (players >= tournament.maxPlayers) {
          throw new ApiError('tournament_full', 'Le tournoi est complet', 409);
        }
        if (balance < tournament.entryFeeGnf) {
          throw new ApiError(
            'insufficient_funds',
            `Solde insuffisant (${tournament.entryFeeGnf} GNF requis)`,
          );
        }

        const transactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
           values ($1, $2, 'entry_fee', $3::bigint, 'completed', $4, $5, now())`,
          [transactionId, userId, -tournament.entryFeeGnf, tournamentId, idempotencyKey ?? null],
        );
        await client.query(
          'update wallets set balance_gnf = balance_gnf - $1::bigint, updated_at = now() where user_id = $2',
          [tournament.entryFeeGnf, userId],
        );
        // La mise à jour renvoie la ligne telle qu'elle est dans la transaction
        // en cours : la réponse ne dépend pas d'une autre connexion du pool.
        const updated = await client.query(
          `update tournaments
              set prize_pool_gnf = prize_pool_gnf + $1::bigint
            where id = $2
            returning *`,
          [tournament.entryFeeGnf, tournamentId],
        );
        await client.query(
          'insert into tournament_entries (id, tournament_id, user_id, paid_transaction_id) values ($1, $2, $3, $4)',
          [newId('entry'), tournamentId, userId, transactionId],
        );

        return {
          tournament: this._mapTournament(updated.rows[0], players + 1),
          transaction: {
            id: transactionId,
            userId,
            kind: 'entry_fee',
            amountGNF: -tournament.entryFeeGnf,
            status: 'completed',
            reference: tournamentId,
            idempotencyKey: idempotencyKey ?? null,
          },
          balanceGNF: balance - tournament.entryFeeGnf,
          duplicated: false,
        };
      });
    } catch (error) {
      if (error?.code === '23505') {
        if (String(error.constraint ?? '').includes('tournament_entries')) {
          throw new ApiError('already_joined', 'Vous êtes déjà inscrit à ce tournoi', 409);
        }
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      throw error;
    }
  }

  // --- Administration des tournois ---------------------------------------

  async createTournament(input) {
    const fields = validateTournamentFields(input, { requireName: true });
    const id = newId('tournament');
    const result = await this.pool.query(
      `insert into tournaments
         (id, name, game, format, entry_fee_gnf, max_players, rounds,
          move_time_ms, status, prize_pool_gnf, starts_at)
       values ($1, $2, $3, $4, $5::bigint, $6, $7, $8, 'open', $9::bigint, $10)
       returning *`,
      [
        id,
        fields.name,
        fields.game,
        fields.format,
        fields.entryFeeGnf,
        fields.maxPlayers,
        fields.rounds,
        fields.moveTimeMs,
        fields.prizePoolGnf,
        fields.startsAt,
      ],
    );
    return this._mapTournament(result.rows[0], 0);
  }

  async updateTournament(tournamentId, input) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from tournaments where id = $1 for update',
        [tournamentId],
      );
      if (!found.rowCount) {
        throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
      }
      const current = this._mapTournament(found.rows[0], 0);
      const fields = validateTournamentFields(input, { requireName: false });

      if (input?.status !== undefined) {
        const status = String(input.status);
        if (!TOURNAMENT_EDITABLE_STATUSES.has(status)) {
          throw new ApiError(
            'invalid_status',
            'Utilisez la clôture ou l’annulation pour terminer un tournoi',
          );
        }
        fields.status = status;
      }
      if (Object.keys(fields).length === 0) {
        throw new ApiError('no_changes', 'Aucune modification fournie');
      }

      const count = await client.query(
        'select count(*) as total from tournament_entries where tournament_id = $1',
        [tournamentId],
      );
      const players = Number(count.rows[0].total);
      if (
        players > 0 &&
        ((fields.entryFeeGnf !== undefined &&
          fields.entryFeeGnf !== current.entryFeeGnf) ||
          (fields.maxPlayers !== undefined && fields.maxPlayers < players))
      ) {
        throw new ApiError(
          'tournament_started',
          'Les inscriptions ont commencé : frais et capacité ne sont plus modifiables',
          409,
        );
      }

      const columns = {
        name: 'name',
        game: 'game',
        format: 'format',
        entryFeeGnf: 'entry_fee_gnf',
        maxPlayers: 'max_players',
        rounds: 'rounds',
        moveTimeMs: 'move_time_ms',
        prizePoolGnf: 'prize_pool_gnf',
        startsAt: 'starts_at',
        status: 'status',
      };
      const values = [];
      const sets = [];
      for (const [key, column] of Object.entries(columns)) {
        if (fields[key] === undefined) continue;
        values.push(fields[key]);
        sets.push(`${column} = $${values.length}`);
      }
      values.push(tournamentId);
      const updated = await client.query(
        `update tournaments set ${sets.join(', ')}
          where id = $${values.length}
          returning *`,
        values,
      );
      return this._mapTournament(updated.rows[0], players);
    });
  }

  async listTournamentEntries(tournamentId) {
    const tournament = await this.pool.query(
      'select id from tournaments where id = $1',
      [tournamentId],
    );
    if (!tournament.rowCount) {
      throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
    }
    const result = await this.pool.query(
      `select te.user_id, te.paid_transaction_id, te.created_at,
              u.display_name, u.phone,
              coalesce(w.balance_gnf, 0) as balance_gnf
         from tournament_entries te
         join users u on u.id = te.user_id
         left join wallets w on w.user_id = te.user_id
        where te.tournament_id = $1
        order by te.created_at asc`,
      [tournamentId],
    );
    const kyc = await this.pool.query(
      'select user_id, status, submitted_at from kyc_submissions order by submitted_at asc',
    );
    const latestKyc = new Map();
    for (const row of kyc.rows) latestKyc.set(row.user_id, row.status);

    return result.rows.map((row) => ({
      userId: row.user_id,
      displayName: row.display_name,
      phone: row.phone,
      balanceGNF: Number(row.balance_gnf),
      kycStatus: latestKyc.get(row.user_id) ?? 'not_submitted',
      paidTransactionId: row.paid_transaction_id,
      joinedAt: row.created_at,
    }));
  }

  async settleTournament(tournamentId, { winners } = {}) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from tournaments where id = $1 for update',
        [tournamentId],
      );
      if (!found.rowCount) {
        throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
      }
      const row = found.rows[0];
      const tournament = this._mapTournament(row, 0);
      if (tournament.status === 'finished') {
        throw new ApiError('tournament_finished', 'Tournoi déjà clôturé', 409);
      }
      if (tournament.status === 'cancelled') {
        throw new ApiError('tournament_cancelled', 'Tournoi annulé', 409);
      }
      if (!Array.isArray(winners) || winners.length === 0) {
        throw new ApiError('invalid_winners', 'Indiquez au moins un gagnant');
      }

      const entries = await client.query(
        'select user_id from tournament_entries where tournament_id = $1',
        [tournamentId],
      );
      const registered = new Set(entries.rows.map((entry) => entry.user_id));
      const seen = new Set();
      let totalPaidGNF = 0;
      for (const winner of winners) {
        const userId = String(winner?.userId ?? '');
        const amountGNF = Number(winner?.amountGNF);
        if (!userId || seen.has(userId)) {
          throw new ApiError('invalid_winners', 'Gagnant en double ou identifiant manquant');
        }
        if (!Number.isSafeInteger(amountGNF) || amountGNF <= 0) {
          throw new ApiError('invalid_prize', 'Montant du prix invalide');
        }
        if (!registered.has(userId)) {
          throw new ApiError(
            'player_not_registered',
            'Un gagnant ne participe pas à ce tournoi',
          );
        }
        seen.add(userId);
        totalPaidGNF += amountGNF;
      }
      if (totalPaidGNF > tournament.prizePoolGnf) {
        throw new ApiError(
          'prize_exceeds_pool',
          `La cagnotte disponible est de ${tournament.prizePoolGnf} GNF`,
        );
      }

      const payouts = [];
      for (const winner of winners) {
        const userId = String(winner.userId);
        const amountGNF = Number(winner.amountGNF);
        const transactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, settled_at)
           values ($1, $2, 'tournament_prize', $3::bigint, 'completed', $4, now())`,
          [transactionId, userId, amountGNF, tournamentId],
        );
        await client.query(
          'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
          [amountGNF, userId],
        );
        payouts.push({ userId, amountGNF, transactionId });
      }
      await client.query(
        `update tournaments set status = 'finished' where id = $1`,
        [tournamentId],
      );
      const count = await client.query(
        'select count(*) as total from tournament_entries where tournament_id = $1',
        [tournamentId],
      );

      return {
        tournament: this._mapTournament(
          { ...row, status: 'finished' },
          Number(count.rows[0].total),
        ),
        payouts,
        totalPaidGNF,
        remainingPrizePoolGNF: tournament.prizePoolGnf - totalPaidGNF,
      };
    });
  }

  async cancelTournament(tournamentId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from tournaments where id = $1 for update',
        [tournamentId],
      );
      if (!found.rowCount) {
        throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
      }
      const row = found.rows[0];
      if (row.status === 'finished') {
        throw new ApiError('tournament_finished', 'Tournoi déjà clôturé', 409);
      }
      if (row.status === 'cancelled') {
        throw new ApiError('tournament_cancelled', 'Tournoi déjà annulé', 409);
      }

      const entries = await client.query(
        `select te.user_id, t.amount_gnf
           from tournament_entries te
           join transactions t on t.id = te.paid_transaction_id
          where te.tournament_id = $1`,
        [tournamentId],
      );
      const refunds = [];
      let refundedGNF = 0;
      for (const entry of entries.rows) {
        const amountGNF = Math.abs(Number(entry.amount_gnf));
        if (amountGNF <= 0) continue;
        const transactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, settled_at)
           values ($1, $2, 'entry_refund', $3::bigint, 'completed', $4, now())`,
          [transactionId, entry.user_id, amountGNF, tournamentId],
        );
        await client.query(
          'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
          [amountGNF, entry.user_id],
        );
        refundedGNF += amountGNF;
        refunds.push({ userId: entry.user_id, amountGNF, transactionId });
      }
      await client.query(
        `update tournaments set status = 'cancelled' where id = $1`,
        [tournamentId],
      );
      const count = await client.query(
        'select count(*) as total from tournament_entries where tournament_id = $1',
        [tournamentId],
      );
      return {
        tournament: this._mapTournament(
          { ...row, status: 'cancelled' },
          Number(count.rows[0].total),
        ),
        refunds,
        refundedGNF,
      };
    });
  }

  /** Rembourse un inscrit non retenu sur la grille de départ. */
  async refundTournamentEntry(tournamentId, userId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from tournaments where id = $1 for update',
        [tournamentId],
      );
      if (!found.rowCount) {
        throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
      }
      if (found.rows[0].status !== 'open') {
        throw new ApiError('tournament_started', 'Les inscriptions sont closes', 409);
      }
      const entry = await client.query(
        `select te.paid_transaction_id, t.amount_gnf
           from tournament_entries te
           left join transactions t on t.id = te.paid_transaction_id
          where te.tournament_id = $1 and te.user_id = $2`,
        [tournamentId, userId],
      );
      if (!entry.rowCount) {
        throw new ApiError('player_not_registered', 'Ce joueur n’est pas inscrit', 404);
      }
      const amountGNF = Math.abs(Number(entry.rows[0].amount_gnf ?? 0));
      let transactionId = null;
      if (amountGNF > 0) {
        transactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, settled_at)
           values ($1, $2, 'entry_refund', $3::bigint, 'completed', $4, now())`,
          [transactionId, userId, amountGNF, tournamentId],
        );
        await client.query(
          'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
          [amountGNF, userId],
        );
        await client.query(
          `update tournaments
              set prize_pool_gnf = greatest(0, prize_pool_gnf - $1::bigint)
            where id = $2`,
          [amountGNF, tournamentId],
        );
      }
      await client.query(
        'delete from tournament_entries where tournament_id = $1 and user_id = $2',
        [tournamentId, userId],
      );
      return { userId, amountGNF, transactionId };
    });
  }

  /** Clôture sans versement (tournoi gratuit sans cagnotte). */
  async closeTournament(tournamentId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from tournaments where id = $1 for update',
        [tournamentId],
      );
      if (!found.rowCount) {
        throw new ApiError('tournament_not_found', 'Tournoi inconnu', 404);
      }
      if (found.rows[0].status === 'cancelled') {
        throw new ApiError('tournament_cancelled', 'Tournoi annulé', 409);
      }
      await client.query(
        `update tournaments set status = 'finished' where id = $1`,
        [tournamentId],
      );
      const count = await client.query(
        'select count(*) as total from tournament_entries where tournament_id = $1',
        [tournamentId],
      );
      return this._mapTournament(
        { ...found.rows[0], status: 'finished' },
        Number(count.rows[0].total),
      );
    });
  }

  // --- Défis 1v1 P2P (Lot 3) ---------------------------------------------

  getChallengeConfig() {
    return challenges.publicConfig({ commissionBps: this.challengeCommissionBps });
  }

  _mapChallenge(row) {
    return {
      id: row.id,
      creatorId: row.creator_id,
      creatorName: null,
      opponentId: row.opponent_id ?? null,
      opponentName: null,
      winnerId: row.winner_id ?? null,
      winnerName: null,
      stakeGNF: Number(row.stake_gnf),
      perMoveMs: Number(row.per_move_ms),
      commissionBps: Number(row.commission_bps),
      status: row.status,
      gameId: row.game_id ?? null,
      result: row.result ?? null,
      payoutGNF: Number(row.payout_gnf ?? 0),
      commissionGNF: Number(row.commission_gnf ?? 0),
      createdTxId: row.created_tx_id ?? null,
      acceptTxId: row.accept_tx_id ?? null,
      payoutTxId: row.payout_tx_id ?? null,
      createdAt: row.created_at,
      acceptedAt: row.accepted_at ?? null,
      finishedAt: row.finished_at ?? null,
      expiresAt: row.expires_at,
    };
  }

  async _attachChallengeNamesMany(client, list) {
    if (!list.length) return [];
    const ids = [
      ...new Set(
        list
          .flatMap((item) => [item.creatorId, item.opponentId, item.winnerId])
          .filter(Boolean),
      ),
    ];
    const names = new Map();
    if (ids.length) {
      const placeholders = ids.map((_, index) => `$${index + 1}`).join(', ');
      const result = await client.query(
        `select id, display_name from users where id in (${placeholders})`,
        ids,
      );
      for (const row of result.rows) names.set(row.id, row.display_name);
    }
    return list.map((item) => ({
      ...item,
      creatorName: names.get(item.creatorId) ?? 'Joueur',
      opponentName: item.opponentId
        ? names.get(item.opponentId) ?? 'Joueur'
        : null,
      winnerName: item.winnerId ? names.get(item.winnerId) ?? 'Joueur' : null,
    }));
  }

  async _attachChallengeNames(client, challenge) {
    if (!challenge) return null;
    const [view] = await this._attachChallengeNamesMany(client, [challenge]);
    return view ?? null;
  }

  async _challengeByIdIn(client, challengeId, { forUpdate = false } = {}) {
    const result = await client.query(
      `select * from challenges where id = $1${forUpdate ? ' for update' : ''}`,
      [String(challengeId ?? '')],
    );
    return result.rowCount ? this._mapChallenge(result.rows[0]) : null;
  }

  async _pgRefundChallengeStake(client, challenge, userId, now) {
    const key = `challenge_refund:${challenge.id}:${userId}`;
    const existing = await this._findTransactionByKey(client, userId, key);
    if (existing) return { transactionId: existing.id, duplicated: true };
    const transactionId = newId('tx');
    await client.query(
      `insert into transactions
         (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
       values ($1, $2, 'challenge_refund', $3::bigint, 'completed', $4, $5, $6)`,
      [transactionId, userId, challenge.stakeGNF, challenge.id, key, now],
    );
    await client.query(
      'update wallets set balance_gnf = balance_gnf + $1::bigint, updated_at = now() where user_id = $2',
      [challenge.stakeGNF, userId],
    );
    return { transactionId, duplicated: false };
  }

  async _pgExpireChallengeInTransaction(client, challenge, now) {
    const { transactionId, duplicated } = await this._pgRefundChallengeStake(
      client,
      challenge,
      challenge.creatorId,
      now,
    );
    await client.query(
      `update challenges
          set status = 'expired', result = 'expired', finished_at = $2,
              payout_gnf = stake_gnf, payout_tx_id = $3
        where id = $1`,
      [challenge.id, now, transactionId],
    );
    return duplicated ? 0 : challenge.stakeGNF;
  }

  async createChallenge({ creatorId, stakeGNF, perMoveMs, idempotencyKey }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    const stake = challenges.validateStakeGNF(stakeGNF);
    const moveTime = challenges.validatePerMoveMs(perMoveMs);
    const result = await withTransaction(this.pool, async (client) => {
      const balance = await this._lockWallet(client, creatorId);
      const duplicate = await this._findTransactionByKey(client, creatorId, key);
      if (duplicate) {
        const existing =
          duplicate.kind === 'challenge_escrow' && duplicate.reference
            ? await this._challengeByIdIn(client, duplicate.reference)
            : null;
        if (
          !existing ||
          existing.creatorId !== creatorId ||
          existing.createdTxId !== duplicate.id
        ) {
          throw new ApiError(
            'idempotency_conflict',
            'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
            409,
          );
        }
        return {
          challenge: existing,
          transaction: duplicate,
          balanceGNF: balance,
          duplicated: true,
        };
      }
      if (balance < stake) {
        throw new ApiError(
          'insufficient_funds',
          `Solde insuffisant (${stake} GNF requis)`,
        );
      }
      const now = new Date();
      const id = newId('challenge');
      const transactionId = newId('tx');
      const expiresAt = challenges.openExpiresAt(now.getTime());
      await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'challenge_escrow', $3::bigint, 'completed', $4, $5, $6)`,
        [transactionId, creatorId, -stake, id, key, now],
      );
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
          where user_id = $2`,
        [stake, creatorId],
      );
      const inserted = await client.query(
        `insert into challenges
           (id, creator_id, stake_gnf, per_move_ms, commission_bps, status,
            created_tx_id, created_at, expires_at)
         values ($1, $2, $3::bigint, $4, $5, 'open', $6, $7, $8)
         returning *`,
        [
          id,
          creatorId,
          stake,
          moveTime,
          this.challengeCommissionBps,
          transactionId,
          now,
          expiresAt,
        ],
      );
      return {
        challenge: this._mapChallenge(inserted.rows[0]),
        transaction: {
          id: transactionId,
          userId: creatorId,
          kind: 'challenge_escrow',
          amountGNF: -stake,
          status: 'completed',
          reference: id,
          idempotencyKey: key,
          createdAt: now,
          settledAt: now,
        },
        balanceGNF: balance - stake,
        duplicated: false,
      };
    });
    const challenge = await this._attachChallengeNames(this.pool, result.challenge);
    return { ...result, challenge };
  }

  async getChallenge(challengeId) {
    await this.expireOpenChallenges();
    const challenge = await this._challengeByIdIn(this.pool, challengeId);
    if (!challenge) throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
    return this._attachChallengeNames(this.pool, challenge);
  }

  async listOpenChallenges({ excludeUserId = null, limit = 50 } = {}) {
    await this.expireOpenChallenges();
    const max = clampLimit(limit, 50, 100);
    const result = excludeUserId
      ? await this.pool.query(
          `select * from challenges
            where status = 'open' and creator_id <> $1
            order by created_at desc
            limit $2`,
          [excludeUserId, max],
        )
      : await this.pool.query(
          `select * from challenges
            where status = 'open'
            order by created_at desc
            limit $1`,
          [max],
        );
    return this._attachChallengeNamesMany(
      this.pool,
      result.rows.map((row) => this._mapChallenge(row)),
    );
  }

  async listUserChallenges(userId, { limit = 50 } = {}) {
    await this.expireOpenChallenges();
    const result = await this.pool.query(
      `select * from challenges
        where creator_id = $1 or opponent_id = $1
        order by created_at desc
        limit $2`,
      [userId, clampLimit(limit, 50, 100)],
    );
    return this._attachChallengeNamesMany(
      this.pool,
      result.rows.map((row) => this._mapChallenge(row)),
    );
  }

  async listAllChallenges({ status = null, limit = 100 } = {}) {
    await this.expireOpenChallenges();
    const filter = status && status !== 'all' ? String(status) : null;
    if (filter && !challenges.CHALLENGE_STATUSES.includes(filter)) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    const max = clampLimit(limit, 100, 500);
    const result = filter
      ? await this.pool.query(
          `select * from challenges where status = $1 order by created_at desc limit $2`,
          [filter, max],
        )
      : await this.pool.query(
          `select * from challenges order by created_at desc limit $1`,
          [max],
        );
    return this._attachChallengeNamesMany(
      this.pool,
      result.rows.map((row) => this._mapChallenge(row)),
    );
  }

  async listChallengesByStatus(status) {
    const result = await this.pool.query(
      `select * from challenges where status = $1 order by created_at desc limit 500`,
      [status],
    );
    return this._attachChallengeNamesMany(
      this.pool,
      result.rows.map((row) => this._mapChallenge(row)),
    );
  }

  async acceptChallenge({ challengeId, userId, idempotencyKey }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    const id = String(challengeId ?? '');
    const outcome = await withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from challenges where id = $1 for update',
        [id],
      );
      const challenge = found.rowCount ? this._mapChallenge(found.rows[0]) : null;
      const balance = await this._lockWallet(client, userId);
      const duplicate = await this._findTransactionByKey(client, userId, key);
      if (duplicate) {
        if (duplicate.kind !== 'challenge_escrow' || duplicate.reference !== id) {
          throw new ApiError(
            'idempotency_conflict',
            'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
            409,
          );
        }
        if (!challenge || challenge.acceptTxId !== duplicate.id) {
          throw new ApiError(
            'idempotency_conflict',
            'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
            409,
          );
        }
        if (challenge.status === 'cancelled' || challenge.status === 'expired') {
          throw new ApiError('challenge_cancelled', 'Ce défi a été annulé', 409);
        }
        return {
          challenge,
          transaction: duplicate,
          balanceGNF: balance,
          duplicated: true,
        };
      }
      if (!challenge) {
        throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
      }
      if (challenge.creatorId === userId) {
        throw new ApiError(
          'cannot_accept_own_challenge',
          'Vous ne pouvez pas accepter votre propre défi',
          409,
        );
      }
      const now = new Date();
      if (
        challenge.status === 'open' &&
        challenges.isExpired(challenge, now.getTime())
      ) {
        await this._pgExpireChallengeInTransaction(client, challenge, now);
        return { expired: true };
      }
      if (challenge.status !== 'open') {
        throw new ApiError('challenge_not_open', 'Ce défi n’est plus ouvert', 409);
      }
      if (balance < challenge.stakeGNF) {
        throw new ApiError(
          'insufficient_funds',
          `Solde insuffisant (${challenge.stakeGNF} GNF requis)`,
        );
      }
      const transactionId = newId('tx');
      const gameId = newId('game');
      await client.query(
        `insert into transactions
           (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
         values ($1, $2, 'challenge_escrow', $3::bigint, 'completed', $4, $5, $6)`,
        [transactionId, userId, -challenge.stakeGNF, id, key, now],
      );
      await client.query(
        `update wallets
            set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
          where user_id = $2`,
        [challenge.stakeGNF, userId],
      );
      const updated = await client.query(
        `update challenges
            set opponent_id = $2, status = 'playing', accepted_at = $3,
                accept_tx_id = $4, game_id = $5
          where id = $1
          returning *`,
        [id, userId, now, transactionId, gameId],
      );
      return {
        challenge: this._mapChallenge(updated.rows[0]),
        transaction: {
          id: transactionId,
          userId,
          kind: 'challenge_escrow',
          amountGNF: -challenge.stakeGNF,
          status: 'completed',
          reference: id,
          idempotencyKey: key,
          createdAt: now,
          settledAt: now,
        },
        balanceGNF: balance - challenge.stakeGNF,
        duplicated: false,
      };
    });
    if (outcome.expired) {
      throw new ApiError('challenge_expired', 'Ce défi a expiré', 409);
    }
    const challenge = await this._attachChallengeNames(this.pool, outcome.challenge);
    return { ...outcome, challenge };
  }

  async cancelChallenge({ challengeId, userId }) {
    const outcome = await withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from challenges where id = $1 for update',
        [String(challengeId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
      }
      const challenge = this._mapChallenge(found.rows[0]);
      if (challenge.creatorId !== userId) {
        throw new ApiError(
          'forbidden',
          'Seul le créateur peut annuler ce défi',
          403,
        );
      }
      const now = new Date();
      if (
        challenge.status === 'open' &&
        challenges.isExpired(challenge, now.getTime())
      ) {
        await this._pgExpireChallengeInTransaction(client, challenge, now);
        return { expired: true };
      }
      if (challenge.status !== 'open') {
        throw new ApiError('challenge_not_open', 'Ce défi n’est plus ouvert', 409);
      }
      const balance = await this._lockWallet(client, userId);
      const { transactionId } = await this._pgRefundChallengeStake(
        client,
        challenge,
        userId,
        now,
      );
      const updated = await client.query(
        `update challenges
            set status = 'cancelled', result = 'cancelled', finished_at = $2,
                payout_gnf = stake_gnf, payout_tx_id = $3
          where id = $1
          returning *`,
        [challenge.id, now, transactionId],
      );
      return {
        challenge: this._mapChallenge(updated.rows[0]),
        transaction: {
          id: transactionId,
          userId,
          kind: 'challenge_refund',
          amountGNF: challenge.stakeGNF,
          status: 'completed',
          reference: challenge.id,
          idempotencyKey: `challenge_refund:${challenge.id}:${userId}`,
          createdAt: now,
          settledAt: now,
        },
        refundedGNF: challenge.stakeGNF,
        balanceGNF: balance + challenge.stakeGNF,
      };
    });
    if (outcome.expired) {
      throw new ApiError('challenge_expired', 'Ce défi a expiré', 409);
    }
    const challenge = await this._attachChallengeNames(this.pool, outcome.challenge);
    return { ...outcome, challenge };
  }

  async expireOpenChallenges({ now = Date.now() } = {}) {
    const at = new Date(now);
    const due = await this.pool.query(
      `select id from challenges
        where status = 'open' and expires_at <= $1
        order by expires_at asc
        limit 200`,
      [at],
    );
    let expired = 0;
    let refundedGNF = 0;
    for (const row of due.rows) {
      const outcome = await withTransaction(this.pool, async (client) => {
        const found = await client.query(
          'select * from challenges where id = $1 for update',
          [row.id],
        );
        if (!found.rowCount) return { skipped: true };
        const challenge = this._mapChallenge(found.rows[0]);
        if (
          challenge.status !== 'open' ||
          !challenges.isExpired(challenge, at.getTime())
        ) {
          return { skipped: true };
        }
        const refunded = await this._pgExpireChallengeInTransaction(
          client,
          challenge,
          at,
        );
        return { skipped: false, refunded };
      });
      if (!outcome.skipped) {
        expired += 1;
        refundedGNF += outcome.refunded;
      }
    }
    return { expired, refundedGNF };
  }

  async refundAcceptedChallenge({ challengeId, gameId = null } = {}) {
    const outcome = await withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from challenges where id = $1 for update',
        [String(challengeId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('challenge_not_found', 'Défi inconnu', 404);
      }
      const challenge = this._mapChallenge(found.rows[0]);
      if (gameId && challenge.gameId && challenge.gameId !== gameId) {
        throw new ApiError(
          'challenge_game_mismatch',
          'Partie inattendue pour ce défi',
          409,
        );
      }
      if (challenge.status !== 'playing') {
        return { challenge, refunds: [], refundedGNF: 0, duplicated: true };
      }
      const now = new Date();
      const refunds = [];
      for (const playerId of [challenge.creatorId, challenge.opponentId]) {
        if (!playerId) continue;
        const { transactionId, duplicated } = await this._pgRefundChallengeStake(
          client,
          challenge,
          playerId,
          now,
        );
        if (!duplicated) {
          refunds.push({
            userId: playerId,
            amountGNF: challenge.stakeGNF,
            transactionId,
          });
        }
      }
      const refundedGNF = refunds.reduce((sum, item) => sum + item.amountGNF, 0);
      const updated = await client.query(
        `update challenges
            set status = 'cancelled', result = 'cancelled', finished_at = $2,
                payout_gnf = $3::bigint, payout_tx_id = $4
          where id = $1
          returning *`,
        [challenge.id, now, refundedGNF, refunds[0]?.transactionId ?? null],
      );
      return {
        challenge: this._mapChallenge(updated.rows[0]),
        refunds,
        refundedGNF,
        duplicated: false,
      };
    });
    const challenge = await this._attachChallengeNames(this.pool, outcome.challenge);
    return { ...outcome, challenge };
  }

  async settleChallengeByGame({ gameId, result } = {}) {
    const id = String(gameId ?? '');
    const outcome = await withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from challenges where game_id = $1 for update',
        [id],
      );
      if (!found.rowCount) return null;
      const challenge = this._mapChallenge(found.rows[0]);
      if (challenge.status === 'finished' || challenge.status !== 'playing') {
        let transaction = null;
        if (challenge.payoutTxId) {
          const tx = await client.query(
            'select * from transactions where id = $1',
            [challenge.payoutTxId],
          );
          if (tx.rowCount) transaction = this._mapTransaction(tx.rows[0]);
        } else if (challenge.acceptTxId) {
          const tx = await client.query(
            'select * from transactions where id = $1',
            [challenge.acceptTxId],
          );
          if (tx.rowCount) transaction = this._mapTransaction(tx.rows[0]);
        }
        return { challenge, transaction, refunds: [], duplicated: true };
      }
      const now = new Date();
      const gameOutcome = challenges.resultForGame(result, challenge);
      if (gameOutcome.result === 'draw') {
        const refunds = [];
        let firstTransaction = null;
        for (const playerId of [challenge.creatorId, challenge.opponentId]) {
          if (!playerId) continue;
          const { transactionId, duplicated } =
            await this._pgRefundChallengeStake(client, challenge, playerId, now);
          if (!firstTransaction) {
            const tx = await client.query(
              'select * from transactions where id = $1',
              [transactionId],
            );
            firstTransaction = tx.rowCount
              ? this._mapTransaction(tx.rows[0])
              : null;
          }
          if (!duplicated) {
            refunds.push({
              userId: playerId,
              amountGNF: challenge.stakeGNF,
              transactionId,
            });
          }
        }
        const refundedGNF = refunds.reduce((sum, item) => sum + item.amountGNF, 0);
        const updated = await client.query(
          `update challenges
              set status = 'finished', result = 'draw', winner_id = null,
                  finished_at = $2, payout_gnf = $3::bigint,
                  commission_gnf = 0, payout_tx_id = $4
            where id = $1
            returning *`,
          [challenge.id, now, refundedGNF, firstTransaction?.id ?? null],
        );
        return {
          challenge: this._mapChallenge(updated.rows[0]),
          transaction: firstTransaction,
          refunds,
          duplicated: false,
        };
      }

      const winnerId = gameOutcome.winnerId;
      const commission = challenges.commissionGNF(
        challenge.stakeGNF,
        challenge.commissionBps,
      );
      const payout = challenges.winnerPayoutGNF(
        challenge.stakeGNF,
        challenge.commissionBps,
      );
      const key = `challenge_payout:${challenge.id}:${winnerId}`;
      const existing = await this._findTransactionByKey(client, winnerId, key);
      let transaction = existing;
      if (!existing) {
        const transactionId = newId('tx');
        const insertedTx = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
           values ($1, $2, 'challenge_payout', $3::bigint, 'completed', $4, $5, $6)
           returning *`,
          [transactionId, winnerId, payout, challenge.id, key, now],
        );
        transaction = this._mapTransaction(insertedTx.rows[0]);
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [payout, winnerId],
        );
      }
      const updated = await client.query(
        `update challenges
            set status = 'finished', result = $2, winner_id = $3,
                finished_at = $4, payout_gnf = $5::bigint,
                commission_gnf = $6, payout_tx_id = $7
          where id = $1
          returning *`,
        [
          challenge.id,
          gameOutcome.result,
          winnerId,
          now,
          payout,
          commission,
          transaction.id,
        ],
      );
      return {
        challenge: this._mapChallenge(updated.rows[0]),
        transaction,
        refunds: [],
        duplicated: false,
      };
    });
    if (!outcome) return null;
    const challenge = await this._attachChallengeNames(this.pool, outcome.challenge);
    return { ...outcome, challenge };
  }

  // --- Concours de pronostics football (Lot 3) ----------------------------

  _mapPronosticContest(row, { entriesCount = 0, matches = [], now = Date.now() } = {}) {
    let status = row.status;
    if (status === 'open' && new Date(row.closes_at).getTime() <= now) {
      status = 'closed';
    }
    return {
      id: row.id,
      title: row.title,
      description: row.description ?? '',
      entryFeeGnf: Number(row.entry_fee_gnf),
      prizePoolGnf: Number(row.prize_pool_gnf),
      status,
      closesAt: row.closes_at,
      createdAt: row.created_at,
      closedAt: row.closed_at ?? null,
      settledAt: row.settled_at ?? null,
      cancelledAt: row.cancelled_at ?? null,
      entriesCount: Number(entriesCount ?? 0),
      matches,
    };
  }

  _mapPronosticEntry(row, { withUser = false } = {}) {
    let predictions = row.predictions ?? {};
    if (typeof predictions === 'string') {
      try {
        predictions = JSON.parse(predictions);
      } catch {
        predictions = {};
      }
    }
    const entry = {
      id: row.id,
      contestId: row.contest_id,
      userId: row.user_id,
      predictions,
      points: Number(row.points ?? 0),
      correctCount: Number(row.correct_count ?? 0),
      rank: row.rank_position == null ? null : Number(row.rank_position),
      payoutGnf: Number(row.payout_gnf ?? 0),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
    };
    if (withUser) {
      entry.displayName = row.display_name ?? 'Joueur';
      entry.phone = row.phone ?? null;
    }
    return entry;
  }

  async _pronosticContestViewIn(client, row, { now = Date.now() } = {}) {
    const contest = this._mapPronosticContest(row, { now });
    const entries = await client.query(
      'select count(*) as total from pronostic_entries where contest_id = $1',
      [contest.id],
    );
    contest.entriesCount = Number(entries.rows[0]?.total ?? 0);
    const matchRows = await client.query(
      `select fm.*
         from pronostic_contest_matches pcm
         join football_matches fm on fm.id = pcm.match_id
        where pcm.contest_id = $1
        order by pcm.position asc`,
      [contest.id],
    );
    contest.matches = matchRows.rows.map((matchRow) =>
      this._mapFootballMatch(matchRow),
    );
    return contest;
  }

  async createPronosticContest(input) {
    const fields = pronostics.validateContestInput(input, { now: Date.now() });
    return withTransaction(this.pool, async (client) => {
      for (const matchId of fields.matchIds) {
        const found = await client.query(
          'select * from football_matches where id = $1',
          [matchId],
        );
        if (!found.rowCount) {
          throw new ApiError('match_not_found', `Match inconnu : ${matchId}`, 404);
        }
        const match = this._mapFootballMatch(found.rows[0]);
        if (football.normalizeSport(match.sport) !== 'football') {
          throw new ApiError(
            'invalid_match',
            'Seuls les matchs de football peuvent figurer dans un concours de pronostics',
          );
        }
        if (match.status !== 'open') {
          throw new ApiError(
            'invalid_match',
            'Chaque match du concours doit être ouvert aux paris',
          );
        }
        if (new Date(match.startsAt).getTime() <= fields.closesAt.getTime()) {
          throw new ApiError(
            'invalid_match',
            'Chaque match doit débuter après la clôture du concours',
          );
        }
      }
      const id = newId('pronostic');
      const now = new Date();
      const inserted = await client.query(
        `insert into pronostic_contests
           (id, title, description, entry_fee_gnf, prize_pool_gnf, status,
            closes_at, created_at)
         values ($1, $2, $3, $4::bigint, $5::bigint, 'open', $6, $7)
         returning *`,
        [
          id,
          fields.title,
          fields.description,
          fields.entryFeeGnf,
          fields.prizePoolGnf,
          fields.closesAt,
          now,
        ],
      );
      for (let index = 0; index < fields.matchIds.length; index += 1) {
        await client.query(
          `insert into pronostic_contest_matches (contest_id, match_id, position)
           values ($1, $2, $3)`,
          [id, fields.matchIds[index], index],
        );
      }
      return this._pronosticContestViewIn(client, inserted.rows[0], {
        now: now.getTime(),
      });
    });
  }

  async listPronosticContests({
    status = null,
    limit = 50,
    includeCancelled = false,
  } = {}) {
    const filter = status && status !== 'all' ? String(status) : null;
    if (filter && !pronostics.PRONOSTIC_STATUSES.includes(filter)) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    const now = Date.now();
    const rows = await this.pool.query(
      'select * from pronostic_contests order by created_at desc limit 500',
    );
    const counts = await this.pool.query(
      'select contest_id, count(*) as total from pronostic_entries group by contest_id',
    );
    const countById = new Map(
      counts.rows.map((row) => [row.contest_id, Number(row.total)]),
    );
    const matchRows = await this.pool.query(
      `select pcm.contest_id, fm.*
         from pronostic_contest_matches pcm
         join football_matches fm on fm.id = pcm.match_id
        order by pcm.contest_id asc, pcm.position asc`,
    );
    const matchesByContest = new Map();
    for (const row of matchRows.rows) {
      const match = this._mapFootballMatch(row);
      if (!matchesByContest.has(row.contest_id)) {
        matchesByContest.set(row.contest_id, []);
      }
      matchesByContest.get(row.contest_id).push(match);
    }
    let contests = rows.rows.map((row) =>
      this._mapPronosticContest(row, {
        entriesCount: countById.get(row.id) ?? 0,
        matches: matchesByContest.get(row.id) ?? [],
        now,
      }),
    );
    if (filter) {
      contests = contests.filter((contest) => contest.status === filter);
    } else if (!includeCancelled) {
      contests = contests.filter((contest) => contest.status !== 'cancelled');
    }
    const order = { open: 0, closed: 1, settled: 2, cancelled: 3 };
    contests.sort((a, b) => {
      const delta = (order[a.status] ?? 9) - (order[b.status] ?? 9);
      if (delta !== 0) return delta;
      if (a.status === 'open') {
        return new Date(a.closesAt).getTime() - new Date(b.closesAt).getTime();
      }
      return new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime();
    });
    return contests.slice(0, clampLimit(limit, 50, 100));
  }

  async getPronosticContest(contestId) {
    const found = await this.pool.query(
      'select * from pronostic_contests where id = $1',
      [String(contestId ?? '')],
    );
    if (!found.rowCount) {
      throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    }
    return this._pronosticContestViewIn(this.pool, found.rows[0]);
  }

  async enterPronosticContest({
    contestId,
    userId,
    predictions,
    idempotencyKey,
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);
    try {
      return await withTransaction(this.pool, async (client) => {
        const found = await client.query(
          'select * from pronostic_contests where id = $1 for update',
          [String(contestId ?? '')],
        );
        const contestRow = found.rows[0] ?? null;
        const balance = await this._lockWallet(client, userId);
        const previous = await client.query(
          'select * from pronostic_entries where user_id = $1 and idempotency_key = $2',
          [userId, key],
        );
        const userRow = await client.query(
          'select display_name, phone from users where id = $1',
          [userId],
        );
        const userInfo = {
          displayName: userRow.rows[0]?.display_name ?? 'Joueur',
          phone: userRow.rows[0]?.phone ?? null,
        };
        if (previous.rowCount) {
          const entry = this._mapPronosticEntry(previous.rows[0], {
            withUser: true,
          });
          if (!contestRow || entry.contestId !== contestRow.id) {
            throw new ApiError(
              'idempotency_conflict',
              'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
              409,
            );
          }
          let transaction = null;
          if (entry.transactionId) {
            const tx = await client.query(
              'select * from transactions where id = $1',
              [entry.transactionId],
            );
            if (tx.rowCount) transaction = this._mapTransaction(tx.rows[0]);
          }
          const contest = await this._pronosticContestViewIn(
            client,
            contestRow,
          );
          return {
            contest,
            entry: { ...entry, ...userInfo },
            transaction,
            balanceGNF: balance,
            duplicated: true,
          };
        }
        const existingTx = await this._findTransactionByKey(client, userId, key);
        if (existingTx) {
          throw new ApiError(
            'idempotency_conflict',
            'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
            409,
          );
        }
        if (!contestRow) {
          throw new ApiError('contest_not_found', 'Concours inconnu', 404);
        }
        const now = new Date();
        if (
          contestRow.status !== 'open' ||
          new Date(contestRow.closes_at).getTime() <= now.getTime()
        ) {
          throw new ApiError(
            'contest_closed',
            'Les inscriptions à ce concours sont closes',
            409,
          );
        }
        const matchRows = await client.query(
          `select match_id from pronostic_contest_matches
            where contest_id = $1
            order by position asc`,
          [contestRow.id],
        );
        const matchIds = matchRows.rows.map((row) => row.match_id);
        const normalized = pronostics.validatePredictions(predictions, matchIds);
        const already = await client.query(
          'select id from pronostic_entries where contest_id = $1 and user_id = $2',
          [contestRow.id, userId],
        );
        if (already.rowCount) {
          throw new ApiError(
            'already_entered',
            'Vous participez déjà à ce concours',
            409,
          );
        }
        const fee = Number(contestRow.entry_fee_gnf);
        if (balance < fee) {
          throw new ApiError(
            'insufficient_funds',
            `Solde insuffisant (${fee} GNF requis)`,
          );
        }
        let transactionId = null;
        let transaction = null;
        if (fee > 0) {
          const insertedTx = await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
             values ($1, $2, 'pronostic_entry', $3::bigint, 'completed', $4, $5, $6)
             returning *`,
            [newId('tx'), userId, -fee, contestRow.id, key, now],
          );
          transaction = this._mapTransaction(insertedTx.rows[0]);
          transactionId = transaction.id;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
              where user_id = $2`,
            [fee, userId],
          );
          const updatedContest = await client.query(
            `update pronostic_contests
                set prize_pool_gnf = prize_pool_gnf + $1::bigint
              where id = $2
              returning *`,
            [fee, contestRow.id],
          );
          contestRow.prize_pool_gnf = updatedContest.rows[0].prize_pool_gnf;
        }
        const entryId = newId('pronostic_entry');
        await client.query(
          `insert into pronostic_entries
             (id, contest_id, user_id, predictions, transaction_id,
              idempotency_key, created_at)
           values ($1, $2, $3, $4::jsonb, $5, $6, $7)`,
          [
            entryId,
            contestRow.id,
            userId,
            JSON.stringify(normalized),
            transactionId,
            key,
            now,
          ],
        );
        const contest = await this._pronosticContestViewIn(client, contestRow, {
          now: now.getTime(),
        });
        return {
          contest,
          entry: {
            id: entryId,
            contestId: contestRow.id,
            userId,
            predictions: normalized,
            points: 0,
            correctCount: 0,
            rank: null,
            payoutGnf: 0,
            transactionId,
            payoutTransactionId: null,
            idempotencyKey: key,
            createdAt: now,
            ...userInfo,
          },
          transaction,
          balanceGNF: balance - fee,
          duplicated: false,
        };
      });
    } catch (error) {
      if (error?.code === '23505') {
        const text = `${error.constraint ?? ''} ${error.detail ?? ''}`;
        if (text.includes('contest_user') || /contest_id.*user_id/.test(text)) {
          throw new ApiError(
            'already_entered',
            'Vous participez déjà à ce concours',
            409,
          );
        }
        throw new ApiError(
          'idempotency_conflict',
          'Cette clé d’idempotence a déjà été utilisée pour une autre opération',
          409,
        );
      }
      throw error;
    }
  }

  async listMyPronosticEntries(userId, { limit = 50 } = {}) {
    const result = await this.pool.query(
      `select pe.*, u.display_name, u.phone,
              pc.title as contest_title, pc.status as contest_status,
              pc.closes_at as contest_closes_at
         from pronostic_entries pe
         join users u on u.id = pe.user_id
         join pronostic_contests pc on pc.id = pe.contest_id
        where pe.user_id = $1
        order by pe.created_at desc
        limit $2`,
      [userId, clampLimit(limit, 50, 100)],
    );
    const now = Date.now();
    return result.rows.map((row) => {
      const entry = this._mapPronosticEntry(row, { withUser: true });
      let contestStatus = row.contest_status;
      if (
        contestStatus === 'open' &&
        new Date(row.contest_closes_at).getTime() <= now
      ) {
        contestStatus = 'closed';
      }
      return {
        ...entry,
        contestStatus,
        contestTitle: row.contest_title ?? 'Concours',
      };
    });
  }

  async getPronosticEntry({ contestId, userId } = {}) {
    const result = await this.pool.query(
      `select pe.*, u.display_name, u.phone
         from pronostic_entries pe
         join users u on u.id = pe.user_id
        where pe.contest_id = $1 and pe.user_id = $2`,
      [String(contestId ?? ''), userId],
    );
    return result.rowCount
      ? this._mapPronosticEntry(result.rows[0], { withUser: true })
      : null;
  }

  async listPronosticEntries(contestId) {
    const found = await this.pool.query(
      'select id from pronostic_contests where id = $1',
      [String(contestId ?? '')],
    );
    if (!found.rowCount) {
      throw new ApiError('contest_not_found', 'Concours inconnu', 404);
    }
    const result = await this.pool.query(
      `select pe.*, u.display_name, u.phone
         from pronostic_entries pe
         join users u on u.id = pe.user_id
        where pe.contest_id = $1`,
      [contestId],
    );
    return result.rows
      .map((row) => this._mapPronosticEntry(row, { withUser: true }))
      .sort((a, b) => {
        const ar = a.rank ?? Number.MAX_SAFE_INTEGER;
        const br = b.rank ?? Number.MAX_SAFE_INTEGER;
        if (ar !== br) return ar - br;
        if (b.points !== a.points) return b.points - a.points;
        const delta =
          new Date(a.createdAt).getTime() - new Date(b.createdAt).getTime();
        if (delta !== 0) return delta;
        return String(a.userId).localeCompare(String(b.userId));
      });
  }

  async closePronosticContest(contestId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from pronostic_contests where id = $1 for update',
        [String(contestId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('contest_not_found', 'Concours inconnu', 404);
      }
      const row = found.rows[0];
      if (row.status === 'settled') {
        throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
      }
      if (row.status === 'cancelled') {
        throw new ApiError('contest_cancelled', 'Concours annulé', 409);
      }
      if (row.status === 'closed') {
        return {
          contest: await this._pronosticContestViewIn(client, row),
          duplicated: true,
        };
      }
      const updated = await client.query(
        `update pronostic_contests
            set status = 'closed', closed_at = $2
          where id = $1
          returning *`,
        [row.id, new Date()],
      );
      return {
        contest: await this._pronosticContestViewIn(client, updated.rows[0]),
        duplicated: false,
      };
    });
  }

  async closeDuePronosticContests({ now = Date.now() } = {}) {
    const at = new Date(now);
    const result = await this.pool.query(
      `update pronostic_contests
          set status = 'closed', closed_at = $1
        where status = 'open' and closes_at <= $1`,
      [at],
    );
    return { closed: result.rowCount ?? 0 };
  }

  async settlePronosticContest(contestId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from pronostic_contests where id = $1 for update',
        [String(contestId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('contest_not_found', 'Concours inconnu', 404);
      }
      let row = found.rows[0];
      if (row.status === 'settled') {
        throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
      }
      if (row.status === 'cancelled') {
        throw new ApiError('contest_cancelled', 'Concours annulé', 409);
      }
      const now = new Date();
      if (new Date(row.closes_at).getTime() > now.getTime()) {
        throw new ApiError(
          'contest_not_closed',
          'Le concours n’est pas encore clôturé',
          409,
        );
      }
      if (row.status === 'open') {
        const closed = await client.query(
          `update pronostic_contests
              set status = 'closed', closed_at = $2
            where id = $1
            returning *`,
          [row.id, new Date(row.closes_at)],
        );
        row = closed.rows[0];
      }
      const matchRows = await client.query(
        `select fm.*
           from pronostic_contest_matches pcm
           join football_matches fm on fm.id = pcm.match_id
          where pcm.contest_id = $1
          order by pcm.position asc`,
        [row.id],
      );
      const results = [];
      const unresolved = [];
      for (const matchRow of matchRows.rows) {
        const match = this._mapFootballMatch(matchRow);
        if (match.status === 'settled' || match.status === 'cancelled') {
          results.push({
            id: match.id,
            status: match.status,
            score: match.score ?? null,
          });
        } else {
          unresolved.push(match.id);
        }
      }
      if (unresolved.length > 0 || results.length !== matchRows.rows.length) {
        throw new ApiError(
          'matches_not_settled',
          `Tous les matchs ne sont pas réglés (${unresolved.length} restant(s))`,
          409,
        );
      }
      const settledResults = results.filter(
        (item) =>
          item.status === 'settled' && pronostics.matchOutcome(item.score),
      );
      if (settledResults.length === 0) {
        throw new ApiError(
          'no_settled_matches',
          'Aucun match n’a de résultat : annulez le concours pour rembourser les frais d’entrée',
          409,
        );
      }
      const entryRows = await client.query(
        `select pe.*, u.display_name, u.phone
           from pronostic_entries pe
           join users u on u.id = pe.user_id
          where pe.contest_id = $1`,
        [row.id],
      );
      const rawEntries = entryRows.rows.map((entryRow) =>
        this._mapPronosticEntry(entryRow, { withUser: true }),
      );
      const ranked = pronostics.rankEntries(rawEntries, results);
      const prizePool = Number(row.prize_pool_gnf);
      const payouts = pronostics.computePayouts(prizePool, ranked);
      for (const payout of payouts) {
        const entry = rawEntries.find((item) => item.id === payout.entryId);
        if (!entry || payout.amountGNF <= 0) continue;
        const key = `pronostic_prize:${row.id}:${entry.userId}`;
        const existing = await this._findTransactionByKey(
          client,
          entry.userId,
          key,
        );
        let transactionId = existing?.id ?? null;
        if (!existing) {
          const insertedTx = await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
             values ($1, $2, 'pronostic_prize', $3::bigint, 'completed', $4, $5, $6)
             returning id`,
            [newId('tx'), entry.userId, payout.amountGNF, row.id, key, now],
          );
          transactionId = insertedTx.rows[0].id;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [payout.amountGNF, entry.userId],
          );
        }
        await client.query(
          `update pronostic_entries
              set payout_gnf = $2::bigint, payout_transaction_id = $3
            where id = $1`,
          [entry.id, payout.amountGNF, transactionId],
        );
      }
      for (const item of ranked) {
        await client.query(
          `update pronostic_entries
              set points = $2, correct_count = $3, rank_position = $4
            where id = $1`,
          [item.id, item.points, item.correctCount, item.rank],
        );
      }
      const updated = await client.query(
        `update pronostic_contests
            set status = 'settled', settled_at = $2
          where id = $1
          returning *`,
        [row.id, now],
      );
      return {
        contest: await this._pronosticContestViewIn(client, updated.rows[0], {
          now: now.getTime(),
        }),
        payouts,
        entriesCount: rawEntries.length,
        totalPaidGNF: payouts.reduce((sum, payout) => sum + payout.amountGNF, 0),
        prizePoolGNF: prizePool,
      };
    });
  }

  async cancelPronosticContest(contestId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from pronostic_contests where id = $1 for update',
        [String(contestId ?? '')],
      );
      if (!found.rowCount) {
        throw new ApiError('contest_not_found', 'Concours inconnu', 404);
      }
      const row = found.rows[0];
      if (row.status === 'settled') {
        throw new ApiError('contest_settled', 'Concours déjà réglé', 409);
      }
      if (row.status === 'cancelled') {
        throw new ApiError('contest_cancelled', 'Concours déjà annulé', 409);
      }
      const now = new Date();
      const fee = Number(row.entry_fee_gnf);
      const entries = await client.query(
        `select pe.user_id, pe.transaction_id, t.amount_gnf
           from pronostic_entries pe
           left join transactions t on t.id = pe.transaction_id
          where pe.contest_id = $1`,
        [row.id],
      );
      const refunds = [];
      let refundedGNF = 0;
      if (fee > 0) {
        for (const entry of entries.rows) {
          const amountGNF =
            entry.amount_gnf == null ? fee : Math.abs(Number(entry.amount_gnf));
          if (amountGNF <= 0) continue;
          const key = `pronostic_refund:${row.id}:${entry.user_id}`;
          const existing = await this._findTransactionByKey(
            client,
            entry.user_id,
            key,
          );
          if (existing) continue;
          const transactionId = newId('tx');
          await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference, idempotency_key, settled_at)
             values ($1, $2, 'pronostic_refund', $3::bigint, 'completed', $4, $5, $6)`,
            [transactionId, entry.user_id, amountGNF, row.id, key, now],
          );
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [amountGNF, entry.user_id],
          );
          refundedGNF += amountGNF;
          refunds.push({
            userId: entry.user_id,
            amountGNF,
            transactionId,
          });
        }
      }
      const updated = await client.query(
        `update pronostic_contests
            set status = 'cancelled', cancelled_at = $2
          where id = $1
          returning *`,
        [row.id, now],
      );
      return {
        contest: await this._pronosticContestViewIn(client, updated.rows[0], {
          now: now.getTime(),
        }),
        refunds,
        refundedGNF,
      };
    });
  }

  // --- Football (paris sportifs) -----------------------------------------

  _mapFootballMatch(row) {
    const liveBettingEnabled = Boolean(row.live_betting_enabled);
    return {
      id: row.id,
      sport: row.sport ?? 'football',
      homeTeam: row.home_team,
      awayTeam: row.away_team,
      homeTeamLogo: row.home_team_logo ?? null,
      awayTeamLogo: row.away_team_logo ?? null,
      competition: row.competition ?? null,
      startsAt: row.starts_at,
      status: row.status,
      bettingOpen:
        (row.status === 'open' &&
          new Date(row.starts_at).getTime() > Date.now()) ||
        (row.status === 'live' && liveBettingEnabled),
      liveBettingEnabled,
      cashoutEnabled: row.cashout_enabled !== false,
      markets: {
        matchResult: Boolean(row.match_result_enabled),
        doubleChance: Boolean(row.double_chance_enabled),
        totals: Boolean(row.totals_enabled),
        handicap: Boolean(row.handicap_enabled),
        drawNoBet: Boolean(row.draw_no_bet_enabled),
        btts: Boolean(row.btts_enabled),
        oddEven: Boolean(row.odd_even_enabled),
        firstHalfResult: Boolean(row.first_half_result_enabled),
        goalsBands: Boolean(row.goals_bands_enabled),
        totalsLineMilli: Number(row.totals_line_milli),
        handicapLineMilli:
          row.handicap_line_milli == null
            ? null
            : Number(row.handicap_line_milli),
        oddsMilli: {
          home: row.home_odds_milli == null ? null : Number(row.home_odds_milli),
          draw: row.draw_odds_milli == null ? null : Number(row.draw_odds_milli),
          away: row.away_odds_milli == null ? null : Number(row.away_odds_milli),
          homeOrDraw:
            row.home_or_draw_odds_milli == null
              ? null
              : Number(row.home_or_draw_odds_milli),
          homeOrAway:
            row.home_or_away_odds_milli == null
              ? null
              : Number(row.home_or_away_odds_milli),
          drawOrAway:
            row.draw_or_away_odds_milli == null
              ? null
              : Number(row.draw_or_away_odds_milli),
          over: row.over_odds_milli == null ? null : Number(row.over_odds_milli),
          under:
            row.under_odds_milli == null ? null : Number(row.under_odds_milli),
          handicapHome:
            row.handicap_home_odds_milli == null
              ? null
              : Number(row.handicap_home_odds_milli),
          handicapAway:
            row.handicap_away_odds_milli == null
              ? null
              : Number(row.handicap_away_odds_milli),
          drawNoBetHome:
            row.draw_no_bet_home_odds_milli == null
              ? null
              : Number(row.draw_no_bet_home_odds_milli),
          drawNoBetAway:
            row.draw_no_bet_away_odds_milli == null
              ? null
              : Number(row.draw_no_bet_away_odds_milli),
          bttsYes:
            row.btts_yes_odds_milli == null
              ? null
              : Number(row.btts_yes_odds_milli),
          bttsNo:
            row.btts_no_odds_milli == null
              ? null
              : Number(row.btts_no_odds_milli),
          odd:
            row.odd_odds_milli == null ? null : Number(row.odd_odds_milli),
          even:
            row.even_odds_milli == null ? null : Number(row.even_odds_milli),
          firstHalfHome:
            row.first_half_home_odds_milli == null
              ? null
              : Number(row.first_half_home_odds_milli),
          firstHalfDraw:
            row.first_half_draw_odds_milli == null
              ? null
              : Number(row.first_half_draw_odds_milli),
          firstHalfAway:
            row.first_half_away_odds_milli == null
              ? null
              : Number(row.first_half_away_odds_milli),
          goals0to1:
            row.goals_0to1_odds_milli == null
              ? null
              : Number(row.goals_0to1_odds_milli),
          goals2to3:
            row.goals_2to3_odds_milli == null
              ? null
              : Number(row.goals_2to3_odds_milli),
          goals4plus:
            row.goals_4plus_odds_milli == null
              ? null
              : Number(row.goals_4plus_odds_milli),
        },
      },
      score:
        row.home_goals == null || row.away_goals == null
          ? null
          : {
              homeGoals: Number(row.home_goals),
              awayGoals: Number(row.away_goals),
            },
      halfTimeScore:
        row.half_time_home_goals == null || row.half_time_away_goals == null
          ? null
          : {
              homeGoals: Number(row.half_time_home_goals),
              awayGoals: Number(row.half_time_away_goals),
            },
      live:
        row.live_home_goals == null || row.live_away_goals == null
          ? null
          : {
              homeGoals: Number(row.live_home_goals),
              awayGoals: Number(row.live_away_goals),
              minute: row.live_minute == null ? null : Number(row.live_minute),
              period: row.live_period ?? null,
              updatedAt: row.live_updated_at ?? null,
            },
      source: row.source ?? null,
      externalId: row.external_id ?? null,
      aiManaged: Boolean(row.ai_managed),
      createdAt: row.created_at,
      updatedAt: row.updated_at,
      closedAt: row.closed_at ?? null,
      settledAt: row.settled_at ?? null,
      cancelledAt: row.cancelled_at ?? null,
      cancelReason: row.cancel_reason ?? null,
    };
  }

  _mapFootballBet(row) {
    return {
      id: row.id,
      type: 'single',
      matchId: row.match_id,
      userId: row.user_id,
      market: row.market,
      selection: row.selection,
      selectionLabel: row.selection_label,
      oddsMilli: Number(row.odds_milli),
      lineMilli: row.line_milli == null ? null : Number(row.line_milli),
      stakeGNF: Number(row.stake_gnf),
      status: row.status,
      payoutGNF: Number(row.payout_gnf),
      netGNF: Number(row.net_gnf),
      balanceAfterGNF: Number(row.balance_after_gnf),
      isLive: Boolean(row.is_live),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
      settledAt: row.settled_at ?? null,
    };
  }

  _mapFootballComboLeg(row) {
    return {
      id: row.id,
      comboBetId: row.combo_bet_id,
      matchId: row.match_id,
      position: Number(row.position),
      market: row.market,
      selection: row.selection,
      selectionLabel: row.selection_label,
      oddsMilli: Number(row.odds_milli),
      lineMilli: row.line_milli == null ? null : Number(row.line_milli),
      status: row.status,
      settledAt: row.settled_at ?? null,
    };
  }

  _mapFootballComboBet(row, legs = []) {
    return {
      id: row.id,
      type: 'combo',
      userId: row.user_id,
      selectionLabel: row.selection_label,
      oddsMilli: Number(row.odds_milli),
      stakeGNF: Number(row.stake_gnf),
      status: row.status,
      payoutGNF: Number(row.payout_gnf),
      netGNF: Number(row.net_gnf),
      balanceAfterGNF: Number(row.balance_after_gnf),
      isLive: Boolean(row.is_live),
      transactionId: row.transaction_id ?? null,
      payoutTransactionId: row.payout_transaction_id ?? null,
      idempotencyKey: row.idempotency_key,
      createdAt: row.created_at,
      settledAt: row.settled_at ?? null,
      settledByMatchId: row.settled_by_match_id ?? null,
      legs,
    };
  }

  /**
   * Valeurs des colonnes marchés/cotes/drapeaux d'un match, dans l'ordre
   * attendu par les requêtes insert/update de `football_matches`
   * (35 valeurs : 9 marchés, 2 lignes, 22 cotes, 2 drapeaux).
   */
  _footballMarketColumnValues(fields) {
    const m = fields.markets;
    const o = m.oddsMilli;
    return [
      m.matchResult,
      m.doubleChance,
      m.totals,
      m.handicap,
      m.drawNoBet,
      m.btts,
      m.oddEven,
      m.firstHalfResult,
      m.goalsBands,
      m.totalsLineMilli,
      m.handicapLineMilli ?? null,
      o.home,
      o.draw,
      o.away,
      o.homeOrDraw,
      o.homeOrAway,
      o.drawOrAway,
      o.over,
      o.under,
      o.handicapHome,
      o.handicapAway,
      o.drawNoBetHome,
      o.drawNoBetAway,
      o.bttsYes,
      o.bttsNo,
      o.odd,
      o.even,
      o.firstHalfHome,
      o.firstHalfDraw,
      o.firstHalfAway,
      o.goals0to1,
      o.goals2to3,
      o.goals4plus,
      fields.liveBettingEnabled,
      fields.cashoutEnabled,
    ];
  }

  _footballMarketColumns() {
    return [
      'match_result_enabled',
      'double_chance_enabled',
      'totals_enabled',
      'handicap_enabled',
      'draw_no_bet_enabled',
      'btts_enabled',
      'odd_even_enabled',
      'first_half_result_enabled',
      'goals_bands_enabled',
      'totals_line_milli',
      'handicap_line_milli',
      'home_odds_milli',
      'draw_odds_milli',
      'away_odds_milli',
      'home_or_draw_odds_milli',
      'home_or_away_odds_milli',
      'draw_or_away_odds_milli',
      'over_odds_milli',
      'under_odds_milli',
      'handicap_home_odds_milli',
      'handicap_away_odds_milli',
      'draw_no_bet_home_odds_milli',
      'draw_no_bet_away_odds_milli',
      'btts_yes_odds_milli',
      'btts_no_odds_milli',
      'odd_odds_milli',
      'even_odds_milli',
      'first_half_home_odds_milli',
      'first_half_draw_odds_milli',
      'first_half_away_odds_milli',
      'goals_0to1_odds_milli',
      'goals_2to3_odds_milli',
      'goals_4plus_odds_milli',
      'live_betting_enabled',
      'cashout_enabled',
    ];
  }

  _footballMarketSetClause(startIndex) {
    return this._footballMarketColumns()
      .map((column, index) => `${column} = $${startIndex + index}`)
      .join(', ');
  }

  async _footballComboLegsFor(client, comboIds) {
    const map = new Map();
    if (!comboIds.length) return map;
    const placeholders = comboIds.map((_, index) => `$${index + 1}`).join(', ');
    const result = await client.query(
      `select * from football_combo_legs
        where combo_bet_id in (${placeholders})
        order by combo_bet_id asc, position asc`,
      comboIds,
    );
    for (const row of result.rows) {
      const leg = this._mapFootballComboLeg(row);
      if (!map.has(leg.comboBetId)) map.set(leg.comboBetId, []);
      map.get(leg.comboBetId).push(leg);
    }
    return map;
  }

  async _footballMatchesMap(client, matchIds) {
    const unique = [...new Set(matchIds.filter(Boolean))];
    if (!unique.length) return new Map();
    const placeholders = unique.map((_, index) => `$${index + 1}`).join(', ');
    const result = await client.query(
      `select * from football_matches where id in (${placeholders})`,
      unique,
    );
    return new Map(
      result.rows.map((row) => {
        const match = this._mapFootballMatch(row);
        return [match.id, match];
      }),
    );
  }

  async _footballComboLegRows(client, comboId) {
    const result = await client.query(
      `select * from football_combo_legs
        where combo_bet_id = $1
        order by position asc`,
      [comboId],
    );
    return result.rows.map((row) => this._mapFootballComboLeg(row));
  }

  async _footballComboEntry(client, comboRow, legs = null) {
    const loadedLegs =
      legs ?? (await this._footballComboLegRows(client, comboRow.id));
    const bet = this._mapFootballComboBet(comboRow, loadedLegs);
    const matches = await this._footballMatchesMap(
      client,
      loadedLegs.map((leg) => leg.matchId),
    );
    return { bet, match: null, matches };
  }

  async createFootballMatch(input = {}) {
    const fields = football.resolveMatchFields(input, { now: Date.now() });
    const columns = [
      'id',
      'sport',
      'home_team',
      'away_team',
      'competition',
      'starts_at',
      'status',
      ...this._footballMarketColumns(),
      'home_team_logo',
      'away_team_logo',
    ];
    const params = [
      newId('match'),
      fields.sport,
      fields.homeTeam,
      fields.awayTeam,
      fields.competition,
      fields.startsAt,
      'open',
      ...this._footballMarketColumnValues(fields),
      fields.homeTeamLogo ?? null,
      fields.awayTeamLogo ?? null,
    ];
    const placeholders = params.map((_, index) => `$${index + 1}`);
    const result = await this.pool.query(
      `insert into football_matches (${columns.join(', ')})
       values (${placeholders.join(', ')})
       returning *`,
      params,
    );
    return this._mapFootballMatch(result.rows[0]);
  }

  async findFootballMatchByExternalId(source, externalId) {
    if (!source || !externalId) return null;
    const result = await this.pool.query(
      'select * from football_matches where source = $1 and external_id = $2',
      [source, externalId],
    );
    return result.rowCount ? this._mapFootballMatch(result.rows[0]) : null;
  }

  async importFootballMatch(input = {}) {
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du match invalides');
    }
    const source = football.normalizeSource(input.source);
    const externalId = football.normalizeExternalId(input.externalId);
    if (!source || !externalId) {
      throw new ApiError(
        'invalid_source',
        'Source et identifiant externe requis pour un match importé',
      );
    }
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        `select * from football_matches
          where source = $1 and external_id = $2
          for update`,
        [source, externalId],
      );
      const now = new Date(Date.now());
      const existingSport = found.rowCount
        ? found.rows[0].sport ?? 'football'
        : null;
      if (
        found.rowCount &&
        input.sport !== undefined &&
        input.sport !== null &&
        football.normalizeSport(input.sport) !==
          football.normalizeSport(existingSport)
      ) {
        throw new ApiError(
          'invalid_sport',
          'Le sport d’un match ne peut pas être modifié',
        );
      }
      const liveSport = football.normalizeSport(
        input.sport ?? existingSport ?? 'football',
      );
      const live =
        input.live === undefined || input.live === null
          ? null
          : football.normalizeLiveState(input.live, {
              now: Date.now(),
              sport: liveSport,
            });
      if (found.rowCount) {
        let row = found.rows[0];
        if (row.status === 'open') {
          const current = this._mapFootballMatch(row);
          const fields = football.resolveMatchFields(input, {
            previous: current,
            now: Date.now(),
            allowPastStartsAt: true,
            allowEmptyMarkets: true,
          });
          const updated = await client.query(
            `update football_matches
                set home_team = $2,
                    away_team = $3,
                    competition = $4,
                    starts_at = $5,
                    ${this._footballMarketSetClause(6)},
                    home_team_logo = $41,
                    away_team_logo = $42,
                    updated_at = now()
              where id = $1
              returning *`,
            [
              row.id,
              fields.homeTeam,
              fields.awayTeam,
              fields.competition,
              fields.startsAt,
              ...this._footballMarketColumnValues(fields),
              fields.homeTeamLogo ?? null,
              fields.awayTeamLogo ?? null,
            ],
          );
          row = updated.rows[0];
        }
        if (
          live &&
          row.status !== 'settled' &&
          row.status !== 'cancelled'
        ) {
          for (const key of ['liveBettingEnabled', 'cashoutEnabled']) {
            if (input[key] !== undefined && typeof input[key] !== 'boolean') {
              throw new ApiError(
                'invalid_body',
                `${key} doit valoir true ou false`,
              );
            }
          }
          const hadScore =
            row.live_home_goals != null && row.live_away_goals != null;
          const scoreChanged =
            hadScore &&
            (Number(row.live_home_goals) !== live.homeGoals ||
              Number(row.live_away_goals) !== live.awayGoals);
          const nextLiveBetting =
            input.liveBettingEnabled !== undefined
              ? input.liveBettingEnabled
              : scoreChanged
                ? false
                : Boolean(row.live_betting_enabled);
          const nextCashout =
            input.cashoutEnabled !== undefined
              ? input.cashoutEnabled
              : row.cashout_enabled !== false;
          const updatedLive = await client.query(
            `update football_matches
                set status = 'live',
                    live_home_goals = $2,
                    live_away_goals = $3,
                    live_minute = $4,
                    live_period = $5,
                    live_updated_at = $6,
                    live_betting_enabled = $7,
                    cashout_enabled = $8,
                    closed_at = coalesce(closed_at, now()),
                    updated_at = now()
              where id = $1
              returning *`,
            [
              row.id,
              live.homeGoals,
              live.awayGoals,
              live.minute,
              live.period,
              live.updatedAt,
              nextLiveBetting,
              nextCashout,
            ],
          );
          row = updatedLive.rows[0];
        }
        return { match: this._mapFootballMatch(row), created: false };
      }

      const fields = football.resolveMatchFields(input, {
        now: Date.now(),
        allowPastStartsAt: true,
        allowEmptyMarkets: true,
      });
      let status = 'open';
      let closedAt = null;
      if (live) {
        status = 'live';
        closedAt = now;
      } else if (new Date(fields.startsAt).getTime() <= now.getTime()) {
        status = 'closed';
        closedAt = now;
      }
      const id = newId('match');
      const columns = [
        'id',
        'sport',
        'home_team',
        'away_team',
        'competition',
        'starts_at',
        'status',
        ...this._footballMarketColumns(),
        'source',
        'external_id',
        'ai_managed',
        'live_home_goals',
        'live_away_goals',
        'live_minute',
        'live_period',
        'live_updated_at',
        'closed_at',
        'home_team_logo',
        'away_team_logo',
      ];
      const params = [
        id,
        fields.sport,
        fields.homeTeam,
        fields.awayTeam,
        fields.competition,
        fields.startsAt,
        status,
        ...this._footballMarketColumnValues(fields),
        source,
        externalId,
        input.aiManaged !== false,
        live ? live.homeGoals : null,
        live ? live.awayGoals : null,
        live ? live.minute : null,
        live ? live.period : null,
        live ? live.updatedAt : null,
        closedAt,
        fields.homeTeamLogo ?? null,
        fields.awayTeamLogo ?? null,
      ];
      const placeholders = params.map((_, index) => `$${index + 1}`);
      const inserted = await client.query(
        `insert into football_matches (${columns.join(', ')})
         values (${placeholders.join(', ')})
         returning *`,
        params,
      );
      return { match: this._mapFootballMatch(inserted.rows[0]), created: true };
    });
  }

  async setFootballMatchLive(matchId, input = {}) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from football_matches where id = $1 for update',
        [matchId],
      );
      if (!found.rowCount) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      const match = this._mapFootballMatch(found.rows[0]);
      if (match.status === 'settled') {
        throw new ApiError(
          'match_already_settled',
          'Ce match est déjà réglé',
          409,
        );
      }
      if (match.status === 'cancelled') {
        throw new ApiError('match_cancelled', 'Ce match a été annulé', 409);
      }
      for (const key of ['liveBettingEnabled', 'cashoutEnabled']) {
        if (input[key] !== undefined && typeof input[key] !== 'boolean') {
          throw new ApiError(
            'invalid_body',
            `${key} doit valoir true ou false`,
          );
        }
      }
      const live = football.normalizeLiveState(input, {
        now: Date.now(),
        sport: match.sport,
      });
      const scoreChanged = Boolean(
        match.live &&
          (match.live.homeGoals !== live.homeGoals ||
            match.live.awayGoals !== live.awayGoals),
      );
      const nextLiveBetting =
        input.liveBettingEnabled !== undefined
          ? input.liveBettingEnabled
          : scoreChanged
            ? false
            : Boolean(match.liveBettingEnabled);
      const nextCashout =
        input.cashoutEnabled !== undefined
          ? input.cashoutEnabled
          : match.cashoutEnabled !== false;
      const updated = await client.query(
        `update football_matches
            set status = 'live',
                live_home_goals = $2,
                live_away_goals = $3,
                live_minute = $4,
                live_period = $5,
                live_updated_at = $6,
                live_betting_enabled = $7,
                cashout_enabled = $8,
                closed_at = coalesce(closed_at, now()),
                updated_at = now()
          where id = $1
          returning *`,
        [
          matchId,
          live.homeGoals,
          live.awayGoals,
          live.minute,
          live.period,
          live.updatedAt,
          nextLiveBetting,
          nextCashout,
        ],
      );
      return {
        match: this._mapFootballMatch(updated.rows[0]),
        duplicated: false,
      };
    });
  }

  async updateFootballMatch(matchId, input = {}) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from football_matches where id = $1 for update',
        [matchId],
      );
      if (!found.rowCount) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      const current = this._mapFootballMatch(found.rows[0]);
      const body =
        input == null || typeof input !== 'object' || Array.isArray(input)
          ? {}
          : input;
      if (current.status === 'live') {
        // En direct, seuls les interrupteurs live/cashout sont modifiables.
        const allowed = new Set(['liveBettingEnabled', 'cashoutEnabled']);
        if (Object.keys(body).some((key) => !allowed.has(key))) {
          throw new ApiError(
            'match_closed',
            'Seul un match ouvert aux paris peut être modifié',
            409,
          );
        }
        const fields = football.resolveMatchFields(body, {
          previous: current,
          now: Date.now(),
        });
        const updated = await client.query(
          `update football_matches
              set live_betting_enabled = $2,
                  cashout_enabled = $3,
                  updated_at = now()
            where id = $1
            returning *`,
          [matchId, fields.liveBettingEnabled, fields.cashoutEnabled],
        );
        return this._mapFootballMatch(updated.rows[0]);
      }
      if (current.status !== 'open') {
        throw new ApiError(
          'match_closed',
          'Seul un match ouvert aux paris peut être modifié',
          409,
        );
      }
      const fields = football.resolveMatchFields(body, {
        previous: current,
        now: Date.now(),
      });
      const updated = await client.query(
        `update football_matches
            set home_team = $2,
                away_team = $3,
                competition = $4,
                starts_at = $5,
                ${this._footballMarketSetClause(6)},
                home_team_logo = $41,
                away_team_logo = $42,
                updated_at = now()
          where id = $1
          returning *`,
        [
          matchId,
          fields.homeTeam,
          fields.awayTeam,
          fields.competition,
          fields.startsAt,
          ...this._footballMarketColumnValues(fields),
          fields.homeTeamLogo ?? null,
          fields.awayTeamLogo ?? null,
        ],
      );
      return this._mapFootballMatch(updated.rows[0]);
    });
  }

  async getFootballMatch(matchId) {
    const result = await this.pool.query(
      'select * from football_matches where id = $1',
      [matchId],
    );
    return result.rowCount ? this._mapFootballMatch(result.rows[0]) : null;
  }

  async listFootballMatches({
    status = null,
    limit = 50,
    sport = null,
    includeArchivedSettled = false,
  } = {}) {
    const filter = status && status !== 'all' ? String(status) : null;
    const sportFilter =
      sport && sport !== 'all' ? football.normalizeSport(sport) : null;
    const clauses = [];
    const params = [];
    let order = 'starts_at desc';
    if (sportFilter) {
      params.push(sportFilter);
      clauses.push(`sport = $${params.length}`);
    }
    if (filter === 'upcoming') {
      clauses.push(`status in ('open', 'closed')`);
      order = 'starts_at asc';
    } else if (
      filter === 'open' ||
      filter === 'closed' ||
      filter === 'live'
    ) {
      params.push(filter);
      clauses.push(`status = $${params.length}`);
      order = 'starts_at asc';
    } else if (filter === 'settled') {
      params.push(filter);
      clauses.push(`status = $${params.length}`);
      if (!includeArchivedSettled) {
        params.push(
          new Date(Date.now() - football.FOOTBALL_SETTLED_VISIBLE_MS),
        );
        clauses.push(
          `coalesce(settled_at, updated_at) > $${params.length}::timestamptz`,
        );
      }
      order = 'settled_at desc, updated_at desc';
    } else if (filter === 'cancelled') {
      params.push(filter);
      clauses.push(`status = $${params.length}`);
      order = 'cancelled_at desc, updated_at desc';
    } else if (filter) {
      throw new ApiError('invalid_status', 'Filtre de statut inconnu');
    }
    const where = clauses.length ? `where ${clauses.join(' and ')}` : '';
    params.push(clampLimit(limit, 50, 100));
    const result = await this.pool.query(
      `select * from football_matches ${where}
        order by ${order}
        limit $${params.length}`,
      params,
    );
    return result.rows.map((row) => this._mapFootballMatch(row));
  }

  async closeFootballMatch(matchId) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from football_matches where id = $1 for update',
        [matchId],
      );
      if (!found.rowCount) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      const match = this._mapFootballMatch(found.rows[0]);
      if (match.status === 'closed') {
        return { match, duplicated: true };
      }
      if (match.status !== 'open') {
        throw new ApiError(
          'invalid_state',
          'Ce match ne peut plus être clôturé',
          409,
        );
      }
      const updated = await client.query(
        `update football_matches
            set status = 'closed', closed_at = now(), updated_at = now()
          where id = $1
          returning *`,
        [matchId],
      );
      return { match: this._mapFootballMatch(updated.rows[0]), duplicated: false };
    });
  }

  async findFootballBetByKey(userId, idempotencyKey) {
    const key =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    if (!key) return null;
    const result = await this.pool.query(
      'select * from football_bets where user_id = $1 and idempotency_key = $2',
      [userId, key],
    );
    return result.rowCount ? this._mapFootballBet(result.rows[0]) : null;
  }

  async placeFootballBet({
    userId,
    matchId,
    market,
    selection,
    amountGNF,
    idempotencyKey,
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);

    const existingLookup = async () => {
      const existingRes = await this.pool.query(
        'select * from football_bets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (!existingRes.rowCount) return null;
      const bet = this._mapFootballBet(existingRes.rows[0]);
      const matchRes = await this.pool.query(
        'select * from football_matches where id = $1',
        [bet.matchId],
      );
      return {
        bet,
        match: matchRes.rowCount ? this._mapFootballMatch(matchRes.rows[0]) : null,
        transaction: null,
        balanceGNF: bet.balanceAfterGNF,
        duplicated: true,
      };
    };

    const existing = await existingLookup();
    if (existing) return existing;

    try {
      return await withTransaction(this.pool, async (client) => {
        const insideExisting = await client.query(
          'select * from football_bets where user_id = $1 and idempotency_key = $2',
          [userId, key],
        );
        if (insideExisting.rowCount) {
          const bet = this._mapFootballBet(insideExisting.rows[0]);
          const matchRes = await client.query(
            'select * from football_matches where id = $1',
            [bet.matchId],
          );
          return {
            bet,
            match: matchRes.rowCount
              ? this._mapFootballMatch(matchRes.rows[0])
              : null,
            transaction: null,
            balanceGNF: bet.balanceAfterGNF,
            duplicated: true,
          };
        }

        const matchRes = await client.query(
          'select * from football_matches where id = $1 for update',
          [String(matchId ?? '')],
        );
        if (!matchRes.rowCount) {
          throw new ApiError('match_not_found', 'Match inconnu', 404);
        }
        const match = this._mapFootballMatch(matchRes.rows[0]);
        if (!match.bettingOpen) {
          throw new ApiError(
            'betting_closed',
            'Les paris sont fermés pour ce match',
            409,
          );
        }
        const isLive = match.status === 'live';
        const normalized = football.normalizeBetSelection(market, selection, {
          sport: match.sport,
        });
        const marketCode = normalized.market;
        const selectionCode = normalized.selection;
        const oddsKey = football.oddsKeyFor(marketCode, selectionCode);
        const oddsMilli = match.markets[marketCode]
          ? match.markets.oddsMilli[oddsKey]
          : null;
        if (oddsMilli == null) {
          throw new ApiError(
            'market_disabled',
            'Ce marché n’est pas proposé pour ce match',
          );
        }
        const stakeGNF = football.normalizeBetAmount(amountGNF);
        const balance = await this._lockWallet(client, userId);
        if (balance < stakeGNF) {
          throw new ApiError('insufficient_funds', 'Solde insuffisant');
        }
        const balanceAfterGNF = balance - stakeGNF;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
            where user_id = $2`,
          [stakeGNF, userId],
        );
        const transactionId = newId('tx');
        const insertedTransaction = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference,
              idempotency_key, settled_at)
           values ($1, $2, 'football_bet', $3::bigint, 'completed',
                   'football', $4, now())
           returning *`,
          [transactionId, userId, -stakeGNF, key],
        );
        const lineMilli = football.selectionLineMilliFor(
          match.markets,
          marketCode,
          selectionCode,
        );
        const inserted = await client.query(
          `insert into football_bets
             (id, match_id, user_id, market, selection, selection_label,
              odds_milli, line_milli, stake_gnf, status, payout_gnf, net_gnf,
              balance_after_gnf, transaction_id, idempotency_key, is_live)
           values ($1, $2, $3, $4, $5, $6, $7, $8, $9::bigint, 'pending',
                   0, $10::bigint, $11::bigint, $12, $13, $14)
           returning *`,
          [
            newId('fbbet'),
            match.id,
            userId,
            marketCode,
            selectionCode,
            football.selectionLabel(
              { market: marketCode, selection: selectionCode, lineMilli },
              match,
            ),
            oddsMilli,
            lineMilli,
            stakeGNF,
            -stakeGNF,
            balanceAfterGNF,
            transactionId,
            key,
            isLive,
          ],
        );
        return {
          bet: this._mapFootballBet(inserted.rows[0]),
          match,
          transaction: this._mapTransaction(insertedTransaction.rows[0]),
          balanceGNF: balanceAfterGNF,
          duplicated: false,
        };
      });
    } catch (error) {
      if (error && error.code === '23505') {
        const raced = await existingLookup();
        if (raced) return raced;
      }
      throw error;
    }
  }

  async placeFootballCombo({
    userId,
    selections,
    amountGNF,
    idempotencyKey,
  }) {
    const key = normalizeIdempotencyKey(idempotencyKey);

    const existingLookup = async (client = this.pool) => {
      const existingRes = await client.query(
        'select * from football_combo_bets where user_id = $1 and idempotency_key = $2',
        [userId, key],
      );
      if (!existingRes.rowCount) return null;
      const entry = await this._footballComboEntry(client, existingRes.rows[0]);
      return {
        ...entry,
        transaction: null,
        balanceGNF: entry.bet.balanceAfterGNF,
        duplicated: true,
      };
    };

    const existing = await existingLookup();
    if (existing) return existing;

    try {
      return await withTransaction(this.pool, async (client) => {
        const insideExisting = await existingLookup(client);
        if (insideExisting) return insideExisting;

        const normalized = football.normalizeComboSelections(selections);
        const stakeGNF = football.normalizeBetAmount(amountGNF);
        const matchIds = normalized.map((item) => item.matchId);
        const placeholders = matchIds
          .map((_, index) => `$${index + 1}`)
          .join(', ');
        // Verrouille les matchs dans un ordre stable pour éviter les
        // interblocages entre combinés concurrents.
        const matchesRes = await client.query(
          `select * from football_matches
            where id in (${placeholders})
            order by id asc
            for update`,
          matchIds,
        );
        const matchesById = new Map(
          matchesRes.rows.map((row) => {
            const match = this._mapFootballMatch(row);
            return [match.id, match];
          }),
        );
        const legs = [];
        let comboIsLive = false;
        for (const [position, item] of normalized.entries()) {
          const match = matchesById.get(item.matchId);
          if (!match) {
            throw new ApiError('match_not_found', 'Match inconnu', 404);
          }
          if (!match.bettingOpen) {
            throw new ApiError(
              'betting_closed',
              'Les paris sont fermés pour ce match',
              409,
            );
          }
          if (match.status === 'live') comboIsLive = true;
          const checked = football.normalizeBetSelection(item.market, item.selection, {
            sport: match.sport,
          });
          const oddsKey = football.oddsKeyFor(checked.market, checked.selection);
          const oddsMilli = match.markets[checked.market]
            ? match.markets.oddsMilli[oddsKey]
            : null;
          if (oddsMilli == null) {
            throw new ApiError(
              'market_disabled',
              'Ce marché n’est pas proposé pour ce match',
            );
          }
          const lineMilli = football.selectionLineMilliFor(
            match.markets,
            checked.market,
            checked.selection,
          );
          legs.push({
            id: newId('fbleg'),
            matchId: match.id,
            position,
            market: checked.market,
            selection: checked.selection,
            selectionLabel: football.selectionLabel(
              {
                market: checked.market,
                selection: checked.selection,
                lineMilli,
              },
              match,
            ),
            oddsMilli,
            lineMilli,
            status: 'pending',
            settledAt: null,
          });
        }
        const oddsMilli = football.comboOddsMilli(legs);
        if (oddsMilli > football.FOOTBALL_MAX_COMBO_ODDS_MILLI) {
          throw new ApiError(
            'combo_odds_too_high',
            'Cote combinée trop élevée (maximum 1000,00)',
            400,
          );
        }
        const balance = await this._lockWallet(client, userId);
        if (balance < stakeGNF) {
          throw new ApiError('insufficient_funds', 'Solde insuffisant');
        }
        const balanceAfterGNF = balance - stakeGNF;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf - $1::bigint, updated_at = now()
            where user_id = $2`,
          [stakeGNF, userId],
        );
        const transactionId = newId('tx');
        const insertedTransaction = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference,
              idempotency_key, settled_at)
           values ($1, $2, 'football_bet', $3::bigint, 'completed',
                   'football', $4, now())
           returning *`,
          [transactionId, userId, -stakeGNF, key],
        );
        const comboId = newId('fbcombo');
        const insertedCombo = await client.query(
          `insert into football_combo_bets
             (id, user_id, selection_label, odds_milli, stake_gnf, status,
              payout_gnf, net_gnf, balance_after_gnf, transaction_id,
              idempotency_key, is_live)
           values ($1, $2, $3, $4, $5::bigint, 'pending', 0, $6::bigint,
                   $7::bigint, $8, $9, $10)
           returning *`,
          [
            comboId,
            userId,
            football.comboSelectionLabel(legs.length),
            oddsMilli,
            stakeGNF,
            -stakeGNF,
            balanceAfterGNF,
            transactionId,
            key,
            comboIsLive,
          ],
        );
        for (const leg of legs) {
          await client.query(
            `insert into football_combo_legs
               (id, combo_bet_id, match_id, position, market, selection,
                selection_label, odds_milli, line_milli)
             values ($1, $2, $3, $4, $5, $6, $7, $8, $9)`,
            [
              leg.id,
              comboId,
              leg.matchId,
              leg.position,
              leg.market,
              leg.selection,
              leg.selectionLabel,
              leg.oddsMilli,
              leg.lineMilli,
            ],
          );
        }
        return {
          bet: this._mapFootballComboBet(insertedCombo.rows[0], legs),
          match: null,
          matches: matchesById,
          transaction: this._mapTransaction(insertedTransaction.rows[0]),
          balanceGNF: balanceAfterGNF,
          duplicated: false,
        };
      });
    } catch (error) {
      if (error && error.code === '23505') {
        const raced = await existingLookup();
        if (raced) return raced;
      }
      throw error;
    }
  }

  async listFootballBetsByUser(userId, { limit = 50 } = {}) {
    const cap = clampLimit(limit, 50, 100);
    const [betsRes, combosRes] = await Promise.all([
      this.pool.query(
        `select * from football_bets
          where user_id = $1
          order by created_at desc
          limit $2`,
        [userId, cap],
      ),
      this.pool.query(
        `select * from football_combo_bets
          where user_id = $1
          order by created_at desc
          limit $2`,
        [userId, cap],
      ),
    ]);
    const singles = betsRes.rows.map((row) => this._mapFootballBet(row));
    const legsByCombo = await this._footballComboLegsFor(
      this.pool,
      combosRes.rows.map((row) => row.id),
    );
    const combos = combosRes.rows.map((row) =>
      this._mapFootballComboBet(row, legsByCombo.get(row.id) ?? []),
    );
    const matches = await this._footballMatchesMap(this.pool, [
      ...singles.map((bet) => bet.matchId),
      ...combos.flatMap((bet) => bet.legs.map((leg) => leg.matchId)),
    ]);
    return [
      ...singles.map((bet) => ({
        bet,
        match: matches.get(bet.matchId) ?? null,
      })),
      ...combos.map((bet) => ({ bet, match: null, matches })),
    ]
      .sort(
        (a, b) =>
          new Date(b.bet.createdAt).getTime() -
          new Date(a.bet.createdAt).getTime(),
      )
      .slice(0, cap);
  }

  async listFootballBetsByMatch(matchId, { limit = 200 } = {}) {
    const cap = clampLimit(limit, 200, 500);
    const [singlesRes, combosRes] = await Promise.all([
      this.pool.query(
        `select b.*, u.display_name
           from football_bets b
           join users u on u.id = b.user_id
          where b.match_id = $1
          order by b.created_at desc
          limit $2`,
        [matchId, cap],
      ),
      this.pool.query(
        `select c.*, u.display_name
           from football_combo_bets c
           join users u on u.id = c.user_id
           join football_combo_legs l on l.combo_bet_id = c.id
          where l.match_id = $1
          order by c.created_at desc
          limit $2`,
        [matchId, cap],
      ),
    ]);
    const legsByCombo = await this._footballComboLegsFor(
      this.pool,
      combosRes.rows.map((row) => row.id),
    );
    const combos = combosRes.rows.map((row) =>
      this._mapFootballComboBet(row, legsByCombo.get(row.id) ?? []),
    );
    const matches = await this._footballMatchesMap(this.pool, [
      ...singlesRes.rows.map((row) => row.match_id),
      ...combos.flatMap((bet) => bet.legs.map((leg) => leg.matchId)),
    ]);
    return [
      ...singlesRes.rows.map((row) => ({
        bet: this._mapFootballBet(row),
        match: matches.get(row.match_id) ?? null,
        displayName: row.display_name ?? null,
      })),
      ...combosRes.rows.map((row, index) => ({
        bet: combos[index],
        match: null,
        matches,
        displayName: row.display_name ?? null,
      })),
    ]
      .sort(
        (a, b) =>
          new Date(b.bet.createdAt).getTime() -
          new Date(a.bet.createdAt).getTime(),
      )
      .slice(0, cap);
  }

  /**
   * Résout la jambe d'un combiné sur un match (gagnée, perdue ou annulée),
   * puis applique la règle du combiné : perte immédiate, cote recalculée sans
   * les jambes annulées, gain ou remboursement à la dernière jambe résolue.
   */
  async _resolveFootballComboLeg(
    client,
    { comboId, matchId, legStatus, settledByMatchId },
  ) {
    const comboRes = await client.query(
      'select * from football_combo_bets where id = $1 for update',
      [comboId],
    );
    if (!comboRes.rowCount) {
      return { settled: false, outcome: null, payoutGNF: 0 };
    }
    const legUpdate = await client.query(
      `update football_combo_legs
          set status = $3, settled_at = now()
        where combo_bet_id = $1 and match_id = $2 and status = 'pending'
        returning id`,
      [comboId, matchId, legStatus],
    );
    if (!legUpdate.rowCount) {
      return { settled: false, outcome: null, payoutGNF: 0 };
    }
    const combo = this._mapFootballComboBet(
      comboRes.rows[0],
      await this._footballComboLegRows(client, comboId),
    );
    if (combo.status !== 'pending') {
      return { settled: false, outcome: combo.status, payoutGNF: 0 };
    }
    if (combo.legs.some((leg) => leg.status === 'lost')) {
      await client.query(
        `update football_combo_bets
            set status = 'lost',
                payout_gnf = 0,
                net_gnf = -stake_gnf,
                settled_at = now(),
                settled_by_match_id = $2
          where id = $1`,
        [combo.id, settledByMatchId],
      );
      return { settled: true, outcome: 'lost', payoutGNF: 0 };
    }
    const active = combo.legs.filter((leg) => leg.status !== 'void');
    const adjustedOddsMilli = football.comboOddsMilli(active);
    if (combo.legs.some((leg) => leg.status === 'pending')) {
      await client.query(
        'update football_combo_bets set odds_milli = $2 where id = $1',
        [combo.id, adjustedOddsMilli],
      );
      return { settled: false, outcome: 'pending', payoutGNF: 0 };
    }
    const wonLegs = combo.legs.filter((leg) => leg.status === 'won');
    const refund = wonLegs.length === 0;
    const oddsMilli = refund ? 1000 : football.comboOddsMilli(wonLegs);
    const payoutGNF = refund
      ? combo.stakeGNF
      : football.footballPayoutGNF(combo.stakeGNF, oddsMilli);
    const balance = await this._lockWallet(client, combo.userId);
    const balanceAfterGNF = balance + payoutGNF;
    await client.query(
      `update wallets
          set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
        where user_id = $2`,
      [payoutGNF, combo.userId],
    );
    const payoutTransactionId = newId('tx');
    await client.query(
      `insert into transactions
         (id, user_id, kind, amount_gnf, status, reference,
          idempotency_key, settled_at)
       values ($1, $2, 'football_bet', $3::bigint, 'completed',
               'football', $4, now())`,
      [
        payoutTransactionId,
        combo.userId,
        payoutGNF,
        `${combo.id}:${refund ? 'refund' : 'payout'}`,
      ],
    );
    const newStatus = refund ? 'refunded' : 'won';
    await client.query(
      `update football_combo_bets
          set status = $2,
              odds_milli = $3,
              payout_gnf = $4::bigint,
              net_gnf = $5::bigint,
              balance_after_gnf = $6::bigint,
              payout_transaction_id = $7,
              settled_at = now(),
              settled_by_match_id = $8
        where id = $1`,
      [
        combo.id,
        newStatus,
        oddsMilli,
        payoutGNF,
        refund ? 0 : payoutGNF - combo.stakeGNF,
        balanceAfterGNF,
        payoutTransactionId,
        settledByMatchId,
      ],
    );
    return { settled: true, outcome: newStatus, payoutGNF };
  }

  async settleFootballMatch(
    matchId,
    { homeGoals, awayGoals, halfTimeHomeGoals, halfTimeAwayGoals } = {},
  ) {
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from football_matches where id = $1 for update',
        [matchId],
      );
      if (!found.rowCount) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      const match = this._mapFootballMatch(found.rows[0]);
      if (match.status === 'cancelled') {
        throw new ApiError('match_cancelled', 'Ce match a été annulé', 409);
      }
      const score = football.validateScore(homeGoals, awayGoals, {
        sport: match.sport,
      });
      const halfTimeScore = football.normalizeHalfTimeScore(
        halfTimeHomeGoals,
        halfTimeAwayGoals,
        score,
        { sport: match.sport },
      );
      const settleOptions = { halfTimeScore };
      if (match.status === 'settled') {
        if (
          match.score &&
          match.score.homeGoals === score.homeGoals &&
          match.score.awayGoals === score.awayGoals
        ) {
          const allRes = await client.query(
            'select * from football_bets where match_id = $1',
            [matchId],
          );
          const all = allRes.rows.map((row) => this._mapFootballBet(row));
          const comboRes = await client.query(
            `select * from football_combo_bets
              where settled_by_match_id = $1
                and status in ('won', 'lost', 'refunded')`,
            [matchId],
          );
          const combos = comboRes.rows.map((row) => this._mapFootballComboBet(row));
          const comboWon = combos.filter((bet) => bet.status === 'won');
          const comboLost = combos.filter((bet) => bet.status === 'lost');
          const comboRefunded = combos.filter(
            (bet) => bet.status === 'refunded',
          );
          const wonSingles = all.filter((bet) => bet.status === 'won');
          const lostSingles = all.filter((bet) => bet.status === 'lost');
          const refundedSingles = all.filter(
            (bet) => bet.status === 'refunded',
          );
          const wonCount = wonSingles.length + comboWon.length;
          const lostCount = lostSingles.length + comboLost.length;
          const refundedCount =
            refundedSingles.length + comboRefunded.length;
          const voidedRes = await client.query(
            `select count(distinct combo_bet_id) as total
               from football_combo_legs
              where match_id = $1 and status = 'void'`,
            [matchId],
          );
          return {
            match,
            settledBets: wonCount + lostCount,
            wonBets: wonCount,
            lostBets: lostCount,
            refundedBets: refundedCount,
            refundedGNF:
              refundedSingles.reduce((sum, bet) => sum + bet.payoutGNF, 0) +
              comboRefunded.reduce((sum, bet) => sum + bet.payoutGNF, 0),
            voidedComboLegs: Number(voidedRes.rows[0]?.total ?? 0),
            totalPayoutGNF:
              wonSingles.reduce((sum, bet) => sum + bet.payoutGNF, 0) +
              comboWon.reduce((sum, bet) => sum + bet.payoutGNF, 0),
            duplicated: true,
          };
        }
        throw new ApiError(
          'match_already_settled',
          'Ce match est déjà réglé avec un autre score',
          409,
        );
      }

      const pendingRes = await client.query(
        `select * from football_bets
          where match_id = $1 and status = 'pending'
          for update`,
        [matchId],
      );
      let wonBets = 0;
      let lostBets = 0;
      let refundedBets = 0;
      let refundedGNF = 0;
      let totalPayoutGNF = 0;
      for (const row of pendingRes.rows) {
        const bet = this._mapFootballBet(row);
        const outcome = football.selectionOutcome(bet, score, settleOptions);
        if (outcome === 'won') {
          const payout = football.footballPayoutGNF(bet.stakeGNF, bet.oddsMilli);
          const balance = await this._lockWallet(client, bet.userId);
          const balanceAfterGNF = balance + payout;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [payout, bet.userId],
          );
          const payoutTransactionId = newId('tx');
          await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference,
                idempotency_key, settled_at)
             values ($1, $2, 'football_bet', $3::bigint, 'completed',
                     'football', $4, now())`,
            [payoutTransactionId, bet.userId, payout, `${bet.id}:payout`],
          );
          await client.query(
            `update football_bets
                set status = 'won',
                    payout_gnf = $2::bigint,
                    net_gnf = $2::bigint - stake_gnf,
                    balance_after_gnf = $3::bigint,
                    payout_transaction_id = $4,
                    settled_at = now()
              where id = $1`,
            [bet.id, payout, balanceAfterGNF, payoutTransactionId],
          );
          wonBets += 1;
          totalPayoutGNF += payout;
        } else if (outcome === 'void') {
          // Push (handicap ou total sur la ligne) ou nul sur un pari remis à
          // zéro : la mise est remboursée, le pari est clos en « refunded ».
          const balance = await this._lockWallet(client, bet.userId);
          const balanceAfterGNF = balance + bet.stakeGNF;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [bet.stakeGNF, bet.userId],
          );
          const refundTransactionId = newId('tx');
          await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference,
                idempotency_key, settled_at)
             values ($1, $2, 'football_bet', $3::bigint, 'completed',
                     'football', $4, now())`,
            [refundTransactionId, bet.userId, bet.stakeGNF, `${bet.id}:refund`],
          );
          await client.query(
            `update football_bets
                set status = 'refunded',
                    payout_gnf = stake_gnf,
                    net_gnf = 0,
                    balance_after_gnf = $2::bigint,
                    payout_transaction_id = $3,
                    settled_at = now()
              where id = $1`,
            [bet.id, balanceAfterGNF, refundTransactionId],
          );
          refundedBets += 1;
          refundedGNF += bet.stakeGNF;
        } else {
          await client.query(
            `update football_bets
                set status = 'lost',
                    payout_gnf = 0,
                    net_gnf = -stake_gnf,
                    settled_at = now()
              where id = $1`,
            [bet.id],
          );
          lostBets += 1;
        }
      }

      // Combinés : chaque jambe en attente sur ce match est résolue puis le
      // combiné est clôturé si toutes ses jambes le sont (ou dès une perte).
      const comboLegRes = await client.query(
        `select * from football_combo_legs
          where match_id = $1 and status = 'pending'
          order by combo_bet_id asc, position asc
          for update`,
        [matchId],
      );
      for (const legRow of comboLegRes.rows) {
        const leg = this._mapFootballComboLeg(legRow);
        const legStatus = football.selectionOutcome(leg, score, settleOptions);
        const comboOutcome = await this._resolveFootballComboLeg(client, {
          comboId: leg.comboBetId,
          matchId,
          legStatus,
          settledByMatchId: matchId,
        });
        if (!comboOutcome.settled) continue;
        if (comboOutcome.outcome === 'lost') {
          lostBets += 1;
        } else if (comboOutcome.outcome === 'won') {
          wonBets += 1;
          totalPayoutGNF += comboOutcome.payoutGNF;
        } else if (comboOutcome.outcome === 'refunded') {
          refundedBets += 1;
          refundedGNF += comboOutcome.payoutGNF;
        }
      }
      const voidedRes = await client.query(
        `select count(distinct combo_bet_id) as total
           from football_combo_legs
          where match_id = $1 and status = 'void'`,
        [matchId],
      );

      const updated = await client.query(
        `update football_matches
            set status = 'settled',
                home_goals = $2,
                away_goals = $3,
                half_time_home_goals = $4,
                half_time_away_goals = $5,
                live_betting_enabled = false,
                settled_at = now(),
                updated_at = now()
          where id = $1
          returning *`,
        [
          matchId,
          score.homeGoals,
          score.awayGoals,
          halfTimeScore ? halfTimeScore.homeGoals : null,
          halfTimeScore ? halfTimeScore.awayGoals : null,
        ],
      );
      return {
        match: this._mapFootballMatch(updated.rows[0]),
        settledBets: wonBets + lostBets,
        wonBets,
        lostBets,
        refundedBets,
        refundedGNF,
        voidedComboLegs: Number(voidedRes.rows[0]?.total ?? 0),
        totalPayoutGNF,
        duplicated: false,
      };
    });
  }

  async cancelFootballMatch(matchId, { reason = null } = {}) {
    const cancelReason = football.normalizeCancelReason(reason);
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from football_matches where id = $1 for update',
        [matchId],
      );
      if (!found.rowCount) {
        throw new ApiError('match_not_found', 'Match inconnu', 404);
      }
      const match = this._mapFootballMatch(found.rows[0]);
      if (match.status === 'settled') {
        throw new ApiError(
          'match_already_settled',
          'Un match réglé ne peut plus être annulé',
          409,
        );
      }
      if (match.status === 'cancelled') {
        const refundedRes = await client.query(
          `select stake_gnf from football_bets
            where match_id = $1 and status = 'refunded'`,
          [matchId],
        );
        const comboRefundedRes = await client.query(
          `select stake_gnf from football_combo_bets
            where settled_by_match_id = $1 and status = 'refunded'`,
          [matchId],
        );
        const voidedRes = await client.query(
          `select count(*) as total from football_combo_legs
            where match_id = $1 and status = 'void'`,
          [matchId],
        );
        const refundRows = [...refundedRes.rows, ...comboRefundedRes.rows];
        return {
          match,
          refundedBets: refundRows.length,
          refundedGNF: refundRows.reduce(
            (sum, row) => sum + Number(row.stake_gnf),
            0,
          ),
          voidedComboLegs: Number(voidedRes.rows[0]?.total ?? 0),
          duplicated: true,
        };
      }

      const pendingRes = await client.query(
        `select * from football_bets
          where match_id = $1 and status = 'pending'
          for update`,
        [matchId],
      );
      let refundedBets = 0;
      let refundedGNF = 0;
      for (const row of pendingRes.rows) {
        const bet = this._mapFootballBet(row);
        const balance = await this._lockWallet(client, bet.userId);
        const balanceAfterGNF = balance + bet.stakeGNF;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [bet.stakeGNF, bet.userId],
        );
        const refundTransactionId = newId('tx');
        await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference,
              idempotency_key, settled_at)
           values ($1, $2, 'football_bet', $3::bigint, 'completed',
                   'football', $4, now())`,
          [refundTransactionId, bet.userId, bet.stakeGNF, `${bet.id}:refund`],
        );
        await client.query(
          `update football_bets
              set status = 'refunded',
                  payout_gnf = stake_gnf,
                  net_gnf = 0,
                  balance_after_gnf = $2::bigint,
                  payout_transaction_id = $3,
                  settled_at = now()
            where id = $1`,
          [bet.id, balanceAfterGNF, refundTransactionId],
        );
        refundedBets += 1;
        refundedGNF += bet.stakeGNF;
      }

      // Combinés : la jambe annulée devient « void » (cote 1,00). Le combiné
      // reste en attente s'il a d'autres jambes à jouer, gagne sur les seules
      // jambes gagnantes s'il était sur le point de se terminer, ou rembourse
      // sa mise si toutes ses jambes sont annulées.
      const comboLegRes = await client.query(
        `select * from football_combo_legs
          where match_id = $1 and status = 'pending'
          order by combo_bet_id asc, position asc
          for update`,
        [matchId],
      );
      for (const legRow of comboLegRes.rows) {
        const leg = this._mapFootballComboLeg(legRow);
        const comboOutcome = await this._resolveFootballComboLeg(client, {
          comboId: leg.comboBetId,
          matchId,
          legStatus: 'void',
          settledByMatchId: matchId,
        });
        if (comboOutcome.settled && comboOutcome.outcome === 'refunded') {
          refundedBets += 1;
          refundedGNF += comboOutcome.payoutGNF;
        }
      }
      const voidedRes = await client.query(
        `select count(*) as total from football_combo_legs
          where match_id = $1 and status = 'void'`,
        [matchId],
      );

      const updated = await client.query(
        `update football_matches
            set status = 'cancelled',
                live_betting_enabled = false,
                cancelled_at = now(),
                cancel_reason = $2,
                updated_at = now()
          where id = $1
          returning *`,
        [matchId, cancelReason],
      );
      return {
        match: this._mapFootballMatch(updated.rows[0]),
        refundedBets,
        refundedGNF,
        voidedComboLegs: Number(voidedRes.rows[0]?.total ?? 0),
        duplicated: false,
      };
    });
  }

  async cashoutFootballBet({ userId, betId, idempotencyKey } = {}) {
    const id = String(betId ?? '');
    const rawKey =
      typeof idempotencyKey === 'string' ? idempotencyKey.trim() : '';
    const key = rawKey.slice(0, 100);
    try {
      return await withTransaction(this.pool, async (client) => {
        const singleRes = await client.query(
          'select * from football_bets where id = $1 for update',
          [id],
        );
        const comboRes = singleRes.rowCount
          ? { rowCount: 0, rows: [] }
          : await client.query(
              'select * from football_combo_bets where id = $1 for update',
              [id],
            );
        const isCombo = !singleRes.rowCount;
        const row = isCombo ? comboRes.rows[0] : singleRes.rows[0];
        if (!row || row.user_id !== userId) {
          throw new ApiError('bet_not_found', 'Pari inconnu', 404);
        }
        if (isCombo) {
          const legs = await this._footballComboLegRows(client, row.id);
          const bet = this._mapFootballComboBet(row, legs);
          const matches = await this._footballMatchesMap(
            client,
            legs.map((leg) => leg.matchId),
          );
          if (bet.status === 'cashed_out') {
            const txRes = bet.payoutTransactionId
              ? await client.query('select * from transactions where id = $1', [
                  bet.payoutTransactionId,
                ])
              : { rowCount: 0, rows: [] };
            return {
              bet,
              match: null,
              matches,
              transaction: txRes.rowCount
                ? this._mapTransaction(txRes.rows[0])
                : null,
              balanceGNF: bet.balanceAfterGNF,
              duplicated: true,
            };
          }
          if (bet.status !== 'pending') {
            throw new ApiError(
              'bet_not_cashable',
              'Ce pari n’est plus en attente : cashout impossible',
              409,
            );
          }
          const offer = football.cashoutOfferGNF({
            bet,
            matchesById: matches,
          });
          if (!offer) {
            throw new ApiError(
              'cashout_unavailable',
              'Le cashout n’est pas disponible pour ce pari',
              409,
            );
          }
          const balance = await this._lockWallet(client, userId);
          const balanceAfterGNF = balance + offer;
          await client.query(
            `update wallets
                set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
              where user_id = $2`,
            [offer, userId],
          );
          const transactionId = newId('tx');
          const transactionKey = key
            ? `cashout:${bet.id}:${key}`
            : `cashout:${bet.id}`;
          const insertedTx = await client.query(
            `insert into transactions
               (id, user_id, kind, amount_gnf, status, reference,
                idempotency_key, settled_at)
             values ($1, $2, 'football_cashout', $3::bigint, 'completed',
                     'football', $4, now())
             returning *`,
            [transactionId, userId, offer, transactionKey],
          );
          const updated = await client.query(
            `update football_combo_bets
                set status = 'cashed_out',
                    payout_gnf = $2::bigint,
                    net_gnf = $2::bigint - stake_gnf,
                    balance_after_gnf = $3::bigint,
                    payout_transaction_id = $4,
                    settled_at = now()
              where id = $1
              returning *`,
            [bet.id, offer, balanceAfterGNF, transactionId],
          );
          return {
            bet: this._mapFootballComboBet(updated.rows[0], legs),
            match: null,
            matches,
            transaction: this._mapTransaction(insertedTx.rows[0]),
            balanceGNF: balanceAfterGNF,
            duplicated: false,
          };
        }

        const bet = this._mapFootballBet(row);
        const matchRes = await client.query(
          'select * from football_matches where id = $1',
          [bet.matchId],
        );
        const match = matchRes.rowCount
          ? this._mapFootballMatch(matchRes.rows[0])
          : null;
        if (bet.status === 'cashed_out') {
          const txRes = bet.payoutTransactionId
            ? await client.query('select * from transactions where id = $1', [
                bet.payoutTransactionId,
              ])
            : { rowCount: 0, rows: [] };
          return {
            bet,
            match,
            transaction: txRes.rowCount
              ? this._mapTransaction(txRes.rows[0])
              : null,
            balanceGNF: bet.balanceAfterGNF,
            duplicated: true,
          };
        }
        if (bet.status !== 'pending') {
          throw new ApiError(
            'bet_not_cashable',
            'Ce pari n’est plus en attente : cashout impossible',
            409,
          );
        }
        const offer = football.cashoutOfferGNF({ bet, match });
        if (!offer) {
          throw new ApiError(
            'cashout_unavailable',
            'Le cashout n’est pas disponible pour ce pari',
            409,
          );
        }
        const balance = await this._lockWallet(client, userId);
        const balanceAfterGNF = balance + offer;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [offer, userId],
        );
        const transactionId = newId('tx');
        const transactionKey = key
          ? `cashout:${bet.id}:${key}`
          : `cashout:${bet.id}`;
        const insertedTx = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference,
              idempotency_key, settled_at)
           values ($1, $2, 'football_cashout', $3::bigint, 'completed',
                   'football', $4, now())
           returning *`,
          [transactionId, userId, offer, transactionKey],
        );
        const updated = await client.query(
          `update football_bets
              set status = 'cashed_out',
                  payout_gnf = $2::bigint,
                  net_gnf = $2::bigint - stake_gnf,
                  balance_after_gnf = $3::bigint,
                  payout_transaction_id = $4,
                  settled_at = now()
            where id = $1
            returning *`,
          [bet.id, offer, balanceAfterGNF, transactionId],
        );
        return {
          bet: this._mapFootballBet(updated.rows[0]),
          match,
          transaction: this._mapTransaction(insertedTx.rows[0]),
          balanceGNF: balanceAfterGNF,
          duplicated: false,
        };
      });
    } catch (error) {
      // Double clic concurrent : la seconde transaction retrouve le pari déjà
      // encaissé (statut cashed_out) ou la clé d'idempotence du mouvement.
      if (error && (error.code === '23505' || error.code === '40001')) {
        return this.cashoutFootballBet({ userId, betId, idempotencyKey });
      }
      throw error;
    }
  }

  // --- Codes promo et bonus d'inscription --------------------------------

  _mapPromoCode(row, now = Date.now()) {
    if (!row) return null;
    const record = {
      code: row.code,
      amountGNF: Number(row.amount_gnf),
      maxRedemptions:
        row.max_redemptions == null ? null : Number(row.max_redemptions),
      redemptionCount: Number(row.redemption_count ?? 0),
      active: Boolean(row.active),
      expiresAt: row.expires_at ? new Date(row.expires_at) : null,
      createdAt: new Date(row.created_at),
      updatedAt: new Date(row.updated_at),
    };
    return {
      ...record,
      expired: promo.isPromoExpired(record, now),
    };
  }

  /**
   * Crédite le bonus d'inscription (SIGNUP_BONUS_GNF) à un compte qui vient
   * d'être créé dans la transaction `client`, avec une clé d'idempotence
   * unique. Retourne la transaction créée, ou null si le bonus est désactivé
   * ou déjà versé.
   */
  async _grantSignupBonus(client, userId) {
    const amountGNF = promo.resolveSignupBonusGnf();
    if (!amountGNF) return null;
    const already = await client.query(
      `select 1 from transactions
        where user_id = $1 and idempotency_key = 'signup_bonus'`,
      [userId],
    );
    if (already.rowCount) return null;
    await client.query(
      `update wallets
          set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
        where user_id = $2`,
      [amountGNF, userId],
    );
    const inserted = await client.query(
      `insert into transactions
         (id, user_id, kind, amount_gnf, status, reference,
          idempotency_key, settled_at)
       values ($1, $2, 'signup_bonus', $3::bigint, 'completed',
               'signup', 'signup_bonus', now())
       returning *`,
      [newId('tx'), userId, amountGNF],
    );
    return this._mapTransaction(inserted.rows[0]);
  }

  async createPromoCode(input = {}) {
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du code promo invalides');
    }
    const amountGNF = promo.normalizePromoAmountGnf(input.amountGNF);
    const maxRedemptions = promo.normalizeMaxRedemptions(
      input.maxRedemptions,
    );
    const active =
      input.active === undefined ? true : promo.normalizePromoActive(input.active);
    const expiresAt = promo.normalizePromoExpiresAt(input.expiresAt, {
      now: Date.now(),
    });
    let code;
    if (input.code !== undefined && input.code !== null && input.code !== '') {
      code = promo.normalizePromoCode(input.code);
    } else {
      do {
        code = promo.generatePromoCode();
      } while (
        (
          await this.pool.query(
            'select 1 from promo_codes where code = $1',
            [code],
          )
        ).rowCount
      );
    }
    try {
      const inserted = await this.pool.query(
        `insert into promo_codes
           (code, amount_gnf, max_redemptions, active, expires_at)
         values ($1, $2::bigint, $3, $4, $5)
         returning *`,
        [code, amountGNF, maxRedemptions, active, expiresAt],
      );
      return this._mapPromoCode(inserted.rows[0]);
    } catch (error) {
      if (error && error.code === '23505') {
        throw new ApiError('promo_exists', 'Ce code promo existe déjà', 409);
      }
      throw error;
    }
  }

  async listPromoCodes() {
    const result = await this.pool.query(
      'select * from promo_codes order by created_at desc, code asc',
    );
    return result.rows.map((row) => this._mapPromoCode(row));
  }

  async updatePromoCode(rawCode, input = {}) {
    const code = promo.normalizePromoCode(rawCode);
    if (input == null || typeof input !== 'object' || Array.isArray(input)) {
      throw new ApiError('invalid_body', 'Données du code promo invalides');
    }
    return withTransaction(this.pool, async (client) => {
      const found = await client.query(
        'select * from promo_codes where code = $1 for update',
        [code],
      );
      if (!found.rowCount) {
        throw new ApiError('promo_not_found', 'Code promo inconnu', 404);
      }
      const current = this._mapPromoCode(found.rows[0]);
      const amountGNF =
        input.amountGNF === undefined
          ? current.amountGNF
          : promo.normalizePromoAmountGnf(input.amountGNF);
      const maxRedemptions =
        input.maxRedemptions === undefined
          ? current.maxRedemptions
          : promo.normalizeMaxRedemptions(input.maxRedemptions);
      const active =
        input.active === undefined
          ? current.active
          : promo.normalizePromoActive(input.active);
      const expiresAt =
        input.expiresAt === undefined
          ? current.expiresAt
          : promo.normalizePromoExpiresAt(input.expiresAt, {
              now: Date.now(),
              allowPast: true,
            });
      const updated = await client.query(
        `update promo_codes
            set amount_gnf = $2::bigint,
                max_redemptions = $3,
                active = $4,
                expires_at = $5,
                updated_at = now()
          where code = $1
          returning *`,
        [code, amountGNF, maxRedemptions, active, expiresAt],
      );
      return this._mapPromoCode(updated.rows[0]);
    });
  }

  async redeemPromoCode(userId, rawCode) {
    const code = promo.normalizePromoCode(rawCode);
    try {
      return await withTransaction(this.pool, async (client) => {
        const userRes = await client.query(
          'select id from users where id = $1',
          [userId],
        );
        if (!userRes.rowCount) {
          throw new ApiError('user_not_found', 'Utilisateur inconnu', 404);
        }
        const found = await client.query(
          'select * from promo_codes where code = $1 for update',
          [code],
        );
        if (!found.rowCount) {
          throw new ApiError('promo_not_found', 'Code promo inconnu', 404);
        }
        const record = this._mapPromoCode(found.rows[0]);
        if (!record.active) {
          throw new ApiError(
            'promo_inactive',
            'Ce code promo n’est plus actif',
            409,
          );
        }
        if (record.expired) {
          throw new ApiError('promo_expired', 'Ce code promo a expiré', 409);
        }
        const already = await client.query(
          'select 1 from promo_redemptions where user_id = $1 and code = $2',
          [userId, code],
        );
        if (already.rowCount) {
          throw new ApiError(
            'promo_already_redeemed',
            'Vous avez déjà utilisé ce code promo',
            409,
          );
        }
        if (
          record.maxRedemptions != null &&
          record.redemptionCount >= record.maxRedemptions
        ) {
          throw new ApiError(
            'promo_exhausted',
            'Ce code promo a atteint son nombre maximal d’utilisations',
            409,
          );
        }
        const balance = await this._lockWallet(client, userId);
        const balanceAfterGNF = balance + record.amountGNF;
        await client.query(
          `update wallets
              set balance_gnf = balance_gnf + $1::bigint, updated_at = now()
            where user_id = $2`,
          [record.amountGNF, userId],
        );
        const transactionId = newId('tx');
        const insertedTx = await client.query(
          `insert into transactions
             (id, user_id, kind, amount_gnf, status, reference,
              idempotency_key, settled_at)
           values ($1, $2, 'promo_code', $3::bigint, 'completed',
                   $4, $5, now())
           returning *`,
          [transactionId, userId, record.amountGNF, code, `promo:${code}`],
        );
        await client.query(
          `insert into promo_redemptions
             (id, code, user_id, amount_gnf, transaction_id)
           values ($1, $2, $3, $4::bigint, $5)`,
          [newId('promo_redemption'), code, userId, record.amountGNF, transactionId],
        );
        const updated = await client.query(
          `update promo_codes
              set redemption_count = redemption_count + 1,
                  updated_at = now()
            where code = $1
            returning *`,
          [code],
        );
        return {
          promo: this._mapPromoCode(updated.rows[0]),
          transaction: this._mapTransaction(insertedTx.rows[0]),
          balanceGNF: balanceAfterGNF,
        };
      });
    } catch (error) {
      if (error && error.code === '23505') {
        throw new ApiError(
          'promo_already_redeemed',
          'Vous avez déjà utilisé ce code promo',
          409,
        );
      }
      throw error;
    }
  }
}

// ---------------------------------------------------------------------------
// Fabrique
// ---------------------------------------------------------------------------

async function migrate(pool) {
  const sql = fs
    .readFileSync(path.join(__dirname, 'schema.sql'), 'utf8')
    .replace(/^\s*--.*$/gm, '');
  const statements = sql
    .split(';')
    .map((statement) => statement.trim())
    .filter((statement) => statement.length > 0);
  for (const statement of statements) {
    await pool.query(statement);
  }
}

/**
 * Crée la couche de données.
 * - `{ pool }` : utilise PostgreSQL (pool `pg` ou équivalent) et applique le schéma.
 * - sans pool ni DATABASE_URL : repli mémoire, avec un avertissement.
 * `migrateSchema: false` évite de rejouer le schéma (base déjà migrée).
 */
async function createStore({
  pool = null,
  databaseUrl = null,
  seed = true,
  migrateSchema = true,
  requireKyc = false,
  jackpotRoll = null,
  challengeCommissionBps = null,
} = {}) {
  let actualPool = pool;
  if (!actualPool && databaseUrl) {
    const { Pool } = require('pg');
    const needsSsl = /render\.com|supabase\.co|amazonaws\.com|neon\.tech/.test(databaseUrl);
    actualPool = new Pool({
      connectionString: databaseUrl,
      ssl: needsSsl ? { rejectUnauthorized: false } : undefined,
    });
  }
  if (actualPool) {
    if (migrateSchema) await migrate(actualPool);
    return {
      store: new PostgresStore(actualPool, {
        requireKyc,
        jackpotRoll,
        challengeCommissionBps,
      }),
      kind: 'postgres',
    };
  }
  return {
    store: new MemoryStore({
      seed,
      requireKyc,
      jackpotRoll,
      challengeCommissionBps,
    }),
    kind: 'memory',
  };
}

module.exports = {
  ApiError,
  MemoryStore,
  PostgresStore,
  createStore,
  migrate,
  normalizePhone,
  normalizeEmail,
  toGnf,
  newId,
};
