'use strict';

// Tests HTTP de bout en bout de l'agrégateur de paiements interne monté dans
// `buildServer` : parcours sandbox complet (dépôt → page de checkout signée →
// crédit → webhook signé), retraits et remboursements, façade d'administration
// `/api/admin/payments/*`, priorité du service Python, agrégateur désactivé et
// repli Mobile Money manuel quand la configuration directe est incomplète.

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const { buildServer } = require('../server');
const { hmacSha256Hex } = require('../src/payments_provider_base');

const ADMIN = 'jeton-admin-agregateur-http';
const SANDBOX_SECRET = 'sandbox-whsec-http-test';

const SANDBOX_ENV = {
  PAYMENTS_PROVIDER: 'sandbox',
  PAYMENTS_ALLOW_SANDBOX: '1',
  PAYMENTS_PUBLIC_URL: 'https://backend.test',
  SANDBOX_WEBHOOK_SECRET: SANDBOX_SECRET,
  PAYMENTS_DISABLE_SCHEDULER: '1',
};

// ---------------------------------------------------------------------------
// Outils HTTP
// ---------------------------------------------------------------------------

async function listen(server) {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return `http://127.0.0.1:${server.address().port}`;
}

async function stop(built) {
  built.io.close();
  await new Promise((resolve) => built.server.close(resolve));
}

async function call(base, method, path, { token, body, admin, headers = {} } = {}) {
  const response = await fetch(`${base}${path}`, {
    method,
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(admin ? { 'x-admin-token': admin } : {}),
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const payload = await response.json().catch(() => ({}));
  return { status: response.status, body: payload };
}

async function callPage(base, method, path, { body, contentType } = {}) {
  const response = await fetch(`${base}${path}`, {
    method,
    redirect: 'manual',
    headers: {
      accept: 'text/html',
      ...(contentType ? { 'content-type': contentType } : {}),
    },
    body,
  });
  return {
    status: response.status,
    contentType: response.headers.get('content-type') || '',
    text: await response.text(),
  };
}

async function callWebhook(base, path, raw, headers = {}) {
  const response = await fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...headers },
    body: raw,
  });
  const payload = await response.json().catch(() => ({}));
  return { status: response.status, body: payload };
}

async function registerUser(base, phone) {
  const requested = await call(base, 'POST', '/api/auth/request-code', { body: { phone } });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  assert.ok(requested.body.devCode);
  const verified = await call(base, 'POST', '/api/auth/verify-code', {
    body: { phone, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  assert.ok(verified.body.token);
  return verified.body;
}

async function walletBalance(base, user) {
  const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, { token: user.token });
  assert.equal(wallet.status, 200, JSON.stringify(wallet.body));
  return wallet.body.balanceGNF;
}

function sandboxCheckoutToken(reference) {
  return crypto
    .createHmac('sha256', SANDBOX_SECRET)
    .update(`sandbox-checkout:${reference}`)
    .digest('hex')
    .slice(0, 40);
}

function signedPayload(payload, secret = SANDBOX_SECRET) {
  const raw = JSON.stringify(payload);
  return { raw, signature: hmacSha256Hex(secret, Buffer.from(raw, 'utf8')) };
}

// ---------------------------------------------------------------------------
// Sandbox : parcours complet via HTTP
// ---------------------------------------------------------------------------

describe('agrégateur interne — HTTP sandbox', () => {
  let built;
  let base;

  const adminGet = (path) => call(base, 'GET', path, { admin: ADMIN });
  const adminPost = (path, body = {}) => call(base, 'POST', path, { admin: ADMIN, body });

  async function createDeposit(user, amountGNF, operator = 'Orange Money') {
    const res = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF, operator, phoneNumber: '622400001' },
    });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    return res.body;
  }

  async function createWithdrawal(user, amountGNF, extra = {}) {
    const res = await call(base, 'POST', '/api/wallet/withdraw', {
      token: user.token,
      body: { amountGNF, phoneNumber: '622400002', ...extra },
    });
    assert.equal(res.status, 200, JSON.stringify(res.body));
    return res.body;
  }

  async function fundStore(user, amountGNF) {
    const { transaction } = await built.store.createDeposit({
      userId: user.userId,
      amountGNF,
      operator: 'Orange Money',
      phoneNumber: '622400002',
    });
    await built.store.confirmTransaction(transaction.id);
  }

  test.before(async () => {
    built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: SANDBOX_ENV,
    });
    base = await listen(built.server);
  });

  test.after(async () => {
    await stop(built);
  });

  test('buildServer sélectionne l’agrégateur interne en mode sandbox', async () => {
    assert.ok(built.paymentsAggregator, 'agrégateur interne construit');
    assert.equal(built.payments, built.paymentsAggregator);
    assert.equal(built.paymentsAggregator.tokenConfigured, true);
    assert.equal(built.paymentsAggregator.schedulerRunning, false);

    const health = await call(base, 'GET', '/api/health');
    assert.equal(health.status, 200);
    assert.equal(health.body.payments, 'configured');
  });

  test('dépôt sandbox : page de checkout signée, crédit unique, pages de retour', async () => {
    const user = await registerUser(base, '622400001');
    const deposit = await createDeposit(user, 50000);
    assert.equal(deposit.automatic, true);
    assert.equal(deposit.status, 'pending');
    assert.equal(deposit.paymentStatus, 'pending');
    assert.equal(deposit.paymentProvider, 'sandbox');
    assert.match(deposit.paymentIntentId, /^pi_/);
    assert.match(deposit.paymentReference, /^WL-DEP-[0-9A-F]{10}$/);
    assert.ok(deposit.paymentExpiresAt);
    assert.equal(deposit.paymentInstructions.length, 3);
    assert.equal(deposit.paymentError, null);
    assert.equal(deposit.paymentFallbackReason, undefined);
    assert.equal(deposit.newBalanceGNF, 0, 'aucun crédit avant paiement');
    const checkout = new URL(deposit.paymentUrl);
    assert.equal(checkout.origin, 'https://backend.test');
    assert.equal(checkout.pathname, `/sandbox/checkout/${deposit.paymentReference}`);
    const token = checkout.searchParams.get('token');
    assert.equal(token, sandboxCheckoutToken(deposit.paymentReference));

    // Page de checkout (HTML) : montant, référence et formulaire signé.
    const page = await callPage(base, 'GET', checkout.pathname + checkout.search);
    assert.equal(page.status, 200);
    assert.match(page.contentType, /text\/html/);
    assert.match(page.text, /Paiement de démonstration/);
    assert.match(page.text, /50 000 GNF/);
    assert.ok(page.text.includes(deposit.paymentReference));
    assert.ok(page.text.includes(`/sandbox/checkout/${deposit.paymentReference}`));
    assert.ok(page.text.includes(`value="${token}"`));

    // Mauvais jeton ou référence inconnue : refus explicites.
    const badToken = await callPage(
      base,
      'GET',
      `/sandbox/checkout/${deposit.paymentReference}?token=deadbeef`,
    );
    assert.equal(badToken.status, 403);
    assert.match(badToken.text, /Lien de paiement invalide/);
    const unknownReference = 'WL-DEP-INCONNU';
    const unknownPage = await callPage(
      base,
      'GET',
      `/sandbox/checkout/${unknownReference}?token=${sandboxCheckoutToken(unknownReference)}`,
    );
    assert.equal(unknownPage.status, 404);
    assert.match(unknownPage.text, /Paiement introuvable/);

    // Les pages de retour navigateur ne créditent jamais, même avec des
    // paramètres de statut favorables.
    const returnPage = await callPage(
      base,
      'GET',
      `/payment/return?reference=${deposit.paymentReference}&status=SUCCESS`,
    );
    assert.equal(returnPage.status, 200);
    assert.match(returnPage.text, /vérification automatique/);
    const cancelPage = await callPage(base, 'GET', '/payment/cancel');
    assert.equal(cancelPage.status, 200);
    assert.match(cancelPage.text, /Paiement annulé/);
    assert.equal(await walletBalance(base, user), 0);
    assert.equal((await built.store.getTransaction(deposit.transactionId)).status, 'pending');

    // Formulaire POST avec mauvais jeton → 403, aucun changement.
    const urlencoded = { contentType: 'application/x-www-form-urlencoded' };
    const forged = await callPage(base, 'POST', `/sandbox/checkout/${deposit.paymentReference}`, {
      ...urlencoded,
      body: new URLSearchParams({ token: 'mauvais', outcome: 'success' }).toString(),
    });
    assert.equal(forged.status, 403);
    assert.match(forged.text, /Lien de paiement invalide/);
    assert.equal(await walletBalance(base, user), 0);

    // Validation simulée → crédit unique et reçu.
    const paid = await callPage(base, 'POST', `/sandbox/checkout/${deposit.paymentReference}`, {
      ...urlencoded,
      body: new URLSearchParams({ token, outcome: 'success' }).toString(),
    });
    assert.equal(paid.status, 200);
    assert.match(paid.text, /Paiement simulé validé/);
    assert.match(paid.text, /50 000 GNF/);
    assert.match(paid.text, /portefeuille WinnerLife a été mis à jour/);
    assert.equal(await walletBalance(base, user), 50000);
    assert.equal((await built.store.getTransaction(deposit.transactionId)).status, 'completed');

    // Rejeu du formulaire : reçu idempotent, toujours un seul crédit.
    const replay = await callPage(base, 'POST', `/sandbox/checkout/${deposit.paymentReference}`, {
      ...urlencoded,
      body: new URLSearchParams({ token, outcome: 'success' }).toString(),
    });
    assert.equal(replay.status, 200);
    assert.match(replay.text, /Paiement simulé validé/);
    assert.equal(await walletBalance(base, user), 50000);

    const detail = await adminGet(`/api/admin/payments/intents/${deposit.paymentIntentId}`);
    assert.equal(detail.status, 200);
    assert.equal(detail.body.intent.status, 'succeeded');
    assert.equal(detail.body.intent.callbackStatus, 'delivered');
    assert.equal(detail.body.intent.callbackAttempts, 1);
    // Le rejeu du formulaire est tracé sans nouvelle confirmation.
    assert.equal(detail.body.intent.events[0].event, 'duplicate_success');
    const confirmed = detail.body.intent.events.find(
      (event) => event.event === 'backend_confirmed',
    );
    assert.ok(confirmed, 'événement backend_confirmed présent');
    assert.equal(confirmed.data.duplicated, false);
    assert.equal(confirmed.data.action, 'confirm');
    assert.equal(confirmed.data.backendStatus, 'completed');
  });

  test('dépôt sandbox : simulation admin puis webhooks signés (et alias /api/webhooks)', async () => {
    const user = await registerUser(base, '622400011');

    // 1) Simulation par l'administration.
    const first = await createDeposit(user, 30000);
    const simulated = await adminPost(
      `/api/admin/payments/intents/${first.paymentIntentId}/simulate`,
      { outcome: 'success' },
    );
    assert.equal(simulated.status, 200, JSON.stringify(simulated.body));
    assert.equal(simulated.body.result, 'succeeded');
    assert.equal(simulated.body.intent.status, 'succeeded');
    assert.equal(simulated.body.intent.callbackStatus, 'delivered');
    assert.equal(await walletBalance(base, user), 30000);

    // 2) Webhook signé sur /webhooks/sandbox.
    const second = await createDeposit(user, 20000);
    const secondPayload = signedPayload({
      event_id: 'http-sandbox-evt-1',
      order_id: second.paymentReference,
      status: 'SUCCESS',
      amount: 20000,
      currency: 'GNF',
      txnid: `sandbox-${second.paymentReference}`,
    });
    const delivered = await callWebhook(base, '/webhooks/sandbox', secondPayload.raw, {
      'x-sandbox-signature': secondPayload.signature,
    });
    assert.equal(delivered.status, 200, JSON.stringify(delivered.body));
    assert.equal(delivered.body.success, true);
    assert.equal(delivered.body.duplicate, false);
    assert.equal(delivered.body.result, 'succeeded');
    assert.equal(delivered.body.intent.status, 'succeeded');
    assert.equal(await walletBalance(base, user), 50000);

    // Rejeu du même webhook → doublon, aucun second crédit.
    const duplicate = await callWebhook(base, '/webhooks/sandbox', secondPayload.raw, {
      'x-sandbox-signature': secondPayload.signature,
    });
    assert.equal(duplicate.status, 200);
    assert.equal(duplicate.body.duplicate, true);
    assert.equal(duplicate.body.result, 'duplicate');
    assert.equal(await walletBalance(base, user), 50000);

    // 3) Webhook signé sur l'alias /api/webhooks/sandbox.
    const third = await createDeposit(user, 10000);
    const thirdPayload = signedPayload({
      event_id: 'http-sandbox-evt-2',
      order_id: third.paymentReference,
      status: 'SUCCESS',
      amount: 10000,
      currency: 'GNF',
    });
    const aliased = await callWebhook(base, '/api/webhooks/sandbox', thirdPayload.raw, {
      'x-sandbox-signature': thirdPayload.signature,
    });
    assert.equal(aliased.status, 200, JSON.stringify(aliased.body));
    assert.equal(aliased.body.result, 'succeeded');
    assert.equal(await walletBalance(base, user), 60000);

    // 4) Webhook valide pour une référence inconnue : accepté mais ignoré.
    const unknownPayload = signedPayload({
      event_id: 'http-sandbox-evt-inconnu',
      order_id: 'WL-DEP-INCONNU',
      status: 'SUCCESS',
      amount: 10000,
      currency: 'GNF',
    });
    const unknown = await callWebhook(base, '/webhooks/sandbox', unknownPayload.raw, {
      'x-sandbox-signature': unknownPayload.signature,
    });
    assert.equal(unknown.status, 200);
    assert.equal(unknown.body.result, 'unknown_intent');
    assert.equal(await walletBalance(base, user), 60000);

    // 5) Signature invalide → 401 JSON, corps inchangé côté solde.
    const fourth = await createDeposit(user, 5000);
    const fourthPayload = signedPayload({
      event_id: 'http-sandbox-evt-3',
      order_id: fourth.paymentReference,
      status: 'SUCCESS',
      amount: 5000,
      currency: 'GNF',
    });
    const badSignature = await callWebhook(base, '/webhooks/sandbox', fourthPayload.raw, {
      'x-sandbox-signature': 'deadbeef',
    });
    assert.equal(badSignature.status, 401);
    assert.equal(badSignature.body.success, false);
    assert.equal(badSignature.body.code, 'invalid_signature');
    const noSignature = await callWebhook(base, '/webhooks/sandbox', fourthPayload.raw);
    assert.equal(noSignature.status, 401);
    assert.equal(noSignature.body.code, 'invalid_signature');
    assert.equal(await walletBalance(base, user), 60000);

    // JSON invalide correctement signé → 400 invalid_webhook.
    const brokenRaw = '{pas du json';
    const broken = await callWebhook(base, '/webhooks/sandbox', brokenRaw, {
      'x-sandbox-signature': hmacSha256Hex(SANDBOX_SECRET, Buffer.from(brokenRaw, 'utf8')),
    });
    assert.equal(broken.status, 400);
    assert.equal(broken.body.code, 'invalid_webhook');

    // Fournisseur inactif en mode sandbox → 404.
    const inactive = await callWebhook(base, '/webhooks/orange_money', fourthPayload.raw, {
      'x-orange-signature': fourthPayload.signature,
    });
    assert.equal(inactive.status, 404);
    assert.equal(inactive.body.code, 'unknown_provider');

    // L'intention non payée reste en attente ; le solde est inchangé.
    assert.equal(await walletBalance(base, user), 60000);
    assert.equal((await built.store.getTransaction(fourth.transactionId)).status, 'pending');

    // Audit des confirmations automatiques.
    const audit = await adminGet(
      `/api/admin/audit?action=transaction.auto_confirm&targetId=${first.transactionId}`,
    );
    assert.equal(audit.status, 200);
    assert.equal(audit.body.entries.length, 1);
    assert.equal(audit.body.entries[0].actor, 'Agrégateur de paiements');
    assert.equal(audit.body.entries[0].details.newBalanceGNF, 30000);
  });

  test('retrait sandbox : fonds retenus, échec remboursé, succès confirmé', async () => {
    const user = await registerUser(base, '622400002');
    await fundStore(user, 60000);

    // Retrait sans opérateur (l'application joueur n'en envoie pas).
    const first = await createWithdrawal(user, 20000);
    assert.equal(first.automatic, true);
    assert.equal(first.status, 'pending');
    assert.equal(first.paymentStatus, 'processing');
    assert.equal(first.paymentProvider, 'sandbox');
    assert.equal(first.newBalanceGNF, 40000, 'les fonds sont retenus');
    assert.match(first.paymentIntentId, /^pi_/);
    assert.match(first.paymentReference, /^WL-WDR-[0-9A-F]{10}$/);
    assert.equal(first.paymentInstructions.length, 1);

    // Refus simulé → annulation et remboursement intégral.
    const refused = await adminPost(
      `/api/admin/payments/intents/${first.paymentIntentId}/simulate`,
      { outcome: 'failed' },
    );
    assert.equal(refused.status, 200, JSON.stringify(refused.body));
    assert.equal(refused.body.result, 'withdrawal_failed');
    assert.equal(refused.body.intent.status, 'failed');
    assert.equal(refused.body.intent.callbackStatus, 'delivered');
    assert.equal(
      (await built.store.getTransaction(first.transactionId)).status,
      'cancelled',
    );
    assert.equal(await walletBalance(base, user), 60000);

    // Second retrait → succès confirmé, le débit reste acquis.
    const second = await createWithdrawal(user, 15000);
    assert.equal(second.newBalanceGNF, 45000);
    const paid = await adminPost(
      `/api/admin/payments/intents/${second.paymentIntentId}/simulate`,
      { outcome: 'success' },
    );
    assert.equal(paid.status, 200, JSON.stringify(paid.body));
    assert.equal(paid.body.result, 'succeeded');
    assert.equal(paid.body.intent.callbackStatus, 'delivered');
    assert.equal(
      (await built.store.getTransaction(second.transactionId)).status,
      'completed',
    );
    assert.equal(await walletBalance(base, user), 45000);

    // Troisième retrait avec opérateur MTN : en sandbox, tout passe par la
    // passerelle simulée ; le rappel n'est pas applicable avant le final.
    const third = await createWithdrawal(user, 5000, { operator: 'MTN Mobile Money' });
    assert.equal(third.automatic, true);
    assert.equal(third.paymentStatus, 'processing');
    assert.equal(third.newBalanceGNF, 40000);
    const notApplicable = await adminPost(
      `/api/admin/payments/intents/${third.paymentIntentId}/callback`,
    );
    assert.equal(notApplicable.status, 409);
    assert.equal(notApplicable.body.code, 'callback_not_applicable');
    await adminPost(`/api/admin/payments/intents/${third.paymentIntentId}/simulate`, {
      outcome: 'success',
    });
    assert.equal(await walletBalance(base, user), 40000);

    const cancels = await built.store.listAdminAudit({ action: 'transaction.auto_cancel' });
    assert.ok(cancels.some((entry) => entry.targetId === first.transactionId));
    const confirms = await built.store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.ok(confirms.some((entry) => entry.targetId === second.transactionId));
    assert.ok(confirms.every((entry) => entry.actor === 'Agrégateur de paiements'));
  });

  test('façade d’administration : statut, intentions, rapprochement, rappels, audit', async () => {
    const user = await registerUser(base, '622400003');

    // Jeton administrateur obligatoire (et jamais exposé par /health).
    const denied = await call(base, 'GET', '/api/admin/payments/status');
    assert.equal(denied.status, 403);

    const status = await adminGet('/api/admin/payments/status');
    assert.equal(status.status, 200, JSON.stringify(status.body));
    assert.equal(status.body.success, true);
    assert.equal(status.body.service, 'winnerlife-payments');
    assert.equal(status.body.ready, true);
    assert.equal(status.body.provider, 'sandbox');
    assert.equal(status.body.mode, 'sandbox');
    assert.equal(status.body.providerConfigured, true);
    assert.deepEqual(status.body.providerMissing, []);
    assert.deepEqual(status.body.configErrors, []);
    assert.equal(status.body.payoutConfigured, true);
    assert.equal(status.body.currency, 'GNF');
    assert.equal(status.body.schedulerRunning, false);
    assert.equal(status.body.collectionTtlSeconds, 1800);
    assert.deepEqual(status.body.channels.orange_money.missing, [
      'ORANGE_CLIENT_ID',
      'ORANGE_CLIENT_SECRET',
      'ORANGE_MERCHANT_KEY',
      'ORANGE_WEBHOOK_SECRET',
    ]);
    assert.equal(status.body.channels.mtn_momo.configured, false);
    assert.equal(status.body.lastReconciliation, null);

    const deposit = await createDeposit(user, 25000);
    const simulated = await adminPost(
      `/api/admin/payments/intents/${deposit.paymentIntentId}/simulate`,
      { outcome: 'success' },
    );
    assert.equal(simulated.status, 200);
    assert.equal(simulated.body.result, 'succeeded');

    // Simulation invalide → 400.
    const badOutcome = await adminPost(
      `/api/admin/payments/intents/${deposit.paymentIntentId}/simulate`,
      { outcome: 'peut-etre' },
    );
    assert.equal(badOutcome.status, 400);
    assert.equal(badOutcome.body.code, 'invalid_outcome');

    // Liste filtrée + pagination.
    const succeeded = await adminGet(
      '/api/admin/payments/intents?kind=deposit&status=succeeded&limit=1',
    );
    assert.equal(succeeded.status, 200);
    assert.equal(succeeded.body.success, true);
    assert.equal(succeeded.body.intents.length, 1);
    assert.equal(succeeded.body.limit, 1);
    assert.ok(succeeded.body.total >= 1);
    assert.equal(succeeded.body.intents[0].status, 'succeeded');
    assert.equal(succeeded.body.intents[0].kind, 'deposit');

    const detail = await adminGet(`/api/admin/payments/intents/${deposit.paymentIntentId}`);
    assert.equal(detail.status, 200);
    assert.equal(detail.body.intent.id, deposit.paymentIntentId);
    assert.equal(detail.body.intent.transactionId, deposit.transactionId);
    assert.equal(detail.body.intent.amountGNF, 25000);
    assert.equal(detail.body.intent.events[0].event, 'backend_confirmed');
    assert.ok(detail.body.intent.events.some((event) => event.event === 'provider_created'));
    const unknown = await adminGet('/api/admin/payments/intents/pi_inconnu');
    assert.equal(unknown.status, 404);
    assert.equal(unknown.body.code, 'intent_not_found');

    // Renvoi manuel du rappel : idempotent (transaction déjà confirmée).
    const callback = await adminPost(
      `/api/admin/payments/intents/${deposit.paymentIntentId}/callback`,
    );
    assert.equal(callback.status, 200, JSON.stringify(callback.body));
    assert.equal(callback.body.intent.callbackStatus, 'delivered');
    assert.equal(callback.body.intent.callbackAttempts, 2);
    assert.equal(callback.body.intent.events[0].event, 'backend_confirmed');
    assert.equal(callback.body.intent.events[0].data.duplicated, true);
    assert.equal(await walletBalance(base, user), 25000);

    // Rapprochement global puis manuel d'une intention en attente.
    const pending = await createDeposit(user, 12000);
    const run = await adminPost('/api/admin/payments/reconcile');
    assert.equal(run.status, 200, JSON.stringify(run.body));
    assert.match(run.body.run.id, /^rec_/);
    assert.equal(typeof run.body.run.checked, 'number');
    assert.equal(run.body.run.errors, 0);
    const runs = await adminGet('/api/admin/payments/reconciliation?limit=5');
    assert.equal(runs.status, 200);
    assert.ok(runs.body.runs.some((entry) => entry.id === run.body.run.id));
    const afterRun = await adminGet('/api/admin/payments/status');
    assert.equal(afterRun.body.lastReconciliation.id, run.body.run.id);

    const reconciled = await adminPost(
      `/api/admin/payments/intents/${pending.paymentIntentId}/reconcile`,
    );
    assert.equal(reconciled.status, 200, JSON.stringify(reconciled.body));
    assert.equal(reconciled.body.intent.status, 'pending');
    assert.equal(reconciled.body.intent.events[0].event, 'reconcile_checked');
    const reconcileUnknown = await adminPost('/api/admin/payments/intents/pi_inconnu/reconcile');
    assert.equal(reconcileUnknown.status, 404);
    assert.equal(reconcileUnknown.body.code, 'intent_not_found');

    // Audit des actions d'administration de l'agrégateur.
    const audit = await adminGet(
      `/api/admin/audit?action=payments.intent.simulate&targetId=${deposit.paymentIntentId}`,
    );
    assert.equal(audit.status, 200);
    // La tentative invalide (400) est également auditée, puis la réussie.
    assert.equal(audit.body.entries.length, 2);
    assert.equal(audit.body.entries[0].statusCode, 400);
    assert.equal(audit.body.entries[0].details.error.code, 'invalid_outcome');
    assert.equal(audit.body.entries[1].statusCode, 200);
    assert.equal(audit.body.entries[1].details.outcome, 'success');
    assert.equal(audit.body.entries[1].details.status, 'succeeded');
    const reconcileAudit = await adminGet(
      `/api/admin/audit?action=payments.reconcile.run&targetId=all`,
    );
    assert.equal(reconcileAudit.status, 200);
    assert.ok(reconcileAudit.body.entries.some((entry) => entry.details.runId === run.body.run.id));
  });
});

// ---------------------------------------------------------------------------
// Agrégateur désactivé, priorité du proxy, mode direct incomplet
// ---------------------------------------------------------------------------

describe('agrégateur interne — sélection par buildServer', () => {
  test('agrégateur désactivé : aucun webhook ni page de paiement, 503 admin', async () => {
    const built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: {},
    });
    const base = await listen(built.server);
    try {
      assert.equal(built.paymentsAggregator, null);
      assert.equal(built.payments, null);

      const health = await call(base, 'GET', '/api/health');
      assert.equal(health.status, 200);
      assert.equal(health.body.payments, 'disabled');

      const admin = await call(base, 'GET', '/api/admin/payments/status', { admin: ADMIN });
      assert.equal(admin.status, 503);
      assert.equal(admin.body.code, 'payments_disabled');

      const webhook = await callWebhook(base, '/webhooks/sandbox', '{}');
      assert.equal(webhook.status, 404);
      assert.equal(webhook.body.code, 'not_found');
      for (const path of ['/api/webhooks/sandbox', '/api/webhooks/orange_money', '/webhooks/mtn_momo']) {
        const res = await callWebhook(base, path, '{}');
        assert.equal(res.status, 404, path);
      }
      // Routes de pages non montées : une requête JSON reçoit 404 (une
      // navigation HTML retombe sur le build web, jamais sur une page de
      // paiement de l'agrégateur).
      for (const path of ['/payment/return', '/payment/cancel', '/sandbox/checkout/WL-DEP-X']) {
        const res = await call(base, 'GET', path);
        assert.equal(res.status, 404, path);
        assert.equal(res.body.code, 'not_found', path);
      }
      const htmlFallback = await callPage(base, 'GET', '/payment/return');
      assert.equal(htmlFallback.text.includes('vérification automatique'), false);
      assert.equal(htmlFallback.text.includes('Paiement de démonstration'), false);

      // Le flux manuel reste intact.
      const user = await registerUser(base, '622400101');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622400101' },
      });
      assert.equal(deposit.status, 200);
      assert.equal(deposit.body.automatic, false);
      assert.equal(deposit.body.paymentStatus, 'manual');
      assert.equal(deposit.body.paymentFallbackReason, undefined);
      assert.ok(deposit.body.payment?.ussdCode);
    } finally {
      await stop(built);
    }
  });

  test('PAYMENTS_SERVICE_URL reste prioritaire sur l’agrégateur interne', async () => {
    const built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: {
        PAYMENTS_SERVICE_URL: 'https://payments.test/api',
        PAYMENTS_SERVICE_TOKEN: 'jeton-service-test',
        PAYMENTS_PROVIDER: 'sandbox',
        PAYMENTS_ALLOW_SANDBOX: '1',
      },
    });
    const base = await listen(built.server);
    try {
      assert.equal(built.paymentsAggregator, null);
      assert.ok(built.payments, 'proxy vers le service Python conservé');
      assert.equal(built.payments.tokenConfigured, true);
      // Les routes webhooks/pages locales ne sont pas montées dans ce mode.
      const webhook = await callWebhook(base, '/webhooks/sandbox', '{}');
      assert.equal(webhook.status, 404);
      const returnJson = await call(base, 'GET', '/payment/return');
      assert.equal(returnJson.status, 404);
      assert.equal(returnJson.body.code, 'not_found');
      const htmlFallback = await callPage(base, 'GET', '/payment/return');
      assert.equal(htmlFallback.text.includes('vérification automatique'), false);
    } finally {
      await stop(built);
    }
  });

  test('mode direct incomplet : repli Mobile Money manuel avec motif explicite', async () => {
    const built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: {
        PAYMENTS_PROVIDER: 'direct',
        PAYMENTS_PUBLIC_URL: 'https://backend.test',
        PAYMENTS_DISABLE_SCHEDULER: '1',
      },
    });
    const base = await listen(built.server);
    try {
      assert.ok(built.paymentsAggregator);
      const health = await call(base, 'GET', '/api/health');
      assert.equal(health.body.payments, 'configured');

      const status = await call(base, 'GET', '/api/admin/payments/status', { admin: ADMIN });
      assert.equal(status.status, 200, JSON.stringify(status.body));
      assert.equal(status.body.provider, 'direct');
      assert.equal(status.body.mode, 'live');
      assert.equal(status.body.ready, false);
      assert.equal(status.body.providerConfigured, false);
      assert.deepEqual(status.body.configErrors, []);
      assert.equal(status.body.payoutConfigured, false);
      assert.ok(status.body.providerMissing.includes('Orange: ORANGE_CLIENT_ID'));
      assert.ok(status.body.providerMissing.includes('Orange: ORANGE_WEBHOOK_SECRET'));
      assert.ok(status.body.providerMissing.includes('MTN: MTN_MOMO_SUBSCRIPTION_KEY'));
      assert.equal(status.body.channels.orange_money.configured, false);
      assert.equal(status.body.channels.mtn_momo.configured, false);
      // Aucun secret ni identifiant n'est exposé.
      assert.equal(JSON.stringify(status.body).includes('ORANGE_CLIENT_SECRET='), false);

      const user = await registerUser(base, '622400201');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622400201' },
      });
      assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
      assert.equal(deposit.body.automatic, false);
      assert.equal(deposit.body.paymentStatus, 'manual');
      assert.equal(deposit.body.paymentUrl, null);
      assert.equal(deposit.body.paymentIntentId, null);
      assert.equal(deposit.body.paymentFallbackReason, 'provider_not_configured');
      assert.ok(deposit.body.payment?.ussdCode);
      assert.equal(deposit.body.newBalanceGNF, 0);

      // Crédit manuel puis retrait : pas de décaissement automatique possible.
      const confirmed = await call(
        base,
        'POST',
        `/api/admin/transactions/${deposit.body.transactionId}/confirm`,
        { admin: ADMIN },
      );
      assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));
      const withdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
        token: user.token,
        body: { amountGNF: 20000, phoneNumber: '622400201' },
      });
      assert.equal(withdrawal.status, 200, JSON.stringify(withdrawal.body));
      assert.equal(withdrawal.body.automatic, false);
      assert.equal(withdrawal.body.paymentStatus, 'manual');
      assert.equal(withdrawal.body.paymentFallbackReason, 'provider_not_configured');
      assert.equal(withdrawal.body.newBalanceGNF, 30000);

      // Aucune intention n'a été créée côté agrégateur.
      const intents = await call(base, 'GET', '/api/admin/payments/intents', { admin: ADMIN });
      assert.equal(intents.status, 200);
      assert.equal(intents.body.total, 0);
    } finally {
      await stop(built);
    }
  });

  test('PAYMENTS_PROVIDER=comptwapay sans service Python : erreur de configuration explicite', async () => {
    const built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: {
        PAYMENTS_PROVIDER: 'comptwapay',
        PAYMENTS_PUBLIC_URL: 'https://backend.test',
        PAYMENTS_DISABLE_SCHEDULER: '1',
      },
    });
    const base = await listen(built.server);
    try {
      assert.ok(built.paymentsAggregator);
      const status = await call(base, 'GET', '/api/admin/payments/status', { admin: ADMIN });
      assert.equal(status.status, 200, JSON.stringify(status.body));
      assert.equal(status.body.provider, 'comptwapay');
      assert.equal(status.body.ready, false);
      assert.equal(status.body.providerConfigured, false);
      assert.deepEqual(status.body.providerMissing, ['PAYMENTS_PROVIDER (comptwapay)']);
      assert.equal(status.body.configErrors.length, 1);
      assert.match(
        status.body.configErrors[0],
        /PAYMENTS_PROVIDER=comptwapay nécessite le service Python paiements\/ \(PAYMENTS_SERVICE_URL\)/,
      );

      const user = await registerUser(base, '622400301');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622400301' },
      });
      assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
      assert.equal(deposit.body.automatic, false);
      assert.equal(deposit.body.paymentStatus, 'manual');
      assert.equal(deposit.body.paymentFallbackReason, 'provider_not_configured');
    } finally {
      await stop(built);
    }
  });
});
