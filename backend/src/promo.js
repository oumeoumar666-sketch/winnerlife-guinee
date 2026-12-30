'use strict';

// Règles pures des bonus et codes promo. Aucune écriture ici : les crédits
// passent toujours par le journal `transactions` dans src/store.js.

const crypto = require('node:crypto');
const { ApiError } = require('./errors');

const PROMO_CODE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const PROMO_CODE_MIN_LENGTH = 3;
const PROMO_CODE_MAX_LENGTH = 32;
const PROMO_MIN_AMOUNT_GNF = 100;
const PROMO_MAX_AMOUNT_GNF = 5_000_000;
const PROMO_MAX_REDEMPTIONS_LIMIT = 1_000_000;

// Bonus d'inscription : 0 par défaut hors production pour ne jamais créditer
// de l'argent réel dans les tests ou en développement. En production, un
// montant par défaut de 5 000 GNF s'applique, toujours surchargeable via
// SIGNUP_BONUS_GNF (0 pour désactiver).
const SIGNUP_BONUS_PRODUCTION_DEFAULT_GNF = 5000;

function resolveSignupBonusGnf() {
  const raw = process.env.SIGNUP_BONUS_GNF;
  if (raw !== undefined && String(raw).trim() !== '') {
    const numeric = Number(String(raw).trim());
    if (
      Number.isInteger(numeric) &&
      numeric >= 0 &&
      numeric <= PROMO_MAX_AMOUNT_GNF
    ) {
      return numeric;
    }
    console.warn('[promo] SIGNUP_BONUS_GNF invalide : bonus d’inscription désactivé');
    return 0;
  }
  return process.env.NODE_ENV === 'production'
    ? SIGNUP_BONUS_PRODUCTION_DEFAULT_GNF
    : 0;
}

/** Code promo normalisé (majuscules, sans espaces autour). */
function normalizePromoCode(raw) {
  if (typeof raw !== 'string') {
    throw new ApiError('invalid_promo_code', 'Code promo invalide');
  }
  const code = raw.trim().toUpperCase();
  if (
    code.length < PROMO_CODE_MIN_LENGTH ||
    code.length > PROMO_CODE_MAX_LENGTH ||
    !/^[A-Z0-9][A-Z0-9_-]*$/.test(code)
  ) {
    throw new ApiError(
      'invalid_promo_code',
      `Code promo invalide (${PROMO_CODE_MIN_LENGTH} à ${PROMO_CODE_MAX_LENGTH} caractères : lettres, chiffres, - ou _)`,
    );
  }
  return code;
}

/** Code promo aléatoire lisible (sans I, O, 0, 1 ambigus). */
function generatePromoCode() {
  let code = '';
  for (let i = 0; i < 8; i += 1) {
    code += PROMO_CODE_ALPHABET[crypto.randomInt(0, PROMO_CODE_ALPHABET.length)];
  }
  return code;
}

function parsePositiveInteger(raw, { code, message, min, max }) {
  const value =
    typeof raw === 'number'
      ? raw
      : typeof raw === 'string' && raw.trim() !== ''
        ? Number(raw.trim())
        : Number.NaN;
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new ApiError(code, message);
  }
  return value;
}

function normalizePromoAmountGnf(raw) {
  return parsePositiveInteger(raw, {
    code: 'invalid_promo_amount',
    message: `Montant du code promo invalide (${PROMO_MIN_AMOUNT_GNF} à ${PROMO_MAX_AMOUNT_GNF} GNF)`,
    min: PROMO_MIN_AMOUNT_GNF,
    max: PROMO_MAX_AMOUNT_GNF,
  });
}

function normalizeMaxRedemptions(raw) {
  if (raw === undefined || raw === null || raw === '') return null;
  return parsePositiveInteger(raw, {
    code: 'invalid_max_redemptions',
    message: `Plafond d’utilisations invalide (1 à ${PROMO_MAX_REDEMPTIONS_LIMIT})`,
    min: 1,
    max: PROMO_MAX_REDEMPTIONS_LIMIT,
  });
}

function normalizePromoActive(raw) {
  if (typeof raw !== 'boolean') {
    throw new ApiError('invalid_promo_active', 'Le statut actif doit valoir true ou false');
  }
  return raw;
}

/** Date d'expiration optionnelle (null pour aucune). */
function normalizePromoExpiresAt(raw, { now = Date.now(), allowPast = false } = {}) {
  if (raw === undefined || raw === null || raw === '') return null;
  let date;
  if (raw instanceof Date) {
    date = new Date(raw.getTime());
  } else if (typeof raw === 'string') {
    date = new Date(raw.trim());
  } else {
    throw new ApiError('invalid_expires_at', 'Date d’expiration invalide');
  }
  if (Number.isNaN(date.getTime())) {
    throw new ApiError('invalid_expires_at', 'Date d’expiration invalide');
  }
  if (!allowPast && date.getTime() <= now) {
    throw new ApiError(
      'invalid_expires_at',
      'La date d’expiration doit être dans le futur',
    );
  }
  return date;
}

function isPromoExpired(promo, now = Date.now()) {
  return Boolean(promo?.expiresAt && new Date(promo.expiresAt).getTime() <= now);
}

module.exports = {
  PROMO_MIN_AMOUNT_GNF,
  PROMO_MAX_AMOUNT_GNF,
  PROMO_MAX_REDEMPTIONS_LIMIT,
  SIGNUP_BONUS_PRODUCTION_DEFAULT_GNF,
  resolveSignupBonusGnf,
  normalizePromoCode,
  generatePromoCode,
  normalizePromoAmountGnf,
  normalizeMaxRedemptions,
  normalizePromoActive,
  normalizePromoExpiresAt,
  isPromoExpired,
};
