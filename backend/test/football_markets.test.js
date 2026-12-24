'use strict';

// Étape 2 multi-sports : marchés `handicap` et `drawNoBet` (football),
// sports basketball / american_football (résultat à deux issues, handicap,
// total de points), push remboursé (void) sur les sélections simples et les
// combinés, filtrage par sport, sur règles pures, stockage mémoire et
// PostgreSQL (pg-mem).

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const football = require('../src/football');
const { MemoryStore } = require('../src/store');
const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-multi-sports';
const FUTURE = new Date(Date.now() + 3_600_000).toISOString();

function expectCode(fn, code) {
  assert.throws(fn, (error) => {
    assert.equal(error.code, code);
    assert.ok(error instanceof Error);
    return true;
  });
}

function basketPayload(overrides = {}) {
  return {
    sport: 'basketball',
    homeTeam: 'Pistons',
    awayTeam: 'Hawks',
    competition: 'NBA',
    startsAt: FUTURE,
    totalsLine: 219.5,
    handicapLine: -2.5,
    markets: { matchResult: true, handicap: true, totals: true },
    odds: {
      home: 1.9,
      away: 1.9,
      over: 1.9,
      under: 1.9,
      handicapHome: 1.9,
      handicapAway: 1.9,
    },
    ...overrides,
  };
}

function footballWithNewMarkets(overrides = {}) {
  return {
    homeTeam: 'Horoya AC',
    awayTeam: 'Hafia FC',
    competition: 'Ligue 1 Guinée',
    startsAt: FUTURE,
    totalsLine: 2.5,
    handicapLine: -1.5,
    markets: {
      matchResult: true,
      doubleChance: false,
      totals: true,
      handicap: true,
      drawNoBet: true,
    },
    odds: {
      home: 1.85,
      draw: 3.4,
      away: 4.2,
      over: 1.9,
      under: 1.9,
      handicapHome: 2.05,
      handicapAway: 1.75,
      drawNoBetHome: 1.55,
      drawNoBetAway: 2.45,
    },
    ...overrides,
  };
}

describe('multi-sports — règles pures', () => {
  test('marchés par sport : historique football par défaut, nouveaux marchés explicites', () => {
    const defaults = football.resolveMatchFields(
      {
        homeTeam: 'Horoya AC',
        awayTeam: 'Hafia FC',
        startsAt: FUTURE,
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
      },
      { now: Date.now() },
    );
    assert.equal(defaults.sport, 'football');
    assert.equal(defaults.markets.handicap, false);
    assert.equal(defaults.markets.drawNoBet, false);

    expectCode(
      () =>
        football.resolveMatchFields(
          {
            homeTeam: 'Horoya AC',
            awayTeam: 'Hafia FC',
            startsAt: FUTURE,
            markets: { matchResult: false, doubleChance: false, totals: false, handicap: true },
            odds: { handicapHome: 2.05, handicapAway: 1.75 },
          },
          { now: Date.now() },
        ),
      'missing_handicap_line',
    );

    const handicapOnly = football.resolveMatchFields(
      {
        homeTeam: 'Horoya AC',
        awayTeam: 'Hafia FC',
        startsAt: FUTURE,
        handicapLine: -1.5,
        markets: { matchResult: false, doubleChance: false, totals: false, handicap: true },
        odds: {
          handicapHome: 2.05,
          handicapAway: 1.75,
        },
      },
      { now: Date.now() },
    );
    assert.equal(handicapOnly.markets.handicap, true);
    assert.equal(handicapOnly.markets.handicapLineMilli, -1500);
    assert.equal(handicapOnly.markets.oddsMilli.handicapHome, 2050);
    assert.equal(handicapOnly.markets.oddsMilli.drawNoBetHome, null);

    // Désactiver le handicap retire ses cotes ; comme c'était le seul marché
    // actif, le match ne peut pas rester sans marché.
    expectCode(
      () =>
        football.resolveMatchFields(
          { markets: { handicap: false } },
          { previous: handicapOnly, now: Date.now() },
        ),
      'no_markets',
    );

    const full = football.resolveMatchFields(footballWithNewMarkets(), {
      now: Date.now(),
    });
    assert.equal(full.markets.handicapLineMilli, -1500);
    assert.equal(full.markets.oddsMilli.drawNoBetHome, 1550);
    assert.equal(full.markets.oddsMilli.drawNoBetAway, 2450);
    const withoutHandicap = football.resolveMatchFields(
      { markets: { handicap: false } },
      { previous: full, now: Date.now() },
    );
    assert.equal(withoutHandicap.markets.handicap, false);
    assert.equal(withoutHandicap.markets.oddsMilli.handicapHome, null);
    assert.equal(withoutHandicap.markets.oddsMilli.home, 1850);
  });

  test('basketball : deux issues sans nul, double chance et cotes « draw » refusées', () => {
    const fields = football.resolveMatchFields(basketPayload(), {
      now: Date.now(),
    });
    assert.equal(fields.sport, 'basketball');
    assert.equal(fields.markets.matchResult, true);
    assert.equal(fields.markets.handicap, true);
    assert.equal(fields.markets.totals, true);
    assert.equal(fields.markets.doubleChance, false);
    assert.equal(fields.markets.drawNoBet, false);
    assert.equal(fields.markets.oddsMilli.home, 1900);
    assert.equal(fields.markets.oddsMilli.away, 1900);
    assert.equal(fields.markets.oddsMilli.draw, null);
    assert.equal(fields.markets.handicapLineMilli, -2500);
    assert.equal(fields.markets.totalsLineMilli, 219500);

    expectCode(
      () =>
        football.resolveMatchFields(
          basketPayload({ odds: { ...basketPayload().odds, draw: 15 } }),
          { now: Date.now() },
        ),
      'invalid_odds',
    );
    expectCode(
      () =>
        football.resolveMatchFields(
          basketPayload({
            markets: { matchResult: true, doubleChance: true },
            odds: { home: 1.9, away: 1.9, homeOrDraw: 1.2 },
          }),
          { now: Date.now() },
        ),
      'invalid_markets',
    );
    expectCode(
      () =>
        football.resolveMatchFields(
          basketPayload({ markets: { matchResult: true, drawNoBet: true } }),
          { now: Date.now() },
        ),
      'invalid_markets',
    );
    expectCode(
      () => football.normalizeSport('tennis'),
      'invalid_sport',
    );
    expectCode(
      () =>
        football.normalizeBetSelection('matchResult', 'draw', {
          sport: 'basketball',
        }),
      'invalid_selection',
    );
    expectCode(
      () =>
        football.normalizeBetSelection('doubleChance', 'homeOrDraw', {
          sport: 'basketball',
        }),
      'invalid_market',
    );
    assert.deepEqual(
      football.normalizeBetSelection('handicap', 'away', { sport: 'basketball' }),
      { market: 'handicap', selection: 'away' },
    );
  });

  test('lignes : handicap signé, total de points et bornes par sport', () => {
    assert.equal(football.parseHandicapLineMilli(-1.5), -1500);
    assert.equal(football.parseHandicapLineMilli('+7'), 7000);
    assert.equal(football.parseHandicapLineMilli(2.5, { sport: 'american_football' }), 2500);
    assert.equal(football.parseHandicapLineMilli(-12.5, { sport: 'basketball' }), -12500);
    for (const invalid of [0, 0.3, 10, -10, '']) {
      assert.throws(() => football.parseHandicapLineMilli(invalid));
    }
    for (const invalid of [0, 0.3, 30.5, -35.5, 31]) {
      assert.throws(() => football.parseHandicapLineMilli(invalid, { sport: 'basketball' }));
    }
    assert.equal(football.parseTotalsLineMilli(220, { sport: 'basketball' }), 220000);
    assert.equal(football.parseTotalsLineMilli(36.5, { sport: 'american_football' }), 36500);
    assert.throws(() => football.parseTotalsLineMilli(225.3, { sport: 'basketball' }));
    assert.throws(() => football.parseTotalsLineMilli(2.3));
  });

  test('évaluation : handicap, remis à zéro et push (void)', () => {
    const outcome = (market, selection, lineMilli, homeGoals, awayGoals) =>
      football.selectionOutcome(
        { market, selection, lineMilli },
        { homeGoals, awayGoals },
      );

    // Handicap -1,5 domicile : 2-0 gagne, 1-0 perd ; extérieur +1,5 inversé.
    assert.equal(outcome('handicap', 'home', -1500, 2, 0), 'won');
    assert.equal(outcome('handicap', 'home', -1500, 1, 0), 'lost');
    assert.equal(outcome('handicap', 'away', 1500, 1, 0), 'won');
    assert.equal(outcome('handicap', 'away', 1500, 2, 0), 'lost');
    // Ligne entière : marge exacte = push remboursé.
    assert.equal(outcome('handicap', 'home', -1000, 2, 1), 'void');
    assert.equal(outcome('handicap', 'away', 1000, 2, 1), 'void');
    assert.equal(outcome('handicap', 'home', -2000, 2, 0), 'void');
    assert.equal(outcome('handicap', 'home', -2500, 2, 0), 'lost');
    assert.equal(outcome('handicap', 'home', -2500, 3, 0), 'won');
    assert.equal(outcome('handicap', 'home', null, 2, 0), 'lost');

    // Remis à zéro : nul remboursé, sinon issue exacte.
    assert.equal(outcome('drawNoBet', 'home', null, 1, 1), 'void');
    assert.equal(outcome('drawNoBet', 'away', null, 1, 1), 'void');
    assert.equal(outcome('drawNoBet', 'home', null, 2, 1), 'won');
    assert.equal(outcome('drawNoBet', 'home', null, 1, 2), 'lost');
    assert.equal(outcome('drawNoBet', 'away', null, 1, 2), 'won');

    // Total sur ligne entière : total exact = push remboursé.
    assert.equal(outcome('totals', 'over', 3000, 2, 1), 'void');
    assert.equal(outcome('totals', 'under', 3000, 2, 1), 'void');
    assert.equal(outcome('totals', 'over', 3000, 2, 2), 'won');
    assert.equal(outcome('totals', 'under', 3000, 2, 0), 'won');
    assert.equal(outcome('totals', 'over', 220000, 105, 115), 'void');
  });

  test('libellés et sérialisation multi-sports', () => {
    const footballMatch = {
      homeTeam: 'Horoya AC',
      awayTeam: 'Hafia FC',
      sport: 'football',
    };
    const label = (market, selection, lineMilli = null, match = footballMatch) =>
      football.selectionLabel({ market, selection, lineMilli }, match);
    assert.equal(
      label('handicap', 'home', -1500),
      'Handicap Horoya AC (-1,5)',
    );
    assert.equal(
      label('handicap', 'away', 1500),
      'Handicap Hafia FC (+1,5)',
    );
    assert.equal(
      label('drawNoBet', 'home'),
      'Victoire Horoya AC (nul remboursé)',
    );
    const basket = { homeTeam: 'Pistons', awayTeam: 'Hawks', sport: 'basketball' };
    assert.equal(label('totals', 'over', 219500, basket), 'Plus de 219,5 points');
    assert.equal(label('totals', 'under', 220000, basket), 'Moins de 220 points');
    assert.equal(label('handicap', 'home', -2500, basket), 'Handicap Pistons (-2,5)');
    assert.equal(
      label('matchResult', 'away', null, basket),
      'Victoire Hawks',
    );
    assert.equal(football.formatSignedLineMilli(2500), '+2,5');
    assert.equal(football.formatSignedLineMilli(-2500), '-2,5');

    const now = new Date();
    const fields = football.resolveMatchFields(basketPayload(), {
      now: now.getTime(),
    });
    const serialized = football.serializeFootballMatch({
      id: 'match_b',
      ...fields,
      status: 'open',
      bettingOpen: true,
      score: null,
      createdAt: now,
      updatedAt: now,
    });
    assert.equal(serialized.sport, 'basketball');
    assert.equal(serialized.markets.matchResult.enabled, true);
    assert.deepEqual(serialized.markets.matchResult.odds, {
      home: 1.9,
      draw: null,
      away: 1.9,
    });
    assert.equal(serialized.markets.doubleChance.enabled, false);
    assert.equal(serialized.markets.doubleChance.odds, null);
    assert.deepEqual(serialized.markets.handicap, {
      enabled: true,
      line: -2.5,
      odds: { home: 1.9, away: 1.9 },
    });
    assert.equal(serialized.markets.drawNoBet.enabled, false);
    assert.equal(serialized.markets.drawNoBet.odds, null);
    assert.equal(serialized.markets.totals.line, 219.5);

    const config = football.publicConfig();
    assert.deepEqual(config.markets, ['matchResult', 'doubleChance', 'totals']);
    assert.deepEqual(config.sports, ['football', 'basketball', 'american_football']);
    assert.deepEqual(config.marketsBySport.football, [
      'matchResult',
      'doubleChance',
      'totals',
      'handicap',
      'drawNoBet',
    ]);
    assert.deepEqual(config.marketsBySport.basketball, [
      'matchResult',
      'handicap',
      'totals',
    ]);
    assert.equal(config.maxPoints, 300);
  });

  test('logos d’équipe : URL http(s) validée, conservée ou effacée à la mise à jour', () => {
    const homeLogo = 'https://a.espncdn.com/i/teamlogos/soccer/500/358.png';
    const awayLogo = 'https://a.espncdn.com/i/teamlogos/soccer/500/379.png';
    assert.equal(football.normalizeTeamLogo(null), null);
    assert.equal(football.normalizeTeamLogo('   '), null);
    assert.equal(football.normalizeTeamLogo(`  ${homeLogo}  `), homeLogo);
    for (const bad of [
      'javascript:alert(1)',
      'data:image/png;base64,AAAA',
      'ftp://example.test/logo.png',
      'https://example.test/logo a.png',
      `https://example.test/${'a'.repeat(500)}`,
    ]) {
      expectCode(() => football.normalizeTeamLogo(bad), 'invalid_team_logo');
    }
    expectCode(() => football.normalizeTeamLogo(42), 'invalid_team_logo');

    const startsAt = new Date(Date.now() + 3_600_000).toISOString();
    const created = football.resolveMatchFields(
      footballWithNewMarkets({
        startsAt,
        homeTeamLogo: homeLogo,
        awayTeamLogo: awayLogo,
      }),
    );
    assert.equal(created.homeTeamLogo, homeLogo);
    assert.equal(created.awayTeamLogo, awayLogo);

    // Mise à jour sans champ logo : les logos existants sont conservés.
    const kept = football.resolveMatchFields(
      { homeTeam: 'Horoya AC' },
      { previous: created, now: Date.now() },
    );
    assert.equal(kept.homeTeamLogo, homeLogo);
    assert.equal(kept.awayTeamLogo, awayLogo);

    // Logo explicite remplacé ou effacé (null).
    const replaced = football.resolveMatchFields(
      { homeTeamLogo: 'https://a.espncdn.com/i/teamlogos/soccer/500/359.png' },
      { previous: kept, now: Date.now() },
    );
    assert.equal(
      replaced.homeTeamLogo,
      'https://a.espncdn.com/i/teamlogos/soccer/500/359.png',
    );
    const cleared = football.resolveMatchFields(
      { homeTeamLogo: null, awayTeamLogo: '' },
      { previous: replaced, now: Date.now() },
    );
    assert.equal(cleared.homeTeamLogo, null);
    assert.equal(cleared.awayTeamLogo, null);

    const serialized = football.serializeFootballMatch({
      ...created,
      id: 'match-logo',
      status: 'open',
      bettingOpen: true,
      score: null,
      live: null,
    });
    assert.equal(serialized.homeTeamLogo, homeLogo);
    assert.equal(serialized.awayTeamLogo, awayLogo);
  });
});

describe('multi-sports — stockage mémoire', () => {
  test('import : sport figé ; filtre de liste par sport', async () => {
    let now = 1_700_100_000_000;
    const store = new MemoryStore({ clock: () => now, seed: false });
    const created = await store.importFootballMatch({
      source: 'espn',
      externalId: 'nba-1',
      ...basketPayload({ startsAt: new Date(now + 60_000).toISOString() }),
    });
    assert.equal(created.created, true);
    assert.equal(created.match.sport, 'basketball');
    await assert.rejects(
      store.importFootballMatch({
        source: 'espn',
        externalId: 'nba-1',
        sport: 'football',
        startsAt: new Date(now + 60_000).toISOString(),
      }),
      (error) => error.code === 'invalid_sport',
    );
    const again = await store.importFootballMatch({
      source: 'espn',
      externalId: 'nba-1',
      startsAt: new Date(now + 60_000).toISOString(),
    });
    assert.equal(again.created, false);
    assert.equal(again.match.sport, 'basketball');

    await store.createFootballMatch(footballWithNewMarkets());
    const all = await store.listFootballMatches();
    assert.equal(all.length, 2);
    const onlyBasket = await store.listFootballMatches({ sport: 'basketball' });
    assert.equal(onlyBasket.length, 1);
    assert.equal(onlyBasket[0].sport, 'basketball');
    const onlyFootball = await store.listFootballMatches({ sport: 'football' });
    assert.equal(onlyFootball.length, 1);
    await assert.rejects(
      store.listFootballMatches({ sport: 'tennis' }),
      (error) => error.code === 'invalid_sport',
    );
  });

  test('règlement : push remboursé sur simple, jambe void neutralisée en combiné', async () => {
    let now = 1_700_200_000_000;
    const store = new MemoryStore({ clock: () => now, seed: false });
    const user = store._getOrCreateUser('+224624400001');
    store.wallets.set(user.id, 100000);
    const startsAt = new Date(now + 60_000).toISOString();

    const m1 = await store.createFootballMatch(
      footballWithNewMarkets({ startsAt }),
    );
    const m2 = await store.createFootballMatch(
      footballWithNewMarkets({
        startsAt,
        homeTeam: 'Askal FC',
        awayTeam: 'Hafia FC',
        handicapLine: 1.5,
        markets: {
          matchResult: true,
          doubleChance: false,
          totals: false,
          handicap: false,
          drawNoBet: false,
        },
        odds: { home: 2.1, draw: 3.2, away: 3.3 },
      }),
    );
    assert.equal(m2.markets.matchResult, true);

    const dnb = await store.placeFootballBet({
      userId: user.id,
      matchId: m1.id,
      market: 'drawNoBet',
      selection: 'home',
      amountGNF: 1000,
      idempotencyKey: 'mem-dnb',
    });
    assert.equal(dnb.bet.selectionLabel, 'Victoire Horoya AC (nul remboursé)');
    assert.equal(dnb.bet.lineMilli, null);

    const handicap = await store.placeFootballBet({
      userId: user.id,
      matchId: m1.id,
      market: 'handicap',
      selection: 'away',
      amountGNF: 1000,
      idempotencyKey: 'mem-handicap',
    });
    assert.equal(handicap.bet.selectionLabel, 'Handicap Hafia FC (+1,5)');
    assert.equal(handicap.bet.lineMilli, 1500);

    const combo = await store.placeFootballCombo({
      userId: user.id,
      amountGNF: 1000,
      idempotencyKey: 'mem-combo-void',
      selections: [
        { matchId: m1.id, market: 'drawNoBet', selection: 'home' },
        { matchId: m2.id, market: 'matchResult', selection: 'home' },
      ],
    });
    assert.equal(combo.bet.status, 'pending');
    // 1,55 × 2,10 = 3,255 → 3255 millièmes.
    assert.equal(combo.bet.oddsMilli, 3255);
    assert.equal(store.wallets.get(user.id), 97000);

    // 1-1 : DNB domicile remboursé, handicap extérieur (+1,5) gagnant,
    // jambe du combiné annulée (cote recalculée sur l'autre jambe).
    const settledM1 = await store.settleFootballMatch(m1.id, {
      homeGoals: 1,
      awayGoals: 1,
    });
    assert.equal(settledM1.wonBets, 1);
    assert.equal(settledM1.lostBets, 0);
    assert.equal(settledM1.refundedBets, 1);
    assert.equal(settledM1.refundedGNF, 1000);
    assert.equal(settledM1.voidedComboLegs, 1);
    // Gain handicap : 1000 × 1,75 = 1750 ; remboursement DNB : 1000.
    assert.equal(settledM1.totalPayoutGNF, 1750);
    assert.equal(store.wallets.get(user.id), 97000 + 1750 + 1000);

    const duplicated = await store.settleFootballMatch(m1.id, {
      homeGoals: 1,
      awayGoals: 1,
    });
    assert.equal(duplicated.duplicated, true);
    assert.equal(duplicated.refundedBets, 1);
    assert.equal(duplicated.refundedGNF, 1000);
    assert.equal(duplicated.voidedComboLegs, 1);
    assert.equal(store.wallets.get(user.id), 99750);

    const comboAfterM1 = store.footballComboBets.get(combo.bet.id);
    assert.equal(comboAfterM1.status, 'pending');
    assert.equal(comboAfterM1.oddsMilli, 2100);
    assert.equal(comboAfterM1.legs[0].status, 'void');
    assert.equal(comboAfterM1.legs[1].status, 'pending');

    const settledM2 = await store.settleFootballMatch(m2.id, {
      homeGoals: 2,
      awayGoals: 0,
    });
    assert.equal(settledM2.wonBets, 1);
    assert.equal(settledM2.totalPayoutGNF, 2100);
    assert.equal(store.wallets.get(user.id), 99750 + 2100);
    assert.equal(store.footballComboBets.get(combo.bet.id).status, 'won');

    const mine = await store.listFootballBetsByUser(user.id);
    const storedDnb = mine.find((entry) => entry.bet.id === dnb.bet.id);
    assert.equal(storedDnb.bet.status, 'refunded');
  });
});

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

async function fundedUser(base, phone, amount = 100000) {
  const requested = await call(base, 'POST', '/api/auth/request-code', {
    body: { phone },
  });
  assert.equal(requested.status, 200, JSON.stringify(requested.body));
  const verified = await call(base, 'POST', '/api/auth/verify-code', {
    body: { phone, code: requested.body.devCode },
  });
  assert.equal(verified.status, 200, JSON.stringify(verified.body));
  const user = verified.body;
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

async function wallet(base, user) {
  const response = await call(base, 'GET', `/api/wallet/${user.userId}`, {
    token: user.token,
  });
  assert.equal(response.status, 200, JSON.stringify(response.body));
  return response.body.balanceGNF;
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

function createPgMemPool() {
  const { newDb } = require('pg-mem');
  const db = newDb();
  const { Pool } = db.adapters.createPg();
  return new Pool();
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

    test('configuration : marchés par sport exposés, historique inchangé', async () => {
      const config = await call(base, 'GET', '/api/football/config');
      assert.equal(config.status, 200);
      assert.deepEqual(config.body.markets, [
        'matchResult',
        'doubleChance',
        'totals',
      ]);
      assert.deepEqual(config.body.sports, [
        'football',
        'basketball',
        'american_football',
      ]);
      assert.ok(config.body.marketsBySport.football.includes('handicap'));
      assert.ok(config.body.marketsBySport.football.includes('drawNoBet'));
      assert.ok(!config.body.marketsBySport.basketball.includes('drawNoBet'));
    });

    test('basketball : création, filtre par sport et refus du nul', async () => {
      const match = await createMatch(
        base,
        basketPayload({ startsAt: new Date(Date.now() + 7_200_000).toISOString() }),
      );
      assert.equal(match.sport, 'basketball');
      assert.equal(match.markets.matchResult.odds.draw, null);
      assert.equal(match.markets.handicap.line, -2.5);
      assert.equal(match.markets.totals.line, 219.5);

      const basketList = await call(
        base,
        'GET',
        '/api/football/matches?sport=basketball',
      );
      assert.equal(basketList.status, 200);
      assert.equal(basketList.body.matches.length, 1);
      assert.equal(basketList.body.matches[0].id, match.id);
      const footballList = await call(
        base,
        'GET',
        '/api/football/matches?sport=football',
      );
      assert.equal(footballList.status, 200);
      assert.equal(footballList.body.matches.length, 0);
      const badSport = await call(
        base,
        'GET',
        '/api/football/matches?sport=tennis',
      );
      assert.equal(badSport.status, 400);
      assert.equal(badSport.body.code, 'invalid_sport');

      const user = await fundedUser(base, '624400002');
      const drawBet = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'draw',
          amountGNF: 1000,
        },
        'api-basket-draw',
      );
      assert.equal(drawBet.status, 400);
      assert.equal(drawBet.body.code, 'invalid_selection');
    });

    test('football : remis à zéro remboursé sur match nul, combiné à jambe annulée', async () => {
      const startsAt = new Date(Date.now() + 7_200_000).toISOString();
      const m1 = await createMatch(base, footballWithNewMarkets({ startsAt }));
      const m2 = await createMatch(
        base,
        footballWithNewMarkets({
          startsAt,
          homeTeam: 'Askal FC',
          awayTeam: 'Hafia FC',
          markets: {
            matchResult: true,
            doubleChance: false,
            totals: false,
            handicap: false,
            drawNoBet: false,
          },
          odds: { home: 2.1, draw: 3.2, away: 3.3 },
        }),
      );
      assert.equal(m1.markets.handicap.line, -1.5);
      assert.deepEqual(m1.markets.drawNoBet, {
        enabled: true,
        odds: { home: 1.55, away: 2.45 },
      });

      const alice = await fundedUser(base, '624400003');
      const dnb = await placeBet(
        base,
        alice,
        {
          matchId: m1.id,
          market: 'drawNoBet',
          selection: 'home',
          amountGNF: 1000,
        },
        'api-dnb',
      );
      assert.equal(dnb.status, 200, JSON.stringify(dnb.body));
      assert.equal(dnb.body.bet.odds, 1.55);
      assert.equal(dnb.body.bet.line, null);

      const combo = await call(base, 'POST', '/api/football/combos', {
        token: alice.token,
        headers: { 'idempotency-key': 'api-combo-void' },
        body: {
          amountGNF: 1000,
          selections: [
            { matchId: m1.id, market: 'drawNoBet', selection: 'home' },
            { matchId: m2.id, market: 'matchResult', selection: 'home' },
          ],
        },
      });
      assert.equal(combo.status, 200, JSON.stringify(combo.body));
      assert.equal(combo.body.bet.odds, 3.255);
      assert.equal(await wallet(base, alice), 98000);

      const settleM1 = await call(
        base,
        'POST',
        `/api/admin/football/matches/${m1.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 1, awayGoals: 1 } },
      );
      assert.equal(settleM1.status, 200, JSON.stringify(settleM1.body));
      assert.equal(settleM1.body.wonBets, 0);
      assert.equal(settleM1.body.lostBets, 0);
      assert.equal(settleM1.body.refundedBets, 1);
      assert.equal(settleM1.body.refundedGNF, 1000);
      assert.equal(settleM1.body.voidedComboLegs, 1);
      assert.equal(settleM1.body.totalPaidGNF, 0);
      assert.equal(await wallet(base, alice), 99000);

      const settleM1Again = await call(
        base,
        'POST',
        `/api/admin/football/matches/${m1.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 1, awayGoals: 1 } },
      );
      assert.equal(settleM1Again.status, 200);
      assert.equal(settleM1Again.body.duplicated, true);
      assert.equal(settleM1Again.body.refundedBets, 1);
      assert.equal(settleM1Again.body.voidedComboLegs, 1);
      assert.equal(await wallet(base, alice), 99000);

      const minePending = await call(base, 'GET', '/api/football/bets/mine', {
        token: alice.token,
      });
      assert.equal(minePending.status, 200);
      const comboPending = minePending.body.bets.find(
        (bet) => bet.type === 'combo',
      );
      assert.equal(comboPending.status, 'pending');
      assert.equal(comboPending.odds, 2.1);
      assert.equal(comboPending.legs[0].status, 'void');
      assert.equal(comboPending.legs[1].status, 'pending');
      const singleDnb = minePending.body.bets.find(
        (bet) => bet.type === 'single',
      );
      assert.equal(singleDnb.status, 'refunded');
      assert.equal(singleDnb.payoutGNF, 1000);
      assert.equal(singleDnb.netGNF, 0);

      const settleM2 = await call(
        base,
        'POST',
        `/api/admin/football/matches/${m2.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 2, awayGoals: 0 } },
      );
      assert.equal(settleM2.status, 200, JSON.stringify(settleM2.body));
      assert.equal(settleM2.body.wonBets, 1);
      assert.equal(settleM2.body.totalPaidGNF, 2100);
      assert.equal(await wallet(base, alice), 99000 + 2100);
    });

    test('basketball : ligne entière = push remboursé, gain et perte sur le même match', async () => {
      const match = await createMatch(
        base,
        basketPayload({
          startsAt: new Date(Date.now() + 7_200_000).toISOString(),
          homeTeam: 'Lakers',
          awayTeam: 'Celtics',
          totalsLine: 220,
          handicapLine: -5,
        }),
      );
      const bob = await fundedUser(base, '624400004');
      const over = await placeBet(
        base,
        bob,
        { matchId: match.id, market: 'totals', selection: 'over', amountGNF: 1000 },
        'api-basket-over',
      );
      assert.equal(over.status, 200, JSON.stringify(over.body));
      assert.equal(over.body.bet.selectionLabel, 'Plus de 220 points');
      const under = await placeBet(
        base,
        bob,
        { matchId: match.id, market: 'totals', selection: 'under', amountGNF: 1000 },
        'api-basket-under',
      );
      assert.equal(under.status, 200, JSON.stringify(under.body));
      const spread = await placeBet(
        base,
        bob,
        { matchId: match.id, market: 'handicap', selection: 'home', amountGNF: 1000 },
        'api-basket-spread',
      );
      assert.equal(spread.status, 200, JSON.stringify(spread.body));
      assert.equal(spread.body.bet.line, -5);
      assert.equal(spread.body.bet.selectionLabel, 'Handicap Lakers (-5)');
      assert.equal(await wallet(base, bob), 97000);

      // 105-100 : 205 points (le « plus » perd, le « moins » gagne) et
      // écart de 5 (handicap -5 domicile tombe pile : remboursé).
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 105, awayGoals: 100 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      assert.equal(settled.body.wonBets, 1);
      assert.equal(settled.body.lostBets, 1);
      assert.equal(settled.body.refundedBets, 1);
      assert.equal(settled.body.refundedGNF, 1000);
      assert.equal(settled.body.totalPaidGNF, 1900);
      assert.equal(await wallet(base, bob), 97000 + 1900 + 1000);
      assert.equal(settled.body.match.sport, 'basketball');
      assert.deepEqual(settled.body.match.score, {
        homeGoals: 105,
        awayGoals: 100,
      });
    });

    test('logos d’équipe : import IA, liste publique et fiche de pari', async () => {
      const homeLogo = 'https://a.espncdn.com/i/teamlogos/soccer/500/358.png';
      const awayLogo = 'https://a.espncdn.com/i/teamlogos/soccer/500/379.png';
      const startsAt = new Date(Date.now() + 7_200_000).toISOString();
      const payload = {
        source: 'espn',
        externalId: 'logo-evt-1',
        sport: 'football',
        homeTeam: 'Bolton Wanderers',
        awayTeam: 'Burnley',
        homeTeamLogo: homeLogo,
        awayTeamLogo: awayLogo,
        competition: 'Championship',
        startsAt,
        markets: {
          matchResult: true,
          doubleChance: false,
          totals: false,
          handicap: false,
          drawNoBet: false,
        },
        odds: { home: 2.2, draw: 3.2, away: 3.4 },
      };
      const imported = await call(
        base,
        'POST',
        '/api/admin/football/matches/import',
        { admin: ADMIN, body: payload },
      );
      assert.equal(imported.status, 201, JSON.stringify(imported.body));
      const match = imported.body.match;
      assert.equal(match.homeTeamLogo, homeLogo);
      assert.equal(match.awayTeamLogo, awayLogo);
      assert.equal(match.competition, 'Championship');
      assert.equal(match.aiManaged, true);

      const list = await call(base, 'GET', '/api/football/matches');
      assert.equal(list.status, 200);
      const listed = list.body.matches.find((item) => item.id === match.id);
      assert.ok(listed);
      assert.equal(listed.homeTeamLogo, homeLogo);
      assert.equal(listed.awayTeamLogo, awayLogo);

      const user = await fundedUser(base, '624400009');
      const bet = await placeBet(
        base,
        user,
        {
          matchId: match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
        'logo-bet',
      );
      assert.equal(bet.status, 200, JSON.stringify(bet.body));
      assert.equal(bet.body.match.homeTeamLogo, homeLogo);
      assert.equal(bet.body.match.awayTeamLogo, awayLogo);
      const mine = await call(base, 'GET', '/api/football/bets/mine', {
        token: user.token,
      });
      assert.equal(mine.status, 200, JSON.stringify(mine.body));
      const listedBet = mine.body.bets.find((item) => item.id === bet.body.bet.id);
      assert.ok(listedBet);
      assert.equal(listedBet.match.homeTeamLogo, homeLogo);
      assert.equal(listedBet.match.awayTeamLogo, awayLogo);

      // Réimport avec logos effacés (null) : les champs sont vidés.
      const cleared = await call(
        base,
        'POST',
        '/api/admin/football/matches/import',
        {
          admin: ADMIN,
          body: {
            ...payload,
            homeTeamLogo: null,
            awayTeamLogo: null,
            markets: {
              matchResult: true,
              doubleChance: true,
              totals: false,
              handicap: false,
              drawNoBet: false,
            },
            odds: {
              home: 2.2,
              draw: 3.2,
              away: 3.4,
              homeOrDraw: 1.3,
              homeOrAway: 1.35,
              drawOrAway: 1.65,
            },
          },
        },
      );
      assert.equal(cleared.status, 200, JSON.stringify(cleared.body));
      assert.equal(cleared.body.match.homeTeamLogo, null);
      assert.equal(cleared.body.match.awayTeamLogo, null);

      const bad = await call(base, 'POST', '/api/admin/football/matches/import', {
        admin: ADMIN,
        body: {
          ...payload,
          externalId: 'logo-evt-bad',
          homeTeamLogo: 'javascript:alert(1)',
        },
      });
      assert.equal(bad.status, 400);
      assert.equal(bad.body.code, 'invalid_team_logo');
    });
  });
}

suite('multi-sports — stockage en mémoire');
suite('multi-sports — stockage PostgreSQL (pg-mem)', {
  pool: createPgMemPool(),
});
