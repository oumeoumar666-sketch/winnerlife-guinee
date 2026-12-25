'use strict';

// Tests HTTP de l'intégration de l'agrégateur de paiements (service Python
// `payments/`) : flux manuel de secours quand le service est absent, relais
// des routes d'administration, routes internes signées, et dépôts/retraits
// automatiques avec un faux service amont.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const { buildServer } = require('../server');
const {
  createPaymentsProxy,
  normalizePaymentsBaseUrl,
} = require('../src/payments_proxy');

const ADMIN = 'jeton-admin-paiements-test';
const SERVICE_TOKEN = 'jeton-service-paiements-test';

function createPgMemPool() {
  const { newDb } = require('pg-mem');
  const db = newDb();
  const { Pool } = db.adapters.createPg();
  return new Pool();
}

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

async function registerUser(base, phone) {
  const requested = await call(base, 'POST', '/api/auth/request-code', { body: { phone } });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  assert.ok(requested.body.devCode, 'le code doit être exposé en mode test');
  const verified = await call(base, 'POST', '/api/auth/verify-code', {
    body: { phone, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  assert.ok(verified.body.token, 'un jeton doit être émis');
  return verified.body;
}

// --- Service désactivé (PAYMENTS_SERVICE_URL absent) -------------------------

function disabledSuite(name, options) {
  describe(name, () => {
    let built;
    let base;
    let previousUrl;
    let previousToken;

    before(async () => {
      previousUrl = process.env.PAYMENTS_SERVICE_URL;
      previousToken = process.env.PAYMENTS_SERVICE_TOKEN;
      delete process.env.PAYMENTS_SERVICE_URL;
      delete process.env.PAYMENTS_SERVICE_TOKEN;
      built = await buildServer({
        pool: options?.pool ?? null,
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
        rateLimit: false,
      });
      base = await listen(built.server);
    });

    after(async () => {
      await stop(built);
      if (previousUrl === undefined) delete process.env.PAYMENTS_SERVICE_URL;
      else process.env.PAYMENTS_SERVICE_URL = previousUrl;
      if (previousToken === undefined) delete process.env.PAYMENTS_SERVICE_TOKEN;
      else process.env.PAYMENTS_SERVICE_TOKEN = previousToken;
    });

    test('dépôt et retrait restent en flux Mobile Money manuel', async () => {
      const user = await registerUser(base, '622200001');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622200001' },
      });
      assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
      assert.equal(deposit.body.automatic, false);
      assert.equal(deposit.body.paymentStatus, 'manual');
      assert.equal(deposit.body.paymentUrl, null);
      assert.equal(deposit.body.paymentIntentId, null);
      assert.deepEqual(deposit.body.paymentInstructions, []);
      assert.ok(deposit.body.payment?.ussdCode, 'les instructions manuelles restent fournies');
      assert.equal(deposit.body.status, 'pending');
      assert.equal(deposit.body.newBalanceGNF, 0);

      const health = await call(base, 'GET', '/api/health');
      assert.equal(health.status, 200);
      assert.equal(health.body.payments, 'disabled');

      // Confirmation manuelle par l'administrateur comme avant.
      const confirmed = await call(
        base,
        'POST',
        `/api/admin/transactions/${deposit.body.transactionId}/confirm`,
        { admin: ADMIN },
      );
      assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));
      assert.equal(confirmed.body.newBalanceGNF, 50000);

      const withdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
        token: user.token,
        body: { amountGNF: 20000, phoneNumber: '622200001' },
      });
      assert.equal(withdrawal.status, 200, JSON.stringify(withdrawal.body));
      assert.equal(withdrawal.body.automatic, false);
      assert.equal(withdrawal.body.paymentStatus, 'manual');
      assert.equal(withdrawal.body.newBalanceGNF, 30000);
      assert.equal(withdrawal.body.status, 'pending');
    });

    test('les routes admin des paiements répondent 503 payments_disabled', async () => {
      for (const [method, path] of [
        ['GET', '/api/admin/payments/status'],
        ['GET', '/api/admin/payments/intents'],
        ['GET', '/api/admin/payments/intents/pi_1'],
        ['GET', '/api/admin/payments/reconciliation'],
        ['POST', '/api/admin/payments/reconcile'],
        ['POST', '/api/admin/payments/intents/pi_1/reconcile'],
        ['POST', '/api/admin/payments/intents/pi_1/callback'],
        ['POST', '/api/admin/payments/intents/pi_1/simulate'],
      ]) {
        const res = await call(base, method, path, {
          admin: ADMIN,
          ...(method === 'POST' ? { body: { outcome: 'success' } } : {}),
        });
        assert.equal(res.status, 503, path);
        assert.equal(res.body.code, 'payments_disabled', path);
      }
      // Le jeton administrateur reste exigé avant de révéler la configuration.
      const denied = await call(base, 'GET', '/api/admin/payments/status');
      assert.equal(denied.status, 403);
    });

    test('les routes internes sont fermées sans jeton de service configuré', async () => {
      const res = await call(base, 'GET', '/api/internal/payments/transactions/tx_1', {
        headers: { authorization: 'Bearer quelconque' },
      });
      assert.equal(res.status, 503);
      assert.equal(res.body.code, 'payments_service_disabled');
    });
  });
}

disabledSuite('paiements désactivés — stockage mémoire');
disabledSuite('paiements désactivés — stockage PostgreSQL (pg-mem)', {
  pool: createPgMemPool(),
});

// --- Unités du proxy ---------------------------------------------------------

describe('proxy paiements — normalisation et erreurs', () => {
  test('normalise l’URL du service (retire / et /api final)', () => {
    assert.equal(
      normalizePaymentsBaseUrl('https://winnerlife-payments.onrender.com/api/'),
      'https://winnerlife-payments.onrender.com',
    );
    assert.equal(
      normalizePaymentsBaseUrl('https://winnerlife-payments.onrender.com///'),
      'https://winnerlife-payments.onrender.com',
    );
    assert.equal(normalizePaymentsBaseUrl('   '), null);
    assert.equal(normalizePaymentsBaseUrl(''), null);
  });

  test('signale une URL pointant vers le backend Node', async () => {
    const proxy = createPaymentsProxy({
      baseUrl: 'https://backend.test/api',
      token: SERVICE_TOKEN,
      fetchImpl: async (url) => {
        assert.equal(url, 'https://backend.test/status');
        return new Response(
          JSON.stringify({ success: false, error: 'Route inconnue', code: 'not_found' }),
          { status: 404, headers: { 'content-type': 'application/json' } },
        );
      },
    });
    await assert.rejects(() => proxy.status(), (error) => {
      assert.equal(error.code, 'payments_misconfigured');
      assert.equal(error.httpStatus, 503);
      assert.match(error.message, /PAYMENTS_SERVICE_URL/);
      return true;
    });
  });

  test('traduit une panne réseau en 503 payments_unavailable', async () => {
    const proxy = createPaymentsProxy({
      baseUrl: 'https://payments.test',
      token: SERVICE_TOKEN,
      fetchImpl: async () => {
        throw new TypeError('fetch failed');
      },
    });
    await assert.rejects(() => proxy.status(), (error) => {
      assert.equal(error.code, 'payments_unavailable');
      assert.equal(error.httpStatus, 503);
      return true;
    });
  });

  test('respecte les codes d’erreur du service et n’expose jamais le jeton', async () => {
    const seen = [];
    const proxy = createPaymentsProxy({
      baseUrl: 'https://payments.test',
      token: SERVICE_TOKEN,
      fetchImpl: async (url, options) => {
        seen.push({ url, options });
        if (url.endsWith('/intents/pi_absent')) {
          return new Response(
            JSON.stringify({ success: false, code: 'intent_not_found', error: 'Intention inconnue' }),
            { status: 404, headers: { 'content-type': 'application/json' } },
          );
        }
        if (url.endsWith('/intents/pi_ko')) {
          return new Response(
            JSON.stringify({ success: false, code: 'provider_not_configured', error: 'Configuration incomplète' }),
            { status: 503, headers: { 'content-type': 'application/json' } },
          );
        }
        return new Response(JSON.stringify({ success: false, detail: 'boom' }), {
          status: 500,
          headers: { 'content-type': 'application/json' },
        });
      },
    });
    await assert.rejects(() => proxy.getIntent('pi_absent'), (error) => {
      assert.equal(error.code, 'intent_not_found');
      assert.equal(error.httpStatus, 404);
      return true;
    });
    await assert.rejects(() => proxy.createDeposit({ transactionId: 'tx_1' }), (error) => {
      assert.equal(error.httpStatus, 502);
      assert.equal(error.message, 'boom');
      return true;
    });
    await assert.rejects(() => proxy.getIntent('pi_ko'), (error) => {
      assert.equal(error.code, 'provider_not_configured');
      assert.equal(error.httpStatus, 503);
      return true;
    });
    assert.equal(seen[0].options.headers.authorization, `Bearer ${SERVICE_TOKEN}`);

    const unauthenticated = createPaymentsProxy({
      baseUrl: 'https://payments.test',
      fetchImpl: async (_url, options) => {
        assert.equal(options.headers.authorization, undefined);
        return new Response(JSON.stringify({ success: true }), {
          status: 200,
          headers: { 'content-type': 'application/json' },
        });
      },
    });
    assert.equal(unauthenticated.tokenConfigured, false);
    await unauthenticated.status();
  });
});

// --- Service simulé en amont -------------------------------------------------

const received = [];

function createFakePaymentsService() {
  const intents = new Map();
  let counter = 0;

  const send = (res, status, payload) => {
    res.writeHead(status, { 'content-type': 'application/json' });
    res.end(JSON.stringify(payload));
  };

  const intentFrom = (txId, kind, body, status, extra = {}) => ({
    id: kind === 'deposit' ? `pi_dep_${txId}` : `pi_wdr_${txId}`,
    reference: kind === 'deposit' ? `WL-DEP-${txId}` : `WL-WDR-${txId}`,
    transactionId: txId,
    userId: body.userId ?? null,
    kind,
    amountGNF: Number(body.amountGNF),
    currency: 'GNF',
    phoneNumber: body.phoneNumber ?? null,
    operator: body.operator ?? 'Orange Money',
    provider: 'sandbox',
    status,
    paymentUrl: kind === 'deposit' ? `https://payments.test/sandbox/checkout/WL-DEP-${txId}?token=abc` : null,
    expiresAt: kind === 'deposit' ? '2026-12-22T12:30:00.000Z' : null,
    callbackStatus: 'none',
    callbackAttempts: 0,
    callbackLastError: null,
    failureCode: null,
    failureMessage: null,
    instructions: kind === 'deposit' ? ['Ouvrez la page de paiement sécurisée'] : [],
    ...extra,
  });

  const server = http.createServer((req, res) => {
    let raw = '';
    req.on('data', (chunk) => {
      raw += chunk;
    });
    req.on('end', () => {
      let body = null;
      try {
        body = raw ? JSON.parse(raw) : null;
      } catch {
        body = raw;
      }
      received.push({
        method: req.method,
        url: req.url,
        authorization: req.headers.authorization ?? null,
        adminToken: req.headers['x-admin-token'] ?? null,
        body,
      });
      if (req.headers.authorization !== `Bearer ${SERVICE_TOKEN}`) {
        return send(res, 401, {
          success: false,
          code: 'unauthorized',
          error: 'Jeton de service paiements invalide ou absent',
        });
      }
      const [path, query = ''] = req.url.split('?');

      if (path === '/status' && req.method === 'GET') {
        return send(res, 200, {
          success: true,
          ready: true,
          provider: 'sandbox',
          mode: 'sandbox',
          counts: { byStatus: { pending: 2 }, webhooks: { invalid: 0 } },
          float: { availableGNF: 10_000_000, source: 'sandbox' },
        });
      }

      if (path === '/deposits' && req.method === 'POST') {
        if (Number(body.amountGNF) === 33333) {
          return send(res, 503, {
            success: false,
            code: 'provider_not_configured',
            error: 'Configuration Orange Money incomplète',
            providerMissing: ['ORANGE_CLIENT_ID'],
          });
        }
        if (Number(body.amountGNF) === 44444) {
          return send(res, 500, { detail: 'boom' });
        }
        const txId = body.transactionId;
        const existing = intents.get(txId);
        if (existing) {
          return send(res, 200, { success: true, duplicated: true, intent: existing });
        }
        const intent = intentFrom(txId, 'deposit', body, 'pending');
        intents.set(txId, intent);
        return send(res, 200, { success: true, duplicated: false, intent });
      }

      if (path === '/withdrawals' && req.method === 'POST') {
        const txId = body.transactionId;
        const intent = intentFrom(txId, 'withdrawal', body, 'processing');
        intents.set(txId, intent);
        return send(res, 200, { success: true, duplicated: false, intent });
      }

      if (path === '/intents' && req.method === 'GET') {
        return send(res, 200, {
          success: true,
          intents: [{ id: 'pi_dep_1', reference: 'WL-DEP-1', status: 'pending' }],
          total: 1,
          limit: 20,
          offset: 0,
          query,
          counter: ++counter,
        });
      }

      if (path === '/reconcile' && req.method === 'POST') {
        return send(res, 200, {
          success: true,
          run: { id: 'run_1', checked: 3, updated: 1, manualReview: 0, errors: 0 },
        });
      }

      if (path === '/reconciliation' && req.method === 'GET') {
        return send(res, 200, {
          success: true,
          runs: [{ id: 'run_1', checked: 3, updated: 1, manualReview: 0, errors: 0 }],
          query,
        });
      }

      const match = path.match(/^\/intents\/([^/]+)(?:\/(reconcile|callback|simulate))?$/);
      if (match) {
        const intentId = decodeURIComponent(match[1]);
        const action = match[2] ?? null;
        const found = [...intents.values()].find((item) => item.id === intentId);
        if (!found) {
          return send(res, 404, {
            success: false,
            code: 'intent_not_found',
            error: 'Intention de paiement inconnue',
          });
        }
        if (!action && req.method === 'GET') {
          return send(res, 200, { success: true, intent: found });
        }
        if (action === 'reconcile' && req.method === 'POST') {
          return send(res, 200, {
            success: true,
            intent: { ...found, status: 'succeeded', callbackStatus: 'delivered' },
          });
        }
        if (action === 'callback' && req.method === 'POST') {
          return send(res, 200, {
            success: true,
            intent: { ...found, callbackStatus: 'delivered', callbackAttempts: 2 },
          });
        }
        if (action === 'simulate' && req.method === 'POST') {
          if (!body || !['success', 'failed', 'pending'].includes(body.outcome)) {
            return send(res, 400, {
              success: false,
              code: 'invalid_outcome',
              error: 'Résultat de simulation invalide',
            });
          }
          return send(res, 200, {
            success: true,
            result: body.outcome === 'success' ? 'succeeded' : body.outcome,
            intent: {
              ...found,
              status: body.outcome === 'success' ? 'succeeded' : 'failed',
              callbackStatus: 'delivered',
            },
          });
        }
      }

      return send(res, 404, { success: false, code: 'not_found', error: 'Route inconnue' });
    });
  });

  return { server, intents };
}

// --- Service actif -----------------------------------------------------------

function activeSuite(name, options) {
  describe(name, () => {
    let built;
    let base;

    before(async () => {
      built = await buildServer({
        pool: options?.pool ?? null,
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
        rateLimit: false,
      });
      base = await listen(built.server);
    });

    after(async () => stop(built));

    test('dépôt automatique puis confirmation interne crédite une seule fois', async () => {
      const user = await registerUser(base, '622300001');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        headers: { 'idempotency-key': 'depot-auto-622300001' },
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622300001' },
      });
      assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
      assert.equal(deposit.body.automatic, true);
      assert.equal(deposit.body.status, 'pending');
      assert.equal(deposit.body.paymentStatus, 'pending');
      assert.equal(deposit.body.paymentProvider, 'sandbox');
      assert.equal(deposit.body.paymentIntentId, `pi_dep_${deposit.body.transactionId}`);
      assert.equal(deposit.body.paymentReference, `WL-DEP-${deposit.body.transactionId}`);
      assert.match(deposit.body.paymentUrl, /^https:\/\/payments\.test\/sandbox\/checkout\//);
      assert.ok(Array.isArray(deposit.body.paymentInstructions));
      assert.equal(deposit.body.paymentInstructions.length, 1);
      assert.equal(deposit.body.paymentError, null);
      assert.equal(deposit.body.newBalanceGNF, 0, 'aucun crédit avant validation opérateur');
      assert.equal(deposit.body.paymentFallbackReason, undefined);

      const health = await call(base, 'GET', '/api/health');
      assert.equal(health.status, 200);
      assert.equal(health.body.payments, 'configured');

      const creation = received.find(
        (entry) =>
          entry.url === '/deposits' &&
          entry.body &&
          entry.body.transactionId === deposit.body.transactionId,
      );
      assert.ok(creation, 'le backend doit appeler POST /deposits');
      assert.equal(creation.authorization, `Bearer ${SERVICE_TOKEN}`);
      assert.equal(creation.adminToken, null);
      assert.equal(creation.body.userId, user.userId);
      assert.equal(creation.body.amountGNF, 50000);
      assert.equal(creation.body.currency, 'GNF');
      assert.equal(creation.body.operator, 'Orange Money');
      assert.equal(creation.body.phoneNumber, '622300001');

      // Rejeu idempotent du dépôt : même transaction, même intention.
      const replay = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        headers: { 'idempotency-key': 'depot-auto-622300001' },
        body: { amountGNF: 50000, operator: 'Orange Money', phoneNumber: '622300001' },
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.paymentIntentId, deposit.body.paymentIntentId);

      // Lecture interne : exige le jeton de service.
      const noToken = await call(
        base,
        'GET',
        `/api/internal/payments/transactions/${deposit.body.transactionId}`,
      );
      assert.equal(noToken.status, 401);
      const wrongToken = await call(
        base,
        'GET',
        `/api/internal/payments/transactions/${deposit.body.transactionId}`,
        { headers: { authorization: 'Bearer mauvais' } },
      );
      assert.equal(wrongToken.status, 401);
      const internal = await call(
        base,
        'GET',
        `/api/internal/payments/transactions/${deposit.body.transactionId}`,
        { headers: { authorization: `Bearer ${SERVICE_TOKEN}` } },
      );
      assert.equal(internal.status, 200, JSON.stringify(internal.body));
      assert.equal(internal.body.transaction.id, deposit.body.transactionId);
      assert.equal(internal.body.transaction.kind, 'deposit');
      assert.equal(internal.body.transaction.status, 'pending');
      assert.equal(internal.body.transaction.amountGNF, 50000);
      assert.equal(internal.body.transaction.userId, user.userId);
      assert.equal(internal.body.transaction.phoneNumber, '622300001');

      const unknown = await call(base, 'GET', '/api/internal/payments/transactions/tx_inconnu', {
        headers: { authorization: `Bearer ${SERVICE_TOKEN}` },
      });
      assert.equal(unknown.status, 404);
      assert.equal(unknown.body.code, 'transaction_not_found');

      // Confirmation interne : montant ou type incohérents refusés.
      const internalAuth = { authorization: `Bearer ${SERVICE_TOKEN}` };
      const badAmount = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
        {
          headers: internalAuth,
          body: { amountGNF: 40000, kind: 'deposit', intentId: deposit.body.paymentIntentId },
        },
      );
      assert.equal(badAmount.status, 409);
      assert.equal(badAmount.body.code, 'amount_mismatch');
      const badKind = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
        {
          headers: internalAuth,
          body: { amountGNF: 50000, kind: 'withdrawal' },
        },
      );
      assert.equal(badKind.status, 409);
      assert.equal(badKind.body.code, 'kind_mismatch');
      const deniedConfirm = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
        { body: { amountGNF: 50000 } },
      );
      assert.equal(deniedConfirm.status, 401);

      const confirm = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
        {
          headers: internalAuth,
          body: {
            amountGNF: 50000,
            kind: 'deposit',
            intentId: deposit.body.paymentIntentId,
            reference: deposit.body.paymentReference,
            providerRef: 'or-txn-1',
          },
        },
      );
      assert.equal(confirm.status, 200, JSON.stringify(confirm.body));
      assert.equal(confirm.body.duplicated, false);
      assert.equal(confirm.body.transaction.status, 'completed');
      assert.equal(confirm.body.newBalanceGNF, 50000);

      // Rejeu de la confirmation : idempotent, aucun second crédit.
      const replayConfirm = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
        { headers: internalAuth, body: { amountGNF: 50000, kind: 'deposit' } },
      );
      assert.equal(replayConfirm.status, 200);
      assert.equal(replayConfirm.body.duplicated, true);
      assert.equal(replayConfirm.body.newBalanceGNF, 50000);

      // Annuler une transaction déjà confirmée est refusé.
      const cancelConfirmed = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${deposit.body.transactionId}/cancel`,
        { headers: internalAuth, body: { reason: 'trop tard' } },
      );
      assert.equal(cancelConfirmed.status, 409);
      assert.equal(cancelConfirmed.body.code, 'invalid_state');

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, 50000);

      // L'audit conserve la trace des opérations automatiques.
      const audit = await call(
        base,
        'GET',
        `/api/admin/audit?action=transaction.auto_confirm&targetId=${deposit.body.transactionId}`,
        { admin: ADMIN },
      );
      assert.equal(audit.status, 200, JSON.stringify(audit.body));
      assert.ok(audit.body.entries.some((entry) => entry.details?.duplicated === false));
      assert.ok(audit.body.entries.some((entry) => entry.details?.duplicated === true));
      assert.ok(audit.body.entries.every((entry) => entry.actor === 'Agrégateur de paiements'));
    });

    test('retrait automatique puis annulation interne rembourse le joueur', async () => {
      const user = await registerUser(base, '622300002');
      // Crédit manuel préalable.
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 60000, operator: 'Orange Money', phoneNumber: '622300002' },
      });
      const confirmed = await call(
        base,
        'POST',
        `/api/admin/transactions/${deposit.body.transactionId}/confirm`,
        { admin: ADMIN },
      );
      assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));

      const withdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
        token: user.token,
        body: { amountGNF: 25000, phoneNumber: '622300002' },
      });
      assert.equal(withdrawal.status, 200, JSON.stringify(withdrawal.body));
      assert.equal(withdrawal.body.automatic, true);
      assert.equal(withdrawal.body.paymentStatus, 'processing');
      assert.equal(withdrawal.body.paymentProvider, 'sandbox');
      assert.equal(withdrawal.body.paymentIntentId, `pi_wdr_${withdrawal.body.transactionId}`);
      assert.equal(withdrawal.body.paymentReference, `WL-WDR-${withdrawal.body.transactionId}`);
      assert.equal(withdrawal.body.newBalanceGNF, 35000, 'les fonds restent retenus');
      assert.equal(withdrawal.body.status, 'pending');
      assert.equal(withdrawal.body.paymentUrl, undefined);

      const creation = received.find(
        (entry) =>
          entry.url === '/withdrawals' &&
          entry.body &&
          entry.body.transactionId === withdrawal.body.transactionId,
      );
      assert.ok(creation, 'le backend doit appeler POST /withdrawals');
      assert.equal(creation.authorization, `Bearer ${SERVICE_TOKEN}`);
      assert.equal(creation.body.amountGNF, 25000);
      assert.equal(creation.body.currency, 'GNF');
      assert.equal(creation.body.phoneNumber, '622300002');

      const internalAuth = { authorization: `Bearer ${SERVICE_TOKEN}` };
      // Une confirmation avec un mauvais type est refusée avant tout crédit.
      const mismatch = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${withdrawal.body.transactionId}/confirm`,
        { headers: internalAuth, body: { kind: 'deposit', amountGNF: 25000 } },
      );
      assert.equal(mismatch.status, 409);
      assert.equal(mismatch.body.code, 'kind_mismatch');

      const cancel = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${withdrawal.body.transactionId}/cancel`,
        {
          headers: internalAuth,
          body: {
            kind: 'withdrawal',
            amountGNF: 25000,
            reason: 'Refus opérateur',
            intentId: withdrawal.body.paymentIntentId,
          },
        },
      );
      assert.equal(cancel.status, 200, JSON.stringify(cancel.body));
      assert.equal(cancel.body.duplicated, false);
      assert.equal(cancel.body.transaction.status, 'cancelled');
      assert.equal(cancel.body.newBalanceGNF, 60000, 'le montant retenu est recrédité');

      const replayCancel = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${withdrawal.body.transactionId}/cancel`,
        { headers: internalAuth, body: { kind: 'withdrawal', amountGNF: 25000 } },
      );
      assert.equal(replayCancel.status, 200);
      assert.equal(replayCancel.body.duplicated, true);
      assert.equal(replayCancel.body.newBalanceGNF, 60000, 'pas de double remboursement');

      const confirmCancelled = await call(
        base,
        'POST',
        `/api/internal/payments/transactions/${withdrawal.body.transactionId}/confirm`,
        { headers: internalAuth, body: { kind: 'withdrawal', amountGNF: 25000 } },
      );
      assert.equal(confirmCancelled.status, 409);
      assert.equal(confirmCancelled.body.code, 'invalid_state');

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, 60000);
    });

    test('repli manuel si la passerelle refuse ou si le service est en panne', async () => {
      const user = await registerUser(base, '622300003');
      const unavailable = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 33333, operator: 'Orange Money', phoneNumber: '622300003' },
      });
      assert.equal(unavailable.status, 200, JSON.stringify(unavailable.body));
      assert.equal(unavailable.body.automatic, false);
      assert.equal(unavailable.body.paymentStatus, 'manual');
      assert.equal(unavailable.body.paymentFallbackReason, 'provider_not_configured');
      assert.ok(unavailable.body.payment?.ussdCode, 'les instructions manuelles sont fournies');
      assert.equal(unavailable.body.status, 'pending');

      const broken = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 44444, operator: 'Orange Money', phoneNumber: '622300003' },
      });
      assert.equal(broken.status, 200, JSON.stringify(broken.body));
      assert.equal(broken.body.automatic, false);
      assert.equal(broken.body.paymentStatus, 'manual');
      assert.equal(broken.body.paymentFallbackReason, 'payments_error');
      assert.ok(broken.body.payment?.ussdCode);
    });

    test('les routes admin relaient vers le service avec jeton et audit', async () => {
      const before = received.length;
      for (const [method, path] of [
        ['GET', '/api/admin/payments/status'],
        ['GET', '/api/admin/payments/intents'],
        ['POST', '/api/admin/payments/reconcile'],
      ]) {
        const denied = await call(base, 'GET', '/api/admin/payments/intents');
        assert.equal(denied.status, 403);
        const wrong = await call(base, method, path, {
          admin: 'mauvais-jeton',
          ...(method === 'POST' ? { body: {} } : {}),
        });
        assert.equal(wrong.status, 403);
      }
      assert.equal(received.length, before, 'aucun appel amont sans jeton admin valide');

      const status = await call(base, 'GET', '/api/admin/payments/status', { admin: ADMIN });
      assert.equal(status.status, 200, JSON.stringify(status.body));
      assert.equal(status.body.provider, 'sandbox');
      assert.equal(status.body.float.availableGNF, 10_000_000);
      let last = received[received.length - 1];
      assert.equal(last.method, 'GET');
      assert.equal(last.url, '/status');
      assert.equal(last.authorization, `Bearer ${SERVICE_TOKEN}`);
      assert.equal(last.adminToken, null);
      assert.ok(!JSON.stringify(status.body).includes(SERVICE_TOKEN));

      const listing = await call(
        base,
        'GET',
        '/api/admin/payments/intents?kind=deposit&status=pending&limit=5&inconnu=ignore',
        { admin: ADMIN },
      );
      assert.equal(listing.status, 200, JSON.stringify(listing.body));
      last = received[received.length - 1];
      assert.equal(last.url, '/intents?kind=deposit&status=pending&limit=5');
      assert.equal(listing.body.query, 'kind=deposit&status=pending&limit=5');

      const detail = await call(
        base,
        'GET',
        '/api/admin/payments/intents/pi_dep_introuvable',
        { admin: ADMIN },
      );
      assert.equal(detail.status, 404);
      assert.equal(detail.body.code, 'intent_not_found');

      const reconciled = await call(
        base,
        'POST',
        '/api/admin/payments/intents/pi_dep_introuvable/reconcile',
        { admin: ADMIN, body: {} },
      );
      assert.equal(reconciled.status, 404);
      assert.equal(reconciled.body.code, 'intent_not_found');

      const resendMissing = await call(
        base,
        'POST',
        '/api/admin/payments/intents/pi_absent/callback',
        { admin: ADMIN, body: {} },
      );
      assert.equal(resendMissing.status, 404);

      // Intention réelle créée par un dépôt automatique.
      const user = await registerUser(base, '622300004');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 15000, operator: 'Orange Money', phoneNumber: '622300004' },
      });
      assert.equal(deposit.body.automatic, true, JSON.stringify(deposit.body));
      const intentId = deposit.body.paymentIntentId;

      const intent = await call(base, 'GET', `/api/admin/payments/intents/${intentId}`, {
        admin: ADMIN,
      });
      assert.equal(intent.status, 200, JSON.stringify(intent.body));
      assert.equal(intent.body.intent.transactionId, deposit.body.transactionId);
      assert.equal(intent.body.intent.status, 'pending');

      const reconcile = await call(
        base,
        'POST',
        `/api/admin/payments/intents/${intentId}/reconcile`,
        { admin: ADMIN, body: {} },
      );
      assert.equal(reconcile.status, 200, JSON.stringify(reconcile.body));
      const lastReconcile = received[received.length - 1];
      assert.equal(lastReconcile.url, `/intents/${intentId}/reconcile`);

      const callback = await call(
        base,
        'POST',
        `/api/admin/payments/intents/${intentId}/callback`,
        { admin: ADMIN, body: {} },
      );
      assert.equal(callback.status, 200, JSON.stringify(callback.body));
      assert.equal(callback.body.intent.callbackStatus, 'delivered');
      assert.equal(received[received.length - 1].url, `/intents/${intentId}/callback`);

      const invalidSimulation = await call(
        base,
        'POST',
        `/api/admin/payments/intents/${intentId}/simulate`,
        { admin: ADMIN, body: { outcome: 'peut-etre' } },
      );
      assert.equal(invalidSimulation.status, 400, JSON.stringify(invalidSimulation.body));
      assert.equal(invalidSimulation.body.code, 'invalid_outcome');

      const simulate = await call(
        base,
        'POST',
        `/api/admin/payments/intents/${intentId}/simulate`,
        { admin: ADMIN, body: { outcome: 'success' } },
      );
      assert.equal(simulate.status, 200, JSON.stringify(simulate.body));
      assert.equal(simulate.body.result, 'succeeded');
      const lastSimulate = received[received.length - 1];
      assert.equal(lastSimulate.url, `/intents/${intentId}/simulate`);
      assert.deepEqual(lastSimulate.body, { outcome: 'success' });

      const run = await call(base, 'POST', '/api/admin/payments/reconcile', {
        admin: ADMIN,
        body: {},
      });
      assert.equal(run.status, 200, JSON.stringify(run.body));
      assert.equal(run.body.run.checked, 3);
      assert.equal(received[received.length - 1].url, '/reconcile');

      const runs = await call(base, 'GET', '/api/admin/payments/reconciliation?limit=8', {
        admin: ADMIN,
      });
      assert.equal(runs.status, 200, JSON.stringify(runs.body));
      assert.equal(runs.body.runs[0].id, 'run_1');
      assert.equal(received[received.length - 1].url, '/reconciliation?limit=8');

      // Traces d'audit des actions d'administration.
      const expected = [
        ['payments.intent.reconcile', `pi_dep_${deposit.body.transactionId}`],
        ['payments.callback.resend', `pi_dep_${deposit.body.transactionId}`],
        ['payments.intent.simulate', `pi_dep_${deposit.body.transactionId}`],
        ['payments.reconcile.run', 'all'],
      ];
      for (const [action, targetId] of expected) {
        const audit = await call(
          base,
          'GET',
          `/api/admin/audit?action=${action}&targetId=${encodeURIComponent(targetId)}`,
          { admin: ADMIN },
        );
        assert.equal(audit.status, 200, JSON.stringify(audit.body));
        assert.ok(
          audit.body.entries.some((entry) => entry.action === action && entry.targetId === targetId),
          `entrée d'audit ${action}`,
        );
      }
    });

    test('les rappels internes aboutissent même pendant la maintenance', async () => {
      const user = await registerUser(base, '622300005');
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: user.token,
        body: { amountGNF: 12000, operator: 'Orange Money', phoneNumber: '622300005' },
      });
      assert.equal(deposit.body.automatic, true, JSON.stringify(deposit.body));

      const enabled = await call(base, 'PUT', '/api/admin/settings', {
        admin: ADMIN,
        body: { maintenanceEnabled: true, maintenanceMessage: 'Maintenance paiements test' },
      });
      assert.equal(enabled.status, 200, JSON.stringify(enabled.body));
      assert.equal(enabled.body.settings.maintenanceEnabled, true);
      try {
        const blocked = await call(base, 'POST', '/api/wallet/deposit', {
          token: user.token,
          body: { amountGNF: 5000, operator: 'Orange Money' },
        });
        assert.equal(blocked.status, 503);
        assert.equal(blocked.body.code, 'maintenance');

        const confirmed = await call(
          base,
          'POST',
          `/api/internal/payments/transactions/${deposit.body.transactionId}/confirm`,
          {
            headers: { authorization: `Bearer ${SERVICE_TOKEN}` },
            body: { kind: 'deposit', amountGNF: 12000 },
          },
        );
        assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));
        assert.equal(confirmed.body.transaction.status, 'completed');
        assert.equal(confirmed.body.newBalanceGNF, 12000);
      } finally {
        const disabled = await call(base, 'PUT', '/api/admin/settings', {
          admin: ADMIN,
          body: { maintenanceEnabled: false },
        });
        assert.equal(disabled.status, 200, JSON.stringify(disabled.body));
      }
    });
  });
}

describe('agrégateur de paiements — proxy vers le service Python simulé', () => {
  let upstream;
  let upstreamBase;
  let previousUrl;
  let previousToken;

  before(async () => {
    previousUrl = process.env.PAYMENTS_SERVICE_URL;
    previousToken = process.env.PAYMENTS_SERVICE_TOKEN;
    upstream = createFakePaymentsService().server;
    upstreamBase = await listen(upstream);
    // URL volontairement suffixée /api pour vérifier la normalisation.
    process.env.PAYMENTS_SERVICE_URL = `${upstreamBase}/api/`;
    process.env.PAYMENTS_SERVICE_TOKEN = SERVICE_TOKEN;
    received.length = 0;
  });

  after(async () => {
    await new Promise((resolve) => upstream.close(resolve));
    if (previousUrl === undefined) delete process.env.PAYMENTS_SERVICE_URL;
    else process.env.PAYMENTS_SERVICE_URL = previousUrl;
    if (previousToken === undefined) delete process.env.PAYMENTS_SERVICE_TOKEN;
    else process.env.PAYMENTS_SERVICE_TOKEN = previousToken;
  });

  activeSuite('stockage mémoire');
  activeSuite('stockage PostgreSQL (pg-mem)', { pool: createPgMemPool() });
});
