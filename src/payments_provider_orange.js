'use strict';

// Connecteur Orange Money Guinée (API officielle, OAuth2 + webhooks signés).
//
// Portage JavaScript de `payments/app/providers/orange_money.py` : mêmes
// endpoints par défaut, mêmes corps de requête, mêmes contrôles. Les URL et
// délais restent configurables par variables d'environnement car les contrats
// Orange Money varient selon le pays et le produit souscrit.
//
// Aucun secret (client_secret, jeton OAuth2, signature) n'est journalisé ni
// renvoyé dans les réponses.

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
  'Ouvrez la page de paiement Orange Money pour confirmer le débit.',
  'Saisissez votre code secret uniquement dans l’interface Orange Money.',
  'Le portefeuille sera crédité automatiquement après confirmation de l’opérateur.',
];

class OrangeMoneyProvider {
  constructor(config, { fetchImpl = globalThis.fetch, now = () => Date.now() } = {}) {
    this.name = 'orange_money';
    this.mode = 'live';
    this.webhookMode = 'signature';
    this.signatureHeader = config.orangeSignatureHeader;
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
    return this.config.orangeMissingConfig();
  }

  get payoutConfigured() {
    return this.isConfigured && Boolean(this.config.orangePayoutUrl);
  }

  get payoutMissing() {
    return this.config.orangePayoutUrl ? [] : ['ORANGE_PAYOUT_URL'];
  }

  _ensureConfigured() {
    const missing = this.missingConfig;
    if (missing.length) {
      throw new ProviderNotConfigured(
        "Orange Money n'est pas configuré : renseignez " + missing.join(', '),
      );
    }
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
    const message = extractMessage(
      payload,
      `Orange Money a répondu HTTP ${status}`,
    );
    if (status === 429) {
      throw new ProviderError(
        'Orange Money limite les requêtes (réessayer plus tard)',
        { code: 'provider_rate_limited', retryable: true, uncertain: false },
      );
    }
    if (status >= 500) {
      throw new ProviderError(
        `Erreur Orange Money (${operation}) : ${message}`,
        { code: 'provider_unavailable', retryable: true, uncertain: uncertainOn5xx },
      );
    }
    throw new ProviderError(
      `Orange Money a refusé l'opération (${operation}) : ${message}`,
      { code: 'provider_rejected', retryable: false, uncertain: false },
    );
  }

  async _request(url, { method, headers, body, operation, uncertainOn5xx = false, timeoutMs }) {
    const controller = new AbortController();
    const effectiveTimeout = timeoutMs ?? this.config.orangeTimeoutSeconds * 1000;
    const timer = setTimeout(() => controller.abort(), effectiveTimeout);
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
          `Orange Money ne répond pas (${operation}, délai dépassé)`,
          { code: 'provider_timeout', retryable: true, uncertain: uncertainOn5xx },
        );
      }
      throw new ProviderError(`Orange Money injoignable (${operation})`, {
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

  async _accessToken() {
    this._ensureConfigured();
    const nowMs = this._now();
    if (this._token && nowMs < this._tokenExpiresAt) return this._token;
    const basic = Buffer.from(
      `${this.config.orangeClientId}:${this.config.orangeClientSecret}`,
      'utf8',
    ).toString('base64');
    const { status, payload } = await this._request(this.config.orangeTokenUrl, {
      method: 'POST',
      headers: {
        authorization: `Basic ${basic}`,
        accept: 'application/json',
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: 'grant_type=client_credentials',
      operation: 'jeton OAuth2',
    });
    this._raiseForStatus(status, payload, { operation: 'authentification' });
    const token = payload.access_token;
    if (typeof token !== 'string' || !token) {
      throw new ProviderError(
        'Réponse OAuth2 Orange Money invalide (jeton absent)',
        { code: 'provider_invalid_token', retryable: false, uncertain: false },
      );
    }
    let expiresIn = Number.parseInt(payload.expires_in, 10);
    if (!Number.isFinite(expiresIn) || expiresIn <= 0) expiresIn = 3600;
    this._token = token;
    this._tokenExpiresAt = nowMs + Math.max(60, expiresIn - 60) * 1000;
    return token;
  }

  async _authorizedRequest(
    method,
    url,
    { operation, jsonBody = undefined, params = undefined, uncertainOn5xx = false },
  ) {
    this._ensureConfigured();
    if (!url) {
      throw new ProviderNotConfigured(
        `Endpoint Orange Money manquant pour ${operation}`,
        { code: 'provider_endpoint_missing' },
      );
    }
    const token = await this._accessToken();
    let target = url;
    if (params) {
      const query = new URLSearchParams();
      for (const [key, value] of Object.entries(params)) {
        if (value === undefined || value === null || value === '') continue;
        query.set(key, String(value));
      }
      const encoded = query.toString();
      if (encoded) target += (target.includes('?') ? '&' : '?') + encoded;
    }
    const headers = {
      authorization: `Bearer ${token}`,
      accept: 'application/json',
    };
    let body;
    if (jsonBody !== undefined) {
      headers['content-type'] = 'application/json';
      body = JSON.stringify(jsonBody);
    }
    const { status, payload } = await this._request(target, {
      method,
      headers,
      body,
      operation,
      uncertainOn5xx,
    });
    if (status === 401) this._token = null;
    this._raiseForStatus(status, payload, { operation, uncertainOn5xx });
    return payload;
  }

  async requestCollection(req) {
    const body = {
      merchant_key: this.config.orangeMerchantKey,
      currency: req.currency || this.config.orangeCurrency,
      order_id: req.reference,
      reference: req.reference,
      amount: Math.trunc(Number(req.amount_gnf)),
      return_url: req.return_url || this.config.orangeReturnUrl,
      cancel_url: req.cancel_url || this.config.orangeCancelUrl,
      notif_url: req.notif_url || this.config.orangeNotifUrl,
      lang: 'fr',
    };
    const payload = await this._authorizedRequest(
      'POST',
      this.config.orangeCollectionUrl,
      { operation: 'création du paiement', jsonBody: body, uncertainOn5xx: false },
    );
    const rawStatus = firstNonEmpty(payload, [
      'status',
      'transaction_status',
      'payment_status',
      'state',
    ]);
    let status = rawStatus !== null ? normalizeStatus(rawStatus) : 'pending';
    const providerToken = firstNonEmpty(payload, [
      'pay_token',
      'payment_token',
      'notif_token',
      'token',
      'payToken',
    ]);
    const providerRef = firstNonEmpty(payload, [
      'txnid',
      'transaction_id',
      'transactionId',
      'provider_ref',
    ]);
    const paymentUrl = firstNonEmpty(payload, [
      'payment_url',
      'pay_url',
      'paymentUrl',
      'payUrl',
      'redirect_url',
      'checkout_url',
      'url',
    ]);
    const message = firstNonEmpty(payload, ['message', 'description']);
    if (!['succeeded', 'failed', 'expired'].includes(status)) {
      if (!paymentUrl) {
        throw new ProviderError(
          'Réponse Orange Money incomplète : lien de paiement absent',
          { code: 'provider_invalid_response', retryable: false, uncertain: false },
        );
      }
      status = 'pending';
    }
    if (status === 'failed' || status === 'expired') {
      return {
        status: 'failed',
        providerRef: providerRef ? String(providerRef) : null,
        providerToken: providerToken ? String(providerToken) : null,
        paymentUrl: null,
        instructions: [],
        failureCode: 'provider_rejected',
        failureMessage: String(message || 'Paiement refusé par Orange Money').slice(0, 240),
        metadata: { rawStatus: rawStatus ?? null },
      };
    }
    return {
      status: status === 'succeeded' ? 'succeeded' : 'pending',
      providerRef: providerRef ? String(providerRef) : null,
      providerToken: providerToken ? String(providerToken) : null,
      paymentUrl: paymentUrl ? String(paymentUrl) : null,
      instructions: [...COLLECTION_INSTRUCTIONS],
      metadata: { rawStatus: rawStatus ?? null },
    };
  }

  async requestPayout(req) {
    if (!this.config.orangePayoutUrl) {
      throw new ProviderNotConfigured(
        'Endpoint Orange Money de décaissement non configuré (ORANGE_PAYOUT_URL)',
        { code: 'payout_not_configured' },
      );
    }
    const body = {
      merchant_key: this.config.orangeMerchantKey,
      currency: req.currency || this.config.orangeCurrency,
      order_id: req.reference,
      reference: req.reference,
      amount: Math.trunc(Number(req.amount_gnf)),
      phone_number: req.phone_number,
      notif_url: this.config.orangeNotifUrl,
    };
    const payload = await this._authorizedRequest(
      'POST',
      this.config.orangePayoutUrl,
      { operation: 'décaissement', jsonBody: body, uncertainOn5xx: true },
    );
    const rawStatus = firstNonEmpty(payload, [
      'status',
      'transaction_status',
      'payout_status',
      'state',
    ]);
    let status = rawStatus !== null ? normalizeStatus(rawStatus) : 'processing';
    const providerRef = firstNonEmpty(payload, [
      'txnid',
      'transaction_id',
      'transactionId',
      'payout_id',
      'provider_ref',
    ]);
    const message = firstNonEmpty(payload, ['message', 'description']);
    if (status === 'unknown') status = 'processing';
    if (status === 'failed') {
      return {
        status: 'failed',
        providerRef: providerRef ? String(providerRef) : null,
        failureCode: 'provider_rejected',
        failureMessage: String(message || 'Décaissement refusé par Orange Money').slice(0, 240),
        metadata: { rawStatus: rawStatus ?? null },
      };
    }
    if (status === 'succeeded') {
      return {
        status: 'succeeded',
        providerRef: providerRef ? String(providerRef) : null,
        metadata: { rawStatus: rawStatus ?? null },
      };
    }
    return {
      status: 'processing',
      providerRef: providerRef ? String(providerRef) : null,
      metadata: { rawStatus: rawStatus ?? null },
    };
  }

  async getStatus(intent) {
    this._ensureConfigured();
    if (!this.config.orangeStatusUrl) {
      throw new ProviderNotConfigured(
        'Endpoint Orange Money de statut non configuré (ORANGE_STATUS_URL)',
        { code: 'status_not_configured' },
      );
    }
    const params = {
      order_id: intent.reference,
      amount: Math.trunc(Number(intent.amount_gnf || 0)),
    };
    if (intent.provider_token) params.pay_token = intent.provider_token;
    let payload;
    if (String(this.config.orangeStatusMethod).toUpperCase() === 'GET') {
      payload = await this._authorizedRequest(
        'GET',
        this.config.orangeStatusUrl,
        { operation: 'consultation de statut', params, uncertainOn5xx: false },
      );
    } else {
      payload = await this._authorizedRequest(
        'POST',
        this.config.orangeStatusUrl,
        { operation: 'consultation de statut', jsonBody: params, uncertainOn5xx: false },
      );
    }
    const rawStatus = firstNonEmpty(payload, [
      'status',
      'transaction_status',
      'transactionStatus',
      'payment_status',
      'payout_status',
      'state',
    ]);
    const status = rawStatus !== null ? normalizeStatus(rawStatus) : 'unknown';
    const providerRef = firstNonEmpty(payload, [
      'txnid',
      'transaction_id',
      'transactionId',
      'payout_id',
      'provider_ref',
    ]);
    const amount = parseAmount(
      firstNonEmpty(payload, [
        'amount',
        'transaction_amount',
        'transactionAmount',
        'montant',
      ]),
    );
    const currencyRaw = firstNonEmpty(payload, ['currency', 'devise']);
    const message = firstNonEmpty(payload, ['message', 'description', 'reason']);
    return {
      status,
      providerRef: providerRef ? String(providerRef) : null,
      amountGnf: amount,
      currency: currencyRaw ? String(currencyRaw).trim().toUpperCase() : null,
      rawStatus: rawStatus !== null ? String(rawStatus) : null,
      message: message ? String(message).slice(0, 240) : null,
      metadata: { payload },
    };
  }

  verifyWebhook(rawBody, headers) {
    const secret = this.config.orangeWebhookSecret;
    if (!secret) return false;
    const lowered = lowercaseHeaders(headers);
    let provided = String(
      lowered[String(this.config.orangeSignatureHeader).toLowerCase()] || '',
    ).trim();
    if (!provided) return false;
    if (provided.includes('=')) {
      const index = provided.indexOf('=');
      const prefix = provided.slice(0, index).toLowerCase();
      if (['sha256', 'hmac-sha256', 'hmac_sha256'].includes(prefix)) {
        provided = provided.slice(index + 1).trim();
      }
    }
    const expected = hmacSha256Hex(secret, rawBody);
    return signaturesMatch(provided, expected);
  }

  parseWebhook(payload, rawBody = Buffer.alloc(0)) {
    const fields = extractWebhookFields(payload, rawBody);
    if (!fields.reference) {
      throw new ProviderError('Webhook Orange Money sans référence de commande', {
        code: 'invalid_webhook',
        retryable: false,
      });
    }
    return {
      reference: fields.reference,
      status: fields.status,
      providerRef: fields.provider_ref,
      amountGnf: fields.amount_gnf,
      currency: fields.currency,
      rawStatus: fields.raw_status,
      eventKey: String(fields.event_key || ''),
      message: fields.message,
      metadata: fields.metadata || {},
    };
  }

  async getFloat() {
    if (!this.config.orangeBalanceUrl) return null;
    try {
      const payload = await this._authorizedRequest(
        'GET',
        this.config.orangeBalanceUrl,
        { operation: 'solde marchand', uncertainOn5xx: false },
      );
      const amount = parseAmount(
        firstNonEmpty(payload, [
          'available_balance',
          'availableBalance',
          'balance',
          'solde',
          'solde_disponible',
        ]),
      );
      const currencyRaw = firstNonEmpty(payload, ['currency', 'devise']);
      return {
        availableGnf: amount,
        currency: String(currencyRaw || 'GNF').trim().toUpperCase(),
        source: 'orange_money',
      };
    } catch {
      return null;
    }
  }
}

module.exports = { OrangeMoneyProvider, COLLECTION_INSTRUCTIONS };
