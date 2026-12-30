'use strict';

// Tests de durcissement sécurité : en-têtes HTTP, cache, limitation des
// tentatives (codes OTP, jeton admin, alias racine), révocation de session,
// CORS Private Network Access et documents KYC.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const { buildServer } = require('../server');
const { createSecurityHeaders, safeSecretEquals } = require('../src/security');
const { createFailureLimiter } = require('../src/rate_limit');
const { MemoryStore } = require('../src/store');

async function listen(server) {
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return `http://127.0.0.1:${server.address().port}`;
}

async function stop(built) {
  built.io.close();
  await new Promise((resolve) => built.server.close(resolve));
}

async function call(base, method, path, { token, adminToken, body, headers = {} } = {}) {
  const requestHeaders = { ...headers };
  if (token) requestHeaders.authorization = `Bearer ${token}`;
  if (adminToken) requestHeaders['x-admin-token'] = adminToken;
  let payloadBody;
  if (body !== undefined) {
    if (typeof body === 'string') {
      payloadBody = body;
    } else {
      payloadBody = JSON.stringify(body);
    }
    if (!requestHeaders['content-type']) {
      requestHeaders['content-type'] = 'application/json';
    }
  }
  const response = await fetch(`${base}${path}`, {
    method,
    headers: requestHeaders,
    body: payloadBody,
  });
  const text = await response.text();
  let parsed = null;
  try {
    parsed = JSON.parse(text);
  } catch {
    parsed = null;
  }
  return {
    status: response.status,
    headers: response.headers,
    body: parsed,
    text,
  };
}

async function loginByEmail(base, address) {
  const requested = await call(base, 'POST', '/api/auth/request-email-code', {
    body: { email: address },
  });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  assert.ok(requested.body.devCode);
  const verified = await call(base, 'POST', '/api/auth/verify-email-code', {
    body: { email: address, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  return verified.body;
}

function kycBody(overrides = {}) {
  const png = Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    Buffer.alloc(200, 1),
  ]);
  return {
    fullName: 'Fatoumata Bah',
    dateOfBirth: '1996-06-21',
    idType: 'national_id',
    idNumber: 'CNI-7788990',
    phone: '622700123',
    documentMimeType: 'image/png',
    documentBase64: png.toString('base64'),
    ...overrides,
  };
}

describe('en-têtes de sécurité et cache', () => {
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      rateLimit: false,
      authRateLimit: false,
      adminRateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('les réponses API portent les en-têtes de sécurité, sans X-Powered-By', async () => {
    const response = await call(base, 'GET', '/api/health');
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('x-powered-by'), null);
    assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(response.headers.get('x-frame-options'), 'DENY');
    assert.equal(
      response.headers.get('referrer-policy'),
      'strict-origin-when-cross-origin',
    );
    assert.match(response.headers.get('permissions-policy') || '', /camera=\(\)/);
    const csp = response.headers.get('content-security-policy') || '';
    assert.match(csp, /default-src 'self'/);
    assert.match(csp, /frame-ancestors 'none'/);
    assert.match(csp, /object-src 'none'/);
  });

  test('les réponses API ne sont jamais mises en cache', async () => {
    for (const path of ['/api/health', '/api/settings/public', '/api/auth/config']) {
      const response = await call(base, 'GET', path);
      assert.equal(response.status, 200, path);
      assert.equal(response.headers.get('cache-control'), 'no-store', path);
    }
  });

  test('un JSON illisible renvoie une erreur JSON 400 sans pile d’appels', async () => {
    const response = await call(base, 'POST', '/api/auth/request-email-code', {
      body: '{"email":',
    });
    assert.equal(response.status, 400);
    assert.equal(response.body.code, 'invalid_json');
    assert.equal(response.headers.get('x-powered-by'), null);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.doesNotMatch(response.text, /at .*node_modules|SyntaxError/);
  });

  test('un corps trop volumineux renvoie 413 en JSON', async () => {
    const response = await call(base, 'POST', '/api/auth/request-email-code', {
      body: JSON.stringify({ email: `${'a'.repeat(40000)}@example.com` }),
    });
    assert.equal(response.status, 413);
    assert.equal(response.body.code, 'payload_too_large');
  });

  test('les assets du build web gardent leur cache normal (pas de no-store)', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'wl-web-'));
    try {
      fs.mkdirSync(path.join(root, 'assets'));
      fs.writeFileSync(
        path.join(root, 'index.html'),
        '<!doctype html><html><body>WinnerLife</body></html>',
      );
      fs.writeFileSync(path.join(root, 'assets', 'app.js'), 'console.log(1);');
      const webBuilt = await buildServer({
        seed: false,
        rateLimit: false,
        authRateLimit: false,
        adminRateLimit: false,
        webAppDir: root,
      });
      const webBase = await listen(webBuilt.server);
      try {
        const index = await call(webBase, 'GET', '/');
        assert.equal(index.status, 200);
        assert.equal(index.headers.get('cache-control'), 'no-cache');
        assert.equal(index.headers.get('x-content-type-options'), 'nosniff');

        const asset = await call(webBase, 'GET', '/assets/app.js');
        assert.equal(asset.status, 200);
        assert.doesNotMatch(asset.headers.get('cache-control') || '', /no-store/);
        assert.equal(asset.headers.get('x-content-type-options'), 'nosniff');

        const api = await call(webBase, 'GET', '/api/health');
        assert.equal(api.headers.get('cache-control'), 'no-store');
      } finally {
        await stop(webBuilt);
      }
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  test('HSTS n’est émis qu’en production ou sur connexion sécurisée', () => {
    const run = (options, req) => {
      const headers = {};
      const res = { setHeader: (key, value) => { headers[key.toLowerCase()] = value; } };
      let called = false;
      createSecurityHeaders(options)({ secure: false, ...req }, res, () => { called = true; });
      assert.equal(called, true);
      return headers;
    };
    assert.equal(
      run({ production: false }, { secure: false })['strict-transport-security'],
      undefined,
    );
    assert.match(
      run({ production: true }, { secure: false })['strict-transport-security'],
      /max-age=31536000/,
    );
    assert.match(
      run({ production: false }, { secure: true })['strict-transport-security'],
      /max-age=31536000/,
    );
  });
});

describe('comparaison de secrets', () => {
  test('safeSecretEquals compare sans révéler la longueur', () => {
    assert.equal(safeSecretEquals('secret-admin', 'secret-admin'), true);
    assert.equal(safeSecretEquals('secret-admin', 'secret-admiX'), false);
    assert.equal(safeSecretEquals('secret-admin', 'court'), false);
    assert.equal(safeSecretEquals('', ''), false);
    assert.equal(safeSecretEquals(undefined, 'secret-admin'), false);
  });

  test('createFailureLimiter ne compte que les échecs', () => {
    let now = 1_000;
    const limiter = createFailureLimiter({
      windowMs: 60_000,
      max: 2,
      now: () => now,
      keyFor: () => 'ip-test',
    });
    const req = {};
    assert.equal(limiter.check(req).blocked, false);
    limiter.fail(req);
    assert.equal(limiter.check(req).blocked, false);
    limiter.fail(req);
    const blocked = limiter.check(req);
    assert.equal(blocked.blocked, true);
    assert.equal(blocked.retryAfter, 60);
    limiter.reset(req);
    assert.equal(limiter.check(req).blocked, false);
    limiter.fail(req);
    limiter.fail(req);
    now += 60_001;
    assert.equal(limiter.check(req).blocked, false);
    limiter.dispose();
  });
});

describe('limitation de débit des alias racine', () => {
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      rateLimit: { windowMs: 60_000, max: 2 },
      authRateLimit: false,
      adminRateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('les routes legacy hors /api sont comptées elles aussi', async () => {
    assert.equal((await call(base, 'GET', '/auth/config')).status, 200);
    assert.equal((await call(base, 'GET', '/auth/config')).status, 200);
    const limited = await call(base, 'GET', '/auth/config');
    assert.equal(limited.status, 429);
    assert.equal(limited.body.code, 'rate_limited');
    assert.ok(Number(limited.headers.get('retry-after')) >= 1);
  });
});

describe('jeton administrateur', () => {
  const ADMIN_TOKEN = 'admin-secret-tests-only';
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      adminToken: ADMIN_TOKEN,
      rateLimit: false,
      authRateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('la comparaison refuse un jeton absent ou erroné, accepte le bon', async () => {
    const missing = await call(base, 'GET', '/api/admin/stats');
    assert.equal(missing.status, 403);
    assert.equal(missing.body.code, 'forbidden');

    const wrong = await call(base, 'GET', '/api/admin/stats', {
      adminToken: 'mauvais-jeton',
    });
    assert.equal(wrong.status, 403);
    assert.equal(wrong.body.code, 'forbidden');

    const good = await call(base, 'GET', '/api/admin/stats', {
      adminToken: ADMIN_TOKEN,
    });
    assert.equal(good.status, 200);
    assert.equal(good.body.success, true);
  });

  test('un succès remet le compteur d’échecs à zéro', async () => {
    await call(base, 'GET', '/api/admin/stats', { adminToken: ADMIN_TOKEN });
    // Le test précédent s'est terminé par un succès : le compteur est vierge.
    for (let i = 0; i < 3; i += 1) {
      const wrong = await call(base, 'GET', '/api/admin/stats', {
        adminToken: 'mauvais-jeton',
      });
      assert.equal(wrong.status, 403);
    }
    const good = await call(base, 'GET', '/api/admin/stats', {
      adminToken: ADMIN_TOKEN,
    });
    assert.equal(good.status, 200);
  });

  test('après dix échecs, même le bon jeton est temporairement bloqué', async () => {
    // Remise à zéro par un succès préalable.
    assert.equal(
      (await call(base, 'GET', '/api/admin/stats', { adminToken: ADMIN_TOKEN })).status,
      200,
    );
    for (let i = 0; i < 10; i += 1) {
      const wrong = await call(base, 'GET', '/api/admin/stats', {
        adminToken: `mauvais-${i}`,
      });
      assert.equal(wrong.status, 403);
    }
    const locked = await call(base, 'GET', '/api/admin/stats', {
      adminToken: ADMIN_TOKEN,
    });
    assert.equal(locked.status, 429);
    assert.equal(locked.body.code, 'too_many_attempts');
    assert.ok(Number(locked.headers.get('retry-after')) >= 1);
  });
});

describe('code de connexion e-mail', () => {
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      exposeCodes: true,
      rateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('cinq codes faux verrouillent le code, même le bon est ensuite refusé', async () => {
    const address = 'verrou@example.com';
    const requested = await call(base, 'POST', '/api/auth/request-email-code', {
      body: { email: address },
    });
    assert.equal(requested.status, 200);
    const code = requested.body.devCode;
    const wrongCode = code === '000000' ? '111111' : '000000';

    for (let attempt = 1; attempt <= 4; attempt += 1) {
      const response = await call(base, 'POST', '/api/auth/verify-email-code', {
        body: { email: address, code: wrongCode },
      });
      assert.equal(response.status, 401, `tentative ${attempt}`);
      assert.equal(response.body.code, 'invalid_code');
    }
    const fifth = await call(base, 'POST', '/api/auth/verify-email-code', {
      body: { email: address, code: wrongCode },
    });
    assert.equal(fifth.status, 429);
    assert.equal(fifth.body.code, 'too_many_attempts');

    const correctAfterLock = await call(base, 'POST', '/api/auth/verify-email-code', {
      body: { email: address, code },
    });
    assert.equal(correctAfterLock.status, 429);
    assert.equal(correctAfterLock.body.code, 'too_many_attempts');
  });

  test('un code correct ouvre la session et renvoie un jeton', async () => {
    const session = await loginByEmail(base, 'valide@example.com');
    assert.ok(session.token);
    assert.ok(session.userId);
  });

  test('le plafond par IP bloque les vérifications après plusieurs échecs', async () => {
    const built2 = await buildServer({
      seed: false,
      exposeCodes: true,
      rateLimit: false,
      authRateLimit: { windowMs: 60_000, max: 3 },
      webAppDir: null,
    });
    const base2 = await listen(built2.server);
    try {
      const address = 'ip-limite@example.com';
      const requested = await call(base2, 'POST', '/api/auth/request-email-code', {
        body: { email: address },
      });
      assert.equal(requested.status, 200);
      const code = requested.body.devCode;
      const wrongCode = code === '000000' ? '111111' : '000000';
      for (let i = 0; i < 3; i += 1) {
        const wrong = await call(base2, 'POST', '/api/auth/verify-email-code', {
          body: { email: address, code: wrongCode },
        });
        assert.equal(wrong.status, 401);
      }
      const blocked = await call(base2, 'POST', '/api/auth/verify-email-code', {
        body: { email: address, code },
      });
      assert.equal(blocked.status, 429);
      assert.equal(blocked.body.code, 'too_many_attempts');
      assert.ok(Number(blocked.headers.get('retry-after')) >= 1);
    } finally {
      await stop(built2);
    }
  });
});

describe('révocation de session', () => {
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      exposeCodes: true,
      rateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('le jeton est stocké sous forme d’empreinte, jamais en clair', async () => {
    const session = await loginByEmail(base, 'empreinte@example.com');
    let found = false;
    for (const user of built.store.users.values()) {
      if (user.id !== session.userId) continue;
      found = true;
      assert.notEqual(user.authToken, session.token);
      assert.match(user.authToken, /^[0-9a-f]{64}$/);
      assert.ok(user.authExpiresAt instanceof Date);
    }
    assert.equal(found, true);
  });

  test('POST /auth/logout invalide le jeton immédiatement', async () => {
    const session = await loginByEmail(base, 'deconnexion@example.com');
    const before = await call(base, 'GET', '/api/me', { token: session.token });
    assert.equal(before.status, 200);
    assert.equal(before.body.userId, session.userId);

    const logout = await call(base, 'POST', '/api/auth/logout', {
      token: session.token,
      body: {},
    });
    assert.equal(logout.status, 200);
    assert.equal(logout.body.success, true);
    assert.equal(logout.body.revoked, true);

    const after = await call(base, 'GET', '/api/me', { token: session.token });
    assert.equal(after.status, 401);
    assert.equal(after.body.code, 'unauthorized');

    const again = await call(base, 'POST', '/api/auth/logout', {
      token: session.token,
      body: {},
    });
    assert.equal(again.status, 401);
  });

  test('sans jeton, la déconnexion répond 401', async () => {
    const response = await call(base, 'POST', '/api/auth/logout', { body: {} });
    assert.equal(response.status, 401);
  });
});

describe('expiration de session et verrouillage des codes (store mémoire)', () => {
  test('une session expirée n’ouvre plus l’API', async () => {
    let now = Date.UTC(2026, 0, 1);
    const store = new MemoryStore({ seed: false, clock: () => now });
    const { code } = await store.requestEmailLoginCode('expire@example.com');
    const { token } = await store.verifyEmailLoginCode('expire@example.com', code);
    assert.ok(await store.findUserByToken(token));

    now += 29 * 24 * 60 * 60 * 1000;
    assert.ok(await store.findUserByToken(token));

    now += 2 * 24 * 60 * 60 * 1000;
    assert.equal(await store.findUserByToken(token), null);
    // Le jeton expiré est effacé : même en revenant en arrière il ne revit pas.
    now -= 2 * 24 * 60 * 60 * 1000;
    assert.equal(await store.findUserByToken(token), null);
  });

  test('le code SMS legacy est verrouillé après cinq erreurs', async () => {
    const store = new MemoryStore({ seed: false });
    const { phone, code } = await store.requestLoginCode('622700456');
    const wrong = code === '000000' ? '111111' : '000000';
    for (let attempt = 1; attempt <= 4; attempt += 1) {
      await assert.rejects(
        store.verifyLoginCode(phone, wrong),
        (error) => error.code === 'invalid_code' && error.httpStatus === 401,
      );
    }
    await assert.rejects(
      store.verifyLoginCode(phone, wrong),
      (error) => error.code === 'too_many_attempts' && error.httpStatus === 429,
    );
    await assert.rejects(
      store.verifyLoginCode(phone, code),
      (error) => error.code === 'too_many_attempts' && error.httpStatus === 429,
    );
  });

  test('la révocation par l’administration efface aussi l’expiration', async () => {
    const store = new MemoryStore({ seed: false });
    const { code } = await store.requestEmailLoginCode('revoque@example.com');
    const { token, userId } = await store.verifyEmailLoginCode('revoque@example.com', code);
    const revoked = await store.revokePlayerSessions(userId);
    assert.equal(revoked.revoked, true);
    assert.equal(await store.findUserByToken(token), null);
  });
});

describe('durcissement des sessions et codes — stockage PostgreSQL (pg-mem)', () => {
  function createPgMemPool() {
    const { newDb } = require('pg-mem');
    const db = newDb();
    const { Pool } = db.adapters.createPg();
    return new Pool();
  }

  let built;
  let base;

  before(async () => {
    built = await buildServer({
      pool: createPgMemPool(),
      seed: false,
      exposeCodes: true,
      rateLimit: false,
      authRateLimit: false,
      adminRateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('le jeton est stocké haché avec une expiration, jamais en clair', async () => {
    const session = await loginByEmail(base, 'pg-empreinte@example.com');
    const row = await built.store.pool.query(
      'select auth_token, auth_expires_at from users where id = $1',
      [session.userId],
    );
    assert.equal(row.rowCount, 1);
    assert.notEqual(row.rows[0].auth_token, session.token);
    assert.match(row.rows[0].auth_token, /^[0-9a-f]{64}$/);
    const expiresAt = new Date(row.rows[0].auth_expires_at).getTime();
    assert.ok(expiresAt > Date.now() + 29 * 24 * 60 * 60 * 1000);
  });

  test('une session expirée est refusée', async () => {
    const session = await loginByEmail(base, 'pg-expire@example.com');
    await built.store.pool.query(
      'update users set auth_expires_at = $1 where id = $2',
      [new Date(Date.now() - 1000), session.userId],
    );
    const me = await call(base, 'GET', '/api/me', { token: session.token });
    assert.equal(me.status, 401);
    assert.equal(me.body.code, 'unauthorized');
  });

  test('POST /auth/logout révoque la session en base', async () => {
    const session = await loginByEmail(base, 'pg-logout@example.com');
    const logout = await call(base, 'POST', '/api/auth/logout', {
      token: session.token,
      body: {},
    });
    assert.equal(logout.status, 200);
    assert.equal(logout.body.revoked, true);
    const me = await call(base, 'GET', '/api/me', { token: session.token });
    assert.equal(me.status, 401);
    const row = await built.store.pool.query(
      'select auth_token, auth_expires_at from users where id = $1',
      [session.userId],
    );
    assert.equal(row.rows[0].auth_token, null);
    assert.equal(row.rows[0].auth_expires_at, null);
  });

  test('le code e-mail est verrouillé après cinq erreurs, incrément conservé', async () => {
    const address = 'pg-verrou@example.com';
    const requested = await call(base, 'POST', '/api/auth/request-email-code', {
      body: { email: address },
    });
    assert.equal(requested.status, 200);
    const code = requested.body.devCode;
    const wrongCode = code === '000000' ? '111111' : '000000';
    for (let attempt = 1; attempt <= 4; attempt += 1) {
      const response = await call(base, 'POST', '/api/auth/verify-email-code', {
        body: { email: address, code: wrongCode },
      });
      assert.equal(response.status, 401, `tentative ${attempt}`);
    }
    const fifth = await call(base, 'POST', '/api/auth/verify-email-code', {
      body: { email: address, code: wrongCode },
    });
    assert.equal(fifth.status, 429);
    assert.equal(fifth.body.code, 'too_many_attempts');

    const stored = await built.store.pool.query(
      'select attempts from login_codes where email = $1 order by created_at desc limit 1',
      [address],
    );
    assert.equal(Number(stored.rows[0].attempts), 5);

    const correct = await call(base, 'POST', '/api/auth/verify-email-code', {
      body: { email: address, code },
    });
    assert.equal(correct.status, 429);
    assert.equal(correct.body.code, 'too_many_attempts');
  });
});

describe('CORS Private Network Access', () => {
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      corsOrigins: '*',
      rateLimit: false,
      authRateLimit: false,
      adminRateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('accordé à une origine locale', async () => {
    const response = await call(base, 'OPTIONS', '/api/health', {
      headers: {
        Origin: 'http://localhost:8080',
        'Access-Control-Request-Method': 'GET',
        'Access-Control-Request-Private-Network': 'true',
      },
    });
    assert.equal(response.status, 204);
    assert.equal(response.headers.get('access-control-allow-private-network'), 'true');
  });

  test('refusé à une origine publique même avec CORS ouvert', async () => {
    const response = await call(base, 'OPTIONS', '/api/health', {
      headers: {
        Origin: 'https://site-public.example',
        'Access-Control-Request-Method': 'GET',
        'Access-Control-Request-Private-Network': 'true',
      },
    });
    assert.equal(response.status, 204);
    assert.equal(response.headers.get('access-control-allow-private-network'), null);
  });
});

describe('document KYC côté administration', () => {
  const ADMIN_TOKEN = 'admin-kyc-tests-only';
  let built;
  let base;

  before(async () => {
    built = await buildServer({
      seed: false,
      exposeCodes: true,
      adminToken: ADMIN_TOKEN,
      rateLimit: false,
      webAppDir: null,
    });
    base = await listen(built.server);
  });

  after(() => stop(built));

  test('la pièce est renvoyée avec un type contrôlé, sandbox et nosniff', async () => {
    const session = await loginByEmail(base, 'kyc-admin@example.com');
    const submitted = await call(base, 'POST', '/api/kyc', {
      token: session.token,
      body: kycBody(),
    });
    assert.equal(submitted.status, 201, JSON.stringify(submitted.body));
    const id = submitted.body.submission.id;

    const document = await call(base, 'GET', `/api/admin/kyc/${id}/document`, {
      adminToken: ADMIN_TOKEN,
    });
    assert.equal(document.status, 200);
    assert.equal(document.headers.get('content-type'), 'image/png');
    assert.equal(document.headers.get('x-content-type-options'), 'nosniff');
    assert.match(document.headers.get('content-security-policy') || '', /sandbox/);
    assert.match(document.headers.get('content-disposition') || '', /piece-identite\.png/);
    assert.match(document.headers.get('cache-control') || '', /no-store/);
  });

  test('un type hérité non autorisé est refusé sans être servi', async () => {
    built.store.kycSubmissions.set('kyc_forge', {
      id: 'kyc_forge',
      userId: 'user_forge',
      fullName: 'Document Piégé',
      dateOfBirth: '1990-01-01',
      idType: 'national_id',
      idNumberHash: '0'.repeat(64),
      idNumberLast4: '0000',
      documentMimeType: 'text/html',
      documentBase64: Buffer.from('<script>alert(1)</script>').toString('base64'),
      status: 'pending',
      rejectionReason: null,
      submittedAt: new Date(),
      reviewedAt: null,
    });
    const response = await call(base, 'GET', '/api/admin/kyc/kyc_forge/document', {
      adminToken: ADMIN_TOKEN,
    });
    assert.equal(response.status, 415);
    assert.equal(response.body.code, 'unsupported_kyc_document');
    assert.doesNotMatch(response.text, /<script>/);
  });

  test('un fichier HTML déguisé en image est refusé à la soumission', async () => {
    const session = await loginByEmail(base, 'kyc-html@example.com');
    const html = Buffer.concat([
      Buffer.from('<html><script>alert(1)</script></html>'),
      Buffer.alloc(120, 0x20),
    ]);
    const response = await call(base, 'POST', '/api/kyc', {
      token: session.token,
      body: kycBody({
        documentMimeType: 'image/png',
        documentBase64: html.toString('base64'),
      }),
    });
    assert.equal(response.status, 400);
    assert.equal(response.body.code, 'invalid_document_type');
  });
});
