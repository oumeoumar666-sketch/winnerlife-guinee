'use strict';

// Nouveaux marchés football (btts, oddEven, firstHalfResult, goalsBands),
// paris en direct (liveBettingEnabled), cashout serveur et codes promo /
// bonus d'inscription : règles pures, stockage mémoire et PostgreSQL (pg-mem)
// via l'API HTTP.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const football = require('../src/football');
const promo = require('../src/promo');
const { MemoryStore } = require('../src/store');
const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-cashout-promo';
const FUTURE = new Date(Date.now() + 3_600_000).toISOString();

function futureIso(minutes = 60) {
  return new Date(Date.now() + minutes * 60_000).toISOString();
}

function expectCode(fn, code) {
  assert.throws(fn, (error) => {
    assert.equal(error.code, code);
    assert.ok(error instanceof Error);
    return true;
  });
}

const FULL_ODDS = {
  home: 2.0,
  draw: 3.4,
  away: 4.2,
  homeOrDraw: 1.25,
  homeOrAway: 1.45,
  drawOrAway: 1.7,
  over: 1.9,
  under: 1.9,
  bttsYes: 1.8,
  bttsNo: 2.0,
  odd: 1.95,
  even: 1.85,
  firstHalfHome: 2.4,
  firstHalfDraw: 2.1,
  firstHalfAway: 3.6,
  goals0to1: 3.2,
  goals2to3: 1.95,
  goals4plus: 4.6,
};

function fullMatchPayload(overrides = {}) {
  return {
    homeTeam: 'Horoya AC',
    awayTeam: 'Hafia FC',
    competition: 'Ligue 1 Guinée',
    startsAt: FUTURE,
    totalsLine: 2.5,
    markets: {
      matchResult: true,
      doubleChance: true,
      totals: true,
      handicap: false,
      drawNoBet: false,
      btts: true,
      oddEven: true,
      firstHalfResult: true,
      goalsBands: true,
    },
    odds: { ...FULL_ODDS },
    ...overrides,
  };
}

function basicMatchPayload(overrides = {}) {
  return {
    homeTeam: 'Horoya AC',
    awayTeam: 'Hafia FC',
    competition: 'Ligue 1 Guinée',
    startsAt: FUTURE,
    totalsLine: 2.5,
    odds: {
      home: FULL_ODDS.home,
      draw: FULL_ODDS.draw,
      away: FULL_ODDS.away,
      homeOrDraw: FULL_ODDS.homeOrDraw,
      homeOrAway: FULL_ODDS.homeOrAway,
      drawOrAway: FULL_ODDS.drawOrAway,
      over: FULL_ODDS.over,
      under: FULL_ODDS.under,
    },
    ...overrides,
  };
}

function fakeMatch(id, status, extra = {}) {
  return {
    id,
    status,
    cashoutEnabled: true,
    live: null,
    score: null,
    ...extra,
  };
}

// ---------------------------------------------------------------------------
// Règles pures
// ---------------------------------------------------------------------------

describe('marchés étendus, cashout et promo — règles pures', () => {
  test('les 4 marchés étendus sont réservés au football et sérialisés', () => {
    assert.deepEqual(football.FOOTBALL_EXTRA_MARKETS, [
      'btts',
      'oddEven',
      'firstHalfResult',
      'goalsBands',
    ]);
    assert.equal(football.FOOTBALL_KNOWN_MARKETS.length, 9);
    assert.equal(football.marketAvailableForSport('football', 'btts'), true);
    assert.equal(football.marketAvailableForSport('basketball', 'btts'), false);
    assert.equal(
      football.marketAvailableForSport('american_football', 'goalsBands'),
      false,
    );

    const fields = football.resolveMatchFields(fullMatchPayload(), {
      now: Date.now(),
    });
    assert.equal(fields.markets.btts, true);
    assert.equal(fields.markets.oddEven, true);
    assert.equal(fields.markets.firstHalfResult, true);
    assert.equal(fields.markets.goalsBands, true);
    assert.equal(fields.markets.oddsMilli.bttsYes, 1800);
    assert.equal(fields.markets.oddsMilli.goals4plus, 4600);
    assert.equal(fields.liveBettingEnabled, false);
    assert.equal(fields.cashoutEnabled, true);

    const serialized = football.serializeFootballMatch({
      id: 'm1',
      sport: 'football',
      homeTeam: 'Horoya AC',
      awayTeam: 'Hafia FC',
      startsAt: FUTURE,
      status: 'open',
      bettingOpen: true,
      liveBettingEnabled: false,
      cashoutEnabled: true,
      markets: fields.markets,
      score: null,
      halfTimeScore: null,
      live: null,
    });
    assert.equal(serialized.markets.btts.enabled, true);
    assert.equal(serialized.markets.btts.odds.yes, 1.8);
    assert.equal(serialized.markets.oddEven.odds.even, 1.85);
    assert.equal(serialized.markets.firstHalfResult.odds.draw, 2.1);
    assert.equal(serialized.markets.goalsBands.odds.band2to3, 1.95);
    assert.equal(serialized.cashoutEnabled, true);
    assert.equal(serialized.liveBettingEnabled, false);
    assert.equal(serialized.halfTimeScore, null);

    // Ces marchés ne sont pas disponibles en basket : refus explicite.
    expectCode(
      () =>
        football.resolveMatchFields(
          {
            sport: 'basketball',
            homeTeam: 'Pistons',
            awayTeam: 'Hawks',
            startsAt: FUTURE,
            markets: { matchResult: true, btts: true },
            odds: { home: 1.9, away: 1.9, bttsYes: 1.8, bttsNo: 2.0 },
          },
          { now: Date.now() },
        ),
      'invalid_markets',
    );
  });

  test('issues des nouveaux marchés (dont remboursement mi-temps sans score)', () => {
    const s = (market, selection, lineMilli = null) => ({
      market,
      selection,
      lineMilli,
    });
    assert.equal(football.selectionOutcome(s('btts', 'yes'), { homeGoals: 1, awayGoals: 1 }), 'won');
    assert.equal(football.selectionOutcome(s('btts', 'no'), { homeGoals: 1, awayGoals: 1 }), 'lost');
    assert.equal(football.selectionOutcome(s('btts', 'no'), { homeGoals: 1, awayGoals: 0 }), 'won');
    assert.equal(football.selectionOutcome(s('oddEven', 'odd'), { homeGoals: 2, awayGoals: 1 }), 'won');
    assert.equal(football.selectionOutcome(s('oddEven', 'even'), { homeGoals: 2, awayGoals: 1 }), 'lost');
    assert.equal(football.selectionOutcome(s('oddEven', 'even'), { homeGoals: 1, awayGoals: 1 }), 'won');
    assert.equal(football.selectionOutcome(s('goalsBands', 'band0to1'), { homeGoals: 1, awayGoals: 0 }), 'won');
    assert.equal(football.selectionOutcome(s('goalsBands', 'band2to3'), { homeGoals: 2, awayGoals: 1 }), 'won');
    assert.equal(football.selectionOutcome(s('goalsBands', 'band4plus'), { homeGoals: 3, awayGoals: 2 }), 'won');
    assert.equal(football.selectionOutcome(s('goalsBands', 'band4plus'), { homeGoals: 2, awayGoals: 1 }), 'lost');

    // firstHalfResult : sans score de mi-temps officiel → remboursé.
    assert.equal(
      football.selectionOutcome(s('firstHalfResult', 'home'), { homeGoals: 2, awayGoals: 1 }),
      'void',
    );
    assert.equal(
      football.selectionOutcome(
        s('firstHalfResult', 'home'),
        { homeGoals: 2, awayGoals: 1 },
        { halfTimeScore: { homeGoals: 1, awayGoals: 0 } },
      ),
      'won',
    );
    assert.equal(
      football.selectionOutcome(
        s('firstHalfResult', 'away'),
        { homeGoals: 2, awayGoals: 1 },
        { halfTimeScore: { homeGoals: 0, awayGoals: 1 } },
      ),
      'won',
    );
    assert.equal(
      football.selectionOutcome(
        s('firstHalfResult', 'away'),
        { homeGoals: 2, awayGoals: 1 },
        { halfTimeScore: { homeGoals: 1, awayGoals: 0 } },
      ),
      'lost',
    );
  });

  test('normalizeHalfTimeScore valide cohérence et bornes', () => {
    assert.equal(football.normalizeHalfTimeScore(undefined, undefined, { homeGoals: 1, awayGoals: 0 }), null);
    assert.deepEqual(
      football.normalizeHalfTimeScore(1, 0, { homeGoals: 2, awayGoals: 1 }),
      { homeGoals: 1, awayGoals: 0 },
    );
    assert.deepEqual(
      football.normalizeHalfTimeScore('0', '0', { homeGoals: 0, awayGoals: 0 }),
      { homeGoals: 0, awayGoals: 0 },
    );
    expectCode(
      () => football.normalizeHalfTimeScore(1, null, { homeGoals: 2, awayGoals: 1 }),
      'invalid_score',
    );
    expectCode(
      () => football.normalizeHalfTimeScore(2, 0, { homeGoals: 1, awayGoals: 0 }),
      'invalid_score',
    );
    expectCode(
      () => football.normalizeHalfTimeScore(-1, 0, { homeGoals: 1, awayGoals: 0 }),
      'invalid_score',
    );
  });

  test('cashoutOfferGNF : simple et combiné, avant match et en direct', () => {
    const pendingHome = {
      type: 'single',
      matchId: 'm1',
      market: 'matchResult',
      selection: 'home',
      oddsMilli: 2000,
      stakeGNF: 1000,
      status: 'pending',
    };
    const open = fakeMatch('m1', 'open', { bettingOpen: true });
    assert.equal(football.cashoutOfferGNF({ bet: pendingHome, match: open }), 900);
    // Match introuvable, déjà réglé, annulé ou cashout désactivé → indisponible.
    assert.equal(football.cashoutOfferGNF({ bet: pendingHome, match: null }), null);
    assert.equal(
      football.cashoutOfferGNF({ bet: pendingHome, match: fakeMatch('m1', 'settled') }),
      null,
    );
    assert.equal(
      football.cashoutOfferGNF({ bet: pendingHome, match: fakeMatch('m1', 'cancelled') }),
      null,
    );
    assert.equal(
      football.cashoutOfferGNF({
        bet: pendingHome,
        match: fakeMatch('m1', 'open', { cashoutEnabled: false }),
      }),
      null,
    );
    assert.equal(
      football.cashoutOfferGNF({
        bet: { ...pendingHome, status: 'won' },
        match: open,
      }),
      null,
    );

    // En direct : 1-0 → sélection domicile provisoirement gagnante.
    const leading = fakeMatch('m1', 'live', {
      live: { homeGoals: 1, awayGoals: 0 },
    });
    assert.equal(
      football.cashoutOfferGNF({ bet: pendingHome, match: leading }),
      1800, // 90 % de 1000 × 2,0
    );
    // Menée 0-1 → provisoirement perdante : 10 % de la mise.
    const trailing = fakeMatch('m1', 'live', {
      live: { homeGoals: 0, awayGoals: 1 },
    });
    assert.equal(football.cashoutOfferGNF({ bet: pendingHome, match: trailing }), 100);
    // Le cashout en direct évalue la sélection au score courant : « les deux
    // équipes marquent » à 0-0 est provisoirement perdante → 10 % de la mise.
    const bttsBet = {
      ...pendingHome,
      market: 'btts',
      selection: 'yes',
      oddsMilli: 1800,
    };
    const nilNil = fakeMatch('m1', 'live', {
      live: { homeGoals: 0, awayGoals: 0 },
    });
    assert.equal(football.cashoutOfferGNF({ bet: bttsBet, match: nilNil }), 100);
    // Mi-temps sans score officiel : issue inconnue → 90 % de la mise.
    const firstHalfBet = {
      ...pendingHome,
      market: 'firstHalfResult',
      selection: 'home',
      oddsMilli: 2400,
    };
    assert.equal(
      football.cashoutOfferGNF({ bet: firstHalfBet, match: leading }),
      900,
    );

    // Combiné : une jambe perdue (déjà réglée) → pas de cashout.
    const combo = {
      type: 'combo',
      oddsMilli: 4000,
      stakeGNF: 1000,
      status: 'pending',
      legs: [
        {
          matchId: 'm1',
          market: 'matchResult',
          selection: 'home',
          oddsMilli: 2000,
          status: 'won',
        },
        {
          matchId: 'm2',
          market: 'matchResult',
          selection: 'away',
          oddsMilli: 2000,
          status: 'lost',
        },
      ],
    };
    const matches = new Map([
      ['m1', fakeMatch('m1', 'settled')],
      ['m2', fakeMatch('m2', 'settled')],
    ]);
    assert.equal(football.cashoutOfferGNF({ bet: combo, matchesById: matches }), null);

    // Combiné en direct avec une jambe provisoirement perdue → 10 % de la mise.
    const liveCombo = {
      ...combo,
      oddsMilli: 4000,
      legs: [
        {
          matchId: 'm1',
          market: 'matchResult',
          selection: 'home',
          oddsMilli: 2000,
          status: 'pending',
        },
        {
          matchId: 'm2',
          market: 'matchResult',
          selection: 'away',
          oddsMilli: 2000,
          status: 'pending',
        },
      ],
    };
    const liveMatches = new Map([
      ['m1', fakeMatch('m1', 'live', { live: { homeGoals: 1, awayGoals: 0 } })],
      ['m2', fakeMatch('m2', 'live', { live: { homeGoals: 1, awayGoals: 0 } })],
    ]);
    assert.equal(
      football.cashoutOfferGNF({ bet: liveCombo, matchesById: liveMatches }),
      100,
    );

    // Combiné en direct : les deux jambes gagnantes → 90 % du gain potentiel.
    const bothLeading = new Map([
      ['m1', fakeMatch('m1', 'live', { live: { homeGoals: 1, awayGoals: 0 } })],
      ['m2', fakeMatch('m2', 'live', { live: { homeGoals: 0, awayGoals: 1 } })],
    ]);
    const comboPayout = football.footballPayoutGNF(
      1000,
      football.comboOddsMilli([2000, 2000]),
    );
    assert.equal(
      football.cashoutOfferGNF({ bet: liveCombo, matchesById: bothLeading }),
      Math.floor(comboPayout * 0.9),
    );

    // Combiné dont une jambe reste à venir → 90 % de la mise.
    const mixed = new Map([
      ['m1', fakeMatch('m1', 'live', { live: { homeGoals: 1, awayGoals: 0 } })],
      ['m2', fakeMatch('m2', 'open')],
    ]);
    assert.equal(
      football.cashoutOfferGNF({ bet: liveCombo, matchesById: mixed }),
      900,
    );
  });

  test('promo : normalisation, montants, plafonds, expiration et bonus inscription', () => {
    assert.equal(promo.normalizePromoCode('  bienvenue2027 '), 'BIENVENUE2027');
    assert.equal(promo.normalizePromoCode('welcome_2027'), 'WELCOME_2027');
    expectCode(() => promo.normalizePromoCode('AB'), 'invalid_promo_code');
    expectCode(() => promo.normalizePromoCode('BAD CODE'), 'invalid_promo_code');
    expectCode(() => promo.normalizePromoCode('CODE!'), 'invalid_promo_code');
    expectCode(() => promo.normalizePromoCode(null), 'invalid_promo_code');

    const generated = promo.generatePromoCode();
    assert.match(generated, /^[A-Z2-9]{8}$/);
    assert.ok(!/[IO01]/.test(generated));

    assert.equal(promo.normalizePromoAmountGnf(100), 100);
    assert.equal(promo.normalizePromoAmountGnf('5000000'), 5000000);
    expectCode(() => promo.normalizePromoAmountGnf(99), 'invalid_promo_amount');
    expectCode(() => promo.normalizePromoAmountGnf(5_000_001), 'invalid_promo_amount');
    expectCode(() => promo.normalizePromoAmountGnf('abc'), 'invalid_promo_amount');

    assert.equal(promo.normalizeMaxRedemptions(undefined), null);
    assert.equal(promo.normalizeMaxRedemptions('25'), 25);
    expectCode(() => promo.normalizeMaxRedemptions(0), 'invalid_max_redemptions');
    expectCode(() => promo.normalizeMaxRedemptions(1_000_001), 'invalid_max_redemptions');

    const now = Date.now();
    assert.equal(promo.normalizePromoExpiresAt(null, { now }), null);
    expectCode(
      () => promo.normalizePromoExpiresAt(new Date(now - 1000), { now }),
      'invalid_expires_at',
    );
    expectCode(() => promo.normalizePromoExpiresAt('pas une date', { now }), 'invalid_expires_at');
    const future = promo.normalizePromoExpiresAt(new Date(now + 60_000), { now });
    assert.equal(promo.isPromoExpired({ expiresAt: future }, now), false);
    assert.equal(promo.isPromoExpired({ expiresAt: future }, now + 60_000), true);
    assert.equal(promo.isPromoExpired({ expiresAt: null }, now), false);

    const prevBonus = process.env.SIGNUP_BONUS_GNF;
    const prevEnv = process.env.NODE_ENV;
    try {
      delete process.env.SIGNUP_BONUS_GNF;
      process.env.NODE_ENV = 'test';
      assert.equal(promo.resolveSignupBonusGnf(), 0);
      process.env.NODE_ENV = 'production';
      assert.equal(promo.resolveSignupBonusGnf(), 5000);
      process.env.SIGNUP_BONUS_GNF = '0';
      assert.equal(promo.resolveSignupBonusGnf(), 0);
      process.env.SIGNUP_BONUS_GNF = '2500';
      assert.equal(promo.resolveSignupBonusGnf(), 2500);
      process.env.SIGNUP_BONUS_GNF = 'invalide';
      assert.equal(promo.resolveSignupBonusGnf(), 0);
      process.env.SIGNUP_BONUS_GNF = '-5';
      assert.equal(promo.resolveSignupBonusGnf(), 0);
    } finally {
      if (prevBonus === undefined) delete process.env.SIGNUP_BONUS_GNF;
      else process.env.SIGNUP_BONUS_GNF = prevBonus;
      if (prevEnv === undefined) delete process.env.NODE_ENV;
      else process.env.NODE_ENV = prevEnv;
    }
  });
});

// ---------------------------------------------------------------------------
// API HTTP : mémoire + PostgreSQL (pg-mem)
// ---------------------------------------------------------------------------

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

async function createMatch(base, payload) {
  const created = await call(base, 'POST', '/api/admin/football/matches', {
    admin: ADMIN,
    body: payload,
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  return created.body.match;
}

async function placeBet(base, user, body, key) {
  return call(base, 'POST', '/api/football/bets', {
    token: user.token,
    headers: key ? { 'idempotency-key': key } : {},
    body,
  });
}

async function placeCombo(base, user, body, key) {
  return call(base, 'POST', '/api/football/combos', {
    token: user.token,
    headers: key ? { 'idempotency-key': key } : {},
    body,
  });
}

async function cashout(base, user, betId, key) {
  return call(base, 'POST', `/api/football/bets/${betId}/cashout`, {
    token: user.token,
    headers: key ? { 'idempotency-key': key } : {},
  });
}

async function mine(base, user) {
  const res = await call(base, 'GET', '/api/football/bets/mine', {
    token: user.token,
  });
  assert.equal(res.status, 200, JSON.stringify(res.body));
  return res.body;
}

function suite(name, options) {
  describe(name, () => {
    let built;
    let base;

    before(async () => {
      built = await buildServer({
        pool: options?.pool ?? null,
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
      });
      base = await listen(built.server);
    });

    after(async () => stop(built));

    test('configuration : marchés étendus, cashout et live exposés', async () => {
      const config = await call(base, 'GET', '/api/football/config');
      assert.equal(config.status, 200);
      assert.deepEqual(config.body.markets, [
        'matchResult',
        'doubleChance',
        'totals',
      ]);
      assert.deepEqual(config.body.extraMarkets, [
        'btts',
        'oddEven',
        'firstHalfResult',
        'goalsBands',
      ]);
      // Compatibilité : `marketsBySport.football` reste la liste historique
      // des 5 marchés ; les 4 nouveaux passent par `extraMarkets`.
      assert.deepEqual(config.body.marketsBySport.football, [
        'matchResult',
        'doubleChance',
        'totals',
        'handicap',
        'drawNoBet',
      ]);
      for (const market of config.body.extraMarkets) {
        assert.ok(!config.body.marketsBySport.football.includes(market));
      }
      assert.equal(config.body.cashout.enabled, true);
      assert.equal(config.body.liveBetting, true);
    });

    test('cashout simple avant match : offre serveur, crédit unique, idempotence', async () => {
      const user = await fundedUser(base, '624410011');
      const other = await registerUser(base, '624410012');
      const match = await createMatch(base, basicMatchPayload());

      const placed = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'cashout-simple-1',
      );
      assert.equal(placed.status, 200, JSON.stringify(placed.body));
      assert.equal(placed.body.newBalanceGNF, 99000);
      assert.equal(placed.body.bet.status, 'pending');
      const betId = placed.body.bet.id;

      const list = await mine(base, user);
      const listed = list.bets.find((bet) => bet.id === betId);
      assert.equal(listed.cashoutOfferGNF, 900);
      assert.equal(listed.isLive, false);

      // Un autre joueur ne peut pas encaisser ce pari.
      const forbidden = await cashout(base, other, betId, 'cashout-other');
      assert.equal(forbidden.status, 404);
      assert.equal(forbidden.body.code, 'bet_not_found');

      const done = await cashout(base, user, betId, 'cashout-key-1');
      assert.equal(done.status, 200, JSON.stringify(done.body));
      assert.equal(done.body.amountGNF, 900);
      assert.equal(done.body.bet.status, 'cashed_out');
      assert.equal(done.body.bet.payoutGNF, 900);
      assert.equal(done.body.newBalanceGNF, 99900);
      assert.equal(done.body.duplicated, false);
      assert.equal(done.body.transaction.kind, 'football_cashout');
      assert.equal(done.body.transaction.amountGNF, 900);

      // Rejeu (même clé ou nouvelle clé) : jamais de second crédit.
      const replay = await cashout(base, user, betId, 'cashout-key-1');
      assert.equal(replay.status, 200);
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.amountGNF, 900);
      assert.equal(replay.body.newBalanceGNF, 99900);
      const replay2 = await cashout(base, user, betId, 'cashout-key-2');
      assert.equal(replay2.status, 200);
      assert.equal(replay2.body.duplicated, true);
      assert.equal(replay2.body.newBalanceGNF, 99900);

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, 99900);
      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${user.userId}/transactions`,
        { token: user.token },
      );
      const cashouts = transactions.body.transactions.filter(
        (tx) => tx.kind === 'football_cashout',
      );
      assert.equal(cashouts.length, 1);

      // Le match réglé ensuite ne retouche jamais le pari encaissé.
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 2, awayGoals: 0 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      const after = await mine(base, user);
      const still = after.bets.find((bet) => bet.id === betId);
      assert.equal(still.status, 'cashed_out');
      assert.equal(still.payoutGNF, 900);
    });

    test('cashout indisponible : option désactivée ou pari déjà réglé', async () => {
      const user = await fundedUser(base, '624410013');
      const noCashout = await createMatch(
        base,
        basicMatchPayload({ cashoutEnabled: false }),
      );
      const placed = await placeBet(
        base,
        user,
        {
          matchId: noCashout.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'cashout-disabled-1',
      );
      assert.equal(placed.status, 200, JSON.stringify(placed.body));
      const list = await mine(base, user);
      const listed = list.bets.find((bet) => bet.id === placed.body.bet.id);
      assert.equal(listed.cashoutOfferGNF, null);
      const refused = await cashout(base, user, placed.body.bet.id, 'cashout-off-1');
      assert.equal(refused.status, 409);
      assert.equal(refused.body.code, 'cashout_unavailable');

      const match = await createMatch(base, basicMatchPayload());
      const second = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'cashout-settled-1',
      );
      assert.equal(second.status, 200, JSON.stringify(second.body));
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 1, awayGoals: 0 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      const refusedSettled = await cashout(
        base,
        user,
        second.body.bet.id,
        'cashout-settled-2',
      );
      assert.equal(refusedSettled.status, 409);
      assert.equal(refusedSettled.body.code, 'bet_not_cashable');
    });

    test('paris en direct : ouverture explicite, suspension auto au changement de score, cashout live', async () => {
      const user = await fundedUser(base, '624410014');
      const match = await createMatch(
        base,
        basicMatchPayload({ odds: { ...basicMatchPayload().odds, home: 2.0 } }),
      );

      // Passage en direct sans activation : paris fermés.
      const started = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 0, minute: 10, period: "10'" },
        },
      );
      assert.equal(started.status, 200, JSON.stringify(started.body));
      assert.equal(started.body.match.status, 'live');
      assert.equal(started.body.match.liveBettingEnabled, false);
      assert.equal(started.body.match.bettingOpen, false);
      const closed = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'live-closed-1',
      );
      assert.equal(closed.status, 409);
      assert.equal(closed.body.code, 'betting_closed');

      // Activation explicite des paris live.
      const opened = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 0, minute: 12, period: "12'", liveBettingEnabled: true },
        },
      );
      assert.equal(opened.status, 200, JSON.stringify(opened.body));
      assert.equal(opened.body.match.liveBettingEnabled, true);
      assert.equal(opened.body.match.bettingOpen, true);

      const liveBet = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'live-bet-1',
      );
      assert.equal(liveBet.status, 200, JSON.stringify(liveBet.body));
      assert.equal(liveBet.body.bet.isLive, true);
      assert.equal(liveBet.body.newBalanceGNF, 99000);
      const betId = liveBet.body.bet.id;

      // Changement de score sans réactivation → suspension automatique.
      const equalized = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 1, minute: 20, period: "20'" },
        },
      );
      assert.equal(equalized.status, 200, JSON.stringify(equalized.body));
      assert.equal(equalized.body.match.liveBettingEnabled, false);
      assert.equal(equalized.body.match.bettingOpen, false);
      const afterGoal = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'draw',
          amountGNF: 1000,
        },
        'live-closed-2',
      );
      assert.equal(afterGoal.status, 409);
      assert.equal(afterGoal.body.code, 'betting_closed');

      // À 1-1, le pari domicile est provisoirement perdant : offre 10 %.
      let list = await mine(base, user);
      assert.equal(
        list.bets.find((bet) => bet.id === betId).cashoutOfferGNF,
        100,
      );

      // Réactivation + nouveau score (2-1), réactivation explicite conservée.
      const leadAgain = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 2, awayGoals: 1, minute: 30, period: "30'", liveBettingEnabled: true },
        },
      );
      assert.equal(leadAgain.status, 200, JSON.stringify(leadAgain.body));
      assert.equal(leadAgain.body.match.liveBettingEnabled, true);
      assert.equal(leadAgain.body.match.bettingOpen, true);

      // Provisoirement gagnant : 90 % du gain potentiel (2000 × 90 %).
      list = await mine(base, user);
      assert.equal(
        list.bets.find((bet) => bet.id === betId).cashoutOfferGNF,
        1800,
      );
      const done = await cashout(base, user, betId, 'cashout-live-1');
      assert.equal(done.status, 200, JSON.stringify(done.body));
      assert.equal(done.body.amountGNF, 1800);
      assert.equal(done.body.bet.status, 'cashed_out');
      assert.equal(done.body.newBalanceGNF, 100800);
      assert.equal(done.body.transaction.kind, 'football_cashout');

      // PATCH en direct : les interrupteurs passent, le reste est figé.
      const patched = await call(
        base,
        'PATCH',
        `/api/admin/football/matches/${match.id}`,
        {
          admin: ADMIN,
          body: { liveBettingEnabled: false, cashoutEnabled: false },
        },
      );
      assert.equal(patched.status, 200, JSON.stringify(patched.body));
      assert.equal(patched.body.match.liveBettingEnabled, false);
      assert.equal(patched.body.match.cashoutEnabled, false);
      const frozen = await call(
        base,
        'PATCH',
        `/api/admin/football/matches/${match.id}`,
        { admin: ADMIN, body: { homeTeam: 'Horoya Athlétic' } },
      );
      assert.equal(frozen.status, 409);
      assert.equal(frozen.body.code, 'match_closed');

      // Règlement final : le pari encaissé n'est pas retouché.
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 3, awayGoals: 1 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      list = await mine(base, user);
      const finalBet = list.bets.find((bet) => bet.id === betId);
      assert.equal(finalBet.status, 'cashed_out');
      assert.equal(finalBet.payoutGNF, 1800);
    });

    test('combiné avec jambe live : isLive et cashout du combiné', async () => {
      const user = await fundedUser(base, '624410015');
      const matchA = await createMatch(base, basicMatchPayload({ homeTeam: 'Horoya AC' }));
      const matchB = await createMatch(base, basicMatchPayload({ homeTeam: 'AS Kaloum' }));
      const live = await call(
        base,
        'POST',
        `/api/admin/football/matches/${matchB.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 0, minute: 15, period: "15'", liveBettingEnabled: true },
        },
      );
      assert.equal(live.status, 200, JSON.stringify(live.body));

      const placed = await placeCombo(
        base,
        user,
        {
          selections: [
            { matchId: matchA.id, market: 'matchResult', selection: 'home' },
            { matchId: matchB.id, market: 'matchResult', selection: 'home' },
          ],
          amountGNF: 1000,
        },
        'combo-live-1',
      );
      assert.equal(placed.status, 200, JSON.stringify(placed.body));
      assert.equal(placed.body.bet.type, 'combo');
      assert.equal(placed.body.bet.isLive, true);
      assert.equal(placed.body.newBalanceGNF, 99000);
      const betId = placed.body.bet.id;

      // Jambe live gagnante + jambe à venir → offre 90 % de la mise.
      let list = await mine(base, user);
      assert.equal(
        list.bets.find((bet) => bet.id === betId).cashoutOfferGNF,
        900,
      );
      const done = await cashout(base, user, betId, 'combo-cashout-1');
      assert.equal(done.status, 200, JSON.stringify(done.body));
      assert.equal(done.body.amountGNF, 900);
      assert.equal(done.body.bet.status, 'cashed_out');
      assert.equal(done.body.bet.type, 'combo');
      assert.equal(done.body.transaction.kind, 'football_cashout');
      assert.equal(done.body.newBalanceGNF, 99900);
      const replay = await cashout(base, user, betId, 'combo-cashout-1');
      assert.equal(replay.status, 200);
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.newBalanceGNF, 99900);

      // Un changement de score suspend les paris live du match B.
      const equalized = await call(
        base,
        'POST',
        `/api/admin/football/matches/${matchB.id}/live`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 1, minute: 25, period: "25'" },
        },
      );
      assert.equal(equalized.status, 200, JSON.stringify(equalized.body));
      assert.equal(equalized.body.match.liveBettingEnabled, false);
    });

    test('marchés étendus : placement, règlement avec score de mi-temps et remboursement sans score', async () => {
      const user = await fundedUser(base, '624410016');
      const match = await createMatch(base, fullMatchPayload());
      assert.equal(match.markets.btts.enabled, true);
      assert.equal(match.markets.oddEven.enabled, true);
      assert.equal(match.markets.firstHalfResult.enabled, true);
      assert.equal(match.markets.goalsBands.enabled, true);
      assert.equal(match.markets.btts.odds.yes, 1.8);
      assert.equal(match.markets.goalsBands.odds.band2to3, 1.95);
      assert.equal(match.cashoutEnabled, true);

      const picks = [
        ['btts', 'yes', 1000, 'ext-1'],
        ['oddEven', 'odd', 1000, 'ext-2'],
        ['goalsBands', 'band2to3', 1000, 'ext-3'],
        ['firstHalfResult', 'home', 1000, 'ext-4'],
        ['firstHalfResult', 'away', 1000, 'ext-5'],
      ];
      const ids = [];
      for (const [market, selection, amountGNF, key] of picks) {
        const placed = await placeBet(
          base,
          user,
          { matchId: match.id, market, selection, amountGNF },
          key,
        );
        assert.equal(placed.status, 200, JSON.stringify(placed.body));
        assert.equal(placed.body.bet.market, market);
        assert.equal(placed.body.bet.selection, selection);
        ids.push(placed.body.bet.id);
      }
      let list = await mine(base, user);
      assert.equal(list.balanceGNF, 95000);

      // Score de mi-temps incohérent (2-0 pour 1-1 final) → refus.
      const badHalf = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        {
          admin: ADMIN,
          body: { homeGoals: 1, awayGoals: 1, halfTimeHomeGoals: 2, halfTimeAwayGoals: 0 },
        },
      );
      assert.equal(badHalf.status, 400);
      assert.equal(badHalf.body.code, 'invalid_score');
      const partialHalf = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        {
          admin: ADMIN,
          body: { homeGoals: 2, awayGoals: 1, halfTimeHomeGoals: 1 },
        },
      );
      assert.equal(partialHalf.status, 400);
      assert.equal(partialHalf.body.code, 'invalid_score');

      // 2-1 final, 1-0 à la mi-temps : btts oui, total 3 impair, bande 2-3,
      // mi-temps domicile gagnent ; mi-temps extérieur perd.
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        {
          admin: ADMIN,
          body: { homeGoals: 2, awayGoals: 1, halfTimeHomeGoals: 1, halfTimeAwayGoals: 0 },
        },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      assert.deepEqual(settled.body.match.halfTimeScore, {
        homeGoals: 1,
        awayGoals: 0,
      });
      assert.equal(settled.body.wonBets, 4);
      assert.equal(settled.body.lostBets, 1);
      list = await mine(base, user);
      const byId = new Map(list.bets.map((bet) => [bet.id, bet]));
      assert.equal(byId.get(ids[0]).status, 'won');
      assert.equal(byId.get(ids[0]).payoutGNF, 1800);
      assert.equal(byId.get(ids[1]).status, 'won');
      assert.equal(byId.get(ids[1]).payoutGNF, 1950);
      assert.equal(byId.get(ids[2]).status, 'won');
      assert.equal(byId.get(ids[2]).payoutGNF, 1950);
      assert.equal(byId.get(ids[3]).status, 'won');
      assert.equal(byId.get(ids[3]).payoutGNF, 2400);
      assert.equal(byId.get(ids[4]).status, 'lost');
      assert.equal(byId.get(ids[4]).payoutGNF, 0);
      // 95 000 + 1800 + 1950 + 1950 + 2400 = 103 100
      assert.equal(list.balanceGNF, 103100);

      // Sans score de mi-temps officiel : firstHalfResult remboursé.
      const second = await createMatch(base, fullMatchPayload());
      const halfBet = await placeBet(
        base,
        user,
        {
          matchId: second.id,
          market: 'firstHalfResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'ext-half-void-1',
      );
      assert.equal(halfBet.status, 200, JSON.stringify(halfBet.body));
      const plain = await call(
        base,
        'POST',
        `/api/admin/football/matches/${second.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 1, awayGoals: 0 } },
      );
      assert.equal(plain.status, 200, JSON.stringify(plain.body));
      assert.equal(plain.body.match.halfTimeScore, null);
      assert.equal(plain.body.refundedBets, 1);
      assert.equal(plain.body.refundedGNF, 1000);
      const afterVoid = await mine(base, user);
      const voided = afterVoid.bets.find(
        (bet) => bet.id === halfBet.body.bet.id,
      );
      assert.equal(voided.status, 'refunded');
      assert.equal(voided.payoutGNF, 1000);
      assert.equal(afterVoid.balanceGNF, 103100);
    });

    test('codes promo : admin, joueur, plafond, expiration et doublon', async () => {
      const alice = await registerUser(base, '624410017');
      const bob = await registerUser(base, '624410018');

      // Un joueur n'accède pas aux routes d'administration.
      const forbidden = await call(base, 'POST', '/api/admin/promos', {
        token: alice.token,
        body: { code: 'INTERDIT', amountGNF: 1000 },
      });
      assert.ok([401, 403].includes(forbidden.status));

      const created = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: { code: ' bienvenue2027 ', amountGNF: 3000, maxRedemptions: 1 },
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      assert.equal(created.body.promo.code, 'BIENVENUE2027');
      assert.equal(created.body.promo.amountGNF, 3000);
      assert.equal(created.body.promo.maxRedemptions, 1);
      assert.equal(created.body.promo.redemptionCount, 0);
      assert.equal(created.body.promo.active, true);

      const duplicate = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: { code: 'BIENVENUE2027', amountGNF: 500 },
      });
      assert.equal(duplicate.status, 409);
      assert.equal(duplicate.body.code, 'promo_exists');

      const badAmount = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: { code: 'TROP_PETIT', amountGNF: 50 },
      });
      assert.equal(badAmount.status, 400);
      assert.equal(badAmount.body.code, 'invalid_promo_amount');

      const auto = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: { amountGNF: 500 },
      });
      assert.equal(auto.status, 201, JSON.stringify(auto.body));
      assert.match(auto.body.promo.code, /^[A-Z2-9]{8}$/);

      const inactive = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: { code: 'INACTIF', amountGNF: 1000, active: false },
      });
      assert.equal(inactive.status, 201, JSON.stringify(inactive.body));
      assert.equal(inactive.body.promo.active, false);

      const expiring = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: {
          code: 'EXPIRE_BIENTOT',
          amountGNF: 1000,
          expiresAt: futureIso(30),
        },
      });
      assert.equal(expiring.status, 201, JSON.stringify(expiring.body));
      assert.ok(expiring.body.promo.expiresAt);
      const expiredPatch = await call(
        base,
        'PATCH',
        '/api/admin/promos/EXPIRE_BIENTOT',
        {
          admin: ADMIN,
          body: { expiresAt: new Date(Date.now() - 60_000).toISOString() },
        },
      );
      assert.equal(expiredPatch.status, 200, JSON.stringify(expiredPatch.body));
      assert.equal(expiredPatch.body.promo.expired, true);

      const pastCreate = await call(base, 'POST', '/api/admin/promos', {
        admin: ADMIN,
        body: {
          code: 'PASSE',
          amountGNF: 1000,
          expiresAt: new Date(Date.now() - 60_000).toISOString(),
        },
      });
      assert.equal(pastCreate.status, 400);
      assert.equal(pastCreate.body.code, 'invalid_expires_at');

      // Le joueur applique le code une seule fois, crédit tracé.
      const redeemed = await call(base, 'POST', '/api/promo/redeem', {
        token: alice.token,
        body: { code: 'bienvenue2027' },
      });
      assert.equal(redeemed.status, 200, JSON.stringify(redeemed.body));
      assert.equal(redeemed.body.amountGNF, 3000);
      assert.equal(redeemed.body.balanceGNF, 3000);
      assert.equal(redeemed.body.transaction.kind, 'promo_code');
      assert.equal(redeemed.body.transaction.amountGNF, 3000);
      assert.equal(redeemed.body.promo.redemptionCount, 1);

      const again = await call(base, 'POST', '/api/promo/redeem', {
        token: alice.token,
        body: { code: 'BIENVENUE2027' },
      });
      assert.equal(again.status, 409);
      assert.equal(again.body.code, 'promo_already_redeemed');

      const exhausted = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: 'BIENVENUE2027' },
      });
      assert.equal(exhausted.status, 409);
      assert.equal(exhausted.body.code, 'promo_exhausted');

      const off = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: 'INACTIF' },
      });
      assert.equal(off.status, 409);
      assert.equal(off.body.code, 'promo_inactive');

      const expired = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: 'EXPIRE_BIENTOT' },
      });
      assert.equal(expired.status, 409);
      assert.equal(expired.body.code, 'promo_expired');

      const unknown = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: 'INCONNU' },
      });
      assert.equal(unknown.status, 404);
      assert.equal(unknown.body.code, 'promo_not_found');

      const anonymous = await call(base, 'POST', '/api/promo/redeem', {
        body: { code: auto.body.promo.code },
      });
      assert.equal(anonymous.status, 401);

      const invalid = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: 'x' },
      });
      assert.equal(invalid.status, 400);
      assert.equal(invalid.body.code, 'invalid_promo_code');

      // Un second joueur peut utiliser un code encore disponible.
      const autoRedeem = await call(base, 'POST', '/api/promo/redeem', {
        token: bob.token,
        body: { code: auto.body.promo.code },
      });
      assert.equal(autoRedeem.status, 200, JSON.stringify(autoRedeem.body));
      assert.equal(autoRedeem.body.balanceGNF, 500);
      assert.equal(autoRedeem.body.promo.redemptionCount, 1);

      // Mise à jour admin : désactivation du code auto.
      const updated = await call(
        base,
        'PATCH',
        `/api/admin/promos/${auto.body.promo.code}`,
        { admin: ADMIN, body: { active: false } },
      );
      assert.equal(updated.status, 200, JSON.stringify(updated.body));
      assert.equal(updated.body.promo.active, false);

      const list = await call(base, 'GET', '/api/admin/promos', { admin: ADMIN });
      assert.equal(list.status, 200);
      assert.equal(list.body.promos.length, 4);
      const found = list.body.promos.find((p) => p.code === 'BIENVENUE2027');
      assert.equal(found.redemptionCount, 1);

      // Journal du joueur : une seule écriture promo_code.
      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${alice.userId}/transactions`,
        { token: alice.token },
      );
      const promoTx = transactions.body.transactions.filter(
        (tx) => tx.kind === 'promo_code',
      );
      assert.equal(promoTx.length, 1);
      assert.equal(promoTx[0].reference, 'BIENVENUE2027');
    });

    test('bonus inscription : désactivé par défaut, versé une seule fois quand configuré', async () => {
      const before = await registerUser(base, '624410019');
      assert.equal(before.balanceGNF, 0);
      const walletBefore = await call(
        base,
        'GET',
        `/api/wallet/${before.userId}`,
        { token: before.token },
      );
      assert.equal(walletBefore.body.balanceGNF, 0);
      const txBefore = await call(
        base,
        'GET',
        `/api/wallet/${before.userId}/transactions`,
        { token: before.token },
      );
      assert.equal(txBefore.body.transactions.length, 0);
    });
  });
}

suite('nouveautés football (cashout, live, promo) — stockage en mémoire');
suite('nouveautés football (cashout, live, promo) — stockage PostgreSQL (pg-mem)', {
  pool: createPgMemPool(),
});

// Le bonus d'inscription est testé à part car il dépend de SIGNUP_BONUS_GNF,
// lu à la création de chaque compte.
describe('bonus inscription — SIGNUP_BONUS_GNF', () => {
  let previous;
  let built;
  let base;

  before(async () => {
    previous = process.env.SIGNUP_BONUS_GNF;
    process.env.SIGNUP_BONUS_GNF = '5000';
    built = await buildServer({
      seed: true,
      exposeCodes: true,
      adminToken: ADMIN,
    });
    base = await listen(built.server);
  });

  after(async () => {
    await stop(built);
    if (previous === undefined) delete process.env.SIGNUP_BONUS_GNF;
    else process.env.SIGNUP_BONUS_GNF = previous;
  });

  test('compte créé : crédit unique de 5 000 GNF tracé en signup_bonus', async () => {
    const user = await registerUser(base, '624410021');
    assert.equal(user.balanceGNF, 5000);
    const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
      token: user.token,
    });
    assert.equal(wallet.body.balanceGNF, 5000);
    const transactions = await call(
      base,
      'GET',
      `/api/wallet/${user.userId}/transactions`,
      { token: user.token },
    );
    const bonuses = transactions.body.transactions.filter(
      (tx) => tx.kind === 'signup_bonus',
    );
    assert.equal(bonuses.length, 1);
    assert.equal(bonuses[0].amountGNF, 5000);
  });

  test('stockage : bonus versé une seule fois même en cas de rappel', async () => {
    const store = new MemoryStore({ seed: false });
    const user = store._getOrCreateUser('+224624410022');
    assert.equal(store.wallets.get(user.id), 5000);
    assert.equal(store._grantSignupBonus(user.id), null);
    assert.equal(store.wallets.get(user.id), 5000);
    const transactions = await store.listTransactions(user.id);
    assert.equal(
      transactions.filter((tx) => tx.kind === 'signup_bonus').length,
      1,
    );
  });

  test('compte existant non recrédité à la reconnexion', async () => {
    const store = new MemoryStore({ seed: false });
    const requested = await store.requestLoginCode('624410024');
    const login = await store.verifyLoginCode('624410024', requested.code);
    assert.equal(login.balanceGNF, 5000);
    const second = await store.completePhoneLogin('624410024');
    assert.equal(second.balanceGNF, 5000);
    assert.equal(second.isNewAccount, false);
    const transactions = await store.listTransactions(login.userId);
    assert.equal(
      transactions.filter((tx) => tx.kind === 'signup_bonus').length,
      1,
    );
  });
});
