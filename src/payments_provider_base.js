'use strict';

// Types et outils communs aux connecteurs de paiement directs (Orange Money,
// MTN MoMo, sandbox). Ce module est le portage JavaScript de
// `payments/app/providers/base.py` : mêmes statuts normalisés, mêmes
// contrôles de montant/devise, aucun secret n'est jamais journalisé.

const crypto = require('node:crypto');

/** Erreur normalisée remontée par un connecteur opérateur. */
class ProviderError extends Error {
  constructor(
    message,
    { code = 'provider_error', retryable = true, uncertain = false } = {},
  ) {
    super(message);
    this.name = 'ProviderError';
    this.code = code;
    this.retryable = Boolean(retryable);
    this.uncertain = Boolean(uncertain);
  }
}

/** Configuration incomplète : inutile de réessayer. */
class ProviderNotConfigured extends ProviderError {
  constructor(message, { code = 'provider_not_configured' } = {}) {
    super(message, { code, retryable: false, uncertain: false });
    this.name = 'ProviderNotConfigured';
  }
}

/**
 * Normalise un numéro guinéen (+224 6XX XX XX XX) pour l'opérateur.
 * Lève une erreur si le numéro est invalide.
 */
function normalizePhoneNumber(raw) {
  let digits = String(raw ?? '').replace(/\D/g, '');
  if (digits.startsWith('00224')) {
    digits = digits.slice(5);
  } else if (digits.startsWith('224') && digits.length >= 11) {
    digits = digits.slice(3);
  }
  if (digits.length < 8 || digits.length > 15) {
    throw new Error('Numéro Mobile Money invalide');
  }
  if (digits.length === 9) return `+224${digits}`;
  return `+${digits}`;
}

/** Montant GNF entier strictement positif, ou null. */
function parseAmount(value) {
  if (typeof value === 'boolean' || value === null || value === undefined) return null;
  if (typeof value === 'number') {
    return Number.isInteger(value) && value > 0 ? value : null;
  }
  if (typeof value === 'string') {
    const cleaned = value.trim().replace(/[\s\u00a0]/g, '');
    if (!/^\d+$/.test(cleaned)) return null;
    const amount = Number(cleaned);
    return Number.isSafeInteger(amount) && amount > 0 ? amount : null;
  }
  return null;
}

function cleanKey(raw) {
  const text = String(raw ?? '')
    .trim()
    .toUpperCase()
    .replace(/-/g, '_')
    .replace(/ /g, '_');
  return text.normalize('NFKD').replace(/[\u0300-\u036f]/g, '');
}

const FAILED_TOKENS = [
  'UNSUCCESS',
  'FAIL',
  'REJECT',
  'DECLINE',
  'CANCEL',
  'ERROR',
  'REFUS',
  'ECHEC',
  'ECHOU',
  'ANNULE',
  'KO',
];
const EXPIRED_TOKENS = ['EXPIRE', 'TIMEOUT', 'TIMED_OUT'];
const SUCCESS_TOKENS = [
  'SUCCESS',
  'COMPLETED',
  'COMPLETE',
  'PAID',
  'ACCEPTED',
  'CONFIRMED',
  'DISBURSED',
  'PAYMENT_DONE',
  'REUSSI',
  'OK',
];
const PROCESSING_TOKENS = [
  'PROCESSING',
  'IN_PROGRESS',
  'INPROGRESS',
  'SENT',
  'EXECUTING',
  'SUBMITTED',
];
const PENDING_TOKENS = [
  'PENDING',
  'INITIATED',
  'CREATED',
  'WAITING',
  'NEW',
  'AUTHORIZED',
  'OPEN',
  'STARTED',
  'ATTENTE',
];

/** Convertit un statut opérateur en statut interne normalisé. */
function normalizeStatus(raw) {
  const key = cleanKey(raw);
  if (!key) return 'unknown';
  if (FAILED_TOKENS.some((token) => key.includes(token))) return 'failed';
  if (EXPIRED_TOKENS.some((token) => key.includes(token))) return 'expired';
  if (SUCCESS_TOKENS.some((token) => key.includes(token))) return 'succeeded';
  if (PROCESSING_TOKENS.some((token) => key.includes(token))) return 'processing';
  if (PENDING_TOKENS.some((token) => key.includes(token))) return 'pending';
  return 'unknown';
}

function firstNonEmpty(mapping, keys) {
  if (!mapping || typeof mapping !== 'object') return null;
  for (const key of keys) {
    const value = mapping[key];
    if (value !== null && value !== undefined && value !== '') return value;
  }
  return null;
}

function flattenPayload(payload) {
  const flat = { ...(payload && typeof payload === 'object' ? payload : {}) };
  for (const nestedKey of ['data', 'transaction', 'payment', 'body', 'result']) {
    const nested = flat[nestedKey];
    if (nested && typeof nested === 'object' && !Array.isArray(nested)) {
      for (const [key, value] of Object.entries(nested)) {
        if (flat[key] === undefined) flat[key] = value;
      }
    }
  }
  return flat;
}

function sha256Hex(value) {
  return crypto.createHash('sha256').update(value).digest('hex');
}

/** Extrait les champs utiles d'un corps de webhook (formats opérateurs variés). */
function extractWebhookFields(payload, rawBody = Buffer.alloc(0)) {
  const flat = flattenPayload(payload);
  let reference = firstNonEmpty(flat, [
    'order_id',
    'orderId',
    'ordernumber',
    'order_number',
    'merchant_order_id',
    'merchantOrderId',
    'reference',
    'merchant_reference',
    'external_id',
    'externalId',
    'customer_reference',
  ]);
  if (reference !== null) reference = String(reference).trim();

  const rawStatus = firstNonEmpty(flat, [
    'status',
    'transaction_status',
    'transactionStatus',
    'payment_status',
    'paymentStatus',
    'state',
  ]);
  let providerRef = firstNonEmpty(flat, [
    'txnid',
    'txn_id',
    'transaction_id',
    'transactionId',
    'provider_ref',
    'providerRef',
    'payment_id',
    'paymentId',
  ]);
  if (providerRef !== null) providerRef = String(providerRef).trim();

  const amount = parseAmount(
    firstNonEmpty(flat, [
      'amount',
      'montant',
      'transaction_amount',
      'transactionAmount',
      'total_amount',
      'totalAmount',
    ]),
  );
  const currencyRaw = firstNonEmpty(flat, ['currency', 'devise', 'currency_code']);
  const currency = currencyRaw ? String(currencyRaw).trim().toUpperCase() : null;
  let message = firstNonEmpty(flat, [
    'message',
    'reason',
    'failure_reason',
    'error_message',
  ]);
  if (message === null && (flat.error !== undefined || flat.errors !== undefined)) {
    try {
      message = JSON.stringify(flat.error ?? flat.errors);
    } catch {
      message = null;
    }
  }

  const eventId = firstNonEmpty(flat, [
    'event_id',
    'eventId',
    'notification_id',
    'notificationId',
    'webhook_id',
    'webhookId',
    'id',
  ]);
  let eventKey;
  if (eventId !== null && eventId !== undefined && eventId !== '') {
    eventKey = `event:${String(eventId).trim()}`;
  } else if (reference || providerRef) {
    eventKey =
      `${reference || ''}:${rawStatus || ''}:${providerRef || ''}:` +
      `${amount !== null && amount !== undefined ? amount : ''}`;
  } else {
    const raw = Buffer.isBuffer(rawBody) ? rawBody : Buffer.from(String(rawBody ?? ''));
    const source = raw.length > 0 ? raw : Buffer.from(JSON.stringify(payload ?? {}));
    eventKey = `sha256:${sha256Hex(source).slice(0, 32)}`;
  }
  if (eventKey.length > 200) {
    eventKey = `sha256:${sha256Hex(Buffer.from(eventKey))}`;
  }
  const rawStatusText =
    rawStatus !== null && rawStatus !== undefined ? String(rawStatus).trim() : null;
  return {
    reference: reference || null,
    raw_status: rawStatusText,
    status: normalizeStatus(rawStatus),
    provider_ref: providerRef || null,
    amount_gnf: amount,
    currency,
    message:
      message !== null && message !== undefined ? String(message).slice(0, 300) : null,
    event_key: eventKey,
    metadata: flat,
  };
}

/** Extrait un message lisible d'une réponse d'erreur opérateur. */
function extractMessage(payload, fallback) {
  if (payload && typeof payload === 'object') {
    for (const key of ['message', 'error_description', 'error', 'detail', 'description', 'reason']) {
      const value = payload[key];
      if (typeof value === 'string' && value.trim()) return value.trim().slice(0, 240);
      if (value && typeof value === 'object') {
        const nested = value.message ?? value.error;
        if (typeof nested === 'string' && nested.trim()) return nested.trim().slice(0, 240);
      }
    }
  }
  return fallback;
}

/** Comparaison de signatures à temps constant (chaînes hexadécimales). */
function signaturesMatch(provided, expected) {
  const left = String(provided ?? '').trim().toLowerCase();
  const right = String(expected ?? '').trim().toLowerCase();
  if (!left || !right || left.length !== right.length) return false;
  try {
    return crypto.timingSafeEqual(Buffer.from(left), Buffer.from(right));
  } catch {
    return false;
  }
}

function hmacSha256Hex(secret, rawBody) {
  const raw = Buffer.isBuffer(rawBody) ? rawBody : Buffer.from(String(rawBody ?? ''), 'utf8');
  return crypto.createHmac('sha256', String(secret)).update(raw).digest('hex');
}

/** En-têtes en minuscules, quel que soit le conteneur (Node, Fetch, tests). */
function lowercaseHeaders(headers) {
  const lowered = {};
  if (!headers) return lowered;
  if (typeof headers.forEach === 'function' && typeof headers.get === 'function') {
    headers.forEach((value, key) => {
      lowered[String(key).toLowerCase()] = value;
    });
    return lowered;
  }
  if (Array.isArray(headers)) {
    for (const [key, value] of headers) lowered[String(key).toLowerCase()] = value;
    return lowered;
  }
  for (const [key, value] of Object.entries(headers)) {
    lowered[String(key).toLowerCase()] = Array.isArray(value) ? value.join(', ') : value;
  }
  return lowered;
}

const PAYOUT_OUTCOMES = ['pending', 'success', 'failed'];

module.exports = {
  ProviderError,
  ProviderNotConfigured,
  PAYOUT_OUTCOMES,
  normalizePhoneNumber,
  parseAmount,
  normalizeStatus,
  firstNonEmpty,
  extractWebhookFields,
  extractMessage,
  signaturesMatch,
  hmacSha256Hex,
  lowercaseHeaders,
  sha256Hex,
};
