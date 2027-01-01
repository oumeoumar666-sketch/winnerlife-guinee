'use strict';

// Publicités (image + texte) gérées depuis Gestion et réglages de preuve
// sociale (communauté / derniers gains) : API mémoire et PostgreSQL (pg-mem).

const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { buildServer } = require('../server');

const ADMIN = 'jeton-admin-pubs';
const FUTURE = new Date(Date.now() + 3_600_000).toISOString();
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
        seed: true,
        exposeCodes: true,
        adminToken: ADMIN,
      });
      base = await listen(built.server);
    });

    after(async () => stop(built));

    test('réglages preuve sociale : valeurs par défaut, mise à jour et validation', async () => {
      const initial = await call(base, 'GET', '/api/admin/settings', {
        admin: ADMIN,
      });
      assert.equal(initial.status, 200, JSON.stringify(initial.body));
      assert.equal(initial.body.settings.communityEnabled, true);
      assert.equal(initial.body.settings.recentWinnersEnabled, true);

      const publicInitial = await call(base, 'GET', '/api/settings/public');
      assert.equal(publicInitial.status, 200, JSON.stringify(publicInitial.body));
      assert.equal(publicInitial.body.communityEnabled, true);
      assert.equal(publicInitial.body.recentWinnersEnabled, true);
      assert.equal('updatedBy' in publicInitial.body, false);

      const invalid = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { communityEnabled: 'non' },
      });
      assert.equal(invalid.status, 400, JSON.stringify(invalid.body));
      assert.equal(invalid.body.code, 'invalid_config');

      const invalidWinners = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { recentWinnersEnabled: 1 },
      });
      assert.equal(invalidWinners.status, 400, JSON.stringify(invalidWinners.body));
      assert.equal(invalidWinners.body.code, 'invalid_config');

      const updated = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { communityEnabled: false, recentWinnersEnabled: false },
      });
      assert.equal(updated.status, 200, JSON.stringify(updated.body));
      assert.equal(updated.body.settings.communityEnabled, false);
      assert.equal(updated.body.settings.recentWinnersEnabled, false);
      // Les autres réglages sont conservés.
      assert.equal(updated.body.settings.maintenanceEnabled, false);
      assert.equal(updated.body.settings.games.chess, true);

      const publicAfter = await call(base, 'GET', '/api/settings/public');
      assert.equal(publicAfter.body.communityEnabled, false);
      assert.equal(publicAfter.body.recentWinnersEnabled, false);

      const audit = await call(
        base,
        'GET',
        '/api/admin/audit?action=settings.update&limit=5',
        { admin: ADMIN },
      );
      assert.equal(audit.status, 200, JSON.stringify(audit.body));
      const latest = audit.body.entries[0];
      assert.equal(latest.details.communityEnabled, false);
      assert.equal(latest.details.recentWinnersEnabled, false);

      const restored = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { communityEnabled: true, recentWinnersEnabled: true },
      });
      assert.equal(restored.status, 200, JSON.stringify(restored.body));
      assert.equal(restored.body.settings.communityEnabled, true);
      assert.equal(restored.body.settings.recentWinnersEnabled, true);
    });

    test('preuve sociale coupée côté serveur selon les réglages', async () => {
      const player = await fundedUser(base, '620300001');
      if (built.kind === 'postgres') {
        await built.store.pool.query(
          'update users set display_name = $1 where id = $2',
          ['Amina Diallo', player.userId],
        );
      } else {
        built.store.users.get(player.userId).displayName = 'Amina Diallo';
      }
      const created = await call(base, 'POST', '/api/admin/football/matches', {
        admin: ADMIN,
        body: basicMatchPayload(),
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const bet = await call(base, 'POST', '/api/football/bets', {
        token: player.token,
        headers: { 'idempotency-key': 'social-toggle-bet-1' },
        body: {
          matchId: created.body.match.id,
          market: 'matchResult',
          selection: 'home',
          amountGNF: 1000,
        },
      });
      assert.equal(bet.status, 200, JSON.stringify(bet.body));
      const settled = await call(
        base,
        'POST',
        `/api/admin/football/matches/${created.body.match.id}/settle`,
        { admin: ADMIN, body: { homeGoals: 2, awayGoals: 1 } },
      );
      assert.equal(settled.status, 200, JSON.stringify(settled.body));

      const full = await call(base, 'GET', '/api/stats/public');
      assert.equal(full.status, 200, JSON.stringify(full.body));
      assert.equal(full.body.playersCount, 1);
      assert.equal(full.body.totalWonGNF, 1850);
      assert.equal(full.body.recentWinners.length, 1);

      // Derniers gains coupés : la communauté agrégée reste, aucun gagnant.
      const hideWinners = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { recentWinnersEnabled: false },
      });
      assert.equal(hideWinners.status, 200, JSON.stringify(hideWinners.body));
      const withoutWinners = await call(base, 'GET', '/api/stats/public');
      assert.equal(withoutWinners.status, 200);
      assert.equal(withoutWinners.body.playersCount, 1);
      assert.equal(withoutWinners.body.totalWonGNF, 1850);
      assert.deepEqual(withoutWinners.body.recentWinners, []);
      assert.ok(!JSON.stringify(withoutWinners.body).includes('Amina D.'));

      // Communauté coupée : plus aucun agrégat ni gagnant résiduel.
      const hideCommunity = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { communityEnabled: false },
      });
      assert.equal(hideCommunity.status, 200, JSON.stringify(hideCommunity.body));
      const hidden = await call(base, 'GET', '/api/stats/public');
      assert.equal(hidden.status, 200);
      assert.equal(hidden.body.success, true);
      assert.equal(hidden.body.playersCount, 0);
      assert.equal(hidden.body.betsCount, 0);
      assert.equal(hidden.body.totalWonGNF, 0);
      assert.equal(hidden.body.activeTournaments, 0);
      assert.deepEqual(hidden.body.recentWinners, []);

      const restore = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { communityEnabled: true, recentWinnersEnabled: true },
      });
      assert.equal(restore.status, 200, JSON.stringify(restore.body));
      const back = await call(base, 'GET', '/api/stats/public');
      assert.equal(back.body.playersCount, 1);
      assert.equal(back.body.recentWinners.length, 1);
    });

    test('publicités : CRUD admin, validation, image contrôlée et diffusion publique', async () => {
      const denied = await call(base, 'GET', '/api/admin/ads');
      assert.equal(denied.status, 403);

      const invalidTitle = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: { title: '  ', body: 'Texte de pub' },
      });
      assert.equal(invalidTitle.status, 400, JSON.stringify(invalidTitle.body));
      assert.equal(invalidTitle.body.code, 'invalid_ad');

      const unknownField = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: { title: 'Titre', body: 'Texte', html: '<script>' },
      });
      assert.equal(unknownField.status, 400, JSON.stringify(unknownField.body));
      assert.equal(unknownField.body.code, 'invalid_ad');

      const badImage = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: {
          title: 'Titre',
          body: 'Texte',
          imageBase64: Buffer.from('%PDF-1.4 contenu interdit').toString('base64'),
        },
      });
      assert.equal(badImage.status, 400, JSON.stringify(badImage.body));
      assert.equal(badImage.body.code, 'invalid_ad_image_type');

      const badSort = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: { title: 'Titre', body: 'Texte', sortOrder: 5000 },
      });
      assert.equal(badSort.status, 400, JSON.stringify(badSort.body));

      const createdA = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: {
          title: 'Dépôt instantané',
          body: 'Rechargez avec Orange Money en quelques secondes.',
          sortOrder: 2,
          imageBase64: `data:image/png;base64,${TINY_PNG.toString('base64')}`,
        },
      });
      assert.equal(createdA.status, 201, JSON.stringify(createdA.body));
      assert.equal(createdA.body.ad.active, true);
      assert.equal(createdA.body.ad.hasImage, true);
      assert.equal(createdA.body.ad.imageMime, 'image/png');
      assert.ok(!('imageBase64' in createdA.body.ad));
      assert.match(createdA.body.ad.imageUrl, /^\/ads\/.+\/image\?v=\d+$/);
      assert.match(
        createdA.body.ad.adminImageUrl,
        /^\/admin\/ads\/.+\/image\?v=\d+$/,
      );
      const idA = createdA.body.ad.id;

      const createdB = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: { title: 'Tournois du soir', body: 'Inscrivez-vous', sortOrder: 1 },
      });
      assert.equal(createdB.status, 201, JSON.stringify(createdB.body));
      assert.equal(createdB.body.ad.hasImage, false);
      assert.equal(createdB.body.ad.imageUrl, null);
      assert.equal(createdB.body.ad.adminImageUrl, null);
      const idB = createdB.body.ad.id;

      const createdC = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: {
          title: 'Brouillon',
          body: 'Pas encore visible',
          sortOrder: 0,
          active: false,
          imageBase64: TINY_PNG.toString('base64'),
        },
      });
      assert.equal(createdC.status, 201, JSON.stringify(createdC.body));
      const idC = createdC.body.ad.id;

      // L'aperçu admin exige le jeton et sert aussi les brouillons.
      const draftAdminAnonymous = await fetch(
        `${base}/api${createdC.body.ad.adminImageUrl}`,
      );
      assert.equal(draftAdminAnonymous.status, 403);
      const draftAdminImage = await fetch(
        `${base}/api${createdC.body.ad.adminImageUrl}`,
        { headers: { 'x-admin-token': ADMIN } },
      );
      assert.equal(draftAdminImage.status, 200);
      assert.equal(draftAdminImage.headers.get('content-type'), 'image/png');
      assert.match(draftAdminImage.headers.get('cache-control'), /private/);
      assert.deepEqual(
        Buffer.from(await draftAdminImage.arrayBuffer()),
        TINY_PNG,
      );

      const adminList = await call(base, 'GET', '/api/admin/ads', { admin: ADMIN });
      assert.equal(adminList.status, 200, JSON.stringify(adminList.body));
      assert.equal(adminList.body.ads.length, 3);
      assert.deepEqual(
        adminList.body.ads.map((ad) => ad.id),
        [idC, idB, idA],
      );
      assert.ok(!JSON.stringify(adminList.body).includes(TINY_PNG.toString('base64')));

      const publicList = await call(base, 'GET', '/api/ads');
      assert.equal(publicList.status, 200, JSON.stringify(publicList.body));
      assert.equal(publicList.headers.get('cache-control'), 'no-store');
      assert.deepEqual(
        publicList.body.ads.map((ad) => ad.id),
        [idB, idA],
      );
      assert.deepEqual(
        Object.keys(publicList.body.ads[0]).sort(),
        ['body', 'hasImage', 'id', 'imageUrl', 'sortOrder', 'title'].sort(),
      );

      const image = await fetch(`${base}/api${createdA.body.ad.imageUrl}`);
      assert.equal(image.status, 200);
      assert.equal(image.headers.get('content-type'), 'image/png');
      assert.equal(image.headers.get('x-content-type-options'), 'nosniff');
      assert.match(image.headers.get('cache-control'), /public/);
      const bytes = Buffer.from(await image.arrayBuffer());
      assert.deepEqual(bytes, TINY_PNG);

      // Le brouillon n'expose ni liste ni image.
      const draftImage = await fetch(`${base}/api/ads/${idC}/image`);
      assert.equal(draftImage.status, 404);
      const unknownImage = await fetch(`${base}/api/ads/ad_inconnue/image`);
      assert.equal(unknownImage.status, 404);

      // Mise à jour : titre, activation puis désactivation.
      const renamed = await call(base, 'PATCH', `/api/admin/ads/${idB}`, {
        admin: ADMIN,
        body: { title: 'Tournois du week-end', active: false },
      });
      assert.equal(renamed.status, 200, JSON.stringify(renamed.body));
      assert.equal(renamed.body.ad.title, 'Tournois du week-end');
      assert.equal(renamed.body.ad.active, false);
      const afterHide = await call(base, 'GET', '/api/ads');
      assert.deepEqual(afterHide.body.ads.map((ad) => ad.id), [idA]);

      const emptyUpdate = await call(base, 'PATCH', `/api/admin/ads/${idB}`, {
        admin: ADMIN,
        body: {},
      });
      assert.equal(emptyUpdate.status, 400, JSON.stringify(emptyUpdate.body));

      const conflict = await call(base, 'PATCH', `/api/admin/ads/${idA}`, {
        admin: ADMIN,
        body: {
          imageBase64: TINY_PNG.toString('base64'),
          removeImage: true,
        },
      });
      assert.equal(conflict.status, 400, JSON.stringify(conflict.body));

      const removed = await call(base, 'PATCH', `/api/admin/ads/${idA}`, {
        admin: ADMIN,
        body: { removeImage: true },
      });
      assert.equal(removed.status, 200, JSON.stringify(removed.body));
      assert.equal(removed.body.ad.hasImage, false);
      assert.equal(removed.body.ad.imageUrl, null);
      const removedImage = await fetch(`${base}/api/ads/${idA}/image`);
      assert.equal(removedImage.status, 404);
      const removedAdminImage = await fetch(
        `${base}/api/admin/ads/${idA}/image`,
        { headers: { 'x-admin-token': ADMIN } },
      );
      assert.equal(removedAdminImage.status, 404);

      const updatedImage = await call(base, 'PATCH', `/api/admin/ads/${idA}`, {
        admin: ADMIN,
        body: { imageBase64: TINY_PNG.toString('base64') },
      });
      assert.equal(updatedImage.status, 200, JSON.stringify(updatedImage.body));
      assert.equal(updatedImage.body.ad.hasImage, true);
      assert.match(updatedImage.body.ad.imageUrl, /^\/ads\/.+\/image\?v=\d+$/);
      const restoredImage = await fetch(`${base}/api${updatedImage.body.ad.imageUrl}`);
      assert.equal(restoredImage.status, 200);
      assert.deepEqual(Buffer.from(await restoredImage.arrayBuffer()), TINY_PNG);

      const deleted = await call(base, 'DELETE', `/api/admin/ads/${idC}`, {
        admin: ADMIN,
      });
      assert.equal(deleted.status, 200, JSON.stringify(deleted.body));
      const deletedAgain = await call(base, 'DELETE', `/api/admin/ads/${idC}`, {
        admin: ADMIN,
      });
      assert.equal(deletedAgain.status, 404, JSON.stringify(deletedAgain.body));

      const audit = await call(base, 'GET', '/api/admin/audit?targetType=ad&limit=50', {
        admin: ADMIN,
      });
      assert.equal(audit.status, 200, JSON.stringify(audit.body));
      const actions = new Set(audit.body.entries.map((entry) => entry.action));
      assert.ok(actions.has('ads.create'));
      assert.ok(actions.has('ads.update'));
      assert.ok(actions.has('ads.delete'));
      const createA = audit.body.entries.find(
        (entry) => entry.action === 'ads.create' && entry.targetId === idA,
      );
      assert.ok(createA, 'audit ads.create avec identifiant créé');
      assert.equal(createA.details.hasImage, true);
      const deleteC = audit.body.entries.find(
        (entry) => entry.action === 'ads.delete' && entry.targetId === idC,
      );
      assert.ok(deleteC, 'audit ads.delete');

      // Nettoyage pour les tests suivants.
      for (const id of [idA, idB]) {
        const removedAd = await call(base, 'DELETE', `/api/admin/ads/${id}`, {
          admin: ADMIN,
        });
        assert.equal(removedAd.status, 200, JSON.stringify(removedAd.body));
      }
    });

    test('publicités et configuration publique restent servies pendant la maintenance', async () => {
      const created = await call(base, 'POST', '/api/admin/ads', {
        admin: ADMIN,
        body: {
          title: 'Maintenance animée',
          body: 'Revenez vite, les gains continuent.',
          imageBase64: TINY_PNG.toString('base64'),
        },
      });
      assert.equal(created.status, 201, JSON.stringify(created.body));
      const id = created.body.ad.id;
      const imageUrl = created.body.ad.imageUrl;

      const maintenance = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { maintenanceEnabled: true },
      });
      assert.equal(maintenance.status, 200, JSON.stringify(maintenance.body));

      const blocked = await call(base, 'POST', '/api/football/bets', {
        body: {},
      });
      assert.equal(blocked.status, 503, JSON.stringify(blocked.body));
      assert.equal(blocked.body.code, 'maintenance');

      const ads = await call(base, 'GET', '/api/ads');
      assert.equal(ads.status, 200, JSON.stringify(ads.body));
      assert.ok(ads.body.ads.some((ad) => ad.id === id));
      const image = await fetch(`${base}/api${imageUrl}`);
      assert.equal(image.status, 200);
      const settings = await call(base, 'GET', '/api/settings/public');
      assert.equal(settings.status, 200);
      assert.equal(settings.body.maintenanceEnabled, true);
      const stats = await call(base, 'GET', '/api/stats/public');
      assert.equal(stats.status, 200);

      const restore = await call(base, 'PATCH', '/api/admin/settings', {
        admin: ADMIN,
        body: { maintenanceEnabled: false },
      });
      assert.equal(restore.status, 200, JSON.stringify(restore.body));
      const removed = await call(base, 'DELETE', `/api/admin/ads/${id}`, {
        admin: ADMIN,
      });
      assert.equal(removed.status, 200, JSON.stringify(removed.body));
    });
  });
}

suite('publicités et preuve sociale — stockage en mémoire', { pool: null });
suite('publicités et preuve sociale — stockage PostgreSQL (pg-mem)', {
  pool: createPgMemPool(),
});
