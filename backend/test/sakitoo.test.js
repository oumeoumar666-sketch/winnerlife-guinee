'use strict';

// Client Sakitoo SMS (backend uniquement) : contrat HTTP, en-têtes et
// traduction des erreurs. Aucune clé réelle : valeurs factices uniquement.

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const {
  SakitooError,
  createSakitooClient,
  createSakitooFromEnv,
  parseRetryAfter,
  DEFAULT_BASE_URL,
  CODE_LENGTH,
  TTL_SECONDS,
  MAX_ATTEMPTS,
} = require('../src/sakitoo');

const FAKE_KEY = 'sk_test_FAKEKEY_0123456789abcdef';
const FAKE_LIVE_KEY = 'sk_live_FAKEKEY_0123456789abcdef';

function jsonResponse(status, body, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', ...headers },
  });
}

describe('client Sakitoo SMS', () => {
  test('refuse une clé mal formée sans recopier la valeur fournie', () => {
    const mauvaise = 'valeur-secrete-a-ne-pas-journaliser';
    assert.throws(
      () => createSakitooClient({ apiKey: mauvaise }),
      (error) => {
        assert.match(error.message, /SAKITOO_API_KEY invalide/);
        assert.ok(!error.message.includes(mauvaise));
        return true;
      },
    );
    assert.throws(
      () => createSakitooClient({ apiKey: 'sk_live_' }),
      /SAKITOO_API_KEY invalide/,
    );
  });

  test('createSakitooFromEnv est désactivé sans clé ou sur SAKITOO_LOGIN_ENABLED=0', () => {
    assert.equal(createSakitooFromEnv({}), null);
    assert.equal(
      createSakitooFromEnv({
        SAKITOO_API_KEY: FAKE_KEY,
        SAKITOO_LOGIN_ENABLED: '0',
      }),
      null,
    );

    const client = createSakitooFromEnv({
      SAKITOO_API_KEY: FAKE_LIVE_KEY,
      SAKITOO_APP_NAME: 'MonApp',
      SAKITOO_SENDER_NAME: 'WINNERLIFE',
      SAKITOO_TEMPLATE: 'Code {CODE} ({MIN} min)',
      SAKITOO_BASE_URL: 'https://exemple.test///',
    });
    assert.equal(client.name, 'sakitoo');
    assert.equal(client.baseUrl, 'https://exemple.test');
    assert.equal(client.appName, 'MonApp');
    assert.equal(client.testMode, false);
    assert.equal(client.codeLength, CODE_LENGTH);
    assert.equal(client.ttlSeconds, TTL_SECONDS);
    assert.equal(client.maxAttempts, MAX_ATTEMPTS);
  });

  test('un modèle sans {CODE} est refusé sans exposer la clé', () => {
    assert.throws(
      () =>
        createSakitooFromEnv({
          SAKITOO_API_KEY: FAKE_KEY,
          SAKITOO_TEMPLATE: 'Modèle incomplet',
        }),
      (error) => {
        assert.match(error.message, /\{CODE\}/);
        assert.ok(!error.message.includes(FAKE_KEY));
        return true;
      },
    );
  });

  test('sendOtp appelle /api/otp/send avec le bon contrat et sans fuite de clé', async () => {
    const calls = [];
    const fetchImpl = async (url, init) => {
      calls.push({ url, init });
      return jsonResponse(200, {
        success: true,
        otp_id: 'otp_abc',
        expires_in: 300,
        max_attempts: 4,
        units: 1,
        message_cost: 1,
        sms_remaining: 12,
        test: true,
        request_id: 'req_1',
      });
    };
    const client = createSakitooClient({
      apiKey: FAKE_KEY,
      appName: 'WinnerLife GN',
      template: 'WinnerLife: {CODE}',
      senderName: 'WINNERLIFE',
      fetchImpl,
    });

    const sent = await client.sendOtp('+224620000000', {
      idempotencyKey: 'idem-1',
    });

    assert.equal(calls.length, 1);
    assert.equal(calls[0].url, `${DEFAULT_BASE_URL}/api/otp/send`);
    assert.equal(calls[0].init.method, 'POST');
    assert.equal(calls[0].init.headers.authorization, `Bearer ${FAKE_KEY}`);
    assert.equal(calls[0].init.headers['Idempotency-Key'], 'idem-1');
    assert.equal(calls[0].init.headers['content-type'], 'application/json');
    assert.deepEqual(JSON.parse(calls[0].init.body), {
      phone: '+224620000000',
      app_name: 'WinnerLife GN',
      channel: 'sms',
      length: 6,
      ttl: 600,
      max_attempts: 5,
      template: 'WinnerLife: {CODE}',
      sender_name: 'WINNERLIFE',
    });
    assert.deepEqual(sent, {
      otpId: 'otp_abc',
      expiresIn: 300,
      maxAttempts: 4,
      test: true,
      requestId: 'req_1',
    });
  });

  test('sendOtp sans clé d’idempotence ni modèle/sender reste minimal', async () => {
    const calls = [];
    const fetchImpl = async (url, init) => {
      calls.push({ url, init });
      return jsonResponse(200, {
        success: true,
        otp_id: '  otp_xyz  ',
        expires_in: 0,
        max_attempts: 'non numérique',
        test: false,
      });
    };
    const client = createSakitooClient({ apiKey: FAKE_KEY, fetchImpl });
    const sent = await client.sendOtp('+224620000001');
    assert.equal(calls[0].init.headers['Idempotency-Key'], undefined);
    assert.deepEqual(JSON.parse(calls[0].init.body), {
      phone: '+224620000001',
      app_name: 'WinnerLife',
      channel: 'sms',
      length: 6,
      ttl: 600,
      max_attempts: 5,
    });
    assert.deepEqual(sent, {
      otpId: 'otp_xyz',
      expiresIn: 600,
      maxAttempts: 5,
      test: false,
      requestId: null,
    });
  });

  test('verifyOtp transmet otp_id + code et lit valid/reason/attempts_left', async () => {
    const calls = [];
    const fetchImpl = async (url, init) => {
      calls.push({ url, init });
      return jsonResponse(200, {
        success: true,
        valid: false,
        reason: 'code_incorrect',
        attempts_left: 3,
        otp_id: 'otp_abc',
        request_id: 'req_2',
      });
    };
    const client = createSakitooClient({ apiKey: FAKE_KEY, fetchImpl });
    const result = await client.verifyOtp('otp_abc', '111111');

    assert.equal(calls[0].url, `${DEFAULT_BASE_URL}/api/otp/verify`);
    assert.equal(calls[0].init.headers.authorization, `Bearer ${FAKE_KEY}`);
    assert.equal(calls[0].init.headers['Idempotency-Key'], undefined);
    assert.deepEqual(JSON.parse(calls[0].init.body), {
      otp_id: 'otp_abc',
      code: '111111',
    });
    assert.deepEqual(result, {
      valid: false,
      reason: 'code_incorrect',
      attemptsLeft: 3,
      otpId: 'otp_abc',
      requestId: 'req_2',
    });
  });

  test('verifyOtp accepte un code valide sans reason', async () => {
    const fetchImpl = async () =>
      jsonResponse(200, {
        success: true,
        valid: true,
        otp_id: 'otp_abc',
        request_id: 'req_3',
      });
    const client = createSakitooClient({ apiKey: FAKE_KEY, fetchImpl });
    const result = await client.verifyOtp('otp_abc', '000000');
    assert.deepEqual(result, {
      valid: true,
      reason: null,
      attemptsLeft: null,
      otpId: 'otp_abc',
      requestId: 'req_3',
    });
  });

  test('une réponse 200 incohérente est traitée comme une erreur fournisseur', async () => {
    const client = createSakitooClient({
      apiKey: FAKE_KEY,
      fetchImpl: async () => jsonResponse(200, { success: false, otp_id: 'x' }),
    });
    await assert.rejects(
      () => client.sendOtp('+224620000000'),
      (error) =>
        error instanceof SakitooError &&
        error.code === 'INVALID_RESPONSE' &&
        error.status === 200,
    );

    const clientVerify = createSakitooClient({
      apiKey: FAKE_KEY,
      fetchImpl: async () => jsonResponse(200, { success: true }),
    });
    await assert.rejects(
      () => clientVerify.verifyOtp('otp_abc', '123456'),
      (error) =>
        error instanceof SakitooError && error.code === 'INVALID_RESPONSE',
    );
  });

  test('les erreurs HTTP sont traduites sans recopier le message fournisseur ni la clé', async () => {
    const cas = [
      {
        status: 429,
        body: {
          success: false,
          error: `Trop de requêtes pour ${FAKE_KEY}`,
          code: 'RATE_LIMIT_DAY',
          request_id: 'req_429',
        },
        headers: { 'retry-after': '120' },
        expected: { status: 429, code: 'RATE_LIMIT_DAY', retryAfter: 120 },
      },
      {
        status: 402,
        body: { success: false, error: 'Quota épuisé', code: 'SMS_QUOTA' },
        headers: {},
        expected: { status: 402, code: 'SMS_QUOTA', retryAfter: null },
      },
      {
        status: 422,
        body: { success: false, error: 'Non envoyé', code: 'SEND_FAILED' },
        headers: {},
        expected: { status: 422, code: 'SEND_FAILED', retryAfter: null },
      },
      {
        status: 401,
        body: { success: false, error: 'Clé invalide', code: 'UNAUTHORIZED' },
        headers: {},
        expected: { status: 401, code: 'UNAUTHORIZED', retryAfter: null },
      },
    ];

    for (const item of cas) {
      const client = createSakitooClient({
        apiKey: FAKE_KEY,
        fetchImpl: async () => jsonResponse(item.status, item.body, item.headers),
      });
      await assert.rejects(
        () => client.sendOtp('+224620000000'),
        (error) => {
          assert.ok(error instanceof SakitooError);
          assert.equal(error.status, item.expected.status);
          assert.equal(error.code, item.expected.code);
          assert.equal(error.retryAfter, item.expected.retryAfter);
          assert.ok(!error.message.includes(FAKE_KEY));
          assert.ok(!error.message.includes('Bearer'));
          if (item.body.request_id) {
            assert.equal(error.requestId, item.body.request_id);
          }
          return true;
        },
      );
    }
  });

  test('une panne réseau devient une SakitooError neutre', async () => {
    const client = createSakitooClient({
      apiKey: FAKE_KEY,
      fetchImpl: async () => {
        throw new Error(`connect ECONNREFUSED (Authorization: Bearer ${FAKE_KEY})`);
      },
    });
    await assert.rejects(
      () => client.sendOtp('+224620000000'),
      (error) => {
        assert.ok(error instanceof SakitooError);
        assert.equal(error.status, 0);
        assert.equal(error.message, 'Service Sakitoo injoignable');
        assert.ok(!error.message.includes(FAKE_KEY));
        assert.ok(!error.message.includes('Bearer'));
        return true;
      },
    );
  });

  test('parseRetryAfter accepte les secondes et la date HTTP', () => {
    const now = Date.parse('2026-01-01T00:00:00.000Z');
    assert.equal(parseRetryAfter('42', now), 42);
    assert.equal(
      parseRetryAfter('Thu, 01 Jan 2026 00:01:30 GMT', now),
      90,
    );
    assert.equal(parseRetryAfter('0', now), null);
    assert.equal(parseRetryAfter('-5', now), null);
    assert.equal(parseRetryAfter('', now), null);
    assert.equal(parseRetryAfter('bientôt', now), null);
    assert.equal(
      parseRetryAfter('Thu, 01 Jan 2026 00:00:00 GMT', now),
      null,
    );
    assert.equal(parseRetryAfter(null, now), null);
  });

  test('verifyOtp relaie une erreur 429 avec Retry-After', async () => {
    const client = createSakitooClient({
      apiKey: FAKE_KEY,
      fetchImpl: async () =>
        jsonResponse(
          429,
          {
            success: false,
            error: 'Trop de vérifications',
            code: 'RATE_LIMIT',
            request_id: 'req_v429',
          },
          { 'retry-after': '30' },
        ),
    });
    await assert.rejects(
      () => client.verifyOtp('otp_abc', '000000'),
      (error) =>
        error instanceof SakitooError &&
        error.status === 429 &&
        error.code === 'RATE_LIMIT' &&
        error.retryAfter === 30 &&
        error.requestId === 'req_v429',
    );
  });
});
