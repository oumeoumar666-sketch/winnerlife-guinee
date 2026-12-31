'use strict';

// Tests HTTP des jeux de casino. La même suite tourne sur le stockage mémoire
// et sur PostgreSQL (pg-mem), car le débit/crédit doit être atomique dans les
// deux implémentations.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-casino';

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
  assert.equal(confirmed.body.newBalanceGNF, amount);
  return user;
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

    test('la configuration du casino est publique et les courses ont disparu', async () => {
      const config = await call(base, 'GET', '/api/casino/config');
      assert.equal(config.status, 200);
      assert.equal(config.body.success, true);
      assert.equal(config.body.minBetGNF, 100);
      assert.equal(config.body.maxBetGNF, 500000);
      assert.equal(config.body.racing, undefined);

      const events = await call(base, 'GET', '/api/casino/racing/events');
      assert.equal(events.status, 404);
      const bet = await call(base, 'POST', '/api/casino/racing/bet', {
        body: {
          eventType: 'f1',
          participantId: 'f1_1',
          amountGNF: 1000,
        },
      });
      assert.equal(bet.status, 404);
    });

    test('refuse un pari sans authentification', async () => {
      const response = await call(base, 'POST', '/api/casino/roulette/bet', {
        body: { betType: 'red', amountGNF: 1000 },
      });
      assert.equal(response.status, 401);
      assert.equal(response.body.code, 'unauthorized');
    });

    test('roulette : débite la mise, crédite le gain et reste idempotente', async () => {
      const user = await fundedUser(base, '623100001');
      const key = 'roulette-test-1';
      const first = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': key },
        body: { betType: 'red', amountGNF: 1000 },
      });
      assert.equal(first.status, 200, JSON.stringify(first.body));
      assert.equal(first.body.success, true);
      assert.equal(first.body.game, 'roulette');
      assert.ok(Number.isInteger(first.body.number));
      assert.ok(first.body.number >= 0 && first.body.number <= 36);
      assert.equal(first.body.stakeGNF, 1000);
      const expectedPayout = first.body.color === 'red' ? 2000 : 0;
      assert.equal(first.body.payoutGNF, expectedPayout);
      assert.equal(first.body.newBalanceGNF, 100000 - 1000 + expectedPayout);
      assert.equal(first.body.transaction.kind, 'casino_bet');

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, first.body.newBalanceGNF);

      const replay = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': key },
        body: { betType: 'red', amountGNF: 1000 },
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.number, first.body.number);
      assert.equal(replay.body.payoutGNF, first.body.payoutGNF);
      assert.equal(replay.body.newBalanceGNF, first.body.newBalanceGNF);

      const walletAfterReplay = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(walletAfterReplay.body.balanceGNF, first.body.newBalanceGNF);

      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${user.userId}/transactions`,
        { token: user.token },
      );
      assert.equal(transactions.status, 200);
      const betLine = transactions.body.transactions.find(
        (transaction) => transaction.kind === 'casino_bet',
      );
      assert.ok(betLine, 'le pari doit apparaître dans le journal');
      assert.equal(betLine.amountGNF, expectedPayout - 1000);
      assert.equal(betLine.status, 'completed');
    });

    test('roulette : plusieurs paris réglés en un seul mouvement de portefeuille', async () => {
      const user = await fundedUser(base, '623100003');
      const bets = [
        { betType: 'red', amountGNF: 1000 },
        { betType: 'black', amountGNF: 1000 },
        { betType: 'number', betValue: 0, amountGNF: 1000 },
      ];
      const first = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'roulette-multi-1' },
        body: { bets },
      });
      assert.equal(first.status, 200, JSON.stringify(first.body));
      assert.equal(first.body.success, true);
      assert.equal(first.body.game, 'roulette');
      assert.equal(first.body.betType, 'multiple');
      assert.equal(first.body.stakeGNF, 3000);
      assert.equal(first.body.bets.length, 3);
      // Rouge + Noir se neutralisent sur un numéro non nul ; le 0 paie 36×.
      const zero = first.body.number === 0;
      const expectedPayout = zero ? 36000 : 2000;
      assert.equal(first.body.payoutGNF, expectedPayout);
      assert.equal(first.body.netGNF, expectedPayout - 3000);
      assert.equal(first.body.newBalanceGNF, 100000 - 3000 + expectedPayout);
      for (const settled of first.body.bets) {
        if (settled.betType === 'red') {
          assert.equal(settled.payoutGNF, !zero && first.body.color === 'red' ? 2000 : 0);
        } else if (settled.betType === 'black') {
          assert.equal(settled.payoutGNF, !zero && first.body.color === 'black' ? 2000 : 0);
        } else {
          assert.equal(settled.payoutGNF, zero ? 36000 : 0);
        }
      }

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, first.body.newBalanceGNF);

      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${user.userId}/transactions`,
        { token: user.token },
      );
      const casinoLines = transactions.body.transactions.filter(
        (transaction) => transaction.kind === 'casino_bet',
      );
      assert.equal(casinoLines.length, 1, 'un seul mouvement pour tout le tour');
      assert.equal(casinoLines[0].amountGNF, expectedPayout - 3000);

      const replay = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'roulette-multi-1' },
        body: { bets },
      });
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.number, first.body.number);
      assert.equal(replay.body.payoutGNF, expectedPayout);
      assert.equal(replay.body.newBalanceGNF, first.body.newBalanceGNF);
    });

    test('roulette : refuse un tour multiple vide ou au-delà du plafond', async () => {
      const user = await fundedUser(base, '623100006');
      const empty = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'roulette-multi-empty' },
        body: { bets: [] },
      });
      assert.equal(empty.status, 400);
      assert.equal(empty.body.code, 'invalid_bet');

      const tooMuch = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'roulette-multi-max' },
        body: {
          bets: [
            { betType: 'red', amountGNF: 300000 },
            { betType: 'black', amountGNF: 300000 },
          ],
        },
      });
      assert.equal(tooMuch.status, 400);
      assert.equal(tooMuch.body.code, 'invalid_bet');
    });

    test('machine à sous : trois rouleaux, gain cohérent et solde à jour', async () => {
      const user = await fundedUser(base, '623100002');
      const spin = await call(base, 'POST', '/api/casino/slots/spin', {
        token: user.token,
        headers: { 'idempotency-key': 'slots-test-1' },
        body: { amountGNF: 2000 },
      });
      assert.equal(spin.status, 200, JSON.stringify(spin.body));
      assert.equal(spin.body.game, 'slots');
      assert.equal(spin.body.reels.length, 3);
      assert.equal(spin.body.symbols.length, 3);
      assert.equal(spin.body.payoutGNF, 2000 * spin.body.multiplier);
      assert.equal(
        spin.body.newBalanceGNF,
        100000 - 2000 + spin.body.payoutGNF,
      );

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, spin.body.newBalanceGNF);
    });

    test('refuse les mises invalides, la clé manquante et le solde insuffisant', async () => {
      const user = await fundedUser(base, '623100004');
      const tooSmall = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'invalid-1' },
        body: { betType: 'red', amountGNF: 50 },
      });
      assert.equal(tooSmall.status, 400);
      assert.equal(tooSmall.body.code, 'invalid_bet');

      const unknownBet = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        headers: { 'idempotency-key': 'invalid-2' },
        body: { betType: 'violet', amountGNF: 1000 },
      });
      assert.equal(unknownBet.status, 400);
      assert.equal(unknownBet.body.code, 'invalid_bet');

      const noKey = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: user.token,
        body: { betType: 'red', amountGNF: 1000 },
      });
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const broke = await registerUser(base, '623100005');
      const insufficient = await call(base, 'POST', '/api/casino/roulette/bet', {
        token: broke.token,
        headers: { 'idempotency-key': 'invalid-3' },
        body: { betType: 'red', amountGNF: 1000 },
      });
      assert.equal(insufficient.status, 400);
      assert.equal(insufficient.body.code, 'insufficient_funds');
    });

    test('plinko, roue et penalty : débit, gain, journal et solde à jour', async () => {
      const user = await fundedUser(base, '623100007');
      const engine = require('../src/casino');

      const plinko = await call(base, 'POST', '/api/casino/plinko/drop', {
        token: user.token,
        headers: { 'idempotency-key': 'plinko-test-1' },
        body: { amountGNF: 1000, risk: 'low' },
      });
      assert.equal(plinko.status, 200, JSON.stringify(plinko.body));
      assert.equal(plinko.body.game, 'plinko');
      assert.equal(plinko.body.rows, 12);
      assert.equal(plinko.body.path.length, 12);
      assert.ok(plinko.body.path.every((step) => step === 0 || step === 1));
      assert.equal(
        plinko.body.bucketIndex,
        plinko.body.path.filter((step) => step === 1).length,
      );
      assert.equal(
        plinko.body.multiplier,
        engine.PLINKO_RISKS.low[plinko.body.bucketIndex],
      );
      assert.equal(
        plinko.body.payoutGNF,
        Math.round(1000 * plinko.body.multiplier),
      );
      assert.equal(
        plinko.body.newBalanceGNF,
        100000 - 1000 + plinko.body.payoutGNF,
      );
      assert.equal(plinko.body.transaction.kind, 'casino_bet');
      assert.equal(plinko.body.transaction.amountGNF, plinko.body.payoutGNF - 1000);

      const plinkoReplay = await call(base, 'POST', '/api/casino/plinko/drop', {
        token: user.token,
        headers: { 'idempotency-key': 'plinko-test-1' },
        body: { amountGNF: 1000, risk: 'low' },
      });
      assert.equal(plinkoReplay.status, 200, JSON.stringify(plinkoReplay.body));
      assert.equal(plinkoReplay.body.duplicated, true);
      assert.equal(plinkoReplay.body.bucketIndex, plinko.body.bucketIndex);
      assert.equal(plinkoReplay.body.payoutGNF, plinko.body.payoutGNF);
      assert.equal(plinkoReplay.body.newBalanceGNF, plinko.body.newBalanceGNF);
      let expectedBalance = plinko.body.newBalanceGNF;

      const wheel = await call(base, 'POST', '/api/casino/wheel/spin', {
        token: user.token,
        headers: { 'idempotency-key': 'wheel-test-1' },
        body: { amountGNF: 1000 },
      });
      assert.equal(wheel.status, 200, JSON.stringify(wheel.body));
      assert.equal(wheel.body.game, 'wheel');
      assert.equal(wheel.body.segmentCount, 24);
      assert.ok(
        Number.isInteger(wheel.body.index) &&
          wheel.body.index >= 0 &&
          wheel.body.index < 24,
      );
      assert.equal(
        wheel.body.multiplier,
        engine.WHEEL_SEGMENTS[wheel.body.index],
      );
      assert.equal(
        wheel.body.payoutGNF,
        Math.round(1000 * wheel.body.multiplier),
      );
      expectedBalance = expectedBalance - 1000 + wheel.body.payoutGNF;
      assert.equal(wheel.body.newBalanceGNF, expectedBalance);

      const penalty = await call(base, 'POST', '/api/casino/penalty/kick', {
        token: user.token,
        headers: { 'idempotency-key': 'penalty-test-1' },
        body: { amountGNF: 1000, zone: 'centerLow' },
      });
      assert.equal(penalty.status, 200, JSON.stringify(penalty.body));
      assert.equal(penalty.body.game, 'penalty');
      assert.equal(penalty.body.zone, 'centerLow');
      assert.ok(
        engine.PENALTY_ZONES.some((zone) => zone.code === penalty.body.keeperZone),
      );
      assert.equal(penalty.body.saved, penalty.body.keeperZone === 'centerLow');
      assert.equal(penalty.body.goal, !penalty.body.saved);
      assert.equal(penalty.body.multiplier, penalty.body.saved ? 0 : 1.26);
      assert.equal(penalty.body.payoutGNF, penalty.body.saved ? 0 : 1260);
      expectedBalance = expectedBalance - 1000 + penalty.body.payoutGNF;
      assert.equal(penalty.body.newBalanceGNF, expectedBalance);

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, expectedBalance);

      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${user.userId}/transactions`,
        { token: user.token },
      );
      const lines = transactions.body.transactions.filter(
        (transaction) => transaction.kind === 'casino_bet',
      );
      assert.equal(lines.length, 3);
      assert.deepEqual(
        lines.map((line) => line.amountGNF).sort((a, b) => a - b),
        [
          plinko.body.payoutGNF - 1000,
          wheel.body.payoutGNF - 1000,
          penalty.body.payoutGNF - 1000,
        ].sort((a, b) => a - b),
      );
    });

    test('mines : ouverture, révélation, encaissement, journal et idempotence', async () => {
      const user = await fundedUser(base, '623100008', 50000);
      const empty = await call(base, 'GET', '/api/casino/mines/active', {
        token: user.token,
      });
      assert.equal(empty.status, 200, JSON.stringify(empty.body));
      assert.equal(empty.body.round, null);
      assert.equal(empty.body.balanceGNF, 50000);

      const startBody = { amountGNF: 2000, mines: 3 };
      const started = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-start-1' },
        body: startBody,
      });
      assert.equal(started.status, 200, JSON.stringify(started.body));
      assert.equal(started.body.game, 'mines');
      assert.equal(started.body.status, 'active');
      assert.equal(started.body.mines, 3);
      assert.equal(started.body.gridSize, 25);
      assert.equal(started.body.stakeGNF, 2000);
      assert.deepEqual(started.body.pickedCells, []);
      assert.equal(started.body.multiplier, 1);
      assert.equal(started.body.nextMultiplier, 1.1);
      assert.equal(started.body.payoutGNF, 0);
      assert.equal(started.body.newBalanceGNF, 48000);
      assert.equal(started.body.minePositions, undefined);
      assert.equal(started.body.transaction.kind, 'casino_bet');
      assert.equal(started.body.transaction.amountGNF, -2000);
      const roundId = started.body.roundId;
      assert.ok(typeof roundId === 'string' && roundId.length > 0);

      const startReplay = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-start-1' },
        body: startBody,
      });
      assert.equal(startReplay.status, 200, JSON.stringify(startReplay.body));
      assert.equal(startReplay.body.duplicated, true);
      assert.equal(startReplay.body.roundId, roundId);
      assert.equal(startReplay.body.newBalanceGNF, 48000);

      const second = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-start-2' },
        body: startBody,
      });
      assert.equal(second.status, 409, JSON.stringify(second.body));
      assert.equal(second.body.code, 'active_round_exists');

      const active = await call(base, 'GET', '/api/casino/mines/active', {
        token: user.token,
      });
      assert.equal(active.status, 200, JSON.stringify(active.body));
      assert.equal(active.body.round.roundId, roundId);
      assert.equal(active.body.round.status, 'active');
      assert.equal(active.body.round.minePositions, undefined);
      assert.equal(active.body.balanceGNF, 48000);

      const early = await call(base, 'POST', '/api/casino/mines/cashout', {
        token: user.token,
        body: { roundId },
      });
      assert.equal(early.status, 400, JSON.stringify(early.body));
      assert.equal(early.body.code, 'no_picks');

      const storedRound = await built.store.getActiveMinesRound(user.userId);
      assert.ok(storedRound, 'manche active introuvable côté stockage');
      const minePositions = storedRound.details.minePositions;
      assert.equal(minePositions.length, 3);
      const safeCells = Array.from({ length: 25 }, (_, cell) => cell).filter(
        (cell) => !minePositions.includes(cell),
      );
      const [safe1, safe2] = safeCells;
      const mineCell = minePositions[0];

      const reveal = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-reveal-1' },
        body: { roundId, cell: safe1 },
      });
      assert.equal(reveal.status, 200, JSON.stringify(reveal.body));
      assert.equal(reveal.body.status, 'active');
      assert.deepEqual(reveal.body.pickedCells, [safe1]);
      assert.equal(reveal.body.multiplier, 1.1);
      assert.equal(reveal.body.nextMultiplier, 1.25);
      assert.equal(reveal.body.currentPayoutGNF, 2200);
      assert.equal(reveal.body.newBalanceGNF, 48000);
      assert.equal(reveal.body.transaction, null);
      assert.equal(reveal.body.duplicated, false);

      const revealReplay = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-reveal-1' },
        body: { roundId, cell: safe1 },
      });
      assert.equal(revealReplay.status, 200, JSON.stringify(revealReplay.body));
      assert.equal(revealReplay.body.duplicated, true);
      assert.deepEqual(revealReplay.body.pickedCells, [safe1]);

      const duplicateCell = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-reveal-dup' },
        body: { roundId, cell: safe1 },
      });
      assert.equal(duplicateCell.status, 409, JSON.stringify(duplicateCell.body));
      assert.equal(duplicateCell.body.code, 'cell_already_picked');

      const stranger = await registerUser(base, '623100009');
      const stolen = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: stranger.token,
        headers: { 'idempotency-key': 'mines-stolen' },
        body: { roundId, cell: safe2 },
      });
      assert.equal(stolen.status, 404);
      assert.equal(stolen.body.code, 'round_not_found');
      const stolenCashout = await call(base, 'POST', '/api/casino/mines/cashout', {
        token: stranger.token,
        body: { roundId },
      });
      assert.equal(stolenCashout.status, 404);

      const hitMine = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-reveal-2' },
        body: { roundId, cell: mineCell },
      });
      assert.equal(hitMine.status, 200, JSON.stringify(hitMine.body));
      assert.equal(hitMine.body.status, 'lost');
      assert.equal(hitMine.body.won, false);
      assert.equal(hitMine.body.payoutGNF, 0);
      assert.equal(hitMine.body.netGNF, -2000);
      assert.deepEqual(hitMine.body.pickedCells, [safe1]);
      assert.deepEqual(
        hitMine.body.minePositions,
        [...minePositions].sort((a, b) => a - b),
      );
      assert.equal(hitMine.body.newBalanceGNF, 48000);
      assert.equal(hitMine.body.transaction, null);

      const afterLoss = await call(base, 'POST', '/api/casino/mines/cashout', {
        token: user.token,
        body: { roundId },
      });
      assert.equal(afterLoss.status, 409, JSON.stringify(afterLoss.body));
      assert.equal(afterLoss.body.code, 'round_lost');

      const noneActive = await call(base, 'GET', '/api/casino/mines/active', {
        token: user.token,
      });
      assert.equal(noneActive.body.round, null);

      // Manche gagnante : deux cases sûres puis encaissement.
      const started2 = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-start-3' },
        body: startBody,
      });
      assert.equal(started2.status, 200, JSON.stringify(started2.body));
      assert.equal(started2.body.newBalanceGNF, 46000);
      const roundId2 = started2.body.roundId;
      const round2 = await built.store.getActiveMinesRound(user.userId);
      const safeRound2 = Array.from({ length: 25 }, (_, cell) => cell).filter(
        (cell) => !round2.details.minePositions.includes(cell),
      );

      const firstSafe = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-win-reveal-1' },
        body: { roundId: roundId2, cell: safeRound2[0] },
      });
      assert.equal(firstSafe.status, 200, JSON.stringify(firstSafe.body));
      assert.equal(firstSafe.body.multiplier, 1.1);
      const secondSafe = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-win-reveal-2' },
        body: { roundId: roundId2, cell: safeRound2[1] },
      });
      assert.equal(secondSafe.status, 200, JSON.stringify(secondSafe.body));
      assert.equal(secondSafe.body.multiplier, 1.25);
      assert.equal(secondSafe.body.currentPayoutGNF, 2500);
      assert.equal(secondSafe.body.nextMultiplier, 1.44);

      const secondSafeReplay = await call(base, 'POST', '/api/casino/mines/reveal', {
        token: user.token,
        headers: { 'idempotency-key': 'mines-win-reveal-2' },
        body: { roundId: roundId2, cell: safeRound2[1] },
      });
      assert.equal(secondSafeReplay.body.duplicated, true);
      assert.deepEqual(secondSafeReplay.body.pickedCells, [
        safeRound2[0],
        safeRound2[1],
      ]);

      const cashout = await call(base, 'POST', '/api/casino/mines/cashout', {
        token: user.token,
        body: { roundId: roundId2 },
      });
      assert.equal(cashout.status, 200, JSON.stringify(cashout.body));
      assert.equal(cashout.body.status, 'won');
      assert.equal(cashout.body.won, true);
      assert.equal(cashout.body.multiplier, 1.25);
      assert.equal(cashout.body.payoutGNF, 2500);
      assert.equal(cashout.body.netGNF, 500);
      assert.equal(cashout.body.newBalanceGNF, 48500);
      assert.equal(cashout.body.duplicated, false);
      assert.ok(cashout.body.transaction, 'le gain doit être journalisé');
      assert.equal(cashout.body.transaction.kind, 'casino_bet');
      assert.equal(cashout.body.transaction.amountGNF, 2500);
      assert.equal(cashout.body.transaction.reference, 'mines');

      const cashoutReplay = await call(base, 'POST', '/api/casino/mines/cashout', {
        token: user.token,
        body: { roundId: roundId2 },
      });
      assert.equal(cashoutReplay.status, 200, JSON.stringify(cashoutReplay.body));
      assert.equal(cashoutReplay.body.duplicated, true);
      assert.equal(cashoutReplay.body.newBalanceGNF, 48500);
      assert.equal(cashoutReplay.body.transaction, null);

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, 48500);

      const transactions = await call(
        base,
        'GET',
        `/api/wallet/${user.userId}/transactions`,
        { token: user.token },
      );
      const amounts = transactions.body.transactions
        .filter((transaction) => transaction.kind === 'casino_bet')
        .map((transaction) => transaction.amountGNF)
        .sort((a, b) => a - b);
      assert.deepEqual(amounts, [-2000, -2000, 2500]);
    });

    test('lot 1 : refuse les saisies invalides, la clé manquante et le solde insuffisant', async () => {
      const user = await fundedUser(base, '623100010');
      const noKey = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        body: { amountGNF: 1000, mines: 3 },
      });
      assert.equal(noKey.status, 400);
      assert.equal(noKey.body.code, 'idempotency_required');

      const badMines = await call(base, 'POST', '/api/casino/mines/start', {
        token: user.token,
        headers: { 'idempotency-key': 'lot1-bad-mines' },
        body: { amountGNF: 1000, mines: 25 },
      });
      assert.equal(badMines.status, 400);
      assert.equal(badMines.body.code, 'invalid_mines');

      const badRisk = await call(base, 'POST', '/api/casino/plinko/drop', {
        token: user.token,
        headers: { 'idempotency-key': 'lot1-bad-risk' },
        body: { amountGNF: 1000, risk: 'extreme' },
      });
      assert.equal(badRisk.status, 400);
      assert.equal(badRisk.body.code, 'invalid_risk');

      const badZone = await call(base, 'POST', '/api/casino/penalty/kick', {
        token: user.token,
        headers: { 'idempotency-key': 'lot1-bad-zone' },
        body: { amountGNF: 1000, zone: 'poteau' },
      });
      assert.equal(badZone.status, 400);
      assert.equal(badZone.body.code, 'invalid_zone');

      const smallWheel = await call(base, 'POST', '/api/casino/wheel/spin', {
        token: user.token,
        headers: { 'idempotency-key': 'lot1-small-wheel' },
        body: { amountGNF: 50 },
      });
      assert.equal(smallWheel.status, 400);
      assert.equal(smallWheel.body.code, 'invalid_bet');

      const broke = await registerUser(base, '623100011');
      for (const [path, body, key] of [
        ['/api/casino/mines/start', { amountGNF: 1000, mines: 3 }, 'lot1-broke-mines'],
        ['/api/casino/plinko/drop', { amountGNF: 1000, risk: 'low' }, 'lot1-broke-plinko'],
        ['/api/casino/wheel/spin', { amountGNF: 1000 }, 'lot1-broke-wheel'],
        ['/api/casino/penalty/kick', { amountGNF: 1000, zone: 'centerLow' }, 'lot1-broke-penalty'],
      ]) {
        const refused = await call(base, 'POST', path, {
          token: broke.token,
          headers: { 'idempotency-key': key },
          body,
        });
        assert.equal(refused.status, 400, `${path}: ${JSON.stringify(refused.body)}`);
        assert.equal(refused.body.code, 'insufficient_funds');
      }

      const wallet = await call(base, 'GET', `/api/wallet/${user.userId}`, {
        token: user.token,
      });
      assert.equal(wallet.body.balanceGNF, 100000);
      const active = await call(base, 'GET', '/api/casino/mines/active', {
        token: broke.token,
      });
      assert.equal(active.body.round, null);
    });
  });
}

suite('casino — stockage en mémoire');
suite('casino — stockage PostgreSQL (pg-mem)', { pool: createPgMemPool() });
