'use strict';

// Configuration de l'agrégateur de paiements interne au backend Node.
//
// L'agrégateur vit dans le même processus que le backend (pas d'instance
// Render supplémentaire, pas de commission d'agrégateur tiers) et appelle
// directement les API officielles des opérateurs Mobile Money :
//   - Orange Money Guinée (API officielle, OAuth2 + webhooks signés) ;
//   - MTN MoMo (API Collections, webhooks non signés → statut revérifié).
//
// Aucun secret n'est journalisé ni renvoyé dans les réponses : seuls les noms
// des variables manquantes sont exposés à l'administration (`providerMissing`,
// `configErrors`). Ce module est le portage JavaScript de `payments/app/config.py`.

const PAYMENTS_PROVIDERS = ['direct', 'orange_money', 'mtn_momo', 'sandbox'];
const SANDBOX_PAYOUT_OUTCOMES = ['pending', 'success', 'failed'];

const DEFAULT_ORANGE_TOKEN_URL = 'https://api.orange.com/oauth/v3/token';
const DEFAULT_ORANGE_API_BASE = 'https://api.orange.com/orange-money-webpay';
const DEFAULT_MTN_SANDBOX_BASE = 'https://sandbox.momodeveloper.mtn.com';
// Endpoint de production de l'API MoMo (Collections) — à adapter si le
// contrat MTN Guinée précise une autre URL via MTN_MOMO_BASE_URL.
const DEFAULT_MTN_PRODUCTION_BASE = 'https://proxy.momoapi.mtn.com';

function envText(env, name, fallback = '') {
  const value = env[name];
  if (value === undefined || value === null) return fallback;
  return String(value).trim() || fallback;
}

function envInt(env, name, fallback, { minimum = 1 } = {}) {
  const raw = envText(env, name);
  if (!raw) return fallback;
  const value = Number.parseInt(raw, 10);
  if (!Number.isFinite(value) || value < minimum) return fallback;
  return value;
}

function envFloat(env, name, fallback, { minimum = 0.1 } = {}) {
  const raw = envText(env, name);
  if (!raw) return fallback;
  const value = Number.parseFloat(raw);
  if (!Number.isFinite(value) || value < minimum) return fallback;
  return value;
}

function envBool(env, name, fallback = false) {
  const raw = envText(env, name).toLowerCase();
  if (!raw) return fallback;
  return ['1', 'true', 'yes', 'oui', 'on'].includes(raw);
}

function trimTrailingSlash(value) {
  return String(value ?? '').trim().replace(/\/+$/, '');
}

function normalizeBaseUrl(raw) {
  const trimmed = trimTrailingSlash(String(raw ?? '').trim());
  return trimTrailingSlash(trimmed.replace(/\/api(?:\/api)*$/i, ''));
}

/**
 * Indique si l'agrégateur interne doit être construit, d'après
 * l'environnement. `PAYMENTS_SERVICE_URL` reste prioritaire (service Python
 * historique) : dans ce cas le proxy existant est utilisé à la place.
 */
function aggregatorRequested(env = process.env) {
  if (normalizeBaseUrl(env.PAYMENTS_SERVICE_URL)) return false;
  return Boolean(
    envText(env, 'PAYMENTS_PROVIDER') ||
      envBool(env, 'PAYMENTS_ALLOW_SANDBOX', false) ||
      envText(env, 'ORANGE_CLIENT_ID') ||
      envText(env, 'ORANGE_CLIENT_SECRET') ||
      envText(env, 'ORANGE_MERCHANT_KEY') ||
      envText(env, 'MTN_MOMO_SUBSCRIPTION_KEY') ||
      envText(env, 'MTN_MOMO_API_USER') ||
      envText(env, 'MTN_MOMO_API_KEY'),
  );
}

class AggregatorConfig {
  constructor(env = process.env) {
    const sandboxAllowed = envBool(env, 'PAYMENTS_ALLOW_SANDBOX', false);
    const directCreds = Boolean(
      envText(env, 'ORANGE_CLIENT_ID') ||
        envText(env, 'ORANGE_CLIENT_SECRET') ||
        envText(env, 'ORANGE_MERCHANT_KEY') ||
        envText(env, 'MTN_MOMO_SUBSCRIPTION_KEY') ||
        envText(env, 'MTN_MOMO_API_USER') ||
        envText(env, 'MTN_MOMO_API_KEY'),
    );
    const rawProvider = envText(env, 'PAYMENTS_PROVIDER').toLowerCase();
    this.provider =
      rawProvider || (sandboxAllowed ? 'sandbox' : directCreds ? 'direct' : '');

    // --- Général -----------------------------------------------------------
    this.publicUrl =
      trimTrailingSlash(
        envText(env, 'PAYMENTS_PUBLIC_URL') ||
          envText(env, 'RENDER_EXTERNAL_URL') ||
          `http://127.0.0.1:${envText(env, 'PORT') || '3000'}`,
      ) || 'http://127.0.0.1:3000';
    this.disableScheduler = envBool(env, 'PAYMENTS_DISABLE_SCHEDULER', false);
    this.schedulerIntervalMs = envInt(env, 'PAYMENTS_SCHEDULER_INTERVAL_MS', 5000, {
      minimum: 500,
    });
    this.reconcileIntervalSeconds = envInt(
      env,
      'PAYMENTS_RECONCILE_INTERVAL_SECONDS',
      30,
      { minimum: 5 },
    );
    this.reconcileMinAgeSeconds = envInt(
      env,
      'PAYMENTS_RECONCILE_MIN_AGE_SECONDS',
      20,
      { minimum: 0 },
    );
    this.callbackRetryBaseSeconds = envInt(
      env,
      'PAYMENTS_CALLBACK_RETRY_BASE_SECONDS',
      5,
      { minimum: 1 },
    );
    this.callbackMaxAttempts = envInt(
      env,
      'PAYMENTS_CALLBACK_MAX_ATTEMPTS',
      12,
      { minimum: 1 },
    );
    this.collectionTtlSeconds = envInt(
      env,
      'PAYMENTS_COLLECTION_TTL_SECONDS',
      1800,
      { minimum: 60 },
    );
    this.payoutReviewAfterSeconds = envInt(
      env,
      'PAYMENTS_PAYOUT_REVIEW_AFTER_SECONDS',
      900,
      { minimum: 60 },
    );
    this.minAmountGnf = envInt(env, 'PAYMENTS_MIN_AMOUNT_GNF', 1, { minimum: 1 });
    this.maxAmountGnf = envInt(env, 'PAYMENTS_MAX_AMOUNT_GNF', 100_000_000, {
      minimum: 1,
    });
    if (this.maxAmountGnf < this.minAmountGnf) {
      this.maxAmountGnf = this.minAmountGnf;
    }
    this.allowedCurrencies = ['GNF'];

    // --- Sandbox -----------------------------------------------------------
    // Le mode sandbox crédite de vrais GNF dans le portefeuille : opt-in
    // explicite uniquement (PAYMENTS_ALLOW_SANDBOX=1), jamais par défaut.
    this.allowSandbox = sandboxAllowed;
    this.sandboxWebhookSecret = envText(
      env,
      'SANDBOX_WEBHOOK_SECRET',
      'sandbox-webhook-secret',
    );
    this.sandboxPayoutOutcome = (
      envText(env, 'SANDBOX_PAYOUT_OUTCOME', 'pending') || 'pending'
    ).toLowerCase();
    this.sandboxFloatGnf = envInt(env, 'SANDBOX_FLOAT_GNF', 10_000_000, {
      minimum: 0,
    });

    // --- Orange Money (API officielle) ------------------------------------
    this.orangeClientId = envText(env, 'ORANGE_CLIENT_ID');
    this.orangeClientSecret = envText(env, 'ORANGE_CLIENT_SECRET');
    this.orangeMerchantKey = envText(env, 'ORANGE_MERCHANT_KEY');
    this.orangeWebhookSecret = envText(env, 'ORANGE_WEBHOOK_SECRET');
    this.orangeSignatureHeader = envText(
      env,
      'ORANGE_SIGNATURE_HEADER',
      'X-Orange-Signature',
    );
    this.orangeCountry = (envText(env, 'ORANGE_COUNTRY', 'gn') || 'gn').toLowerCase();
    this.orangeCurrency = (envText(env, 'ORANGE_CURRENCY', 'GNF') || 'GNF').toUpperCase();
    this.orangeTimeoutSeconds = envFloat(env, 'ORANGE_TIMEOUT_SECONDS', 15, {
      minimum: 1,
    });
    this.orangeTokenUrl = envText(env, 'ORANGE_TOKEN_URL', DEFAULT_ORANGE_TOKEN_URL);
    const orangeBase = `${DEFAULT_ORANGE_API_BASE}/${this.orangeCountry}/v1`;
    this.orangeCollectionUrl = envText(
      env,
      'ORANGE_COLLECTION_URL',
      `${orangeBase}/webpayment`,
    );
    this.orangeStatusUrl = envText(
      env,
      'ORANGE_STATUS_URL',
      `${orangeBase}/transactionstatus`,
    );
    this.orangeStatusMethod = envText(env, 'ORANGE_STATUS_METHOD', 'POST').toUpperCase();
    this.orangePayoutUrl = envText(env, 'ORANGE_PAYOUT_URL');
    this.orangeBalanceUrl = envText(env, 'ORANGE_BALANCE_URL');
    this.orangeReturnUrl = envText(
      env,
      'ORANGE_RETURN_URL',
      `${this.publicUrl}/payment/return`,
    );
    this.orangeCancelUrl = envText(
      env,
      'ORANGE_CANCEL_URL',
      `${this.publicUrl}/payment/cancel`,
    );
    this.orangeNotifUrl = envText(
      env,
      'ORANGE_NOTIF_URL',
      `${this.publicUrl}/webhooks/orange_money`,
    );

    // --- MTN MoMo (API Collections) ---------------------------------------
    this.mtnMomoTargetEnvironment =
      envText(env, 'MTN_MOMO_TARGET_ENVIRONMENT', 'sandbox') || 'sandbox';
    this.mtnMomoBaseUrl =
      trimTrailingSlash(envText(env, 'MTN_MOMO_BASE_URL')) ||
      (this.mtnMomoTargetEnvironment === 'sandbox'
        ? DEFAULT_MTN_SANDBOX_BASE
        : DEFAULT_MTN_PRODUCTION_BASE);
    this.mtnMomoSubscriptionKey = envText(env, 'MTN_MOMO_SUBSCRIPTION_KEY');
    this.mtnMomoApiUser = envText(env, 'MTN_MOMO_API_USER');
    this.mtnMomoApiKey = envText(env, 'MTN_MOMO_API_KEY');
    this.mtnMomoCallbackUrl = envText(
      env,
      'MTN_MOMO_CALLBACK_URL',
      `${this.publicUrl}/webhooks/mtn_momo`,
    );
    this.mtnMomoWebhookSecret = envText(env, 'MTN_MOMO_WEBHOOK_SECRET');
    this.mtnMomoSignatureHeader = envText(
      env,
      'MTN_MOMO_SIGNATURE_HEADER',
      'X-MTN-Signature',
    );
    this.mtnMomoCurrency = (envText(env, 'MTN_MOMO_CURRENCY', 'GNF') || 'GNF').toUpperCase();
    this.mtnMomoTimeoutSeconds = envFloat(env, 'MTN_MOMO_TIMEOUT_SECONDS', 15, {
      minimum: 1,
    });
  }

  get enabled() {
    return Boolean(this.provider);
  }

  // --- Variables manquantes par opérateur ---------------------------------

  orangeMissingConfig() {
    const missing = [];
    if (!this.orangeClientId) missing.push('ORANGE_CLIENT_ID');
    if (!this.orangeClientSecret) missing.push('ORANGE_CLIENT_SECRET');
    if (!this.orangeMerchantKey) missing.push('ORANGE_MERCHANT_KEY');
    if (!this.orangeWebhookSecret) missing.push('ORANGE_WEBHOOK_SECRET');
    if (!this.orangeCollectionUrl) missing.push('ORANGE_COLLECTION_URL');
    if (!this.orangeNotifUrl) missing.push('ORANGE_NOTIF_URL');
    return missing;
  }

  orangePayoutMissingConfig() {
    return this.orangePayoutUrl ? [] : ['ORANGE_PAYOUT_URL'];
  }

  mtnMissingConfig() {
    const missing = [];
    if (!this.mtnMomoSubscriptionKey) missing.push('MTN_MOMO_SUBSCRIPTION_KEY');
    if (!this.mtnMomoApiUser) missing.push('MTN_MOMO_API_USER');
    if (!this.mtnMomoApiKey) missing.push('MTN_MOMO_API_KEY');
    if (!this.mtnMomoBaseUrl) missing.push('MTN_MOMO_BASE_URL');
    if (!this.mtnMomoTargetEnvironment) missing.push('MTN_MOMO_TARGET_ENVIRONMENT');
    return missing;
  }

  /** Variables manquantes pour le fournisseur actif (mode direct : cumul). */
  providerMissing() {
    if (this.provider === 'orange_money') return this.orangeMissingConfig();
    if (this.provider === 'mtn_momo') return this.mtnMissingConfig();
    if (this.provider === 'sandbox') {
      return this.allowSandbox ? [] : ['PAYMENTS_ALLOW_SANDBOX'];
    }
    if (this.provider === 'direct') {
      const orangeMissing = this.orangeMissingConfig();
      const mtnMissing = this.mtnMissingConfig();
      // Dès qu'un opérateur est complet, l'agrégateur peut encaisser.
      if (orangeMissing.length === 0 || mtnMissing.length === 0) return [];
      return [
        ...(orangeMissing.length ? orangeMissing.map((name) => `Orange: ${name}`) : []),
        ...(mtnMissing.length ? mtnMissing.map((name) => `MTN: ${name}`) : []),
      ];
    }
    return [`PAYMENTS_PROVIDER (${this.provider || 'vide'})`];
  }

  /** Vrai si au moins un canal d'encaissement est utilisable. */
  get providerReady() {
    if (!PAYMENTS_PROVIDERS.includes(this.provider)) return false;
    if (this.provider === 'orange_money') return this.orangeMissingConfig().length === 0;
    if (this.provider === 'mtn_momo') return this.mtnMissingConfig().length === 0;
    if (this.provider === 'direct') {
      return (
        this.orangeMissingConfig().length === 0 || this.mtnMissingConfig().length === 0
      );
    }
    return this.allowSandbox;
  }

  /** Vrai si un décaissement automatique est possible (Orange uniquement). */
  get payoutConfigured() {
    if (this.provider === 'sandbox') return this.allowSandbox;
    if (this.provider === 'orange_money') {
      return (
        this.orangeMissingConfig().length === 0 && Boolean(this.orangePayoutUrl)
      );
    }
    if (this.provider === 'direct') {
      return (
        this.orangeMissingConfig().length === 0 && Boolean(this.orangePayoutUrl)
      );
    }
    return false;
  }

  // --- Validation ---------------------------------------------------------

  validationErrors() {
    const errors = [];
    if (!PAYMENTS_PROVIDERS.includes(this.provider)) {
      errors.push(
        this.provider === 'comptwapay'
          ? "PAYMENTS_PROVIDER=comptwapay nécessite le service Python paiements/ (PAYMENTS_SERVICE_URL) : l'agrégateur interne gère direct, orange_money, mtn_momo et sandbox"
          : `PAYMENTS_PROVIDER invalide (${this.provider || 'vide'}) : utiliser ` +
              PAYMENTS_PROVIDERS.join(', '),
      );
    }
    if (!SANDBOX_PAYOUT_OUTCOMES.includes(this.sandboxPayoutOutcome)) {
      errors.push('SANDBOX_PAYOUT_OUTCOME invalide : pending, success ou failed');
    }
    if (this.provider === 'orange_money') {
      errors.push(...this.orangeMissingConfig());
    }
    if (this.provider === 'mtn_momo') {
      errors.push(...this.mtnMissingConfig());
    }
    return errors;
  }

  /** Détail par canal opérateur (noms de variables manquantes uniquement). */
  channelSummary() {
    const orangeMissing = this.orangeMissingConfig();
    const mtnMissing = this.mtnMissingConfig();
    return {
      orange_money: {
        configured: orangeMissing.length === 0,
        missing: orangeMissing,
        payoutConfigured:
          orangeMissing.length === 0 && Boolean(this.orangePayoutUrl),
        payoutMissing: this.orangePayoutMissingConfig(),
      },
      mtn_momo: {
        configured: mtnMissing.length === 0,
        missing: mtnMissing,
        // Le produit Disbursements MTN n'est pas branché : retraits manuels.
        payoutConfigured: false,
        payoutMissing: [],
      },
    };
  }

  get ready() {
    return this.validationErrors().length === 0;
  }

  /** Résumé sûr pour /status et Gestion WinnerLife (aucun secret). */
  publicSummary() {
    let mode = 'live';
    if (this.provider === 'sandbox') mode = 'sandbox';
    let currency = 'GNF';
    if (this.provider === 'orange_money') currency = this.orangeCurrency;
    if (this.provider === 'mtn_momo') currency = this.mtnMomoCurrency;
    return {
      provider: this.provider || 'disabled',
      mode,
      providerConfigured: this.providerReady,
      providerMissing: this.providerMissing(),
      payoutConfigured: this.payoutConfigured,
      currency,
      collectionTtlSeconds: this.collectionTtlSeconds,
    };
  }
}

function loadAggregatorConfig(env = process.env) {
  return new AggregatorConfig(env);
}

module.exports = {
  AggregatorConfig,
  PAYMENTS_PROVIDERS,
  SANDBOX_PAYOUT_OUTCOMES,
  aggregatorRequested,
  loadAggregatorConfig,
  normalizeBaseUrl,
};
