'use strict';

// Tests du Lot 2 : jackpot progressif, Loto / Tombola biquotidien et Ligue
// virtuelle WinnerLife. Trois niveaux :
//   1. règles pures des modules (tirages, cotes, règlements) ;
//   2. moteurs sur MemoryStore ;
//   3. parcours HTTP complets sur stockage mémoire puis PostgreSQL (pg-mem),
//      avec horloges simulées et décision de jackpot injectée.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');
const { MemoryStore } = require('../src/store');
const jackpot = require('../src/jackpot');
const loto = require('../src/loto');
const virtualLeague = require('../src/virtual_league');

const ADMIN = 'jeton-admin-lot2';

function makeRng(seed) {
  let state = seed >>> 0;
  return (max) => {
    state = (state * 1664525 + 1013904223) >>> 0;
    return state % Math.max(1, max);
  };
}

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

// ---------------------------------------------------------------------------
// 1. Règles pures
// ---------------------------------------------------------------------------

describe('Lot 2 — règles pures', () => {
  test('jackpot : contribution 4 %, seed, hasard injectable', () => {
    assert.equal(jackpot.contributionFor(1000), 40);
    assert.equal(jackpot.contributionFor(100), 4);
    assert.equal(jackpot.contributionFor(250), 10);
    assert.equal(jackpot.contributionFor(0), 0);
    assert.equal(jackpot.contributionFor(-50), 0);
    assert.equal(jackpot.SEED_GNF, 10000);

    // Hors production, aucun gain aléatoire par défaut.
    assert.equal(jackpot.winChanceOneIn({}), 0);
    assert.equal(jackpot.winChanceOneIn({ NODE_ENV: 'development' }), 0);
    // En production : 1 sur 2000, réglable par variable d'environnement.
    assert.equal(jackpot.winChanceOneIn({ NODE_ENV: 'production' }), 2000);
    assert.equal(
      jackpot.winChanceOneIn({ NODE_ENV: 'production', JACKPOT_WIN_CHANCE_ONE_IN: '500' }),
      500,
    );
    assert.equal(
      jackpot.winChanceOneIn({ NODE_ENV: 'production', JACKPOT_WIN_CHANCE_ONE_IN: '0' }),
      0,
    );
    assert.equal(
      jackpot.winChanceOneIn({ NODE_ENV: 'production', JACKPOT_WIN_CHANCE_ONE_IN: 'abc' }),
      0,
    );

    // rollWin : gagne seulement quand le tirage vaut 0.
    assert.equal(jackpot.rollWin({ denominator: 2000, randomInt: () => 0 }), true);
    assert.equal(jackpot.rollWin({ denominator: 2000, randomInt: () => 1 }), false);
    assert.equal(jackpot.rollWin({ denominator: 0, randomInt: () => 0 }), false);

    const config = jackpot.publicConfig({});
    assert.equal(config.contributionPercent, 4);
    assert.equal(config.seedGNF, 10000);
    assert.equal(config.chanceOneIn, null);
    assert.ok(config.eligibleGames.includes('virtual'));
    assert.ok(!config.eligibleGames.includes('loto'));
    const prodConfig = jackpot.publicConfig({ NODE_ENV: 'production' });
    assert.equal(prodConfig.chanceOneIn, 2000);
  });

  test('loto : créneaux 12:00 / 20:00 UTC et identifiants', () => {
    const morning = loto.nextDrawSlot(Date.UTC(2026, 0, 15, 11, 59, 59));
    assert.equal(morning.id, 'loto_20260115_1200');
    assert.equal(morning.scheduledAt.getTime(), Date.UTC(2026, 0, 15, 12, 0, 0));

    const noon = loto.nextDrawSlot(Date.UTC(2026, 0, 15, 12, 0, 0));
    assert.equal(noon.id, 'loto_20260115_2000');
    assert.equal(noon.scheduledAt.getTime(), Date.UTC(2026, 0, 15, 20, 0, 0));

    const evening = loto.nextDrawSlot(Date.UTC(2026, 0, 15, 20, 0, 1));
    assert.equal(evening.id, 'loto_20260116_1200');
    assert.equal(evening.scheduledAt.getTime(), Date.UTC(2026, 0, 16, 12, 0, 0));
  });

  test('loto : graine vérifiable et numéros déterministes', () => {
    const seed = 'ab'.repeat(32);
    const other = 'cd'.repeat(32);
    const hash = loto.hashSeed(seed);
    assert.match(hash, /^[0-9a-f]{64}$/);
    assert.equal(hash, require('node:crypto').createHash('sha256').update(seed).digest('hex'));

    const numbers = loto.numbersFromSeed(seed);
    assert.equal(numbers.length, 5);
    assert.equal(new Set(numbers).size, 5);
    for (const value of numbers) {
      assert.ok(Number.isInteger(value) && value >= 1 && value <= 36);
    }
    assert.deepEqual(numbers, [...numbers].sort((a, b) => a - b));
    assert.deepEqual(loto.numbersFromSeed(seed), numbers);
    assert.notDeepEqual(loto.numbersFromSeed(other), numbers);

    // La vérification recoupe l'empreinte ET les numéros.
    assert.equal(
      loto.verifyDraw({ seed, seedHash: hash, numbers }),
      true,
    );
    assert.equal(
      loto.verifyDraw({ seed, seedHash: loto.hashSeed(other), numbers }),
      false,
    );
    assert.equal(
      loto.verifyDraw({ seed, seedHash: hash, numbers: [...numbers].reverse() }),
      false,
    );
    assert.equal(
      loto.verifyDraw({ seed, seedHash: hash, numbers: [numbers[0], 36, 35, 34, 33] }),
      false,
    );
    assert.equal(loto.verifyDraw({ seed: 'xyz', seedHash: hash, numbers }), false);
    assert.equal(loto.generateSeed((size) => Buffer.alloc(size, 0x2a)), '2a'.repeat(32));
  });

  test('loto : validation des tickets', () => {
    assert.deepEqual(loto.normalizeTicketNumbers([5, 1, 3, 2, 4]), [1, 2, 3, 4, 5]);
    assert.deepEqual(loto.normalizeTicketNumbers([1, 12, 23, 34, 36]), [1, 12, 23, 34, 36]);
    for (const bad of [
      null,
      [1, 2, 3, 4],
      [1, 2, 3, 4, 5, 6],
      [1, 1, 2, 3, 4],
      [0, 2, 3, 4, 5],
      [1, 2, 3, 4, 37],
      [1, 2, 3, 4, 5.5],
      [1, 2, 3, 4, 'x'],
    ]) {
      assert.throws(
        () => loto.normalizeTicketNumbers(bad),
        (error) => error.code === 'invalid_numbers',
        JSON.stringify(bad),
      );
    }
    assert.equal(loto.normalizeTicketStake(100), 100);
    assert.equal(loto.normalizeTicketStake(500), 500);
    for (const bad of [99, 501, 100.5, 'abc', null]) {
      assert.throws(
        () => loto.normalizeTicketStake(bad),
        (error) => error.code === 'invalid_stake',
        String(bad),
      );
    }
  });

  test('loto : règlement parmutuel, cagnotte 50 % et reports', () => {
    // 400 GNF de ventes → 200 GNF de cagnotte ; deux gagnants 5/5 se
    // partagent 60 %, un gagnant 4/5 prend 25 %, personne à 3/5.
    const result = loto.computeLotoSettlement({
      carryInGNF: 0,
      drawNumbers: [1, 2, 3, 4, 5],
      tickets: [
        { id: 'a1', numbers: [1, 2, 3, 4, 5], stakeGNF: 100 },
        { id: 'a2', numbers: [1, 2, 3, 4, 5], stakeGNF: 100 },
        { id: 'b', numbers: [1, 2, 3, 4, 6], stakeGNF: 100 },
        { id: 'c', numbers: [10, 11, 12, 13, 14], stakeGNF: 100 },
      ],
    });
    assert.equal(result.salesGNF, 400);
    assert.equal(result.prizePoolGNF, 200);
    assert.equal(result.paidGNF, 170);
    assert.equal(result.carryOutGNF, 30);
    assert.deepEqual(result.tiers, [
      { matches: 5, winners: 2, prizePerTicketGNF: 60, totalGNF: 120 },
      { matches: 4, winners: 1, prizePerTicketGNF: 50, totalGNF: 50 },
      { matches: 3, winners: 0, prizePerTicketGNF: 0, totalGNF: 0 },
    ]);
    assert.deepEqual(result.tickets, [
      { id: 'a1', matches: 5, prizeGNF: 60, won: true },
      { id: 'a2', matches: 5, prizeGNF: 60, won: true },
      { id: 'b', matches: 4, prizeGNF: 50, won: true },
      { id: 'c', matches: 0, prizeGNF: 0, won: false },
    ]);

    // Report entrant ajouté à la cagnotte, arrondis et part non réclamée
    // restent dans le report sortant.
    const withCarry = loto.computeLotoSettlement({
      carryInGNF: 50,
      drawNumbers: [1, 2, 3, 4, 5],
      tickets: [
        { id: 'bob', numbers: [1, 2, 3, 4, 5], stakeGNF: 300 },
        { id: 'carol', numbers: [1, 2, 3, 4, 6], stakeGNF: 100 },
        { id: 'loser', numbers: [10, 11, 12, 13, 14], stakeGNF: 100 },
      ],
    });
    assert.equal(withCarry.salesGNF, 500);
    assert.equal(withCarry.prizePoolGNF, 300); // 50 + 50 % de 500
    assert.equal(withCarry.paidGNF, 255); // 180 + 75
    assert.equal(withCarry.carryOutGNF, 45); // 45 de palier 3/5 non réclamé
    assert.deepEqual(withCarry.tiers[0], {
      matches: 5,
      winners: 1,
      prizePerTicketGNF: 180,
      totalGNF: 180,
    });
    assert.deepEqual(withCarry.tiers[1], {
      matches: 4,
      winners: 1,
      prizePerTicketGNF: 75,
      totalGNF: 75,
    });

    // Aucun gagnant : toute la cagnotte est reportée.
    const noWinner = loto.computeLotoSettlement({
      carryInGNF: 30,
      drawNumbers: [1, 2, 3, 4, 5],
      tickets: [{ id: 'x', numbers: [10, 11, 12, 13, 14], stakeGNF: 100 }],
    });
    assert.equal(noWinner.prizePoolGNF, 80);
    assert.equal(noWinner.paidGNF, 0);
    assert.equal(noWinner.carryOutGNF, 80);
    assert.equal(
      loto.computeLotoSettlement({ carryInGNF: 0, drawNumbers: [1, 2, 3, 4, 5], tickets: [] })
        .prizePoolGNF,
      0,
    );
  });

  test('loto : moteur — engagement, tirage échu, pas de double règlement', async () => {
    const clock = { now: Date.UTC(2026, 0, 15, 10, 0, 0) };
    const store = new MemoryStore({ seed: false, clock: () => clock.now });
    const engine = new loto.LotoEngine({
      now: () => clock.now,
      randomBytes: (size) => Buffer.alloc(size, 0x11),
    });

    const created = await engine.ensureUpcoming(store);
    assert.equal(created.id, 'loto_20260115_1200');
    assert.equal(created.seed, '11'.repeat(32));
    assert.equal(created.seedHash, loto.hashSeed(created.seed));
    assert.equal(created.carryInGNF, 0);

    // Un second appel ne recrée rien (idempotent).
    const again = await engine.ensureUpcoming(store);
    assert.equal(again.id, created.id);
    assert.equal(again.seed, created.seed);
    assert.equal(store.lotoDraws.size, 1);

    // Avant l'heure, rien n'est échu.
    assert.deepEqual(await engine.processDue(store), []);
    assert.equal((await store.getLotoDraw(created.id)).status, 'open');

    clock.now = Date.UTC(2026, 0, 15, 12, 0, 0);
    const settled = await engine.processDue(store);
    assert.equal(settled.length, 1);
    assert.equal(settled[0].draw.status, 'drawn');
    assert.equal(settled[0].draw.seed, created.seed);
    assert.deepEqual(settled[0].draw.numbers, loto.numbersFromSeed(created.seed));
    assert.equal(settled[0].carryOutGNF, 0);
    assert.deepEqual(await engine.processDue(store), []);

    // Le tirage suivant reprend le report.
    const next = await engine.ensureUpcoming(store);
    assert.equal(next.id, 'loto_20260115_2000');
    assert.equal(next.carryInGNF, 0);
  });

  test('ligue virtuelle : appariements, cotes et simulation', () => {
    const pairings = virtualLeague.pairingsForRound(1);
    assert.equal(pairings.length, 4);
    const names = new Set();
    for (const pair of pairings) {
      assert.ok(pair.homeTeam);
      assert.ok(pair.awayTeam);
      assert.notEqual(pair.homeTeam, pair.awayTeam);
      names.add(pair.homeTeam);
      names.add(pair.awayTeam);
    }
    assert.equal(names.size, 8);
    assert.deepEqual(
      [...names].sort(),
      virtualLeague.TEAMS.map((team) => team.name).sort(),
    );
    assert.notDeepEqual(virtualLeague.pairingsForRound(1), virtualLeague.pairingsForRound(2));

    for (const pair of pairings) {
      const odds = virtualLeague.oddsForMatch(pair.homeTeam, pair.awayTeam);
      for (const value of [odds.home, odds.draw, odds.away]) {
        assert.ok(Number.isInteger(value));
        assert.ok(value >= 1100 && value <= 9500);
      }
      // Le favori (Conakry FC) est mieux coté que le dernier.
      if (pair.homeTeam === 'Conakry FC') {
        assert.ok(odds.home < odds.away);
      }
    }

    const round = virtualLeague.createRound({
      number: 1,
      createdAtMs: 1000,
      bettingMs: 120000,
      liveMs: 60000,
      drawInt: makeRng(42),
    });
    assert.equal(round.matches.length, 4);
    assert.equal(round.id, 'vround_1000_1');
    assert.equal(round.startsAt, 121000);
    assert.equal(round.endsAt, 181000);
    for (const match of round.matches) {
      assert.match(match.id, /^vm_1_[1-4]$/);
      assert.ok(match.homeGoals >= 0 && match.awayGoals >= 0);
      assert.equal(match.events.length, match.homeGoals + match.awayGoals);
      for (const event of match.events) {
        assert.ok(Number.isInteger(event.minute) && event.minute >= 1 && event.minute <= 90);
        assert.ok(event.side === 'home' || event.side === 'away');
      }
    }

    // Même graine pseudo-aléatoire → même scénario.
    const same = virtualLeague.createRound({
      number: 1,
      createdAtMs: 1000,
      bettingMs: 120000,
      liveMs: 60000,
      drawInt: makeRng(42),
    });
    assert.deepEqual(same, round);
  });

  test('ligue virtuelle : phases, révélation progressive et classement', () => {
    const round = {
      id: 'r1',
      number: 3,
      status: 'open',
      createdAt: new Date(1000),
      startsAt: new Date(121000),
      endsAt: new Date(181000),
      matches: [
        {
          id: 'm1',
          position: 0,
          homeTeam: 'Conakry FC',
          awayTeam: 'Labé United',
          homeOddsMilli: 1800,
          drawOddsMilli: 3200,
          awayOddsMilli: 4200,
          status: 'scheduled',
          homeGoals: 2,
          awayGoals: 1,
          events: [
            { minute: 10, side: 'home' },
            { minute: 50, side: 'away' },
            { minute: 85, side: 'home' },
          ],
        },
      ],
    };

    // Avant le coup d'envoi : aucun but, aucun événement, aucun score final.
    const open = virtualLeague.serializeRound(round, 1000);
    assert.equal(open.phase, 'open');
    assert.equal(open.minute, 0);
    assert.equal(open.matches[0].homeScore, 0);
    assert.equal(open.matches[0].awayScore, 0);
    assert.deepEqual(open.matches[0].events, []);
    assert.equal(open.matches[0].finalHomeGoals, null);
    assert.equal(open.matches[0].finalAwayGoals, null);

    // À la 45e minute simulée (moitié du temps live) : seul le but de la 10e
    // minute est visible.
    const live = virtualLeague.serializeRound(round, 121000 + 30000);
    assert.equal(live.phase, 'live');
    assert.equal(live.minute, 45);
    assert.deepEqual(live.matches[0].events, [{ minute: 10, side: 'home' }]);
    assert.equal(live.matches[0].homeScore, 1);
    assert.equal(live.matches[0].awayScore, 0);
    assert.equal(live.matches[0].finalHomeGoals, null);

    // À la 83e minute : deux buts visibles, le troisième (85e) reste caché.
    const late = virtualLeague.serializeRound(round, 121000 + 55000);
    assert.equal(late.minute, 83);
    assert.deepEqual(late.matches[0].events, [
      { minute: 10, side: 'home' },
      { minute: 50, side: 'away' },
    ]);
    assert.equal(late.matches[0].homeScore, 1);
    assert.equal(late.matches[0].awayScore, 1);

    // À la fin : tous les événements et le score final.
    const finished = virtualLeague.serializeRound(
      { ...round, status: 'finished' },
      181000,
    );
    assert.equal(finished.phase, 'finished');
    assert.equal(finished.minute, 90);
    assert.equal(finished.matches[0].events.length, 3);
    assert.equal(finished.matches[0].homeScore, 2);
    assert.equal(finished.matches[0].awayScore, 1);
    assert.equal(finished.matches[0].finalHomeGoals, 2);
    assert.equal(finished.matches[0].finalAwayGoals, 1);
    assert.equal(finished.matches[0].status, 'finished');

    // Résultats et classement.
    assert.equal(virtualLeague.outcomeOf({ homeGoals: 2, awayGoals: 1 }), 'home');
    assert.equal(virtualLeague.outcomeOf({ homeGoals: 1, awayGoals: 1 }), 'draw');
    assert.equal(virtualLeague.outcomeOf({ homeGoals: 0, awayGoals: 2 }), 'away');
    const table = virtualLeague.computeStandings([
      {
        homeTeam: 'Conakry FC',
        awayTeam: 'Labé United',
        homeGoals: 2,
        awayGoals: 1,
      },
      {
        homeTeam: 'Kankan SC',
        awayTeam: 'Kindia Athletic',
        homeGoals: 1,
        awayGoals: 1,
      },
    ]);
    assert.equal(table.length, 8);
    const byTeam = new Map(table.map((row) => [row.team, row]));
    assert.equal(byTeam.get('Conakry FC').points, 3);
    assert.equal(byTeam.get('Conakry FC').won, 1);
    assert.equal(byTeam.get('Conakry FC').goalDifference, 1);
    assert.equal(byTeam.get('Labé United').points, 0);
    assert.equal(byTeam.get('Labé United').lost, 1);
    assert.equal(byTeam.get('Kankan SC').points, 1);
    assert.equal(byTeam.get('Kindia Athletic').points, 1);
    assert.equal(byTeam.get('Boké Rangers').played, 0);
    // Tri : points puis différence de buts puis buts marqués.
    assert.equal(table[0].team, 'Conakry FC');

    const config = virtualLeague.publicConfig({ bettingMs: 120000, liveMs: 60000 });
    assert.equal(config.bettingSeconds, 120);
    assert.equal(config.liveSeconds, 60);
    assert.equal(config.roundSeconds, 180);
    assert.equal(config.teams.length, 8);
  });
});

// ---------------------------------------------------------------------------
// 2. Parcours HTTP (mémoire puis PostgreSQL pg-mem)
// ---------------------------------------------------------------------------

for (const kind of ['memory', 'postgres']) {
  describe(`Lot 2 — API (${kind})`, () => {
    let built;
    let base;
    let phoneSeq = 0;
    let seedCall = 0;
    let jackpotWin = false;
    let jackpotInfo = null;

    const VSTART = Date.UTC(2026, 2, 10, 9, 0, 0);
    const LSTART = Date.UTC(2026, 2, 10, 10, 0, 0);
    const ASTART = Date.UTC(2026, 2, 10, 9, 30, 0);
    const vClock = { now: VSTART };
    const lClock = { now: LSTART };
    const aClock = { now: ASTART };

    async function registerUser(phone) {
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

    async function newUser(amount = 50000) {
      phoneSeq += 1;
      const phone = `62490${String(phoneSeq).padStart(4, '0')}`;
      const user = await registerUser(phone);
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
      return { ...user, phone };
    }

    async function balanceOf(user) {
      const me = await call(base, 'GET', '/api/me', { token: user.token });
      assert.equal(me.status, 200, JSON.stringify(me.body));
      return me.body.balanceGNF;
    }

    async function jackpotPool() {
      const state = await call(base, 'GET', '/api/casino/jackpot');
      assert.equal(state.status, 200, JSON.stringify(state.body));
      return state.body.poolGNF;
    }

    before(async () => {
      seedCall = 0;
      const options = {
        pool: kind === 'postgres' ? createPgMemPool() : null,
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
        jackpotRoll: (info) => {
          jackpotInfo = info;
          return jackpotWin;
        },
        virtual: {
          now: () => vClock.now,
          bettingMs: 120000,
          liveMs: 60000,
          drawInt: makeRng(20260310),
        },
        loto: {
          now: () => lClock.now,
          randomBytes: (size) => Buffer.alloc(size, 0x30 + seedCall++),
        },
        aviator: {
          now: () => aClock.now,
          waitingMs: 600000,
          crashedMs: 1000,
          growthPerSecond: 1,
          crashCents: 500,
        },
      };
      built = await buildServer(options);
      base = await listen(built.server);
    });

    after(async () => stop(built));

    test('configuration, état public et accès pendant la maintenance', async () => {
      const config = await call(base, 'GET', '/api/casino/config');
      assert.equal(config.status, 200, JSON.stringify(config.body));
      assert.equal(config.body.jackpot.contributionPercent, 4);
      assert.equal(config.body.jackpot.seedGNF, 10000);
      assert.ok(config.body.jackpot.eligibleGames.includes('virtual'));
      assert.ok(!config.body.jackpot.eligibleGames.includes('loto'));
      assert.equal(config.body.virtual.bettingSeconds, 120);
      assert.equal(config.body.virtual.liveSeconds, 60);
      assert.equal(config.body.virtual.roundSeconds, 180);
      assert.equal(config.body.virtual.teams.length, 8);
      assert.equal(config.body.virtual.minBetGNF, 100);
      assert.equal(config.body.virtual.maxBetGNF, 500000);
      assert.deepEqual(config.body.loto.drawHoursUtc, [12, 20]);
      assert.equal(config.body.loto.pickCount, 5);
      assert.equal(config.body.loto.numbersMin, 1);
      assert.equal(config.body.loto.numbersMax, 36);
      assert.equal(config.body.loto.minTicketGNF, 100);
      assert.equal(config.body.loto.maxTicketGNF, 500);
      assert.equal(config.body.loto.prizePoolPercent, 50);
      assert.deepEqual(
        config.body.loto.tiers.map((tier) => tier.matches),
        [5, 4, 3],
      );

      const jackpotState = await call(base, 'GET', '/api/casino/jackpot');
      assert.equal(jackpotState.status, 200);
      assert.equal(jackpotState.body.success, true);
      assert.equal(jackpotState.body.poolGNF, 10000);
      assert.equal(jackpotState.body.seedGNF, 10000);
      assert.equal(jackpotState.body.contributionPercent, 4);
      assert.deepEqual(jackpotState.body.winners, []);

      const lotoState = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(lotoState.status, 200, JSON.stringify(lotoState.body));
      assert.equal(lotoState.body.upcoming.id, 'loto_20260310_1200');
      assert.equal(lotoState.body.upcoming.status, 'open');
      assert.equal(lotoState.body.upcoming.scheduledAt, '2026-03-10T12:00:00.000Z');
      assert.match(lotoState.body.upcoming.seedHash, /^[0-9a-f]{64}$/);
      assert.equal(lotoState.body.upcoming.seed, null);
      assert.equal(lotoState.body.upcoming.numbers, null);
      assert.equal(lotoState.body.upcoming.carryInGNF, 0);
      assert.equal(lotoState.body.upcoming.salesGNF, 0);
      assert.equal(lotoState.body.upcoming.prizePoolGNF, 0);
      assert.equal(lotoState.body.upcoming.ticketsCount, 0);
      assert.deepEqual(lotoState.body.recent, []);

      // Routes de jeu protégées par session.
      assert.equal((await call(base, 'GET', '/api/casino/virtual/state')).status, 401);
      assert.equal(
        (await call(base, 'POST', '/api/casino/virtual/bet', { body: {} })).status,
        401,
      );
      assert.equal((await call(base, 'GET', '/api/casino/loto/tickets/mine')).status, 401);

      // Les états publics restent consultables pendant la maintenance.
      const maintenance = await call(base, 'PUT', '/api/admin/settings', {
        admin: ADMIN,
        body: { maintenanceEnabled: true },
      });
      assert.equal(maintenance.status, 200, JSON.stringify(maintenance.body));
      try {
        assert.equal((await call(base, 'GET', '/api/casino/jackpot')).status, 200);
        assert.equal((await call(base, 'GET', '/api/casino/loto/state')).status, 200);
        assert.equal((await call(base, 'GET', '/api/casino/config')).status, 200);
        assert.equal((await call(base, 'GET', '/api/casino/virtual/state')).status, 503);
      } finally {
        const lifted = await call(base, 'PUT', '/api/admin/settings', {
          admin: ADMIN,
          body: { maintenanceEnabled: false },
        });
        assert.equal(lifted.status, 200, JSON.stringify(lifted.body));
      }
    });

    test('loto : achat, report, tirage vérifiable et double tirage', async () => {
      const alice = await newUser(50000);
      const bob = await newUser(50000);
      const carol = await newUser(50000);
      const dave = await newUser(50000);

      const state = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(state.status, 200);
      const drawId = state.body.upcoming.id;
      assert.equal(drawId, 'loto_20260310_1200');
      const storedDraw = await built.store.getLotoDraw(drawId);
      assert.deepEqual(storedDraw.seedHash, state.body.upcoming.seedHash);
      const seed = storedDraw.seed;
      const winning = loto.numbersFromSeed(seed);
      assert.equal(loto.hashSeed(seed), state.body.upcoming.seedHash);
      const others = Array.from({ length: 36 }, (_, index) => index + 1).filter(
        (value) => !winning.includes(value),
      );
      const aliceNumbers = others.slice(0, 5);
      const daveNumbers = others.slice(5, 10);
      const carolNumbers = [...winning.slice(0, 4), others[0]];
      const bobNumbers = [...winning].reverse();
      assert.equal(carolNumbers.length, 5);
      assert.equal(new Set(carolNumbers).size, 5);

      // Validation : clé d'idempotence obligatoire, numéros et prix contrôlés.
      const noKey = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: alice.token,
        body: { numbers: aliceNumbers, amountGNF: 100 },
      });
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const badTickets = [
        ['loto-bad-dup', { numbers: [1, 1, 2, 3, 4], amountGNF: 100 }, 'invalid_numbers'],
        ['loto-bad-range', { numbers: [0, 1, 2, 3, 37], amountGNF: 100 }, 'invalid_numbers'],
        ['loto-bad-low', { numbers: aliceNumbers, amountGNF: 99 }, 'invalid_stake'],
        ['loto-bad-high', { numbers: aliceNumbers, amountGNF: 501 }, 'invalid_stake'],
      ];
      for (const [key, body, code] of badTickets) {
        const refused = await call(base, 'POST', '/api/casino/loto/tickets', {
          token: alice.token,
          headers: { 'idempotency-key': key },
          body,
        });
        assert.equal(refused.status, 400, `${key}: ${JSON.stringify(refused.body)}`);
        assert.equal(refused.body.code, code);
      }
      assert.equal(await balanceOf(alice), 50000);

      // Ticket d'Alice (200 GNF) puis rejeu idempotent.
      const aliceBuy = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: alice.token,
        headers: { 'idempotency-key': 'loto-alice-1' },
        body: { numbers: aliceNumbers, amountGNF: 200 },
      });
      assert.equal(aliceBuy.status, 200, JSON.stringify(aliceBuy.body));
      assert.equal(aliceBuy.body.duplicated, false);
      assert.equal(aliceBuy.body.ticket.drawId, drawId);
      assert.deepEqual(aliceBuy.body.ticket.numbers, [...aliceNumbers].sort((a, b) => a - b));
      assert.equal(aliceBuy.body.ticket.stakeGNF, 200);
      assert.equal(aliceBuy.body.ticket.status, 'pending');
      assert.equal(aliceBuy.body.ticket.prizeGNF, 0);
      assert.equal(aliceBuy.body.draw.id, drawId);
      assert.equal(aliceBuy.body.draw.seed, null);
      assert.equal(aliceBuy.body.draw.numbers, null);
      assert.equal(aliceBuy.body.draw.salesGNF, 200);
      assert.equal(aliceBuy.body.draw.ticketsCount, 1);
      assert.equal(aliceBuy.body.draw.prizePoolGNF, 100);
      assert.equal(aliceBuy.body.newBalanceGNF, 49800);
      assert.equal(aliceBuy.body.transaction.kind, 'casino_bet');
      assert.equal(aliceBuy.body.transaction.amountGNF, -200);
      assert.equal(aliceBuy.body.transaction.reference, 'loto');
      assert.equal('jackpot' in aliceBuy.body, false);
      const aliceTicketId = aliceBuy.body.ticket.id;

      const replay = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: alice.token,
        headers: { 'idempotency-key': 'loto-alice-1' },
        body: { numbers: aliceNumbers, amountGNF: 200 },
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.ticket.id, aliceTicketId);
      assert.equal(replay.body.newBalanceGNF, 49800);
      assert.equal(await balanceOf(alice), 49800);

      const bobBuy = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: bob.token,
        headers: { 'idempotency-key': 'loto-bob-1' },
        body: { numbers: bobNumbers, amountGNF: 300 },
      });
      assert.equal(bobBuy.status, 200, JSON.stringify(bobBuy.body));
      assert.equal(bobBuy.body.newBalanceGNF, 49700);
      const bobTicketId = bobBuy.body.ticket.id;

      const carolBuy = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: carol.token,
        headers: { 'idempotency-key': 'loto-carol-1' },
        body: { numbers: carolNumbers, amountGNF: 100 },
      });
      assert.equal(carolBuy.status, 200, JSON.stringify(carolBuy.body));
      const daveBuy = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: dave.token,
        headers: { 'idempotency-key': 'loto-dave-1' },
        body: { numbers: daveNumbers, amountGNF: 100 },
      });
      assert.equal(daveBuy.status, 200, JSON.stringify(daveBuy.body));

      const beforeDraw = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(beforeDraw.body.upcoming.salesGNF, 700);
      assert.equal(beforeDraw.body.upcoming.ticketsCount, 4);
      assert.equal(beforeDraw.body.upcoming.prizePoolGNF, 350);
      assert.equal(beforeDraw.body.upcoming.seed, null);
      assert.deepEqual(beforeDraw.body.recent, []);

      const earlyVerify = await call(
        base,
        'GET',
        `/api/casino/loto/draws/${drawId}/verify`,
      );
      assert.equal(earlyVerify.status, 409);
      assert.equal(earlyVerify.body.code, 'draw_not_drawn');

      // 12:00 UTC : le tirage échu est réglé, le suivant est programmé avec
      // le report de 53 GNF (reliquats + palier 3/5 non réclamé).
      lClock.now = Date.UTC(2026, 2, 10, 12, 0, 0);
      const afterDraw = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(afterDraw.status, 200, JSON.stringify(afterDraw.body));
      assert.equal(afterDraw.body.recent.length, 1);
      const drawn = afterDraw.body.recent[0];
      assert.equal(drawn.id, drawId);
      assert.equal(drawn.status, 'drawn');
      assert.deepEqual(drawn.numbers, winning);
      assert.equal(drawn.seed, seed);
      assert.equal(drawn.seedHash, loto.hashSeed(seed));
      assert.equal(drawn.carryInGNF, 0);
      assert.equal(drawn.salesGNF, 700);
      assert.equal(drawn.prizePoolGNF, 350);
      assert.equal(drawn.paidGNF, 297);
      assert.equal(drawn.carryOutGNF, 53);
      assert.deepEqual(drawn.tiers, [
        { matches: 5, winners: 1, prizePerTicketGNF: 210, totalGNF: 210 },
        { matches: 4, winners: 1, prizePerTicketGNF: 87, totalGNF: 87 },
        { matches: 3, winners: 0, prizePerTicketGNF: 0, totalGNF: 0 },
      ]);

      const next = afterDraw.body.upcoming;
      assert.equal(next.id, 'loto_20260310_2000');
      assert.equal(next.status, 'open');
      assert.equal(next.scheduledAt, '2026-03-10T20:00:00.000Z');
      assert.equal(next.seed, null);
      assert.equal(next.numbers, null);
      assert.match(next.seedHash, /^[0-9a-f]{64}$/);
      assert.notEqual(next.seedHash, drawn.seedHash);
      assert.equal(next.carryInGNF, 53);
      assert.equal(next.prizePoolGNF, 53);
      assert.equal(next.salesGNF, 0);
      assert.equal(next.ticketsCount, 0);

      // Gains crédités une seule fois.
      assert.equal(await balanceOf(bob), 50000 - 300 + 210);
      assert.equal(await balanceOf(carol), 50000 - 100 + 87);
      assert.equal(await balanceOf(alice), 49800);
      assert.equal(await balanceOf(dave), 49900);

      const verify = await call(
        base,
        'GET',
        `/api/casino/loto/draws/${drawId}/verify`,
      );
      assert.equal(verify.status, 200, JSON.stringify(verify.body));
      assert.equal(verify.body.valid, true);
      assert.equal(verify.body.seed, seed);
      assert.equal(verify.body.seedHash, loto.hashSeed(seed));
      assert.deepEqual(verify.body.numbers, winning);

      const bobTickets = await call(base, 'GET', '/api/casino/loto/tickets/mine', {
        token: bob.token,
      });
      assert.equal(bobTickets.status, 200, JSON.stringify(bobTickets.body));
      assert.equal(bobTickets.body.tickets.length, 1);
      assert.equal(bobTickets.body.tickets[0].id, bobTicketId);
      assert.equal(bobTickets.body.tickets[0].status, 'won');
      assert.equal(bobTickets.body.tickets[0].matches, 5);
      assert.equal(bobTickets.body.tickets[0].prizeGNF, 210);
      assert.equal(bobTickets.body.tickets[0].draw.id, drawId);
      assert.deepEqual(bobTickets.body.tickets[0].draw.numbers, winning);
      assert.equal(bobTickets.body.tickets[0].draw.seed, seed);
      assert.equal(bobTickets.body.balanceGNF, 49910);

      const aliceTickets = await call(base, 'GET', '/api/casino/loto/tickets/mine', {
        token: alice.token,
      });
      assert.equal(aliceTickets.body.tickets[0].status, 'lost');
      assert.equal(aliceTickets.body.tickets[0].matches, 0);
      assert.equal(aliceTickets.body.tickets[0].prizeGNF, 0);

      // Un second règlement du même tirage est refusé (idempotent).
      const again = await built.store.settleLotoDraw({
        drawId,
        numbers: winning,
        drawnAt: new Date(lClock.now),
      });
      assert.equal(again.duplicated, true);
      assert.equal(again.paidGNF, 297);
      assert.equal(await balanceOf(bob), 49910);

      // Journal comptable : gain Loto et clé dédiée.
      const bobTxs = await built.store.listTransactions(bob.userId);
      const bobPayout = bobTxs.find((tx) => tx.idempotencyKey === `loto-payout:${bobTicketId}`);
      assert.ok(bobPayout, 'transaction de gain Loto introuvable');
      assert.equal(bobPayout.kind, 'casino_bet');
      assert.equal(bobPayout.amountGNF, 210);
      assert.equal(bobPayout.reference, 'loto');

      // 20:00 UTC : Alice joue les numéros gagnants du second tirage grâce au
      // report entrant de 53 GNF.
      const secondDraw = await built.store.getLotoDraw('loto_20260310_2000');
      const winning2 = loto.numbersFromSeed(secondDraw.seed);
      const aliceBuy2 = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: alice.token,
        headers: { 'idempotency-key': 'loto-alice-2' },
        body: { numbers: winning2, amountGNF: 100 },
      });
      assert.equal(aliceBuy2.status, 200, JSON.stringify(aliceBuy2.body));
      assert.equal(aliceBuy2.body.draw.id, 'loto_20260310_2000');
      assert.equal(aliceBuy2.body.draw.carryInGNF, 53);
      assert.equal(aliceBuy2.body.draw.salesGNF, 100);
      assert.equal(aliceBuy2.body.draw.prizePoolGNF, 103);
      assert.equal(aliceBuy2.body.draw.seed, null);
      assert.equal(aliceBuy2.body.newBalanceGNF, 49700);
      const aliceTicket2Id = aliceBuy2.body.ticket.id;

      lClock.now = Date.UTC(2026, 2, 10, 20, 0, 0);
      await built.lotoRunner.tick();
      const afterSecond = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(afterSecond.status, 200, JSON.stringify(afterSecond.body));
      assert.equal(afterSecond.body.recent.length, 2);
      const second = afterSecond.body.recent[0];
      assert.equal(second.id, 'loto_20260310_2000');
      assert.deepEqual(second.numbers, winning2);
      assert.equal(second.seed, secondDraw.seed);
      assert.equal(second.carryInGNF, 53);
      assert.equal(second.salesGNF, 100);
      assert.equal(second.prizePoolGNF, 103);
      assert.equal(second.paidGNF, 61);
      assert.equal(second.carryOutGNF, 42);
      assert.deepEqual(second.tiers[0], {
        matches: 5,
        winners: 1,
        prizePerTicketGNF: 61,
        totalGNF: 61,
      });
      assert.equal(afterSecond.body.recent[1].id, drawId);
      assert.equal(afterSecond.body.recent[1].paidGNF, 297);

      const nextDay = afterSecond.body.upcoming;
      assert.equal(nextDay.id, 'loto_20260311_1200');
      assert.equal(nextDay.carryInGNF, 42);
      assert.equal(nextDay.prizePoolGNF, 42);
      assert.equal(nextDay.seed, null);

      assert.equal(await balanceOf(alice), 49761);
      assert.equal(await balanceOf(bob), 49910);
      const aliceTxs = await built.store.listTransactions(alice.userId);
      const alicePayout = aliceTxs.find(
        (tx) => tx.idempotencyKey === `loto-payout:${aliceTicket2Id}`,
      );
      assert.ok(alicePayout, 'gain du second tirage introuvable');
      assert.equal(alicePayout.amountGNF, 61);
      assert.equal(alicePayout.reference, 'loto');

      const verify2 = await call(
        base,
        'GET',
        '/api/casino/loto/draws/loto_20260310_2000/verify',
      );
      assert.equal(verify2.status, 200);
      assert.equal(verify2.body.valid, true);
      assert.deepEqual(verify2.body.numbers, winning2);

      const unknown = await call(
        base,
        'GET',
        '/api/casino/loto/draws/loto_19990101_1200/verify',
      );
      assert.equal(unknown.status, 404);
      assert.equal(unknown.body.code, 'draw_not_found');
    });

    test('jackpot : contribution, gain forcé, journal et idempotence', async () => {
      const alice = await newUser(50000);
      const pool0 = await jackpotPool();
      assert.equal(pool0, 10000);

      // Mise perdante ou gagnante au jeu : la contribution de 4 % alimente
      // toujours la cagnotte, sans toucher au solde hors gain du pari.
      jackpotWin = false;
      const first = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: alice.token,
        headers: { 'idempotency-key': 'jp-roulette-1' },
        body: { amountGNF: 1000, betType: 'red' },
      });
      assert.equal(first.status, 200, JSON.stringify(first.body));
      assert.deepEqual(first.body.jackpot, {
        contributionGNF: 40,
        won: false,
        prizeGNF: 0,
        poolGNF: 10040,
      });
      assert.equal(jackpotInfo.stakeGNF, 1000);
      assert.equal(jackpotInfo.game, 'roulette');
      assert.equal(jackpotInfo.key, 'jp-roulette-1');
      assert.equal(jackpotInfo.poolGNF, 10040);
      assert.equal(first.body.newBalanceGNF, 50000 + first.body.netGNF);
      assert.equal(await balanceOf(alice), 50000 + first.body.netGNF);
      assert.equal(first.body.jackpotTransaction, undefined);
      assert.equal(await jackpotPool(), 10040);

      // Gain forcé : la cagnotte entière (contribution incluse) est créditée
      // dans la même transaction que la mise et repart de 10 000 GNF.
      jackpotWin = true;
      const balanceBeforeWin = await balanceOf(alice);
      const winBet = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: alice.token,
        headers: { 'idempotency-key': 'jp-roulette-win' },
        body: { amountGNF: 2000, betType: 'red' },
      });
      assert.equal(winBet.status, 200, JSON.stringify(winBet.body));
      const prize = 10040 + 80;
      assert.deepEqual(winBet.body.jackpot, {
        contributionGNF: 80,
        won: true,
        prizeGNF: prize,
        poolGNF: 10000,
      });
      assert.equal(winBet.body.jackpotTransaction.kind, 'jackpot');
      assert.equal(winBet.body.jackpotTransaction.amountGNF, prize);
      assert.equal(winBet.body.jackpotTransaction.status, 'completed');
      assert.equal(winBet.body.jackpotTransaction.reference, 'roulette');
      assert.equal(
        winBet.body.newBalanceGNF,
        balanceBeforeWin + winBet.body.netGNF + prize,
      );
      assert.equal(await balanceOf(alice), winBet.body.newBalanceGNF);
      assert.equal(await jackpotPool(), 10000);
      const winBetId = winBet.body.betId ?? winBet.body.id ?? null;
      void winBetId;

      // Journal comptable : débit de mise distinct du crédit jackpot.
      const txsAfterWin = await built.store.listTransactions(alice.userId);
      const jackpotTxs = txsAfterWin.filter((tx) => tx.kind === 'jackpot');
      assert.equal(jackpotTxs.length, 1);
      assert.equal(jackpotTxs[0].amountGNF, prize);
      assert.equal(jackpotTxs[0].reference, 'roulette');
      assert.equal(jackpotTxs[0].idempotencyKey, 'jackpot:jp-roulette-win');
      const betTxs = txsAfterWin.filter(
        (tx) => tx.kind === 'casino_bet' && tx.reference === 'roulette',
      );
      assert.equal(betTxs.length, 2);

      // Gagnants publics : nom abrégé, jamais de téléphone.
      const publicJackpot = await call(base, 'GET', '/api/casino/jackpot');
      assert.equal(publicJackpot.status, 200);
      assert.equal(publicJackpot.body.poolGNF, 10000);
      assert.equal(publicJackpot.body.winners.length, 1);
      const winner = publicJackpot.body.winners[0];
      assert.equal(winner.game, 'roulette');
      assert.equal(winner.gameLabel, 'Roulette');
      assert.equal(winner.prizeGNF, prize);
      assert.match(winner.name, /^Joueur /);
      assert.ok(!JSON.stringify(publicJackpot.body).includes(alice.phone));
      assert.ok(!JSON.stringify(publicJackpot.body).includes(alice.userId));
      assert.equal(winner.transactionId, undefined);
      assert.equal(winner.userId, undefined);

      // Rejeu idempotent : aucun second crédit, aucune seconde ligne jackpot,
      // la réponse restitue le gain et sa transaction.
      const balanceAfterWin = await balanceOf(alice);
      const replay = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: alice.token,
        headers: { 'idempotency-key': 'jp-roulette-win' },
        body: { amountGNF: 2000, betType: 'red' },
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.jackpot.won, true);
      assert.equal(replay.body.jackpot.prizeGNF, prize);
      assert.equal(replay.body.jackpotTransaction.amountGNF, prize);
      assert.equal(replay.body.newBalanceGNF, winBet.body.newBalanceGNF);
      assert.equal(await balanceOf(alice), balanceAfterWin);
      assert.equal(await jackpotPool(), 10000);
      assert.equal(
        (await built.store.listTransactions(alice.userId)).filter(
          (tx) => tx.kind === 'jackpot',
        ).length,
        1,
      );
      const jackpotAfterReplay = await call(base, 'GET', '/api/casino/jackpot');
      assert.equal(jackpotAfterReplay.body.winners.length, 1);

      // La cagnotte repart bien du seed : une nouvelle mise l'alimente.
      jackpotWin = false;
      const afterReset = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: alice.token,
        headers: { 'idempotency-key': 'jp-roulette-3' },
        body: { amountGNF: 500, betType: 'red' },
      });
      assert.equal(afterReset.status, 200, JSON.stringify(afterReset.body));
      assert.equal(afterReset.body.jackpot.contributionGNF, 20);
      assert.equal(afterReset.body.jackpot.won, false);
      assert.equal(afterReset.body.jackpot.poolGNF, 10020);
      assert.equal(await jackpotPool(), 10020);

      // Jackpot désactivé par l'administration : ni contribution ni gain.
      const disable = await call(base, 'PUT', '/api/admin/settings', {
        admin: ADMIN,
        body: { games: { jackpot: false } },
      });
      assert.equal(disable.status, 200, JSON.stringify(disable.body));
      try {
        const balanceBeforeOff = await balanceOf(alice);
        const off = await call(base, 'POST', '/api/casino/roulette/bet', {
          token: alice.token,
          headers: { 'idempotency-key': 'jp-roulette-off' },
          body: { amountGNF: 1000, betType: 'red' },
        });
        assert.equal(off.status, 200, JSON.stringify(off.body));
        assert.equal('jackpot' in off.body, false);
        assert.equal('jackpotTransaction' in off.body, false);
        assert.equal(off.body.newBalanceGNF, balanceBeforeOff + off.body.netGNF);
        assert.equal(await jackpotPool(), 10020);
      } finally {
        const enable = await call(base, 'PUT', '/api/admin/settings', {
          admin: ADMIN,
          body: { games: { jackpot: true } },
        });
        assert.equal(enable.status, 200, JSON.stringify(enable.body));
      }
    });

    test('ligue virtuelle : paris ouverts, révélation live, règlement et classement', async () => {
      const bob = await newUser(50000);
      const carol = await newUser(50000);

      const initial = await call(base, 'GET', '/api/casino/virtual/state', {
        token: bob.token,
      });
      assert.equal(initial.status, 200, JSON.stringify(initial.body));
      assert.equal(initial.body.config.bettingSeconds, 120);
      assert.equal(initial.body.config.liveSeconds, 60);
      assert.equal(initial.body.round.id, `vround_${VSTART}_1`);
      assert.equal(initial.body.round.number, 1);
      assert.equal(initial.body.round.phase, 'open');
      assert.equal(initial.body.round.minute, 0);
      assert.equal(initial.body.round.matches.length, 4);
      for (const match of initial.body.round.matches) {
        assert.equal(match.phase, 'open');
        assert.equal(match.status, 'scheduled');
        assert.equal(match.homeScore, 0);
        assert.equal(match.awayScore, 0);
        assert.deepEqual(match.events, []);
        assert.equal(match.finalHomeGoals, null);
        assert.equal(match.finalAwayGoals, null);
        assert.ok(match.homeOddsMilli >= 1100 && match.homeOddsMilli <= 9500);
        assert.ok(match.drawOddsMilli >= 1100 && match.drawOddsMilli <= 9500);
        assert.ok(match.awayOddsMilli >= 1100 && match.awayOddsMilli <= 9500);
      }
      assert.equal(initial.body.standings.length, 8);
      assert.ok(initial.body.standings.every((row) => row.played === 0));
      assert.deepEqual(initial.body.bets, []);
      assert.equal(initial.body.balanceGNF, 50000);

      // Le scénario complet reste côté serveur : le test s'en sert pour
      // choisir un pari gagnant et un pari perdant.
      const current = built.virtualLeague.currentRound;
      const finalMatch = current.matches[0];
      const winSide =
        finalMatch.homeGoals > finalMatch.awayGoals
          ? 'home'
          : finalMatch.homeGoals < finalMatch.awayGoals
            ? 'away'
            : 'draw';
      const loseSide = winSide === 'home' ? 'away' : 'home';
      const matchPayload = initial.body.round.matches[0];
      const winOddsMilli =
        winSide === 'home'
          ? matchPayload.homeOddsMilli
          : winSide === 'draw'
            ? matchPayload.drawOddsMilli
            : matchPayload.awayOddsMilli;
      const expectedPayout = Math.floor((1000 * winOddsMilli) / 1000);
      const roundId = initial.body.round.id;
      const matchId = matchPayload.id;

      // Validations.
      const noKey = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        body: { roundId, matchId, selection: 'home', amountGNF: 1000 },
      });
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const badSelection = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-bad-selection' },
        body: { roundId, matchId, selection: 'over', amountGNF: 1000 },
      });
      assert.equal(badSelection.status, 400);
      assert.equal(badSelection.body.code, 'invalid_selection');

      const badAmount = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-bad-amount' },
        body: { roundId, matchId, selection: 'home', amountGNF: 50 },
      });
      assert.equal(badAmount.status, 400);
      assert.equal(badAmount.body.code, 'invalid_bet');

      const badMatch = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-bad-match' },
        body: { roundId, matchId: 'vm_inconnu', selection: 'home', amountGNF: 1000 },
      });
      assert.equal(badMatch.status, 404);
      assert.equal(badMatch.body.code, 'match_not_found');
      assert.equal(await balanceOf(bob), 50000);

      // Bob parie sur le résultat final, Carol sur un autre résultat.
      const bobBet = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-bob-1' },
        body: { roundId, matchId, selection: winSide, amountGNF: 1000 },
      });
      assert.equal(bobBet.status, 200, JSON.stringify(bobBet.body));
      assert.equal(bobBet.body.duplicated, false);
      assert.equal(bobBet.body.bet.status, 'pending');
      assert.equal(bobBet.body.bet.roundId, roundId);
      assert.equal(bobBet.body.bet.roundNumber, 1);
      assert.equal(bobBet.body.bet.matchId, matchId);
      assert.equal(bobBet.body.bet.selection, winSide);
      assert.equal(bobBet.body.bet.oddsMilli, winOddsMilli);
      assert.equal(bobBet.body.bet.odds, winOddsMilli / 1000);
      assert.equal(bobBet.body.bet.stakeGNF, 1000);
      assert.equal(bobBet.body.bet.payoutGNF, 0);
      assert.equal(bobBet.body.bet.netGNF, -1000);
      assert.equal(bobBet.body.bet.homeTeam, finalMatch.homeTeam);
      assert.equal(bobBet.body.bet.awayTeam, finalMatch.awayTeam);
      assert.ok(bobBet.body.bet.jackpot);
      assert.equal(bobBet.body.jackpot.won, false);
      assert.equal(bobBet.body.jackpot.contributionGNF, 40);
      assert.equal(bobBet.body.transaction.kind, 'casino_bet');
      assert.equal(bobBet.body.transaction.amountGNF, -1000);
      assert.equal(bobBet.body.transaction.reference, 'virtual');
      assert.equal(bobBet.body.newBalanceGNF, 49000);
      const bobBetId = bobBet.body.bet.id;

      const carolBet = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: carol.token,
        headers: { 'idempotency-key': 'virt-carol-1' },
        body: { roundId, matchId, selection: loseSide, amountGNF: 1000 },
      });
      assert.equal(carolBet.status, 200, JSON.stringify(carolBet.body));
      assert.equal(carolBet.body.newBalanceGNF, 49000);
      assert.equal(carolBet.body.bet.selection, loseSide);
      assert.equal(carolBet.body.bet.status, 'pending');

      // Rejeu idempotent : même pari, pas de second débit.
      const replay = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-bob-1' },
        body: { roundId, matchId, selection: winSide, amountGNF: 1000 },
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.bet.id, bobBetId);
      assert.equal(replay.body.newBalanceGNF, 49000);
      assert.equal(await balanceOf(bob), 49000);
      assert.equal(carolBet.body.newBalanceGNF, 49000);
      assert.equal(await balanceOf(carol), 49000);

      const openState = await call(base, 'GET', '/api/casino/virtual/state', {
        token: bob.token,
      });
      assert.equal(openState.status, 200);
      assert.equal(openState.body.bets.length, 1);
      assert.equal(openState.body.bets[0].id, bobBetId);
      assert.equal(openState.body.bets[0].status, 'pending');

      // Phase live : les buts sont révélés minute par minute, jamais avant.
      vClock.now = VSTART + 120000 + 30000;
      const live = await call(base, 'GET', '/api/casino/virtual/state', {
        token: bob.token,
      });
      assert.equal(live.status, 200, JSON.stringify(live.body));
      assert.equal(live.body.round.phase, 'live');
      assert.equal(live.body.round.minute, 45);
      for (const match of live.body.round.matches) {
        assert.equal(match.phase, 'live');
        assert.equal(match.status, 'live');
        assert.ok(match.events.every((event) => event.minute <= 45));
        assert.equal(
          match.homeScore,
          match.events.filter((event) => event.side === 'home').length,
        );
        assert.equal(
          match.awayScore,
          match.events.filter((event) => event.side === 'away').length,
        );
        assert.equal(match.finalHomeGoals, null);
        assert.equal(match.finalAwayGoals, null);
      }
      assert.equal(live.body.bets[0].status, 'pending');

      // Pari refusé une fois les paris fermés.
      const late = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: bob.token,
        headers: { 'idempotency-key': 'virt-late-1' },
        body: { roundId, matchId, selection: 'home', amountGNF: 1000 },
      });
      assert.equal(late.status, 409, JSON.stringify(late.body));
      assert.equal(late.body.code, 'betting_closed');
      assert.equal(await balanceOf(bob), 49000);

      // Fin de journée : règlement serveur puis création de la journée 2.
      vClock.now = VSTART + 180000;
      await built.virtualLeagueRunner.tick();
      assert.equal(built.virtualLeague.currentRound.number, 2);
      assert.equal(built.virtualLeague.currentRound.id, `vround_${VSTART + 180000}_2`);

      const settledState = await call(base, 'GET', '/api/casino/virtual/state', {
        token: bob.token,
      });
      assert.equal(settledState.status, 200, JSON.stringify(settledState.body));
      assert.equal(settledState.body.round.number, 2);
      assert.equal(settledState.body.round.phase, 'open');
      assert.equal(settledState.body.round.matches.length, 4);
      assert.ok(settledState.body.standings.every((row) => row.played === 1));
      const homeRow = settledState.body.standings.find(
        (row) => row.team === finalMatch.homeTeam,
      );
      const awayRow = settledState.body.standings.find(
        (row) => row.team === finalMatch.awayTeam,
      );
      if (finalMatch.homeGoals > finalMatch.awayGoals) {
        assert.equal(homeRow.points, 3);
        assert.equal(awayRow.points, 0);
      } else if (finalMatch.homeGoals < finalMatch.awayGoals) {
        assert.equal(homeRow.points, 0);
        assert.equal(awayRow.points, 3);
      } else {
        assert.equal(homeRow.points, 1);
        assert.equal(awayRow.points, 1);
      }

      const bobSettled = settledState.body.bets.find((bet) => bet.id === bobBetId);
      assert.ok(bobSettled);
      assert.equal(bobSettled.status, 'won');
      assert.equal(bobSettled.payoutGNF, expectedPayout);
      assert.equal(bobSettled.netGNF, expectedPayout - 1000);
      assert.ok(bobSettled.settledAt);
      assert.equal(
        await balanceOf(bob),
        50000 - 1000 + expectedPayout,
      );

      const carolState = await call(base, 'GET', '/api/casino/virtual/state', {
        token: carol.token,
      });
      assert.equal(carolState.status, 200);
      assert.equal(carolState.body.bets[0].status, 'lost');
      assert.equal(carolState.body.bets[0].payoutGNF, 0);
      assert.equal(carolState.body.bets[0].netGNF, -1000);
      assert.equal(await balanceOf(carol), 49000);

      const bobTxs = await built.store.listTransactions(bob.userId);
      const payoutTx = bobTxs.find(
        (tx) => tx.idempotencyKey === `virtual-payout:${bobBetId}`,
      );
      assert.ok(payoutTx, 'transaction de gain virtuel introuvable');
      assert.equal(payoutTx.kind, 'casino_bet');
      assert.equal(payoutTx.amountGNF, expectedPayout);
      assert.equal(payoutTx.reference, 'virtual');

      // Re-règlement idempotent : aucun double crédit.
      const resettle = await built.store.settleVirtualRound({
        roundId,
        settledAt: new Date(vClock.now),
      });
      assert.equal(resettle.duplicated, true);
      assert.equal(await balanceOf(bob), 50000 - 1000 + expectedPayout);
    });

    test('jackpot sur Mines, Aviator, Ligue virtuelle et exclusion du Loto', async () => {
      // --- Mines : gain jackpot à l'ouverture de la manche ---
      jackpotWin = true;
      const minesUser = await newUser(50000);
      const poolBeforeMines = await jackpotPool();
      const mines = await call(base, 'POST', '/api/casino/mines/start', {
        token: minesUser.token,
        headers: { 'idempotency-key': 'jp-mines-1' },
        body: { amountGNF: 1000, mines: 3 },
      });
      assert.equal(mines.status, 200, JSON.stringify(mines.body));
      const minesPrize = poolBeforeMines + 40;
      assert.equal(mines.body.jackpot.won, true);
      assert.equal(mines.body.jackpot.contributionGNF, 40);
      assert.equal(mines.body.jackpot.prizeGNF, minesPrize);
      assert.equal(mines.body.jackpot.poolGNF, 10000);
      assert.equal(mines.body.jackpotTransaction.kind, 'jackpot');
      assert.equal(mines.body.jackpotTransaction.amountGNF, minesPrize);
      assert.equal(mines.body.jackpotTransaction.reference, 'mines');
      assert.equal(mines.body.newBalanceGNF, 50000 - 1000 + minesPrize);
      assert.equal(await balanceOf(minesUser), 50000 - 1000 + minesPrize);
      // Rejeu idempotent de l'ouverture : même manche, même gain.
      const minesReplay = await call(base, 'POST', '/api/casino/mines/start', {
        token: minesUser.token,
        headers: { 'idempotency-key': 'jp-mines-1' },
        body: { amountGNF: 1000, mines: 3 },
      });
      assert.equal(minesReplay.status, 200, JSON.stringify(minesReplay.body));
      assert.equal(minesReplay.body.duplicated, true);
      assert.equal(minesReplay.body.roundId, mines.body.roundId);
      assert.equal(minesReplay.body.jackpot.won, true);
      assert.equal(minesReplay.body.jackpotTransaction.amountGNF, minesPrize);
      assert.equal(minesReplay.body.newBalanceGNF, mines.body.newBalanceGNF);
      assert.equal(await balanceOf(minesUser), 50000 - 1000 + minesPrize);
      assert.equal(await jackpotPool(), 10000);
      const minesTxs = await built.store.listTransactions(minesUser.userId);
      const minesJackpotTxs = minesTxs.filter((tx) => tx.kind === 'jackpot');
      assert.equal(minesJackpotTxs.length, 1);
      assert.equal(minesJackpotTxs[0].amountGNF, minesPrize);
      assert.equal(minesJackpotTxs[0].idempotencyKey, 'jackpot:jp-mines-1');

      // --- Aviator : gain jackpot à la prise de pari, rejouable ---
      const aviatorUser = await newUser(50000);
      const poolBeforeAviator = await jackpotPool();
      assert.equal(poolBeforeAviator, 10000);
      const aviatorBet = await call(base, 'POST', '/api/casino/aviator/bet', {
        token: aviatorUser.token,
        headers: { 'idempotency-key': 'jp-aviator-1' },
        body: { amountGNF: 1000 },
      });
      assert.equal(aviatorBet.status, 200, JSON.stringify(aviatorBet.body));
      const aviatorPrize = poolBeforeAviator + 40;
      assert.equal(aviatorBet.body.duplicated, false);
      assert.equal(aviatorBet.body.jackpot.won, true);
      assert.equal(aviatorBet.body.jackpot.contributionGNF, 40);
      assert.equal(aviatorBet.body.jackpot.prizeGNF, aviatorPrize);
      assert.equal(aviatorBet.body.jackpot.poolGNF, 10000);
      assert.equal(aviatorBet.body.jackpotTransaction.kind, 'jackpot');
      assert.equal(aviatorBet.body.jackpotTransaction.amountGNF, aviatorPrize);
      assert.equal(aviatorBet.body.jackpotTransaction.reference, 'aviator');
      assert.equal(aviatorBet.body.bet.jackpot.won, true);
      assert.equal(aviatorBet.body.newBalanceGNF, 50000 - 1000 + aviatorPrize);
      assert.equal(await balanceOf(aviatorUser), 50000 - 1000 + aviatorPrize);
      const aviatorReplay = await call(base, 'POST', '/api/casino/aviator/bet', {
        token: aviatorUser.token,
        headers: { 'idempotency-key': 'jp-aviator-1' },
        body: { amountGNF: 1000 },
      });
      assert.equal(aviatorReplay.status, 200, JSON.stringify(aviatorReplay.body));
      assert.equal(aviatorReplay.body.duplicated, true);
      assert.equal(aviatorReplay.body.bet.id, aviatorBet.body.bet.id);
      assert.equal(aviatorReplay.body.jackpot.won, true);
      assert.equal(aviatorReplay.body.jackpotTransaction.amountGNF, aviatorPrize);
      assert.equal(aviatorReplay.body.newBalanceGNF, aviatorBet.body.newBalanceGNF);
      assert.equal(await balanceOf(aviatorUser), 50000 - 1000 + aviatorPrize);
      assert.equal(await jackpotPool(), 10000);
      const aviatorTxs = await built.store.listTransactions(aviatorUser.userId);
      const aviatorJackpotTxs = aviatorTxs.filter((tx) => tx.kind === 'jackpot');
      assert.equal(aviatorJackpotTxs.length, 1);
      assert.equal(aviatorJackpotTxs[0].idempotencyKey, 'jackpot:jp-aviator-1');

      // --- Ligue virtuelle : gain jackpot à la prise de pari ---
      const virtualUser = await newUser(50000);
      const poolBeforeVirtual = await jackpotPool();
      const vRound = built.virtualLeague.currentRound;
      const vMatch = vRound.matches[0];
      const virtualBet = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: virtualUser.token,
        headers: { 'idempotency-key': 'jp-virtual-1' },
        body: {
          roundId: vRound.id,
          matchId: vMatch.id,
          selection: 'home',
          amountGNF: 1000,
        },
      });
      assert.equal(virtualBet.status, 200, JSON.stringify(virtualBet.body));
      const virtualPrize = poolBeforeVirtual + 40;
      assert.equal(virtualBet.body.duplicated, false);
      assert.equal(virtualBet.body.bet.status, 'pending');
      assert.equal(virtualBet.body.bet.jackpot.won, true);
      assert.equal(virtualBet.body.jackpot.won, true);
      assert.equal(virtualBet.body.jackpot.contributionGNF, 40);
      assert.equal(virtualBet.body.jackpot.prizeGNF, virtualPrize);
      assert.equal(virtualBet.body.jackpot.poolGNF, 10000);
      assert.equal(virtualBet.body.jackpotTransaction.kind, 'jackpot');
      assert.equal(virtualBet.body.jackpotTransaction.amountGNF, virtualPrize);
      assert.equal(virtualBet.body.jackpotTransaction.reference, 'virtual');
      assert.equal(virtualBet.body.newBalanceGNF, 50000 - 1000 + virtualPrize);
      assert.equal(await balanceOf(virtualUser), 50000 - 1000 + virtualPrize);
      const virtualReplay = await call(base, 'POST', '/api/casino/virtual/bet', {
        token: virtualUser.token,
        headers: { 'idempotency-key': 'jp-virtual-1' },
        body: {
          roundId: vRound.id,
          matchId: vMatch.id,
          selection: 'home',
          amountGNF: 1000,
        },
      });
      assert.equal(virtualReplay.status, 200, JSON.stringify(virtualReplay.body));
      assert.equal(virtualReplay.body.duplicated, true);
      assert.equal(virtualReplay.body.bet.id, virtualBet.body.bet.id);
      assert.equal(virtualReplay.body.jackpot.won, true);
      assert.equal(virtualReplay.body.jackpotTransaction.amountGNF, virtualPrize);
      assert.equal(virtualReplay.body.newBalanceGNF, virtualBet.body.newBalanceGNF);
      assert.equal(await balanceOf(virtualUser), 50000 - 1000 + virtualPrize);
      assert.equal(await jackpotPool(), 10000);
      const virtualTxs = await built.store.listTransactions(virtualUser.userId);
      const virtualJackpotTxs = virtualTxs.filter((tx) => tx.kind === 'jackpot');
      assert.equal(virtualJackpotTxs.length, 1);
      assert.equal(virtualJackpotTxs[0].idempotencyKey, 'jackpot:jp-virtual-1');

      // --- Loto : exclu du jackpot, la cagnotte reste intacte ---
      jackpotWin = false;
      const lotoUser = await newUser(50000);
      const lotoBuy = await call(base, 'POST', '/api/casino/loto/tickets', {
        token: lotoUser.token,
        headers: { 'idempotency-key': 'jp-loto-1' },
        body: { numbers: [1, 2, 3, 4, 5], amountGNF: 100 },
      });
      assert.equal(lotoBuy.status, 200, JSON.stringify(lotoBuy.body));
      assert.equal('jackpot' in lotoBuy.body, false);
      assert.equal('jackpotTransaction' in lotoBuy.body, false);
      assert.equal(lotoBuy.body.newBalanceGNF, 49900);
      assert.equal(await balanceOf(lotoUser), 49900);
      assert.equal(await jackpotPool(), 10000);
      const lotoTxs = await built.store.listTransactions(lotoUser.userId);
      assert.equal(lotoTxs.filter((tx) => tx.kind === 'jackpot').length, 0);
      assert.equal(
        lotoTxs.filter(
          (tx) => tx.kind === 'casino_bet' && tx.reference === 'loto' && tx.amountGNF === -100,
        ).length,
        1,
      );
      const lotoState = await call(base, 'GET', '/api/casino/loto/state');
      assert.equal(lotoState.body.upcoming.id, 'loto_20260311_1200');
      assert.equal(lotoState.body.upcoming.carryInGNF, 42);
      assert.equal(lotoState.body.upcoming.salesGNF, 100);
      assert.equal(lotoState.body.upcoming.prizePoolGNF, 92);

      // Le palmarès public couvre tous les jeux éligibles, jamais le Loto.
      const winners = await call(base, 'GET', '/api/casino/jackpot');
      assert.equal(winners.status, 200);
      const games = winners.body.winners.map((entry) => entry.game);
      assert.ok(games.includes('roulette'));
      assert.ok(games.includes('mines'));
      assert.ok(games.includes('aviator'));
      assert.ok(games.includes('virtual'));
      assert.ok(!games.includes('loto'));
      assert.equal(winners.body.winners.length, 4);
      for (const entry of winners.body.winners) {
        assert.ok(entry.name && entry.name.length <= 24);
        assert.ok(entry.prizeGNF > 0);
      }
    });
  });
}
