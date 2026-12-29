'use strict';

// Connexion par téléphone via Sakitoo SMS (codes OTP).
//
// La clé API Sakitoo (sk_live_… ou sk_test_…) reste EXCLUSIVEMENT sur le
// serveur : elle n'est jamais renvoyée au client, jamais journalisée, jamais
// incluse dans une erreur. L'application joueur ne parle qu'au backend
// WinnerLife (/api/auth/phone/...), qui appelle Sakitoo puis vérifie le code.
//
// Contrat public (https://sakitoosms.com/api/openapi.json) :
//   POST /api/otp/send   { phone, app_name, template?, length?, ttl?,
//                          max_attempts?, sender_name?, channel } + Idempotency-Key
//                        → { success, otp_id, expires_in, max_attempts, test? }
//   POST /api/otp/verify { otp_id, code }
//                        → { success, valid, reason?, attempts_left? }
// Erreurs : { success:false, error, code, request_id }, 429 avec Retry-After.
// Avec une clé sk_test_, aucun SMS n'est envoyé et le code est 000000.

const DEFAULT_BASE_URL = 'https://sakitoosms.com';
const DEFAULT_APP_NAME = 'WinnerLife';
const DEFAULT_TIMEOUT_MS = 10_000;
const CODE_LENGTH = 6;
const TTL_SECONDS = 600;
const MAX_ATTEMPTS = 5;

class SakitooError extends Error {
  constructor(
    message,
    {
      status = 0,
      code = null,
      retryAfter = null,
      requestId = null,
      providerMessage = null,
      cause = null,
    } = {},
  ) {
    super(message);
    this.name = 'SakitooError';
    this.status = status;
    this.code = code;
    this.retryAfter = retryAfter;
    this.requestId = requestId;
    this.providerMessage = providerMessage;
    this.cause = cause;
  }
}

function normalizeTimeout(value) {
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed >= 1_000 ? parsed : DEFAULT_TIMEOUT_MS;
}

function normalizeBaseUrl(value) {
  const text = String(value ?? '').trim() || DEFAULT_BASE_URL;
  return text.replace(/\/+$/, '');
}

function normalizeAppName(value) {
  const text = String(value ?? '').trim();
  return (text || DEFAULT_APP_NAME).slice(0, 30);
}

function normalizeTemplate(value) {
  const text = String(value ?? '').trim();
  if (!text) return '';
  if (!text.includes('{CODE}')) {
    throw new Error('SAKITOO_TEMPLATE doit contenir {CODE}');
  }
  return text;
}

/** Retry-After : secondes ou date HTTP → durée en secondes (ou null). */
function parseRetryAfter(headerValue, now = Date.now()) {
  const raw = String(headerValue ?? '').trim();
  if (!raw) return null;
  if (/^\d+$/.test(raw)) {
    const seconds = Number(raw);
    return Number.isFinite(seconds) && seconds > 0 ? seconds : null;
  }
  const date = Date.parse(raw);
  if (!Number.isFinite(date)) return null;
  const seconds = Math.ceil((date - now) / 1000);
  return seconds > 0 ? seconds : null;
}

function positiveInt(value, fallback) {
  const parsed = Number(value);
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}

/**
 * Construit le client Sakitoo.
 * Lève une erreur de configuration sans jamais recopier la clé fournie.
 */
function createSakitooClient({
  apiKey,
  baseUrl = DEFAULT_BASE_URL,
  appName = DEFAULT_APP_NAME,
  template = '',
  senderName = '',
  timeoutMs = DEFAULT_TIMEOUT_MS,
  fetchImpl = globalThis.fetch,
} = {}) {
  const key = String(apiKey ?? '').trim();
  if (!/^sk_(live|test)_[A-Za-z0-9._-]{4,}$/.test(key)) {
    throw new Error(
      'SAKITOO_API_KEY invalide (attendu une clé sk_live_… ou sk_test_…)',
    );
  }
  if (typeof fetchImpl !== 'function') {
    throw new Error('fetch est indisponible : Node.js 20 ou supérieur est requis');
  }
  const base = normalizeBaseUrl(baseUrl);
  const name = normalizeAppName(appName);
  const templateText = normalizeTemplate(template);
  const sender = String(senderName ?? '').trim();
  const timeout = normalizeTimeout(timeoutMs);

  async function request(pathname, { body, idempotencyKey } = {}) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeout);
    const headers = {
      authorization: `Bearer ${key}`,
      accept: 'application/json',
      'content-type': 'application/json',
    };
    if (idempotencyKey) headers['Idempotency-Key'] = String(idempotencyKey);

    let response;
    try {
      response = await fetchImpl(`${base}${pathname}`, {
        method: 'POST',
        headers,
        body: JSON.stringify(body ?? {}),
        signal: controller.signal,
      });
    } catch (error) {
      // Message neutre : ne jamais recopier l'en-tête Authorization.
      throw new SakitooError('Service Sakitoo injoignable', { cause: error });
    } finally {
      clearTimeout(timer);
    }

    const text = await response.text().catch(() => '');
    let payload = null;
    if (text) {
      try {
        payload = JSON.parse(text);
      } catch {
        payload = null;
      }
    }

    if (!response.ok) {
      const code = typeof payload?.code === 'string' ? payload.code : null;
      const providerMessage =
        typeof payload?.error === 'string' ? payload.error : null;
      throw new SakitooError(
        `Sakitoo a refusé la demande (HTTP ${response.status}${
          code ? ` ${code}` : ''
        })`,
        {
          status: response.status,
          code,
          retryAfter: parseRetryAfter(response.headers?.get?.('retry-after')),
          requestId:
            typeof payload?.request_id === 'string' ? payload.request_id : null,
          providerMessage,
        },
      );
    }

    if (!payload || typeof payload !== 'object') {
      throw new SakitooError('Réponse Sakitoo illisible', {
        status: response.status,
      });
    }
    return payload;
  }

  return {
    name: 'sakitoo',
    baseUrl: base,
    appName: name,
    testMode: key.startsWith('sk_test_'),
    codeLength: CODE_LENGTH,
    ttlSeconds: TTL_SECONDS,
    maxAttempts: MAX_ATTEMPTS,

    /**
     * Demande l'envoi d'un code. `idempotencyKey` évite un double envoi si
     * l'appelant rejoue la même requête.
     */
    async sendOtp(phone, { idempotencyKey } = {}) {
      const payload = await request('/api/otp/send', {
        idempotencyKey,
        body: {
          phone,
          app_name: name,
          channel: 'sms',
          length: CODE_LENGTH,
          ttl: TTL_SECONDS,
          max_attempts: MAX_ATTEMPTS,
          ...(templateText ? { template: templateText } : {}),
          ...(sender ? { sender_name: sender } : {}),
        },
      });
      const otpId = payload.otp_id == null ? '' : String(payload.otp_id).trim();
      if (payload.success !== true || !otpId) {
        throw new SakitooError('Sakitoo n’a pas confirmé l’envoi du code', {
          status: 200,
          code: 'INVALID_RESPONSE',
        });
      }
      return {
        otpId,
        expiresIn: positiveInt(payload.expires_in, TTL_SECONDS),
        maxAttempts: positiveInt(payload.max_attempts, MAX_ATTEMPTS),
        test: payload.test === true,
        requestId:
          typeof payload.request_id === 'string' ? payload.request_id : null,
      };
    },

    /**
     * Vérifie un code auprès de Sakitoo. Un code n'est valable qu'une fois.
     * Retourne { valid, reason, attemptsLeft, otpId, requestId }.
     */
    async verifyOtp(otpId, code) {
      const payload = await request('/api/otp/verify', {
        body: { otp_id: String(otpId ?? ''), code: String(code ?? '') },
      });
      if (typeof payload.valid !== 'boolean') {
        throw new SakitooError('Réponse Sakitoo incomplète', {
          status: 200,
          code: 'INVALID_RESPONSE',
        });
      }
      return {
        valid: payload.valid === true,
        reason: typeof payload.reason === 'string' ? payload.reason : null,
        attemptsLeft: Number.isInteger(payload.attempts_left)
          ? payload.attempts_left
          : null,
        otpId: payload.otp_id == null ? String(otpId ?? '') : String(payload.otp_id),
        requestId:
          typeof payload.request_id === 'string' ? payload.request_id : null,
      };
    },
  };
}

/**
 * Client depuis l'environnement. Retourne null si la connexion par téléphone
 * n'est pas configurée ou est désactivée (SAKITOO_LOGIN_ENABLED=0).
 */
function createSakitooFromEnv(env = process.env) {
  if (String(env.SAKITOO_LOGIN_ENABLED ?? '').trim() === '0') return null;
  const apiKey = String(env.SAKITOO_API_KEY ?? '').trim();
  if (!apiKey) return null;
  return createSakitooClient({
    apiKey,
    baseUrl: env.SAKITOO_BASE_URL,
    appName: env.SAKITOO_APP_NAME,
    template: env.SAKITOO_TEMPLATE,
    senderName: env.SAKITOO_SENDER_NAME,
    timeoutMs: env.SAKITOO_TIMEOUT_MS,
  });
}

module.exports = {
  SakitooError,
  createSakitooClient,
  createSakitooFromEnv,
  parseRetryAfter,
  DEFAULT_BASE_URL,
  CODE_LENGTH,
  TTL_SECONDS,
  MAX_ATTEMPTS,
};
