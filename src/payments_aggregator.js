'use strict';

// Agrégateur de paiements interne au backend Node WinnerLife.
//
// Ce module remplace le service Python `payments/` lorsqu'il est activé par
// `PAYMENTS_PROVIDER` (direct, orange_money, mtn_momo ou sandbox) : il tourne
// dans le même processus que le backend (aucune instance Render ni commission
// d'agrégateur tiers) et appelle directement les API officielles Orange Money
// et MTN MoMo.
//
// Principes :
//   - le backend reste l'unique autorité du portefeuille (table transactions,
//     soldes) ; l'agrégateur ne crédite jamais directement un joueur ;
//   - aucun crédit sur un simple retour navigateur : seuls un webhook vérifié
//     (signature HMAC pour Orange) ou un statut officiel confirmé (MTN MoMo :
//     webhook non signé → consultation obligatoire de l'API) avec montant et
//     devise vérifiés font passer une intention à « succeeded » ;
//   - repli Mobile Money manuel systématique : si un opérateur n'est pas
//     configuré, les appels lèvent une ApiError 503 (`provider_not_configured`,
//     `payout_not_configured`) qu'api.js transforme en `paymentFallbackReason` ;
//   - la machine à états, les rappels backend, le rapprochement et l'expiration
//     sont le portage JavaScript de `payments/app/service.py`.
//
// L'objet expose exactement l'interface de `createPaymentsProxy` (status,
// createDeposit, createWithdrawal, listIntents, getIntent, reconcileIntent,
// resendCallback, simulateIntent, reconcileAll, reconciliationRuns,
// tokenConfigured) pour qu'api.js et Gestion WinnerLife fonctionnent sans
// changement.

const crypto = require('node:crypto');

const { ApiError } = require('./errors');
const {
  ProviderError,
  normalizePhoneNumber,
  parseAmount,
  sha256Hex,
  lowercaseHeaders,
} = require('./payments_provider_base');
const { OrangeMoneyProvider } = require('./payments_provider_orange');
const { MtnMomoProvider } = require('./payments_provider_mtn');
const { SandboxProvider } = require('./payments_provider_sandbox');
const {
  PostgresPaymentStore,
  MemoryPaymentStore,
} = require('./payments_aggregator_store');
const { loadAggregatorConfig } = require('./payments_aggregator_config');

const FINAL_STATUSES = ['succeeded', 'failed', 'expired'];
const ACTIVE_STATUSES = ['initiated', 'pending', 'processing'];

const WEBHOOK_ALIASES = {
  orange: 'orange_money',
  'orange-money': 'orange_money',
  'orange_money': 'orange_money',
  mtn: 'mtn_momo',
  momo: 'mtn_momo',
  'mtn-momo': 'mtn_momo',
  'mtn_momo': 'mtn_momo',
  sandbox: 'sandbox',
};

function uuidHex() {
  return crypto.randomBytes(16).toString('hex');
}

function newId(prefix) {
  return `${prefix}_${uuidHex()}`;
}

function parseIso(value) {
  if (!value) return null;
  const date = value instanceof Date ? value : new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

function boundedInt(value, fallback, { min = 1, max = 200 } = {}) {
  if (value === null || value === undefined || value === '') return fallback;
  const parsed = Number.parseInt(String(value), 10);
  if (!Number.isFinite(parsed)) return fallback;
  return Math.min(max, Math.max(min, parsed));
}

function isPlainObject(value) {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value);
}

function truncate(value, max) {
  return String(value ?? '').slice(0, max);
}

// ---------------------------------------------------------------------------
// Backend local : confirmation / annulation via le store (pas d'auto-appel HTTP)
// ---------------------------------------------------------------------------

/**
 * Adaptateur qui remplace les appels HTTP du service Python vers les routes
 * internes `/internal/payments/transactions/...` par des appels directs au
 * store. Les contrôles (type, montant, état) et l'audit sont identiques à
 * ceux d'api.js ; le backend reste seul à modifier le portefeuille.
 */
class LocalBackend {
  constructor(store) {
    this.store = store;
  }

  async getTransaction(transactionId) {
    return this.store.getTransaction(transactionId);
  }

  async _walletBalance(userId) {
    if (typeof this.store.getWallet !== 'function') return null;
    try {
      return await this.store.getWallet(userId);
    } catch {
      return null;
    }
  }

  async _audit(entry) {
    if (typeof this.store.recordAdminAudit !== 'function') return;
    try {
      await this.store.recordAdminAudit(entry);
    } catch (error) {
      // Le journal d'audit ne doit jamais empêcher une confirmation déjà
      // appliquée côté portefeuille.
      console.error(
        '[payments] journal d’audit indisponible :',
        error?.message ?? error,
      );
    }
  }

  _validate(transaction, { kind, amountGnf }) {
    const declaredKind =
      kind === undefined || kind === null ? null : String(kind).trim();
    if (declaredKind && declaredKind !== transaction.kind) {
      throw new ApiError(
        'kind_mismatch',
        'Le type de transaction ne correspond pas à l’opération demandée',
        409,
      );
    }
    if (amountGnf !== undefined && amountGnf !== null) {
      const expected = Math.abs(Number(transaction.amountGNF));
      const provided = Number(amountGnf);
      if (!Number.isFinite(provided) || provided !== expected) {
        throw new ApiError(
          'amount_mismatch',
          'Le montant transmis ne correspond pas à la transaction',
          409,
        );
      }
    }
  }

  async confirmTransaction(
    transactionId,
    { kind, amountGnf, intentId = null, reference = null, providerRef = null } = {},
  ) {
    const transaction = await this.store.getTransaction(transactionId);
    this._validate(transaction, { kind, amountGnf });
    const action = 'transaction.auto_confirm';
    const path = `/internal/payments/transactions/${encodeURIComponent(transaction.id)}/confirm`;
    const baseDetails = { intentId, reference, providerRef };
    if (transaction.status === 'completed') {
      const balanceGNF = await this._walletBalance(transaction.userId);
      await this._audit({
        actor: 'Agrégateur de paiements',
        action,
        targetType: 'transaction',
        targetId: transaction.id,
        method: 'POST',
        path,
        statusCode: 200,
        details: {
          ...baseDetails,
          duplicated: true,
          kind: transaction.kind,
          amountGNF: transaction.amountGNF,
          status: transaction.status,
          newBalanceGNF: balanceGNF,
        },
      });
      return {
        success: true,
        duplicated: true,
        transaction,
        newBalanceGNF: balanceGNF,
      };
    }
    if (transaction.status !== 'pending') {
      throw new ApiError(
        'invalid_state',
        'Cette transaction a déjà été annulée',
        409,
      );
    }
    const result = await this.store.confirmTransaction(transaction.id);
    const balanceGNF =
      result.balanceGNF ?? (await this._walletBalance(transaction.userId));
    await this._audit({
      actor: 'Agrégateur de paiements',
      action,
      targetType: 'transaction',
      targetId: transaction.id,
      method: 'POST',
      path,
      statusCode: 200,
      details: {
        ...baseDetails,
        duplicated: false,
        kind: result.transaction.kind,
        amountGNF: result.transaction.amountGNF,
        status: result.transaction.status,
        newBalanceGNF: balanceGNF,
      },
    });
    return {
      success: true,
      duplicated: false,
      transaction: result.transaction,
      newBalanceGNF: balanceGNF,
    };
  }

  async cancelTransaction(
    transactionId,
    {
      kind,
      amountGnf,
      intentId = null,
      reference = null,
      providerRef = null,
      reason = null,
    } = {},
  ) {
    const transaction = await this.store.getTransaction(transactionId);
    this._validate(transaction, { kind, amountGnf });
    const trimmedReason = String(reason ?? '').trim().slice(0, 300) || null;
    const action = 'transaction.auto_cancel';
    const path = `/internal/payments/transactions/${encodeURIComponent(transaction.id)}/cancel`;
    const baseDetails = {
      intentId,
      reference,
      providerRef,
      reason: trimmedReason,
    };
    if (transaction.status === 'cancelled') {
      const balanceGNF = await this._walletBalance(transaction.userId);
      await this._audit({
        actor: 'Agrégateur de paiements',
        action,
        targetType: 'transaction',
        targetId: transaction.id,
        method: 'POST',
        path,
        statusCode: 200,
        details: {
          ...baseDetails,
          duplicated: true,
          kind: transaction.kind,
          amountGNF: transaction.amountGNF,
          status: transaction.status,
          newBalanceGNF: balanceGNF,
        },
      });
      return {
        success: true,
        duplicated: true,
        transaction,
        newBalanceGNF: balanceGNF,
      };
    }
    if (transaction.status !== 'pending') {
      throw new ApiError(
        'invalid_state',
        'Cette transaction a déjà été confirmée',
        409,
      );
    }
    const result = await this.store.cancelTransaction(transaction.id);
    const balanceGNF =
      result.balanceGNF ?? (await this._walletBalance(transaction.userId));
    await this._audit({
      actor: 'Agrégateur de paiements',
      action,
      targetType: 'transaction',
      targetId: transaction.id,
      method: 'POST',
      path,
      statusCode: 200,
      details: {
        ...baseDetails,
        duplicated: false,
        kind: result.transaction.kind,
        amountGNF: result.transaction.amountGNF,
        status: result.transaction.status,
        newBalanceGNF: balanceGNF,
      },
    });
    return {
      success: true,
      duplicated: false,
      transaction: result.transaction,
      newBalanceGNF: balanceGNF,
    };
  }
}

// ---------------------------------------------------------------------------
// Agrégateur
// ---------------------------------------------------------------------------

class PaymentAggregator {
  constructor({
    store,
    config = null,
    providers = null,
    backend = null,
    fetchImpl = globalThis.fetch,
    clock = () => new Date(),
    storage = null,
  } = {}) {
    if (!store) {
      throw new Error('store requis pour l’agrégateur de paiements');
    }
    this.store = store;
    this.config = config || loadAggregatorConfig();
    this._clock = clock;
    this._providers = {
      sandbox: new SandboxProvider(this.config),
      orange_money: new OrangeMoneyProvider(this.config, {
        fetchImpl,
        now: () => this.now().getTime(),
      }),
      mtn_momo: new MtnMomoProvider(this.config, {
        fetchImpl,
        now: () => this.now().getTime(),
      }),
      ...(providers || {}),
    };
    this.backend = backend || new LocalBackend(store);
    if (storage) this._storage = storage;
    else if (store.pool) this._storage = new PostgresPaymentStore(store.pool, { clock });
    else this._storage = new MemoryPaymentStore({ clock });

    this.tokenConfigured = true;
    this.schedulerRunning = false;
    this._lastReconcileStarted = null;
    this._timer = null;
    this._firstTickTimer = null;
    this._tickInProgress = false;
    this._disposed = false;
  }

  /** Raccourci de test / diagnostic : stockage des intentions. */
  get storage() {
    return this._storage;
  }

  // --- Horloge -------------------------------------------------------------

  now() {
    const value = this._clock();
    return value instanceof Date ? value : new Date(value);
  }

  iso(date) {
    return (date instanceof Date ? date : new Date(date)).toISOString();
  }

  _nowIso() {
    return this.iso(this.now());
  }

  // --- Fournisseurs --------------------------------------------------------

  activeProviderNames() {
    switch (this.config.provider) {
      case 'direct':
        return ['orange_money', 'mtn_momo'];
      case 'orange_money':
        return ['orange_money'];
      case 'mtn_momo':
        return ['mtn_momo'];
      case 'sandbox':
        return ['sandbox'];
      default:
        return [];
    }
  }

  _providerForIntent(intent) {
    return (intent && this._providers[intent.provider]) || null;
  }

  _normalizeOperator(raw) {
    const text = String(raw ?? '').trim().toLowerCase();
    if (!text) return '';
    if (text.includes('orange')) return 'orange_money';
    if (text.includes('mtn') || text.includes('momo')) return 'mtn_momo';
    return text.replace(/[\s-]+/g, '_').slice(0, 40);
  }

  _missingProviderMessage(names) {
    const parts = [];
    for (const name of names) {
      const provider = this._providers[name];
      const missing = Array.isArray(provider?.missingConfig) ? provider.missingConfig : [];
      if (missing.length) {
        const label = name === 'orange_money' ? 'Orange' : name === 'mtn_momo' ? 'MTN' : name;
        parts.push(`${label}: ${missing.join(', ')}`);
      }
    }
    return (
      'Passerelle de paiement non configurée : ' +
      (parts.length ? parts.join(' ; ') : names.join(', '))
    );
  }

  /**
   * Choisit l'opérateur d'une intention. En mode `direct`, route selon
   * l'opérateur demandé par le joueur (Orange Money / MTN MoMo) et le type
   * d'opération (le décaissement automatique n'existe qu'en Orange Money).
   */
  _selectProviderFor({ kind, rawOperator }) {
    const mode = this.config.provider;
    const normalized = this._normalizeOperator(rawOperator);

    if (mode === 'sandbox') {
      return {
        provider: this._providers.sandbox,
        operator: normalized || 'sandbox',
      };
    }
    if (mode === 'orange_money') {
      if (normalized && normalized !== 'orange_money') {
        throw new ApiError(
          'unsupported_operator',
          'Seul Orange Money est disponible pour le paiement automatique',
          400,
        );
      }
      return { provider: this._providers.orange_money, operator: 'orange_money' };
    }
    if (mode === 'mtn_momo') {
      if (normalized && normalized !== 'mtn_momo') {
        throw new ApiError(
          'unsupported_operator',
          'Seul MTN MoMo est disponible pour le paiement automatique',
          400,
        );
      }
      return { provider: this._providers.mtn_momo, operator: 'mtn_momo' };
    }
    if (mode === 'direct') {
      const orange = this._providers.orange_money;
      const mtn = this._providers.mtn_momo;
      if (kind === 'withdrawal') {
        if (normalized === 'mtn_momo') {
          return { provider: mtn, operator: 'mtn_momo' };
        }
        if (normalized && normalized !== 'orange_money') {
          throw new ApiError(
            'unsupported_operator',
            'Opérateur non pris en charge pour le décaissement automatique',
            400,
          );
        }
        if (normalized === 'orange_money' || orange?.isConfigured) {
          return { provider: orange, operator: 'orange_money' };
        }
        if (mtn?.isConfigured) {
          return { provider: mtn, operator: 'mtn_momo' };
        }
        throw new ApiError(
          'provider_not_configured',
          this._missingProviderMessage(['orange_money', 'mtn_momo']),
          503,
        );
      }
      // Dépôt
      if (normalized === 'orange_money' || normalized === 'mtn_momo') {
        return { provider: this._providers[normalized], operator: normalized };
      }
      if (normalized) {
        throw new ApiError(
          'unsupported_operator',
          `Opérateur non pris en charge par le paiement automatique : ${normalized}`,
          400,
        );
      }
      // Opérateur non précisé : possible seulement si un seul canal est prêt.
      const configured = [
        ['orange_money', orange],
        ['mtn_momo', mtn],
      ].filter(([, provider]) => provider?.isConfigured);
      if (configured.length === 1) {
        return { provider: configured[0][1], operator: configured[0][0] };
      }
      if (configured.length === 0) {
        throw new ApiError(
          'provider_not_configured',
          this._missingProviderMessage(['orange_money', 'mtn_momo']),
          503,
        );
      }
      throw new ApiError(
        'operator_required',
        'Opérateur requis pour le paiement automatique (Orange Money ou MTN MoMo)',
        400,
      );
    }
    throw new ApiError(
      'provider_not_configured',
      'Agrégateur de paiements non configuré : renseignez PAYMENTS_PROVIDER (direct, orange_money, mtn_momo ou sandbox)',
      503,
    );
  }

  _requireProviderReady(provider, { payout = false } = {}) {
    if (!provider) {
      throw new ApiError(
        'provider_not_configured',
        'Passerelle de paiement indisponible pour cet opérateur',
        503,
      );
    }
    if (!provider.isConfigured) {
      const missing = Array.isArray(provider.missingConfig)
        ? [...provider.missingConfig]
        : [];
      const message =
        provider.name === 'sandbox'
          ? 'Mode sandbox désactivé : définir PAYMENTS_ALLOW_SANDBOX=1 uniquement pour un test (aucun argent réel), ou configurer orange_money / mtn_momo / direct avec les identifiants requis.'
          : `Passerelle de paiement non configurée (${provider.name}) : ` +
            missing.join(', ');
      const error = new ApiError('provider_not_configured', message, 503);
      error.missing = missing;
      throw error;
    }
    if (payout && !provider.payoutConfigured) {
      const missing = Array.isArray(provider.payoutMissing)
        ? [...provider.payoutMissing]
        : [];
      let message;
      if (provider.name === 'orange_money') {
        message =
          'Décaissement automatique Orange Money non configuré (ORANGE_PAYOUT_URL manquant) : le retrait reste en validation manuelle.';
      } else if (provider.name === 'mtn_momo') {
        message =
          'Décaissement automatique MTN MoMo indisponible : le retrait reste en validation manuelle.';
      } else {
        message = `Décaissement automatique ${provider.name} non configuré : le retrait reste en validation manuelle.`;
      }
      const error = new ApiError('payout_not_configured', message, 503);
      error.missing = missing;
      throw error;
    }
  }

  // --- Sérialisation -------------------------------------------------------

  serializeEvent(row) {
    return {
      id: row.id,
      event: row.event_type,
      message: row.message ?? null,
      data: row.data || {},
      createdAt: row.created_at ?? null,
    };
  }

  serializeIntent(intent, { events = null } = {}) {
    const data = {
      id: intent.id,
      reference: intent.reference,
      kind: intent.kind,
      transactionId: intent.transaction_id,
      userId: intent.user_id,
      amountGNF: Math.trunc(Number(intent.amount_gnf || 0)),
      currency: intent.currency,
      phoneNumber: intent.phone_number ?? null,
      operator: intent.operator ?? null,
      provider: intent.provider,
      providerRef: intent.provider_ref ?? null,
      status: intent.status,
      failureCode: intent.failure_code ?? null,
      failureMessage: intent.failure_message ?? null,
      instructions: Array.isArray(intent.instructions) ? [...intent.instructions] : [],
      paymentUrl: intent.payment_url ?? null,
      callbackStatus: intent.callback_status || 'none',
      callbackAttempts: Math.trunc(Number(intent.callback_attempts || 0)),
      callbackLastError: intent.callback_last_error ?? null,
      callbackDeliveredAt: intent.callback_delivered_at ?? null,
      createdAt: intent.created_at ?? null,
      updatedAt: intent.updated_at ?? null,
      expiresAt: intent.expires_at ?? null,
      completedAt: intent.completed_at ?? null,
      metadata: intent.metadata || {},
    };
    if (events !== null) {
      data.events = events.map((row) => this.serializeEvent(row));
    }
    return data;
  }

  serializeRun(run) {
    return {
      id: run.id,
      startedAt: run.started_at ?? null,
      finishedAt: run.finished_at ?? null,
      checked: Math.trunc(Number(run.checked || 0)),
      updated: Math.trunc(Number(run.updated || 0)),
      manualReview: Math.trunc(Number(run.manual_review || 0)),
      errors: Math.trunc(Number(run.errors || 0)),
      details: Array.isArray(run.details) ? run.details : [],
    };
  }

  // --- Validation ----------------------------------------------------------

  _validateRequest(payload, { kind }) {
    if (!isPlainObject(payload)) {
      throw new ApiError('invalid_payload', 'Corps de requête invalide', 400);
    }
    const transactionId = String(payload.transactionId ?? '').trim();
    const userId = String(payload.userId ?? '').trim();
    if (!transactionId || transactionId.length > 128) {
      throw new ApiError(
        'invalid_payload',
        'transactionId manquant ou invalide',
        400,
      );
    }
    if (!userId || userId.length > 128) {
      throw new ApiError('invalid_payload', 'userId manquant ou invalide', 400);
    }
    const amount = parseAmount(payload.amountGNF);
    if (
      amount === null ||
      amount < this.config.minAmountGnf ||
      amount > this.config.maxAmountGnf
    ) {
      throw new ApiError('invalid_amount', 'Montant GNF invalide', 400);
    }
    const currency = String(payload.currency || 'GNF').trim().toUpperCase();
    if (!this.config.allowedCurrencies.includes(currency)) {
      throw new ApiError('invalid_currency', 'Devise non prise en charge', 400);
    }
    let phone;
    try {
      phone = normalizePhoneNumber(payload.phoneNumber);
    } catch (error) {
      throw new ApiError(
        'invalid_phone',
        error?.message || 'Numéro Mobile Money invalide',
        400,
      );
    }
    return {
      transaction_id: transactionId,
      user_id: userId,
      amount_gnf: amount,
      currency,
      phone_number: phone,
      return_url: String(payload.returnUrl ?? '').trim().slice(0, 500),
      cancel_url: String(payload.cancelUrl ?? '').trim().slice(0, 500),
      kind,
    };
  }

  async _existingForTransaction({ transactionId, kind, userId, amountGnf }) {
    const existing = await this._storage.getIntentByTransaction(transactionId);
    if (!existing) return null;
    if (
      existing.kind !== kind ||
      existing.user_id !== userId ||
      Number(existing.amount_gnf || 0) !== amountGnf
    ) {
      throw new ApiError(
        'intent_conflict',
        'Une intention de paiement différente existe déjà pour cette transaction',
        409,
      );
    }
    return existing;
  }

  async _newReference(kind) {
    const prefix = kind === 'deposit' ? 'WL-DEP-' : 'WL-WDR-';
    for (let attempt = 0; attempt < 5; attempt += 1) {
      const candidate = prefix + uuidHex().slice(0, 10).toUpperCase();
      if ((await this._storage.getIntentByReference(candidate)) === null) {
        return candidate;
      }
    }
    return prefix + uuidHex().toUpperCase();
  }

  // --- Création des intentions --------------------------------------------

  async createDeposit(payload) {
    const body = isPlainObject(payload) ? payload : {};
    const data = this._validateRequest(body, { kind: 'deposit' });
    const existing = await this._existingForTransaction({
      transactionId: data.transaction_id,
      kind: 'deposit',
      userId: data.user_id,
      amountGnf: data.amount_gnf,
    });
    if (existing) {
      return {
        success: true,
        duplicated: true,
        intent: this.serializeIntent(existing),
      };
    }
    const { provider, operator } = this._selectProviderFor({
      kind: 'deposit',
      rawOperator: body.operator,
    });
    this._requireProviderReady(provider, { payout: false });

    const now = this.now();
    const nowIso = this.iso(now);
    const expiresAt = new Date(
      now.getTime() + this.config.collectionTtlSeconds * 1000,
    );
    const reference = await this._newReference('deposit');
    const intentId = newId('pi');
    const { intent: created, inserted } = await this._storage.createIntent({
      id: intentId,
      reference,
      kind: 'deposit',
      transaction_id: data.transaction_id,
      user_id: data.user_id,
      amount_gnf: data.amount_gnf,
      currency: data.currency,
      phone_number: data.phone_number,
      operator,
      provider: provider.name,
      status: 'initiated',
      instructions: [],
      metadata: {
        returnUrl: data.return_url || null,
        cancelUrl: data.cancel_url || null,
      },
      callback_status: 'none',
      created_at: nowIso,
      updated_at: nowIso,
      expires_at: this.iso(expiresAt),
    });
    if (!inserted) {
      const raced = await this._existingForTransaction({
        transactionId: data.transaction_id,
        kind: 'deposit',
        userId: data.user_id,
        amountGnf: data.amount_gnf,
      });
      return {
        success: true,
        duplicated: true,
        intent: this.serializeIntent(raced || created),
      };
    }
    await this._storage.addEvent(
      created.id,
      'created',
      'Intention de dépôt créée',
      { reference, amountGNF: data.amount_gnf },
    );

    let notifUrl;
    if (provider.name === 'orange_money') notifUrl = this.config.orangeNotifUrl;
    else if (provider.name === 'mtn_momo') notifUrl = this.config.mtnMomoCallbackUrl;
    else notifUrl = `${this.config.publicUrl}/webhooks/sandbox`;

    const request = {
      reference,
      amount_gnf: data.amount_gnf,
      currency: data.currency,
      phone_number: data.phone_number,
      user_id: data.user_id,
      transaction_id: data.transaction_id,
      return_url: data.return_url,
      cancel_url: data.cancel_url,
      notif_url: notifUrl,
      metadata: { operator },
    };
    let result;
    try {
      result = await provider.requestCollection(request);
    } catch (error) {
      if (error instanceof ProviderError || error?.name === 'ProviderError') {
        const failureMessage = truncate(error.message, 300);
        const failedAt = this._nowIso();
        await this._storage.updateIntent(created.id, {
          status: 'failed',
          failure_code: error.code,
          failure_message: failureMessage,
          completed_at: failedAt,
          updated_at: failedAt,
        });
        await this._storage.addEvent(created.id, 'provider_error', failureMessage, {
          code: error.code,
          retryable: error.retryable,
          uncertain: error.uncertain,
        });
        return {
          success: true,
          duplicated: false,
          intent: this.serializeIntent(await this._storage.getIntent(created.id)),
        };
      }
      throw error;
    }
    const intent = await this._applyProviderResult(created, result, {
      kind: 'deposit',
    });
    return {
      success: true,
      duplicated: false,
      intent: this.serializeIntent(intent),
    };
  }

  async createWithdrawal(payload) {
    const body = isPlainObject(payload) ? payload : {};
    const data = this._validateRequest(body, { kind: 'withdrawal' });
    const existing = await this._existingForTransaction({
      transactionId: data.transaction_id,
      kind: 'withdrawal',
      userId: data.user_id,
      amountGnf: data.amount_gnf,
    });
    if (existing) {
      return {
        success: true,
        duplicated: true,
        intent: this.serializeIntent(existing),
      };
    }
    const { provider, operator } = this._selectProviderFor({
      kind: 'withdrawal',
      rawOperator: body.operator,
    });
    this._requireProviderReady(provider, { payout: true });

    const now = this.now();
    const nowIso = this.iso(now);
    const reference = await this._newReference('withdrawal');
    const intentId = newId('pi');
    const { intent: created, inserted } = await this._storage.createIntent({
      id: intentId,
      reference,
      kind: 'withdrawal',
      transaction_id: data.transaction_id,
      user_id: data.user_id,
      amount_gnf: data.amount_gnf,
      currency: data.currency,
      phone_number: data.phone_number,
      operator,
      provider: provider.name,
      status: 'initiated',
      instructions: [],
      metadata: {},
      callback_status: 'none',
      created_at: nowIso,
      updated_at: nowIso,
      expires_at: null,
    });
    if (!inserted) {
      const raced = await this._existingForTransaction({
        transactionId: data.transaction_id,
        kind: 'withdrawal',
        userId: data.user_id,
        amountGnf: data.amount_gnf,
      });
      return {
        success: true,
        duplicated: true,
        intent: this.serializeIntent(raced || created),
      };
    }
    await this._storage.addEvent(
      created.id,
      'created',
      'Intention de retrait créée',
      { reference, amountGNF: data.amount_gnf },
    );

    const request = {
      reference,
      amount_gnf: data.amount_gnf,
      currency: data.currency,
      phone_number: data.phone_number,
      user_id: data.user_id,
      transaction_id: data.transaction_id,
      metadata: { operator },
    };
    let result;
    try {
      result = await provider.requestPayout(request);
    } catch (error) {
      if (error instanceof ProviderError || error?.name === 'ProviderError') {
        const failureMessage = truncate(error.message, 300);
        if (error.retryable || error.uncertain) {
          const intent = await this._markManualReview(created, failureMessage, {
            code: error.code,
            event: 'provider_uncertain',
          });
          return {
            success: true,
            duplicated: false,
            intent: this.serializeIntent(intent),
          };
        }
        const intent = await this._failWithdrawal(created, {
          failureCode: error.code,
          failureMessage,
          event: 'provider_failed',
        });
        return {
          success: true,
          duplicated: false,
          intent: this.serializeIntent(intent),
        };
      }
      throw error;
    }
    const intent = await this._applyProviderResult(created, result, {
      kind: 'withdrawal',
    });
    return {
      success: true,
      duplicated: false,
      intent: this.serializeIntent(intent),
    };
  }

  async _applyProviderResult(intent, result, { kind }) {
    const safeResult = result || {};
    const nowIso = this._nowIso();
    const mergedMetadata = {
      ...(intent.metadata || {}),
      ...(isPlainObject(safeResult.metadata) ? safeResult.metadata : {}),
    };
    const instructions =
      Array.isArray(safeResult.instructions) && safeResult.instructions.length
        ? [...safeResult.instructions]
        : Array.isArray(intent.instructions)
          ? [...intent.instructions]
          : [];
    const baseUpdates = {
      provider_ref: safeResult.providerRef || intent.provider_ref || null,
      provider_token: safeResult.providerToken || intent.provider_token || null,
      payment_url: safeResult.paymentUrl || intent.payment_url || null,
      instructions,
      metadata: mergedMetadata,
      updated_at: nowIso,
    };
    if (safeResult.status === 'succeeded') {
      intent =
        (await this._storage.updateIntent(intent.id, baseUpdates)) || intent;
      return this._succeed(intent, { event: 'provider_succeeded' });
    }
    if (safeResult.status === 'failed') {
      if (kind === 'withdrawal') {
        intent =
          (await this._storage.updateIntent(intent.id, baseUpdates)) || intent;
        return this._failWithdrawal(intent, {
          failureCode: safeResult.failureCode || 'provider_failed',
          failureMessage:
            safeResult.failureMessage || 'Retrait refusé par l’opérateur',
          event: 'provider_failed',
        });
      }
      await this._storage.updateIntent(intent.id, {
        status: 'failed',
        failure_code: safeResult.failureCode || 'provider_failed',
        failure_message:
          safeResult.failureMessage || 'Paiement refusé par l’opérateur',
        completed_at: nowIso,
        ...baseUpdates,
      });
      await this._storage.addEvent(
        intent.id,
        'provider_failed',
        safeResult.failureMessage || 'Paiement refusé par l’opérateur',
        { code: safeResult.failureCode ?? null },
      );
      return this._storage.getIntent(intent.id);
    }
    if (safeResult.status === 'manual_review') {
      intent =
        (await this._storage.updateIntent(intent.id, baseUpdates)) || intent;
      return this._markManualReview(
        intent,
        safeResult.failureMessage || 'Vérification manuelle requise',
        {
          code: safeResult.failureCode || 'provider_manual_review',
          event: 'provider_manual_review',
        },
      );
    }
    const status = safeResult.status === 'processing' ? 'processing' : 'pending';
    await this._storage.updateIntent(intent.id, { status, ...baseUpdates });
    await this._storage.addEvent(
      intent.id,
      kind === 'deposit' ? 'provider_created' : 'provider_payout_created',
      kind === 'deposit'
        ? 'Paiement en attente de l’opérateur'
        : 'Décaissement transmis à l’opérateur',
      { providerRef: safeResult.providerRef ?? null, status },
    );
    return this._storage.getIntent(intent.id);
  }

  // --- Transitions ---------------------------------------------------------

  async _succeed(intent, { event, message = null } = {}) {
    const nowIso = this._nowIso();
    const updated = await this._storage.updateIntent(intent.id, {
      status: 'succeeded',
      failure_code: null,
      failure_message: null,
      completed_at: nowIso,
      callback_status: 'pending',
      callback_attempts: 0,
      callback_next_attempt_at: nowIso,
      callback_last_error: null,
      updated_at: nowIso,
    });
    await this._storage.addEvent(
      intent.id,
      event || 'provider_succeeded',
      message || 'Paiement validé par l’opérateur',
      { status: 'succeeded' },
    );
    await this._deliverCallback(intent.id);
    return (
      (await this._storage.getIntent(intent.id)) || updated || intent
    );
  }

  async _failWithdrawal(
    intent,
    { failureCode, failureMessage, event } = {},
  ) {
    const nowIso = this._nowIso();
    const message = truncate(failureMessage, 300);
    const updated = await this._storage.updateIntent(intent.id, {
      status: 'failed',
      failure_code: failureCode,
      failure_message: message,
      completed_at: nowIso,
      callback_status: 'pending',
      callback_attempts: 0,
      callback_next_attempt_at: nowIso,
      callback_last_error: null,
      updated_at: nowIso,
    });
    await this._storage.addEvent(
      intent.id,
      event || 'provider_failed',
      message,
      { code: failureCode, callback: 'cancel' },
    );
    await this._deliverCallback(intent.id);
    return (
      (await this._storage.getIntent(intent.id)) || updated || intent
    );
  }

  async _failOrExpireDeposit(
    intent,
    { status, failureCode, failureMessage, event } = {},
  ) {
    const nowIso = this._nowIso();
    const message = truncate(failureMessage, 300);
    const updated = await this._storage.updateIntent(intent.id, {
      status,
      failure_code: failureCode,
      failure_message: message,
      completed_at: nowIso,
      callback_status: 'none',
      callback_next_attempt_at: null,
      updated_at: nowIso,
    });
    await this._storage.addEvent(
      intent.id,
      event || 'failed',
      message,
      { code: failureCode, status },
    );
    return (
      (await this._storage.getIntent(intent.id)) || updated || intent
    );
  }

  async _markManualReview(
    intent,
    message,
    { code, event = 'manual_review' } = {},
  ) {
    const nowIso = this._nowIso();
    const shortMessage = truncate(message, 300);
    const metadata = { ...(intent.metadata || {}) };
    metadata.manualReview = { code, message: shortMessage, at: nowIso };
    const updates = {
      status: 'manual_review',
      failure_code: code,
      failure_message: shortMessage,
      metadata,
      updated_at: nowIso,
    };
    if (intent.callback_status === 'pending') {
      updates.callback_status = 'none';
      updates.callback_next_attempt_at = null;
    }
    const updated = await this._storage.updateIntent(intent.id, updates);
    await this._storage.addEvent(intent.id, event, shortMessage, { code });
    return (
      (await this._storage.getIntent(intent.id)) || updated || intent
    );
  }

  // --- Webhooks et événements opérateur ------------------------------------

  async handleWebhook(providerName, rawBody, headers = {}) {
    const raw = Buffer.isBuffer(rawBody)
      ? rawBody
      : rawBody === undefined || rawBody === null
        ? Buffer.alloc(0)
        : Buffer.from(String(rawBody), 'utf8');
    const requested = String(providerName ?? '').trim().toLowerCase();
    const canonical = WEBHOOK_ALIASES[requested] || requested;
    const active = this.activeProviderNames();
    if (!active.includes(canonical)) {
      throw new ApiError('unknown_provider', 'Fournisseur de paiement inactif', 404);
    }
    const provider = this._providers[canonical];
    if (!provider) {
      throw new ApiError('unknown_provider', 'Fournisseur de paiement inactif', 404);
    }

    // Vérification de signature :
    //   - Orange / sandbox : HMAC obligatoire (`webhookMode = 'signature'`) ;
    //   - MTN : webhooks non signés par l'opérateur → acceptés sans signature
    //     mais jamais crus (status lookup ci-dessous) ; si un en-tête de
    //     signature est présent, il doit être valide.
    const statusLookupMode = provider.webhookMode === 'status_lookup';
    let signatureValid = false;
    let signatureRejected = false;
    if (statusLookupMode) {
      const lowered = lowercaseHeaders(headers);
      const candidateHeaders = [
        provider.signatureHeader,
        this.config.mtnMomoSignatureHeader,
        'X-MTN-Signature',
      ]
        .filter(Boolean)
        .map((name) => String(name).toLowerCase());
      const headerPresent = candidateHeaders.some((name) => {
        const value = lowered[name];
        return value !== undefined && String(value).trim() !== '';
      });
      if (headerPresent) {
        const ok =
          typeof provider.verifyWebhook === 'function' &&
          provider.verifyWebhook(raw, headers);
        if (!ok) signatureRejected = true;
        else signatureValid = true;
      }
    } else {
      signatureValid =
        typeof provider.verifyWebhook === 'function' &&
        provider.verifyWebhook(raw, headers);
      if (!signatureValid) signatureRejected = true;
    }

    if (signatureRejected) {
      const digest = sha256Hex(raw.length ? raw : Buffer.alloc(0));
      let payload = {};
      try {
        const parsed = raw.length ? JSON.parse(raw.toString('utf8')) : {};
        if (isPlainObject(parsed)) payload = parsed;
      } catch {
        payload = {};
      }
      await this._storage.recordWebhook(canonical, `invalid:${digest}`, payload, {
        signatureValid: false,
        result: 'invalid_signature',
      });
      throw new ApiError('invalid_signature', 'Signature de webhook invalide', 401);
    }

    let payload;
    try {
      payload = raw.length ? JSON.parse(raw.toString('utf8')) : null;
    } catch {
      throw new ApiError(
        'invalid_webhook',
        'Corps de webhook JSON invalide',
        400,
      );
    }
    if (!isPlainObject(payload)) {
      throw new ApiError('invalid_webhook', 'Corps de webhook invalide', 400);
    }

    let event;
    try {
      if (typeof provider.parseWebhookWithHeaders === 'function') {
        event = await provider.parseWebhookWithHeaders(payload, raw, headers);
      } else {
        event = await provider.parseWebhook(payload, raw, headers);
      }
    } catch (error) {
      if (error instanceof ProviderError || error?.name === 'ProviderError') {
        throw new ApiError(
          error.code || 'invalid_webhook',
          error.message || 'Corps de webhook invalide',
          400,
        );
      }
      throw error;
    }
    if (!isPlainObject(event)) {
      throw new ApiError('invalid_webhook', 'Corps de webhook invalide', 400);
    }
    const eventKey =
      String(event.eventKey || '').trim() ||
      `sha256:${sha256Hex(raw).slice(0, 32)}`;

    const inserted = await this._storage.recordWebhook(canonical, eventKey, payload, {
      signatureValid,
      result: 'received',
    });
    if (!inserted) {
      const existing = await this._storage.getWebhook(canonical, eventKey);
      // MTN : un webhook dont la consultation de statut a échoué peut être
      // rejoué par l'opérateur pour retenter la vérification officielle.
      const retryableLookup =
        statusLookupMode && existing && existing.result === 'lookup_failed';
      if (!retryableLookup) {
        const existingIntent = await this._storage.getIntentByReference(
          event.reference || '',
        );
        return {
          success: true,
          duplicate: true,
          result: 'duplicate',
          intent: existingIntent ? this.serializeIntent(existingIntent) : null,
        };
      }
    }

    const intent = await this._storage.getIntentByReference(event.reference || '');
    if (!intent) {
      await this._storage.updateWebhook(canonical, eventKey, {
        result: 'unknown_intent',
      });
      return { success: true, duplicate: false, result: 'unknown_intent' };
    }
    await this._storage.updateWebhook(canonical, eventKey, {
      result: 'processing',
      intentId: intent.id,
    });
    if (intent.provider !== canonical) {
      await this._storage.updateWebhook(canonical, eventKey, {
        result: 'provider_mismatch',
        intentId: intent.id,
      });
      return { success: true, duplicate: false, result: 'provider_mismatch' };
    }

    if (statusLookupMode) {
      // Webhook MTN non signé : on ne fait jamais confiance à son contenu.
      // On interroge l'API officielle MTN (montant + devise vérifiés) et seul
      // un statut SUCCESSFUL confirmé par cette API peut créditer.
      let remote;
      try {
        remote = await provider.getStatus(intent);
      } catch (error) {
        if (error instanceof ProviderError || error?.name === 'ProviderError') {
          const message = truncate(error.message, 300);
          await this._storage.updateWebhook(canonical, eventKey, {
            result: 'lookup_failed',
            intentId: intent.id,
          });
          await this._storage.addEvent(intent.id, 'webhook_lookup_failed', message, {
            source: 'webhook_lookup',
            code: error.code ?? 'provider_error',
          });
          return {
            success: true,
            duplicate: false,
            result: 'lookup_failed',
            intent: this.serializeIntent(intent),
          };
        }
        throw error;
      }
      if (!remote || remote.status === 'unknown') {
        const rawStatus = remote?.rawStatus || 'inconnu';
        await this._storage.updateWebhook(canonical, eventKey, {
          result: 'lookup_pending',
          intentId: intent.id,
        });
        await this._storage.addEvent(
          intent.id,
          'webhook_lookup_pending',
          `Statut opérateur non confirmé : ${rawStatus}`,
          { source: 'webhook_lookup', rawStatus },
        );
        return {
          success: true,
          duplicate: false,
          result: 'lookup_pending',
          intent: this.serializeIntent(
            (await this._storage.getIntent(intent.id)) || intent,
          ),
        };
      }
      const lookupEvent = this._eventFromStatus(intent, remote);
      const outcome = await this._applyEvent(intent, lookupEvent, {
        source: 'webhook_lookup',
      });
      await this._storage.updateWebhook(canonical, eventKey, {
        result: String(outcome.result || 'processed'),
        intentId: intent.id,
      });
      return {
        success: true,
        duplicate: false,
        result: outcome.result,
        intent: this.serializeIntent(outcome.intent),
      };
    }

    const outcome = await this._applyEvent(intent, event, { source: 'webhook' });
    await this._storage.updateWebhook(canonical, eventKey, {
      result: String(outcome.result || 'processed'),
      intentId: intent.id,
    });
    return {
      success: true,
      duplicate: false,
      result: outcome.result,
      intent: this.serializeIntent(outcome.intent),
    };
  }

  _eventFromStatus(intent, status) {
    return {
      reference: intent.reference,
      status: status.status,
      providerRef: status.providerRef || intent.provider_ref || null,
      amountGnf: status.amountGnf ?? null,
      currency: status.currency ?? null,
      rawStatus: status.rawStatus ?? null,
      eventKey: `reconcile:${uuidHex()}`,
      message: status.message ?? null,
      metadata: {},
    };
  }

  async _applyEvent(intent, event, { source } = {}) {
    const provider = this._providerForIntent(intent);
    if (provider && typeof provider.alignEventAmount === 'function') {
      event = provider.alignEventAmount(intent, event) || event;
    }
    const currentStatus = String(intent.status || 'initiated');
    const kind = String(intent.kind || 'deposit');
    const strictProof = Boolean(
      provider &&
        (provider.strictStatusVerification || provider.webhookMode === 'status_lookup'),
    );
    const successNeedsProof = strictProof && event.status === 'succeeded';
    const amountMissing =
      event.amountGnf === null || event.amountGnf === undefined;
    const currencyMissing = !event.currency;
    const proofMissing =
      successNeedsProof && (amountMissing || currencyMissing);
    const amountOk =
      !proofMissing &&
      (amountMissing || Number(event.amountGnf) === Number(intent.amount_gnf || 0));
    const currencyOk =
      currencyMissing ||
      String(event.currency).toUpperCase() ===
        String(intent.currency || 'GNF').toUpperCase();
    if (!amountOk || !currencyOk) {
      const message = proofMissing
        ? `Montant/devise non confirmés par l’opérateur (attendu ${intent.amount_gnf} ${intent.currency})`
        : `Montant/devise du webhook incohérent (attendu ${intent.amount_gnf} ${intent.currency}, reçu ${event.amountGnf ?? 'aucun'} ${event.currency ?? 'aucune'})`;
      if (FINAL_STATUSES.includes(currentStatus)) {
        await this._storage.addEvent(
          intent.id,
          'suspicious_event_ignored',
          message,
          { source, status: currentStatus },
        );
        return { intent, result: 'amount_mismatch_ignored' };
      }
      const refreshed = await this._markManualReview(intent, message, {
        code: 'amount_mismatch',
        event: 'amount_mismatch',
      });
      return { intent: refreshed, result: 'manual_review_amount_mismatch' };
    }

    if (event.status === 'unknown') {
      if (FINAL_STATUSES.includes(currentStatus)) {
        await this._storage.addEvent(
          intent.id,
          'unknown_event_ignored',
          'Statut opérateur non reconnu',
          { source, rawStatus: event.rawStatus ?? null, status: currentStatus },
        );
        return { intent, result: 'unknown_status_ignored' };
      }
      const refreshed = await this._markManualReview(
        intent,
        `Statut opérateur non reconnu : ${event.rawStatus || 'inconnu'}`,
        { code: 'unknown_status', event: 'unknown_status' },
      );
      return { intent: refreshed, result: 'manual_review_unknown_status' };
    }

    // Intentions déjà finales : doublons et cas tardifs.
    if (currentStatus === 'succeeded') {
      if (event.status === 'succeeded') {
        await this._storage.addEvent(
          intent.id,
          'duplicate_success',
          'Confirmation de succès déjà enregistrée',
          { source },
        );
        return { intent, result: 'ignored_already_succeeded' };
      }
      await this._storage.addEvent(
        intent.id,
        'late_event_ignored',
        `Événement ${event.status} ignoré après succès`,
        { source },
      );
      return { intent, result: 'ignored_after_success' };
    }

    if (currentStatus === 'failed' || currentStatus === 'expired') {
      if (event.status !== 'succeeded') {
        return { intent, result: 'ignored_final' };
      }
      if (kind === 'deposit') {
        await this._storage.addEvent(
          intent.id,
          'late_success',
          'Paiement confirmé par l’opérateur après expiration/échec',
          { source },
        );
        const refreshed = await this._succeed(intent, {
          event: 'late_success_recovered',
          message: 'Paiement reçu tardivement : crédit en cours',
        });
        if (refreshed.callback_status === 'failed') {
          const reviewed = await this._markManualReview(
            refreshed,
            'Paiement reçu après annulation du dépôt : à traiter manuellement',
            { code: 'late_success_conflict', event: 'late_success_conflict' },
          );
          return {
            intent: reviewed,
            result: 'manual_review_late_success_conflict',
          };
        }
        if (refreshed.callback_status === 'delivered') {
          return { intent: refreshed, result: 'late_success_recovered' };
        }
        return { intent: refreshed, result: 'late_success_queued' };
      }
      const reviewed = await this._markManualReview(
        intent,
        'Décaissement confirmé après échec/remboursement : vérifier le solde du joueur',
        { code: 'late_payout_success', event: 'late_payout_success' },
      );
      return { intent: reviewed, result: 'manual_review_late_payout' };
    }

    if (currentStatus === 'manual_review') {
      if (event.status === 'succeeded') {
        const refreshed = await this._succeed(intent, {
          event: 'manual_review_recovered',
          message: 'Paiement confirmé après revue',
        });
        if (refreshed.callback_status === 'failed') {
          const reviewed = await this._markManualReview(
            refreshed,
            'Conflit avec le backend lors de la récupération : vérifier manuellement',
            { code: 'callback_conflict', event: 'manual_review_conflict' },
          );
          return { intent: reviewed, result: 'manual_review_conflict' };
        }
        if (refreshed.callback_status === 'delivered') {
          return { intent: refreshed, result: 'recovered' };
        }
        return { intent: refreshed, result: 'recovery_queued' };
      }
      await this._storage.addEvent(
        intent.id,
        'event_in_manual_review',
        `Événement ${event.status} reçu en revue manuelle`,
        { source, rawStatus: event.rawStatus ?? null },
      );
      return { intent, result: 'manual_review' };
    }

    // États actifs : initiated / pending / processing.
    if (event.status === 'succeeded') {
      if (event.providerRef) {
        intent =
          (await this._storage.updateIntent(intent.id, {
            provider_ref: event.providerRef,
          })) || intent;
      }
      const refreshed = await this._succeed(intent, {
        event: 'provider_succeeded',
        message: 'Paiement validé par l’opérateur',
      });
      return { intent: refreshed, result: 'succeeded' };
    }

    if (event.status === 'failed' || event.status === 'expired') {
      if (kind === 'withdrawal') {
        if (event.providerRef) {
          intent =
            (await this._storage.updateIntent(intent.id, {
              provider_ref: event.providerRef,
              updated_at: this._nowIso(),
            })) || intent;
        }
        const refreshed = await this._failWithdrawal(intent, {
          failureCode: `provider_${event.status}`,
          failureMessage:
            event.message ||
            (event.status === 'expired'
              ? 'Délai de paiement opérateur dépassé'
              : 'Décaissement refusé par l’opérateur'),
          event: 'provider_failed',
        });
        return { intent: refreshed, result: 'withdrawal_failed' };
      }
      const refreshed = await this._failOrExpireDeposit(intent, {
        status: event.status,
        failureCode: `provider_${event.status}`,
        failureMessage:
          event.message ||
          (event.status === 'expired'
            ? 'Demande de paiement expirée'
            : 'Paiement refusé par l’opérateur'),
        event: event.status === 'failed' ? 'provider_failed' : 'expired',
      });
      return { intent: refreshed, result: `deposit_${event.status}` };
    }

    // pending / processing
    const newStatus = event.status === 'processing' ? 'processing' : 'pending';
    const updates = {
      status:
        currentStatus === 'initiated' || newStatus === 'processing'
          ? newStatus
          : currentStatus,
      updated_at: this._nowIso(),
    };
    if (event.providerRef && event.providerRef !== intent.provider_ref) {
      updates.provider_ref = event.providerRef;
    }
    await this._storage.updateIntent(intent.id, updates);
    if (currentStatus === 'initiated' || newStatus === 'processing') {
      await this._storage.addEvent(
        intent.id,
        'provider_update',
        `Statut opérateur : ${event.rawStatus || newStatus}`,
        { source, status: event.status },
      );
    }
    return {
      intent: (await this._storage.getIntent(intent.id)) || intent,
      result: 'pending',
    };
  }

  // --- Rappels vers le backend (confirmation / annulation locales) --------

  async _deliverCallback(intentId) {
    const intent = await this._storage.getIntent(intentId);
    if (!intent) return null;
    if (intent.callback_status !== 'pending') return intent;
    const kind = String(intent.kind);
    const status = String(intent.status);
    let action = null;
    if (status === 'succeeded') action = 'confirm';
    else if (kind === 'withdrawal' && (status === 'failed' || status === 'expired')) {
      action = 'cancel';
    }
    if (!action) {
      await this._storage.updateIntent(intentId, {
        callback_status: 'none',
        callback_next_attempt_at: null,
        updated_at: this._nowIso(),
      });
      return this._storage.getIntent(intentId);
    }

    const attempts = Math.trunc(Number(intent.callback_attempts || 0)) + 1;
    let response;
    try {
      if (action === 'confirm') {
        response = await this.backend.confirmTransaction(
          String(intent.transaction_id),
          {
            kind,
            amountGnf: Math.trunc(Number(intent.amount_gnf)),
            intentId: String(intent.id),
            reference: String(intent.reference),
            providerRef: intent.provider_ref ?? null,
          },
        );
      } else {
        response = await this.backend.cancelTransaction(
          String(intent.transaction_id),
          {
            kind,
            amountGnf: Math.trunc(Number(intent.amount_gnf)),
            intentId: String(intent.id),
            reference: String(intent.reference),
            reason:
              intent.failure_message ||
              intent.failure_code ||
              'Échec du décaissement',
            providerRef: intent.provider_ref ?? null,
          },
        );
      }
    } catch (error) {
      const httpStatus = error?.httpStatus ?? error?.status ?? null;
      const conflictCodes = [
        'invalid_state',
        'state_conflict',
        'amount_mismatch',
        'kind_mismatch',
      ];
      const isConflict =
        httpStatus === 409 || conflictCodes.includes(error?.code);
      if (isConflict) {
        let current = null;
        try {
          current = await this.backend.getTransaction(
            String(intent.transaction_id),
          );
        } catch {
          current = null;
        }
        if (current) {
          const desired = action === 'confirm' ? 'completed' : 'cancelled';
          const opposite = action === 'confirm' ? 'cancelled' : 'completed';
          if (current.status === desired) {
            const nowIso = this._nowIso();
            await this._storage.updateIntent(intentId, {
              callback_status: 'delivered',
              callback_attempts: attempts,
              callback_delivered_at: nowIso,
              callback_next_attempt_at: null,
              callback_last_error: null,
              updated_at: nowIso,
            });
            await this._storage.addEvent(
              intentId,
              'backend_synced',
              'Transaction déjà dans l’état attendu côté backend',
              { action, backendStatus: current.status },
            );
            return this._storage.getIntent(intentId);
          }
          if (current.status === opposite) {
            const nowIso = this._nowIso();
            const errorText = `backend_${current.status} (${error?.code || 'conflict'})`;
            await this._storage.updateIntent(intentId, {
              callback_status: 'failed',
              callback_attempts: attempts,
              callback_next_attempt_at: null,
              callback_last_error: truncate(errorText, 300),
              updated_at: nowIso,
            });
            await this._storage.addEvent(
              intentId,
              'callback_conflict',
              'Conflit entre l’agrégateur et le backend : vérification manuelle requise',
              {
                action,
                backendStatus: current.status,
                error: error?.message ?? null,
              },
            );
            return this._storage.getIntent(intentId);
          }
        }
      }
      const errorText = truncate(
        `${error?.code || 'backend_error'}: ${error?.message ?? 'erreur inconnue'}`,
        300,
      );
      const now = this.now();
      const nowIso = this.iso(now);
      if (attempts >= this.config.callbackMaxAttempts) {
        await this._storage.updateIntent(intentId, {
          callback_status: 'failed',
          callback_attempts: attempts,
          callback_next_attempt_at: null,
          callback_last_error: errorText,
          updated_at: nowIso,
        });
        await this._storage.addEvent(
          intentId,
          'callback_failed',
          'Échec définitif du rappel au backend',
          { attempts, error: errorText },
        );
      } else {
        const delay = Math.min(
          3600,
          this.config.callbackRetryBaseSeconds * 2 ** (attempts - 1),
        );
        const nextAt = this.iso(new Date(now.getTime() + delay * 1000));
        await this._storage.updateIntent(intentId, {
          callback_status: 'pending',
          callback_attempts: attempts,
          callback_next_attempt_at: nextAt,
          callback_last_error: errorText,
          updated_at: nowIso,
        });
        await this._storage.addEvent(
          intentId,
          'callback_retry',
          'Rappel backend échoué, nouvelle tentative planifiée',
          { attempts, nextAttemptAt: nextAt, error: errorText },
        );
      }
      return this._storage.getIntent(intentId);
    }

    const nowIso = this._nowIso();
    const backendStatus = isPlainObject(response?.transaction)
      ? response.transaction.status ?? null
      : null;
    await this._storage.updateIntent(intentId, {
      callback_status: 'delivered',
      callback_attempts: attempts,
      callback_delivered_at: nowIso,
      callback_next_attempt_at: null,
      callback_last_error: null,
      updated_at: nowIso,
    });
    await this._storage.addEvent(
      intentId,
      action === 'confirm' ? 'backend_confirmed' : 'backend_cancelled',
      action === 'confirm'
        ? 'Backend mis à jour'
        : 'Transaction annulée et fonds rendus',
      {
        action,
        backendStatus,
        duplicated: Boolean(response?.duplicated),
      },
    );
    return this._storage.getIntent(intentId);
  }

  async processDueCallbacks(limit = 50) {
    const due = await this._storage.dueCallbacks(this._nowIso(), limit);
    for (const intent of due) {
      try {
        await this._deliverCallback(String(intent.id));
      } catch (error) {
        await this._storage.addEvent(
          String(intent.id),
          'callback_retry',
          truncate(`Erreur inattendue du rappel : ${error?.message ?? error}`, 300),
        );
      }
    }
    return due.length;
  }

  async _resendCallback(intentId) {
    const intent = await this._storage.getIntent(String(intentId));
    if (!intent) {
      throw new ApiError(
        'intent_not_found',
        'Intention de paiement inconnue',
        404,
      );
    }
    const status = intent.status;
    const kind = intent.kind;
    const applicable =
      status === 'succeeded' ||
      (kind === 'withdrawal' && (status === 'failed' || status === 'expired'));
    if (!applicable) {
      throw new ApiError(
        'callback_not_applicable',
        'Aucun rappel backend n’est applicable pour ce statut',
        409,
      );
    }
    const nowIso = this._nowIso();
    await this._storage.updateIntent(intent.id, {
      callback_status: 'pending',
      callback_next_attempt_at: nowIso,
      updated_at: nowIso,
    });
    await this._storage.addEvent(
      intent.id,
      'callback_requested',
      'Rappel backend demandé par l’administration',
    );
    await this._deliverCallback(intent.id);
    return (await this._storage.getIntent(intent.id)) || intent;
  }

  // --- Rapprochement -------------------------------------------------------

  async _expireDepositIfNeeded(intent) {
    if (intent.kind !== 'deposit') return false;
    const expiresAt = parseIso(intent.expires_at);
    if (expiresAt === null || expiresAt.getTime() > this.now().getTime()) {
      return false;
    }
    await this._failOrExpireDeposit(intent, {
      status: 'expired',
      failureCode: 'expired',
      failureMessage: 'Délai de paiement dépassé : demande expirée',
      event: 'expired',
    });
    return true;
  }

  async _reconcileIntent(intentId, { manual = false } = {}) {
    const intent = await this._storage.getIntent(String(intentId));
    if (!intent) {
      throw new ApiError(
        'intent_not_found',
        'Intention de paiement inconnue',
        404,
      );
    }
    const status = String(intent.status);
    if (FINAL_STATUSES.includes(status)) return intent;
    if (status === 'manual_review' && manual) {
      await this._storage.addEvent(
        intent.id,
        'reconcile_requested',
        'Rapprochement manuel demandé en revue manuelle',
      );
    }
    const provider = this._providerForIntent(intent);
    let remote;
    try {
      if (!provider) {
        throw new ProviderError(
          `Fournisseur ${intent.provider} indisponible pour le rapprochement`,
          { code: 'provider_not_configured', retryable: false },
        );
      }
      remote = await provider.getStatus(intent);
    } catch (error) {
      if (error instanceof ProviderError || error?.name === 'ProviderError') {
        await this._storage.addEvent(
          intent.id,
          'reconcile_error',
          truncate(error.message, 300),
          { code: error.code },
        );
        if (manual) {
          throw new ApiError(
            error.code || 'provider_error',
            `Impossible d’interroger l’opérateur : ${error.message}`,
            502,
          );
        }
        throw error;
      }
      throw error;
    }
    if (['succeeded', 'failed', 'expired'].includes(remote.status)) {
      await this._storage.addEvent(
        intent.id,
        'reconcile_status',
        `Statut opérateur : ${remote.rawStatus || remote.status}`,
        { source: 'reconcile', status: remote.status },
      );
      const event = this._eventFromStatus(intent, remote);
      const outcome = await this._applyEvent(intent, event, {
        source: 'reconcile',
      });
      return outcome.intent;
    }
    if (remote.status === 'unknown') {
      if (manual) {
        return this._markManualReview(
          intent,
          `Statut opérateur non reconnu : ${remote.rawStatus || 'inconnu'}`,
          { code: 'unknown_status', event: 'unknown_status' },
        );
      }
      await this._expireDepositIfNeeded(intent);
      return (await this._storage.getIntent(intent.id)) || intent;
    }
    if (status === 'manual_review') {
      if (manual) {
        await this._storage.addEvent(
          intent.id,
          'reconcile_checked',
          'Rapprochement manuel : toujours en revue manuelle',
          { remoteStatus: remote.status, rawStatus: remote.rawStatus ?? null },
        );
      }
      return intent;
    }
    // pending / processing
    const updates = { updated_at: this._nowIso() };
    if (remote.providerRef && remote.providerRef !== intent.provider_ref) {
      updates.provider_ref = remote.providerRef;
    }
    if (remote.status === 'processing' && intent.status === 'initiated') {
      updates.status = 'processing';
    }
    const changedRef =
      Object.prototype.hasOwnProperty.call(updates, 'provider_ref') ||
      Object.prototype.hasOwnProperty.call(updates, 'status');
    if (changedRef) {
      await this._storage.updateIntent(intent.id, updates);
      await this._storage.addEvent(
        intent.id,
        'reconcile_update',
        'Statut opérateur actualisé',
        { status: remote.status, rawStatus: remote.rawStatus ?? null },
      );
      intent = (await this._storage.getIntent(intent.id)) || intent;
    }
    if (await this._expireDepositIfNeeded(intent)) {
      return (await this._storage.getIntent(intent.id)) || intent;
    }
    const createdAt = parseIso(intent.created_at);
    if (
      intent.kind === 'withdrawal' &&
      ACTIVE_STATUSES.includes(intent.status) &&
      createdAt !== null &&
      (this.now().getTime() - createdAt.getTime()) / 1000 >=
        this.config.payoutReviewAfterSeconds
    ) {
      await this._markManualReview(
        intent,
        'Aucune confirmation de l’opérateur après le délai prévu : vérification manuelle requise',
        { code: 'payout_unconfirmed', event: 'payout_unconfirmed' },
      );
      return (await this._storage.getIntent(intent.id)) || intent;
    }
    if (manual) {
      await this._storage.addEvent(
        intent.id,
        'reconcile_checked',
        'Rapprochement manuel : paiement toujours en attente chez l’opérateur',
        { remoteStatus: remote.status, rawStatus: remote.rawStatus ?? null },
      );
    }
    return (await this._storage.getIntent(intent.id)) || intent;
  }

  async runReconciliation({ trigger = 'scheduled' } = {}) {
    const runId = newId('rec');
    const now = this.now();
    const startedAt = this.iso(now);
    await this._storage.createReconciliationRun(runId, startedAt);
    const cutoff = this.iso(
      new Date(now.getTime() - this.config.reconcileMinAgeSeconds * 1000),
    );
    const candidates = [];
    const seen = new Set();
    for (const intent of await this._storage.pendingForReconcile(cutoff, 200)) {
      if (!seen.has(intent.id)) {
        seen.add(intent.id);
        candidates.push(intent);
      }
    }
    for (const intent of await this._storage.expiredDeposits(this.iso(now), 200)) {
      if (!seen.has(intent.id)) {
        seen.add(intent.id);
        candidates.push(intent);
      }
    }
    let checked = 0;
    let updated = 0;
    let manualReview = 0;
    let errors = 0;
    const details = [];
    for (const intent of candidates) {
      checked += 1;
      const before = intent.status;
      try {
        const after = await this._reconcileIntent(String(intent.id), {
          manual: false,
        });
        const afterStatus = after?.status;
        if (afterStatus !== before) {
          updated += 1;
          if (afterStatus === 'manual_review') manualReview += 1;
          if (details.length < 100) {
            details.push({
              intentId: intent.id,
              reference: intent.reference,
              from: before,
              to: afterStatus,
            });
          }
        }
      } catch (error) {
        errors += 1;
        if (details.length < 100) {
          details.push({
            intentId: intent.id,
            reference: intent.reference,
            from: before,
            error: truncate(error?.message ?? error, 200),
          });
        }
      }
    }
    const finishedAt = this.iso(this.now());
    await this._storage.finishReconciliationRun(runId, {
      finishedAt,
      checked,
      updated,
      manualReview,
      errors,
      details,
    });
    const runs = await this._storage.listReconciliationRuns(1);
    return (
      runs[0] || {
        id: runId,
        started_at: startedAt,
        finished_at: finishedAt,
        checked,
        updated,
        manual_review: manualReview,
        errors,
        details,
      }
    );
  }

  async schedulerTick() {
    await this.processDueCallbacks();
    const now = this.now();
    if (
      this._lastReconcileStarted === null ||
      (now.getTime() - this._lastReconcileStarted.getTime()) / 1000 >=
        this.config.reconcileIntervalSeconds
    ) {
      this._lastReconcileStarted = now;
      await this.runReconciliation({ trigger: 'scheduled' });
    }
  }

  async _safeTick() {
    if (this._tickInProgress || this._disposed) return;
    this._tickInProgress = true;
    try {
      await this.schedulerTick();
    } catch (error) {
      // Boucle de fond : on journalise sans jamais exposer de secret.
      console.error(
        '[payments] cycle de rappel/rapprochement en erreur :',
        error?.message ?? error,
      );
    } finally {
      this._tickInProgress = false;
    }
  }

  startScheduler() {
    if (this._timer || this.config.disableScheduler) return false;
    if (!(this.config.ready && this.config.providerReady)) return false;
    this.schedulerRunning = true;
    this._timer = setInterval(() => {
      this._safeTick();
    }, this.config.schedulerIntervalMs);
    if (typeof this._timer.unref === 'function') this._timer.unref();
    this._firstTickTimer = setTimeout(() => {
      this._safeTick();
    }, 0);
    if (typeof this._firstTickTimer.unref === 'function') {
      this._firstTickTimer.unref();
    }
    return true;
  }

  dispose() {
    this._disposed = true;
    if (this._timer) clearInterval(this._timer);
    if (this._firstTickTimer) clearTimeout(this._firstTickTimer);
    this._timer = null;
    this._firstTickTimer = null;
    this.schedulerRunning = false;
  }

  // --- Sandbox -------------------------------------------------------------

  async _simulateIntent(intentIdOrReference, outcome) {
    if (this.config.provider !== 'sandbox') {
      throw new ApiError(
        'sandbox_only',
        'Simulation disponible uniquement en mode sandbox',
        409,
      );
    }
    const normalized = String(outcome ?? '').trim().toLowerCase();
    if (!['success', 'failed'].includes(normalized)) {
      throw new ApiError(
        'invalid_outcome',
        'Issue simulée invalide (success ou failed)',
        400,
      );
    }
    let intent = await this._storage.getIntent(String(intentIdOrReference));
    if (!intent) {
      intent = await this._storage.getIntentByReference(
        String(intentIdOrReference),
      );
    }
    if (!intent) {
      throw new ApiError(
        'intent_not_found',
        'Intention de paiement inconnue',
        404,
      );
    }
    const eventKey = `sim:${intent.id}:${normalized}:${uuidHex().slice(0, 10)}`;
    const payload = {
      eventId: eventKey,
      order_id: intent.reference,
      status: normalized === 'success' ? 'SUCCESS' : 'FAILED',
      amount: intent.amount_gnf,
      currency: intent.currency,
      txnid: intent.provider_ref || `sandbox-${intent.reference}`,
      message: 'Simulation sandbox',
    };
    await this._storage.recordWebhook('sandbox', eventKey, payload, {
      signatureValid: true,
      result: 'simulated',
      intentId: intent.id,
    });
    const event = {
      reference: intent.reference,
      status: normalized === 'success' ? 'succeeded' : 'failed',
      providerRef: payload.txnid,
      amountGnf: Math.trunc(Number(intent.amount_gnf)),
      currency: intent.currency,
      rawStatus: payload.status,
      eventKey,
      message: 'Simulation sandbox',
      metadata: payload,
    };
    return this._applyEvent(intent, event, { source: 'sandbox' });
  }

  async simulateReference(reference, outcome) {
    const intent = await this._storage.getIntentByReference(String(reference));
    if (!intent) {
      throw new ApiError(
        'intent_not_found',
        'Intention de paiement inconnue',
        404,
      );
    }
    return this._simulateIntent(String(intent.id), outcome);
  }

  verifySandboxCheckout(reference, token) {
    if (this.config.provider !== 'sandbox') return false;
    const provider = this._providers.sandbox;
    return Boolean(
      provider &&
        typeof provider.verifyCheckoutToken === 'function' &&
        provider.verifyCheckoutToken(reference, token),
    );
  }

  async findIntentByReference(reference) {
    return this._storage.getIntentByReference(String(reference));
  }

  // --- Lectures et interface d'administration (identique au proxy) --------

  publicConfig() {
    return {
      ...this.config.publicSummary(),
      configErrors: this.config.validationErrors(),
      ready: this.config.ready && this.config.providerReady,
    };
  }

  async _floatSnapshot() {
    for (const name of this.activeProviderNames()) {
      const provider = this._providers[name];
      if (!provider || !provider.isConfigured) continue;
      try {
        const snapshot = await provider.getFloat();
        if (snapshot) {
          return {
            availableGNF:
              snapshot.availableGnf === undefined || snapshot.availableGnf === null
                ? null
                : Number(snapshot.availableGnf),
            currency: snapshot.currency || 'GNF',
            source: snapshot.source || name,
          };
        }
      } catch {
        // Le solde de flotte est indicatif : une erreur ne bloque pas /status.
      }
    }
    return null;
  }

  async status() {
    const counts = await this._storage.counts();
    const lastRun = await this._storage.lastReconciliationRun();
    const floatSnapshot = await this._floatSnapshot();
    const summary = this.config.publicSummary();
    const configErrors = this.config.validationErrors();
    const ready = configErrors.length === 0 && this.config.providerReady;
    const result = {
      success: true,
      service: 'winnerlife-payments',
      ready,
      configErrors,
      ...summary,
      schedulerRunning: this.schedulerRunning,
      counts,
      float: floatSnapshot,
      lastReconciliation: lastRun ? this.serializeRun(lastRun) : null,
    };
    if (typeof this.config.channelSummary === 'function') {
      result.channels = this.config.channelSummary();
    }
    return result;
  }

  async listIntents(query = {}) {
    const q = isPlainObject(query) ? query : {};
    const limit = boundedInt(q.limit, 100, { min: 1, max: 200 });
    const offset = boundedInt(q.offset, 0, { min: 0, max: 1_000_000 });
    const result = await this._storage.listIntents({
      kind: q.kind || null,
      status: q.status || null,
      callbackStatus: q.callbackStatus || null,
      limit,
      offset,
    });
    return {
      success: true,
      intents: result.intents.map((item) => this.serializeIntent(item)),
      total: result.total,
      limit: result.limit,
      offset: result.offset,
    };
  }

  async getIntentDetail(intentId) {
    const intent = await this._storage.getIntent(String(intentId));
    if (!intent) {
      throw new ApiError(
        'intent_not_found',
        'Intention de paiement inconnue',
        404,
      );
    }
    const events = await this._storage.listEvents(String(intentId), 100);
    return this.serializeIntent(intent, { events });
  }

  async getIntent(intentId) {
    return { success: true, intent: await this.getIntentDetail(intentId) };
  }

  async reconcileIntent(intentId) {
    await this._reconcileIntent(String(intentId), { manual: true });
    return { success: true, intent: await this.getIntentDetail(intentId) };
  }

  async resendCallback(intentId) {
    await this._resendCallback(String(intentId));
    return { success: true, intent: await this.getIntentDetail(intentId) };
  }

  async simulateIntent(intentId, outcome) {
    const outcomeResult = await this._simulateIntent(
      String(intentId ?? ''),
      outcome,
    );
    return {
      success: true,
      result: outcomeResult.result ?? null,
      intent: await this.getIntentDetail(String(outcomeResult.intent.id)),
    };
  }

  async reconcileAll() {
    const run = await this.runReconciliation({ trigger: 'manual' });
    return { success: true, run: this.serializeRun(run) };
  }

  async reconciliationRuns(query = {}) {
    const q = isPlainObject(query) ? query : {};
    const limit = boundedInt(q.limit, 20, { min: 1, max: 100 });
    const runs = await this._storage.listReconciliationRuns(limit);
    return { success: true, runs: runs.map((run) => this.serializeRun(run)) };
  }
}

function createPaymentAggregator(options = {}) {
  return new PaymentAggregator(options);
}

module.exports = {
  PaymentAggregator,
  LocalBackend,
  createPaymentAggregator,
  FINAL_STATUSES,
  ACTIVE_STATUSES,
};
