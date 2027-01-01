'use strict';

// Règles pures du Lot 3 : défis 1v1 (commission, cagnotte, expiration) et
// concours de pronostics (validation, points, classement, répartition).

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const challenges = require('../src/challenges');
const pronostics = require('../src/pronostics');

describe('Lot 3 — règles des défis 1v1', () => {
  test('commission serveur bornée et cagnotte exacte', () => {
    assert.equal(challenges.resolveCommissionBps(undefined), 500);
    assert.equal(challenges.resolveCommissionBps(''), 500);
    assert.equal(challenges.resolveCommissionBps(0), 0);
    assert.equal(challenges.resolveCommissionBps('1000'), 1000);
    assert.equal(challenges.resolveCommissionBps(2000), 2000);
    assert.equal(challenges.resolveCommissionBps(-1), 500);
    assert.equal(challenges.resolveCommissionBps(2001), 500);
    assert.equal(challenges.resolveCommissionBps(12.5), 500);
    assert.equal(challenges.resolveCommissionBps('sornette'), 500);

    assert.equal(challenges.potGNF(1000), 2000);
    assert.equal(challenges.commissionGNF(1000, 500), 100);
    assert.equal(challenges.winnerPayoutGNF(1000, 500), 1900);
    assert.equal(challenges.commissionGNF(101, 500), 10);
    assert.equal(challenges.winnerPayoutGNF(101, 500), 192);
    assert.equal(challenges.commissionGNF(500, 0), 0);
    assert.equal(challenges.winnerPayoutGNF(500, 0), 1000);
    assert.equal(challenges.commissionGNF(500, 99999), 200);
  });

  test('validation de la mise et du temps par coup', () => {
    assert.equal(challenges.validateStakeGNF(100), 100);
    assert.equal(challenges.validateStakeGNF('500000'), 500000);
    for (const invalid of [99, 0, -100, 500001, 100.5, 'abc', null, undefined]) {
      assert.throws(() => challenges.validateStakeGNF(invalid), {
        code: 'invalid_stake',
      });
    }

    assert.equal(challenges.validatePerMoveMs(undefined), 60000);
    assert.equal(challenges.validatePerMoveMs(5000), 5000);
    assert.equal(challenges.validatePerMoveMs(600000), 600000);
    for (const invalid of [4999, 600001, 1000.5, 'vite']) {
      assert.throws(() => challenges.validatePerMoveMs(invalid), {
        code: 'invalid_move_time',
      });
    }
  });

  test('expiration et résultat d’une partie', () => {
    const now = Date.parse('2026-12-20T10:00:00.000Z');
    const expiresAt = challenges.openExpiresAt(now);
    assert.equal(expiresAt.toISOString(), '2026-12-21T10:00:00.000Z');
    assert.equal(
      challenges.isExpired({ expiresAt }, now + challenges.CHALLENGE_OPEN_TTL_MS - 1),
      false,
    );
    assert.equal(
      challenges.isExpired({ expiresAt }, now + challenges.CHALLENGE_OPEN_TTL_MS),
      true,
    );
    assert.equal(challenges.isExpired({ expiresAt: null }, now), false);

    const challenge = { creatorId: 'alice', opponentId: 'bob' };
    assert.deepEqual(
      challenges.resultForGame({ status: 'whiteWins', winner: 'white' }, challenge),
      { result: 'creator_win', winnerId: 'alice' },
    );
    assert.deepEqual(
      challenges.resultForGame({ status: 'blackWins', winner: 'black' }, challenge),
      { result: 'opponent_win', winnerId: 'bob' },
    );
    assert.deepEqual(
      challenges.resultForGame({ status: 'draw', winner: null }, challenge),
      { result: 'draw', winnerId: null },
    );
  });

  test('configuration publique et sérialisation', () => {
    const now = Date.parse('2026-12-20T10:00:00.000Z');
    const config = challenges.publicConfig({ commissionBps: 500, now });
    assert.equal(config.minStakeGNF, 100);
    assert.equal(config.maxStakeGNF, 500000);
    assert.equal(config.commissionBps, 500);
    assert.equal(config.commissionPercent, 5);
    assert.equal(config.example.stakeGNF, 1000);
    assert.equal(config.example.potGNF, 2000);
    assert.equal(config.example.commissionGNF, 100);
    assert.equal(config.example.winnerPayoutGNF, 1900);
    assert.equal(config.openTtlMs, 24 * 60 * 60 * 1000);

    const view = challenges.serializeChallenge({
      id: 'challenge_1',
      creatorId: 'alice',
      creatorName: 'Alice',
      opponentId: 'bob',
      opponentName: 'Bob',
      winnerId: null,
      winnerName: null,
      stakeGNF: 1000,
      commissionBps: 500,
      perMoveMs: 30000,
      status: 'playing',
      gameId: 'game_1',
      result: null,
      payoutGNF: 0,
      commissionGNF: 0,
      createdAt: new Date('2026-12-20T10:00:00.000Z'),
      acceptedAt: new Date('2026-12-20T10:01:00.000Z'),
      finishedAt: null,
      expiresAt: new Date('2026-12-21T10:00:00.000Z'),
    });
    assert.equal(view.potGNF, 2000);
    assert.equal(view.commissionGNF, 100);
    assert.equal(view.winnerPayoutGNF, 1900);
    assert.equal(view.createdAt, '2026-12-20T10:00:00.000Z');
    assert.equal(view.gameId, 'game_1');
  });
});

describe('Lot 3 — règles des concours de pronostics', () => {
  const now = Date.parse('2026-12-20T10:00:00.000Z');
  const future = (minutes) =>
    new Date(now + minutes * 60_000).toISOString();

  test('validation de la saisie administrateur', () => {
    const input = {
      title: '  Pronostics   du week-end  ',
      description: '  Trois matchs à pronostiquer.  ',
      entryFeeGnf: 1000,
      prizePoolGnf: 5000,
      closesAt: future(60),
      matchIds: ['m1', 'm2'],
    };
    const fields = pronostics.validateContestInput(input, { now });
    assert.equal(fields.title, 'Pronostics du week-end');
    assert.equal(fields.description, 'Trois matchs à pronostiquer.');
    assert.equal(fields.entryFeeGnf, 1000);
    assert.equal(fields.prizePoolGnf, 5000);
    assert.deepEqual(fields.matchIds, ['m1', 'm2']);

    const viaMatches = pronostics.validateContestInput(
      { ...input, matchIds: undefined, matches: [{ matchId: 'm1' }, { id: 'm2' }] },
      { now },
    );
    assert.deepEqual(viaMatches.matchIds, ['m1', 'm2']);

    assert.throws(
      () => pronostics.validateContestInput({ ...input, title: 'ab' }, { now }),
      { code: 'invalid_title' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput(
          { ...input, description: 'x'.repeat(301) },
          { now },
        ),
      { code: 'invalid_description' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput({ ...input, closesAt: future(-1) }, { now }),
      { code: 'invalid_closes_at' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput(
          { ...input, entryFeeGnf: 100001 },
          { now },
        ),
      { code: 'invalid_entry_fee' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput(
          { ...input, prizePoolGnf: -1 },
          { now },
        ),
      { code: 'invalid_prize_pool' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput(
          { ...input, matchIds: ['m1', 'm1'] },
          { now },
        ),
      { code: 'duplicate_match' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput({ ...input, matchIds: [] }, { now }),
      { code: 'invalid_matches' },
    );
    assert.throws(
      () =>
        pronostics.validateContestInput(
          { ...input, matchIds: Array.from({ length: 21 }, (_, i) => `m${i}`) },
          { now },
        ),
      { code: 'invalid_matches' },
    );
  });

  test('validation des pronostics 1/X/2', () => {
    const matchIds = ['m1', 'm2'];
    const normalized = pronostics.validatePredictions(
      { m1: 'home', m2: 'draw' },
      matchIds,
    );
    assert.deepEqual(normalized, { m1: 'home', m2: 'draw' });

    for (const invalid of [
      { m1: 'home' },
      { m1: 'home', m2: 'draw', m3: 'away' },
      { m1: 'home', m2: 'homeWin' },
      null,
      [],
    ]) {
      assert.throws(
        () => pronostics.validatePredictions(invalid, matchIds),
        { code: 'invalid_predictions' },
      );
    }
  });

  test('points, matchs annulés et classement avec départage', () => {
    assert.equal(pronostics.matchOutcome({ homeGoals: 2, awayGoals: 1 }), 'home');
    assert.equal(pronostics.matchOutcome({ homeGoals: 1, awayGoals: 1 }), 'draw');
    assert.equal(pronostics.matchOutcome({ homeGoals: 0, awayGoals: 3 }), 'away');
    assert.equal(pronostics.matchOutcome(null), null);

    const results = [
      { id: 'm1', status: 'settled', score: { homeGoals: 2, awayGoals: 1 } },
      { id: 'm2', status: 'settled', score: { homeGoals: 1, awayGoals: 1 } },
      { id: 'm3', status: 'cancelled', score: null },
      { id: 'm4', status: 'open', score: { homeGoals: 3, awayGoals: 0 } },
    ];
    assert.deepEqual(
      pronostics.scoreEntry({ m1: 'home', m2: 'draw', m3: 'home', m4: 'home' }, results),
      { correctCount: 2, points: 6 },
    );

    const ranked = pronostics.rankEntries(
      [
        {
          id: 'e3',
          userId: 'carol',
          predictions: { m1: 'home', m2: 'home' },
          createdAt: new Date('2026-12-20T10:00:00.000Z'),
        },
        {
          id: 'e2',
          userId: 'bob',
          predictions: { m1: 'away', m2: 'draw' },
          createdAt: new Date('2026-12-20T10:01:00.000Z'),
        },
        {
          id: 'e1',
          userId: 'alice',
          predictions: { m1: 'home', m2: 'draw' },
          createdAt: new Date('2026-12-20T10:02:00.000Z'),
        },
        {
          id: 'e4',
          userId: 'dave',
          predictions: { m1: 'away', m2: 'home' },
          createdAt: new Date('2026-12-20T10:03:00.000Z'),
        },
      ],
      results,
    );
    assert.deepEqual(
      ranked.map((entry) => [entry.userId, entry.points, entry.rank]),
      [
        ['alice', 6, 1],
        ['carol', 3, 2],
        ['bob', 3, 3],
        ['dave', 0, 4],
      ],
    );
  });

  test('répartition de la dotation et arrondis', () => {
    const entries = (count) =>
      Array.from({ length: count }, (_, index) => ({
        id: `e${index + 1}`,
        userId: `u${index + 1}`,
        rank: index + 1,
      }));

    const one = pronostics.computePayouts(1001, entries(1));
    assert.deepEqual(
      one.map((item) => [item.userId, item.amountGNF]),
      [['u1', 1001]],
    );

    const two = pronostics.computePayouts(1001, entries(2));
    assert.deepEqual(
      two.map((item) => [item.userId, item.amountGNF]),
      [
        ['u1', 601],
        ['u2', 400],
      ],
    );
    assert.equal(
      two.reduce((sum, item) => sum + item.amountGNF, 0),
      1001,
    );

    const three = pronostics.computePayouts(1001, entries(5));
    assert.deepEqual(
      three.map((item) => [item.userId, item.amountGNF]),
      [
        ['u1', 501],
        ['u2', 300],
        ['u3', 200],
      ],
    );
    assert.equal(
      three.reduce((sum, item) => sum + item.amountGNF, 0),
      1001,
    );

    assert.deepEqual(pronostics.computePayouts(0, entries(3)), []);
    assert.deepEqual(pronostics.computePayouts(1000, []), []);
  });

  test('configuration publique', () => {
    const config = pronostics.publicConfig();
    assert.equal(config.minMatches, 1);
    assert.equal(config.maxMatches, 20);
    assert.equal(config.pointsPerExact, 3);
    assert.deepEqual(config.selections, ['home', 'draw', 'away']);
    assert.deepEqual(config.payoutSharesBps[3], [5000, 3000, 2000]);
    assert.deepEqual(config.statuses, ['open', 'closed', 'settled', 'cancelled']);
  });
});
