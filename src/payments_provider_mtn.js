'use strict';

// Connecteur MTN Mobile Money — API Collections (encaissements uniquement).
//
// Encaissement :
//   1. POST {base}/collection/token/            (Basic apiUser:apiKey + clé d'abonnement)
//   2. POST {base}/collection/v1_0/requesttopay (X-Reference-Id, X-Target-Environment, X-Callback-Url)
//   3. GET  {base}/collection/v1_0/requesttopay/{referenceId} pour le statut
//
// Les webhooks MTN ne sont pas signés par l'opérateur : ils ne sont JAMAIS
// crus sur parole. Ils déclenchent uniquement une consultation de statut
// auprès de MTN (`webhookMode = 'status_lookup'`) ; seul un statut SUCCESSFUL
// confirmé par l'API (montant et devise vérifiés) crédite le portefeuille.
//
// Le décaissement automatique MTN (API Disbursements, produit distinct) n'est
// pas activé : les retraits MTN restent en validation manuelle.

const crypto = require('node:crypto');

const {
  ProviderError,
  ProviderNotConfigured,
  extractWebhookFields,
  extractMessage,
  firstNonEmpty,
  hmacSha256Hex,
  lowercaseHeaders,
  normalizeStatus,
  parseAmount,
  signaturesMatch,
} = require('./payments_provider_base');

const COLLECTION_INSTRUCTIONS = [
  'Confirmez la demande de paiement MTN MoMo sur votre téléphone : saisissez votre code secret uniquement dans l’interface MTN MoMo.',
  'Le portefeuille sera crédité automatiquement après confirmation de l’opérateur.',
];

class MtnMomoProvider {
  constructor(config, { fetchImpl = globalThis.fetch, now = () => Date.now() } = {}) {
    this.name = 'mtn_momo';
    this.mode = 'live';
    this.webhookMode = 'status_lookup';
    // Webhooks MTN non signés : le statut officiel (montant + devise) doit
    // toujours être vérifié avant de créditer.
    this.strictStatusVerification = true;
    this.signatureHeader = config.mtnMomoSignatureHeader;
    this.config = config;
    this._fetch = fetchImpl;
    this._now = () => {
      const value = now();
      return value instanceof Date ? value.getTime() : Number(value);
    };
    this._token = null;
    this._tokenExpiresAt = 0;
  }

  get isConfigured() {
    return this.missingConfig.length === 0;
  }

  get missingConfig() {
    return this.config.mtnMissingConfig();
  }

  // Le produit Disbursements MTN n'est pas branché : retraits manuels.
  get payoutConfigured() {
    return false;
  }

  get payoutMissing() {
    return [];
  }

  _ensureConfigured() {
    const missing = this.missingConfig;
    if (missing.length) {
      throw new ProviderNotConfigured(
        "MTN MoMo n'est pas configuré : renseignez " + missing.join(', '),
      );
    }
  }

  _url(pathname) {
    return `${this.config.mtnMomoBaseUrl}${pathname}`;
  }

  async _readJson(response) {
    try {
      const text = await response.text();
      if (!text) return {};
      const payload = JSON.parse(text);
      return payload && typeof payload === 'object' && !Array.isArray(payload)
        ? payload
        : {};
    } catch {
      return {};
    }
  }

  _raiseForStatus(status, payload, { operation, uncertainOn5xx = false }) {
    if (status >= 200 && status < 300) return;
    const message = extractMessage(payload, `MTN MoMo a répondu HTTP ${status}`);
    if (status === 429) {
      throw new ProviderError(
        'MTN MoMo limite les requêtes (réessayer plus tard)',
        { code: 'provider_rate_limited', retryable: true, uncertain: false },
      );
    }
    if (status >= 500) {
      throw new ProviderError(
        `Erreur MTN MoMo (${operation}) : ${message}`,
        { code: 'provider_unavailable', retryable: true, uncertain: uncertainOn5xx },
      );
    }
    throw new ProviderError(
      `MTN MoMo a refusé l'opération (${operation}) : ${message}`,
      { code: 'provider_rejected', retryable: false, uncertain: false },
    );
  }

  async _request(url, { method, headers, body, operation, uncertainOn5xx = false }) {
    const controller = new AbortController();
    const timer = setTimeout(
      () => controller.abort(),
      this.config.mtnMomoTimeoutSeconds * 1000,
    );
    let response;
    try {
      response = await this._fetch(url, {
        method,
        headers,
        body,
        signal: controller.signal,
      });
    } catch (error) {
      const aborted =
        error &&
        (error.name === 'AbortError' ||
          error.name === 'TimeoutError' ||
          error.code === 'ABORT_ERR');
      if (aborted) {
        throw new ProviderError(
          `MTN MoMo ne répond pas (${operation}, délai dépassé)`,
          { code: 'provider_timeout', retryable: true, uncertain: uncertainOn5xx },
        );
      }
      throw new ProviderError(`MTN MoMo injoignable (${operation})`, {
        code: 'provider_unreachable',
        retryable: true,
        uncertain: uncertainOn5xx,
      });
    } finally {
      clearTimeout(timer);
    }
    const payload = await this._readJson(response);
    return { status: response.status, payload };
  }

  get _subscriptionKey() {
    return this.config.mtnMomoSubscriptionKey;
  }

  async _accessToken() {
    this._ensureConfigured();
    const nowMs = this._now();
    if (this._token && nowMs < this._tokenExpiresAt) return this._token;
    const basic = Buffer.from(
      `${this.config.mtnMomoApiUser}:${this.config.mtnMomoApiKey}`,
      'utf8',
    ).toString('base64');
    const { status, payload } = await this._request(this._url('/collection/token/'), {
      method: 'POST',
      headers: {
        authorization: `Basic ${basic}`,
        'ocp-apim-subscription-key': this._subscriptionKey,
        accept: 'application/json',
      },
      operation: 'jeton OAuth2',
    });
    this._raiseForStatus(status, payload, { operation: 'authentification' });
    const token = payload.access_token;
    if (typeof token !== 'string' || !token) {
      throw new ProviderError(
        'Réponse OAuth2 MTN MoMo invalide (jeton absent)',
        { code: 'provider_invalid_token', retryable: false, uncertain: false },
      );
    }
    let expiresIn = Number.parseInt(payload.expires_in, 10);
    if (!Number.isFinite(expiresIn) || expiresIn <= 0) expiresIn = 3600;
    this._token = token;
    this._tokenExpiresAt = nowMs + Math.max(30, expiresIn - 30) * 1000;
    return token;
  }

  _collectionHeaders(token) {
    return {
      authorization: `Bearer ${token}`,
      'ocp-apim-subscription-key': this._subscriptionKey,
      'x-target-environment': this.config.mtnMomoTargetEnvironment,
      accept: 'application/json',
    };
  }

  async requestCollection(req) {
    this._ensureConfigured();
    const referenceId = crypto.randomUUID();
    const token = await this._accessToken();
    const headers = {
      ...this._collectionHeaders(token),
      'content-type': 'application/json',
      'x-reference-id': referenceId,
    };
    if (this.config.mtnMomoCallbackUrl) {
      headers['x-callback-url'] = this.config.mtnMomoCallbackUrl;
    }
    const body = JSON.stringify({
      amount: String(Math.trunc(Number(req.amount_gnf))),
      currency: req.currency || this.config.mtnMomoCurrency,
      externalId: req.reference,
      payer: {
        partyIdType: 'MSISDN',
        partyId: req.phone_number,
      },
      payerMessage: 'Dépôt WinnerLife',
      payeeNote: 'Dépôt joueur WinnerLife',
    });
    const { status, payload } = await this._request(
      this._url('/collection/v1_0/requesttopay'),
      { method: 'POST', headers, body, operation: 'demande de paiement' },
    );
    if (status === 202 || (status >= 200 && status < 300)) {
      return {
        status: 'pending',
        providerRef: referenceId,
        instructions: [...COLLECTION_INSTRUCTIONS],
        metadata: { referenceId },
      };
    }
    this._raiseForStatus(status, payload, { operation: 'demande de paiement' });
    throw new ProviderError('Réponse MTN MoMo inattendue', {
      code: 'provider_invalid_response',
      retryable: false,
    });
  }

  async requestPayout() {
    throw new ProviderNotConfigured(
      'Décaissement automatique MTN MoMo indisponible : le retrait reste en validation manuelle.',
      { code: 'payout_not_configured' },
    );
  }

  async getStatus(intent) {
    this._ensureConfigured();
    const referenceId = intent.provider_ref;
    if (!referenceId) {
      return {
        status: 'unknown',
        providerRef: null,
        amountGnf: null,
        currency: null,
        rawStatus: 'MISSING_REFERENCE',
        message: 'Référence MTN MoMo absente',
        metadata: {},
      };
    }
    const token = await this._accessToken();
    const { status, payload } = await this._request(
      this._url(`/collection/v1_0/requesttopay/${encodeURIComponent(referenceId)}`),
      {
        method: 'GET',
        headers: this._collectionHeaders(token),
        operation: 'consultation de statut',
      },
    );
    if (status === 404) {
      return {
        status: 'unknown',
        providerRef: referenceId,
        amountGnf: null,
        currency: null,
        rawStatus: 'NOT_FOUND',
        message: 'Transaction MTN MoMo introuvable',
        metadata: { payload },
      };
    }
    if (status === 401) this._token = null;
    this._raiseForStatus(status, payload, { operation: 'consultation de statut' });
    const rawStatus = payload.status ?? null;
    const message = firstNonEmpty(payload, ['reason', 'message']);
    return {
      status: rawStatus !== null ? normalizeStatus(rawStatus) : 'unknown',
      providerRef: referenceId,
      amountGnf: parseAmount(payload.amount),
      currency: payload.currency ? String(payload.currency).trim().toUpperCase() : null,
      rawStatus: rawStatus !== null ? String(rawStatus) : null,
      message: message ? String(message).slice(0, 240) : null,
      metadata: {
        financialTransactionId: payload.financialTransactionId ?? null,
        payload,
      },
    };
  }

  verifyWebhook(rawBody, headers) {
    const secret = this.config.mtnMomoWebhookSecret;
    if (!secret) return false;
    const lowered = lowercaseHeaders(headers);
    let provided = String(
      lowered[String(this.config.mtnMomoSignatureHeader).toLowerCase()] || '',
    ).trim();
    if (!provided) return false;
    if (provided.includes('=')) {
      const index = provided.indexOf('=');
      const prefix = provided.slice(0, index).toLowerCase();
      if (['sha256', 'hmac-sha256', 'hmac_sha256'].includes(prefix)) {
        provided = provided.slice(index + 1).trim();
      }
    }
    return signaturesMatch(provided, hmacSha256Hex(secret, rawBody));
  }

  parseWebhook(payload, rawBody = Buffer.alloc(0)) {
    const fields = extractWebhookFields(payload, rawBody);
    if (!fields.reference) {
      throw new ProviderError('Webhook MTN MoMo sans référence externe (externalId)', {
        code: 'invalid_webhook',
        retryable: false,
      });
    }
    const flattened =
      payload && typeof payload === 'object' ? payload : {};
    const providerRef =
      firstNonEmpty(flattened, [
        'referenceId',
        'reference_id',
        'financialTransactionId',
      ]) ?? fields.provider_ref;
    return {
      reference: fields.reference,
      status: fields.status,
      providerRef: providerRef ? String(providerRef) : null,
      amountGnf: fields.amount_gnf ?? parseAmount(flattened.amount),
      currency: fields.currency ?? null,
      rawStatus: fields.raw_status,
      eventKey: String(fields.event_key || ''),
      message: fields.message,
      metadata: fields.metadata || {},
    };
  }

  async getFloat() {
    return null;
  }
}

module.exports = { MtnMomoProvider, COLLECTION_INSTRUCTIONS };
