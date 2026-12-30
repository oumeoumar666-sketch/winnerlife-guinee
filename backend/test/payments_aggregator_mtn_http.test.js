'use strict';

// Test HTTP de bout en bout du mode « direct » avec MTN MoMo : le backend
// construit par buildServer appelle un faux serveur MTN local (API Collections
// simulée via MTN_MOMO_BASE_URL), un webhook non signé déclenche une
// consultation officielle du statut, et seul un statut SUCCESSFUL confirmé
// avec montant + devise crédite le portefeuille. Orange Money, non configuré,
// retombe en flux Mobile Money manuel.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-agregateur-mtn-http';
const MTN_SUB_KEY = 'mtn-sub-key-http-test';
const MTN_API_USER = 'mtn-user-http-test';
const MTN_API_KEY = 'mtn-key-http-test';

// ---------------------------------------------------------------------------
// Faux serveur MTN MoMo (API Collections)
// ---------------------------------------------------------------------------

function createFakeMtn() {
  const state = {
    statusHttp: 200,
    statusPayload: { status: 'PENDING' },
    statusCalls: 0,
    tokenCalls: 0,
    requestTopUps: [],
    statusRequests: [],
    problems: [],
  };

  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (chunk) => chunks.push(chunk));
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8');
      let body = null;
      try {
        body = raw ? JSON.parse(raw) : null;
      } catch {
        body = raw;
      }
      const send = (status, payload) => {
        if (payload === undefined) {
          res.writeHead(status);
          return res.end();
        }
        res.writeHead(status, { 'content-type': 'application/json' });
        return res.end(JSON.stringify(payload));
      };
      const expectedBasic = Buffer.from(`${MTN_API_USER}:${MTN_API_KEY}`, 'utf8').toString(
        'base64',
      );
      const hasSubscriptionKey =
        req.headers['ocp-apim-subscription-key'] === MTN_SUB_KEY;
      if (!hasSubscriptionKey) state.problems.push('clé d’abonnement absente ou invalide');

      if (req.method === 'POST' && req.url === '/collection/token/') {
        state.tokenCalls += 1;
        if (req.headers.authorization !== `Basic ${expectedBasic}`) {
          state.problems.push('authentification Basic invalide');
          return send(401, { message: 'identifiants refusés' });
        }
        return send(200, { access_token: 'fake-mtn-token', expires_in: 3600 });
      }

      if (req.method === 'POST' && req.url === '/collection/v1_0/requesttopay') {
        if (req.headers.authorization !== 'Bearer fake-mtn-token') {
          state.problems.push('jeton Bearer invalide sur requesttopay');
          return send(401, { message: 'jeton refusé' });
        }
        state.requestTopUps.push({
          referenceId: req.headers['x-reference-id'] ?? null,
          callbackUrl: req.headers['x-callback-url'] ?? null,
          targetEnvironment: req.headers['x-target-environment'] ?? null,
          body,
        });
        return send(202);
      }

      const statusMatch = req.url.match(
        /^\/collection\/v1_0\/requesttopay\/([^/?]+)$/,
      );
      if (req.method === 'GET' && statusMatch) {
        if (req.headers.authorization !== 'Bearer fake-mtn-token') {
          state.problems.push('jeton Bearer invalide sur consultation');
          return send(401, { message: 'jeton refusé' });
        }
        state.statusCalls += 1;
        state.statusRequests.push(decodeURIComponent(statusMatch[1]));
        return send(state.statusHttp, state.statusPayload);
      }

      return send(404, { message: 'route MTN inconnue' });
    });
  });

  return { server, state };
}

// ---------------------------------------------------------------------------
// Outils HTTP
// ---------------------------------------------------------------------------

async function listen(server) {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return `http://127.0.0.1:${server.address().port}`;
}

async function stopHttp(server) {
  await new Promise((resolve) => server.close(resolve));
}

async function stop(built) {
  built.io.close();
  await stopHttp(built.server);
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

async function postWebhook(base, path, payload) {
  const response = await fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: typeof payload === 'string' ? payload : JSON.stringify(payload),
  });
  const body = await response.json().catch(() => ({}));
  return { status: response.status, body };
}

async function putWebhook(base, path, payload) {
  const response = await fetch(`${base}${path}`, {
    method: 'PUT',
    headers: { 'content-type': 'application/json' },
    body: typeof payload === 'string' ? payload : JSON.stringify(payload),
  });
  const body = await response.json().catch(() => ({}));
  return { status: response.status, body };
}

async function registerUser(base, phone) {
  const requested = await call(base, 'POST', '/api/auth/request-code', { body: { phone } });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  const verified = await call(base, 'POST', '/api/auth/verify-code', {
    body: { phone, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  return verified.body;
}

async function walletBalance(base, user) {
  const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, { token: user.token });
  assert.equal(wallet.status, 200, JSON.stringify(wallet.body));
  return wallet.body.balanceGNF;
}

// ---------------------------------------------------------------------------
// Suite
// ---------------------------------------------------------------------------

describe('agrégateur interne — HTTP direct MTN MoMo (faux serveur opérateur)', () => {
  let fakeMtn;
  let mtnBase;
  let built;
  let base;

  const adminGet = (path) => call(base, 'GET', path, { admin: ADMIN });
  const adminPost = (path, body = {}) => call(base, 'POST', path, { admin: ADMIN, body });

  before(async () => {
    fakeMtn = createFakeMtn();
    mtnBase = await listen(fakeMtn.server);
    built = await buildServer({
      pool: null,
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
      rateLimit: false,
      paymentsEnv: {
        PAYMENTS_PROVIDER: 'direct',
        PAYMENTS_PUBLIC_URL: 'https://backend.test',
        PAYMENTS_DISABLE_SCHEDULER: '1',
        MTN_MOMO_BASE_URL: mtnBase,
        MTN_MOMO_TARGET_ENVIRONMENT: 'sandbox',
        MTN_MOMO_SUBSCRIPTION_KEY: MTN_SUB_KEY,
        MTN_MOMO_API_USER: MTN_API_USER,
        MTN_MOMO_API_KEY: MTN_API_KEY,
      },
    });
    base = await listen(built.server);
  });

  after(async () => {
    await stop(built);
    await stopHttp(fakeMtn.server);
  });

  test('dépôt MTN : webhook non signé revérifié auprès de MTN, crédit unique', async () => {
    assert.equal(fakeMtn.state.problems.length, 0, fakeMtn.state.problems.join(' ; '));
    const user = await registerUser(base, '622500001');

    const deposit = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 45000, operator: 'MTN Mobile Money', phoneNumber: '622500001' },
    });
    assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
    assert.equal(deposit.body.automatic, true);
    assert.equal(deposit.body.status, 'pending');
    assert.equal(deposit.body.paymentStatus, 'pending');
    assert.equal(deposit.body.paymentProvider, 'mtn_momo');
    assert.equal(deposit.body.paymentUrl, null);
    assert.match(deposit.body.paymentIntentId, /^pi_/);
    assert.match(deposit.body.paymentReference, /^WL-DEP-[0-9A-F]{10}$/);
    assert.equal(deposit.body.paymentInstructions.length, 2);
    assert.equal(deposit.body.paymentError, null);
    assert.equal(deposit.body.paymentFallbackReason, undefined);
    assert.equal(deposit.body.newBalanceGNF, 0);

    // Le backend a bien appelé l'API Collections MTN avec les bons paramètres.
    assert.equal(fakeMtn.state.tokenCalls, 1);
    assert.equal(fakeMtn.state.requestTopUps.length, 1);
    const topUp = fakeMtn.state.requestTopUps[0];
    assert.match(topUp.referenceId, /^[0-9a-f-]{36}$/);
    assert.equal(topUp.callbackUrl, 'https://backend.test/webhooks/mtn_momo');
    assert.equal(topUp.targetEnvironment, 'sandbox');
    assert.deepEqual(topUp.body, {
      amount: '45000',
      currency: 'GNF',
      externalId: deposit.body.paymentReference,
      payer: { partyIdType: 'MSISDN', partyId: '+224622500001' },
      payerMessage: 'Dépôt WinnerLife',
      payeeNote: 'Dépôt joueur WinnerLife',
    });

    // Webhook non signé : MTN répond encore PENDING → aucun crédit.
    fakeMtn.state.statusHttp = 200;
    fakeMtn.state.statusPayload = { status: 'PENDING' };
    const webhook = {
      referenceId: topUp.referenceId,
      externalId: deposit.body.paymentReference,
      status: 'SUCCESSFUL',
    };
    const pendingResult = await postWebhook(base, '/webhooks/mtn_momo', webhook);
    assert.equal(pendingResult.status, 200, JSON.stringify(pendingResult.body));
    assert.equal(pendingResult.body.result, 'pending');
    assert.equal(pendingResult.body.intent.status, 'pending');
    assert.equal(pendingResult.body.intent.callbackStatus, 'none');
    assert.equal(await walletBalance(base, user), 0);
    assert.equal((await built.store.getTransaction(deposit.body.transactionId)).status, 'pending');
    assert.equal(fakeMtn.state.statusCalls, 1);
    assert.equal(fakeMtn.state.statusRequests[0], topUp.referenceId);

    // MTN confirme officiellement le paiement (statut + montant + devise).
    fakeMtn.state.statusPayload = {
      status: 'SUCCESSFUL',
      amount: '45000',
      currency: 'GNF',
      financialTransactionId: 'fin-http-1',
    };
    const reconciled = await adminPost(
      `/api/admin/payments/intents/${deposit.body.paymentIntentId}/reconcile`,
    );
    assert.equal(reconciled.status, 200, JSON.stringify(reconciled.body));
    assert.equal(reconciled.body.intent.status, 'succeeded');
    assert.equal(reconciled.body.intent.callbackStatus, 'delivered');
    assert.equal(reconciled.body.intent.callbackAttempts, 1);
    assert.ok(
      reconciled.body.intent.events.some((event) => event.event === 'reconcile_status'),
    );
    assert.ok(
      reconciled.body.intent.events.some(
        (event) => event.event === 'backend_confirmed' && event.data.duplicated === false,
      ),
    );
    assert.equal(await walletBalance(base, user), 45000);
    assert.equal((await built.store.getTransaction(deposit.body.transactionId)).status, 'completed');
    const audit = await built.store.listAdminAudit({ action: 'transaction.auto_confirm' });
    const entry = audit.find((row) => row.targetId === deposit.body.transactionId);
    assert.ok(entry, 'audit de confirmation automatique présent');
    assert.equal(entry.actor, 'Agrégateur de paiements');
    assert.equal(entry.details.amountGNF, 45000);
    assert.equal(entry.details.newBalanceGNF, 45000);

    // Rejeu du webhook : doublon sans nouvel appel MTN ni second crédit.
    const statusCallsBefore = fakeMtn.state.statusCalls;
    const duplicate = await postWebhook(base, '/webhooks/mtn_momo', webhook);
    assert.equal(duplicate.status, 200);
    assert.equal(duplicate.body.duplicate, true);
    assert.equal(duplicate.body.result, 'duplicate');
    assert.equal(fakeMtn.state.statusCalls, statusCallsBefore);
    assert.equal(await walletBalance(base, user), 45000);

    // Statut administrateur : mode direct, canal MTN prêt, Orange en manuel.
    const status = await adminGet('/api/admin/payments/status');
    assert.equal(status.status, 200, JSON.stringify(status.body));
    assert.equal(status.body.provider, 'direct');
    assert.equal(status.body.mode, 'live');
    assert.equal(status.body.ready, true);
    assert.equal(status.body.providerConfigured, true);
    assert.deepEqual(status.body.providerMissing, []);
    assert.deepEqual(status.body.configErrors, []);
    assert.equal(status.body.payoutConfigured, false);
    assert.equal(status.body.float, null);
    assert.equal(status.body.channels.mtn_momo.configured, true);
    assert.equal(status.body.channels.mtn_momo.payoutConfigured, false);
    assert.deepEqual(status.body.channels.mtn_momo.missing, []);
    assert.equal(status.body.channels.orange_money.configured, false);
    assert.equal(status.body.channels.orange_money.payoutConfigured, false);
    assert.ok(status.body.channels.orange_money.missing.includes('ORANGE_CLIENT_ID'));
    assert.equal(JSON.stringify(status.body).includes(MTN_API_KEY), false);
    assert.equal(JSON.stringify(status.body).includes('fake-mtn-token'), false);

    // Rapprochement d'une intention déjà finale : aucun appel opérateur.
    const final = await adminPost(
      `/api/admin/payments/intents/${deposit.body.paymentIntentId}/reconcile`,
    );
    assert.equal(final.status, 200, JSON.stringify(final.body));
    assert.equal(final.body.intent.status, 'succeeded');
    assert.equal(fakeMtn.state.statusCalls, statusCallsBefore);
    assert.equal(fakeMtn.state.problems.length, 0, fakeMtn.state.problems.join(' ; '));
  });

  test('callback MTN en PUT : accepté sur /webhooks et /api/webhooks, crédit après statut officiel', async () => {
    const user = await registerUser(base, '622500004');
    const deposit = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 12000, operator: 'MTN Mobile Money', phoneNumber: '622500004' },
    });
    assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
    assert.equal(deposit.body.automatic, true);
    const topUp = fakeMtn.state.requestTopUps.at(-1);
    const webhook = {
      referenceId: topUp.referenceId,
      externalId: deposit.body.paymentReference,
      status: 'SUCCESSFUL',
    };
    fakeMtn.state.statusHttp = 200;
    fakeMtn.state.statusPayload = {
      status: 'SUCCESSFUL',
      amount: '12000',
      currency: 'GNF',
      financialTransactionId: 'fin-http-put-1',
    };

    // La méthode officielle des callbacks MTN est PUT.
    const result = await putWebhook(base, '/webhooks/mtn_momo', webhook);
    assert.equal(result.status, 200, JSON.stringify(result.body));
    assert.equal(result.body.result, 'succeeded');
    assert.equal(result.body.intent.status, 'succeeded');
    assert.equal(await walletBalance(base, user), 12000);

    // L'alias /api/webhooks/mtn_momo accepte aussi PUT (rejeu idempotent).
    const alias = await putWebhook(base, '/api/webhooks/mtn_momo', webhook);
    assert.equal(alias.status, 200, JSON.stringify(alias.body));
    assert.equal(alias.body.duplicate, true);
    assert.equal(await walletBalance(base, user), 12000);
    assert.equal(fakeMtn.state.problems.length, 0, fakeMtn.state.problems.join(' ; '));
  });

  test('MTN : statut officiel en échec puis rejeu réussi ; montant incohérent isolé', async () => {
    const user = await registerUser(base, '622500002');

    // Dépôt A : la consultation officielle échoue (503 MTN) → lookup_failed.
    const first = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 18000, operator: 'MTN Mobile Money', phoneNumber: '622500002' },
    });
    assert.equal(first.status, 200, JSON.stringify(first.body));
    assert.equal(first.body.automatic, true);
    const topUpA = fakeMtn.state.requestTopUps.at(-1);
    fakeMtn.state.statusHttp = 503;
    fakeMtn.state.statusPayload = { message: 'passerelle MTN indisponible' };
    const webhookA = {
      referenceId: topUpA.referenceId,
      externalId: first.body.paymentReference,
      status: 'SUCCESSFUL',
    };
    const failedLookup = await postWebhook(base, '/webhooks/mtn_momo', webhookA);
    assert.equal(failedLookup.status, 200, JSON.stringify(failedLookup.body));
    assert.equal(failedLookup.body.result, 'lookup_failed');
    assert.equal(failedLookup.body.intent.status, 'pending');
    assert.equal(await walletBalance(base, user), 0);

    // MTN redevient disponible et confirme : le rejeu du webhook crédite.
    fakeMtn.state.statusHttp = 200;
    fakeMtn.state.statusPayload = {
      status: 'SUCCESSFUL',
      amount: '18000',
      currency: 'GNF',
    };
    const replayed = await postWebhook(base, '/webhooks/mtn_momo', webhookA);
    assert.equal(replayed.status, 200, JSON.stringify(replayed.body));
    assert.equal(replayed.body.duplicate, false);
    assert.equal(replayed.body.result, 'succeeded');
    assert.equal(replayed.body.intent.status, 'succeeded');
    assert.equal(replayed.body.intent.callbackStatus, 'delivered');
    assert.equal(await walletBalance(base, user), 18000);

    // Dépôt B : MTN répond SUCCESSFUL mais avec un montant différent → revue
    // manuelle, aucun crédit ; le rapprochement administrateur confirme ensuite.
    const second = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 30000, operator: 'MTN Mobile Money', phoneNumber: '622500002' },
    });
    assert.equal(second.status, 200, JSON.stringify(second.body));
    const topUpB = fakeMtn.state.requestTopUps.at(-1);
    const webhookB = {
      referenceId: topUpB.referenceId,
      externalId: second.body.paymentReference,
      status: 'SUCCESSFUL',
    };
    fakeMtn.state.statusPayload = {
      status: 'SUCCESSFUL',
      amount: '29999',
      currency: 'GNF',
    };
    const mismatch = await postWebhook(base, '/webhooks/mtn_momo', webhookB);
    assert.equal(mismatch.status, 200, JSON.stringify(mismatch.body));
    assert.equal(mismatch.body.result, 'manual_review_amount_mismatch');
    assert.equal(mismatch.body.intent.status, 'manual_review');
    assert.equal(mismatch.body.intent.failureCode, 'amount_mismatch');
    assert.equal(await walletBalance(base, user), 18000);
    assert.equal((await built.store.getTransaction(second.body.transactionId)).status, 'pending');

    fakeMtn.state.statusPayload = {
      status: 'SUCCESSFUL',
      amount: '30000',
      currency: 'GNF',
    };
    const confirmed = await adminPost(
      `/api/admin/payments/intents/${second.body.paymentIntentId}/reconcile`,
    );
    assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));
    assert.equal(confirmed.body.intent.status, 'succeeded');
    assert.equal(confirmed.body.intent.callbackStatus, 'delivered');
    assert.equal(await walletBalance(base, user), 48000);

    // La simulation sandbox n'existe pas en mode direct.
    const simulate = await adminPost(
      `/api/admin/payments/intents/${second.body.paymentIntentId}/simulate`,
      { outcome: 'success' },
    );
    assert.equal(simulate.status, 409);
    assert.equal(simulate.body.code, 'sandbox_only');

    // Les pages sandbox ne sont pas actives en mode direct.
    const sandboxPage = await fetch(`${base}/sandbox/checkout/WL-DEP-X`);
    assert.equal(sandboxPage.status, 404);
    assert.match(await sandboxPage.text(), /Page indisponible/);
  });

  test('opérateur non configuré et retraits : repli Mobile Money manuel explicite', async () => {
    const user = await registerUser(base, '622500003');
    const intentsBefore = (await adminGet('/api/admin/payments/intents')).body.total;

    // Dépôt Orange Money alors que seul MTN est configuré → manuel.
    const orangeDeposit = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622500003' },
    });
    assert.equal(orangeDeposit.status, 200, JSON.stringify(orangeDeposit.body));
    assert.equal(orangeDeposit.body.automatic, false);
    assert.equal(orangeDeposit.body.paymentStatus, 'manual');
    assert.equal(orangeDeposit.body.paymentFallbackReason, 'provider_not_configured');
    assert.equal(orangeDeposit.body.paymentUrl, null);
    assert.equal(orangeDeposit.body.paymentIntentId, null);
    assert.ok(orangeDeposit.body.payment?.ussdCode);
    assert.equal(orangeDeposit.body.newBalanceGNF, 0);

    // Opérateur non géré par l'agrégateur → manuel avec motif dédié.
    const moovDeposit = await call(base, 'POST', '/api/wallet/deposit', {
      token: user.token,
      body: { amountGNF: 10000, operator: 'Moov Money', phoneNumber: '622500003' },
    });
    assert.equal(moovDeposit.status, 200, JSON.stringify(moovDeposit.body));
    assert.equal(moovDeposit.body.automatic, false);
    assert.equal(moovDeposit.body.paymentStatus, 'manual');
    assert.equal(moovDeposit.body.paymentFallbackReason, 'unsupported_operator');

    // Crédit manuel du portefeuille pour tester les retraits.
    const funded = await call(
      base,
      'POST',
      `/api/admin/transactions/${orangeDeposit.body.transactionId}/confirm`,
      { admin: ADMIN },
    );
    assert.equal(funded.status, 200, JSON.stringify(funded.body));
    assert.equal(await walletBalance(base, user), 50000);
    assert.equal((await adminGet('/api/admin/payments/intents')).body.total, intentsBefore);

    // Retrait MTN : pas de décaissement automatique → manuel, fonds retenus.
    const mtnWithdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
      token: user.token,
      body: { amountGNF: 20000, phoneNumber: '622500003', operator: 'MTN Mobile Money' },
    });
    assert.equal(mtnWithdrawal.status, 200, JSON.stringify(mtnWithdrawal.body));
    assert.equal(mtnWithdrawal.body.automatic, false);
    assert.equal(mtnWithdrawal.body.paymentStatus, 'manual');
    assert.equal(mtnWithdrawal.body.paymentFallbackReason, 'payout_not_configured');
    assert.equal(mtnWithdrawal.body.newBalanceGNF, 30000);
    assert.equal(mtnWithdrawal.body.status, 'pending');
    assert.equal(mtnWithdrawal.body.paymentIntentId, null);

    // Retrait Orange (non configuré) → manuel avec motif de configuration.
    const orangeWithdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
      token: user.token,
      body: { amountGNF: 10000, phoneNumber: '622500003', operator: 'Orange Money' },
    });
    assert.equal(orangeWithdrawal.status, 200, JSON.stringify(orangeWithdrawal.body));
    assert.equal(orangeWithdrawal.body.automatic, false);
    assert.equal(orangeWithdrawal.body.paymentStatus, 'manual');
    assert.equal(orangeWithdrawal.body.paymentFallbackReason, 'provider_not_configured');
    assert.equal(orangeWithdrawal.body.newBalanceGNF, 20000);

    // Retrait sans opérateur (application joueur) : Orange non configuré →
    // routé vers MTN → pas de décaissement automatique MTN.
    const defaultWithdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
      token: user.token,
      body: { amountGNF: 5000, phoneNumber: '622500003' },
    });
    assert.equal(defaultWithdrawal.status, 200, JSON.stringify(defaultWithdrawal.body));
    assert.equal(defaultWithdrawal.body.automatic, false);
    assert.equal(defaultWithdrawal.body.paymentStatus, 'manual');
    assert.equal(defaultWithdrawal.body.paymentFallbackReason, 'payout_not_configured');
    assert.equal(defaultWithdrawal.body.newBalanceGNF, 15000);

    // Aucune intention de retrait n'a été créée ; aucune écriture MTN non plus.
    assert.equal((await adminGet('/api/admin/payments/intents')).body.total, intentsBefore);
    assert.equal(
      (await built.store.getTransaction(mtnWithdrawal.body.transactionId)).status,
      'pending',
    );

    // Webhook sandbox rejeté en mode direct (fournisseur inactif).
    const sandboxHook = await postWebhook(base, '/webhooks/sandbox', {});
    assert.equal(sandboxHook.status, 404);
    assert.equal(sandboxHook.body.code, 'unknown_provider');
    assert.equal(fakeMtn.state.problems.length, 0, fakeMtn.state.problems.join(' ; '));
  });
});
