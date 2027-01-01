'use strict';

// Tests HTTP du Lot 3 : défis 1v1 P2P sur échecs (séquestre des mises,
// acceptation, partie imposée, règlement par le hook de fin de partie,
// nulle, annulation, expiration, compensation) et concours de pronostics
// football (création admin, inscriptions idempotentes, clôture, règlement,
// classement/départage, répartition, annulation/remboursement, audit et
// confidentialité des bulletins adverses), sur mémoire puis PostgreSQL.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-lot3';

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

async function wallet(base, user) {
  const response = await call(base, 'GET', `/api/wallet/${user.userId}`, {
    token: user.token,
  });
  assert.equal(response.status, 200, JSON.stringify(response.body));
  return response.body.balanceGNF;
}

function futureIso(minutes = 60) {
  return new Date(Date.now() + minutes * 60_000).toISOString();
}

function pastIso(minutes = 5) {
  return new Date(Date.now() - minutes * 60_000).toISOString();
}

async function waitFor(check, { timeoutMs = 3000, stepMs = 10 } = {}) {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    // eslint-disable-next-line no-await-in-loop
    const value = await check();
    if (value) return value;
    if (Date.now() >= deadline) {
      throw new Error('Délai dépassé en attendant une condition asynchrone');
    }
    // eslint-disable-next-line no-await-in-loop
    await new Promise((resolve) => setTimeout(resolve, stepMs));
  }
}

const DEFAULT_ODDS = {
  home: 1.85,
  draw: 3.4,
  away: 4.2,
  homeOrDraw: 1.25,
  homeOrAway: 1.45,
  drawOrAway: 1.7,
  over: 1.9,
  under: 1.9,
};

async function createMatch(base, overrides = {}) {
  const created = await call(base, 'POST', '/api/admin/football/matches', {
    admin: ADMIN,
    headers: { 'x-admin-actor': 'operateur-lot3' },
    body: {
      homeTeam: 'Horoya AC',
      awayTeam: 'Hafia FC',
      competition: 'Ligue 1 Guinée',
      startsAt: futureIso(180),
      totalsLine: 2.5,
      odds: { ...DEFAULT_ODDS },
      ...overrides,
    },
  });
  assert.equal(created.status, 201, JSON.stringify(created.body));
  return created.body.match;
}

function suite(name, options) {
  describe(name, () => {
    let built;
    let base;
    let alice;
    let bob;
    let carol;
    let dave;

    before(async () => {
      built = await buildServer({
        pool: options?.pool ?? null,
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
      });
      base = await listen(built.server);
      alice = await fundedUser(base, '624100001', 100000);
      bob = await fundedUser(base, '624100002', 100000);
      carol = await fundedUser(base, '624100003', 100000);
      dave = await registerUser(base, '624100004');
    });

    after(async () => stop(built));

    test('défis 1v1 : configuration, escrow, acceptation, partie et règlement', async () => {
      const anonymous = await call(base, 'GET', '/api/challenges');
      assert.equal(anonymous.status, 401);

      const config = await call(base, 'GET', '/api/challenges/config');
      assert.equal(config.status, 200);
      assert.equal(config.body.minStakeGNF, 100);
      assert.equal(config.body.maxStakeGNF, 500000);
      assert.equal(config.body.commissionBps, 500);
      assert.equal(config.body.commissionPercent, 5);
      assert.equal(config.body.openTtlMs, 24 * 60 * 60 * 1000);
      assert.equal(config.body.example.winnerPayoutGNF, 1900);

      const noKey = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        body: { stakeGNF: 1000 },
      });
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const invalidStake = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-invalid-stake' },
        body: { stakeGNF: 50 },
      });
      assert.equal(invalidStake.status, 400);
      assert.equal(invalidStake.body.code, 'invalid_stake');

      const invalidTime = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-invalid-time' },
        body: { stakeGNF: 1000, perMoveMs: 1000 },
      });
      assert.equal(invalidTime.status, 400);
      assert.equal(invalidTime.body.code, 'invalid_move_time');

      const aliceStart = await wallet(base, alice);
      const created = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-alice-1' },
        body: { stakeGNF: 1000, perMoveMs: 30000 },
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const challenge = created.body.challenge;
      assert.match(challenge.id, /^challenge_/);
      assert.equal(challenge.creatorId, alice.userId);
      assert.equal(challenge.status, 'open');
      assert.equal(challenge.stakeGNF, 1000);
      assert.equal(challenge.potGNF, 2000);
      assert.equal(challenge.commissionBps, 500);
      assert.equal(challenge.commissionGNF, 100);
      assert.equal(challenge.winnerPayoutGNF, 1900);
      assert.equal(challenge.perMoveMs, 30000);
      assert.ok(challenge.expiresAt);
      assert.equal(created.body.transaction.kind, 'challenge_escrow');
      assert.equal(created.body.transaction.amountGNF, -1000);
      assert.equal(await wallet(base, alice), aliceStart - 1000);

      const duplicate = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-alice-1' },
        body: { stakeGNF: 1000, perMoveMs: 30000 },
      });
      assert.equal(duplicate.status, 200, JSON.stringify(duplicate.body));
      assert.equal(duplicate.body.duplicated, true);
      assert.equal(duplicate.body.challenge.id, challenge.id);
      assert.equal(await wallet(base, alice), aliceStart - 1000);

      const bobList = await call(base, 'GET', '/api/challenges', {
        token: bob.token,
      });
      assert.equal(bobList.status, 200, JSON.stringify(bobList.body));
      assert.ok(bobList.body.open.some((item) => item.id === challenge.id));
      assert.ok(!bobList.body.mine.some((item) => item.id === challenge.id));
      assert.equal(bobList.body.balanceGNF, await wallet(base, bob));

      const aliceList = await call(base, 'GET', '/api/challenges', {
        token: alice.token,
      });
      assert.ok(!aliceList.body.open.some((item) => item.id === challenge.id));
      assert.ok(aliceList.body.mine.some((item) => item.id === challenge.id));

      const ownAccept = await call(
        base,
        'POST',
        `/api/challenges/${challenge.id}/accept`,
        { token: alice.token, headers: { 'idempotency-key': 'acc-own' } },
      );
      assert.equal(ownAccept.status, 409);
      assert.equal(ownAccept.body.code, 'cannot_accept_own_challenge');

      const acceptNoKey = await call(
        base,
        'POST',
        `/api/challenges/${challenge.id}/accept`,
        { token: bob.token },
      );
      assert.equal(acceptNoKey.status, 400);
      assert.equal(acceptNoKey.body.code, 'idempotency_required');

      const bobStart = await wallet(base, bob);
      const accepted = await call(
        base,
        'POST',
        `/api/challenges/${challenge.id}/accept`,
        { token: bob.token, headers: { 'idempotency-key': 'acc-bob-1' } },
      );
      assert.equal(accepted.status, 201, JSON.stringify(accepted.body));
      assert.equal(accepted.body.duplicated, false);
      assert.equal(accepted.body.challenge.status, 'playing');
      assert.equal(accepted.body.challenge.opponentId, bob.userId);
      assert.ok(accepted.body.challenge.acceptedAt);
      const gameId = accepted.body.gameId;
      assert.match(gameId, /^game_/);
      assert.equal(accepted.body.game.gameId, gameId);
      assert.equal(accepted.body.transaction.kind, 'challenge_escrow');
      assert.equal(accepted.body.transaction.amountGNF, -1000);
      assert.equal(await wallet(base, bob), bobStart - 1000);

      const session = built.games.getGame(gameId);
      assert.equal(session.players.white, alice.userId);
      assert.equal(session.players.black, bob.userId);
      assert.equal(session.perMoveMs, 30000);

      const duplicateAccept = await call(
        base,
        'POST',
        `/api/challenges/${challenge.id}/accept`,
        { token: bob.token, headers: { 'idempotency-key': 'acc-bob-1' } },
      );
      assert.equal(duplicateAccept.status, 200, JSON.stringify(duplicateAccept.body));
      assert.equal(duplicateAccept.body.duplicated, true);
      assert.equal(duplicateAccept.body.gameId, gameId);
      assert.equal(await wallet(base, bob), bobStart - 1000);

      const carolStart = await wallet(base, carol);
      const lateAccept = await call(
        base,
        'POST',
        `/api/challenges/${challenge.id}/accept`,
        { token: carol.token, headers: { 'idempotency-key': 'acc-carol-late' } },
      );
      assert.equal(lateAccept.status, 409);
      assert.equal(lateAccept.body.code, 'challenge_not_open');
      assert.equal(await wallet(base, carol), carolStart);

      // Le créateur (blancs) abandonne : l'adversaire (noirs) gagne.
      built.games.resign(gameId, alice.userId);
      await waitFor(async () => {
        const detail = await built.store.getChallenge(challenge.id);
        return detail.status === 'finished';
      });

      const detail = await call(base, 'GET', `/api/challenges/${challenge.id}`, {
        token: alice.token,
      });
      assert.equal(detail.status, 200, JSON.stringify(detail.body));
      assert.equal(detail.body.challenge.status, 'finished');
      assert.equal(detail.body.challenge.result, 'opponent_win');
      assert.equal(detail.body.challenge.winnerId, bob.userId);
      assert.equal(detail.body.challenge.payoutGNF, 1900);
      assert.equal(detail.body.challenge.commissionPaidGNF, 100);
      assert.ok(detail.body.challenge.finishedAt);
      assert.equal(await wallet(base, alice), aliceStart - 1000);
      assert.equal(await wallet(base, bob), bobStart - 1000 + 1900);

      const bobPayouts = (await built.store.listTransactions(bob.userId)).filter(
        (tx) => tx.kind === 'challenge_payout' && tx.reference === challenge.id,
      );
      assert.equal(bobPayouts.length, 1);
      assert.equal(bobPayouts[0].amountGNF, 1900);

      // Rejouer le règlement ne crédite jamais une seconde fois.
      const replay = await built.store.settleChallengeByGame({
        gameId,
        result: { status: 'whiteWins', winner: 'white' },
      });
      assert.equal(replay.duplicated, true);
      assert.equal(await wallet(base, bob), bobStart - 1000 + 1900);

      const adminList = await call(base, 'GET', '/api/admin/challenges', {
        admin: ADMIN,
      });
      assert.equal(adminList.status, 200, JSON.stringify(adminList.body));
      assert.ok(adminList.body.challenges.some((item) => item.id === challenge.id));
      const adminDetail = await call(
        base,
        'GET',
        `/api/admin/challenges/${challenge.id}`,
        { admin: ADMIN },
      );
      assert.equal(adminDetail.status, 200);
      assert.equal(adminDetail.body.challenge.id, challenge.id);
      const adminForbidden = await call(base, 'GET', '/api/admin/challenges', {
        token: alice.token,
      });
      assert.equal(adminForbidden.status, 403);

      // Victoire du créateur : 2 000 de mise, cagnotte 4 000, commission 200.
      const beforeAlice2 = await wallet(base, alice);
      const beforeBob2 = await wallet(base, bob);
      const created2 = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-alice-2' },
        body: { stakeGNF: 2000 },
      });
      assert.equal(created2.status, 201, JSON.stringify(created2.body));
      assert.equal(created2.body.challenge.perMoveMs, 60000);
      const accepted2 = await call(
        base,
        'POST',
        `/api/challenges/${created2.body.challenge.id}/accept`,
        { token: bob.token, headers: { 'idempotency-key': 'acc-bob-2' } },
      );
      assert.equal(accepted2.status, 201, JSON.stringify(accepted2.body));
      built.games.resign(accepted2.body.gameId, bob.userId);
      await waitFor(async () => {
        const item = await built.store.getChallenge(created2.body.challenge.id);
        return item.status === 'finished';
      });
      const finished2 = await call(
        base,
        'GET',
        `/api/challenges/${created2.body.challenge.id}`,
        { token: alice.token },
      );
      assert.equal(finished2.body.challenge.result, 'creator_win');
      assert.equal(finished2.body.challenge.winnerId, alice.userId);
      assert.equal(finished2.body.challenge.payoutGNF, 3800);
      assert.equal(finished2.body.challenge.commissionPaidGNF, 200);
      assert.equal(await wallet(base, alice), beforeAlice2 - 2000 + 3800);
      assert.equal(await wallet(base, bob), beforeBob2 - 2000);

      // Nulle : chacun récupère intégralement sa mise, sans commission.
      const beforeAlice3 = await wallet(base, alice);
      const beforeBob3 = await wallet(base, bob);
      const created3 = await call(base, 'POST', '/api/challenges', {
        token: bob.token,
        headers: { 'idempotency-key': 'ch-bob-draw' },
        body: { stakeGNF: 500 },
      });
      assert.equal(created3.status, 201, JSON.stringify(created3.body));
      const accepted3 = await call(
        base,
        'POST',
        `/api/challenges/${created3.body.challenge.id}/accept`,
        { token: alice.token, headers: { 'idempotency-key': 'acc-alice-draw' } },
      );
      assert.equal(accepted3.status, 201, JSON.stringify(accepted3.body));
      built.games.offerDraw(accepted3.body.gameId, bob.userId);
      built.games.respondDraw(accepted3.body.gameId, alice.userId, true);
      await waitFor(async () => {
        const item = await built.store.getChallenge(created3.body.challenge.id);
        return item.status === 'finished';
      });
      const finished3 = await call(
        base,
        'GET',
        `/api/challenges/${created3.body.challenge.id}`,
        { token: bob.token },
      );
      assert.equal(finished3.body.challenge.result, 'draw');
      assert.equal(finished3.body.challenge.payoutGNF, 1000);
      assert.equal(finished3.body.challenge.commissionPaidGNF, 0);
      assert.equal(await wallet(base, alice), beforeAlice3);
      assert.equal(await wallet(base, bob), beforeBob3);
      const refundTx = (await built.store.listTransactions(alice.userId)).filter(
        (tx) =>
          tx.kind === 'challenge_refund' &&
          tx.reference === created3.body.challenge.id,
      );
      assert.equal(refundTx.length, 1);
      assert.equal(refundTx[0].amountGNF, 500);
    });

    test('défis 1v1 : annulation, expiration, compensation et solde insuffisant', async () => {
      // Solde insuffisant : dave n'a jamais déposé.
      const daveBalance = await wallet(base, dave);
      const noFunds = await call(base, 'POST', '/api/challenges', {
        token: dave.token,
        headers: { 'idempotency-key': 'ch-dave-1' },
        body: { stakeGNF: 1000 },
      });
      assert.equal(noFunds.status, 400);
      assert.equal(noFunds.body.code, 'insufficient_funds');
      assert.equal(await wallet(base, dave), daveBalance);

      // Annulation d'un défi ouvert par son créateur.
      const beforeCancel = await wallet(base, carol);
      const created = await call(base, 'POST', '/api/challenges', {
        token: carol.token,
        headers: { 'idempotency-key': 'ch-carol-cancel' },
        body: { stakeGNF: 1500 },
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const id = created.body.challenge.id;
      assert.equal(await wallet(base, carol), beforeCancel - 1500);

      const forbiddenCancel = await call(
        base,
        'POST',
        `/api/challenges/${id}/cancel`,
        { token: bob.token },
      );
      assert.equal(forbiddenCancel.status, 403);
      assert.equal(forbiddenCancel.body.code, 'forbidden');

      const cancelled = await call(base, 'POST', `/api/challenges/${id}/cancel`, {
        token: carol.token,
      });
      assert.equal(cancelled.status, 200, JSON.stringify(cancelled.body));
      assert.equal(cancelled.body.challenge.status, 'cancelled');
      assert.equal(cancelled.body.challenge.result, 'cancelled');
      assert.equal(cancelled.body.refundedGNF, 1500);
      assert.equal(cancelled.body.transaction.kind, 'challenge_refund');
      assert.equal(cancelled.body.transaction.amountGNF, 1500);
      assert.equal(await wallet(base, carol), beforeCancel);

      const cancelAgain = await call(base, 'POST', `/api/challenges/${id}/cancel`, {
        token: carol.token,
      });
      assert.equal(cancelAgain.status, 409);
      assert.equal(cancelAgain.body.code, 'challenge_not_open');

      const bobBefore = await wallet(base, bob);
      const acceptCancelled = await call(
        base,
        'POST',
        `/api/challenges/${id}/accept`,
        { token: bob.token, headers: { 'idempotency-key': 'acc-after-cancel' } },
      );
      assert.equal(acceptCancelled.status, 409);
      assert.equal(acceptCancelled.body.code, 'challenge_not_open');
      assert.equal(await wallet(base, bob), bobBefore);

      // Un défi en cours n'est plus annulable, ni par le créateur ni par
      // l'adversaire.
      const playingCreated = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-playing-cancel' },
        body: { stakeGNF: 1000 },
      });
      assert.equal(playingCreated.status, 201, JSON.stringify(playingCreated.body));
      const playingId = playingCreated.body.challenge.id;
      const playingAccepted = await call(
        base,
        'POST',
        `/api/challenges/${playingId}/accept`,
        { token: bob.token, headers: { 'idempotency-key': 'acc-playing-cancel' } },
      );
      assert.equal(playingAccepted.status, 201, JSON.stringify(playingAccepted.body));
      const creatorCancel = await call(
        base,
        'POST',
        `/api/challenges/${playingId}/cancel`,
        { token: alice.token },
      );
      assert.equal(creatorCancel.status, 409);
      assert.equal(creatorCancel.body.code, 'challenge_not_open');
      const opponentCancel = await call(
        base,
        'POST',
        `/api/challenges/${playingId}/cancel`,
        { token: bob.token },
      );
      assert.equal(opponentCancel.status, 403);
      // Nettoyage : on termine la partie (le créateur gagne).
      built.games.resign(playingAccepted.body.gameId, bob.userId);
      await waitFor(async () => {
        const item = await built.store.getChallenge(playingId);
        return item.status === 'finished';
      });

      // Expiration automatique : rembourse le créateur une seule fois.
      const beforeExpire = await wallet(base, carol);
      const expiring = await call(base, 'POST', '/api/challenges', {
        token: carol.token,
        headers: { 'idempotency-key': 'ch-carol-expire' },
        body: { stakeGNF: 1500 },
      });
      assert.equal(expiring.status, 201, JSON.stringify(expiring.body));
      const expiringId = expiring.body.challenge.id;
      assert.equal(await wallet(base, carol), beforeExpire - 1500);
      const past = new Date(Date.now() - 60_000);
      if (built.kind === 'memory') {
        built.store.challenges.get(expiringId).expiresAt = past;
      } else {
        await built.store.pool.query(
          'update challenges set expires_at = $1 where id = $2',
          [past, expiringId],
        );
      }
      const sweep = await built.store.expireOpenChallenges();
      assert.ok(sweep.expired >= 1);
      assert.ok(sweep.refundedGNF >= 1500);
      const expiredDetail = await call(
        base,
        'GET',
        `/api/challenges/${expiringId}`,
        { token: carol.token },
      );
      assert.equal(expiredDetail.body.challenge.status, 'expired');
      assert.equal(expiredDetail.body.challenge.result, 'expired');
      assert.equal(expiredDetail.body.challenge.payoutGNF, 1500);
      assert.equal(await wallet(base, carol), beforeExpire);
      const secondSweep = await built.store.expireOpenChallenges();
      assert.equal(secondSweep.expired, 0);
      assert.equal(secondSweep.refundedGNF, 0);
      assert.equal(await wallet(base, carol), beforeExpire);

      // Compensation : la partie d'échecs ne peut pas démarrer, les deux
      // mises sont rendues et le défi est annulé.
      const beforeAlice = await wallet(base, alice);
      const beforeBob = await wallet(base, bob);
      const compCreated = await call(base, 'POST', '/api/challenges', {
        token: alice.token,
        headers: { 'idempotency-key': 'ch-comp-create' },
        body: { stakeGNF: 1000 },
      });
      assert.equal(compCreated.status, 201, JSON.stringify(compCreated.body));
      const originalCreateGame = built.games.createGame;
      built.games.createGame = () => {
        throw new Error('panne simulée du gestionnaire de parties');
      };
      let compAccept;
      try {
        compAccept = await call(
          base,
          'POST',
          `/api/challenges/${compCreated.body.challenge.id}/accept`,
          { token: bob.token, headers: { 'idempotency-key': 'acc-comp-bob' } },
        );
      } finally {
        built.games.createGame = originalCreateGame;
      }
      assert.equal(compAccept.status, 503, JSON.stringify(compAccept.body));
      assert.equal(compAccept.body.code, 'challenge_game_failed');
      assert.equal(await wallet(base, alice), beforeAlice);
      assert.equal(await wallet(base, bob), beforeBob);
      const compDetail = await call(
        base,
        'GET',
        `/api/challenges/${compCreated.body.challenge.id}`,
        { token: alice.token },
      );
      assert.equal(compDetail.body.challenge.status, 'cancelled');
      assert.equal(compDetail.body.challenge.result, 'cancelled');
      const compRefunds = (await built.store.listTransactions(bob.userId)).filter(
        (tx) =>
          tx.kind === 'challenge_refund' &&
          tx.reference === compCreated.body.challenge.id,
      );
      assert.equal(compRefunds.length, 1);
      assert.equal(compRefunds[0].amountGNF, 1000);
    });

    test('pronostics : création admin, inscriptions idempotentes, clôture et règlement', async () => {
      const publicConfig = await call(base, 'GET', '/api/pronostics/config');
      assert.equal(publicConfig.status, 200);
      assert.equal(publicConfig.body.minMatches, 1);
      assert.equal(publicConfig.body.maxMatches, 20);
      assert.equal(publicConfig.body.pointsPerExact, 3);

      const m1 = await createMatch(base, {
        homeTeam: 'Horoya AC',
        awayTeam: 'Hafia FC',
        startsAt: futureIso(180),
      });
      const m2 = await createMatch(base, {
        homeTeam: 'AS Kaloum',
        awayTeam: 'CIK',
        startsAt: futureIso(190),
      });
      const m3 = await createMatch(base, {
        homeTeam: 'Wakriya AC',
        awayTeam: 'Diamond',
        startsAt: futureIso(200),
      });
      const m4 = await createMatch(base, {
        homeTeam: 'Milo FC',
        awayTeam: 'Santoba',
        startsAt: futureIso(210),
      });

      const basePayload = {
        title: 'Pronostics du week-end',
        description: 'Quatre matchs de la Ligue 1 guinéenne.',
        entryFeeGnf: 1000,
        prizePoolGnf: 5000,
        closesAt: futureIso(60),
        matchIds: [m1.id, m2.id, m3.id, m4.id],
      };

      const nonAdmin = await call(base, 'POST', '/api/admin/pronostics', {
        token: alice.token,
        body: basePayload,
      });
      assert.equal(nonAdmin.status, 403);

      const pastClose = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: { ...basePayload, closesAt: pastIso(1) },
      });
      assert.equal(pastClose.status, 400);
      assert.equal(pastClose.body.code, 'invalid_closes_at');

      const unknownMatch = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: { ...basePayload, matchIds: ['match_inconnu'] },
      });
      assert.equal(unknownMatch.status, 404);
      assert.equal(unknownMatch.body.code, 'match_not_found');

      const startsTooEarly = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: { ...basePayload, closesAt: futureIso(240), matchIds: [m1.id] },
      });
      assert.equal(startsTooEarly.status, 400);
      assert.equal(startsTooEarly.body.code, 'invalid_match');

      const duplicateMatch = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: { ...basePayload, matchIds: [m1.id, m1.id] },
      });
      assert.equal(duplicateMatch.status, 400);
      assert.equal(duplicateMatch.body.code, 'duplicate_match');

      const created = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: basePayload,
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const contest = created.body.contest;
      assert.match(contest.id, /^pronostic_/);
      assert.equal(contest.status, 'open');
      assert.equal(contest.entriesCount, 0);
      assert.equal(contest.entryFeeGnf, 1000);
      assert.equal(contest.prizePoolGnf, 5000);
      assert.equal(contest.matches.length, 4);
      assert.equal(contest.matches[0].id, m1.id);

      const list = await call(base, 'GET', '/api/pronostics');
      assert.equal(list.status, 200, JSON.stringify(list.body));
      assert.ok(list.body.contests.some((item) => item.id === contest.id));

      const anonymousDetail = await call(
        base,
        'GET',
        `/api/pronostics/${contest.id}`,
      );
      assert.equal(anonymousDetail.status, 200);
      assert.equal(anonymousDetail.body.myEntry, null);
      assert.deepEqual(anonymousDetail.body.leaderboard, []);

      const noKey = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          body: {
            predictions: {
              [m1.id]: 'home',
              [m2.id]: 'draw',
              [m3.id]: 'home',
              [m4.id]: 'home',
            },
          },
        },
      );
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const incomplete = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-incomplete' },
          body: {
            predictions: { [m1.id]: 'home', [m2.id]: 'draw', [m3.id]: 'home' },
          },
        },
      );
      assert.equal(incomplete.status, 400);
      assert.equal(incomplete.body.code, 'invalid_predictions');

      const alicePredictions = {
        [m1.id]: 'home',
        [m2.id]: 'draw',
        [m3.id]: 'home',
        [m4.id]: 'home',
      };
      const bobPredictions = {
        [m1.id]: 'home',
        [m2.id]: 'draw',
        [m3.id]: 'home',
        [m4.id]: 'away',
      };
      const carolPredictions = {
        [m1.id]: 'home',
        [m2.id]: 'home',
        [m3.id]: 'home',
        [m4.id]: 'draw',
      };

      const beforeAlice = await wallet(base, alice);
      const aliceEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-1' },
          body: { predictions: alicePredictions },
        },
      );
      assert.equal(aliceEntry.status, 201, JSON.stringify(aliceEntry.body));
      assert.equal(aliceEntry.body.duplicated, false);
      assert.equal(aliceEntry.body.entry.contestId, contest.id);
      assert.deepEqual(aliceEntry.body.entry.predictions, alicePredictions);
      assert.equal(aliceEntry.body.entry.points, 0);
      assert.equal(aliceEntry.body.entry.rank, null);
      assert.equal(aliceEntry.body.transaction.kind, 'pronostic_entry');
      assert.equal(aliceEntry.body.transaction.amountGNF, -1000);
      assert.equal(aliceEntry.body.contest.prizePoolGnf, 6000);
      assert.equal(aliceEntry.body.contest.entriesCount, 1);
      assert.equal(await wallet(base, alice), beforeAlice - 1000);

      const duplicateEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-1' },
          body: { predictions: alicePredictions },
        },
      );
      assert.equal(duplicateEntry.status, 200, JSON.stringify(duplicateEntry.body));
      assert.equal(duplicateEntry.body.duplicated, true);
      assert.equal(duplicateEntry.body.entry.id, aliceEntry.body.entry.id);
      assert.equal(duplicateEntry.body.contest.prizePoolGnf, 6000);
      assert.equal(duplicateEntry.body.contest.entriesCount, 1);
      assert.equal(await wallet(base, alice), beforeAlice - 1000);

      const secondAttempt = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-2' },
          body: { predictions: alicePredictions },
        },
      );
      assert.equal(secondAttempt.status, 409);
      assert.equal(secondAttempt.body.code, 'already_entered');
      assert.equal(await wallet(base, alice), beforeAlice - 1000);

      const beforeBob = await wallet(base, bob);
      const bobEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: bob.token,
          headers: { 'idempotency-key': 'pr-bob-1' },
          body: { predictions: bobPredictions },
        },
      );
      assert.equal(bobEntry.status, 201, JSON.stringify(bobEntry.body));
      assert.equal(bobEntry.body.contest.prizePoolGnf, 7000);
      assert.equal(bobEntry.body.contest.entriesCount, 2);
      assert.equal(await wallet(base, bob), beforeBob - 1000);

      const beforeCarol = await wallet(base, carol);
      const carolEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: carol.token,
          headers: { 'idempotency-key': 'pr-carol-1' },
          body: { predictions: carolPredictions },
        },
      );
      assert.equal(carolEntry.status, 201, JSON.stringify(carolEntry.body));
      assert.equal(carolEntry.body.contest.prizePoolGnf, 8000);
      assert.equal(carolEntry.body.contest.entriesCount, 3);
      assert.equal(await wallet(base, carol), beforeCarol - 1000);

      // Avant règlement, chaque joueur ne voit que son propre bulletin.
      const bobDetail = await call(base, 'GET', `/api/pronostics/${contest.id}`, {
        token: bob.token,
      });
      assert.equal(bobDetail.status, 200);
      assert.equal(bobDetail.body.myEntry.userId, bob.userId);
      assert.deepEqual(bobDetail.body.myEntry.predictions, bobPredictions);
      assert.deepEqual(bobDetail.body.leaderboard, []);
      const bobView = JSON.stringify(bobDetail.body);
      assert.ok(!bobView.includes(alice.userId));
      assert.ok(!bobView.includes(carol.userId));

      const mine = await call(base, 'GET', '/api/pronostics/mine', {
        token: alice.token,
      });
      assert.equal(mine.status, 200, JSON.stringify(mine.body));
      const mineEntry = mine.body.entries.find(
        (item) => item.contestId === contest.id,
      );
      assert.ok(mineEntry);
      assert.equal(mineEntry.contestStatus, 'open');
      assert.equal(mineEntry.contestTitle, 'Pronostics du week-end');

      const adminDetail = await call(
        base,
        'GET',
        `/api/admin/pronostics/${contest.id}`,
        { admin: ADMIN },
      );
      assert.equal(adminDetail.status, 200, JSON.stringify(adminDetail.body));
      assert.equal(adminDetail.body.entries.length, 3);
      assert.ok(adminDetail.body.entries.every((entry) => 'phone' in entry));

      const tooEarlySettle = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/settle`,
        { admin: ADMIN },
      );
      assert.equal(tooEarlySettle.status, 409);
      assert.equal(tooEarlySettle.body.code, 'contest_not_closed');

      const closed = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/close`,
        { admin: ADMIN },
      );
      assert.equal(closed.status, 200, JSON.stringify(closed.body));
      assert.equal(closed.body.duplicated, false);
      assert.equal(closed.body.contest.status, 'closed');
      const closedAgain = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/close`,
        { admin: ADMIN },
      );
      assert.equal(closedAgain.status, 200);
      assert.equal(closedAgain.body.duplicated, true);

      const lateEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-late' },
          body: { predictions: alicePredictions },
        },
      );
      assert.equal(lateEntry.status, 409);
      assert.equal(lateEntry.body.code, 'contest_closed');

      // La clôture manuelle ne permet pas de régler avant l'heure de clôture.
      if (built.kind === 'memory') {
        built.store.pronosticContests.get(contest.id).closesAt = new Date(
          Date.now() - 60_000,
        );
      } else {
        await built.store.pool.query(
          'update pronostic_contests set closes_at = $1 where id = $2',
          [new Date(Date.now() - 60_000), contest.id],
        );
      }

      const unresolved = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/settle`,
        { admin: ADMIN },
      );
      assert.equal(unresolved.status, 409);
      assert.equal(unresolved.body.code, 'matches_not_settled');

      const settleMatch = async (matchId, homeGoals, awayGoals) => {
        const response = await call(
          base,
          'POST',
          `/api/admin/football/matches/${matchId}/settle`,
          { admin: ADMIN, body: { homeGoals, awayGoals } },
        );
        assert.equal(response.status, 200, JSON.stringify(response.body));
      };
      await settleMatch(m1.id, 2, 1); // domicile
      await settleMatch(m2.id, 1, 1); // nul
      await settleMatch(m3.id, 2, 0); // domicile
      const cancelledMatch = await call(
        base,
        'POST',
        `/api/admin/football/matches/${m4.id}/cancel`,
        { admin: ADMIN, body: { reason: 'Match reporté' } },
      );
      assert.equal(cancelledMatch.status, 200, JSON.stringify(cancelledMatch.body));

      const beforeAliceSettle = await wallet(base, alice);
      const beforeBobSettle = await wallet(base, bob);
      const beforeCarolSettle = await wallet(base, carol);
      const settled = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/settle`,
        { admin: ADMIN },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      assert.equal(settled.body.contest.status, 'settled');
      assert.equal(settled.body.contest.entriesCount, 3);
      assert.equal(settled.body.prizePoolGNF, 8000);
      assert.equal(settled.body.totalPaidGNF, 8000);
      assert.deepEqual(
        settled.body.payouts.map((payout) => [
          payout.userId,
          payout.rank,
          payout.amountGNF,
        ]),
        [
          [alice.userId, 1, 4000],
          [bob.userId, 2, 2400],
          [carol.userId, 3, 1600],
        ],
      );
      assert.equal(await wallet(base, alice), beforeAliceSettle + 4000);
      assert.equal(await wallet(base, bob), beforeBobSettle + 2400);
      assert.equal(await wallet(base, carol), beforeCarolSettle + 1600);

      for (const [user, amount] of [
        [alice, 4000],
        [bob, 2400],
        [carol, 1600],
      ]) {
        const prizes = (await built.store.listTransactions(user.userId)).filter(
          (tx) => tx.kind === 'pronostic_prize' && tx.reference === contest.id,
        );
        assert.equal(prizes.length, 1);
        assert.equal(prizes[0].amountGNF, amount);
      }

      const settledDetail = await call(
        base,
        'GET',
        `/api/pronostics/${contest.id}`,
      );
      assert.equal(settledDetail.status, 200);
      const leaderboard = settledDetail.body.leaderboard;
      assert.equal(leaderboard.length, 3);
      assert.deepEqual(
        leaderboard.map((entry) => [
          entry.userId,
          entry.rank,
          entry.points,
          entry.correctCount,
          entry.payoutGNF,
        ]),
        [
          [alice.userId, 1, 9, 3, 4000],
          [bob.userId, 2, 9, 3, 2400],
          [carol.userId, 3, 6, 2, 1600],
        ],
      );
      assert.ok(leaderboard.every((entry) => !('phone' in entry)));
      assert.ok(leaderboard.every((entry) => !('transactionId' in entry)));

      const mineSettled = await call(base, 'GET', '/api/pronostics/mine', {
        token: alice.token,
      });
      const aliceMine = mineSettled.body.entries.find(
        (item) => item.contestId === contest.id,
      );
      assert.equal(aliceMine.contestStatus, 'settled');
      assert.equal(aliceMine.rank, 1);
      assert.equal(aliceMine.points, 9);
      assert.equal(aliceMine.payoutGNF, 4000);

      const settleAgain = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/settle`,
        { admin: ADMIN },
      );
      assert.equal(settleAgain.status, 409);
      assert.equal(settleAgain.body.code, 'contest_settled');
      assert.equal(await wallet(base, alice), beforeAliceSettle + 4000);
      const cancelSettled = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/cancel`,
        { admin: ADMIN },
      );
      assert.equal(cancelSettled.status, 409);
      assert.equal(cancelSettled.body.code, 'contest_settled');

      for (const action of ['pronostic.create', 'pronostic.close', 'pronostic.settle']) {
        // eslint-disable-next-line no-await-in-loop
        const audit = await call(
          base,
          'GET',
          `/api/admin/audit?action=${action}&targetId=${encodeURIComponent(contest.id)}`,
          { admin: ADMIN },
        );
        assert.equal(audit.status, 200, JSON.stringify(audit.body));
        assert.ok(audit.body.entries.length >= 1, action);
      }
    });

    test('pronostics : annulation, remboursement, concours gratuit et clôture planifiée', async () => {
      const m5 = await createMatch(base, {
        homeTeam: 'CIK',
        awayTeam: 'Loubha',
        startsAt: futureIso(320),
      });
      const m6 = await createMatch(base, {
        homeTeam: 'Fello Star',
        awayTeam: 'Espérance',
        startsAt: futureIso(330),
      });

      const created = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: {
          title: 'Duo de la semaine',
          entryFeeGnf: 500,
          prizePoolGnf: 1000,
          closesAt: futureIso(60),
          matchIds: [m5.id, m6.id],
        },
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const contest = created.body.contest;
      assert.equal(contest.description, '');

      const predictions = { [m5.id]: 'home', [m6.id]: 'draw' };

      // Réutiliser une clé d'idempotence d'un autre concours est refusé.
      const crossKey = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-alice-1' },
          body: { predictions },
        },
      );
      assert.equal(crossKey.status, 409);
      assert.equal(crossKey.body.code, 'idempotency_conflict');

      const beforeAlice = await wallet(base, alice);
      const beforeBob = await wallet(base, bob);
      const aliceEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr2-alice' },
          body: { predictions },
        },
      );
      assert.equal(aliceEntry.status, 201, JSON.stringify(aliceEntry.body));
      assert.equal(aliceEntry.body.contest.prizePoolGnf, 1500);
      const bobEntry = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: bob.token,
          headers: { 'idempotency-key': 'pr2-bob' },
          body: { predictions },
        },
      );
      assert.equal(bobEntry.status, 201, JSON.stringify(bobEntry.body));
      assert.equal(bobEntry.body.contest.prizePoolGnf, 2000);
      assert.equal(await wallet(base, alice), beforeAlice - 500);
      assert.equal(await wallet(base, bob), beforeBob - 500);

      const cancelled = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/cancel`,
        { admin: ADMIN },
      );
      assert.equal(cancelled.status, 200, JSON.stringify(cancelled.body));
      assert.equal(cancelled.body.contest.status, 'cancelled');
      assert.equal(cancelled.body.refunds.length, 2);
      assert.equal(cancelled.body.refundedGNF, 1000);
      assert.equal(await wallet(base, alice), beforeAlice);
      assert.equal(await wallet(base, bob), beforeBob);
      for (const user of [alice, bob]) {
        const refunds = (await built.store.listTransactions(user.userId)).filter(
          (tx) => tx.kind === 'pronostic_refund' && tx.reference === contest.id,
        );
        assert.equal(refunds.length, 1);
        assert.equal(refunds[0].amountGNF, 500);
      }

      const cancelAgain = await call(
        base,
        'POST',
        `/api/admin/pronostics/${contest.id}/cancel`,
        { admin: ADMIN },
      );
      assert.equal(cancelAgain.status, 409);
      assert.equal(cancelAgain.body.code, 'contest_cancelled');

      const enterCancelled = await call(
        base,
        'POST',
        `/api/pronostics/${contest.id}/entries`,
        {
          token: carol.token,
          headers: { 'idempotency-key': 'pr2-carol' },
          body: { predictions },
        },
      );
      assert.equal(enterCancelled.status, 409);
      assert.equal(enterCancelled.body.code, 'contest_closed');

      const publicList = await call(base, 'GET', '/api/pronostics');
      assert.equal(publicList.status, 200);
      assert.ok(
        publicList.body.contests.every((item) => item.status !== 'cancelled'),
      );
      const cancelledList = await call(
        base,
        'GET',
        '/api/pronostics?status=cancelled',
      );
      assert.ok(
        cancelledList.body.contests.some((item) => item.id === contest.id),
      );
      const adminList = await call(base, 'GET', '/api/admin/pronostics', {
        admin: ADMIN,
      });
      assert.ok(adminList.body.contests.some((item) => item.id === contest.id));
      const adminAudit = await call(
        base,
        'GET',
        `/api/admin/audit?action=pronostic.cancel&targetId=${encodeURIComponent(contest.id)}`,
        { admin: ADMIN },
      );
      assert.ok(adminAudit.body.entries.length >= 1);

      // Concours gratuit : aucun mouvement de portefeuille.
      const free = await call(base, 'POST', '/api/admin/pronostics', {
        admin: ADMIN,
        body: {
          title: 'Concours gratuit',
          description: 'Démonstration sans frais.',
          entryFeeGnf: 0,
          prizePoolGnf: 0,
          closesAt: futureIso(30),
          matchIds: [m5.id],
        },
      });
      assert.equal(free.status, 201, JSON.stringify(free.body));
      const freeContest = free.body.contest;
      const beforeFree = await wallet(base, alice);
      const freeEntry = await call(
        base,
        'POST',
        `/api/pronostics/${freeContest.id}/entries`,
        {
          token: alice.token,
          headers: { 'idempotency-key': 'pr-free-alice' },
          body: { predictions: { [m5.id]: 'away' } },
        },
      );
      assert.equal(freeEntry.status, 201, JSON.stringify(freeEntry.body));
      assert.equal(freeEntry.body.transaction, null);
      assert.equal(freeEntry.body.contest.prizePoolGnf, 0);
      assert.equal(freeEntry.body.contest.entriesCount, 1);
      assert.equal(await wallet(base, alice), beforeFree);

      const freeMine = await call(base, 'GET', '/api/pronostics/mine', {
        token: alice.token,
      });
      const freeMineEntry = freeMine.body.entries.find(
        (item) => item.contestId === freeContest.id,
      );
      assert.ok(freeMineEntry);
      assert.equal(freeMineEntry.contestStatus, 'open');

      // Clôture planifiée par le balayage : le statut devient `closed`.
      if (built.kind === 'memory') {
        built.store.pronosticContests.get(freeContest.id).closesAt = new Date(
          Date.now() - 60_000,
        );
      } else {
        await built.store.pool.query(
          'update pronostic_contests set closes_at = $1 where id = $2',
          [new Date(Date.now() - 60_000), freeContest.id],
        );
      }
      const sweep = await built.store.closeDuePronosticContests();
      assert.ok(sweep.closed >= 1);
      const freeDetail = await call(
        base,
        'GET',
        `/api/pronostics/${freeContest.id}`,
      );
      assert.equal(freeDetail.body.contest.status, 'closed');
      const freeLate = await call(
        base,
        'POST',
        `/api/pronostics/${freeContest.id}/entries`,
        {
          token: bob.token,
          headers: { 'idempotency-key': 'pr-free-bob' },
          body: { predictions: { [m5.id]: 'home' } },
        },
      );
      assert.equal(freeLate.status, 409);
      assert.equal(freeLate.body.code, 'contest_closed');

      const unknown = await call(base, 'GET', '/api/pronostics/pronostic_inconnu');
      assert.equal(unknown.status, 404);
      assert.equal(unknown.body.code, 'contest_not_found');
      const unknownAdmin = await call(
        base,
        'GET',
        '/api/admin/pronostics/pronostic_inconnu',
        { admin: ADMIN },
      );
      assert.equal(unknownAdmin.status, 404);
      assert.equal(unknownAdmin.body.code, 'contest_not_found');
    });
  });
}

suite('Lot 3 - stockage en mémoire');
suite('Lot 3 - stockage PostgreSQL (pg-mem)', { pool: createPgMemPool() });
