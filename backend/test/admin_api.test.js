'use strict';

// Tests HTTP de l'administration WinnerLife. La même suite tourne sur le
// stockage mémoire et sur PostgreSQL (pg-mem) : statistiques, journal des
// opérations, joueurs, tournois, versement des prix et remboursements.

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-admin-test';

// PNG 1×1 valide, complété pour dépasser la taille minimale d'une pièce.
const TINY_PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  'base64',
);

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

async function fundedUser(base, phone, amount = 100000, operator = 'Orange Money') {
  const user = await registerUser(base, phone);
  const deposit = await call(base, 'POST', '/api/wallet/deposit', {
    token: user.token,
    body: { amountGNF: amount, operator, phoneNumber: phone },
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

async function createTournament(base, overrides = {}) {
  return call(base, 'POST', '/api/admin/tournaments', {
    admin: ADMIN,
    body: {
      name: 'Tournoi de test',
      game: 'chess',
      format: 'swiss',
      entryFeeGnf: 5000,
      maxPlayers: 8,
      rounds: 3,
      moveTimeMs: 30000,
      prizePoolGnf: 0,
      ...overrides,
    },
  });
}

function kycBody(overrides = {}) {
  const document = Buffer.concat([TINY_PNG, Buffer.alloc(200, 1)]);
  return {
    fullName: 'Aïssatou Diallo',
    dateOfBirth: '1995-04-12',
    idType: 'national_id',
    idNumber: 'CNI-4455667',
    phone: '623300006',
    documentMimeType: 'image/png',
    documentBase64: document.toString('base64'),
    ...overrides,
  };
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

    test('les routes d’administration exigent le jeton', async () => {
      const missing = await call(base, 'GET', '/api/admin/stats');
      assert.equal(missing.status, 403);
      assert.equal(missing.body.code, 'forbidden');

      const wrong = await call(base, 'GET', '/api/admin/stats', { admin: 'mauvais' });
      assert.equal(wrong.status, 403);
    });

    test('les statistiques et le journal reflètent les vraies opérations', async () => {
      const orange = await fundedUser(base, '623300001', 120000, 'Orange Money');
      await fundedUser(base, '623300002', 80000, 'MTN Mobile Money');

      const withdrawal = await call(base, 'POST', '/api/wallet/withdraw', {
        token: orange.token,
        body: { amountGNF: 30000, phoneNumber: '623300001' },
      });
      assert.equal(withdrawal.status, 200, JSON.stringify(withdrawal.body));

      const stats = await call(base, 'GET', '/api/admin/stats', { admin: ADMIN });
      assert.equal(stats.status, 200, JSON.stringify(stats.body));
      assert.equal(stats.body.stats.totalDepositsGNF, 200000);
      assert.equal(stats.body.stats.pendingWithdrawalsGNF, 30000);
      assert.ok(stats.body.stats.pendingTransactions >= 1);
      assert.ok(stats.body.stats.players >= 2);
      const byOperator = new Map(
        stats.body.stats.operators.map((row) => [row.operator, row]),
      );
      assert.equal(byOperator.get('Orange Money').depositsGNF, 120000);
      assert.equal(byOperator.get('MTN Mobile Money').depositsGNF, 80000);

      const pending = await call(
        base,
        'GET',
        '/api/admin/transactions?status=pending&kind=withdrawal',
        { admin: ADMIN },
      );
      assert.equal(pending.status, 200);
      assert.equal(pending.body.transactions.length, 1);
      assert.equal(pending.body.transactions[0].userId, orange.userId);
      assert.equal(pending.body.transactions[0].phone, '+224623300001');
      assert.equal(pending.body.transactions[0].amountGNF, -30000);

      const confirmed = await call(
        base,
        'POST',
        `/api/admin/transactions/${withdrawal.body.transactionId}/confirm`,
        { admin: ADMIN },
      );
      assert.equal(confirmed.status, 200, JSON.stringify(confirmed.body));

      const after = await call(base, 'GET', '/api/admin/stats', { admin: ADMIN });
      assert.equal(after.body.stats.totalWithdrawalsGNF, 30000);
      assert.equal(after.body.stats.pendingWithdrawalsGNF, 0);

      const deposits = await call(
        base,
        'GET',
        '/api/admin/transactions?kind=deposit',
        { admin: ADMIN },
      );
      assert.equal(deposits.status, 200);
      assert.equal(deposits.body.transactions.length, 2);
      assert.ok(deposits.body.transactions.every((tx) => tx.status === 'completed'));
    });

    test('création, modification et clôture d’un tournoi avec versement des prix', async () => {
      const created = await createTournament(base, {
        name: 'Coupe Admin',
        game: 'chess',
        format: 'knockout',
        entryFeeGnf: 5000,
        maxPlayers: 8,
        prizePoolGnf: 20000,
        startsAt: '2026-12-20T18:00:00.000Z',
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const tournament = created.body.tournament;
      assert.equal(tournament.status, 'open');
      assert.equal(tournament.entryFeeGNF, 5000);
      assert.equal(tournament.prizePoolGNF, 20000);
      assert.equal(tournament.startsAt, '2026-12-20T18:00:00.000Z');

      const renamed = await call(
        base,
        'PATCH',
        `/api/admin/tournaments/${tournament.id}`,
        { admin: ADMIN, body: { name: 'Coupe Admin Finale' } },
      );
      assert.equal(renamed.status, 200, JSON.stringify(renamed.body));
      assert.equal(renamed.body.tournament.name, 'Coupe Admin Finale');

      const player = await fundedUser(base, '623300003', 20000);
      const join = await call(
        base,
        'POST',
        `/api/tournaments/${tournament.id}/join`,
        { token: player.token, body: {} },
      );
      assert.equal(join.status, 200, JSON.stringify(join.body));
      assert.equal(join.body.newBalanceGNF, 15000);
      assert.equal(join.body.tournament.prizePoolGNF, 25000);

      const started = await call(
        base,
        'PATCH',
        `/api/admin/tournaments/${tournament.id}`,
        { admin: ADMIN, body: { status: 'running' } },
      );
      assert.equal(started.status, 200, JSON.stringify(started.body));

      const locked = await call(
        base,
        'PATCH',
        `/api/admin/tournaments/${tournament.id}`,
        { admin: ADMIN, body: { entryFeeGnf: 9000 } },
      );
      assert.equal(locked.status, 409);
      assert.equal(locked.body.code, 'tournament_started');

      const entries = await call(
        base,
        'GET',
        `/api/admin/tournaments/${tournament.id}/entries`,
        { admin: ADMIN },
      );
      assert.equal(entries.status, 200);
      assert.equal(entries.body.entries.length, 1);
      assert.equal(entries.body.entries[0].userId, player.userId);
      assert.equal(entries.body.entries[0].phone, '+224623300003');

      const stranger = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/settle`,
        {
          admin: ADMIN,
          body: { winners: [{ userId: 'user_inconnu', amountGNF: 1000 }] },
        },
      );
      assert.equal(stranger.status, 400);
      assert.equal(stranger.body.code, 'player_not_registered');

      const tooMuch = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/settle`,
        {
          admin: ADMIN,
          body: { winners: [{ userId: player.userId, amountGNF: 30000 }] },
        },
      );
      assert.equal(tooMuch.status, 400);
      assert.equal(tooMuch.body.code, 'prize_exceeds_pool');

      const settled = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/settle`,
        {
          admin: ADMIN,
          body: { winners: [{ userId: player.userId, amountGNF: 25000 }] },
        },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));
      assert.equal(settled.body.tournament.status, 'finished');
      assert.equal(settled.body.totalPaidGNF, 25000);
      assert.equal(settled.body.remainingPrizePoolGNF, 0);

      const wallet = await call(base, 'GET', `/api/wallet/${player.userId}`, {
        token: player.token,
      });
      assert.equal(wallet.body.balanceGNF, 40000);

      const again = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/settle`,
        {
          admin: ADMIN,
          body: { winners: [{ userId: player.userId, amountGNF: 1000 }] },
        },
      );
      assert.equal(again.status, 409);
      assert.equal(again.body.code, 'tournament_finished');

      const publicView = await call(base, 'GET', `/api/tournaments/${tournament.id}`);
      assert.equal(publicView.status, 200);
      assert.equal(publicView.body.tournament.status, 'finished');
    });

    test('l’annulation d’un tournoi rembourse les frais d’inscription', async () => {
      const created = await createTournament(base, {
        name: 'Tournoi annulé',
        entryFeeGnf: 7000,
        maxPlayers: 4,
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const tournament = created.body.tournament;

      const player = await fundedUser(base, '623300004', 20000);
      const join = await call(
        base,
        'POST',
        `/api/tournaments/${tournament.id}/join`,
        { token: player.token, body: {} },
      );
      assert.equal(join.status, 200, JSON.stringify(join.body));
      assert.equal(join.body.newBalanceGNF, 13000);

      const cancelled = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/cancel`,
        { admin: ADMIN },
      );
      assert.equal(cancelled.status, 200, JSON.stringify(cancelled.body));
      assert.equal(cancelled.body.tournament.status, 'cancelled');
      assert.equal(cancelled.body.refundedGNF, 7000);

      const wallet = await call(base, 'GET', `/api/wallet/${player.userId}`, {
        token: player.token,
      });
      assert.equal(wallet.body.balanceGNF, 20000);

      const refunds = await call(
        base,
        'GET',
        '/api/admin/transactions?kind=entry_refund',
        { admin: ADMIN },
      );
      assert.equal(refunds.status, 200);
      assert.ok(
        refunds.body.transactions.some((tx) => tx.reference === tournament.id),
      );

      const again = await call(
        base,
        'POST',
        `/api/admin/tournaments/${tournament.id}/cancel`,
        { admin: ADMIN },
      );
      assert.equal(again.status, 409);
      assert.equal(again.body.code, 'tournament_cancelled');
    });

    test('recherche, blocage et déblocage d’un joueur', async () => {
      const player = await registerUser(base, '623300005');

      const found = await call(
        base,
        'GET',
        '/api/admin/players?search=623300005',
        { admin: ADMIN },
      );
      assert.equal(found.status, 200);
      assert.equal(found.body.players.length, 1);
      assert.equal(found.body.players[0].id, player.userId);
      assert.equal(found.body.players[0].blocked, false);

      const blocked = await call(
        base,
        'POST',
        `/api/admin/players/${player.userId}/block`,
        { admin: ADMIN, body: { reason: 'Fraude suspectée' } },
      );
      assert.equal(blocked.status, 200, JSON.stringify(blocked.body));
      assert.equal(blocked.body.player.blocked, true);
      assert.equal(blocked.body.player.blockedReason, 'Fraude suspectée');

      const denied = await call(base, 'GET', '/api/me', { token: player.token });
      assert.equal(denied.status, 403);
      assert.equal(denied.body.code, 'account_blocked');

      const codeDenied = await call(base, 'POST', '/api/auth/request-code', {
        body: { phone: '623300005' },
      });
      assert.equal(codeDenied.status, 403);
      assert.equal(codeDenied.body.code, 'account_blocked');

      const unblocked = await call(
        base,
        'POST',
        `/api/admin/players/${player.userId}/unblock`,
        { admin: ADMIN },
      );
      assert.equal(unblocked.status, 200, JSON.stringify(unblocked.body));
      assert.equal(unblocked.body.player.blocked, false);

      const restored = await call(base, 'GET', '/api/me', { token: player.token });
      assert.equal(restored.status, 200);
      assert.equal(restored.body.userId, player.userId);
    });

    test('la file KYC expose le téléphone du joueur', async () => {
      const player = await registerUser(base, '623300006');
      const submitted = await call(base, 'POST', '/api/kyc', {
        token: player.token,
        body: kycBody(),
      });
      assert.equal(submitted.status, 201, JSON.stringify(submitted.body));
      const submissionId = submitted.body.submission.id;

      const queue = await call(base, 'GET', '/api/admin/kyc?status=pending', {
        admin: ADMIN,
      });
      assert.equal(queue.status, 200);
      const item = queue.body.submissions.find((entry) => entry.id === submissionId);
      assert.ok(item);
      assert.equal(item.userId, player.userId);
      assert.equal(item.phone, '+224623300006');
      assert.ok(item.displayName);

      const verified = await call(
        base,
        'POST',
        `/api/admin/kyc/${submissionId}/verify`,
        { admin: ADMIN },
      );
      assert.equal(verified.status, 200, JSON.stringify(verified.body));
      assert.equal(verified.body.kycStatus, 'verified');
    });

    test('seul l’administrateur peut créer un tournoi', async () => {
      const player = await registerUser(base, '623300007');
      const payload = {
        name: 'Tournoi interdit',
        game: 'roulette',
        format: 'knockout',
        entryFeeGnf: 2000,
        maxPlayers: 4,
        rounds: 2,
        moveTimeMs: 30000,
        prizePoolGnf: 0,
      };

      const anonymous = await call(base, 'POST', '/api/admin/tournaments', {
        body: payload,
      });
      assert.equal(anonymous.status, 403);
      assert.equal(anonymous.body.code, 'forbidden');

      const asPlayer = await call(base, 'POST', '/api/admin/tournaments', {
        token: player.token,
        body: payload,
      });
      assert.equal(asPlayer.status, 403);
      assert.equal(asPlayer.body.code, 'forbidden');

      const publicRoute = await call(base, 'POST', '/api/tournaments', {
        token: player.token,
        body: payload,
      });
      assert.equal(publicRoute.status, 404);

      const before = await call(base, 'GET', '/api/tournaments');
      assert.equal(before.status, 200);
      assert.ok(
        !before.body.tournaments.some((t) => t.name === 'Tournoi interdit'),
        'aucun tournoi ne doit être créé sans jeton administrateur',
      );

      const created = await createTournament(base, {
        name: 'Tournoi admin uniquement',
        game: 'roulette',
        entryFeeGnf: 2000,
        maxPlayers: 4,
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      assert.equal(created.body.tournament.game, 'roulette');
    });

    test('inscription tournoi : débit unique, idempotence et conflit de clé', async () => {
      const first = await createTournament(base, {
        name: 'Tournoi idempotence A',
        entryFeeGnf: 6000,
        maxPlayers: 4,
      });
      const second = await createTournament(base, {
        name: 'Tournoi idempotence B',
        entryFeeGnf: 4000,
        maxPlayers: 4,
      });
      assert.equal(first.status, 201, JSON.stringify(first.body));
      assert.equal(second.status, 201, JSON.stringify(second.body));
      const firstId = first.body.tournament.id;
      const secondId = second.body.tournament.id;

      const player = await fundedUser(base, '623300008', 20000);
      const key = 'inscription-tournoi-cle-1';

      const joined = await call(base, 'POST', `/api/tournaments/${firstId}/join`, {
        token: player.token,
        headers: { 'idempotency-key': key },
        body: {},
      });
      assert.equal(joined.status, 200, JSON.stringify(joined.body));
      assert.equal(joined.body.duplicated, false);
      assert.equal(joined.body.newBalanceGNF, 14000);
      assert.equal(joined.body.tournament.players, 1);
      assert.equal(joined.body.tournament.prizePoolGNF, 6000);
      assert.equal(joined.body.transaction.kind, 'entry_fee');
      assert.equal(joined.body.transaction.amountGNF, -6000);
      assert.equal(joined.body.transaction.reference, firstId);

      const replay = await call(base, 'POST', `/api/tournaments/${firstId}/join`, {
        token: player.token,
        headers: { 'idempotency-key': key },
        body: {},
      });
      assert.equal(replay.status, 200, JSON.stringify(replay.body));
      assert.equal(replay.body.duplicated, true);
      assert.equal(replay.body.newBalanceGNF, 14000);
      assert.equal(replay.body.tournament.players, 1);
      assert.equal(replay.body.tournament.prizePoolGNF, 6000);
      assert.equal(replay.body.transaction.id, joined.body.transaction.id);

      // La même clé ne peut pas servir à s'inscrire à un autre tournoi.
      const otherTournament = await call(base, 'POST', `/api/tournaments/${secondId}/join`, {
        token: player.token,
        headers: { 'idempotency-key': key },
        body: {},
      });
      assert.equal(otherTournament.status, 409);
      assert.equal(otherTournament.body.code, 'idempotency_conflict');

      // Ni à une autre nature d'opération (ici un dépôt).
      const deposit = await call(base, 'POST', '/api/wallet/deposit', {
        token: player.token,
        headers: { 'idempotency-key': 'cle-depot-partagee' },
        body: { amountGNF: 1000, operator: 'Orange Money', phoneNumber: '623300008' },
      });
      assert.equal(deposit.status, 200, JSON.stringify(deposit.body));
      const otherKind = await call(base, 'POST', `/api/tournaments/${secondId}/join`, {
        token: player.token,
        headers: { 'idempotency-key': 'cle-depot-partagee' },
        body: {},
      });
      assert.equal(otherKind.status, 409);
      assert.equal(otherKind.body.code, 'idempotency_conflict');

      const wallet = await call(base, 'GET', `/api/wallet/${player.userId}`, {
        token: player.token,
      });
      assert.equal(wallet.status, 200);
      assert.equal(wallet.body.balanceGNF, 14000);

      const secondView = await call(base, 'GET', `/api/tournaments/${secondId}`);
      assert.equal(secondView.status, 200);
      assert.equal(secondView.body.tournament.players, 0);
      assert.equal(secondView.body.tournament.prizePoolGNF, 0);

      const history = await call(
        base,
        'GET',
        `/api/wallet/${player.userId}/transactions`,
        { token: player.token },
      );
      assert.equal(history.status, 200);
      const entries = history.body.transactions.filter((tx) => tx.kind === 'entry_fee');
      assert.equal(entries.length, 1);
      assert.equal(entries[0].reference, firstId);
      assert.equal(entries[0].amountGNF, -6000);
    });

    test('tournoi complet : inscription refusée sans débit', async () => {
      const created = await createTournament(base, {
        name: 'Tournoi complet',
        entryFeeGnf: 3000,
        maxPlayers: 2,
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const tournamentId = created.body.tournament.id;
      const first = await fundedUser(base, '623300009', 10000);
      const second = await fundedUser(base, '623300010', 10000);
      const late = await fundedUser(base, '623300011', 10000);

      for (const player of [first, second]) {
        const join = await call(base, 'POST', `/api/tournaments/${tournamentId}/join`, {
          token: player.token,
          body: {},
        });
        assert.equal(join.status, 200, JSON.stringify(join.body));
        assert.equal(join.body.newBalanceGNF, 7000);
      }

      const full = await call(base, 'POST', `/api/tournaments/${tournamentId}/join`, {
        token: late.token,
        body: {},
      });
      assert.equal(full.status, 409);
      assert.equal(full.body.code, 'tournament_full');

      const wallet = await call(base, 'GET', `/api/wallet/${late.userId}`, {
        token: late.token,
      });
      assert.equal(wallet.body.balanceGNF, 10000);
      const view = await call(base, 'GET', `/api/tournaments/${tournamentId}`);
      assert.equal(view.body.tournament.players, 2);
      assert.equal(view.body.tournament.prizePoolGNF, 6000);
    });
  });
}

suite('administration — stockage en mémoire');
suite('administration — stockage PostgreSQL (pg-mem)', { pool: createPgMemPool() });
