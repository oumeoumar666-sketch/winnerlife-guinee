'use strict';

// Tests de parité du stockage des intentions de paiement entre l'implémentation
// mémoire et l'implémentation PostgreSQL (exécutée sur pg-mem avec le vrai
// schéma src/schema.sql).

const { test, describe } = require('node:test');
const assert = require('node:assert/strict');

const { migrate } = require('../src/store');
const {
  MemoryPaymentStore,
  PostgresPaymentStore,
} = require('../src/payments_aggregator_store');

const T0 = Date.parse('2026-12-25T10:00:00.000Z');

function baseIntent(overrides = {}) {
  return {
    id: 'pi_default',
    reference: 'WL-DEP-DEFAULT01',
    kind: 'deposit',
    transaction_id: 'tx_default',
    user_id: 'user_1',
    amount_gnf: 50000,
    currency: 'GNF',
    phone_number: '+224622200001',
    operator: 'orange_money',
    provider: 'orange_money',
    provider_ref: null,
    provider_token: null,
    status: 'initiated',
    failure_code: null,
    failure_message: null,
    instructions: [],
    payment_url: null,
    metadata: {},
    callback_status: 'none',
    callback_attempts: 0,
    callback_next_attempt_at: null,
    callback_last_error: null,
    callback_delivered_at: null,
    created_at: new Date(T0).toISOString(),
    updated_at: new Date(T0).toISOString(),
    expires_at: null,
    completed_at: null,
    ...overrides,
  };
}

async function createStorage(kind) {
  const state = { nowMs: T0 };
  const clock = () => new Date(state.nowMs);
  const iso = (offsetMs = 0) => new Date(state.nowMs + offsetMs).toISOString();
  if (kind === 'memory') {
    return { store: new MemoryPaymentStore({ clock }), state, iso };
  }
  const { newDb } = require('pg-mem');
  const db = newDb();
  const { Pool } = db.adapters.createPg();
  const pool = new Pool();
  await migrate(pool);
  return { store: new PostgresPaymentStore(pool, { clock }), state, iso };
}

function storageSuite(name, kind) {
  describe(`stockage des intentions de paiement — ${name}`, () => {
    test('cycle de vie d’une intention, événements, filtres et compteurs', async () => {
      const { store, state, iso } = await createStorage(kind);

      const created = await store.createIntent(
        baseIntent({
          id: 'pi_1',
          reference: 'WL-DEP-AAAA111111',
          transaction_id: 'tx_1',
          instructions: ['Étape 1'],
          metadata: { returnUrl: 'https://app.test/return' },
          expires_at: iso(60_000),
          callback_next_attempt_at: iso(60_000),
        }),
      );
      assert.equal(created.inserted, true);
      assert.equal(created.intent.id, 'pi_1');
      assert.equal(created.intent.amount_gnf, 50000);
      assert.equal(created.intent.currency, 'GNF');
      assert.equal(created.intent.callback_status, 'none');
      assert.equal(created.intent.callback_attempts, 0);
      assert.deepEqual(created.intent.instructions, ['Étape 1']);
      assert.deepEqual(created.intent.metadata, { returnUrl: 'https://app.test/return' });
      assert.equal(created.intent.expires_at, iso(60_000));
      assert.equal(created.intent.created_at, iso(0));

      // Un second intent pour la même transaction est refusé (idempotence).
      const duplicate = await store.createIntent(
        baseIntent({
          id: 'pi_dup',
          reference: 'WL-DEP-OTHER00001',
          transaction_id: 'tx_1',
        }),
      );
      assert.equal(duplicate.inserted, false);
      assert.equal(duplicate.intent.id, 'pi_1');

      assert.equal((await store.getIntent('pi_1')).reference, 'WL-DEP-AAAA111111');
      assert.equal((await store.getIntentByReference('WL-DEP-AAAA111111')).id, 'pi_1');
      assert.equal((await store.getIntentByTransaction('tx_1')).id, 'pi_1');
      assert.equal(await store.getIntent('inconnu'), null);
      assert.equal(await store.getIntentByReference('WL-DEP-INCONNU'), null);
      assert.equal(await store.getIntentByTransaction('tx_inconnu'), null);

      state.nowMs = T0 + 5000;
      const updated = await store.updateIntent('pi_1', {
        status: 'pending',
        provider_ref: 'or-ref-1',
        provider_token: 'pay-token-1',
        payment_url: 'https://orange.test/pay/1',
        instructions: ['Étape 1', 'Étape 2'],
        metadata: { returnUrl: 'https://app.test/return', manualReview: { code: 'test' } },
        callback_status: 'pending',
        callback_attempts: 1,
        callback_next_attempt_at: iso(60_000),
        callback_last_error: 'erreur test',
        failure_code: null,
      });
      assert.equal(updated.status, 'pending');
      assert.equal(updated.provider_ref, 'or-ref-1');
      assert.equal(updated.provider_token, 'pay-token-1');
      assert.equal(updated.payment_url, 'https://orange.test/pay/1');
      assert.deepEqual(updated.instructions, ['Étape 1', 'Étape 2']);
      assert.deepEqual(updated.metadata, {
        returnUrl: 'https://app.test/return',
        manualReview: { code: 'test' },
      });
      assert.equal(updated.callback_status, 'pending');
      assert.equal(updated.callback_attempts, 1);
      assert.equal(updated.callback_next_attempt_at, iso(60_000));
      assert.equal(updated.callback_last_error, 'erreur test');
      assert.equal(updated.failure_code, null);
      assert.equal(updated.updated_at, iso(0));
      assert.equal(
        updated.expires_at,
        new Date(T0 + 60_000).toISOString(),
        'expires_at ne doit pas être écrasé',
      );
      assert.equal(await store.updateIntent('inconnu', { status: 'failed' }), null);

      const event1 = await store.addEvent('pi_1', 'created', 'Intention créée', { amountGNF: 50000 });
      state.nowMs = T0 + 6000;
      const event2 = await store.addEvent('pi_1', 'provider_update', null, { status: 'pending' });
      assert.equal(typeof event1, 'number');
      assert.ok(event2 > event1, 'les identifiants d’événements doivent croître');
      const events = await store.listEvents('pi_1', 10);
      assert.equal(events.length, 2);
      assert.equal(events[0].event_type, 'provider_update');
      assert.equal(events[0].message, null);
      assert.deepEqual(events[0].data, { status: 'pending' });
      assert.equal(events[0].created_at, iso(0));
      assert.equal(events[1].event_type, 'created');
      assert.equal(events[1].message, 'Intention créée');
      assert.deepEqual(events[1].data, { amountGNF: 50000 });

      // Deuxième intention (retrait) pour vérifier tri et filtres.
      state.nowMs = T0 + 10_000;
      const withdrawal = await store.createIntent(
        baseIntent({
          id: 'pi_2',
          reference: 'WL-WDR-BBBB222222',
          kind: 'withdrawal',
          transaction_id: 'tx_2',
          amount_gnf: 20000,
          operator: null,
          status: 'succeeded',
          callback_status: 'delivered',
          callback_attempts: 1,
          callback_delivered_at: iso(0),
          completed_at: iso(0),
        }),
      );
      assert.equal(withdrawal.inserted, true);
      assert.equal(withdrawal.intent.operator, null);
      assert.equal(withdrawal.intent.callback_delivered_at, iso(0));

      const all = await store.listIntents({});
      assert.equal(all.total, 2);
      assert.equal(all.limit, 100);
      assert.equal(all.offset, 0);
      assert.deepEqual(all.intents.map((row) => row.id), ['pi_2', 'pi_1']);

      const page = await store.listIntents({ limit: 1, offset: 1 });
      assert.equal(page.total, 2);
      assert.equal(page.limit, 1);
      assert.equal(page.offset, 1);
      assert.deepEqual(page.intents.map((row) => row.id), ['pi_1']);

      const onlyWithdrawals = await store.listIntents({ kind: 'withdrawal' });
      assert.deepEqual(onlyWithdrawals.intents.map((row) => row.id), ['pi_2']);
      const onlyPending = await store.listIntents({ status: 'pending' });
      assert.deepEqual(onlyPending.intents.map((row) => row.id), ['pi_1']);
      const onlyDelivered = await store.listIntents({ callbackStatus: 'delivered' });
      assert.deepEqual(onlyDelivered.intents.map((row) => row.id), ['pi_2']);
      const empty = await store.listIntents({ kind: 'deposit', status: 'succeeded' });
      assert.equal(empty.total, 0);
      assert.deepEqual(empty.intents, []);
      assert.equal((await store.listIntents({ limit: 500 })).limit, 200);

      const counts = await store.counts();
      assert.deepEqual(counts, {
        byStatus: {
          pending: { count: 1, amountGNF: 50000 },
          succeeded: { count: 1, amountGNF: 20000 },
        },
        byKind: {
          deposit: { count: 1, amountGNF: 50000 },
          withdrawal: { count: 1, amountGNF: 20000 },
        },
        callbacks: { pending: 1, delivered: 1 },
        webhooks: { total: 0, invalid: 0 },
      });
    });

    test('webhooks : unicité (fournisseur, clé), mise à jour et rejets comptés', async () => {
      const { store, state, iso } = await createStorage(kind);

      assert.equal(
        await store.recordWebhook(
          'orange_money',
          'event:e1',
          { order_id: 'WL-DEP-1', amount: 50000 },
          { signatureValid: true, result: 'received' },
        ),
        true,
      );
      assert.equal(
        await store.recordWebhook('orange_money', 'event:e1', { other: true }, { result: 'received' }),
        false,
        'un même événement fournisseur ne doit être enregistré qu’une fois',
      );
      assert.equal(
        await store.recordWebhook('sandbox', 'event:e1', {}, { signatureValid: true, result: 'received' }),
        true,
        'la clé d’unicité inclut le fournisseur',
      );

      const stored = await store.getWebhook('orange_money', 'event:e1');
      assert.equal(stored.provider, 'orange_money');
      assert.equal(stored.event_key, 'event:e1');
      assert.equal(stored.signature_valid, true);
      assert.deepEqual(stored.payload, { order_id: 'WL-DEP-1', amount: 50000 });
      assert.equal(stored.result, 'received');
      assert.equal(stored.intent_id, null);
      assert.equal(stored.received_at, iso(0));

      state.nowMs = T0 + 1000;
      await store.updateWebhook('orange_money', 'event:e1', { result: 'succeeded', intentId: 'pi_1' });
      let updated = await store.getWebhook('orange_money', 'event:e1');
      assert.equal(updated.result, 'succeeded');
      assert.equal(updated.intent_id, 'pi_1');

      await store.updateWebhook('orange_money', 'event:e1', { result: 'lookup_failed' });
      updated = await store.getWebhook('orange_money', 'event:e1');
      assert.equal(updated.result, 'lookup_failed');
      assert.equal(updated.intent_id, 'pi_1', 'intent_id conservé si non fourni');

      assert.equal(
        await store.recordWebhook(
          'orange_money',
          'invalid:abc123',
          { order_id: 'WL-DEP-1' },
          { signatureValid: false, result: 'invalid_signature' },
        ),
        true,
      );
      assert.equal(
        (await store.getWebhook('sandbox', 'event:e1')).signature_valid,
        true,
      );
      assert.equal(await store.getWebhook('orange_money', 'absent'), null);

      const counts = await store.counts();
      assert.deepEqual(counts.webhooks, { total: 3, invalid: 1 });
    });

    test('files d’attente : rappels dus, rapprochement et dépôts expirés', async () => {
      const { store, iso } = await createStorage(kind);

      const intents = [
        baseIntent({ id: 'pi_done', reference: 'WL-DEP-DONE000001', transaction_id: 'tx_done', status: 'succeeded', callback_status: 'delivered', updated_at: iso(-100_000) }),
        baseIntent({ id: 'pi_exp', reference: 'WL-DEP-EXP0000001', transaction_id: 'tx_exp', status: 'pending', updated_at: iso(-200_000), expires_at: iso(-1000) }),
        baseIntent({ id: 'pi_wd', reference: 'WL-WDR-WD00000001', transaction_id: 'tx_wd', kind: 'withdrawal', amount_gnf: 20000, status: 'processing', updated_at: iso(-100_000) }),
        baseIntent({ id: 'pi_mr', reference: 'WL-DEP-MR00000001', transaction_id: 'tx_mr', status: 'manual_review', updated_at: iso(-300_000) }),
        baseIntent({ id: 'pi_fresh', reference: 'WL-DEP-FRESH00001', transaction_id: 'tx_fresh', status: 'pending', updated_at: iso(-5000), expires_at: iso(60_000) }),
        baseIntent({ id: 'pi_a', reference: 'WL-DEP-AAAAAAAAA1', transaction_id: 'tx_a', status: 'succeeded', callback_status: 'pending', callback_next_attempt_at: iso(-20_000), updated_at: iso(-50_000) }),
        baseIntent({ id: 'pi_b', reference: 'WL-DEP-BBBBBBBBB1', transaction_id: 'tx_b', status: 'succeeded', callback_status: 'pending', callback_next_attempt_at: iso(30_000), updated_at: iso(-50_000) }),
        baseIntent({ id: 'pi_c', reference: 'WL-DEP-CCCCCCCCC1', transaction_id: 'tx_c', status: 'succeeded', callback_status: 'pending', callback_next_attempt_at: iso(-10_000), updated_at: iso(-40_000) }),
        baseIntent({ id: 'pi_d', reference: 'WL-WDR-DDDDDDDDD1', transaction_id: 'tx_d', kind: 'withdrawal', amount_gnf: 15000, status: 'failed', callback_status: 'failed', updated_at: iso(-70_000) }),
        baseIntent({ id: 'pi_e', reference: 'WL-DEP-EEEEEEEEE1', transaction_id: 'tx_e', status: 'succeeded', callback_status: 'delivered', callback_next_attempt_at: iso(-90_000), updated_at: iso(-80_000) }),
      ];
      for (const intent of intents) {
        const result = await store.createIntent(intent);
        assert.equal(result.inserted, true, intent.id);
      }

      const dueNow = await store.dueCallbacks(iso(0), 50);
      assert.deepEqual(dueNow.map((row) => row.id), ['pi_a', 'pi_c']);
      assert.deepEqual((await store.dueCallbacks(iso(0), 1)).map((row) => row.id), ['pi_a']);
      assert.deepEqual((await store.dueCallbacks(iso(-15_000), 50)).map((row) => row.id), ['pi_a']);
      assert.deepEqual((await store.dueCallbacks(iso(-25_000), 50)).map((row) => row.id), []);

      const toReconcile = await store.pendingForReconcile(iso(-20_000), 50);
      assert.deepEqual(toReconcile.map((row) => row.id), ['pi_exp', 'pi_wd']);
      assert.deepEqual(
        (await store.pendingForReconcile(iso(-20_000), 1)).map((row) => row.id),
        ['pi_exp'],
      );
      assert.deepEqual(
        (await store.pendingForReconcile(iso(0), 50)).map((row) => row.id),
        ['pi_exp', 'pi_wd', 'pi_fresh'],
      );

      assert.deepEqual((await store.expiredDeposits(iso(0), 50)).map((row) => row.id), ['pi_exp']);
      assert.deepEqual(await store.expiredDeposits(iso(-2000), 50), []);

      const counts = await store.counts();
      assert.deepEqual(counts.callbacks, { pending: 3, delivered: 2, failed: 1 });
    });

    test('rapprochements : création, clôture, tri et dernier exécuté', async () => {
      const { store, state, iso } = await createStorage(kind);

      await store.createReconciliationRun('rec_1', iso(0));
      state.nowMs = T0 + 1000;
      await store.finishReconciliationRun('rec_1', {
        finishedAt: iso(0),
        checked: 3,
        updated: 1,
        manualReview: 1,
        errors: 0,
        details: [{ intentId: 'pi_1', from: 'pending', to: 'manual_review' }],
      });

      state.nowMs = T0 + 2000;
      await store.createReconciliationRun('rec_2', iso(0));
      state.nowMs = T0 + 3000;
      await store.finishReconciliationRun('rec_2', {
        finishedAt: iso(0),
        checked: 0,
        updated: 0,
        manualReview: 0,
        errors: 0,
        details: [],
      });
      // Clôturer un identifiant inconnu ne doit rien casser.
      await store.finishReconciliationRun('rec_inconnu', { finishedAt: iso(0) });

      const runs = await store.listReconciliationRuns(10);
      assert.deepEqual(runs.map((run) => run.id), ['rec_2', 'rec_1']);
      assert.equal(runs[1].started_at, new Date(T0).toISOString());
      assert.equal(runs[1].finished_at, new Date(T0 + 1000).toISOString());
      assert.equal(runs[1].checked, 3);
      assert.equal(runs[1].updated, 1);
      assert.equal(runs[1].manual_review, 1);
      assert.equal(runs[1].errors, 0);
      assert.deepEqual(runs[1].details, [
        { intentId: 'pi_1', from: 'pending', to: 'manual_review' },
      ]);
      assert.equal(runs[0].started_at, new Date(T0 + 2000).toISOString());
      assert.equal(runs[0].finished_at, new Date(T0 + 3000).toISOString());
      assert.deepEqual(runs[0].details, []);

      assert.deepEqual((await store.listReconciliationRuns(1)).map((run) => run.id), ['rec_2']);
      assert.equal((await store.lastReconciliationRun()).id, 'rec_2');
    });
  });
}

storageSuite('mémoire', 'memory');
storageSuite('PostgreSQL (pg-mem)', 'postgres');
