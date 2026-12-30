'use strict';

// Tests de l'orchestrateur de l'agrégateur de paiements interne :
//   - backend local (confirmation / annulation directes via le store) ;
//   - mode sandbox : dépôts, retraits, simulation, webhooks signés ;
//   - rappels backend (backoff, échecs définitifs, conflits) ;
//   - expiration, rapprochement, succès tardifs et façade d'administration.

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const { ApiError } = require('../src/errors');
const { MemoryStore } = require('../src/store');
const { hmacSha256Hex, sha256Hex } = require('../src/payments_provider_base');
const { loadAggregatorConfig } = require('../src/payments_aggregator_config');
const {
  PaymentAggregator,
  LocalBackend,
  createPaymentAggregator,
} = require('../src/payments_aggregator');

const T0 = Date.parse('2026-12-25T10:00:00.000Z');
const SANDBOX_WEBHOOK_SECRET = 'sandbox-whsec-test';

const SANDBOX_ENV = {
  PAYMENTS_PROVIDER: 'sandbox',
  PAYMENTS_ALLOW_SANDBOX: '1',
  PAYMENTS_PUBLIC_URL: 'https://backend.test',
  SANDBOX_WEBHOOK_SECRET,
  PAYMENTS_DISABLE_SCHEDULER: '1',
};

// ---------------------------------------------------------------------------
// Outils de test
// ---------------------------------------------------------------------------

function createClock(start = T0) {
  const state = { nowMs: start };
  const clock = () => new Date(state.nowMs);
  return {
    state,
    clock,
    advance(ms) {
      state.nowMs += ms;
    },
    iso(offsetMs = 0) {
      return new Date(state.nowMs + offsetMs).toISOString();
    },
  };
}

async function registerUser(store, phone = '622200001') {
  const { code } = await store.requestLoginCode(phone);
  return store.verifyLoginCode(phone, code);
}

async function fundWallet(store, userId, amountGNF = 100000) {
  const { transaction } = await store.createDeposit({
    userId,
    amountGNF,
    operator: 'Orange Money',
    phoneNumber: '622200001',
  });
  await store.confirmTransaction(transaction.id);
  return transaction;
}

async function setupSandbox({ env = {}, backend = null, providers = null } = {}) {
  const store = new MemoryStore({ seed: false });
  const user = await registerUser(store);
  const time = createClock(T0);
  const config = loadAggregatorConfig({ ...SANDBOX_ENV, ...env });
  const resolvedBackend = typeof backend === 'function' ? backend(store) : backend;
  const aggregator = new PaymentAggregator({
    store,
    config,
    clock: time.clock,
    ...(resolvedBackend ? { backend: resolvedBackend } : {}),
    ...(providers ? { providers } : {}),
  });
  return { store, user, time, config, aggregator };
}

async function openDeposit(
  aggregator,
  store,
  user,
  {
    amountGNF = 50000,
    operator = 'Orange Money',
    phoneNumber = '622200001',
    payload = {},
  } = {},
) {
  const { transaction } = await store.createDeposit({
    userId: user.userId,
    amountGNF,
    operator,
    phoneNumber,
  });
  const created = await aggregator.createDeposit({
    transactionId: transaction.id,
    userId: user.userId,
    amountGNF,
    currency: 'GNF',
    phoneNumber,
    operator,
    ...payload,
  });
  return { transaction, created, intent: created.intent };
}

async function openWithdrawal(
  aggregator,
  store,
  user,
  { amountGNF = 40000, phoneNumber = '622200001', operator = undefined } = {},
) {
  const { transaction } = await store.createWithdrawal({
    userId: user.userId,
    amountGNF,
    phoneNumber,
  });
  const created = await aggregator.createWithdrawal({
    transactionId: transaction.id,
    userId: user.userId,
    amountGNF,
    currency: 'GNF',
    phoneNumber,
    ...(operator === undefined ? {} : { operator }),
  });
  return { transaction, created, intent: created.intent };
}

function signedWebhook(payload, secret = SANDBOX_WEBHOOK_SECRET) {
  const raw = Buffer.from(JSON.stringify(payload), 'utf8');
  return { raw, headers: { 'X-Sandbox-Signature': hmacSha256Hex(secret, raw) } };
}

function tokenFromPaymentUrl(paymentUrl) {
  const url = new URL(paymentUrl);
  return url.searchParams.get('token');
}

function assertApiError(promise, code, httpStatus) {
  return assert.rejects(promise, (error) => {
    assert.ok(error instanceof ApiError, `ApiError attendue, reçu ${error?.name}`);
    assert.equal(error.code, code);
    if (httpStatus !== undefined) assert.equal(error.httpStatus, httpStatus);
    return true;
  });
}

function eventNames(intent) {
  return (intent.events || []).map((event) => event.event);
}

class FlakyBackend {
  constructor(store, failures = 0) {
    this.inner = new LocalBackend(store);
    this.failures = failures;
    this.calls = 0;
  }

  async _maybeFail() {
    this.calls += 1;
    if (this.calls <= this.failures) {
      throw new ApiError('backend_unavailable', 'panne backend', 503);
    }
  }

  async confirmTransaction(transactionId, options) {
    await this._maybeFail();
    return this.inner.confirmTransaction(transactionId, options);
  }

  async cancelTransaction(transactionId, options) {
    await this._maybeFail();
    return this.inner.cancelTransaction(transactionId, options);
  }

  async getTransaction(transactionId) {
    return this.inner.getTransaction(transactionId);
  }
}

// Backend strict : lève un conflit 409 lorsqu'on rejoue une opération déjà
// appliquée (comportement des routes HTTP internes du service Python).
class StrictBackend {
  constructor(store) {
    this.inner = new LocalBackend(store);
  }

  async getTransaction(transactionId) {
    return this.inner.getTransaction(transactionId);
  }

  async confirmTransaction(transactionId, options) {
    const tx = await this.inner.getTransaction(transactionId);
    if (tx.status === 'completed') {
      throw new ApiError('invalid_state', 'Opération déjà traitée', 409);
    }
    return this.inner.confirmTransaction(transactionId, options);
  }

  async cancelTransaction(transactionId, options) {
    const tx = await this.inner.getTransaction(transactionId);
    if (tx.status === 'cancelled') {
      throw new ApiError('invalid_state', 'Opération déjà traitée', 409);
    }
    return this.inner.cancelTransaction(transactionId, options);
  }
}

// ---------------------------------------------------------------------------
// Backend local
// ---------------------------------------------------------------------------

describe('agrégateur — backend local (confirmation / annulation)', () => {
  test('confirme un dépôt, crédite le portefeuille et journalise l’audit', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    const { transaction } = await store.createDeposit({
      userId: user.userId,
      amountGNF: 50000,
      operator: 'Orange Money',
      phoneNumber: '622200001',
    });
    const backend = new LocalBackend(store);
    const result = await backend.confirmTransaction(transaction.id, {
      kind: 'deposit',
      amountGnf: 50000,
      intentId: 'pi_1',
      reference: 'WL-DEP-1',
      providerRef: 'or-1',
    });
    assert.equal(result.success, true);
    assert.equal(result.duplicated, false);
    assert.equal(result.transaction.status, 'completed');
    assert.equal(result.newBalanceGNF, 50000);
    assert.equal(await store.getWallet(user.userId), 50000);

    const [audit] = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audit.actor, 'Agrégateur de paiements');
    assert.equal(audit.targetType, 'transaction');
    assert.equal(audit.targetId, transaction.id);
    assert.equal(audit.method, 'POST');
    assert.equal(
      audit.path,
      `/internal/payments/transactions/${transaction.id}/confirm`,
    );
    assert.equal(audit.statusCode, 200);
    assert.deepEqual(audit.details, {
      intentId: 'pi_1',
      reference: 'WL-DEP-1',
      providerRef: 'or-1',
      duplicated: false,
      kind: 'deposit',
      amountGNF: 50000,
      status: 'completed',
      newBalanceGNF: 50000,
    });

    // Doublon idempotent : aucun second crédit, audit marqué duplicated.
    const again = await backend.confirmTransaction(transaction.id, {
      kind: 'deposit',
      amountGnf: 50000,
      intentId: 'pi_1',
    });
    assert.equal(again.duplicated, true);
    assert.equal(again.newBalanceGNF, 50000);
    assert.equal(await store.getWallet(user.userId), 50000);
    const audits = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audits.length, 2);
    assert.equal(audits[0].details.duplicated, true);
    assert.equal(audits[0].details.newBalanceGNF, 50000);
  });

  test('refuse les conflits de type, de montant et d’état', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    const { transaction } = await store.createDeposit({
      userId: user.userId,
      amountGNF: 50000,
      operator: 'Orange Money',
      phoneNumber: '622200001',
    });
    const backend = new LocalBackend(store);

    await assertApiError(
      backend.confirmTransaction(transaction.id, { kind: 'withdrawal', amountGnf: 50000 }),
      'kind_mismatch',
      409,
    );
    await assertApiError(
      backend.confirmTransaction(transaction.id, { kind: 'deposit', amountGnf: 49999 }),
      'amount_mismatch',
      409,
    );
    await assertApiError(
      backend.cancelTransaction(transaction.id, { kind: 'withdrawal' }),
      'kind_mismatch',
      409,
    );
    await assertApiError(backend.getTransaction('tx_inconnu'), 'transaction_not_found', 404);

    // Annulée → toute confirmation ultérieure est un conflit d'état.
    await store.cancelTransaction(transaction.id);
    await assertApiError(
      backend.confirmTransaction(transaction.id, { kind: 'deposit', amountGnf: 50000 }),
      'invalid_state',
      409,
    );
    const cancelled = await backend.cancelTransaction(transaction.id, {
      kind: 'deposit',
      amountGnf: 50000,
    });
    assert.equal(cancelled.duplicated, true);
    assert.equal(cancelled.transaction.status, 'cancelled');
    assert.equal(await store.getWallet(user.userId), 0);
  });

  test('annule un retrait, rembourse les fonds retenus et trace le motif', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    await fundWallet(store, user.userId, 100000);
    const { transaction } = await store.createWithdrawal({
      userId: user.userId,
      amountGNF: 40000,
      phoneNumber: '622200001',
    });
    assert.equal(transaction.amountGNF, -40000);
    assert.equal(await store.getWallet(user.userId), 60000);

    const backend = new LocalBackend(store);
    const result = await backend.cancelTransaction(transaction.id, {
      kind: 'withdrawal',
      amountGnf: 40000,
      intentId: 'pi_w',
      reference: 'WL-WDR-1',
      providerRef: 'or-payout-1',
      reason: '  Échec opérateur  ',
    });
    assert.equal(result.success, true);
    assert.equal(result.duplicated, false);
    assert.equal(result.transaction.status, 'cancelled');
    assert.equal(result.newBalanceGNF, 100000);
    assert.equal(await store.getWallet(user.userId), 100000);

    const [audit] = await store.listAdminAudit({ action: 'transaction.auto_cancel' });
    assert.equal(audit.actor, 'Agrégateur de paiements');
    assert.equal(
      audit.path,
      `/internal/payments/transactions/${transaction.id}/cancel`,
    );
    assert.deepEqual(audit.details, {
      intentId: 'pi_w',
      reference: 'WL-WDR-1',
      providerRef: 'or-payout-1',
      reason: 'Échec opérateur',
      duplicated: false,
      kind: 'withdrawal',
      amountGNF: -40000,
      status: 'cancelled',
      newBalanceGNF: 100000,
    });

    // Un retrait annulé ne peut plus être confirmé ; un second cancel est idempotent.
    await assertApiError(
      backend.confirmTransaction(transaction.id, { kind: 'withdrawal', amountGnf: 40000 }),
      'invalid_state',
      409,
    );
    const again = await backend.cancelTransaction(transaction.id, {
      kind: 'withdrawal',
      amountGnf: 40000,
    });
    assert.equal(again.duplicated, true);
    assert.equal(again.newBalanceGNF, 100000);
    assert.equal(await store.getWallet(user.userId), 100000);
  });
});

// ---------------------------------------------------------------------------
// Sandbox : dépôts
// ---------------------------------------------------------------------------

describe('agrégateur — sandbox : dépôts', () => {
  test('crée une intention en attente avec lien de checkout signé et idempotence', async () => {
    const { store, user, aggregator } = await setupSandbox();
    const { transaction, created, intent } = await openDeposit(aggregator, store, user, {
      payload: { returnUrl: 'https://app.test/retour' },
    });

    assert.equal(created.success, true);
    assert.equal(created.duplicated, false);
    assert.match(intent.reference, /^WL-DEP-[0-9A-F]{10}$/);
    assert.equal(intent.kind, 'deposit');
    assert.equal(intent.transactionId, transaction.id);
    assert.equal(intent.userId, user.userId);
    assert.equal(intent.amountGNF, 50000);
    assert.equal(intent.currency, 'GNF');
    assert.equal(intent.phoneNumber, '+224622200001');
    assert.equal(intent.operator, 'orange_money');
    assert.equal(intent.provider, 'sandbox');
    assert.equal(intent.status, 'pending');
    assert.equal(intent.providerRef, `sandbox-${intent.reference}`);
    assert.equal(intent.callbackStatus, 'none');
    assert.equal(intent.callbackAttempts, 0);
    assert.equal(intent.failureCode, null);
    assert.equal(intent.createdAt, new Date(T0).toISOString());
    assert.equal(intent.updatedAt, new Date(T0).toISOString());
    assert.equal(intent.expiresAt, new Date(T0 + 1800 * 1000).toISOString());
    assert.equal(intent.instructions.length, 3);

    const checkout = new URL(intent.paymentUrl);
    assert.equal(checkout.origin, 'https://backend.test');
    assert.equal(checkout.pathname, `/sandbox/checkout/${intent.reference}`);
    const token = tokenFromPaymentUrl(intent.paymentUrl);
    assert.match(token, /^[0-9a-f]{40}$/);
    assert.equal(aggregator.verifySandboxCheckout(intent.reference, token), true);
    assert.equal(aggregator.verifySandboxCheckout(intent.reference, 'mauvais'), false);
    assert.equal(aggregator.verifySandboxCheckout('WL-DEP-AUTRE', token), false);

    assert.deepEqual(intent.metadata, {
      returnUrl: 'https://app.test/retour',
      cancelUrl: null,
      sandbox: true,
    });

    const detail = await aggregator.getIntent(intent.id);
    assert.equal(detail.success, true);
    assert.deepEqual(eventNames(detail.intent), ['provider_created', 'created']);
    assert.equal(detail.intent.events[1].message, 'Intention de dépôt créée');
    assert.deepEqual(detail.intent.events[1].data, {
      reference: intent.reference,
      amountGNF: 50000,
    });

    // Même transaction, même joueur, même montant → intention existante renvoyée.
    const duplicate = await aggregator.createDeposit({
      transactionId: transaction.id,
      userId: user.userId,
      amountGNF: 50000,
      currency: 'GNF',
      phoneNumber: '622200001',
      operator: 'Orange Money',
    });
    assert.equal(duplicate.duplicated, true);
    assert.equal(duplicate.intent.id, intent.id);
    assert.equal((await aggregator.listIntents()).total, 1);

    // Même transaction mais montant ou joueur différent → conflit.
    await assertApiError(
      aggregator.createDeposit({
        transactionId: transaction.id,
        userId: user.userId,
        amountGNF: 60000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'intent_conflict',
      409,
    );
    await assertApiError(
      aggregator.createDeposit({
        transactionId: transaction.id,
        userId: 'user_autre',
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'intent_conflict',
      409,
    );
  });

  test('valide montant, devise, téléphone et charge utile', async () => {
    const { user, aggregator } = await setupSandbox();
    const base = {
      transactionId: 'tx_val_1',
      userId: user.userId,
      amountGNF: 50000,
      currency: 'GNF',
      phoneNumber: '622200001',
    };

    await assertApiError(aggregator.createDeposit(null), 'invalid_payload', 400);
    await assertApiError(aggregator.createDeposit([]), 'invalid_payload', 400);
    await assertApiError(aggregator.createDeposit({}), 'invalid_payload', 400);
    await assertApiError(
      aggregator.createDeposit({ ...base, transactionId: '  ' }),
      'invalid_payload',
      400,
    );
    await assertApiError(
      aggregator.createDeposit({ ...base, userId: '' }),
      'invalid_payload',
      400,
    );
    for (const amountGNF of [0, -5, 12.5, '12.5', 'abc', 100_000_001]) {
      await assertApiError(
        aggregator.createDeposit({ ...base, amountGNF }),
        'invalid_amount',
        400,
      );
    }
    await assertApiError(
      aggregator.createDeposit({ ...base, currency: 'EUR' }),
      'invalid_currency',
      400,
    );
    await assertApiError(
      aggregator.createDeposit({ ...base, phoneNumber: '123' }),
      'invalid_phone',
      400,
    );
    await assertApiError(
      aggregator.createWithdrawal({ ...base, amountGNF: 0 }),
      'invalid_amount',
      400,
    );

    // Montant saisi avec espaces : accepté et normalisé.
    const accepted = await aggregator.createDeposit({
      ...base,
      amountGNF: '50 000',
      currency: 'gnf',
    });
    assert.equal(accepted.intent.amountGNF, 50000);
    assert.equal(accepted.intent.currency, 'GNF');
  });

  test('simulation sandbox : succès → crédit, audit et rappel livré (idempotent)', async () => {
    const { store, user, aggregator } = await setupSandbox();
    const { transaction, intent } = await openDeposit(aggregator, store, user);

    const simulated = await aggregator.simulateIntent(intent.id, 'success');
    assert.equal(simulated.success, true);
    assert.equal(simulated.result, 'succeeded');
    assert.equal(simulated.intent.status, 'succeeded');
    assert.equal(simulated.intent.failureCode, null);
    assert.equal(simulated.intent.failureMessage, null);
    assert.equal(simulated.intent.completedAt, new Date(T0).toISOString());
    assert.equal(simulated.intent.callbackStatus, 'delivered');
    assert.equal(simulated.intent.callbackAttempts, 1);
    assert.equal(simulated.intent.callbackDeliveredAt, new Date(T0).toISOString());
    assert.equal(simulated.intent.callbackLastError, null);
    assert.deepEqual(eventNames(simulated.intent), [
      'backend_confirmed',
      'provider_succeeded',
      'provider_created',
      'created',
    ]);
    assert.equal(simulated.intent.events[0].data.action, 'confirm');
    assert.equal(simulated.intent.events[0].data.backendStatus, 'completed');

    const tx = await store.getTransaction(transaction.id);
    assert.equal(tx.status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);

    const audits = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audits.length, 1);
    assert.equal(audits[0].actor, 'Agrégateur de paiements');
    assert.equal(audits[0].targetId, transaction.id);
    assert.equal(
      audits[0].path,
      `/internal/payments/transactions/${transaction.id}/confirm`,
    );
    assert.deepEqual(audits[0].details, {
      intentId: intent.id,
      reference: intent.reference,
      providerRef: intent.providerRef,
      duplicated: false,
      kind: 'deposit',
      amountGNF: 50000,
      status: 'completed',
      newBalanceGNF: 50000,
    });

    // Rejouer la simulation ne crédite jamais deux fois.
    const replay = await aggregator.simulateIntent(intent.id, 'success');
    assert.equal(replay.result, 'ignored_already_succeeded');
    assert.equal(replay.intent.status, 'succeeded');
    assert.equal(replay.intent.callbackAttempts, 1);
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal(
      (await store.listAdminAudit({ action: 'transaction.auto_confirm' })).length,
      1,
    );

    const lateFailure = await aggregator.simulateIntent(intent.id, 'failed');
    assert.equal(lateFailure.result, 'ignored_after_success');
    assert.equal(lateFailure.intent.status, 'succeeded');
    assert.equal(await store.getWallet(user.userId), 50000);
  });

  test('simulation sandbox : refus → dépôt en échec sans crédit ; entrées invalides', async () => {
    const { store, user, aggregator } = await setupSandbox();
    const { transaction, intent } = await openDeposit(aggregator, store, user);

    const failed = await aggregator.simulateIntent(intent.id, 'failed');
    assert.equal(failed.result, 'deposit_failed');
    assert.equal(failed.intent.status, 'failed');
    assert.equal(failed.intent.failureCode, 'provider_failed');
    assert.equal(failed.intent.failureMessage, 'Simulation sandbox');
    assert.equal(failed.intent.completedAt, new Date(T0).toISOString());
    assert.equal(failed.intent.callbackStatus, 'none');
    assert.equal(failed.intent.callbackAttempts, 0);
    assert.ok(eventNames(failed.intent).includes('provider_failed'));
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal((await store.getTransaction(transaction.id)).status, 'pending');

    await assertApiError(aggregator.simulateIntent('pi_inconnu', 'success'), 'intent_not_found', 404);
    await assertApiError(aggregator.simulateIntent(intent.id, 'peut_etre'), 'invalid_outcome', 400);
    await assertApiError(aggregator.simulateIntent(intent.id, ''), 'invalid_outcome', 400);

    // Simulation par référence (utilisée par la page checkout sandbox).
    const second = await openDeposit(aggregator, store, user, { amountGNF: 30000 });
    const byReference = await aggregator.simulateReference(second.intent.reference, 'success');
    assert.equal(byReference.result, 'succeeded');
    assert.equal(byReference.intent.status, 'succeeded');
    assert.equal(await store.getWallet(user.userId), 30000);
    await assertApiError(aggregator.simulateReference('WL-DEP-INCONNU', 'success'), 'intent_not_found', 404);
  });
});

// ---------------------------------------------------------------------------
// Sandbox : retraits
// ---------------------------------------------------------------------------

describe('agrégateur — sandbox : retraits', () => {
  test('retrait en traitement puis succès, ou échec avec remboursement et rappel', async () => {
    const { store, user, aggregator } = await setupSandbox();
    await fundWallet(store, user.userId, 100000);

    const first = await openWithdrawal(aggregator, store, user, { amountGNF: 40000 });
    assert.equal(first.created.duplicated, false);
    assert.equal(first.intent.kind, 'withdrawal');
    assert.match(first.intent.reference, /^WL-WDR-[0-9A-F]{10}$/);
    assert.equal(first.intent.status, 'processing');
    assert.equal(first.intent.provider, 'sandbox');
    assert.equal(first.intent.operator, 'sandbox');
    assert.equal(first.intent.providerRef, `sandbox-payout-${first.intent.reference}`);
    assert.equal(first.intent.instructions.length, 1);
    assert.equal(first.intent.expiresAt, null);
    assert.equal(await store.getWallet(user.userId), 60000);
    assert.equal((await store.getTransaction(first.transaction.id)).status, 'pending');

    const success = await aggregator.simulateIntent(first.intent.id, 'success');
    assert.equal(success.result, 'succeeded');
    assert.equal(success.intent.status, 'succeeded');
    assert.equal(success.intent.callbackStatus, 'delivered');
    assert.equal(success.intent.callbackAttempts, 1);
    assert.equal((await store.getTransaction(first.transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 60000);
    assert.deepEqual(eventNames(success.intent), [
      'backend_confirmed',
      'provider_succeeded',
      'provider_payout_created',
      'created',
    ]);

    // Second retrait : refusé par la simulation → annulation + remboursement.
    const second = await openWithdrawal(aggregator, store, user, { amountGNF: 30000 });
    assert.equal(await store.getWallet(user.userId), 30000);
    const failed = await aggregator.simulateIntent(second.intent.id, 'failed');
    assert.equal(failed.result, 'withdrawal_failed');
    assert.equal(failed.intent.status, 'failed');
    assert.equal(failed.intent.failureCode, 'provider_failed');
    assert.equal(failed.intent.failureMessage, 'Simulation sandbox');
    assert.equal(failed.intent.callbackStatus, 'delivered');
    assert.equal(failed.intent.callbackAttempts, 1);
    assert.equal((await store.getTransaction(second.transaction.id)).status, 'cancelled');
    assert.equal(await store.getWallet(user.userId), 60000);

    const cancels = await store.listAdminAudit({ action: 'transaction.auto_cancel' });
    assert.equal(cancels.length, 1);
    assert.equal(cancels[0].actor, 'Agrégateur de paiements');
    assert.deepEqual(cancels[0].details, {
      intentId: second.intent.id,
      reference: second.intent.reference,
      providerRef: second.intent.providerRef,
      reason: 'Simulation sandbox',
      duplicated: false,
      kind: 'withdrawal',
      amountGNF: -30000,
      status: 'cancelled',
      newBalanceGNF: 60000,
    });

    // Rejouer un échec sur une intention finale est ignoré.
    const replay = await aggregator.simulateIntent(second.intent.id, 'failed');
    assert.equal(replay.result, 'ignored_final');
    assert.equal(await store.getWallet(user.userId), 60000);

    // Renvoi du rappel d'annulation : idempotent, aucun double remboursement.
    const resent = await aggregator.resendCallback(second.intent.id);
    assert.equal(resent.success, true);
    assert.equal(resent.intent.callbackStatus, 'delivered');
    assert.equal(resent.intent.callbackAttempts, 2);
    assert.equal(resent.intent.events[0].event, 'backend_cancelled');
    assert.equal(resent.intent.events[0].data.action, 'cancel');
    assert.equal(resent.intent.events[0].data.duplicated, true);
    assert.equal(await store.getWallet(user.userId), 60000);
    const cancelsAfter = await store.listAdminAudit({ action: 'transaction.auto_cancel' });
    assert.equal(cancelsAfter.length, 2);
    assert.equal(cancelsAfter[0].details.duplicated, true);
    assert.equal(cancelsAfter[0].details.newBalanceGNF, 60000);

    // Retrait en échec puis « succès » tardif → revue manuelle (jamais de crédit).
    const third = await openWithdrawal(aggregator, store, user, { amountGNF: 10000 });
    await aggregator.simulateIntent(third.intent.id, 'failed');
    assert.equal(await store.getWallet(user.userId), 60000);
    const late = await aggregator.simulateIntent(third.intent.id, 'success');
    assert.equal(late.result, 'manual_review_late_payout');
    assert.equal(late.intent.status, 'manual_review');
    assert.equal(late.intent.failureCode, 'late_payout_success');
    assert.equal(await store.getWallet(user.userId), 60000);
  });

  test('retrait sandbox configuré en succès ou refus immédiats', async () => {
    const successSetup = await setupSandbox({ env: { SANDBOX_PAYOUT_OUTCOME: 'success' } });
    await fundWallet(successSetup.store, successSetup.user.userId, 100000);
    const paid = await openWithdrawal(successSetup.aggregator, successSetup.store, successSetup.user, {
      amountGNF: 25000,
    });
    assert.equal(paid.intent.status, 'succeeded');
    assert.equal(paid.intent.callbackStatus, 'delivered');
    assert.equal((await successSetup.store.getTransaction(paid.transaction.id)).status, 'completed');
    assert.equal(await successSetup.store.getWallet(successSetup.user.userId), 75000);
    const confirms = await successSetup.store.listAdminAudit({
      action: 'transaction.auto_confirm',
    });
    assert.equal(confirms.length, 1);
    assert.equal(confirms[0].details.kind, 'withdrawal');
    assert.equal(confirms[0].details.amountGNF, -25000);
    assert.equal(confirms[0].details.newBalanceGNF, 75000);

    const failedSetup = await setupSandbox({ env: { SANDBOX_PAYOUT_OUTCOME: 'failed' } });
    await fundWallet(failedSetup.store, failedSetup.user.userId, 100000);
    const refused = await openWithdrawal(failedSetup.aggregator, failedSetup.store, failedSetup.user, {
      amountGNF: 25000,
    });
    assert.equal(refused.intent.status, 'failed');
    assert.equal(refused.intent.failureCode, 'sandbox_failed');
    assert.equal(refused.intent.failureMessage, 'Retrait sandbox refusé (simulation).');
    assert.equal(refused.intent.callbackStatus, 'delivered');
    assert.equal(
      (await failedSetup.store.getTransaction(refused.transaction.id)).status,
      'cancelled',
    );
    assert.equal(await failedSetup.store.getWallet(failedSetup.user.userId), 100000);
    const cancels = await failedSetup.store.listAdminAudit({
      action: 'transaction.auto_cancel',
    });
    assert.equal(cancels.length, 1);
    assert.equal(cancels[0].details.reason, 'Retrait sandbox refusé (simulation).');
    assert.equal(cancels[0].details.newBalanceGNF, 100000);

    const invalid = loadAggregatorConfig({ ...SANDBOX_ENV, SANDBOX_PAYOUT_OUTCOME: 'parfois' });
    assert.deepEqual(invalid.validationErrors(), [
      'SANDBOX_PAYOUT_OUTCOME invalide : pending, success ou failed',
    ]);
    assert.equal(invalid.ready, false);
  });

  test('sandbox refusé sans PAYMENTS_ALLOW_SANDBOX=1 et configuration invalide', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    const config = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'sandbox' });
    assert.equal(config.providerReady, false);
    assert.deepEqual(config.providerMissing(), ['PAYMENTS_ALLOW_SANDBOX']);
    const aggregator = new PaymentAggregator({ store, config });

    await assertApiError(
      aggregator.createDeposit({
        transactionId: 'tx_1',
        userId: user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'provider_not_configured',
      503,
    );
    // Aucune intention n'est créée lorsque la passerelle n'est pas prête.
    assert.equal((await aggregator.listIntents()).total, 0);

    const status = await aggregator.status();
    assert.equal(status.ready, false);
    assert.equal(status.provider, 'sandbox');
    assert.equal(status.mode, 'sandbox');
    assert.equal(status.providerConfigured, false);
    assert.deepEqual(status.providerMissing, ['PAYMENTS_ALLOW_SANDBOX']);
    assert.deepEqual(status.configErrors, []);
    assert.equal(status.payoutConfigured, false);
    assert.equal(status.float, null);

    const invalid = new PaymentAggregator({
      store,
      config: loadAggregatorConfig({ PAYMENTS_PROVIDER: 'stripe' }),
    });
    const invalidStatus = await invalid.status();
    assert.equal(invalidStatus.ready, false);
    assert.equal(invalidStatus.provider, 'stripe');
    assert.deepEqual(invalidStatus.configErrors, [
      'PAYMENTS_PROVIDER invalide (stripe) : utiliser direct, orange_money, mtn_momo, sandbox',
    ]);
    assert.deepEqual(invalidStatus.providerMissing, ['PAYMENTS_PROVIDER (stripe)']);
    await assertApiError(
      invalid.createDeposit({
        transactionId: 'tx_2',
        userId: user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'provider_not_configured',
      503,
    );
    await assertApiError(invalid.handleWebhook('sandbox', Buffer.from('{}'), {}), 'unknown_provider', 404);
  });
});

// ---------------------------------------------------------------------------
// Webhooks sandbox
// ---------------------------------------------------------------------------

describe('agrégateur — sandbox : webhooks signés', () => {
  test('signature HMAC, crédit, doublons et rejets comptabilisés', async () => {
    const { store, user, aggregator } = await setupSandbox();
    const { transaction, intent } = await openDeposit(aggregator, store, user);

    const payload = {
      event_id: 'evt-1',
      order_id: intent.reference,
      status: 'SUCCESS',
      amount: 50000,
      currency: 'GNF',
      txnid: intent.providerRef,
    };
    const { raw, headers } = signedWebhook(payload);
    const first = await aggregator.handleWebhook('sandbox', raw, headers);
    assert.equal(first.success, true);
    assert.equal(first.duplicate, false);
    assert.equal(first.result, 'succeeded');
    assert.equal(first.intent.status, 'succeeded');
    assert.equal(first.intent.callbackStatus, 'delivered');
    assert.equal((await store.getTransaction(transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);

    // Rejeu du même événement : doublon idempotent, aucun second crédit.
    const duplicate = await aggregator.handleWebhook('sandbox', raw, headers);
    assert.equal(duplicate.duplicate, true);
    assert.equal(duplicate.result, 'duplicate');
    assert.equal(duplicate.intent.id, intent.id);
    assert.equal(duplicate.intent.status, 'succeeded');
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal(
      (await store.listAdminAudit({ action: 'transaction.auto_confirm' })).length,
      1,
    );

    // Signature invalide → 401, webhook rejeté comptabilisé.
    const badPayload = { ...payload, event_id: 'evt-bad' };
    const badRaw = Buffer.from(JSON.stringify(badPayload), 'utf8');
    await assertApiError(
      aggregator.handleWebhook('sandbox', badRaw, { 'X-Sandbox-Signature': 'deadbeef' }),
      'invalid_signature',
      401,
    );
    let counts = (await aggregator.status()).counts;
    assert.deepEqual(counts.webhooks, { total: 2, invalid: 1 });
    const rejected = await aggregator.storage.getWebhook(
      'sandbox',
      `invalid:${sha256Hex(badRaw)}`,
    );
    assert.equal(rejected.result, 'invalid_signature');
    assert.equal(rejected.signature_valid, false);

    // Signature absente → 401 également.
    await assertApiError(
      aggregator.handleWebhook('sandbox', badRaw, {}),
      'invalid_signature',
      401,
    );
    counts = (await aggregator.status()).counts;
    assert.deepEqual(counts.webhooks, { total: 2, invalid: 1 });

    // JSON invalide correctement signé → 400 sans enregistrement de webhook.
    const brokenRaw = Buffer.from('{pas du json', 'utf8');
    await assertApiError(
      aggregator.handleWebhook('sandbox', brokenRaw, {
        'X-Sandbox-Signature': hmacSha256Hex(SANDBOX_WEBHOOK_SECRET, brokenRaw),
      }),
      'invalid_webhook',
      400,
    );
    counts = (await aggregator.status()).counts;
    assert.deepEqual(counts.webhooks, { total: 2, invalid: 1 });

    // Webhook sans référence → 400 invalid_webhook.
    const noReference = signedWebhook({ event_id: 'evt-noref', status: 'SUCCESS' });
    await assertApiError(
      aggregator.handleWebhook('sandbox', noReference.raw, noReference.headers),
      'invalid_webhook',
      400,
    );

    // Fournisseur inconnu ou inactif dans ce mode → 404.
    await assertApiError(aggregator.handleWebhook('stripe', raw, headers), 'unknown_provider', 404);
    await assertApiError(
      aggregator.handleWebhook('orange_money', raw, headers),
      'unknown_provider',
      404,
    );

    // Référence inconnue → ignorée et tracée.
    const unknown = signedWebhook({
      event_id: 'evt-x',
      order_id: 'WL-DEP-INCONNU',
      status: 'SUCCESS',
      amount: 50000,
      currency: 'GNF',
    });
    const unknownResult = await aggregator.handleWebhook('sandbox', unknown.raw, unknown.headers);
    assert.equal(unknownResult.result, 'unknown_intent');
    assert.equal(unknownResult.duplicate, false);
    assert.equal((await aggregator.storage.getWebhook('sandbox', 'event:evt-x')).result, 'unknown_intent');
  });

  test('montant ou devise incohérents → revue manuelle ; statut inconnu ; reprise après revue', async () => {
    const { store, user, aggregator } = await setupSandbox();

    // Montant incohérent.
    const depositA = await openDeposit(aggregator, store, user);
    const mismatch = signedWebhook({
      event_id: 'evt-a1',
      order_id: depositA.intent.reference,
      status: 'SUCCESS',
      amount: 40000,
      currency: 'GNF',
      txnid: depositA.intent.providerRef,
    });
    const mismatchResult = await aggregator.handleWebhook('sandbox', mismatch.raw, mismatch.headers);
    assert.equal(mismatchResult.result, 'manual_review_amount_mismatch');
    assert.equal(mismatchResult.intent.status, 'manual_review');
    assert.equal(mismatchResult.intent.failureCode, 'amount_mismatch');
    assert.equal(
      mismatchResult.intent.failureMessage,
      'Montant/devise du webhook incohérent (attendu 50000 GNF, reçu 40000 GNF)',
    );
    assert.equal(mismatchResult.intent.metadata.manualReview.code, 'amount_mismatch');
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal(
      (await store.getTransaction(depositA.transaction.id)).status,
      'pending',
    );
    assert.equal(
      (await aggregator.storage.getWebhook('sandbox', 'event:evt-a1')).result,
      'manual_review_amount_mismatch',
    );

    // Un webhook conforme reçu ensuite pendant la revue manuelle récupère le paiement.
    const recovered = signedWebhook({
      event_id: 'evt-a2',
      order_id: depositA.intent.reference,
      status: 'SUCCESS',
      amount: 50000,
      currency: 'GNF',
      txnid: depositA.intent.providerRef,
    });
    const recoveredResult = await aggregator.handleWebhook('sandbox', recovered.raw, recovered.headers);
    assert.equal(recoveredResult.result, 'recovered');
    assert.equal(recoveredResult.intent.status, 'succeeded');
    assert.equal(recoveredResult.intent.callbackStatus, 'delivered');
    assert.equal(await store.getWallet(user.userId), 50000);

    // Devise incohérente.
    const depositB = await openDeposit(aggregator, store, user, { amountGNF: 20000 });
    const wrongCurrency = signedWebhook({
      event_id: 'evt-b1',
      order_id: depositB.intent.reference,
      status: 'SUCCESS',
      amount: 20000,
      currency: 'USD',
      txnid: depositB.intent.providerRef,
    });
    const currencyResult = await aggregator.handleWebhook(
      'sandbox',
      wrongCurrency.raw,
      wrongCurrency.headers,
    );
    assert.equal(currencyResult.result, 'manual_review_amount_mismatch');
    assert.equal(currencyResult.intent.status, 'manual_review');
    assert.match(currencyResult.intent.failureMessage, /USD/);
    assert.equal(await store.getWallet(user.userId), 50000);

    // Statut opérateur inconnu.
    const depositC = await openDeposit(aggregator, store, user, { amountGNF: 30000 });
    const unknownStatus = signedWebhook({
      event_id: 'evt-c1',
      order_id: depositC.intent.reference,
      status: 'STATUT_BIZARRE',
      amount: 30000,
      currency: 'GNF',
    });
    const unknownResult = await aggregator.handleWebhook(
      'sandbox',
      unknownStatus.raw,
      unknownStatus.headers,
    );
    assert.equal(unknownResult.result, 'manual_review_unknown_status');
    assert.equal(unknownResult.intent.status, 'manual_review');
    assert.equal(unknownResult.intent.failureCode, 'unknown_status');
    assert.equal(
      unknownResult.intent.failureMessage,
      'Statut opérateur non reconnu : STATUT_BIZARRE',
    );

    // Événement « pending » : l'intention reste en attente, sans crédit.
    const depositD = await openDeposit(aggregator, store, user, { amountGNF: 15000 });
    const pendingEvent = signedWebhook({
      event_id: 'evt-d1',
      order_id: depositD.intent.reference,
      status: 'PENDING',
      amount: 15000,
      currency: 'GNF',
    });
    const pendingResult = await aggregator.handleWebhook(
      'sandbox',
      pendingEvent.raw,
      pendingEvent.headers,
    );
    assert.equal(pendingResult.result, 'pending');
    assert.equal(pendingResult.intent.status, 'pending');
    assert.equal(await store.getWallet(user.userId), 50000);

    // Un webhook tardif d'échec après succès est ignoré.
    const lateFailure = signedWebhook({
      event_id: 'evt-a3',
      order_id: depositA.intent.reference,
      status: 'FAILED',
      amount: 50000,
      currency: 'GNF',
    });
    const lateResult = await aggregator.handleWebhook(
      'sandbox',
      lateFailure.raw,
      lateFailure.headers,
    );
    assert.equal(lateResult.result, 'ignored_after_success');
    assert.equal(lateResult.intent.status, 'succeeded');
    assert.equal(await store.getWallet(user.userId), 50000);
  });
});

// ---------------------------------------------------------------------------
// Expiration, rapprochement, succès tardifs
// ---------------------------------------------------------------------------

describe('agrégateur — expiration, rapprochement et succès tardifs', () => {
  test('expire un dépôt non payé, récupère un succès tardif et isole les conflits', async () => {
    const { store, user, time, aggregator } = await setupSandbox();
    const depositA = await openDeposit(aggregator, store, user);

    time.advance(1800 * 1000 + 1);
    const firstRun = await aggregator.reconcileAll();
    assert.equal(firstRun.success, true);
    assert.equal(firstRun.run.checked, 1);
    assert.equal(firstRun.run.updated, 1);
    assert.equal(firstRun.run.manualReview, 0);
    assert.equal(firstRun.run.errors, 0);
    assert.deepEqual(firstRun.run.details, [
      {
        intentId: depositA.intent.id,
        reference: depositA.intent.reference,
        from: 'pending',
        to: 'expired',
      },
    ]);
    const expiredAt = new Date(T0 + 1800 * 1000 + 1).toISOString();
    assert.equal(firstRun.run.startedAt, expiredAt);
    assert.equal(firstRun.run.finishedAt, expiredAt);

    const expired = await aggregator.getIntent(depositA.intent.id);
    assert.equal(expired.intent.status, 'expired');
    assert.equal(expired.intent.failureCode, 'expired');
    assert.equal(expired.intent.failureMessage, 'Délai de paiement dépassé : demande expirée');
    assert.equal(expired.intent.callbackStatus, 'none');
    assert.equal(expired.intent.completedAt, expiredAt);
    assert.equal((await store.getTransaction(depositA.transaction.id)).status, 'pending');
    assert.equal(await store.getWallet(user.userId), 0);

    // Le rapprochement est historisé et exposé dans /status.
    const runs = await aggregator.reconciliationRuns();
    assert.equal(runs.runs.length, 1);
    assert.equal(runs.runs[0].id, firstRun.run.id);
    const status = await aggregator.status();
    assert.equal(status.lastReconciliation.id, firstRun.run.id);
    assert.equal(status.lastReconciliation.checked, 1);

    // Paiement confirmé par l'opérateur après expiration → crédit récupéré.
    const late = signedWebhook({
      event_id: 'evt-late-a',
      order_id: depositA.intent.reference,
      status: 'SUCCESS',
      amount: 50000,
      currency: 'GNF',
      txnid: depositA.intent.providerRef,
    });
    const lateResult = await aggregator.handleWebhook('sandbox', late.raw, late.headers);
    assert.equal(lateResult.result, 'late_success_recovered');
    assert.equal(lateResult.intent.status, 'succeeded');
    assert.equal(lateResult.intent.callbackStatus, 'delivered');
    assert.equal((await store.getTransaction(depositA.transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
    const lateDetail = await aggregator.getIntent(depositA.intent.id);
    const lateEvents = eventNames(lateDetail.intent);
    assert.ok(lateEvents.includes('late_success'));
    assert.ok(lateEvents.includes('late_success_recovered'));
    assert.ok(lateEvents.includes('backend_confirmed'));

    // Second dépôt expiré puis annulé manuellement : un succès tardif devient
    // un conflit à traiter manuellement (jamais de crédit automatique).
    const depositB = await openDeposit(aggregator, store, user);
    time.advance(1800 * 1000 + 1);
    const secondRun = await aggregator.reconcileAll();
    assert.equal(secondRun.run.updated, 1);
    assert.equal((await aggregator.getIntent(depositB.intent.id)).intent.status, 'expired');
    await store.cancelTransaction(depositB.transaction.id);
    const conflict = signedWebhook({
      event_id: 'evt-late-b',
      order_id: depositB.intent.reference,
      status: 'SUCCESS',
      amount: 50000,
      currency: 'GNF',
    });
    const conflictResult = await aggregator.handleWebhook('sandbox', conflict.raw, conflict.headers);
    assert.equal(conflictResult.result, 'manual_review_late_success_conflict');
    assert.equal(conflictResult.intent.status, 'manual_review');
    assert.equal(conflictResult.intent.failureCode, 'late_success_conflict');
    assert.equal(conflictResult.intent.callbackStatus, 'failed');
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal((await store.getTransaction(depositB.transaction.id)).status, 'cancelled');

    // Rapprochement manuel en revue manuelle : événement tracé, statut inchangé.
    const manual = await aggregator.reconcileIntent(depositB.intent.id);
    assert.equal(manual.success, true);
    assert.equal(manual.intent.status, 'manual_review');
    assert.ok(eventNames(manual.intent).includes('reconcile_requested'));

    await assertApiError(aggregator.reconcileIntent('pi_inconnu'), 'intent_not_found', 404);
    await assertApiError(aggregator.getIntent('pi_inconnu'), 'intent_not_found', 404);
    await assertApiError(aggregator.resendCallback('pi_inconnu'), 'intent_not_found', 404);
  });

  test('statut opérateur inconnu au rapprochement manuel et retrait non confirmé', async () => {
    const { store, user, time, aggregator } = await setupSandbox();
    await fundWallet(store, user.userId, 100000);

    // Retrait en traitement : au-delà du délai de revue (900 s) → revue manuelle.
    const withdrawal = await openWithdrawal(aggregator, store, user, { amountGNF: 20000 });
    assert.equal(withdrawal.intent.status, 'processing');
    time.advance(900 * 1000 + 1000);
    const reviewed = await aggregator.reconcileIntent(withdrawal.intent.id);
    assert.equal(reviewed.intent.status, 'manual_review');
    assert.equal(reviewed.intent.failureCode, 'payout_unconfirmed');
    assert.equal(
      reviewed.intent.failureMessage,
      'Aucune confirmation de l’opérateur après le délai prévu : vérification manuelle requise',
    );
    assert.equal(await store.getWallet(user.userId), 80000);
    assert.equal(
      (await store.getTransaction(withdrawal.transaction.id)).status,
      'pending',
    );

    // Fournisseur simulé renvoyant un statut inconnu : le rapprochement manuel
    // bascule l'intention en revue manuelle.
    const unknownProvider = {
      name: 'sandbox',
      isConfigured: true,
      missingConfig: [],
      payoutConfigured: true,
      payoutMissing: [],
      webhookMode: 'signature',
      async requestCollection() {
        return {
          status: 'pending',
          providerRef: 'fake-ref',
          providerToken: null,
          paymentUrl: 'https://fake.test/pay',
          instructions: [],
          metadata: {},
        };
      },
      async getStatus() {
        return {
          status: 'unknown',
          providerRef: null,
          amountGnf: null,
          currency: null,
          rawStatus: '???',
          message: null,
          metadata: {},
        };
      },
      async getFloat() {
        return null;
      },
    };
    const unknownSetup = await setupSandbox({ providers: { sandbox: unknownProvider } });
    const deposit = await openDeposit(unknownSetup.aggregator, unknownSetup.store, unknownSetup.user);
    const unknown = await unknownSetup.aggregator.reconcileIntent(deposit.intent.id);
    assert.equal(unknown.intent.status, 'manual_review');
    assert.equal(unknown.intent.failureCode, 'unknown_status');
    assert.equal(unknown.intent.failureMessage, 'Statut opérateur non reconnu : ???');

    // Rapprochement manuel d'un dépôt encore en attente : simple vérification.
    const pendingSetup = await setupSandbox();
    const pendingDeposit = await openDeposit(
      pendingSetup.aggregator,
      pendingSetup.store,
      pendingSetup.user,
    );
    const checked = await pendingSetup.aggregator.reconcileIntent(pendingDeposit.intent.id);
    assert.equal(checked.intent.status, 'pending');
    assert.ok(eventNames(checked.intent).includes('reconcile_checked'));

    // Erreur fournisseur au rapprochement manuel → 502.
    const failingProvider = {
      ...unknownProvider,
      async getStatus() {
        const { ProviderError } = require('../src/payments_provider_base');
        throw new ProviderError('opérateur en panne', {
          code: 'provider_unavailable',
          retryable: true,
        });
      },
    };
    const failingSetup = await setupSandbox({ providers: { sandbox: failingProvider } });
    const failingDeposit = await openDeposit(
      failingSetup.aggregator,
      failingSetup.store,
      failingSetup.user,
    );
    await assertApiError(
      failingSetup.aggregator.reconcileIntent(failingDeposit.intent.id),
      'provider_unavailable',
      502,
    );
  });
});

// ---------------------------------------------------------------------------
// Rappels backend
// ---------------------------------------------------------------------------

describe('agrégateur — rappels backend (backoff, échecs, conflits)', () => {
  test('réessaie avec backoff puis livre le rappel', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    const time = createClock(T0);
    const backend = new FlakyBackend(store, 2);
    const config = loadAggregatorConfig({
      ...SANDBOX_ENV,
      PAYMENTS_CALLBACK_RETRY_BASE_SECONDS: '5',
      PAYMENTS_CALLBACK_MAX_ATTEMPTS: '3',
    });
    const aggregator = new PaymentAggregator({ store, config, clock: time.clock, backend });
    const { transaction, intent } = await openDeposit(aggregator, store, user);

    const simulated = await aggregator.simulateIntent(intent.id, 'success');
    assert.equal(simulated.result, 'succeeded');
    assert.equal(simulated.intent.status, 'succeeded');
    assert.equal(simulated.intent.callbackStatus, 'pending');
    assert.equal(simulated.intent.callbackAttempts, 1);
    assert.equal(
      (await aggregator.storage.getIntent(intent.id)).callback_next_attempt_at,
      new Date(T0 + 5000).toISOString(),
    );
    assert.equal(simulated.intent.callbackLastError, 'backend_unavailable: panne backend');
    assert.equal(simulated.intent.callbackDeliveredAt, null);
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal((await store.getTransaction(transaction.id)).status, 'pending');
    const retryEvent = simulated.intent.events[0];
    assert.equal(retryEvent.event, 'callback_retry');
    assert.equal(retryEvent.data.attempts, 1);
    assert.equal(retryEvent.data.nextAttemptAt, new Date(T0 + 5000).toISOString());

    // Pas encore dû à l'instant courant.
    assert.equal(await aggregator.processDueCallbacks(), 0);

    time.advance(5000);
    assert.equal(await aggregator.processDueCallbacks(), 1);
    let detail = await aggregator.getIntent(intent.id);
    assert.equal(detail.intent.callbackStatus, 'pending');
    assert.equal(detail.intent.callbackAttempts, 2);
    assert.equal(
      (await aggregator.storage.getIntent(intent.id)).callback_next_attempt_at,
      new Date(T0 + 5000 + 10000).toISOString(),
    );
    assert.equal(await store.getWallet(user.userId), 0);

    // Pas encore dû (backoff doublé : 10 s).
    assert.equal(await aggregator.processDueCallbacks(), 0);
    time.advance(10000);
    assert.equal(await aggregator.processDueCallbacks(), 1);
    detail = await aggregator.getIntent(intent.id);
    assert.equal(detail.intent.callbackStatus, 'delivered');
    assert.equal(detail.intent.callbackAttempts, 3);
    assert.equal(detail.intent.callbackDeliveredAt, time.iso(0));
    assert.equal(
      (await aggregator.storage.getIntent(intent.id)).callback_next_attempt_at,
      null,
    );
    assert.equal(detail.intent.callbackLastError, null);
    assert.equal(detail.intent.events[0].event, 'backend_confirmed');
    assert.equal(detail.intent.events[0].data.duplicated, false);
    assert.equal((await store.getTransaction(transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal(await aggregator.processDueCallbacks(), 0);
    assert.equal(backend.calls, 3);
  });

  test('échoue définitivement après le nombre maximal de tentatives, puis renvoi manuel', async () => {
    const store = new MemoryStore({ seed: false });
    const user = await registerUser(store);
    const time = createClock(T0);
    const backend = new FlakyBackend(store, 3);
    const config = loadAggregatorConfig({
      ...SANDBOX_ENV,
      PAYMENTS_CALLBACK_RETRY_BASE_SECONDS: '5',
      PAYMENTS_CALLBACK_MAX_ATTEMPTS: '3',
    });
    const aggregator = new PaymentAggregator({ store, config, clock: time.clock, backend });
    const { transaction, intent } = await openDeposit(aggregator, store, user);

    await aggregator.simulateIntent(intent.id, 'success');
    time.advance(5000);
    assert.equal(await aggregator.processDueCallbacks(), 1);
    time.advance(10000);
    assert.equal(await aggregator.processDueCallbacks(), 1);

    let detail = await aggregator.getIntent(intent.id);
    assert.equal(detail.intent.status, 'succeeded');
    assert.equal(detail.intent.callbackStatus, 'failed');
    assert.equal(detail.intent.callbackAttempts, 3);
    assert.equal(
      (await aggregator.storage.getIntent(intent.id)).callback_next_attempt_at,
      null,
    );
    assert.equal(detail.intent.callbackLastError, 'backend_unavailable: panne backend');
    assert.equal(detail.intent.events[0].event, 'callback_failed');
    assert.equal(detail.intent.events[0].data.attempts, 3);
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal(await aggregator.processDueCallbacks(), 0);

    // Renvoi manuel depuis l'administration : 4e tentative, cette fois réussie.
    const resent = await aggregator.resendCallback(intent.id);
    assert.equal(resent.success, true);
    assert.equal(resent.intent.callbackStatus, 'delivered');
    assert.equal(resent.intent.callbackAttempts, 4);
    assert.equal(resent.intent.callbackLastError, null);
    assert.ok(eventNames(resent.intent).includes('callback_requested'));
    assert.equal(resent.intent.events[0].event, 'backend_confirmed');
    assert.equal(resent.intent.events[0].data.duplicated, false);
    assert.equal((await store.getTransaction(transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
  });

  test('gère les conflits avec le backend et les rappels non applicables', async () => {
    const { store, user, aggregator } = await setupSandbox();

    // Dépôt en attente : aucun rappel applicable.
    const pending = await openDeposit(aggregator, store, user);
    await assertApiError(
      aggregator.resendCallback(pending.intent.id),
      'callback_not_applicable',
      409,
    );

    // Succès déjà confirmé côté backend : renvoi idempotent (duplicated).
    const done = await openDeposit(aggregator, store, user);
    await aggregator.simulateIntent(done.intent.id, 'success');
    const resent = await aggregator.resendCallback(done.intent.id);
    assert.equal(resent.intent.callbackStatus, 'delivered');
    assert.equal(resent.intent.callbackAttempts, 2);
    assert.equal(resent.intent.events[0].event, 'backend_confirmed');
    assert.equal(resent.intent.events[0].data.action, 'confirm');
    assert.equal(resent.intent.events[0].data.duplicated, true);
    assert.equal(resent.intent.events[0].data.backendStatus, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
    const audits = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audits[0].details.duplicated, true);
    assert.equal(audits[0].details.newBalanceGNF, 50000);

    // Backend strict (409 si déjà traitée) : le rappel est synchronisé sans
    // nouvelle écriture ni double crédit.
    const strict = await setupSandbox({ backend: (s) => new StrictBackend(s) });
    const strictDone = await openDeposit(strict.aggregator, strict.store, strict.user);
    await strict.aggregator.simulateIntent(strictDone.intent.id, 'success');
    const synced = await strict.aggregator.resendCallback(strictDone.intent.id);
    assert.equal(synced.intent.callbackStatus, 'delivered');
    assert.equal(synced.intent.callbackAttempts, 2);
    assert.equal(synced.intent.callbackLastError, null);
    assert.equal(synced.intent.events[0].event, 'backend_synced');
    assert.equal(synced.intent.events[0].data.action, 'confirm');
    assert.equal(synced.intent.events[0].data.backendStatus, 'completed');
    assert.equal(await strict.store.getWallet(strict.user.userId), 50000);
    assert.equal(
      (await strict.store.listAdminAudit({ action: 'transaction.auto_confirm' })).length,
      1,
    );

    // Transaction annulée côté backend alors que l'opérateur confirme le dépôt :
    // conflit → rappel en échec, jamais de crédit.
    const conflict = await openDeposit(aggregator, store, user);
    await store.cancelTransaction(conflict.transaction.id);
    const auditsBeforeConflict = await store.listAdminAudit({
      action: 'transaction.auto_confirm',
    });
    const simulated = await aggregator.simulateIntent(conflict.intent.id, 'success');
    assert.equal(simulated.intent.status, 'succeeded');
    assert.equal(simulated.intent.callbackStatus, 'failed');
    assert.equal(simulated.intent.callbackAttempts, 1);
    assert.equal(simulated.intent.callbackLastError, 'backend_cancelled (invalid_state)');
    assert.ok(eventNames(simulated.intent).includes('callback_conflict'));
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal((await store.getTransaction(conflict.transaction.id)).status, 'cancelled');
    assert.equal(
      (await store.listAdminAudit({ action: 'transaction.auto_confirm' })).length,
      auditsBeforeConflict.length,
      'aucune confirmation ni audit supplémentaire en cas de conflit',
    );
  });
});

// ---------------------------------------------------------------------------
// Façade d'administration et planificateur
// ---------------------------------------------------------------------------

describe('agrégateur — façade d’administration et planificateur', () => {
  test('statut, liste filtrée, détail, rapprochement et configuration publique', async () => {
    const { store, user, time, aggregator } = await setupSandbox();
    assert.equal(aggregator.tokenConfigured, true);
    assert.ok(aggregator instanceof PaymentAggregator);
    assert.ok(createPaymentAggregator({ store, config: loadAggregatorConfig(SANDBOX_ENV) }) instanceof PaymentAggregator);

    const depositA = await openDeposit(aggregator, store, user);
    time.advance(1000);
    const depositB = await openDeposit(aggregator, store, user);
    time.advance(1000);
    const depositC = await openDeposit(aggregator, store, user);
    await aggregator.simulateIntent(depositA.intent.id, 'success');
    await aggregator.simulateIntent(depositB.intent.id, 'failed');

    const all = await aggregator.listIntents();
    assert.equal(all.success, true);
    assert.equal(all.total, 3);
    assert.equal(all.limit, 100);
    assert.equal(all.offset, 0);
    assert.deepEqual(all.intents.map((row) => row.id), [
      depositC.intent.id,
      depositB.intent.id,
      depositA.intent.id,
    ]);

    const succeeded = await aggregator.listIntents({ kind: 'deposit', status: 'succeeded' });
    assert.equal(succeeded.total, 1);
    assert.equal(succeeded.intents[0].id, depositA.intent.id);
    const pendingOnly = await aggregator.listIntents({ status: 'pending' });
    assert.deepEqual(pendingOnly.intents.map((row) => row.id), [depositC.intent.id]);
    const page = await aggregator.listIntents({ limit: 1, offset: 1 });
    assert.equal(page.total, 3);
    assert.equal(page.limit, 1);
    assert.equal(page.offset, 1);
    assert.deepEqual(page.intents.map((row) => row.id), [depositB.intent.id]);
    const delivered = await aggregator.listIntents({ callbackStatus: 'delivered' });
    assert.deepEqual(delivered.intents.map((row) => row.id), [depositA.intent.id]);
    assert.equal((await aggregator.listIntents({ limit: 5000 })).limit, 200);
    assert.equal((await aggregator.listIntents({ offset: -10 })).offset, 0);

    const status = await aggregator.status();
    assert.equal(status.success, true);
    assert.equal(status.service, 'winnerlife-payments');
    assert.equal(status.ready, true);
    assert.equal(status.provider, 'sandbox');
    assert.equal(status.mode, 'sandbox');
    assert.equal(status.providerConfigured, true);
    assert.deepEqual(status.providerMissing, []);
    assert.equal(status.payoutConfigured, true);
    assert.equal(status.currency, 'GNF');
    assert.equal(status.collectionTtlSeconds, 1800);
    assert.equal(status.schedulerRunning, false);
    assert.deepEqual(status.configErrors, []);
    assert.deepEqual(status.counts, {
      byStatus: {
        succeeded: { count: 1, amountGNF: 50000 },
        failed: { count: 1, amountGNF: 50000 },
        pending: { count: 1, amountGNF: 50000 },
      },
      byKind: { deposit: { count: 3, amountGNF: 150000 } },
      callbacks: { delivered: 1 },
      webhooks: { total: 2, invalid: 0 },
    });
    assert.deepEqual(status.float, {
      availableGNF: 10000000,
      currency: 'GNF',
      source: 'sandbox',
    });
    assert.equal(status.lastReconciliation, null);
    assert.deepEqual(status.channels.orange_money, {
      configured: false,
      missing: [
        'ORANGE_CLIENT_ID',
        'ORANGE_CLIENT_SECRET',
        'ORANGE_MERCHANT_KEY',
        'ORANGE_WEBHOOK_SECRET',
      ],
      payoutConfigured: false,
      payoutMissing: ['ORANGE_PAYOUT_URL'],
    });
    assert.deepEqual(status.channels.mtn_momo, {
      configured: false,
      missing: ['MTN_MOMO_SUBSCRIPTION_KEY', 'MTN_MOMO_API_USER', 'MTN_MOMO_API_KEY'],
      payoutConfigured: false,
      payoutMissing: [],
    });

    const publicConfig = aggregator.publicConfig();
    assert.equal(publicConfig.provider, 'sandbox');
    assert.equal(publicConfig.mode, 'sandbox');
    assert.equal(publicConfig.ready, true);
    assert.equal(publicConfig.providerConfigured, true);
    assert.deepEqual(publicConfig.providerMissing, []);
    assert.deepEqual(publicConfig.configErrors, []);
    assert.equal(publicConfig.payoutConfigured, true);
    assert.equal(publicConfig.currency, 'GNF');
    assert.equal(publicConfig.collectionTtlSeconds, 1800);

    // Dépôt C encore en attente : âgé de 20 s, éligible au rapprochement.
    time.advance(20_000);
    const reconciled = await aggregator.reconcileAll();
    assert.equal(reconciled.run.checked, 1);
    assert.equal(reconciled.run.updated, 0);
    assert.deepEqual(reconciled.run.details, []);
    const afterRun = await aggregator.status();
    assert.equal(afterRun.lastReconciliation.id, reconciled.run.id);
    assert.equal(afterRun.lastReconciliation.checked, 1);
    const manual = await aggregator.reconcileIntent(depositC.intent.id);
    assert.equal(manual.intent.status, 'pending');
    assert.equal(manual.intent.events[0].event, 'reconcile_checked');
    const history = await aggregator.reconciliationRuns({ limit: 1 });
    assert.equal(history.runs.length, 1);
    assert.equal(history.runs[0].id, reconciled.run.id);
  });

  test('planificateur : activation conditionnelle, cycle et libération', async () => {
    const store = new MemoryStore({ seed: false });
    const time = createClock(T0);

    // Désactivé par PAYMENTS_DISABLE_SCHEDULER.
    const disabled = new PaymentAggregator({
      store,
      config: loadAggregatorConfig(SANDBOX_ENV),
      clock: time.clock,
    });
    assert.equal(disabled.startScheduler(), false);
    assert.equal(disabled.schedulerRunning, false);

    // Configuration non prête → pas de planificateur.
    const notReady = new PaymentAggregator({
      store,
      config: loadAggregatorConfig({ PAYMENTS_PROVIDER: 'sandbox' }),
      clock: time.clock,
    });
    assert.equal(notReady.startScheduler(), false);

    // Prêt → démarrage puis libération.
    const ready = new PaymentAggregator({
      store,
      config: loadAggregatorConfig({ ...SANDBOX_ENV, PAYMENTS_DISABLE_SCHEDULER: '0' }),
      clock: time.clock,
    });
    assert.equal(ready.startScheduler(), true);
    assert.equal(ready.schedulerRunning, true);
    assert.equal(ready.startScheduler(), false, 'un seul planificateur à la fois');
    ready.dispose();
    assert.equal(ready.schedulerRunning, false);

    // Cycle manuel : rappels dus puis rapprochement espacé de 30 s.
    const manual = new PaymentAggregator({
      store,
      config: loadAggregatorConfig({ ...SANDBOX_ENV, PAYMENTS_RECONCILE_INTERVAL_SECONDS: '30' }),
      clock: time.clock,
    });
    await manual.schedulerTick();
    assert.equal((await manual.reconciliationRuns()).runs.length, 1);
    time.advance(10_000);
    await manual.schedulerTick();
    assert.equal((await manual.reconciliationRuns()).runs.length, 1);
    time.advance(21_000);
    await manual.schedulerTick();
    assert.equal((await manual.reconciliationRuns()).runs.length, 2);
  });
});
