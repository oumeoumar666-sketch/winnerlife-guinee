'use strict';

// Tests unitaires des briques de base de l'agrégateur de paiements interne :
// outils communs, configuration, connecteurs Orange Money et MTN MoMo
// (HTTP simulé, aucun appel réseau réel), passerelle sandbox.

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const {
  ProviderError,
  ProviderNotConfigured,
  normalizePhoneNumber,
  parseAmount,
  normalizeStatus,
  extractWebhookFields,
  hmacSha256Hex,
} = require('../src/payments_provider_base');
const { OrangeMoneyProvider } = require('../src/payments_provider_orange');
const { MtnMomoProvider } = require('../src/payments_provider_mtn');
const { SandboxProvider } = require('../src/payments_provider_sandbox');
const {
  aggregatorRequested,
  loadAggregatorConfig,
  normalizeBaseUrl,
} = require('../src/payments_aggregator_config');

function jsonResponse(status, body) {
  const text =
    body === undefined || body === null
      ? ''
      : typeof body === 'string'
        ? body
        : JSON.stringify(body);
  return { status, ok: status >= 200 && status < 300, text: async () => text };
}

const ORANGE_ENV = {
  PAYMENTS_PROVIDER: 'orange_money',
  PAYMENTS_PUBLIC_URL: 'https://backend.test',
  ORANGE_CLIENT_ID: 'orange-client-id-test',
  ORANGE_CLIENT_SECRET: 'orange-client-secret-test',
  ORANGE_MERCHANT_KEY: 'orange-merchant-key-test',
  ORANGE_WEBHOOK_SECRET: 'orange-webhook-secret-test',
};

const MTN_ENV = {
  PAYMENTS_PROVIDER: 'mtn_momo',
  PAYMENTS_PUBLIC_URL: 'https://backend.test',
  MTN_MOMO_SUBSCRIPTION_KEY: 'mtn-sub-key-test',
  MTN_MOMO_API_USER: 'mtn-api-user-test',
  MTN_MOMO_API_KEY: 'mtn-api-key-test',
};

const ORANGE_TOKEN_URL = 'https://api.orange.com/oauth/v3/token';
const ORANGE_COLLECTION_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/webpayment';
const ORANGE_STATUS_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/transactionstatus';
const ORANGE_PAYOUT_URL =
  'https://api.orange.com/orange-money-webpay/gn/v1/payout';
const MTN_BASE = 'https://sandbox.momodeveloper.mtn.com';

// ---------------------------------------------------------------------------
// Outils communs
// ---------------------------------------------------------------------------

describe('agrégateur — outils communs des connecteurs', () => {
  test('normalise les numéros guinéens en +224', () => {
    assert.equal(normalizePhoneNumber('622 20 00 01'), '+224622200001');
    assert.equal(normalizePhoneNumber('+224 622 20 00 01'), '+224622200001');
    assert.equal(normalizePhoneNumber('00224622200001'), '+224622200001');
    assert.equal(normalizePhoneNumber('224622200001'), '+224622200001');
    assert.throws(() => normalizePhoneNumber('123'), /Numéro Mobile Money invalide/);
    assert.throws(() => normalizePhoneNumber(''), /Numéro Mobile Money invalide/);
  });

  test('n’accepte que des montants GNF entiers strictement positifs', () => {
    assert.equal(parseAmount(50000), 50000);
    assert.equal(parseAmount('50000'), 50000);
    assert.equal(parseAmount('50 000'), 50000);
    assert.equal(parseAmount('50\u00a0000'), 50000);
    for (const invalid of [0, -5, 12.5, '12.5', '1e3', 'abc', '', null, undefined, true, {}, []]) {
      assert.equal(parseAmount(invalid), null, `montant invalide accepté : ${String(invalid)}`);
    }
  });

  test('normalise les statuts opérateurs', () => {
    assert.equal(normalizeStatus('SUCCESSFUL'), 'succeeded');
    assert.equal(normalizeStatus('SUCCESS'), 'succeeded');
    assert.equal(normalizeStatus('FAILED'), 'failed');
    assert.equal(normalizeStatus('REJECTED'), 'failed');
    assert.equal(normalizeStatus('UNSUCCESSFUL'), 'failed');
    assert.equal(normalizeStatus('EXPIRED'), 'expired');
    assert.equal(normalizeStatus('PENDING'), 'pending');
    assert.equal(normalizeStatus('IN_PROGRESS'), 'processing');
    assert.equal(normalizeStatus('STATUT_INCONNU'), 'unknown');
    assert.equal(normalizeStatus(''), 'unknown');
  });

  test('extrait les champs utiles d’un webhook, même imbriqué', () => {
    const nested = extractWebhookFields({
      data: {
        order_id: 'WL-DEP-1',
        status: 'SUCCESS',
        amount: '25000',
        currency: 'gnf',
        txnid: 't1',
        event_id: 'evt-9',
      },
    });
    assert.equal(nested.reference, 'WL-DEP-1');
    assert.equal(nested.status, 'succeeded');
    assert.equal(nested.raw_status, 'SUCCESS');
    assert.equal(nested.provider_ref, 't1');
    assert.equal(nested.amount_gnf, 25000);
    assert.equal(nested.currency, 'GNF');
    assert.equal(nested.event_key, 'event:evt-9');

    const fallbackKey = extractWebhookFields({
      order_id: 'WL-DEP-1',
      status: 'SUCCESS',
      txnid: 't1',
      amount: 25000,
    });
    assert.equal(fallbackKey.event_key, 'WL-DEP-1:SUCCESS:t1:25000');
  });
});

// ---------------------------------------------------------------------------
// Configuration
// ---------------------------------------------------------------------------

describe('agrégateur — configuration', () => {
  test('sélectionne l’agrégateur interne uniquement sans service Python', () => {
    assert.equal(aggregatorRequested({}), false);
    assert.equal(aggregatorRequested({ PAYMENTS_PROVIDER: 'direct' }), true);
    assert.equal(aggregatorRequested({ PAYMENTS_ALLOW_SANDBOX: '1' }), true);
    assert.equal(aggregatorRequested({ ORANGE_CLIENT_ID: 'x' }), true);
    assert.equal(aggregatorRequested({ MTN_MOMO_API_KEY: 'x' }), true);
    assert.equal(
      aggregatorRequested({
        PAYMENTS_PROVIDER: 'direct',
        PAYMENTS_SERVICE_URL: 'https://winnerlife-payments.onrender.com',
      }),
      false,
      'le service Python existant reste prioritaire',
    );
    assert.equal(normalizeBaseUrl('https://backend.onrender.com/api/'), 'https://backend.onrender.com');
  });

  test('déduit le fournisseur et signale les configurations incomplètes', () => {
    const empty = loadAggregatorConfig({});
    assert.equal(empty.provider, '');
    assert.equal(empty.enabled, false);
    assert.equal(empty.providerReady, false);

    assert.equal(loadAggregatorConfig({ PAYMENTS_ALLOW_SANDBOX: '1' }).provider, 'sandbox');
    assert.equal(loadAggregatorConfig({ ORANGE_CLIENT_ID: 'x' }).provider, 'direct');

    const sandboxWithoutFlag = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'sandbox' });
    assert.equal(sandboxWithoutFlag.providerReady, false);
    assert.deepEqual(sandboxWithoutFlag.providerMissing(), ['PAYMENTS_ALLOW_SANDBOX']);

    const comptwa = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'comptwapay' });
    assert.equal(comptwa.providerReady, false);
    assert.match(comptwa.validationErrors()[0], /service Python paiements/);

    const invalid = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'stripe' });
    assert.match(invalid.validationErrors()[0], /PAYMENTS_PROVIDER invalide \(stripe\)/);

    const directOrange = loadAggregatorConfig({ ...ORANGE_ENV, PAYMENTS_PROVIDER: 'direct' });
    assert.equal(directOrange.providerReady, true);
    assert.deepEqual(directOrange.providerMissing(), []);
    assert.equal(directOrange.payoutConfigured, false);
    assert.equal(directOrange.orangePayoutMissingConfig().includes('ORANGE_PAYOUT_URL'), true);

    const directOrangePayout = loadAggregatorConfig({
      ...ORANGE_ENV,
      PAYMENTS_PROVIDER: 'direct',
      ORANGE_PAYOUT_URL,
    });
    assert.equal(directOrangePayout.payoutConfigured, true);

    const directEmpty = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'direct' });
    assert.equal(directEmpty.providerReady, false);
    assert.ok(directEmpty.providerMissing().includes('Orange: ORANGE_CLIENT_ID'));
    assert.ok(directEmpty.providerMissing().includes('MTN: MTN_MOMO_SUBSCRIPTION_KEY'));

    const directMtn = loadAggregatorConfig({ ...MTN_ENV, PAYMENTS_PROVIDER: 'direct' });
    assert.equal(directMtn.providerReady, true);
    assert.equal(directMtn.payoutConfigured, false);

    assert.equal(
      loadAggregatorConfig({ ...MTN_ENV, MTN_MOMO_TARGET_ENVIRONMENT: 'production' })
        .mtnMomoBaseUrl,
      'https://proxy.momoapi.mtn.com',
    );
    assert.equal(
      loadAggregatorConfig({ ...MTN_ENV, MTN_MOMO_BASE_URL: 'https://mtn.test/' }).mtnMomoBaseUrl,
      'https://mtn.test',
    );
  });

  test('le résumé public ne divulgue aucun secret', () => {
    const env = {
      ...ORANGE_ENV,
      ...MTN_ENV,
      PAYMENTS_PROVIDER: 'direct',
      ORANGE_PAYOUT_URL,
    };
    const config = loadAggregatorConfig(env);
    const serialized = JSON.stringify({
      summary: config.publicSummary(),
      channels: config.channelSummary(),
    });
    const secrets = [
      env.ORANGE_CLIENT_ID,
      env.ORANGE_CLIENT_SECRET,
      env.ORANGE_MERCHANT_KEY,
      env.ORANGE_WEBHOOK_SECRET,
      env.MTN_MOMO_SUBSCRIPTION_KEY,
      env.MTN_MOMO_API_USER,
      env.MTN_MOMO_API_KEY,
    ];
    for (const secret of secrets) {
      assert.equal(serialized.includes(secret), false, 'secret exposé dans le résumé public');
    }
    const summary = config.publicSummary();
    assert.equal(summary.provider, 'direct');
    assert.equal(summary.mode, 'live');
    assert.equal(summary.providerConfigured, true);
    assert.equal(summary.payoutConfigured, true);
    assert.equal(summary.providerMissing.length, 0);
    assert.equal(config.channelSummary().orange_money.configured, true);
    assert.equal(config.channelSummary().mtn_momo.configured, true);
    assert.equal(config.channelSummary().mtn_momo.payoutConfigured, false);
  });

  test('construit les URL publiques par défaut (Render ou local)', () => {
    const render = loadAggregatorConfig({
      PAYMENTS_PROVIDER: 'sandbox',
      RENDER_EXTERNAL_URL: 'https://winnerlife-guin-e-2.onrender.com/',
    });
    assert.equal(render.publicUrl, 'https://winnerlife-guin-e-2.onrender.com');
    assert.equal(render.orangeNotifUrl, 'https://winnerlife-guin-e-2.onrender.com/webhooks/orange_money');
    assert.equal(render.mtnMomoCallbackUrl, 'https://winnerlife-guin-e-2.onrender.com/webhooks/mtn_momo');
    assert.equal(render.orangeReturnUrl, 'https://winnerlife-guin-e-2.onrender.com/payment/return');

    const local = loadAggregatorConfig({ PAYMENTS_PROVIDER: 'sandbox', PORT: '4567' });
    assert.equal(local.publicUrl, 'http://127.0.0.1:4567');
  });
});

// ---------------------------------------------------------------------------
// Orange Money
// ---------------------------------------------------------------------------

describe('connecteur Orange Money (HTTP simulé)', () => {
  test('OAuth2, création de paiement, statut et cache du jeton', async () => {
    const calls = [];
    const fetchImpl = async (url, init = {}) => {
      calls.push({ url, method: init.method, headers: init.headers, body: init.body });
      if (url === ORANGE_TOKEN_URL) {
        return jsonResponse(200, { access_token: 'tok-orange-1', expires_in: 3600 });
      }
      if (url === ORANGE_COLLECTION_URL) {
        return jsonResponse(201, {
          status: 'INITIATED',
          pay_token: 'pay-token-1',
          txnid: 'or-txn-1',
          payment_url: 'https://orange.test/pay/or-txn-1',
        });
      }
      if (url === ORANGE_STATUS_URL) {
        return jsonResponse(200, {
          status: 'SUCCESS',
          txnid: 'or-txn-1',
          amount: 50000,
          currency: 'GNF',
        });
      }
      return jsonResponse(404, { message: 'introuvable' });
    };
    const config = loadAggregatorConfig(ORANGE_ENV);
    const provider = new OrangeMoneyProvider(config, { fetchImpl });

    assert.equal(provider.isConfigured, true);
    assert.equal(provider.payoutConfigured, false);
    assert.equal(provider.webhookMode, 'signature');

    const created = await provider.requestCollection({
      reference: 'WL-DEP-ORANGE01',
      amount_gnf: 50000,
      currency: 'GNF',
      phone_number: '+224622200001',
    });
    assert.equal(created.status, 'pending');
    assert.equal(created.providerRef, 'or-txn-1');
    assert.equal(created.providerToken, 'pay-token-1');
    assert.equal(created.paymentUrl, 'https://orange.test/pay/or-txn-1');
    assert.equal(created.instructions.length, 3);

    const tokenCall = calls[0];
    assert.equal(tokenCall.url, ORANGE_TOKEN_URL);
    assert.equal(tokenCall.method, 'POST');
    assert.equal(
      tokenCall.headers.authorization,
      `Basic ${Buffer.from(`${ORANGE_ENV.ORANGE_CLIENT_ID}:${ORANGE_ENV.ORANGE_CLIENT_SECRET}`).toString('base64')}`,
    );
    assert.equal(tokenCall.headers['content-type'], 'application/x-www-form-urlencoded');
    assert.equal(tokenCall.body, 'grant_type=client_credentials');

    const payCall = calls[1];
    assert.equal(payCall.url, ORANGE_COLLECTION_URL);
    assert.equal(payCall.headers.authorization, 'Bearer tok-orange-1');
    const payBody = JSON.parse(payCall.body);
    assert.equal(payBody.merchant_key, ORANGE_ENV.ORANGE_MERCHANT_KEY);
    assert.equal(payBody.order_id, 'WL-DEP-ORANGE01');
    assert.equal(payBody.reference, 'WL-DEP-ORANGE01');
    assert.equal(payBody.amount, 50000);
    assert.equal(payBody.currency, 'GNF');
    assert.equal(payBody.notif_url, 'https://backend.test/webhooks/orange_money');
    assert.equal(payBody.return_url, 'https://backend.test/payment/return');
    assert.equal(payBody.cancel_url, 'https://backend.test/payment/cancel');

    const status = await provider.getStatus({
      reference: 'WL-DEP-ORANGE01',
      amount_gnf: 50000,
      provider_token: 'pay-token-1',
    });
    assert.equal(status.status, 'succeeded');
    assert.equal(status.providerRef, 'or-txn-1');
    assert.equal(status.amountGnf, 50000);
    assert.equal(status.currency, 'GNF');
    assert.equal(status.rawStatus, 'SUCCESS');
    assert.equal(calls.filter((call) => call.url === ORANGE_TOKEN_URL).length, 1, 'jeton OAuth2 mis en cache');
    const statusBody = JSON.parse(calls[2].body);
    assert.deepEqual(statusBody, {
      order_id: 'WL-DEP-ORANGE01',
      amount: 50000,
      pay_token: 'pay-token-1',
    });
  });

  test('consultation de statut en GET configurable', async () => {
    const urls = [];
    const fetchImpl = async (url) => {
      urls.push(url);
      if (url === ORANGE_TOKEN_URL) return jsonResponse(200, { access_token: 'tok-2' });
      return jsonResponse(200, { status: 'PENDING', txnid: 'or-2' });
    };
    const config = loadAggregatorConfig({ ...ORANGE_ENV, ORANGE_STATUS_METHOD: 'GET' });
    const provider = new OrangeMoneyProvider(config, { fetchImpl });
    const status = await provider.getStatus({ reference: 'WL-DEP-X', amount_gnf: 10000 });
    assert.equal(status.status, 'pending');
    assert.match(urls[1], /^https:\/\/api\.orange\.com\/orange-money-webpay\/gn\/v1\/transactionstatus\?order_id=WL-DEP-X&amount=10000$/);
  });

  test('décaissement : absent → payout_not_configured ; erreur 5xx → incertitude', async () => {
    const config = loadAggregatorConfig(ORANGE_ENV);
    const provider = new OrangeMoneyProvider(config, { fetchImpl: async () => jsonResponse(500, {}) });
    await assert.rejects(
      () =>
        provider.requestPayout({
          reference: 'WL-WDR-1',
          amount_gnf: 20000,
          currency: 'GNF',
          phone_number: '+224622200001',
        }),
      (error) =>
        error instanceof ProviderNotConfigured &&
        error.code === 'payout_not_configured' &&
        error.retryable === false,
    );

    let payoutBody = null;
    const fetchImpl = async (url, init = {}) => {
      if (url === ORANGE_TOKEN_URL) return jsonResponse(200, { access_token: 'tok-3' });
      if (url === ORANGE_PAYOUT_URL) {
        payoutBody = JSON.parse(init.body);
        if (payoutBody.amount === 99999) return jsonResponse(503, { message: 'indisponible' });
        return jsonResponse(200, { status: 'PENDING', txnid: 'po-1' });
      }
      return jsonResponse(404, {});
    };
    const withPayout = new OrangeMoneyProvider(
      loadAggregatorConfig({ ...ORANGE_ENV, ORANGE_PAYOUT_URL }),
      { fetchImpl },
    );
    assert.equal(withPayout.payoutConfigured, true);
    const processing = await withPayout.requestPayout({
      reference: 'WL-WDR-1',
      amount_gnf: 20000,
      currency: 'GNF',
      phone_number: '+224622200001',
    });
    assert.equal(processing.status, 'processing');
    assert.equal(processing.providerRef, 'po-1');
    assert.equal(payoutBody.phone_number, '+224622200001');
    assert.equal(payoutBody.notif_url, 'https://backend.test/webhooks/orange_money');

    await assert.rejects(
      () =>
        withPayout.requestPayout({
          reference: 'WL-WDR-2',
          amount_gnf: 99999,
          currency: 'GNF',
          phone_number: '+224622200001',
        }),
      (error) =>
        error instanceof ProviderError &&
        error.code === 'provider_unavailable' &&
        error.retryable === true &&
        error.uncertain === true,
    );
  });

  test('refus 4xx, panne réseau et configuration absente', async () => {
    const refused = new OrangeMoneyProvider(loadAggregatorConfig(ORANGE_ENV), {
      fetchImpl: async (url) => {
        if (url === ORANGE_TOKEN_URL) return jsonResponse(200, { access_token: 'tok' });
        return jsonResponse(400, { message: 'cle marchand invalide' });
      },
    });
    await assert.rejects(
      () =>
        refused.requestCollection({
          reference: 'WL-DEP-1',
          amount_gnf: 10000,
          currency: 'GNF',
          phone_number: '+224622200001',
        }),
      (error) =>
        error instanceof ProviderError &&
        error.code === 'provider_rejected' &&
        error.retryable === false &&
        /cle marchand invalide/.test(error.message),
    );

    const unreachable = new OrangeMoneyProvider(loadAggregatorConfig(ORANGE_ENV), {
      fetchImpl: async () => {
        throw new TypeError('fetch failed');
      },
    });
    await assert.rejects(
      () => unreachable.getStatus({ reference: 'WL-DEP-1', amount_gnf: 10000 }),
      (error) =>
        error instanceof ProviderError &&
        error.code === 'provider_unreachable' &&
        error.retryable === true,
    );

    const missing = new OrangeMoneyProvider(loadAggregatorConfig({}), {
      fetchImpl: async () => {
        throw new Error('aucun appel réseau attendu');
      },
    });
    assert.equal(missing.isConfigured, false);
    assert.ok(missing.missingConfig.includes('ORANGE_CLIENT_ID'));
    assert.ok(missing.missingConfig.includes('ORANGE_WEBHOOK_SECRET'));
    await assert.rejects(
      () =>
        missing.requestCollection({
          reference: 'WL-DEP-1',
          amount_gnf: 10000,
          currency: 'GNF',
          phone_number: '+224622200001',
        }),
      (error) => error instanceof ProviderError && error.code === 'provider_not_configured',
    );
  });

  test('signature HMAC des webhooks et solde de flotte', async () => {
    const config = loadAggregatorConfig(ORANGE_ENV);
    const provider = new OrangeMoneyProvider(config, { fetchImpl: async () => jsonResponse(500, {}) });
    const payload = {
      order_id: 'WL-DEP-ORANGE01',
      status: 'SUCCESS',
      txnid: 'or-txn-1',
      amount: 50000,
      currency: 'GNF',
    };
    const raw = Buffer.from(JSON.stringify(payload), 'utf8');
    const signature = hmacSha256Hex(ORANGE_ENV.ORANGE_WEBHOOK_SECRET, raw);

    assert.equal(provider.verifyWebhook(raw, { 'X-Orange-Signature': signature }), true);
    assert.equal(provider.verifyWebhook(raw, { 'x-orange-signature': `sha256=${signature}` }), true);
    assert.equal(provider.verifyWebhook(raw, { 'X-Orange-Signature': 'deadbeef' }), false);
    assert.equal(provider.verifyWebhook(raw, {}), false);
    assert.equal(provider.verifyWebhook(Buffer.from(`${raw.toString()} `), { 'X-Orange-Signature': signature }), false);

    const event = provider.parseWebhook(payload, raw);
    assert.equal(event.reference, 'WL-DEP-ORANGE01');
    assert.equal(event.status, 'succeeded');
    assert.equal(event.amountGnf, 50000);
    assert.equal(event.currency, 'GNF');
    assert.equal(event.providerRef, 'or-txn-1');
    assert.match(event.eventKey, /^WL-DEP-ORANGE01:SUCCESS:or-txn-1:50000$/);

    assert.equal(await provider.getFloat(), null);
    const withBalance = new OrangeMoneyProvider(
      loadAggregatorConfig({
        ...ORANGE_ENV,
        ORANGE_BALANCE_URL: 'https://api.orange.com/orange-money-webpay/gn/v1/balance',
      }),
      {
        fetchImpl: async (url) => {
          if (url === ORANGE_TOKEN_URL) return jsonResponse(200, { access_token: 'tok' });
          return jsonResponse(200, { available_balance: 1500000, currency: 'GNF' });
        },
      },
    );
    assert.deepEqual(await withBalance.getFloat(), {
      availableGnf: 1500000,
      currency: 'GNF',
      source: 'orange_money',
    });
  });
});

// ---------------------------------------------------------------------------
// MTN MoMo
// ---------------------------------------------------------------------------

describe('connecteur MTN MoMo (HTTP simulé)', () => {
  test('jeton, demande de paiement (202) puis consultation officielle du statut', async () => {
    const calls = [];
    let referenceId = null;
    const fetchImpl = async (url, init = {}) => {
      calls.push({ url, method: init.method, headers: init.headers, body: init.body });
      if (url === `${MTN_BASE}/collection/token/`) {
        return jsonResponse(200, { access_token: 'mtn-token-1', expires_in: 3600 });
      }
      if (url === `${MTN_BASE}/collection/v1_0/requesttopay`) {
        referenceId = init.headers['x-reference-id'];
        return jsonResponse(202, '');
      }
      if (url === `${MTN_BASE}/collection/v1_0/requesttopay/${referenceId}`) {
        return jsonResponse(200, {
          status: 'SUCCESSFUL',
          amount: '50000',
          currency: 'GNF',
          financialTransactionId: 'fin-1',
        });
      }
      return jsonResponse(404, { message: 'introuvable' });
    };
    const config = loadAggregatorConfig(MTN_ENV);
    const provider = new MtnMomoProvider(config, { fetchImpl });

    assert.equal(provider.isConfigured, true);
    assert.equal(provider.webhookMode, 'status_lookup');
    assert.equal(provider.strictStatusVerification, true);
    assert.equal(provider.payoutConfigured, false);

    const created = await provider.requestCollection({
      reference: 'WL-DEP-MTN00001',
      amount_gnf: 50000,
      currency: 'GNF',
      phone_number: '+224622200001',
    });
    assert.equal(created.status, 'pending');
    assert.match(created.providerRef, /^[0-9a-f-]{36}$/);
    assert.equal(created.providerRef, referenceId);
    assert.equal(created.instructions.length, 2);
    assert.equal(created.paymentUrl, undefined);

    const tokenCall = calls[0];
    assert.equal(tokenCall.url, `${MTN_BASE}/collection/token/`);
    assert.equal(
      tokenCall.headers.authorization,
      `Basic ${Buffer.from(`${MTN_ENV.MTN_MOMO_API_USER}:${MTN_ENV.MTN_MOMO_API_KEY}`).toString('base64')}`,
    );
    assert.equal(tokenCall.headers['ocp-apim-subscription-key'], MTN_ENV.MTN_MOMO_SUBSCRIPTION_KEY);

    const payCall = calls[1];
    assert.equal(payCall.url, `${MTN_BASE}/collection/v1_0/requesttopay`);
    assert.equal(payCall.method, 'POST');
    assert.equal(payCall.headers.authorization, 'Bearer mtn-token-1');
    assert.equal(payCall.headers['x-target-environment'], 'sandbox');
    assert.equal(payCall.headers['x-callback-url'], 'https://backend.test/webhooks/mtn_momo');
    assert.equal(payCall.headers['ocp-apim-subscription-key'], MTN_ENV.MTN_MOMO_SUBSCRIPTION_KEY);
    assert.deepEqual(JSON.parse(payCall.body), {
      amount: '50000',
      currency: 'GNF',
      externalId: 'WL-DEP-MTN00001',
      payer: { partyIdType: 'MSISDN', partyId: '+224622200001' },
      payerMessage: 'Dépôt WinnerLife',
      payeeNote: 'Dépôt joueur WinnerLife',
    });

    const status = await provider.getStatus({
      provider_ref: created.providerRef,
      amount_gnf: 50000,
      currency: 'GNF',
    });
    assert.equal(status.status, 'succeeded');
    assert.equal(status.amountGnf, 50000);
    assert.equal(status.currency, 'GNF');
    assert.equal(status.rawStatus, 'SUCCESSFUL');
    assert.equal(status.providerRef, created.providerRef);
    assert.equal(status.metadata.financialTransactionId, 'fin-1');
    assert.equal(calls.filter((call) => call.url.endsWith('/collection/token/')).length, 1);
    assert.equal(calls[2].url, `${MTN_BASE}/collection/v1_0/requesttopay/${created.providerRef}`);

    // Statut sans référence ou introuvable (404) : « unknown », jamais crédité.
    const missingRef = await provider.getStatus({ provider_ref: null });
    assert.equal(missingRef.status, 'unknown');
    assert.equal(missingRef.rawStatus, 'MISSING_REFERENCE');
  });

  test('gère PENDING, 404, 429 et 5xx sans jamais inventer de succès', async () => {
    let mode = 'pending';
    const fetchImpl = async (url) => {
      if (url === `${MTN_BASE}/collection/token/`) {
        return jsonResponse(200, { access_token: 'tok-mtn' });
      }
      if (mode === 'pending') return jsonResponse(200, { status: 'PENDING' });
      if (mode === 'missing') return jsonResponse(404, { message: 'introuvable' });
      if (mode === 'rate') return jsonResponse(429, { message: 'trop de requêtes' });
      return jsonResponse(502, { message: 'passerelle indisponible' });
    };
    const provider = new MtnMomoProvider(loadAggregatorConfig(MTN_ENV), { fetchImpl });
    const intent = { provider_ref: 'ref-mtn-1', amount_gnf: 50000, currency: 'GNF' };

    assert.equal((await provider.getStatus(intent)).status, 'pending');

    mode = 'missing';
    const missing = await provider.getStatus(intent);
    assert.equal(missing.status, 'unknown');
    assert.equal(missing.rawStatus, 'NOT_FOUND');

    mode = 'rate';
    await assert.rejects(
      () => provider.getStatus(intent),
      (error) => error instanceof ProviderError && error.code === 'provider_rate_limited' && error.retryable === true,
    );

    mode = 'down';
    await assert.rejects(
      () => provider.getStatus(intent),
      (error) => error instanceof ProviderError && error.code === 'provider_unavailable' && error.retryable === true,
    );
  });

  test('webhooks non signés (signature optionnelle), parsing et décaissement refusé', async () => {
    const provider = new MtnMomoProvider(loadAggregatorConfig(MTN_ENV), {
      fetchImpl: async () => jsonResponse(500, {}),
    });
    const raw = Buffer.from(JSON.stringify({ referenceId: 'ref-1', externalId: 'WL-DEP-MTN00001', status: 'SUCCESSFUL' }));
    // Sans secret configuré, la vérification optionnelle échoue (mais l'en-tête absent est accepté par l'orchestrateur).
    assert.equal(provider.verifyWebhook(raw, { 'X-MTN-Signature': 'peu-importe' }), false);

    const withSecret = new MtnMomoProvider(
      loadAggregatorConfig({ ...MTN_ENV, MTN_MOMO_WEBHOOK_SECRET: 'mtn-whsec-test' }),
      { fetchImpl: async () => jsonResponse(500, {}) },
    );
    const signature = hmacSha256Hex('mtn-whsec-test', raw);
    assert.equal(withSecret.verifyWebhook(raw, { 'X-MTN-Signature': signature }), true);
    assert.equal(withSecret.verifyWebhook(raw, { 'X-MTN-Signature': `sha256=${signature}` }), true);
    assert.equal(withSecret.verifyWebhook(raw, { 'X-MTN-Signature': 'deadbeef' }), false);
    assert.equal(withSecret.verifyWebhook(raw, {}), false);

    const event = withSecret.parseWebhook(
      {
        referenceId: 'ref-1',
        externalId: 'WL-DEP-MTN00001',
        status: 'SUCCESSFUL',
        amount: 50000,
        currency: 'GNF',
      },
      raw,
    );
    assert.equal(event.reference, 'WL-DEP-MTN00001');
    assert.equal(event.providerRef, 'ref-1');
    assert.equal(event.status, 'succeeded');
    assert.equal(event.amountGnf, 50000);
    assert.equal(event.currency, 'GNF');

    await assert.rejects(
      () => withSecret.requestPayout({ reference: 'WL-WDR-1', amount_gnf: 10000 }),
      (error) => error instanceof ProviderError && error.code === 'payout_not_configured',
    );

    const missing = new MtnMomoProvider(loadAggregatorConfig({}), { fetchImpl: async () => jsonResponse(500, {}) });
    assert.equal(missing.isConfigured, false);
    assert.deepEqual(missing.missingConfig, [
      'MTN_MOMO_SUBSCRIPTION_KEY',
      'MTN_MOMO_API_USER',
      'MTN_MOMO_API_KEY',
    ]);
    await assert.rejects(
      () => missing.requestCollection({ reference: 'WL-DEP-1', amount_gnf: 10000, currency: 'GNF', phone_number: '+224622200001' }),
      (error) => error instanceof ProviderError && error.code === 'provider_not_configured',
    );
  });
});

// ---------------------------------------------------------------------------
// Sandbox
// ---------------------------------------------------------------------------

describe('passerelle sandbox', () => {
  test('jeton de checkout signé, paiement et retrait simulés', async () => {
    const config = loadAggregatorConfig({
      PAYMENTS_PROVIDER: 'sandbox',
      PAYMENTS_ALLOW_SANDBOX: '1',
      SANDBOX_WEBHOOK_SECRET: 'sandbox-whsec-test',
      PAYMENTS_PUBLIC_URL: 'https://backend.test',
      SANDBOX_PAYOUT_OUTCOME: 'success',
      SANDBOX_FLOAT_GNF: '7500000',
    });
    const provider = new SandboxProvider(config);
    assert.equal(provider.isConfigured, true);
    assert.equal(provider.payoutConfigured, true);

    const token = provider.checkoutToken('WL-DEP-SANDBOX1');
    assert.equal(token.length, 40);
    assert.equal(provider.verifyCheckoutToken('WL-DEP-SANDBOX1', token), true);
    assert.equal(provider.verifyCheckoutToken('WL-DEP-SANDBOX1', 'mauvais'), false);
    assert.equal(provider.verifyCheckoutToken('WL-DEP-AUTRE', token), false);

    const created = await provider.requestCollection({ reference: 'WL-DEP-SANDBOX1', amount_gnf: 30000, currency: 'GNF' });
    assert.equal(created.status, 'pending');
    assert.equal(
      created.paymentUrl,
      `https://backend.test/sandbox/checkout/WL-DEP-SANDBOX1?token=${token}`,
    );
    assert.equal(created.providerRef, 'sandbox-WL-DEP-SANDBOX1');

    const payout = await provider.requestPayout({ reference: 'WL-WDR-SANDBOX1', amount_gnf: 30000, currency: 'GNF' });
    assert.equal(payout.status, 'succeeded');
    assert.equal(payout.providerRef, 'sandbox-payout-WL-WDR-SANDBOX1');

    const raw = Buffer.from(JSON.stringify({ order_id: 'WL-DEP-SANDBOX1', status: 'SUCCESS' }));
    assert.equal(
      provider.verifyWebhook(raw, { 'X-Sandbox-Signature': hmacSha256Hex('sandbox-whsec-test', raw) }),
      true,
    );
    assert.equal(provider.verifyWebhook(raw, { 'X-Sandbox-Signature': 'mauvais' }), false);
    assert.deepEqual(await provider.getFloat(), { availableGnf: 7500000, currency: 'GNF', source: 'sandbox' });

    const disabled = new SandboxProvider(loadAggregatorConfig({ PAYMENTS_PROVIDER: 'sandbox' }));
    assert.equal(disabled.isConfigured, false);
    assert.deepEqual(disabled.missingConfig, ['PAYMENTS_ALLOW_SANDBOX']);
  });
});
