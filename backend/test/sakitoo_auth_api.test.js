'use strict';

// Connexion / inscription par téléphone via Sakitoo SMS et liaison
// e-mail ↔ téléphone. Un faux serveur Sakitoo local (clé de test factice)
// remplace l'API réelle : aucun SMS n'est envoyé, aucune clé n'est exposée.
// La même suite tourne sur le stockage mémoire et sur PostgreSQL (pg-mem).

const http = require('node:http');
const { test, describe, before, after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');
const { ApiError } = require('../src/store');
const { createSakitooClient } = require('../src/sakitoo');

const FAKE_KEY = 'sk_test_FAKEKEY_Sakitoo0123456789';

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

async function call(base, method, path, { token, body } = {}) {
  const headers = {};
  if (body !== undefined) headers['content-type'] = 'application/json';
  if (token) headers.authorization = `Bearer ${token}`;
  const response = await fetch(`${base}/api${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const payload = await response.json().catch(() => null);
  return {
    status: response.status,
    body: payload,
    headers: response.headers,
  };
}

function extractCode(message) {
  return /(\d{6})/.exec(message?.text ?? '')?.[1] ?? null;
}

/** Faux serveur Sakitoo minimal mais fidèle au contrat public. */
function createFakeSakitoo(apiKey) {
  const state = {
    apiKey,
    requests: [],
    otps: new Map(),
    sequence: 0,
    failNext: null,
    verifyOverrides: new Map(),
    testFlag: false,
    expiresIn: 600,
  };

  const reply = (res, status, payload, headers = {}) => {
    res.writeHead(status, { 'content-type': 'application/json', ...headers });
    res.end(JSON.stringify(payload));
  };

  const server = http.createServer(async (req, res) => {
    try {
      const chunks = [];
      for await (const chunk of req) chunks.push(chunk);
      let body = {};
      try {
        body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}');
      } catch {
        body = {};
      }
      state.requests.push({
        method: req.method,
        url: req.url,
        headers: req.headers,
        body,
      });

      if (state.failNext) {
        const failure = state.failNext;
        state.failNext = null;
        return reply(
          res,
          failure.status,
          failure.body ?? {
            success: false,
            error: 'Échec simulé',
            code: failure.code ?? null,
            request_id: 'req_fail',
          },
          failure.headers ?? {},
        );
      }

      if (req.headers.authorization !== `Bearer ${apiKey}`) {
        return reply(res, 401, {
          success: false,
          error: 'Clé API invalide',
          code: 'UNAUTHORIZED',
          request_id: 'req_auth',
        });
      }

      if (req.method === 'POST' && req.url === '/api/otp/send') {
        state.sequence += 1;
        // Préfixe distinct de `potp_…` (identifiant de défi local) pour que
        // les tests d'absence de fuite ne confondent pas les deux chaînes.
        const otpId = `sakitoo_otp_${state.sequence}`;
        const code = String(100000 + ((state.sequence * 7919) % 899999));
        const maxAttempts = Number.isInteger(body.max_attempts)
          ? body.max_attempts
          : 5;
        state.otps.set(otpId, {
          id: otpId,
          phone: body.phone,
          code,
          maxAttempts,
          attemptsLeft: maxAttempts,
          status: 'pending',
          payload: body,
        });
        const payload = {
          success: true,
          otp_id: otpId,
          expires_in: state.expiresIn,
          max_attempts: maxAttempts,
          units: 1,
          message_cost: 1,
          sms_remaining: 100,
          test: state.testFlag,
          request_id: `req_send_${state.sequence}`,
        };
        state.idempotency ??= new Map();
        const idem = req.headers['idempotency-key'];
        if (idem) state.idempotency.set(idem, payload);
        return reply(res, 200, payload);
      }

      if (req.method === 'POST' && req.url === '/api/otp/verify') {
        const otp = state.otps.get(String(body.otp_id ?? ''));
        const requestId = 'req_verify';
        if (!otp) {
          return reply(res, 400, {
            success: false,
            error: 'OTP introuvable',
            code: 'OTP_NOT_FOUND',
            request_id: requestId,
          });
        }
        const override = state.verifyOverrides.get(otp.id);
        if (override) {
          return reply(
            res,
            override.status ?? 200,
            override.body,
            override.headers ?? {},
          );
        }
        if (otp.status === 'verified') {
          return reply(res, 200, {
            success: true,
            valid: false,
            reason: 'deja_utilise',
            attempts_left: 0,
            otp_id: otp.id,
            request_id: requestId,
          });
        }
        if (otp.status === 'locked') {
          return reply(res, 200, {
            success: true,
            valid: false,
            reason: 'trop_d_essais',
            attempts_left: 0,
            otp_id: otp.id,
            request_id: requestId,
          });
        }
        if (otp.status === 'expired') {
          return reply(res, 200, {
            success: true,
            valid: false,
            reason: 'expire',
            attempts_left: 0,
            otp_id: otp.id,
            request_id: requestId,
          });
        }
        if (String(body.code ?? '') !== otp.code) {
          otp.attemptsLeft -= 1;
          if (otp.attemptsLeft <= 0) {
            otp.status = 'locked';
            return reply(res, 200, {
              success: true,
              valid: false,
              reason: 'trop_d_essais',
              attempts_left: 0,
              otp_id: otp.id,
              request_id: requestId,
            });
          }
          return reply(res, 200, {
            success: true,
            valid: false,
            reason: 'code_incorrect',
            attempts_left: otp.attemptsLeft,
            otp_id: otp.id,
            request_id: requestId,
          });
        }
        otp.status = 'verified';
        return reply(res, 200, {
          success: true,
          valid: true,
          attempts_left: otp.attemptsLeft,
          otp_id: otp.id,
          request_id: requestId,
        });
      }

      return reply(res, 404, {
        success: false,
        error: 'Route inconnue',
        code: 'NOT_FOUND',
        request_id: 'req_404',
      });
    } catch (error) {
      return reply(res, 500, {
        success: false,
        error: 'Erreur faux serveur',
        code: 'FAKE_ERROR',
      });
    }
  });

  return { state, server };
}

function latestOtpForPhone(state, phone) {
  let latest = null;
  for (const otp of state.otps.values()) {
    if (otp.phone !== phone) continue;
    if (!latest || Number(otp.id.split('_').pop()) > Number(latest.id.split('_').pop())) {
      latest = otp;
    }
  }
  return latest;
}

function requestsFor(state, url, phone) {
  return state.requests.filter(
    (entry) =>
      entry.method === 'POST' &&
      entry.url === url &&
      (phone === undefined || entry.body?.phone === phone),
  );
}

async function createEmailAccount(base, sentEmails, address) {
  const before = sentEmails.length;
  const requested = await call(base, 'POST', '/auth/request-email-code', {
    body: { email: address },
  });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  assert.ok(sentEmails.length > before);
  const code = extractCode(sentEmails.at(-1));
  assert.ok(code, 'le code e-mail doit être extrait du message');
  const verified = await call(base, 'POST', '/auth/verify-email-code', {
    body: { email: address, code },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  return {
    token: verified.body.token,
    userId: verified.body.userId,
    email: address,
  };
}

async function signUpWithPhone(base, fake, phone) {
  const requested = await call(base, 'POST', '/auth/phone/request-code', {
    body: { phone },
  });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  const otp = latestOtpForPhone(fake.state, requested.body.phone);
  assert.ok(otp, 'le faux Sakitoo doit avoir créé un OTP');
  const verified = await call(base, 'POST', '/auth/phone/verify-code', {
    body: { challengeId: requested.body.challengeId, code: otp.code },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  return {
    ...verified.body,
    challengeId: requested.body.challengeId,
    code: otp.code,
    phone: requested.body.phone,
  };
}

function wrongCodeFor(code) {
  return code === '000001' ? '000002' : '000001';
}

function suite(name, options) {
  describe(name, () => {
    let built;
    let base;
    let sentEmails;
    let fake;
    let fakeServer;
    let firebaseIdentities;

    before(async () => {
      sentEmails = [];
      firebaseIdentities = new Map();
      fake = createFakeSakitoo(FAKE_KEY);
      const fakeUrl = await listen(fake.server);
      fakeServer = fake.server;
      const sakitoo = createSakitooClient({
        apiKey: FAKE_KEY,
        baseUrl: fakeUrl,
      });

      built = await buildServer({
        seed: false,
        exposeCodes: false,
        adminToken: null,
        pool: options?.pool ?? null,
        email: {
          name: 'fake-email',
          async send(message) {
            sentEmails.push(message);
            return { provider: 'fake-email', delivered: true };
          },
        },
        smsLoginEnabled: false,
        sakitoo,
        firebase: {
          enabled: true,
          projectId: 'winnerlife-test',
          async verify(idToken) {
            const identity = firebaseIdentities.get(idToken);
            if (!identity) {
              throw new ApiError(
                'invalid_firebase_token',
                'Jeton Firebase invalide',
                401,
              );
            }
            return { ...identity, projectId: 'winnerlife-test' };
          },
        },
        firebasePublicConfig: {
          projectId: 'winnerlife-test',
          apiKey: 'cle-publique-de-test',
        },
      });
      base = await listen(built.server);
    });

    after(async () => {
      await stop(built);
      await new Promise((resolve) => fakeServer.close(resolve));
    });

    beforeEach(() => {
      sentEmails.length = 0;
      firebaseIdentities.clear();
      fake.state.failNext = null;
      fake.state.verifyOverrides.clear();
      fake.state.testFlag = false;
      fake.state.expiresIn = 600;
    });

    test('la configuration publique annonce Sakitoo pour le téléphone', async () => {
      const response = await call(base, 'GET', '/auth/config');
      assert.equal(response.status, 200);
      assert.equal(response.body.success, true);
      assert.equal(response.body.emailLoginEnabled, true);
      assert.equal(response.body.phoneLoginEnabled, true);
      assert.equal(response.body.phoneProvider, 'sakitoo');
      assert.equal(response.body.phoneCodeLength, 6);
      assert.equal(response.body.firebaseLoginEnabled, true);
      assert.ok(!JSON.stringify(response.body).includes(FAKE_KEY));
    });

    test('inscription par téléphone : le code est vérifié auprès de Sakitoo puis ouvre la session', async () => {
      const phone = '620100001';
      const normalized = '+224620100001';
      const requested = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone: '620 10 00 01' },
      });
      assert.equal(requested.status, 200, JSON.stringify(requested.body));
      assert.equal(requested.body.success, true);
      assert.equal(requested.body.phone, normalized);
      assert.ok(requested.body.challengeId);
      assert.equal(requested.body.expiresIn, 600);
      assert.equal(requested.body.codeLength, 6);
      assert.equal(requested.body.maxAttempts, 5);
      assert.equal(requested.body.message, 'Code envoyé par SMS');
      assert.equal(requested.body.testMode, undefined);
      assert.equal(requested.body.devCode, undefined);

      const otp = latestOtpForPhone(fake.state, normalized);
      assert.ok(otp);
      const sendRequests = requestsFor(fake.state, '/api/otp/send', normalized);
      assert.equal(sendRequests.length, 1);
      assert.equal(sendRequests[0].headers.authorization, `Bearer ${FAKE_KEY}`);
      assert.ok(sendRequests[0].headers['idempotency-key']);
      assert.deepEqual(sendRequests[0].body, {
        phone: normalized,
        app_name: 'WinnerLife',
        channel: 'sms',
        length: 6,
        ttl: 600,
        max_attempts: 5,
      });
      const serialized = JSON.stringify(requested.body);
      assert.ok(!serialized.includes(FAKE_KEY));
      assert.ok(!serialized.includes(otp.id), 'l’otp_id Sakitoo reste côté serveur');
      assert.ok(!serialized.includes(otp.code), 'le code ne revient jamais au client');

      const wrongCode = wrongCodeFor(otp.code);
      const rejected = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: wrongCode },
      });
      assert.equal(rejected.status, 400, JSON.stringify(rejected.body));
      assert.equal(rejected.body.code, 'invalid_code');
      assert.equal(rejected.body.attemptsLeft, 4);

      const verified = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(verified.status, 200, JSON.stringify(verified.body));
      assert.equal(verified.body.success, true);
      assert.equal(verified.body.provider, 'sakitoo');
      assert.equal(verified.body.isNewAccount, true);
      assert.ok(verified.body.token);
      assert.equal(verified.body.userId.startsWith('user_'), true);
      assert.equal(verified.body.phone, normalized);
      assert.equal(verified.body.email, null);
      assert.equal(verified.body.displayName, 'Joueur 0001');
      assert.equal(verified.body.balanceGNF, 0);
      assert.ok(!JSON.stringify(verified.body).includes(otp.code));
      assert.ok(!JSON.stringify(verified.body).includes(otp.id));

      const me = await call(base, 'GET', '/me', { token: verified.body.token });
      assert.equal(me.status, 200);
      assert.equal(me.body.userId, verified.body.userId);
      assert.equal(me.body.phone, normalized);
      assert.equal(me.body.linkedPhone, normalized);
      assert.equal(me.body.email, null);
      assert.equal(me.body.displayName, 'Joueur 0001');

      // Rejouer le même défi ne rappelle pas Sakitoo et ne rouvre pas de session.
      const verifyCallsBefore = requestsFor(fake.state, '/api/otp/verify').length;
      const replay = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(replay.status, 400);
      assert.equal(replay.body.code, 'code_already_used');
      assert.equal(
        requestsFor(fake.state, '/api/otp/verify').length,
        verifyCallsBefore,
      );
    });

    test('un code expiré est refusé et le défi est consommé', async () => {
      const phone = '+224620100002';
      const requested = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(requested.status, 200, JSON.stringify(requested.body));
      const otp = latestOtpForPhone(fake.state, phone);
      otp.status = 'expired';

      const expired = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(expired.status, 400, JSON.stringify(expired.body));
      assert.equal(expired.body.code, 'code_expired');
      assert.match(expired.body.error, /expiré/);

      const replay = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(replay.status, 400);
      assert.equal(replay.body.code, 'code_already_used');
    });

    test('trop de codes erronés verrouille le défi (429 + Retry-After)', async () => {
      const phone = '+224620100003';
      const requested = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(requested.status, 200, JSON.stringify(requested.body));
      const otp = latestOtpForPhone(fake.state, phone);
      const wrongCode = wrongCodeFor(otp.code);

      for (let attempt = 1; attempt <= 4; attempt += 1) {
        const response = await call(base, 'POST', '/auth/phone/verify-code', {
          body: { challengeId: requested.body.challengeId, code: wrongCode },
        });
        assert.equal(response.status, 400, JSON.stringify(response.body));
        assert.equal(response.body.code, 'invalid_code');
        assert.equal(response.body.attemptsLeft, 5 - attempt);
      }

      const locked = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: wrongCode },
      });
      assert.equal(locked.status, 429, JSON.stringify(locked.body));
      assert.equal(locked.body.code, 'too_many_attempts');
      assert.equal(locked.body.retryAfter, 900);
      assert.equal(locked.headers.get('retry-after'), '900');

      const verifyCallsBefore = requestsFor(fake.state, '/api/otp/verify').length;
      const afterLock = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(afterLock.status, 400);
      assert.equal(afterLock.body.code, 'code_already_used');
      assert.equal(
        requestsFor(fake.state, '/api/otp/verify').length,
        verifyCallsBefore,
      );
    });

    test('délai de renvoi local, numéro invalide et défi inconnu', async () => {
      const phone = '+224620100004';
      const first = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(first.status, 200, JSON.stringify(first.body));
      const sendsBefore = requestsFor(fake.state, '/api/otp/send', phone).length;

      const tooSoon = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(tooSoon.status, 429, JSON.stringify(tooSoon.body));
      assert.equal(tooSoon.body.code, 'too_many_requests');
      assert.ok(tooSoon.body.retryAfter >= 1 && tooSoon.body.retryAfter <= 30);
      assert.equal(
        tooSoon.headers.get('retry-after'),
        String(tooSoon.body.retryAfter),
      );
      assert.equal(
        requestsFor(fake.state, '/api/otp/send', phone).length,
        sendsBefore,
        'le renvoi bloqué ne doit pas rappeler Sakitoo',
      );

      const invalid = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone: 'pas-un-numero' },
      });
      assert.equal(invalid.status, 400);
      assert.equal(invalid.body.code, 'invalid_phone');

      const foreign = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone: '+33612345678' },
      });
      assert.equal(foreign.status, 400);
      assert.equal(foreign.body.code, 'invalid_phone');

      const unknownChallenge = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: 'potp_inconnu', code: '123456' },
      });
      assert.equal(unknownChallenge.status, 400);
      assert.equal(unknownChallenge.body.code, 'challenge_not_found');

      const noChallenge = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { code: '123456' },
      });
      assert.equal(noChallenge.status, 400);
      assert.equal(noChallenge.body.code, 'challenge_not_found');
    });

    test('un code mal formé est refusé sans appel à Sakitoo', async () => {
      const phone = '+224620100005';
      const requested = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(requested.status, 200, JSON.stringify(requested.body));
      const verifyBefore = requestsFor(fake.state, '/api/otp/verify').length;

      for (const code of ['abc', '123', '1234567', '']) {
        const response = await call(base, 'POST', '/auth/phone/verify-code', {
          body: { challengeId: requested.body.challengeId, code },
        });
        assert.equal(response.status, 400, JSON.stringify(response.body));
        assert.equal(response.body.code, 'invalid_code');
      }
      assert.equal(
        requestsFor(fake.state, '/api/otp/verify').length,
        verifyBefore,
      );

      const otp = latestOtpForPhone(fake.state, phone);
      assert.equal(otp.attemptsLeft, 5);
      const verified = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: requested.body.challengeId, code: otp.code },
      });
      assert.equal(verified.status, 200, JSON.stringify(verified.body));
    });

    test('les erreurs Sakitoo sont traduites sans fuite de clé ni de message fournisseur', async () => {
      const phone = '+224620100006';
      const warnings = [];
      const originalWarn = console.warn;
      console.warn = (...args) => {
        warnings.push(args.join(' '));
      };
      try {
        const cases = [
          {
            failure: {
              status: 429,
              code: 'OTP_PHONE_LIMIT',
              headers: { 'retry-after': '120' },
              body: {
                success: false,
                error: `Limite pour ${FAKE_KEY}`,
                code: 'OTP_PHONE_LIMIT',
                request_id: 'req_1',
              },
            },
            expectStatus: 429,
            expectCode: 'otp_phone_limit',
            expectRetryAfter: '120',
          },
          {
            failure: {
              status: 429,
              code: 'RATE_LIMIT_DAY',
              headers: { 'retry-after': '3600' },
              body: {
                success: false,
                error: 'Plafond journalier',
                code: 'RATE_LIMIT_DAY',
              },
            },
            expectStatus: 429,
            expectCode: 'sms_daily_limit',
            expectRetryAfter: '3600',
          },
          {
            failure: {
              status: 429,
              code: 'OTP_PHONE_LOCKED',
              headers: { 'retry-after': '900' },
              body: {
                success: false,
                error: 'Numéro temporairement bloqué',
                code: 'OTP_PHONE_LOCKED',
              },
            },
            expectStatus: 429,
            expectCode: 'otp_phone_locked',
            expectRetryAfter: '900',
          },
          {
            failure: {
              status: 429,
              code: 'RATE_LIMIT',
              headers: { 'retry-after': '60' },
              body: { success: false, error: 'Trop de requêtes', code: 'RATE_LIMIT' },
            },
            expectStatus: 429,
            expectCode: 'too_many_requests',
            expectRetryAfter: '60',
          },
          {
            failure: {
              status: 402,
              code: 'SMS_QUOTA',
              body: { success: false, error: 'Quota SMS épuisé', code: 'SMS_QUOTA' },
            },
            expectStatus: 503,
            expectCode: 'sms_unavailable',
          },
          {
            failure: {
              status: 422,
              code: 'SEND_FAILED',
              body: { success: false, error: 'Non envoyé', code: 'SEND_FAILED' },
            },
            expectStatus: 502,
            expectCode: 'sms_send_failed',
          },
          {
            failure: {
              status: 401,
              code: 'UNAUTHORIZED',
              body: { success: false, error: 'Clé invalide', code: 'UNAUTHORIZED' },
            },
            expectStatus: 503,
            expectCode: 'sms_unavailable',
          },
          {
            failure: {
              status: 403,
              code: 'SENDER_PENDING',
              body: { success: false, error: 'Sender en attente', code: 'SENDER_PENDING' },
            },
            expectStatus: 503,
            expectCode: 'sms_unavailable',
          },
          {
            failure: {
              status: 400,
              code: 'TEMPLATE_INVALID',
              body: { success: false, error: 'Template invalide', code: 'TEMPLATE_INVALID' },
            },
            expectStatus: 503,
            expectCode: 'sms_unavailable',
          },
          {
            failure: {
              status: 400,
              code: 'PHONE_INVALID',
              body: { success: false, error: 'Numéro refusé', code: 'PHONE_INVALID' },
            },
            expectStatus: 400,
            expectCode: 'invalid_phone',
          },
          {
            failure: {
              status: 503,
              code: 'UPSTREAM_DOWN',
              body: { success: false, error: 'Indisponible', code: 'UPSTREAM_DOWN' },
            },
            expectStatus: 503,
            expectCode: 'sms_unavailable',
          },
        ];

        for (const item of cases) {
          fake.state.failNext = {
            status: item.failure.status,
            body: item.failure.body,
            headers: item.failure.headers ?? {},
          };
          const response = await call(base, 'POST', '/auth/phone/request-code', {
            body: { phone },
          });
          assert.equal(
            response.status,
            item.expectStatus,
            `${item.failure.code} → ${JSON.stringify(response.body)}`,
          );
          assert.equal(response.body.success, false);
          assert.equal(response.body.code, item.expectCode);
          if (item.expectRetryAfter) {
            assert.equal(
              response.headers.get('retry-after'),
              item.expectRetryAfter,
            );
            assert.equal(
              String(response.body.retryAfter),
              item.expectRetryAfter,
            );
          }
          const serialized = JSON.stringify(response.body);
          assert.ok(!serialized.includes(FAKE_KEY));
          assert.ok(!serialized.includes('Limite pour'));
          assert.equal(response.body.otp_id, undefined);
          assert.equal(response.body.otpId, undefined);
          assert.equal(response.body.challengeId, undefined);
        }

        // Aucun échec fournisseur n'a créé de défi utilisable.
        const afterFailures = await call(base, 'POST', '/auth/phone/verify-code', {
          body: { challengeId: 'potp_inexistant', code: '123456' },
        });
        assert.equal(afterFailures.status, 400);
        assert.equal(afterFailures.body.code, 'challenge_not_found');

        const logText = warnings.join('\n');
        assert.ok(!logText.includes(FAKE_KEY), 'la clé ne doit jamais être journalisée');
        assert.ok(!logText.includes('Limite pour'), 'le message fournisseur reste dehors');
        assert.match(logText, /\[sakitoo\]/);

        // Le service redevient disponible pour une demande normale.
        const recovered = await call(base, 'POST', '/auth/phone/request-code', {
          body: { phone },
        });
        assert.equal(recovered.status, 200, JSON.stringify(recovered.body));
      } finally {
        console.warn = originalWarn;
      }
    });

    test('un compte bloqué ne peut pas demander de code téléphone', async () => {
      const phone = '+224620100007';
      const account = await signUpWithPhone(base, fake, phone);
      await built.store.setPlayerBlocked(account.userId, {
        blocked: true,
        reason: 'Test de blocage',
      });
      const sendsBefore = requestsFor(fake.state, '/api/otp/send', phone).length;

      const requested = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(requested.status, 403, JSON.stringify(requested.body));
      assert.equal(requested.body.code, 'account_blocked');
      assert.equal(
        requestsFor(fake.state, '/api/otp/send', phone).length,
        sendsBefore,
      );

      const me = await call(base, 'GET', '/me', { token: account.token });
      assert.equal(me.status, 403);
      assert.equal(me.body.code, 'account_blocked');
    });

    test('un numéro lié à un compte e-mail ouvre le même compte, e-mail conservé', async () => {
      const emailAccount = await createEmailAccount(
        base,
        sentEmails,
        'lie.phone@example.com',
      );
      const phone = '+224620100008';

      const linkRequest = await call(base, 'POST', '/auth/phone/link/request-code', {
        token: emailAccount.token,
        body: { phone },
      });
      assert.equal(linkRequest.status, 200, JSON.stringify(linkRequest.body));
      assert.equal(linkRequest.body.phone, phone);
      assert.ok(linkRequest.body.challengeId);
      const linkOtp = latestOtpForPhone(fake.state, phone);
      assert.equal(linkOtp.payload.app_name, 'WinnerLife');

      const badLink = await call(base, 'POST', '/auth/phone/link/verify-code', {
        token: emailAccount.token,
        body: {
          challengeId: linkRequest.body.challengeId,
          code: wrongCodeFor(linkOtp.code),
        },
      });
      assert.equal(badLink.status, 400, JSON.stringify(badLink.body));
      assert.equal(badLink.body.code, 'invalid_code');
      assert.equal(badLink.body.attemptsLeft, 4);

      const linked = await call(base, 'POST', '/auth/phone/link/verify-code', {
        token: emailAccount.token,
        body: { challengeId: linkRequest.body.challengeId, code: linkOtp.code },
      });
      assert.equal(linked.status, 200, JSON.stringify(linked.body));
      assert.equal(linked.body.success, true);
      assert.equal(linked.body.userId, emailAccount.userId);
      assert.equal(linked.body.phone, phone);
      assert.equal(linked.body.email, 'lie.phone@example.com');

      const meAfterLink = await call(base, 'GET', '/me', {
        token: emailAccount.token,
      });
      assert.equal(meAfterLink.status, 200);
      assert.equal(meAfterLink.body.phone, phone);
      assert.equal(meAfterLink.body.linkedPhone, phone);
      assert.equal(meAfterLink.body.email, 'lie.phone@example.com');

      // Connexion par téléphone : le compte existant est retrouvé, pas recréé.
      const loginRequest = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone },
      });
      assert.equal(loginRequest.status, 200, JSON.stringify(loginRequest.body));
      const loginOtp = latestOtpForPhone(fake.state, phone);
      assert.notEqual(loginOtp.id, linkOtp.id);
      const logged = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: loginRequest.body.challengeId, code: loginOtp.code },
      });
      assert.equal(logged.status, 200, JSON.stringify(logged.body));
      assert.equal(logged.body.userId, emailAccount.userId);
      assert.equal(logged.body.isNewAccount, false);
      assert.equal(logged.body.email, 'lie.phone@example.com');
      assert.equal(logged.body.phone, phone);
      assert.ok(logged.body.token);
      assert.notEqual(logged.body.token, emailAccount.token);

      const me = await call(base, 'GET', '/me', { token: logged.body.token });
      assert.equal(me.status, 200);
      assert.equal(me.body.userId, emailAccount.userId);
      assert.equal(me.body.email, 'lie.phone@example.com');
      assert.equal(me.body.phone, phone);
      assert.equal(me.body.linkedPhone, phone);
    });

    test('liaison téléphone : doublons, changements et défis d’un autre compte refusés', async () => {
      const accountA = await createEmailAccount(
        base,
        sentEmails,
        'phone.conflit.a@example.com',
      );
      const accountB = await createEmailAccount(
        base,
        sentEmails,
        'phone.conflit.b@example.com',
      );
      const phone = '+224620100009';
      const otherPhone = '+224620100010';

      const unauthenticated = await call(
        base,
        'POST',
        '/auth/phone/link/request-code',
        { body: { phone } },
      );
      assert.equal(unauthenticated.status, 401);
      assert.equal(unauthenticated.body.code, 'unauthorized');

      const linkA = await call(base, 'POST', '/auth/phone/link/request-code', {
        token: accountA.token,
        body: { phone },
      });
      assert.equal(linkA.status, 200, JSON.stringify(linkA.body));
      const otpA = latestOtpForPhone(fake.state, phone);

      // B ne peut ni utiliser le défi de A ni réclamer le même numéro.
      const stolen = await call(base, 'POST', '/auth/phone/link/verify-code', {
        token: accountB.token,
        body: { challengeId: linkA.body.challengeId, code: otpA.code },
      });
      assert.equal(stolen.status, 400, JSON.stringify(stolen.body));
      assert.equal(stolen.body.code, 'challenge_not_found');
      assert.equal(otpA.status, 'pending');

      const linkedA = await call(base, 'POST', '/auth/phone/link/verify-code', {
        token: accountA.token,
        body: { challengeId: linkA.body.challengeId, code: otpA.code },
      });
      assert.equal(linkedA.status, 200, JSON.stringify(linkedA.body));
      assert.equal(linkedA.body.phone, phone);

      // Une fois le numéro lié à A, B ne peut plus le réclamer ni relancer
      // d'envoi Sakitoo pour ce numéro.
      const sendsBefore = requestsFor(fake.state, '/api/otp/send', phone).length;
      const taken = await call(base, 'POST', '/auth/phone/link/request-code', {
        token: accountB.token,
        body: { phone },
      });
      assert.equal(taken.status, 409, JSON.stringify(taken.body));
      assert.equal(taken.body.code, 'phone_in_use');
      assert.equal(
        requestsFor(fake.state, '/api/otp/send', phone).length,
        sendsBefore,
      );

      const samePhone = await call(base, 'POST', '/auth/phone/link/request-code', {
        token: accountA.token,
        body: { phone },
      });
      assert.equal(samePhone.status, 400, JSON.stringify(samePhone.body));
      assert.equal(samePhone.body.code, 'phone_already_linked');

      const changePhone = await call(
        base,
        'POST',
        '/auth/phone/link/request-code',
        { token: accountA.token, body: { phone: otherPhone } },
      );
      assert.equal(changePhone.status, 409, JSON.stringify(changePhone.body));
      assert.equal(changePhone.body.code, 'phone_already_linked');

      // Le numéro est bien lié au compte A uniquement.
      const meB = await call(base, 'GET', '/me', { token: accountB.token });
      assert.equal(meB.body.phone, null);
      assert.equal(meB.body.linkedPhone, null);
      const meA = await call(base, 'GET', '/me', { token: accountA.token });
      assert.equal(meA.body.phone, phone);
      assert.equal(meA.body.linkedPhone, phone);
    });

    test('liaison e-mail d’un compte téléphone : code vérifié, unicité, puis Firebase retrouve le compte', async () => {
      const phone = '+224620100011';
      const phoneAccount = await signUpWithPhone(base, fake, phone);
      const address = 'telephone.lie@example.com';

      const emailsBefore = sentEmails.length;
      const requested = await call(base, 'POST', '/auth/email/link/request-code', {
        token: phoneAccount.token,
        body: { email: 'Telephone.Lie@Example.com' },
      });
      assert.equal(requested.status, 200, JSON.stringify(requested.body));
      assert.equal(requested.body.success, true);
      assert.equal(requested.body.email, address);
      assert.equal(requested.body.message, 'Code envoyé par e-mail');
      assert.equal(requested.body.devCode, undefined);
      assert.equal(sentEmails.length, emailsBefore + 1);
      const message = sentEmails.at(-1);
      assert.equal(message.to, address);
      assert.match(message.subject, /confirmez votre adresse e-mail/i);
      assert.match(message.html, /WINNERLIFE/);
      const code = extractCode(message);
      assert.ok(code);
      assert.ok(!JSON.stringify(requested.body).includes(code));

      const wrong = await call(base, 'POST', '/auth/email/link/verify-code', {
        token: phoneAccount.token,
        body: { email: address, code: wrongCodeFor(code) },
      });
      assert.equal(wrong.status, 400, JSON.stringify(wrong.body));
      assert.equal(wrong.body.code, 'invalid_code');

      const linked = await call(base, 'POST', '/auth/email/link/verify-code', {
        token: phoneAccount.token,
        body: { email: address, code },
      });
      assert.equal(linked.status, 200, JSON.stringify(linked.body));
      assert.equal(linked.body.success, true);
      assert.equal(linked.body.userId, phoneAccount.userId);
      assert.equal(linked.body.email, address);

      const me = await call(base, 'GET', '/me', { token: phoneAccount.token });
      assert.equal(me.status, 200);
      assert.equal(me.body.email, address);
      assert.equal(me.body.phone, phone);
      assert.equal(me.body.linkedPhone, phone);
      assert.equal(me.body.userId, phoneAccount.userId);

      // Impossible de relier une deuxième adresse ou de reprendre la même.
      const sameEmail = await call(base, 'POST', '/auth/email/link/request-code', {
        token: phoneAccount.token,
        body: { email: address },
      });
      assert.equal(sameEmail.status, 400, JSON.stringify(sameEmail.body));
      assert.equal(sameEmail.body.code, 'email_already_linked');

      const otherEmail = await call(base, 'POST', '/auth/email/link/request-code', {
        token: phoneAccount.token,
        body: { email: 'autre.adresse@example.com' },
      });
      assert.equal(otherEmail.status, 409, JSON.stringify(otherEmail.body));
      assert.equal(otherEmail.body.code, 'email_already_linked');

      // Un autre compte ne peut pas réclamer une adresse déjà liée.
      const secondPhone = await signUpWithPhone(
        base,
        fake,
        '+224620100012',
      );
      const taken = await call(base, 'POST', '/auth/email/link/request-code', {
        token: secondPhone.token,
        body: { email: address },
      });
      assert.equal(taken.status, 409, JSON.stringify(taken.body));
      assert.equal(taken.body.code, 'email_in_use');

      // La connexion Firebase avec cette adresse ouvre le compte téléphone lié.
      firebaseIdentities.set('jeton-firebase-lie', {
        uid: 'firebase-uid-lie',
        email: address,
        displayName: 'Compte lié',
      });
      const viaFirebase = await call(base, 'POST', '/auth/firebase', {
        body: { idToken: 'jeton-firebase-lie' },
      });
      assert.equal(viaFirebase.status, 200, JSON.stringify(viaFirebase.body));
      assert.equal(viaFirebase.body.userId, phoneAccount.userId);
      assert.equal(viaFirebase.body.email, address);
      assert.equal(viaFirebase.body.phone, phone);
    });

    test('liaison e-mail : une adresse invalide et une demande non authentifiée sont refusées', async () => {
      const phoneAccount = await signUpWithPhone(base, fake, '+224620100013');
      const unauthenticated = await call(
        base,
        'POST',
        '/auth/email/link/request-code',
        { body: { email: 'personne@example.com' } },
      );
      assert.equal(unauthenticated.status, 401);
      assert.equal(unauthenticated.body.code, 'unauthorized');

      const invalid = await call(base, 'POST', '/auth/email/link/request-code', {
        token: phoneAccount.token,
        body: { email: 'pas-une-adresse' },
      });
      assert.equal(invalid.status, 400, JSON.stringify(invalid.body));
      assert.equal(invalid.body.code, 'invalid_email');
      assert.equal(sentEmails.length, 0);

      const emptyCode = await call(base, 'POST', '/auth/email/link/verify-code', {
        token: phoneAccount.token,
        body: { email: 'valide@example.com', code: '   ' },
      });
      assert.equal(emptyCode.status, 400, JSON.stringify(emptyCode.body));
      assert.equal(emptyCode.body.code, 'invalid_code');
    });
  });
}

suite('auth téléphone Sakitoo (mémoire)', { pool: null });
suite('auth téléphone Sakitoo (PostgreSQL pg-mem)', {
  pool: createPgMemPool(),
});

describe('auth téléphone sans Sakitoo ou sans e-mail', () => {
  test('sans Sakitoo : configuration désactivée et routes téléphone en 503', async () => {
    const sentEmails = [];
    const built = await buildServer({
      seed: false,
      exposeCodes: false,
      adminToken: null,
      email: {
        name: 'fake-email',
        async send(message) {
          sentEmails.push(message);
          return { provider: 'fake-email', delivered: true };
        },
      },
      smsLoginEnabled: false,
      sakitoo: null,
    });
    const base = await listen(built.server);
    try {
      const config = await call(base, 'GET', '/auth/config');
      assert.equal(config.status, 200);
      assert.equal(config.body.phoneLoginEnabled, false);
      assert.equal(config.body.phoneProvider, null);
      assert.equal(config.body.emailLoginEnabled, true);

      const request = await call(base, 'POST', '/auth/phone/request-code', {
        body: { phone: '+224620200001' },
      });
      assert.equal(request.status, 503, JSON.stringify(request.body));
      assert.equal(request.body.code, 'sms_unavailable');

      const verify = await call(base, 'POST', '/auth/phone/verify-code', {
        body: { challengeId: 'potp_x', code: '123456' },
      });
      assert.equal(verify.status, 503);
      assert.equal(verify.body.code, 'sms_unavailable');

      const account = await createEmailAccount(
        base,
        sentEmails,
        'sans.sakitoo@example.com',
      );
      const link = await call(base, 'POST', '/auth/phone/link/request-code', {
        token: account.token,
        body: { phone: '+224620200002' },
      });
      assert.equal(link.status, 503);
      assert.equal(link.body.code, 'sms_unavailable');

      const linkVerify = await call(
        base,
        'POST',
        '/auth/phone/link/verify-code',
        {
          token: account.token,
          body: { challengeId: 'potp_x', code: '123456' },
        },
      );
      assert.equal(linkVerify.status, 503);
      assert.equal(linkVerify.body.code, 'sms_unavailable');
    } finally {
      await stop(built);
    }
  });

  test('sans fournisseur e-mail : la liaison e-mail répond 503 sans exposer de code', async () => {
    const fake = createFakeSakitoo(FAKE_KEY);
    const fakeUrl = await listen(fake.server);
    const built = await buildServer({
      seed: false,
      exposeCodes: false,
      adminToken: null,
      email: null,
      smsLoginEnabled: false,
      sakitoo: createSakitooClient({ apiKey: FAKE_KEY, baseUrl: fakeUrl }),
    });
    const base = await listen(built.server);
    const previousDevMode = process.env.EMAIL_DEV_MODE;
    process.env.EMAIL_DEV_MODE = '0';
    try {
      const account = await signUpWithPhone(base, fake, '+224620200003');
      const link = await call(base, 'POST', '/auth/email/link/request-code', {
        token: account.token,
        body: { email: 'sans.email@example.com' },
      });
      assert.equal(link.status, 503, JSON.stringify(link.body));
      assert.equal(link.body.code, 'email_unavailable');
      assert.equal(link.body.devCode, undefined);
    } finally {
      if (previousDevMode === undefined) delete process.env.EMAIL_DEV_MODE;
      else process.env.EMAIL_DEV_MODE = previousDevMode;
      await stop(built);
      await new Promise((resolve) => fake.server.close(resolve));
    }
  });
});
