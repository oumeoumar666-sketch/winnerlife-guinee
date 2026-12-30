'use strict';

// Tests de l'agrégateur de paiements en mode « direct » (Orange Money + MTN
// MoMo) et modes mono-opérateur : routage par opérateur, replis manuels 503,
// erreurs fournisseur, webhooks Orange signés (HMAC) et webhooks MTN non
// signés toujours revérifiés auprès de l'API officielle (statut + montant +
// devise). Tous les appels HTTP opérateurs sont simulés (aucun réseau réel).

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const { ApiError } = require('../src/errors');
const { MemoryStore } = require('../src/store');
const { hmacSha256Hex, sha256Hex } = require('../src/payments_provider_base');
const { loadAggregatorConfig } = require('../src/payments_aggregator_config');
const { PaymentAggregator } = require('../src/payments_aggregator');

const T0 = Date.parse('2026-12-25T10:00:00.000Z');

const ORANGE_TOKEN_URL = 'https://api.orange.com/oauth/v3/token';
const ORANGE_COLLECTION_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/webpayment';
const ORANGE_STATUS_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/transactionstatus';
const ORANGE_PAYOUT_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/payout';
const MTN_BASE = 'https://sandbox.momodeveloper.mtn.com';

const ORANGE_CREDS = {
  ORANGE_CLIENT_ID: 'orange-client-id-test',
  ORANGE_CLIENT_SECRET: 'orange-client-secret-test',
  ORANGE_MERCHANT_KEY: 'orange-merchant-key-test',
  ORANGE_WEBHOOK_SECRET: 'orange-webhook-secret-test',
};

const MTN_CREDS = {
  MTN_MOMO_SUBSCRIPTION_KEY: 'mtn-sub-key-test',
  MTN_MOMO_API_USER: 'mtn-api-user-test',
  MTN_MOMO_API_KEY: 'mtn-api-key-test',
};

const DIRECT_ENV = {
  PAYMENTS_PROVIDER: 'direct',
  PAYMENTS_PUBLIC_URL: 'https://backend.test',
  PAYMENTS_DISABLE_SCHEDULER: '1',
  ...ORANGE_CREDS,
  ...MTN_CREDS,
};

// ---------------------------------------------------------------------------
// Outils de test
// ---------------------------------------------------------------------------

function jsonResponse(status, body) {
  const text =
    body === undefined || body === null
      ? ''
      : typeof body === 'string'
        ? body
        : JSON.stringify(body);
  return { status, ok: status >= 200 && status < 300, text: async () => text };
}

function createFetchMock() {
  const state = {
    calls: [],
    orangeCollectionHttp: 201,
    orangeCollection: {
      status: 'INITIATED',
      pay_token: 'or-pay-token-1',
      txnid: 'or-txn-1',
      payment_url: 'https://orange.test/pay/or-txn-1',
    },
    orangeStatus: { status: 'PENDING', txnid: 'or-txn-1' },
    orangePayoutHttp: 200,
    orangePayout: { status: 'PENDING', txnid: 'or-payout-1' },
    mtnRequestHttp: 202,
    mtnStatusHttp: 200,
    mtnStatus: { status: 'PENDING' },
    mtnTokenHttp: 200,
  };
  const fetchImpl = async (url, init = {}) => {
    state.calls.push({ url, method: init.method, headers: init.headers, body: init.body });
    if (url === ORANGE_TOKEN_URL) {
      return jsonResponse(200, { access_token: 'or-token', expires_in: 3600 });
    }
    if (url === ORANGE_COLLECTION_URL) {
      return jsonResponse(state.orangeCollectionHttp, state.orangeCollection);
    }
    if (url === ORANGE_STATUS_URL) {
      return jsonResponse(200, state.orangeStatus);
    }
    if (url === ORANGE_PAYOUT_URL) {
      return jsonResponse(state.orangePayoutHttp, state.orangePayout);
    }
    if (url === `${MTN_BASE}/collection/token/`) {
      return jsonResponse(state.mtnTokenHttp, {
        access_token: 'mtn-token',
        expires_in: 3600,
      });
    }
    if (url === `${MTN_BASE}/collection/v1_0/requesttopay`) {
      return jsonResponse(state.mtnRequestHttp, state.mtnRequestHttp === 202 ? '' : { message: 'refus MTN' });
    }
    if (url.startsWith(`${MTN_BASE}/collection/v1_0/requesttopay/`)) {
      return jsonResponse(state.mtnStatusHttp, state.mtnStatus);
    }
    return jsonResponse(404, { message: 'introuvable' });
  };
  return { state, fetchImpl };
}

function createClock(start = T0) {
  const state = { nowMs: start };
  return {
    state,
    clock: () => new Date(state.nowMs),
    advance(ms) {
      state.nowMs += ms;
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

async function setupDirect({ env = {}, fetchMock = createFetchMock() } = {}) {
  const store = new MemoryStore({ seed: false });
  const user = await registerUser(store);
  const time = createClock(T0);
  const config = loadAggregatorConfig({ ...DIRECT_ENV, ...env });
  const aggregator = new PaymentAggregator({
    store,
    config,
    clock: time.clock,
    fetchImpl: fetchMock.fetchImpl,
  });
  return { store, user, time, config, aggregator, fetchMock };
}

async function openDeposit(
  aggregator,
  store,
  user,
  { amountGNF = 50000, operator = undefined, phoneNumber = '622200001' } = {},
) {
  const { transaction } = await store.createDeposit({
    userId: user.userId,
    amountGNF,
    operator: operator ?? 'Orange Money',
    phoneNumber,
  });
  const created = await aggregator.createDeposit({
    transactionId: transaction.id,
    userId: user.userId,
    amountGNF,
    currency: 'GNF',
    phoneNumber,
    ...(operator === undefined ? {} : { operator }),
  });
  return { transaction, created, intent: created.intent };
}

async function openWithdrawal(
  aggregator,
  store,
  user,
  { amountGNF = 20000, operator = undefined, phoneNumber = '622200001' } = {},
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

function assertApiError(promise, code, httpStatus) {
  return assert.rejects(promise, (error) => {
    assert.ok(error instanceof ApiError, `ApiError attendue, reçu ${error?.name}`);
    assert.equal(error.code, code);
    if (httpStatus !== undefined) assert.equal(error.httpStatus, httpStatus);
    return true;
  });
}

function orangeWebhook(payload, secret = ORANGE_CREDS.ORANGE_WEBHOOK_SECRET) {
  const raw = Buffer.from(JSON.stringify(payload), 'utf8');
  return { raw, headers: { 'X-Orange-Signature': `sha256=${hmacSha256Hex(secret, raw)}` } };
}

// ---------------------------------------------------------------------------
// Routage multi-opérateurs et replis manuels
// ---------------------------------------------------------------------------

describe('agrégateur direct — routage par opérateur et replis manuels', () => {
  test('dépôt : Orange Money, MTN MoMo, opérateur requis ou non pris en charge', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();

    const orange = await openDeposit(aggregator, store, user, { operator: 'Orange Money' });
    assert.equal(orange.intent.provider, 'orange_money');
    assert.equal(orange.intent.operator, 'orange_money');
    assert.equal(orange.intent.status, 'pending');
    assert.equal(orange.intent.providerRef, 'or-txn-1');
    assert.equal(orange.intent.paymentUrl, 'https://orange.test/pay/or-txn-1');
    assert.equal(orange.intent.instructions.length, 3);
    assert.deepEqual(orange.intent.metadata, {
      returnUrl: null,
      cancelUrl: null,
      rawStatus: 'INITIATED',
    });

    const collectionCall = fetchMock.state.calls.find(
      (call) => call.url === ORANGE_COLLECTION_URL,
    );
    const body = JSON.parse(collectionCall.body);
    assert.equal(body.merchant_key, ORANGE_CREDS.ORANGE_MERCHANT_KEY);
    assert.equal(body.order_id, orange.intent.reference);
    assert.equal(body.amount, 50000);
    assert.equal(body.currency, 'GNF');
    assert.equal(body.notif_url, 'https://backend.test/webhooks/orange_money');
    assert.equal(body.return_url, 'https://backend.test/payment/return');
    assert.equal(body.cancel_url, 'https://backend.test/payment/cancel');
    assert.equal(body.lang, 'fr');

    const mtn = await openDeposit(aggregator, store, user, {
      amountGNF: 40000,
      operator: 'MTN Mobile Money',
    });
    assert.equal(mtn.intent.provider, 'mtn_momo');
    assert.equal(mtn.intent.operator, 'mtn_momo');
    assert.equal(mtn.intent.status, 'pending');
    assert.match(mtn.intent.providerRef, /^[0-9a-f-]{36}$/);
    assert.equal(mtn.intent.paymentUrl, null);
    assert.equal(mtn.intent.instructions.length, 2);
    assert.equal(mtn.intent.metadata.referenceId, mtn.intent.providerRef);

    const mtnPayCall = fetchMock.state.calls.find(
      (call) => call.url === `${MTN_BASE}/collection/v1_0/requesttopay`,
    );
    assert.equal(mtnPayCall.headers['x-reference-id'], mtn.intent.providerRef);
    assert.equal(mtnPayCall.headers['x-target-environment'], 'sandbox');
    assert.equal(mtnPayCall.headers['x-callback-url'], 'https://backend.test/webhooks/mtn_momo');
    assert.equal(
      mtnPayCall.headers['ocp-apim-subscription-key'],
      MTN_CREDS.MTN_MOMO_SUBSCRIPTION_KEY,
    );
    assert.deepEqual(JSON.parse(mtnPayCall.body), {
      amount: '40000',
      currency: 'GNF',
      externalId: mtn.intent.reference,
      payer: { partyIdType: 'MSISDN', partyId: '+224622200001' },
      payerMessage: 'Dépôt WinnerLife',
      payeeNote: 'Dépôt joueur WinnerLife',
    });

    // Variantes de casse / libellés.
    const orangeVariant = await openDeposit(aggregator, store, user, {
      amountGNF: 10000,
      operator: '  orange  ',
    });
    assert.equal(orangeVariant.intent.operator, 'orange_money');
    assert.equal(orangeVariant.intent.provider, 'orange_money');
    const momoVariant = await openDeposit(aggregator, store, user, {
      amountGNF: 10000,
      operator: 'MoMo',
    });
    assert.equal(momoVariant.intent.operator, 'mtn_momo');
    assert.equal(momoVariant.intent.provider, 'mtn_momo');

    // Sans opérateur alors que les deux canaux sont prêts → opérateur requis.
    const before = (await aggregator.listIntents()).total;
    await assertApiError(
      aggregator.createDeposit({
        transactionId: 'tx_sans_operateur',
        userId: user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'operator_required',
      400,
    );
    // Opérateur inconnu → refus explicite.
    await assertApiError(
      aggregator.createDeposit({
        transactionId: 'tx_moov',
        userId: user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'Moov Money',
      }),
      'unsupported_operator',
      400,
    );
    await assertApiError(
      aggregator.createDeposit({
        transactionId: 'tx_moov_2',
        userId: user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'Moov Money',
      }),
      'unsupported_operator',
      400,
    );
    assert.equal((await aggregator.listIntents()).total, before, 'aucune intention créée en cas de refus');
  });

  test('retrait : routage Orange / MTN et repli manuel payout_not_configured', async () => {
    const { store, user, aggregator } = await setupDirect();
    await fundWallet(store, user.userId, 100000);

    // MTN : pas de décaissement automatique → repli manuel 503.
    await assert.rejects(
      () =>
        aggregator.createWithdrawal({
          transactionId: 'tx_wdr_mtn',
          userId: user.userId,
          amountGNF: 20000,
          currency: 'GNF',
          phoneNumber: '622200001',
          operator: 'MTN Mobile Money',
        }),
      (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.code, 'payout_not_configured');
        assert.equal(error.httpStatus, 503);
        assert.equal(
          error.message,
          'Décaissement automatique MTN MoMo indisponible : le retrait reste en validation manuelle.',
        );
        assert.deepEqual(error.missing, []);
        return true;
      },
    );

    // Orange sans ORANGE_PAYOUT_URL → repli manuel 503 (variable manquante).
    await assert.rejects(
      () =>
        aggregator.createWithdrawal({
          transactionId: 'tx_wdr_orange',
          userId: user.userId,
          amountGNF: 20000,
          currency: 'GNF',
          phoneNumber: '622200001',
          operator: 'Orange Money',
        }),
      (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.code, 'payout_not_configured');
        assert.equal(error.httpStatus, 503);
        assert.match(error.message, /ORANGE_PAYOUT_URL/);
        assert.deepEqual(error.missing, ['ORANGE_PAYOUT_URL']);
        return true;
      },
    );

    // Sans opérateur, Orange est choisi par défaut (mais payout non configuré).
    await assertApiError(
      aggregator.createWithdrawal({
        transactionId: 'tx_wdr_defaut',
        userId: user.userId,
        amountGNF: 20000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'payout_not_configured',
      503,
    );

    // Opérateur inconnu au décaissement.
    await assertApiError(
      aggregator.createWithdrawal({
        transactionId: 'tx_wdr_moov',
        userId: user.userId,
        amountGNF: 20000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'Moov Money',
      }),
      'unsupported_operator',
      400,
    );

    // Aucune intention de retrait créée par ces refus ; le solde n'a pas bougé.
    assert.equal((await aggregator.listIntents({ kind: 'withdrawal' })).total, 0);
    assert.equal(await store.getWallet(user.userId), 100000);
  });

  test('mode direct partiel : un seul canal prêt, l’autre retombe en manuel', async () => {
    // Orange seul configuré (identifiants MTN absents).
    const orangeOnly = await setupDirect({
      env: {
        MTN_MOMO_SUBSCRIPTION_KEY: '',
        MTN_MOMO_API_USER: '',
        MTN_MOMO_API_KEY: '',
      },
    });
    assert.equal(orangeOnly.config.providerReady, true);
    assert.equal(orangeOnly.config.payoutConfigured, false);

    // Sans opérateur : seul canal prêt → Orange Money.
    const defaultOrange = await openDeposit(
      orangeOnly.aggregator,
      orangeOnly.store,
      orangeOnly.user,
      { operator: undefined },
    );
    assert.equal(defaultOrange.intent.provider, 'orange_money');
    assert.equal(defaultOrange.intent.operator, 'orange_money');

    // MTN demandé mais non configuré → 503 provider_not_configured (repli manuel).
    await assert.rejects(
      () =>
        orangeOnly.aggregator.createDeposit({
          transactionId: 'tx_mtn_absent',
          userId: orangeOnly.user.userId,
          amountGNF: 50000,
          currency: 'GNF',
          phoneNumber: '622200001',
          operator: 'MTN Mobile Money',
        }),
      (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.code, 'provider_not_configured');
        assert.equal(error.httpStatus, 503);
        assert.deepEqual(error.missing, [
          'MTN_MOMO_SUBSCRIPTION_KEY',
          'MTN_MOMO_API_USER',
          'MTN_MOMO_API_KEY',
        ]);
        assert.match(error.message, /Passerelle de paiement non configurée \(mtn_momo\) : MTN_MOMO_SUBSCRIPTION_KEY, MTN_MOMO_API_USER, MTN_MOMO_API_KEY/);
        return true;
      },
    );

    const orangeOnlyStatus = await orangeOnly.aggregator.status();
    assert.equal(orangeOnlyStatus.provider, 'direct');
    assert.equal(orangeOnlyStatus.mode, 'live');
    assert.equal(orangeOnlyStatus.ready, true);
    assert.equal(orangeOnlyStatus.providerConfigured, true);
    assert.deepEqual(orangeOnlyStatus.providerMissing, []);
    assert.equal(orangeOnlyStatus.payoutConfigured, false);
    assert.equal(orangeOnlyStatus.channels.orange_money.configured, true);
    assert.equal(orangeOnlyStatus.channels.mtn_momo.configured, false);
    assert.equal(orangeOnlyStatus.channels.mtn_momo.payoutConfigured, false);

    // MTN seul configuré (identifiants Orange absents).
    const mtnOnly = await setupDirect({
      env: {
        ORANGE_CLIENT_ID: '',
        ORANGE_CLIENT_SECRET: '',
        ORANGE_MERCHANT_KEY: '',
        ORANGE_WEBHOOK_SECRET: '',
      },
    });
    assert.equal(mtnOnly.config.providerReady, true);
    const defaultMtn = await openDeposit(mtnOnly.aggregator, mtnOnly.store, mtnOnly.user, {
      operator: undefined,
    });
    assert.equal(defaultMtn.intent.provider, 'mtn_momo');
    assert.equal(defaultMtn.intent.operator, 'mtn_momo');

    await assert.rejects(
      () =>
        mtnOnly.aggregator.createDeposit({
          transactionId: 'tx_orange_absent',
          userId: mtnOnly.user.userId,
          amountGNF: 50000,
          currency: 'GNF',
          phoneNumber: '622200001',
          operator: 'Orange Money',
        }),
      (error) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.code, 'provider_not_configured');
        assert.equal(error.httpStatus, 503);
        assert.deepEqual(error.missing, [
          'ORANGE_CLIENT_ID',
          'ORANGE_CLIENT_SECRET',
          'ORANGE_MERCHANT_KEY',
          'ORANGE_WEBHOOK_SECRET',
        ]);
        return true;
      },
    );

    // Retrait sans opérateur : Orange non configuré → MTN → payout_not_configured.
    await fundWallet(mtnOnly.store, mtnOnly.user.userId, 50000);
    await assertApiError(
      mtnOnly.aggregator.createWithdrawal({
        transactionId: 'tx_wdr_sans_op',
        userId: mtnOnly.user.userId,
        amountGNF: 10000,
        currency: 'GNF',
        phoneNumber: '622200001',
      }),
      'payout_not_configured',
      503,
    );

    const mtnOnlyStatus = await mtnOnly.aggregator.status();
    assert.equal(mtnOnlyStatus.ready, true);
    assert.equal(mtnOnlyStatus.payoutConfigured, false);
    assert.equal(mtnOnlyStatus.channels.mtn_momo.configured, true);
    assert.equal(mtnOnlyStatus.channels.orange_money.configured, false);

    // Mode direct sans aucun identifiant : aucun canal prêt.
    const emptyStore = new MemoryStore({ seed: false });
    const emptyUser = await registerUser(emptyStore);
    const empty = new PaymentAggregator({
      store: emptyStore,
      config: loadAggregatorConfig({
        PAYMENTS_PROVIDER: 'direct',
        PAYMENTS_PUBLIC_URL: 'https://backend.test',
      }),
    });
    const emptyStatus = await empty.status();
    assert.equal(emptyStatus.ready, false);
    assert.equal(emptyStatus.providerConfigured, false);
    assert.ok(emptyStatus.providerMissing.includes('Orange: ORANGE_CLIENT_ID'));
    assert.ok(emptyStatus.providerMissing.includes('MTN: MTN_MOMO_SUBSCRIPTION_KEY'));
    assert.equal(emptyStatus.channels.orange_money.configured, false);
    assert.equal(emptyStatus.channels.mtn_momo.configured, false);
    assert.deepEqual(emptyStatus.configErrors, []);
    await assert.rejects(
      () =>
        empty.createDeposit({
          transactionId: 'tx_1',
          userId: emptyUser.userId,
          amountGNF: 50000,
          currency: 'GNF',
          phoneNumber: '622200001',
        }),
      (error) =>
        error instanceof ApiError &&
        error.code === 'provider_not_configured' &&
        error.httpStatus === 503 &&
        /Orange: ORANGE_CLIENT_ID/.test(error.message) &&
        /MTN: MTN_MOMO_SUBSCRIPTION_KEY/.test(error.message),
    );
  });

  test('modes mono-opérateur orange_money et mtn_momo', async () => {
    const orangeMode = await setupDirect({
      env: { PAYMENTS_PROVIDER: 'orange_money', ...MTN_CREDS },
    });
    const orangeDeposit = await openDeposit(
      orangeMode.aggregator,
      orangeMode.store,
      orangeMode.user,
      { operator: undefined },
    );
    assert.equal(orangeDeposit.intent.provider, 'orange_money');
    assert.equal(orangeDeposit.intent.operator, 'orange_money');
    await assertApiError(
      orangeMode.aggregator.createDeposit({
        transactionId: 'tx_mtn_interdit',
        userId: orangeMode.user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'MTN Mobile Money',
      }),
      'unsupported_operator',
      400,
    );
    await assertApiError(
      orangeMode.aggregator.createWithdrawal({
        transactionId: 'tx_wdr_mtn_interdit',
        userId: orangeMode.user.userId,
        amountGNF: 10000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'MTN Mobile Money',
      }),
      'unsupported_operator',
      400,
    );
    await assertApiError(
      orangeMode.aggregator.handleWebhook('mtn_momo', Buffer.from('{}'), {}),
      'unknown_provider',
      404,
    );

    const mtnMode = await setupDirect({
      env: { PAYMENTS_PROVIDER: 'mtn_momo', ...ORANGE_CREDS },
    });
    const mtnDeposit = await openDeposit(
      mtnMode.aggregator,
      mtnMode.store,
      mtnMode.user,
      { operator: undefined },
    );
    assert.equal(mtnDeposit.intent.provider, 'mtn_momo');
    assert.equal(mtnDeposit.intent.operator, 'mtn_momo');
    await assertApiError(
      mtnMode.aggregator.createDeposit({
        transactionId: 'tx_orange_interdit',
        userId: mtnMode.user.userId,
        amountGNF: 50000,
        currency: 'GNF',
        phoneNumber: '622200001',
        operator: 'Orange Money',
      }),
      'unsupported_operator',
      400,
    );
    await assertApiError(
      mtnMode.aggregator.handleWebhook('orange_money', Buffer.from('{}'), {}),
      'unknown_provider',
      404,
    );

    // La simulation sandbox et le checkout sandbox n'existent pas en mode direct.
    await assertApiError(
      orangeMode.aggregator.simulateIntent('pi_quelconque', 'success'),
      'sandbox_only',
      409,
    );
    assert.equal(orangeMode.aggregator.verifySandboxCheckout('WL-DEP-X', 'token'), false);
  });
});

// ---------------------------------------------------------------------------
// Orange Money : encaissement, décaissement, webhooks signés
// ---------------------------------------------------------------------------

describe('agrégateur direct — Orange Money (HTTP simulé)', () => {
  test('webhook signé : crédit, alias, signature invalide, montant incohérent', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();
    const deposit = await openDeposit(aggregator, store, user, { operator: 'Orange Money' });
    const callsAfterCreate = fetchMock.state.calls.length;

    const payload = {
      event_id: 'or-evt-1',
      order_id: deposit.intent.reference,
      status: 'SUCCESS',
      txnid: deposit.intent.providerRef,
      amount: 50000,
      currency: 'GNF',
    };
    const signed = orangeWebhook(payload);
    // Alias d'URL « orange-money » accepté.
    const result = await aggregator.handleWebhook('orange-money', signed.raw, signed.headers);
    assert.equal(result.success, true);
    assert.equal(result.duplicate, false);
    assert.equal(result.result, 'succeeded');
    assert.equal(result.intent.status, 'succeeded');
    assert.equal(result.intent.callbackStatus, 'delivered');
    assert.equal(result.intent.callbackAttempts, 1);
    assert.equal(
      fetchMock.state.calls.length,
      callsAfterCreate,
      'un webhook Orange signé ne déclenche aucun appel opérateur',
    );

    const tx = await store.getTransaction(deposit.transaction.id);
    assert.equal(tx.status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
    const [audit] = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audit.actor, 'Agrégateur de paiements');
    assert.deepEqual(audit.details, {
      intentId: deposit.intent.id,
      reference: deposit.intent.reference,
      providerRef: 'or-txn-1',
      duplicated: false,
      kind: 'deposit',
      amountGNF: 50000,
      status: 'completed',
      newBalanceGNF: 50000,
    });

    // Doublon.
    const duplicate = await aggregator.handleWebhook('orange_money', signed.raw, signed.headers);
    assert.equal(duplicate.duplicate, true);
    assert.equal(duplicate.result, 'duplicate');
    assert.equal(await store.getWallet(user.userId), 50000);

    // Signature invalide / absente → 401 et compteur de rejets. Les deux
    // requêtes portent le même corps : le rejet n'est enregistré qu'une fois.
    const badRaw = Buffer.from(JSON.stringify({ ...payload, event_id: 'or-evt-bad' }), 'utf8');
    await assertApiError(
      aggregator.handleWebhook('orange_money', badRaw, { 'X-Orange-Signature': 'sha256=deadbeef' }),
      'invalid_signature',
      401,
    );
    await assertApiError(
      aggregator.handleWebhook('orange_money', badRaw, {}),
      'invalid_signature',
      401,
    );
    const status = await aggregator.status();
    assert.equal(status.counts.webhooks.invalid, 1);
    assert.equal(status.counts.webhooks.total, 2);
    assert.equal(
      (await aggregator.storage.getWebhook('orange_money', `invalid:${sha256Hex(badRaw)}`)).result,
      'invalid_signature',
    );

    // Montant incohérent signé → revue manuelle, aucun crédit.
    const second = await openDeposit(aggregator, store, user, {
      amountGNF: 30000,
      operator: 'Orange Money',
    });
    const mismatch = orangeWebhook({
      event_id: 'or-evt-2',
      order_id: second.intent.reference,
      status: 'SUCCESS',
      txnid: second.intent.providerRef,
      amount: 25000,
      currency: 'GNF',
    });
    const mismatchResult = await aggregator.handleWebhook(
      'orange_money',
      mismatch.raw,
      mismatch.headers,
    );
    assert.equal(mismatchResult.result, 'manual_review_amount_mismatch');
    assert.equal(mismatchResult.intent.status, 'manual_review');
    assert.equal(mismatchResult.intent.failureCode, 'amount_mismatch');
    assert.equal(await store.getWallet(user.userId), 50000);

    // Événement en attente signé : statut conservé, pas de crédit.
    const third = await openDeposit(aggregator, store, user, {
      amountGNF: 20000,
      operator: 'Orange Money',
    });
    const pending = orangeWebhook({
      event_id: 'or-evt-3',
      order_id: third.intent.reference,
      status: 'PENDING',
      txnid: third.intent.providerRef,
      amount: 20000,
      currency: 'GNF',
    });
    const pendingResult = await aggregator.handleWebhook('orange_money', pending.raw, pending.headers);
    assert.equal(pendingResult.result, 'pending');
    assert.equal(pendingResult.intent.status, 'pending');
    assert.equal(await store.getWallet(user.userId), 50000);
  });

  test('décaissement Orange : traitement, confirmation, échec remboursé, incertitude', async () => {
    const env = { ORANGE_PAYOUT_URL };
    const { store, user, aggregator, fetchMock } = await setupDirect({ env });
    await fundWallet(store, user.userId, 100000);

    // Sans opérateur : Orange Money par défaut.
    const first = await openWithdrawal(aggregator, store, user, { amountGNF: 20000 });
    assert.equal(first.intent.provider, 'orange_money');
    assert.equal(first.intent.operator, 'orange_money');
    assert.equal(first.intent.status, 'processing');
    assert.equal(first.intent.providerRef, 'or-payout-1');
    assert.equal(await store.getWallet(user.userId), 80000);
    const payoutCall = fetchMock.state.calls.find((call) => call.url === ORANGE_PAYOUT_URL);
    const payoutBody = JSON.parse(payoutCall.body);
    assert.equal(payoutBody.amount, 20000);
    assert.equal(payoutBody.phone_number, '+224622200001');
    assert.equal(payoutBody.notif_url, 'https://backend.test/webhooks/orange_money');

    // Webhook signé de succès du décaissement → transaction confirmée.
    const success = orangeWebhook({
      event_id: 'or-payout-evt-1',
      order_id: first.intent.reference,
      status: 'SUCCESS',
      txnid: 'or-payout-1',
      amount: 20000,
      currency: 'GNF',
    });
    const confirmed = await aggregator.handleWebhook('orange_money', success.raw, success.headers);
    assert.equal(confirmed.result, 'succeeded');
    assert.equal(confirmed.intent.status, 'succeeded');
    assert.equal(confirmed.intent.callbackStatus, 'delivered');
    assert.equal((await store.getTransaction(first.transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 80000);
    const confirms = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(confirms.length, 1);
    assert.equal(confirms[0].details.kind, 'withdrawal');
    assert.equal(confirms[0].details.amountGNF, -20000);
    assert.equal(confirms[0].details.newBalanceGNF, 80000);

    // Second retrait (opérateur explicite) : webhook signé d'échec → remboursement.
    const second = await openWithdrawal(aggregator, store, user, {
      amountGNF: 30000,
      operator: 'Orange Money',
    });
    assert.equal(second.intent.status, 'processing');
    assert.equal(await store.getWallet(user.userId), 50000);
    const failure = orangeWebhook({
      event_id: 'or-payout-evt-2',
      order_id: second.intent.reference,
      status: 'FAILED',
      txnid: 'or-payout-1',
      amount: 30000,
      currency: 'GNF',
      message: 'Compte bénéficiaire introuvable',
    });
    const failed = await aggregator.handleWebhook('orange_money', failure.raw, failure.headers);
    assert.equal(failed.result, 'withdrawal_failed');
    assert.equal(failed.intent.status, 'failed');
    assert.equal(failed.intent.failureCode, 'provider_failed');
    assert.equal(failed.intent.failureMessage, 'Compte bénéficiaire introuvable');
    assert.equal(failed.intent.callbackStatus, 'delivered');
    assert.equal((await store.getTransaction(second.transaction.id)).status, 'cancelled');
    assert.equal(await store.getWallet(user.userId), 80000);
    const cancels = await store.listAdminAudit({ action: 'transaction.auto_cancel' });
    assert.equal(cancels.length, 1);
    assert.equal(cancels[0].details.reason, 'Compte bénéficiaire introuvable');
    assert.equal(cancels[0].details.amountGNF, -30000);
    assert.equal(cancels[0].details.newBalanceGNF, 80000);

    // Erreur 5xx à l'initiation du décaissement : issue incertaine → revue manuelle,
    // les fonds restent retenus, aucun rappel d'annulation n'est envoyé.
    fetchMock.state.orangePayoutHttp = 503;
    const uncertain = await openWithdrawal(aggregator, store, user, { amountGNF: 10000 });
    assert.equal(uncertain.created.success, true);
    assert.equal(uncertain.intent.status, 'manual_review');
    assert.equal(uncertain.intent.failureCode, 'provider_unavailable');
    assert.equal(uncertain.intent.metadata.manualReview.code, 'provider_unavailable');
    assert.equal(uncertain.intent.callbackStatus, 'none');
    const uncertainDetail = await aggregator.getIntent(uncertain.intent.id);
    assert.ok(
      uncertainDetail.intent.events.some((event) => event.event === 'provider_uncertain'),
    );
    assert.equal(await store.getWallet(user.userId), 70000);
    assert.equal((await store.getTransaction(uncertain.transaction.id)).status, 'pending');
    assert.equal(
      (await store.listAdminAudit({ action: 'transaction.auto_cancel' })).length,
      1,
    );

    // Refus 4xx à l'initiation : échec définitif, annulation et remboursement.
    fetchMock.state.orangePayoutHttp = 400;
    fetchMock.state.orangePayout = { message: 'numéro invalide' };
    const refused = await openWithdrawal(aggregator, store, user, { amountGNF: 15000 });
    assert.equal(refused.intent.status, 'failed');
    assert.equal(refused.intent.failureCode, 'provider_rejected');
    assert.match(refused.intent.failureMessage, /numéro invalide/);
    assert.equal(refused.intent.callbackStatus, 'delivered');
    assert.equal((await store.getTransaction(refused.transaction.id)).status, 'cancelled');
    assert.equal(await store.getWallet(user.userId), 70000);
    assert.equal(
      (await store.listAdminAudit({ action: 'transaction.auto_cancel' })).length,
      2,
    );
  });

  test('refus de création Orange et échec MTN → intentions en échec (repli manuel)', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();
    fetchMock.state.orangeCollectionHttp = 400;
    fetchMock.state.orangeCollection = { message: 'clé marchande invalide' };
    const refused = await openDeposit(aggregator, store, user, { operator: 'Orange Money' });
    assert.equal(refused.created.success, true);
    assert.equal(refused.created.duplicated, false);
    assert.equal(refused.intent.status, 'failed');
    assert.equal(refused.intent.failureCode, 'provider_rejected');
    assert.match(refused.intent.failureMessage, /clé marchande invalide/);
    assert.equal(refused.intent.completedAt, new Date(T0).toISOString());
    assert.equal(refused.intent.callbackStatus, 'none');
    const refusedDetail = await aggregator.getIntent(refused.intent.id);
    const errorEvent = refusedDetail.intent.events[0];
    assert.equal(errorEvent.event, 'provider_error');
    assert.equal(errorEvent.data.code, 'provider_rejected');
    assert.equal(errorEvent.data.retryable, false);
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal((await store.getTransaction(refused.transaction.id)).status, 'pending');

    // MTN : refus 400 à la demande de paiement.
    fetchMock.state.mtnRequestHttp = 400;
    const mtnRefused = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    assert.equal(mtnRefused.intent.status, 'failed');
    assert.equal(mtnRefused.intent.failureCode, 'provider_rejected');
    assert.match(mtnRefused.intent.failureMessage, /refus MTN/);
    const mtnRefusedDetail = await aggregator.getIntent(mtnRefused.intent.id);
    assert.ok(
      mtnRefusedDetail.intent.events.some((event) => event.event === 'provider_error'),
    );
  });
});

// ---------------------------------------------------------------------------
// MTN MoMo : statut officiel obligatoire avant tout crédit
// ---------------------------------------------------------------------------

describe('agrégateur direct — MTN MoMo (statut officiel vérifié)', () => {
  test('webhook non signé → statut officiel SUCCESSFUL avec montant et devise → crédit', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();
    const deposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatus = {
      status: 'SUCCESSFUL',
      amount: '50000',
      currency: 'GNF',
      financialTransactionId: 'fin-1',
    };

    const raw = Buffer.from(
      JSON.stringify({
        referenceId: deposit.intent.providerRef,
        externalId: deposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );
    const result = await aggregator.handleWebhook('mtn', raw, {});
    assert.equal(result.success, true);
    assert.equal(result.duplicate, false);
    assert.equal(result.result, 'succeeded');
    assert.equal(result.intent.status, 'succeeded');
    assert.equal(result.intent.callbackStatus, 'delivered');
    assert.equal(result.intent.callbackAttempts, 1);

    const statusCall = fetchMock.state.calls.find((call) =>
      call.url.startsWith(`${MTN_BASE}/collection/v1_0/requesttopay/`),
    );
    assert.equal(statusCall.method, 'GET');
    assert.ok(statusCall.url.endsWith(`/requesttopay/${deposit.intent.providerRef}`));
    assert.equal(statusCall.headers.authorization, 'Bearer mtn-token');

    assert.equal((await store.getTransaction(deposit.transaction.id)).status, 'completed');
    assert.equal(await store.getWallet(user.userId), 50000);
    const [audit] = await store.listAdminAudit({ action: 'transaction.auto_confirm' });
    assert.equal(audit.details.providerRef, deposit.intent.providerRef);
    assert.equal(audit.details.amountGNF, 50000);
    assert.equal(audit.details.newBalanceGNF, 50000);

    // Le webhook n'est pas compté comme rejeté (non signé mais accepté pour vérification).
    const status = await aggregator.status();
    assert.deepEqual(status.counts.webhooks, { total: 1, invalid: 0 });

    // Rejeu → doublon, aucun nouvel appel de statut ni crédit.
    const callsBefore = fetchMock.state.calls.length;
    const duplicate = await aggregator.handleWebhook('mtn_momo', raw, {});
    assert.equal(duplicate.duplicate, true);
    assert.equal(duplicate.result, 'duplicate');
    assert.equal(duplicate.intent.status, 'succeeded');
    assert.equal(fetchMock.state.calls.length, callsBefore);
    assert.equal(await store.getWallet(user.userId), 50000);
  });

  test('un webhook MTN non signé n’est jamais cru sur parole (statut officiel PENDING)', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();
    const deposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatus = { status: 'PENDING' };

    // Le webhook prétend « SUCCESSFUL » avec le bon montant : l'API officielle
    // répond PENDING → aucun crédit.
    const raw = Buffer.from(
      JSON.stringify({
        referenceId: deposit.intent.providerRef,
        externalId: deposit.intent.reference,
        status: 'SUCCESSFUL',
        amount: 50000,
        currency: 'GNF',
      }),
      'utf8',
    );
    const result = await aggregator.handleWebhook('mtn_momo', raw, {});
    assert.equal(result.result, 'pending');
    assert.equal(result.intent.status, 'pending');
    assert.equal(await store.getWallet(user.userId), 0);
    assert.equal((await store.getTransaction(deposit.transaction.id)).status, 'pending');
    assert.equal(
      (await aggregator.storage.getWebhook('mtn_momo', `event:${deposit.intent.reference}`)) ?? null,
      null,
    );

    // Le rapprochement manuel interroge l'API officielle : toujours PENDING.
    const checked = await aggregator.reconcileIntent(deposit.intent.id);
    assert.equal(checked.intent.status, 'pending');
    assert.ok(checked.intent.events.some((event) => event.event === 'reconcile_checked'));

    // MTN confirme ensuite le paiement → le rapprochement crédite une seule fois.
    fetchMock.state.mtnStatus = {
      status: 'SUCCESSFUL',
      amount: 50000,
      currency: 'GNF',
    };
    const reconciled = await aggregator.reconcileIntent(deposit.intent.id);
    assert.equal(reconciled.intent.status, 'succeeded');
    assert.equal(reconciled.intent.callbackStatus, 'delivered');
    assert.ok(reconciled.intent.events.some((event) => event.event === 'reconcile_status'));
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal((await store.getTransaction(deposit.transaction.id)).status, 'completed');

    // Rapprochement d'une intention déjà finale : aucun changement.
    const callsBefore = fetchMock.state.calls.length;
    const final = await aggregator.reconcileIntent(deposit.intent.id);
    assert.equal(final.intent.status, 'succeeded');
    assert.equal(fetchMock.state.calls.length, callsBefore);
  });

  test('statut officiel incohérent ou incomplet → revue manuelle, jamais de crédit', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();

    const mismatchDeposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatus = {
      status: 'SUCCESSFUL',
      amount: '40000',
      currency: 'GNF',
    };
    const mismatchRaw = Buffer.from(
      JSON.stringify({
        referenceId: mismatchDeposit.intent.providerRef,
        externalId: mismatchDeposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );
    const mismatch = await aggregator.handleWebhook('mtn_momo', mismatchRaw, {});
    assert.equal(mismatch.result, 'manual_review_amount_mismatch');
    assert.equal(mismatch.intent.status, 'manual_review');
    assert.equal(mismatch.intent.failureCode, 'amount_mismatch');
    assert.equal(
      mismatch.intent.failureMessage,
      'Montant/devise du webhook incohérent (attendu 50000 GNF, reçu 40000 GNF)',
    );
    assert.equal(await store.getWallet(user.userId), 0);

    // Statut SUCCESSFUL sans montant ni devise : preuve incomplète → revue manuelle.
    const incompleteDeposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatus = { status: 'SUCCESSFUL' };
    const incompleteRaw = Buffer.from(
      JSON.stringify({
        referenceId: incompleteDeposit.intent.providerRef,
        externalId: incompleteDeposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );
    const incomplete = await aggregator.handleWebhook('mtn_momo', incompleteRaw, {});
    assert.equal(incomplete.result, 'manual_review_amount_mismatch');
    assert.equal(incomplete.intent.status, 'manual_review');
    assert.equal(incomplete.intent.failureCode, 'amount_mismatch');
    assert.equal(
      incomplete.intent.failureMessage,
      'Montant/devise non confirmés par l’opérateur (attendu 50000 GNF)',
    );
    assert.equal(await store.getWallet(user.userId), 0);

    // Statut 404 (transaction inconnue chez MTN) → lookup_pending, aucun crédit.
    const missingDeposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatusHttp = 404;
    fetchMock.state.mtnStatus = { message: 'introuvable' };
    const missingRaw = Buffer.from(
      JSON.stringify({
        referenceId: missingDeposit.intent.providerRef,
        externalId: missingDeposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );
    const missing = await aggregator.handleWebhook('mtn_momo', missingRaw, {});
    assert.equal(missing.result, 'lookup_pending');
    assert.equal(missing.intent.status, 'pending');
    const missingDetail = await aggregator.getIntent(missing.intent.id);
    assert.ok(
      missingDetail.intent.events.some((event) => event.event === 'webhook_lookup_pending'),
    );
    assert.equal(await store.getWallet(user.userId), 0);
  });

  test('échec de la consultation officielle → lookup_failed puis rejeu accepté', async () => {
    const { store, user, aggregator, fetchMock } = await setupDirect();
    const deposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatusHttp = 503;
    fetchMock.state.mtnStatus = { message: 'passerelle MTN indisponible' };

    const raw = Buffer.from(
      JSON.stringify({
        referenceId: deposit.intent.providerRef,
        externalId: deposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );
    const first = await aggregator.handleWebhook('mtn_momo', raw, {});
    assert.equal(first.result, 'lookup_failed');
    assert.equal(first.duplicate, false);
    assert.equal(first.intent.status, 'pending');
    assert.equal(await store.getWallet(user.userId), 0);
    const firstDetail = await aggregator.getIntent(first.intent.id);
    const lookupEvent = firstDetail.intent.events[0];
    assert.equal(lookupEvent.event, 'webhook_lookup_failed');
    assert.equal(lookupEvent.data.source, 'webhook_lookup');
    assert.equal(lookupEvent.data.code, 'provider_unavailable');
    const stored = await aggregator.storage.getWebhook(
      'mtn_momo',
      `${deposit.intent.reference}:SUCCESSFUL::`,
    );
    assert.equal(stored.result, 'lookup_failed');
    assert.equal((await aggregator.status()).counts.webhooks.invalid, 0);

    // MTN redevient disponible : le rejeu du même webhook relance la vérification.
    fetchMock.state.mtnStatusHttp = 200;
    fetchMock.state.mtnStatus = {
      status: 'SUCCESSFUL',
      amount: '50000',
      currency: 'GNF',
    };
    const replay = await aggregator.handleWebhook('mtn_momo', raw, {});
    assert.equal(replay.duplicate, false);
    assert.equal(replay.result, 'succeeded');
    assert.equal(replay.intent.status, 'succeeded');
    assert.equal(replay.intent.callbackStatus, 'delivered');
    assert.equal(await store.getWallet(user.userId), 50000);
    assert.equal(
      (await aggregator.storage.getWebhook(
        'mtn_momo',
        `${deposit.intent.reference}:SUCCESSFUL::`,
      )).result,
      'succeeded',
    );

    // Une fois traité, le même webhook est un doublon.
    const duplicate = await aggregator.handleWebhook('mtn_momo', raw, {});
    assert.equal(duplicate.duplicate, true);
    assert.equal(await store.getWallet(user.userId), 50000);
  });

  test('signature MTN optionnelle : vérifiée si présente, sinon ignorée', async () => {
    const secret = 'mtn-whsec-test';
    const { store, user, aggregator, fetchMock } = await setupDirect({
      env: { MTN_MOMO_WEBHOOK_SECRET: secret },
    });
    const deposit = await openDeposit(aggregator, store, user, {
      operator: 'MTN Mobile Money',
    });
    fetchMock.state.mtnStatus = {
      status: 'SUCCESSFUL',
      amount: '50000',
      currency: 'GNF',
    };
    const raw = Buffer.from(
      JSON.stringify({
        referenceId: deposit.intent.providerRef,
        externalId: deposit.intent.reference,
        status: 'SUCCESSFUL',
      }),
      'utf8',
    );

    // En-tête présent mais invalide → rejet 401, webhook compté invalide.
    await assertApiError(
      aggregator.handleWebhook('mtn_momo', raw, { 'X-MTN-Signature': 'deadbeef' }),
      'invalid_signature',
      401,
    );
    let status = await aggregator.status();
    assert.deepEqual(status.counts.webhooks, { total: 1, invalid: 1 });
    assert.equal(await store.getWallet(user.userId), 0);

    // En-tête valide → accepté puis vérifié auprès de l'API officielle.
    const valid = await aggregator.handleWebhook('mtn_momo', raw, {
      'X-MTN-Signature': `sha256=${hmacSha256Hex(secret, raw)}`,
    });
    assert.equal(valid.result, 'succeeded');
    assert.equal(valid.intent.status, 'succeeded');
    assert.equal(await store.getWallet(user.userId), 50000);
    status = await aggregator.status();
    assert.deepEqual(status.counts.webhooks, { total: 2, invalid: 1 });
  });

  test('retrait MTN refusé (repli manuel) et solde de flotte Orange', async () => {
    const env = {
      ORANGE_BALANCE_URL: 'https://api.orange.com/orange-money-webpay/gn/v1/balance',
    };
    const fetchMock = createFetchMock();
    const originalFetch = fetchMock.fetchImpl;
    fetchMock.fetchImpl = async (url, init = {}) => {
      if (url === env.ORANGE_BALANCE_URL) {
        fetchMock.state.calls.push({ url, method: init.method });
        return jsonResponse(200, { available_balance: 2500000, currency: 'GNF' });
      }
      return originalFetch(url, init);
    };
    const { store, user, aggregator } = await setupDirect({ env, fetchMock });
    await fundWallet(store, user.userId, 50000);

    await assert.rejects(
      () =>
        aggregator.createWithdrawal({
          transactionId: 'tx_wdt_mtn',
          userId: user.userId,
          amountGNF: 10000,
          currency: 'GNF',
          phoneNumber: '622200001',
          operator: 'MTN Mobile Money',
        }),
      (error) =>
        error instanceof ApiError &&
        error.code === 'payout_not_configured' &&
        error.httpStatus === 503,
    );
    assert.equal((await aggregator.listIntents({ kind: 'withdrawal' })).total, 0);

    const status = await aggregator.status();
    assert.equal(status.provider, 'direct');
    assert.equal(status.mode, 'live');
    assert.equal(status.ready, true);
    assert.equal(status.payoutConfigured, false);
    assert.deepEqual(status.float, {
      availableGNF: 2500000,
      currency: 'GNF',
      source: 'orange_money',
    });
    assert.equal(status.channels.orange_money.configured, true);
    assert.equal(status.channels.mtn_momo.configured, true);
    assert.equal(status.channels.orange_money.payoutConfigured, false);
    assert.equal(status.channels.mtn_momo.payoutConfigured, false);
  });
});
