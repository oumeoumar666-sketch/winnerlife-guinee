'use strict';

// Persistance des intentions de paiement de l'agrégateur interne.
//
// Deux implémentations derrière la même interface :
//   - MemoryPaymentStore  : développement et tests (perdu au redémarrage) ;
//   - PostgresPaymentStore : base PostgreSQL du backend WinnerLife (tables
//     `payment_intents`, `payment_events`, `webhook_events`,
//     `reconciliation_runs` déclarées dans src/schema.sql).
//
// Le backend Node garde la vérité comptable (soldes + table `transactions`) ;
// ces tables ne contiennent que le suivi des intentions, les événements, les
// webhooks reçus et l'historique des rapprochements. Les lignes sont exposées
// en snake_case, comme dans le service Python de référence
// (`payments/app/storage.py`), pour que l'orchestrateur reste un portage direct.

const MAX_LIST_LIMIT = 200;

function clampLimit(value, fallback, max = MAX_LIST_LIMIT) {
  const numeric = Number.parseInt(value, 10);
  if (!Number.isFinite(numeric)) return fallback;
  return Math.max(1, Math.min(numeric, max));
}

function nonNegativeInt(value, fallback = 0) {
  const numeric = Number.parseInt(value, 10);
  if (!Number.isFinite(numeric) || numeric < 0) return fallback;
  return numeric;
}

function dumps(value) {
  return JSON.stringify(value ?? null);
}

function loads(text, fallback) {
  const isArray = Array.isArray(fallback);
  const accept = (decoded) =>
    isArray
      ? Array.isArray(decoded)
      : decoded !== null && typeof decoded === 'object' && !Array.isArray(decoded);
  if (text === null || text === undefined || text === '') return fallback;
  if (typeof text === 'object') return accept(text) ? text : fallback;
  try {
    const decoded = JSON.parse(String(text));
    return accept(decoded) ? decoded : fallback;
  } catch {
    return fallback;
  }
}

function toIso(value) {
  if (value === null || value === undefined || value === '') return null;
  if (value instanceof Date) return value.toISOString();
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? String(value) : parsed.toISOString();
}

function defaultClock() {
  return new Date();
}

function currentIso(clock) {
  const value = clock();
  return (value instanceof Date ? value : new Date(value)).toISOString();
}

const INTENT_UPDATE_COLUMNS = {
  provider_ref: 'provider_ref',
  provider_token: 'provider_token',
  status: 'status',
  failure_code: 'failure_code',
  failure_message: 'failure_message',
  payment_url: 'payment_url',
  callback_status: 'callback_status',
  callback_attempts: 'callback_attempts',
  callback_next_attempt_at: 'callback_next_attempt_at',
  callback_last_error: 'callback_last_error',
  callback_delivered_at: 'callback_delivered_at',
  updated_at: 'updated_at',
  expires_at: 'expires_at',
  completed_at: 'completed_at',
};

/** Traduit les champs métier d'`updateIntent` en colonnes SQL. */
function intentUpdateEntries(fields) {
  const entries = {};
  for (const [key, value] of Object.entries(fields || {})) {
    if (key === 'instructions') entries.instructions_json = dumps(Array.isArray(value) ? value : []);
    else if (key === 'metadata') entries.metadata_json = dumps(value || {});
    else if (INTENT_UPDATE_COLUMNS[key]) entries[INTENT_UPDATE_COLUMNS[key]] = value ?? null;
  }
  return entries;
}

const INTENT_INSERT_COLUMNS = [
  'id',
  'reference',
  'kind',
  'transaction_id',
  'user_id',
  'amount_gnf',
  'currency',
  'phone_number',
  'operator',
  'provider',
  'provider_ref',
  'provider_token',
  'status',
  'failure_code',
  'failure_message',
  'instructions_json',
  'payment_url',
  'metadata_json',
  'callback_status',
  'callback_attempts',
  'callback_next_attempt_at',
  'callback_last_error',
  'callback_delivered_at',
  'created_at',
  'updated_at',
  'expires_at',
  'completed_at',
];

function intentInsertValues(intent) {
  return {
    id: intent.id,
    reference: intent.reference,
    kind: intent.kind,
    transaction_id: intent.transaction_id,
    user_id: intent.user_id,
    amount_gnf: Math.trunc(Number(intent.amount_gnf)),
    currency: intent.currency || 'GNF',
    phone_number: intent.phone_number ?? null,
    operator: intent.operator ?? null,
    provider: intent.provider,
    provider_ref: intent.provider_ref ?? null,
    provider_token: intent.provider_token ?? null,
    status: intent.status,
    failure_code: intent.failure_code ?? null,
    failure_message: intent.failure_message ?? null,
    instructions_json: dumps(Array.isArray(intent.instructions) ? intent.instructions : []),
    payment_url: intent.payment_url ?? null,
    metadata_json: dumps(intent.metadata || {}),
    callback_status: intent.callback_status || 'none',
    callback_attempts: Math.trunc(Number(intent.callback_attempts || 0)),
    callback_next_attempt_at: intent.callback_next_attempt_at ?? null,
    callback_last_error: intent.callback_last_error ?? null,
    callback_delivered_at: intent.callback_delivered_at ?? null,
    created_at: intent.created_at,
    updated_at: intent.updated_at || intent.created_at,
    expires_at: intent.expires_at ?? null,
    completed_at: intent.completed_at ?? null,
  };
}

function decodeIntentRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    reference: row.reference,
    kind: row.kind,
    transaction_id: row.transaction_id,
    user_id: row.user_id,
    amount_gnf: Number(row.amount_gnf || 0),
    currency: row.currency || 'GNF',
    phone_number: row.phone_number ?? null,
    operator: row.operator ?? null,
    provider: row.provider,
    provider_ref: row.provider_ref ?? null,
    provider_token: row.provider_token ?? null,
    status: row.status,
    failure_code: row.failure_code ?? null,
    failure_message: row.failure_message ?? null,
    instructions: loads(row.instructions_json, []),
    payment_url: row.payment_url ?? null,
    metadata: loads(row.metadata_json, {}),
    callback_status: row.callback_status || 'none',
    callback_attempts: Number(row.callback_attempts || 0),
    callback_next_attempt_at: toIso(row.callback_next_attempt_at),
    callback_last_error: row.callback_last_error ?? null,
    callback_delivered_at: toIso(row.callback_delivered_at),
    created_at: toIso(row.created_at),
    updated_at: toIso(row.updated_at),
    expires_at: toIso(row.expires_at),
    completed_at: toIso(row.completed_at),
  };
}

function decodeEventRow(row) {
  if (!row) return null;
  return {
    id: Number(row.id),
    intent_id: row.intent_id,
    event_type: row.event_type,
    message: row.message ?? null,
    data: loads(row.data_json, {}),
    created_at: toIso(row.created_at),
  };
}

function decodeWebhookRow(row) {
  if (!row) return null;
  return {
    id: Number(row.id),
    provider: row.provider,
    event_key: row.event_key,
    received_at: toIso(row.received_at),
    signature_valid: Boolean(Number(row.signature_valid)),
    payload: loads(row.payload_json, {}),
    result: row.result ?? null,
    intent_id: row.intent_id ?? null,
  };
}

function decodeRunRow(row) {
  if (!row) return null;
  return {
    id: row.id,
    started_at: toIso(row.started_at),
    finished_at: toIso(row.finished_at),
    checked: Number(row.checked || 0),
    updated: Number(row.updated || 0),
    manual_review: Number(row.manual_review || 0),
    errors: Number(row.errors || 0),
    details: loads(row.details_json, []),
  };
}

function clone(value) {
  return value === null || value === undefined ? value : JSON.parse(JSON.stringify(value));
}

function webhookKey(provider, eventKey) {
  return `${provider}\u0000${eventKey}`;
}

// ---------------------------------------------------------------------------
// Stockage en mémoire (développement, tests)
// ---------------------------------------------------------------------------

class MemoryPaymentStore {
  constructor({ clock = defaultClock } = {}) {
    this.clock = clock;
    this.intents = new Map();
    this.intentByReference = new Map();
    this.intentByTransaction = new Map();
    this.events = [];
    this._nextEventId = 1;
    this.webhooks = new Map();
    this._nextWebhookId = 1;
    this.runs = [];
  }

  async createIntent(intent) {
    const existingId = this.intentByTransaction.get(intent.transaction_id);
    const existingByTransaction = existingId ? this.intents.get(existingId) : null;
    if (
      existingByTransaction ||
      this.intents.has(intent.id) ||
      this.intentByReference.has(intent.reference)
    ) {
      return {
        intent: existingByTransaction ? clone(existingByTransaction) : null,
        inserted: false,
      };
    }
    const row = decodeIntentRow(intentInsertValues(intent));
    row.updated_at = row.updated_at || row.created_at;
    this.intents.set(row.id, row);
    this.intentByReference.set(row.reference, row.id);
    this.intentByTransaction.set(row.transaction_id, row.id);
    return { intent: clone(row), inserted: true };
  }

  async getIntent(intentId) {
    const row = this.intents.get(String(intentId));
    return row ? clone(row) : null;
  }

  async getIntentByReference(reference) {
    const id = this.intentByReference.get(String(reference));
    return id ? this.getIntent(id) : null;
  }

  async getIntentByTransaction(transactionId) {
    const id = this.intentByTransaction.get(String(transactionId));
    return id ? this.getIntent(id) : null;
  }

  async updateIntent(intentId, fields = {}) {
    const row = this.intents.get(String(intentId));
    if (!row) return null;
    const entries = intentUpdateEntries(fields);
    if (!('updated_at' in entries)) entries.updated_at = currentIso(this.clock);
    for (const [column, value] of Object.entries(entries)) {
      if (column === 'instructions_json') row.instructions = loads(value, []);
      else if (column === 'metadata_json') row.metadata = loads(value, {});
      else if (column === 'amount_gnf' || column === 'callback_attempts') row[column] = Number(value || 0);
      else row[column] = value;
    }
    return clone(row);
  }

  async listIntents({ kind = null, status = null, callbackStatus = null, limit = 100, offset = 0 } = {}) {
    const filtered = [...this.intents.values()]
      .filter(
        (row) =>
          (!kind || row.kind === kind) &&
          (!status || row.status === status) &&
          (!callbackStatus || row.callback_status === callbackStatus),
      )
      .sort((a, b) => {
        const byDate = String(b.created_at).localeCompare(String(a.created_at));
        if (byDate !== 0) return byDate;
        return String(b.id).localeCompare(String(a.id));
      });
    const safeLimit = clampLimit(limit, 100);
    const safeOffset = nonNegativeInt(offset, 0);
    return {
      intents: clone(filtered.slice(safeOffset, safeOffset + safeLimit)),
      total: filtered.length,
      limit: safeLimit,
      offset: safeOffset,
    };
  }

  async addEvent(intentId, eventType, message = null, data = {}) {
    const id = this._nextEventId++;
    this.events.push({
      id,
      intent_id: String(intentId),
      event_type: String(eventType),
      message: message === undefined || message === null ? null : String(message),
      data: clone(data || {}),
      created_at: currentIso(this.clock),
    });
    return id;
  }

  async listEvents(intentId, limit = 100) {
    const safeLimit = clampLimit(limit, 100);
    return clone(
      this.events
        .filter((event) => event.intent_id === String(intentId))
        .sort((a, b) => b.id - a.id)
        .slice(0, safeLimit),
    );
  }

  async recordWebhook(
    provider,
    eventKey,
    payload,
    { signatureValid = false, result = 'received', intentId = null } = {},
  ) {
    const key = webhookKey(provider, eventKey);
    if (this.webhooks.has(key)) return false;
    this.webhooks.set(key, {
      id: this._nextWebhookId++,
      provider,
      event_key: eventKey,
      received_at: currentIso(this.clock),
      signature_valid: Boolean(signatureValid),
      payload: clone(payload || {}),
      result,
      intent_id: intentId ?? null,
    });
    return true;
  }

  async getWebhook(provider, eventKey) {
    const row = this.webhooks.get(webhookKey(provider, eventKey));
    return row ? clone(row) : null;
  }

  async updateWebhook(provider, eventKey, { result, intentId = null } = {}) {
    const row = this.webhooks.get(webhookKey(provider, eventKey));
    if (!row) return;
    if (result !== undefined) row.result = result;
    if (intentId) row.intent_id = intentId;
  }

  async dueCallbacks(nowIso, limit = 50) {
    const safeLimit = clampLimit(limit, 50);
    return clone(
      [...this.intents.values()]
        .filter(
          (row) =>
            row.callback_status === 'pending' &&
            (row.callback_next_attempt_at == null || row.callback_next_attempt_at <= nowIso),
        )
        .sort((a, b) => {
          // Comme PostgreSQL (NULLS LAST en tri croissant) : une intention
          // sans date de prochain essai passe après celles qui en ont une.
          const nextA = a.callback_next_attempt_at || '9999';
          const nextB = b.callback_next_attempt_at || '9999';
          const byNext = nextA.localeCompare(nextB);
          if (byNext !== 0) return byNext;
          return String(a.updated_at).localeCompare(String(b.updated_at));
        })
        .slice(0, safeLimit),
    );
  }

  async pendingForReconcile(cutoffIso, limit = 200) {
    const safeLimit = clampLimit(limit, 200);
    return clone(
      [...this.intents.values()]
        .filter(
          (row) =>
            ['initiated', 'pending', 'processing'].includes(row.status) &&
            String(row.updated_at) <= cutoffIso,
        )
        .sort((a, b) => String(a.updated_at).localeCompare(String(b.updated_at)))
        .slice(0, safeLimit),
    );
  }

  async expiredDeposits(nowIso, limit = 200) {
    const safeLimit = clampLimit(limit, 200);
    return clone(
      [...this.intents.values()]
        .filter(
          (row) =>
            row.kind === 'deposit' &&
            ['initiated', 'pending'].includes(row.status) &&
            row.expires_at != null &&
            row.expires_at <= nowIso,
        )
        .sort((a, b) => String(a.expires_at).localeCompare(String(b.expires_at)))
        .slice(0, safeLimit),
    );
  }

  async counts() {
    const byStatus = {};
    const byKind = {};
    const callbacks = {};
    for (const row of this.intents.values()) {
      const statusBucket = byStatus[row.status] || { count: 0, amountGNF: 0 };
      statusBucket.count += 1;
      statusBucket.amountGNF += Number(row.amount_gnf || 0);
      byStatus[row.status] = statusBucket;
      const kindBucket = byKind[row.kind] || { count: 0, amountGNF: 0 };
      kindBucket.count += 1;
      kindBucket.amountGNF += Number(row.amount_gnf || 0);
      byKind[row.kind] = kindBucket;
      if (row.callback_status && row.callback_status !== 'none') {
        callbacks[row.callback_status] = (callbacks[row.callback_status] || 0) + 1;
      }
    }
    let invalid = 0;
    for (const webhook of this.webhooks.values()) {
      if (webhook.result === 'invalid_signature') invalid += 1;
    }
    return {
      byStatus,
      byKind,
      callbacks,
      webhooks: { total: this.webhooks.size, invalid },
    };
  }

  async createReconciliationRun(runId, startedAt) {
    this.runs.push({
      id: String(runId),
      started_at: startedAt,
      finished_at: null,
      checked: 0,
      updated: 0,
      manual_review: 0,
      errors: 0,
      details: [],
    });
  }

  async finishReconciliationRun(
    runId,
    { finishedAt, checked = 0, updated = 0, manualReview = 0, errors = 0, details = [] } = {},
  ) {
    const row = this.runs.find((run) => run.id === String(runId));
    if (!row) return;
    row.finished_at = finishedAt ?? null;
    row.checked = Number(checked || 0);
    row.updated = Number(updated || 0);
    row.manual_review = Number(manualReview || 0);
    row.errors = Number(errors || 0);
    row.details = clone(Array.isArray(details) ? details : []);
  }

  async listReconciliationRuns(limit = 20) {
    const safeLimit = clampLimit(limit, 20, 100);
    return clone(
      [...this.runs]
        .sort((a, b) => {
          const byDate = String(b.started_at).localeCompare(String(a.started_at));
          if (byDate !== 0) return byDate;
          return String(b.id).localeCompare(String(a.id));
        })
        .slice(0, safeLimit),
    );
  }

  async lastReconciliationRun() {
    const runs = await this.listReconciliationRuns(1);
    return runs[0] ?? null;
  }
}

// ---------------------------------------------------------------------------
// Stockage PostgreSQL (backend Render / Supabase / VPS)
// ---------------------------------------------------------------------------

class PostgresPaymentStore {
  constructor(pool, { clock = defaultClock } = {}) {
    if (!pool || typeof pool.query !== 'function') {
      throw new Error('Pool PostgreSQL requis pour le stockage des paiements');
    }
    this.pool = pool;
    this.clock = clock;
  }

  async createIntent(intent) {
    // Pré-contrôle explicite (id, référence, transaction) puis insertion
    // protégée par `on conflict do nothing` contre les courses concurrentes.
    if (
      (await this.getIntentByTransaction(intent.transaction_id)) !== null ||
      (await this.getIntent(intent.id)) !== null ||
      (await this.getIntentByReference(intent.reference)) !== null
    ) {
      return {
        intent: await this.getIntentByTransaction(intent.transaction_id),
        inserted: false,
      };
    }
    const values = intentInsertValues(intent);
    const placeholders = INTENT_INSERT_COLUMNS.map((_, index) => `$${index + 1}`).join(', ');
    const params = INTENT_INSERT_COLUMNS.map((column) => values[column]);
    const inserted = await this.pool.query(
      `insert into payment_intents (${INTENT_INSERT_COLUMNS.join(', ')})
       values (${placeholders})
       on conflict do nothing
       returning id`,
      params,
    );
    if (inserted.rowCount > 0) {
      return { intent: await this.getIntent(intent.id), inserted: true };
    }
    const existing = await this.getIntentByTransaction(intent.transaction_id);
    return { intent: existing, inserted: false };
  }

  async getIntent(intentId) {
    const result = await this.pool.query('select * from payment_intents where id = $1', [
      String(intentId),
    ]);
    return result.rowCount ? decodeIntentRow(result.rows[0]) : null;
  }

  async getIntentByReference(reference) {
    const result = await this.pool.query('select * from payment_intents where reference = $1', [
      String(reference),
    ]);
    return result.rowCount ? decodeIntentRow(result.rows[0]) : null;
  }

  async getIntentByTransaction(transactionId) {
    const result = await this.pool.query(
      'select * from payment_intents where transaction_id = $1',
      [String(transactionId)],
    );
    return result.rowCount ? decodeIntentRow(result.rows[0]) : null;
  }

  async updateIntent(intentId, fields = {}) {
    const entries = intentUpdateEntries(fields);
    if (!('updated_at' in entries)) entries.updated_at = currentIso(this.clock);
    const columns = Object.keys(entries);
    if (!columns.length) return this.getIntent(intentId);
    const assignments = columns.map((column, index) => `${column} = $${index + 1}`).join(', ');
    const params = columns.map((column) => entries[column]);
    params.push(String(intentId));
    await this.pool.query(
      `update payment_intents set ${assignments} where id = $${params.length}`,
      params,
    );
    return this.getIntent(intentId);
  }

  async listIntents({ kind = null, status = null, callbackStatus = null, limit = 100, offset = 0 } = {}) {
    const where = [];
    const params = [];
    if (kind) {
      params.push(kind);
      where.push(`kind = $${params.length}`);
    }
    if (status) {
      params.push(status);
      where.push(`status = $${params.length}`);
    }
    if (callbackStatus) {
      params.push(callbackStatus);
      where.push(`callback_status = $${params.length}`);
    }
    const clause = where.length ? ` where ${where.join(' and ')}` : '';
    const safeLimit = clampLimit(limit, 100);
    const safeOffset = nonNegativeInt(offset, 0);
    const totalResult = await this.pool.query(
      `select count(*) as total from payment_intents${clause}`,
      params,
    );
    const limitIndex = params.length + 1;
    const offsetIndex = params.length + 2;
    const rows = await this.pool.query(
      `select * from payment_intents${clause}
       order by created_at desc, id desc
       limit $${limitIndex} offset $${offsetIndex}`,
      [...params, safeLimit, safeOffset],
    );
    return {
      intents: rows.rows.map(decodeIntentRow),
      total: Number(totalResult.rows[0]?.total || 0),
      limit: safeLimit,
      offset: safeOffset,
    };
  }

  async addEvent(intentId, eventType, message = null, data = {}) {
    const result = await this.pool.query(
      `insert into payment_events (intent_id, event_type, message, data_json, created_at)
       values ($1, $2, $3, $4, $5)
       returning id`,
      [
        String(intentId),
        String(eventType),
        message === undefined || message === null ? null : String(message),
        dumps(data || {}),
        currentIso(this.clock),
      ],
    );
    return Number(result.rows[0]?.id || 0);
  }

  async listEvents(intentId, limit = 100) {
    const safeLimit = clampLimit(limit, 100);
    const result = await this.pool.query(
      `select * from payment_events where intent_id = $1 order by id desc limit $2`,
      [String(intentId), safeLimit],
    );
    return result.rows.map(decodeEventRow);
  }

  async recordWebhook(
    provider,
    eventKey,
    payload,
    { signatureValid = false, result = 'received', intentId = null } = {},
  ) {
    // Pré-contrôle puis insertion `on conflict do nothing` : en cas de course
    // concurrente, la contrainte unique (provider, event_key) lève 23505 et
    // l'événement est simplement considéré comme déjà traité.
    const existing = await this.pool.query(
      'select id from webhook_events where provider = $1 and event_key = $2',
      [provider, eventKey],
    );
    if (existing.rowCount > 0) return false;
    try {
      const inserted = await this.pool.query(
        `insert into webhook_events
           (provider, event_key, received_at, signature_valid, payload_json, result, intent_id)
         values ($1, $2, $3, $4, $5, $6, $7)
         on conflict do nothing
         returning id`,
        [
          provider,
          eventKey,
          currentIso(this.clock),
          signatureValid ? 1 : 0,
          dumps(payload || {}),
          result,
          intentId ?? null,
        ],
      );
      return inserted.rowCount > 0;
    } catch (error) {
      if (error && (error.code === '23505' || /duplicate key|unique/i.test(String(error.message)))) {
        return false;
      }
      throw error;
    }
  }

  async getWebhook(provider, eventKey) {
    const result = await this.pool.query(
      'select * from webhook_events where provider = $1 and event_key = $2',
      [provider, eventKey],
    );
    return result.rowCount ? decodeWebhookRow(result.rows[0]) : null;
  }

  async updateWebhook(provider, eventKey, { result, intentId = null } = {}) {
    if (intentId) {
      await this.pool.query(
        `update webhook_events set result = $1, intent_id = $2
          where provider = $3 and event_key = $4`,
        [result ?? null, intentId, provider, eventKey],
      );
    } else if (result !== undefined) {
      await this.pool.query(
        'update webhook_events set result = $1 where provider = $2 and event_key = $3',
        [result, provider, eventKey],
      );
    }
  }

  async dueCallbacks(nowIso, limit = 50) {
    const safeLimit = clampLimit(limit, 50);
    const result = await this.pool.query(
      `select * from payment_intents
        where callback_status = 'pending'
          and (callback_next_attempt_at is null or callback_next_attempt_at <= $1)
        order by callback_next_attempt_at asc, updated_at asc
        limit $2`,
      [nowIso, safeLimit],
    );
    return result.rows.map(decodeIntentRow);
  }

  async pendingForReconcile(cutoffIso, limit = 200) {
    const safeLimit = clampLimit(limit, 200);
    const result = await this.pool.query(
      `select * from payment_intents
        where status in ('initiated', 'pending', 'processing')
          and updated_at <= $1
        order by updated_at asc
        limit $2`,
      [cutoffIso, safeLimit],
    );
    return result.rows.map(decodeIntentRow);
  }

  async expiredDeposits(nowIso, limit = 200) {
    const safeLimit = clampLimit(limit, 200);
    const result = await this.pool.query(
      `select * from payment_intents
        where kind = 'deposit'
          and status in ('initiated', 'pending')
          and expires_at is not null
          and expires_at <= $1
        order by expires_at asc
        limit $2`,
      [nowIso, safeLimit],
    );
    return result.rows.map(decodeIntentRow);
  }

  async counts() {
    const [statusRows, kindRows, callbackRows, webhookRows] = await Promise.all([
      this.pool.query(
        `select status, count(*) as count, coalesce(sum(amount_gnf), 0) as total
           from payment_intents group by status`,
      ),
      this.pool.query(
        `select kind, count(*) as count, coalesce(sum(amount_gnf), 0) as total
           from payment_intents group by kind`,
      ),
      this.pool.query(
        `select callback_status, count(*) as count from payment_intents
          where callback_status <> 'none' group by callback_status`,
      ),
      this.pool.query(
        `select count(*) as total,
                coalesce(sum(case when result = 'invalid_signature' then 1 else 0 end), 0) as invalid
           from webhook_events`,
      ),
    ]);
    const byStatus = {};
    for (const row of statusRows.rows) {
      byStatus[row.status] = {
        count: Number(row.count || 0),
        amountGNF: Number(row.total || 0),
      };
    }
    const byKind = {};
    for (const row of kindRows.rows) {
      byKind[row.kind] = {
        count: Number(row.count || 0),
        amountGNF: Number(row.total || 0),
      };
    }
    const callbacks = {};
    for (const row of callbackRows.rows) {
      callbacks[row.callback_status] = Number(row.count || 0);
    }
    const webhooks = webhookRows.rows[0] || {};
    return {
      byStatus,
      byKind,
      callbacks,
      webhooks: {
        total: Number(webhooks.total || 0),
        invalid: Number(webhooks.invalid || 0),
      },
    };
  }

  async createReconciliationRun(runId, startedAt) {
    await this.pool.query(
      'insert into reconciliation_runs (id, started_at) values ($1, $2)',
      [String(runId), startedAt],
    );
  }

  async finishReconciliationRun(
    runId,
    { finishedAt, checked = 0, updated = 0, manualReview = 0, errors = 0, details = [] } = {},
  ) {
    await this.pool.query(
      `update reconciliation_runs
          set finished_at = $1, checked = $2, updated = $3,
              manual_review = $4, errors = $5, details_json = $6
        where id = $7`,
      [
        finishedAt ?? null,
        Number(checked || 0),
        Number(updated || 0),
        Number(manualReview || 0),
        Number(errors || 0),
        dumps(Array.isArray(details) ? details : []),
        String(runId),
      ],
    );
  }

  async listReconciliationRuns(limit = 20) {
    const safeLimit = clampLimit(limit, 20, 100);
    const result = await this.pool.query(
      `select * from reconciliation_runs order by started_at desc, id desc limit $1`,
      [safeLimit],
    );
    return result.rows.map(decodeRunRow);
  }

  async lastReconciliationRun() {
    const runs = await this.listReconciliationRuns(1);
    return runs[0] ?? null;
  }
}

module.exports = {
  MemoryPaymentStore,
  PostgresPaymentStore,
};
