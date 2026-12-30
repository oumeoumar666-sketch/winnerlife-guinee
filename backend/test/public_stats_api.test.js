'use strict';

// Statistiques publiques réelles (preuve sociale) : agrégats mémoire et
// PostgreSQL (pg-mem), noms des gagnants abrégés, aucun contact exposé.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { MemoryStore } = require('../src/store');
const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-stats-publiques';
const FUTURE = new Date(Date.now() + 3_600_000).toISOString();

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

async function call(
  base,
  method,
  path,
  { token, body, admin, headers = {} } = {},
) {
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
  return { status: response.status, body: payload, headers: response.headers };
}

async function registerUser(base, phone) {
  const requested = await call(base, 'POST', '/api/auth/request-code', {
    body: { phone },
  });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  const verified = await call(base, 'POST', '/api/auth/verify-code', {
    body: { phone, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  return verified.body;
}

async function fundedUser(base, phone, amount = 100000) {
  const user = await registerUser(base, phone);
  const deposit = await call(base, 'POST', '/api/wallet/deposit', {
    token: user.token,
    body: { amountGNF: amount, operator: 'Orange Money', phoneNumber: phone },
  });
  assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
  const confirmed = await call(
    base,
    'POST',
    `/api/admin/transactions/${deposit.body.transactionId}/confirm`,
    { admin: ADMIN },
  );
  assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));
  return user;
}

async function renameUser(built, userId, displayName) {
  if (built.kind === 'postgres') {
    await built.store.pool.query(
      'update users set display_name = $1 where id = $2',
      [displayName, userId],
    );
  } else {
    built.store.users.get(userId).displayName = displayName;
  }
}

function basicMatchPayload() {
  return {
    homeTeam: 'Horoya AC',
    awayTeam: 'Hafia FC',
    competition: 'Ligue 1 Guinée',
    startsAt: FUTURE,
    totalsLine: 2.5,
    odds: {
      home: 1.85,
      draw: 3.4,
      away: 4.2,
      homeOrDraw: 1.25,
      homeOrAway: 1.45,
      drawOrAway: 1.7,
      over: 1.9,
      under: 1.9,
    },
  };
}

function suite(name, options) {
  describe(name, () => {
    let built;
    let base;

    before(async () => {
      built = await buildServer({
        pool: options?.pool ?? null,
        seed: false,
        exposeCodes: true,
        adminToken: ADMIN,
      });
      base = await listen(built.server);
    });

    after(async () => stop(built));

    test('sans communauté : statistiques réelles à zéro, aucun faux chiffre', async () => {
      const response = await call(base, 'GET', '/api/stats/public');
      assert.equal(response.status, 200, JSON.stringify(response.body));
      assert.equal(response.headers.get('cache-control'), 'no-store');
      assert.equal(response.body.success, true);
      assert.equal(response.body.playersCount, 0);
      assert.equal(response.body.betsCount, 0);
      assert.equal(response.body.totalWonGNF, 0);
      // Le tournoi semé en mémoire (1) ou la base vierge (0) restent réels.
      assert.ok(Number.isInteger(response.body.activeTournaments));
      assert.ok(response.body.activeTournaments >= 0);
      assert.deepEqual(response.body.recentWinners, []);
      assert.ok(!('totalDepositsGNF' in response.body));
      assert.ok(!('pendingWithdrawals' in response.body));
    });

    test('joueurs, paris et gains réels agrégés ; gagnants abrégés sans contact', async () => {
      const amina = await fundedUser(base, '620100001');
      const autre = await fundedUser(base, '620100002');
      await renameUser(built, amina.userId, 'Amina Diallo');
      await renameUser(built, autre.userId, 'Mamadou Camara');

      const created = await call(base, 'POST', '/api/admin/football/matches', {
        admin: ADMIN,
        body: basicMatchPayload(),
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const match = created.body.match;

      // Amina : 1 000 GNF sur la victoire à domicile (cote 1,85).
      const betA = await call(base, 'POST', '/api/football/bets', {
        token: amina.token,
        headers: { 'idempotency-key': 'stats-a-1' },
        body: {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
      });
      assert.equal(betA.status, 200, JSON.stringify(betA.body));

      // Mamadou : 2 000 GNF gagnants + 500 GNF perdants.
      for (const [selection, amount, key] of [
        ['home', 2000, 'stats-b-1'],
        ['away', 500, 'stats-b-2'],
      ]) {
        const placed = await call(base, 'POST', '/api/football/bets', {
          token: autre.token,
          headers: { 'idempotency-key': key },
          body: {
            matchId: match.id,
            market: 'matchResult',
            selection,
            amountGNF: amount,
          },
        });
        assert.equal(placed.status, 200, JSON.stringify(placed.body));
      }

      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 2, awayGoals: 1 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));

      const stats = await call(base, 'GET', '/api/stats/public');
      assert.equal(stats.status, 200, JSON.stringify(stats.body));
      const body = stats.body;
      assert.equal(body.success, true);
      assert.equal(body.playersCount, 2);
      assert.equal(body.betsCount, 3);
      // 1 850 + 3 700 : le pari perdant n'ajoute aucun gain.
      assert.equal(body.totalWonGNF, 5550);
      assert.equal(body.recentWinners.length, 2);
      const names = body.recentWinners.map((winner) => winner.name).sort();
      assert.deepEqual(names, ['Amina D.', 'Mamadou C.']);
      const amounts = body.recentWinners
        .map((winner) => winner.amountGNF)
        .sort((a, b) => a - b);
      assert.deepEqual(amounts, [1850, 3700]);
      for (const winner of body.recentWinners) {
        assert.equal(winner.category, 'football');
        assert.equal(typeof winner.label, 'string');
        assert.ok(winner.label.length > 0);
        assert.ok(winner.at && !Number.isNaN(Date.parse(winner.at)));
        assert.deepEqual(
          Object.keys(winner).sort(),
          ['amountGNF', 'at', 'category', 'label', 'name'].sort(),
        );
      }

      // Aucune donnée personnelle (nom complet, téléphone, e-mail) publiée.
      const serialized = JSON.stringify(body);
      assert.ok(!serialized.includes('Amina Diallo'));
      assert.ok(!serialized.includes('Mamadou Camara'));
      assert.ok(!serialized.includes('620100001'));
      assert.ok(!serialized.includes('620100002'));
      assert.ok(!serialized.includes('@'));
    });
  });
}

describe('statistiques publiques — casino, aviator et tournois (mémoire)', () => {
  test('agrège les bons paiements, ignore les remboursements et abrège les noms', async () => {
    const t0 = new Date('2026-12-30T10:00:00.000Z').getTime();
    const store = new MemoryStore({
      seed: false,
      clock: () => t0,
    });
    const user = store._getOrCreateUser('+224620100009');
    user.displayName = 'Fatoumata Barry';

    store.casinoBets.set(`${user.id}:r1`, {
      id: 'casino_1',
      userId: user.id,
      game: 'roulette',
      stakeGNF: 1000,
      payoutGNF: 3000,
      netGNF: 2000,
      balanceAfterGNF: 2000,
      details: {},
      transactionId: null,
      idempotencyKey: 'r1',
      createdAt: new Date(t0 - 4000),
    });
    // Tour perdant : compté dans betsCount, pas dans les gains.
    store.casinoBets.set(`${user.id}:r2`, {
      id: 'casino_2',
      userId: user.id,
      game: 'slots',
      stakeGNF: 500,
      payoutGNF: 0,
      netGNF: -500,
      balanceAfterGNF: 0,
      details: {},
      transactionId: null,
      idempotencyKey: 'r2',
      createdAt: new Date(t0 - 3000),
    });
    store.aviatorBets.set('aviator_1', {
      id: 'aviator_1',
      userId: user.id,
      status: 'won',
      stakeGNF: 1000,
      payoutGNF: 2500,
      createdAt: new Date(t0 - 2000),
      settledAt: new Date(t0 - 1500),
    });
    // Manche remboursée : ni mise ni gain, ignorée complètement.
    store.aviatorBets.set('aviator_2', {
      id: 'aviator_2',
      userId: user.id,
      status: 'refunded',
      stakeGNF: 2000,
      payoutGNF: 2000,
      createdAt: new Date(t0 - 1000),
      settledAt: new Date(t0 - 900),
    });
    store.transactions.set('tx_prize', {
      id: 'tx_prize',
      userId: user.id,
      kind: 'tournament_prize',
      amountGNF: 5000,
      status: 'completed',
      createdAt: new Date(t0 - 500),
      settledAt: new Date(t0 - 500),
    });

    const stats = await store.getPublicStats();
    assert.equal(stats.playersCount, 1);
    // 2 tours de casino + 1 pari Aviator gagnant ; le remboursé est ignoré.
    assert.equal(stats.betsCount, 3);
    assert.equal(stats.totalWonGNF, 10500);
    assert.equal(stats.recentWinners.length, 3);
    assert.deepEqual(
      stats.recentWinners.map((winner) => winner.label),
      ['Tournoi d’échecs', 'Aviator', 'Roulette'],
    );
    assert.deepEqual(
      stats.recentWinners.map((winner) => winner.category),
      ['tournament', 'casino', 'casino'],
    );
    assert.ok(
      stats.recentWinners.every((winner) => winner.name === 'Fatoumata B.'),
    );
    assert.equal(stats.generatedAt, new Date(t0).toISOString());
  });
});

suite('GET /api/stats/public — stockage mémoire', null);
suite('GET /api/stats/public — stockage PostgreSQL (pg-mem)', {
  pool: createPgMemPool(),
});
