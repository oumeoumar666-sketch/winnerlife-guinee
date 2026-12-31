'use strict';

// Loto / Tombola biquotidien WinnerLife.
//
// Deux tirages par jour (12:00 et 20:00 UTC, heure de Conakry) sur 5 numéros
// parmi 36. Chaque tirage est engagé avant les ventes par l'empreinte SHA-256
// d'une graine secrète ; les numéros sont dérivés de cette graine et la graine
// est publiée après le tirage. N'importe qui peut vérifier l'empreinte et
// recalculer les numéros.
//
// Les tickets coûtent 100 à 500 GNF. 50 % des ventes du tirage, ajoutés au
// report du tirage précédent, forment la cagnotte à répartir entre les
// gagnants (5 bons numéros : 60 %, 4 : 25 %, 3 : 15 %). Ce qui n'est pas
// gagné est reporté au tirage suivant : la maison ne paie jamais plus que la
// cagnotte disponible.

const crypto = require('node:crypto');
const { ApiError } = require('./errors');

const NUMBERS_MIN = 1;
const NUMBERS_MAX = 36;
const PICK_COUNT = 5;
const MIN_STAKE_GNF = 100;
const MAX_STAKE_GNF = 500;
const PRIZE_POOL_BPS = 5000; // 50 % des ventes
const DRAW_HOURS_UTC = Object.freeze([12, 20]);
const TIER_SHARES_BPS = Object.freeze({ 5: 6000, 4: 2500, 3: 1500 });
const WINNING_MATCHES = Object.freeze([5, 4, 3]);

function normalizeTicketNumbers(raw) {
  if (!Array.isArray(raw) || raw.length !== PICK_COUNT) {
    throw new ApiError(
      'invalid_numbers',
      `Choisissez exactement ${PICK_COUNT} numéros entre ${NUMBERS_MIN} et ${NUMBERS_MAX}`,
    );
  }
  const numbers = raw.map((value) => Number(value));
  for (const value of numbers) {
    if (
      !Number.isInteger(value) ||
      value < NUMBERS_MIN ||
      value > NUMBERS_MAX
    ) {
      throw new ApiError(
        'invalid_numbers',
        `Numéros invalides : choisissez ${PICK_COUNT} numéros entre ${NUMBERS_MIN} et ${NUMBERS_MAX}`,
      );
    }
  }
  const unique = new Set(numbers);
  if (unique.size !== PICK_COUNT) {
    throw new ApiError(
      'invalid_numbers',
      'Les 5 numéros d’un ticket doivent être différents',
    );
  }
  return [...numbers].sort((a, b) => a - b);
}

function normalizeTicketStake(raw) {
  const stake = Number(raw);
  if (
    !Number.isInteger(stake) ||
    stake < MIN_STAKE_GNF ||
    stake > MAX_STAKE_GNF
  ) {
    throw new ApiError(
      'invalid_stake',
      `Prix du ticket invalide : ${MIN_STAKE_GNF} à ${MAX_STAKE_GNF} GNF`,
    );
  }
  return stake;
}

function formatDrawId(date) {
  const d = date instanceof Date ? date : new Date(date);
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  const hh = String(d.getUTCHours()).padStart(2, '0');
  const mm = String(d.getUTCMinutes()).padStart(2, '0');
  return `loto_${y}${m}${day}_${hh}${mm}`;
}

/** Prochain créneau de tirage strictement postérieur à `nowMs`. */
function nextDrawSlot(nowMs = Date.now()) {
  const now = new Date(Number(nowMs));
  for (let offset = 0; offset <= 1; offset += 1) {
    const day = new Date(
      Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + offset),
    );
    for (const hour of DRAW_HOURS_UTC) {
      const scheduledAt = new Date(
        Date.UTC(
          day.getUTCFullYear(),
          day.getUTCMonth(),
          day.getUTCDate(),
          hour,
          0,
          0,
          0,
        ),
      );
      if (scheduledAt.getTime() > Number(nowMs)) {
        return { id: formatDrawId(scheduledAt), scheduledAt };
      }
    }
  }
  // Unoffset=1 couvre toujours 12:00 et 20:00 du lendemain : inatteignable.
  throw new Error('Créneau de tirage introuvable');
}

function hashSeed(seedHex) {
  return crypto.createHash('sha256').update(String(seedHex)).digest('hex');
}

function generateSeed(randomBytes = crypto.randomBytes) {
  return randomBytes(32).toString('hex');
}

/**
 * Dérive 5 numéros distincts (triés) d'une graine hexadécimale. Algorithme
 * public et reproductible : SHA-256(`graine:compteur`), lecture de 8 entiers
 * 32 bits non signés, rejet au-delà du plus grand multiple de 36, modulo 36.
 */
function numbersFromSeed(seedHex) {
  const seed = String(seedHex ?? '');
  if (!/^[0-9a-f]{32,128}$/i.test(seed)) {
    throw new Error('Graine de tirage invalide');
  }
  const max = Math.floor(0x100000000 / NUMBERS_MAX) * NUMBERS_MAX;
  const picked = new Set();
  let counter = 0;
  while (picked.size < PICK_COUNT) {
    const digest = crypto
      .createHash('sha256')
      .update(`${seed}:${counter}`)
      .digest();
    counter += 1;
    for (let i = 0; i + 4 <= digest.length && picked.size < PICK_COUNT; i += 4) {
      const value = digest.readUInt32BE(i);
      if (value >= max) continue;
      picked.add((value % NUMBERS_MAX) + NUMBERS_MIN);
    }
    if (counter > 10000) throw new Error('Dérivation des numéros impossible');
  }
  return [...picked].sort((a, b) => a - b);
}

function verifyDraw({ seed, seedHash, numbers }) {
  try {
    if (!seed || !seedHash) return false;
    if (hashSeed(seed) !== String(seedHash).toLowerCase()) return false;
    const expected = numbersFromSeed(seed);
    if (!Array.isArray(numbers) || numbers.length !== expected.length) {
      return false;
    }
    return expected.every((value, index) => value === Number(numbers[index]));
  } catch {
    return false;
  }
}

function countMatches(ticketNumbers, drawNumbers) {
  const drawSet = new Set((drawNumbers ?? []).map(Number));
  let matches = 0;
  for (const value of ticketNumbers ?? []) {
    if (drawSet.has(Number(value))) matches += 1;
  }
  return matches;
}

/**
 * Calcule le règlement complet d'un tirage (fonction pure, testable).
 * `tickets` : [{ id, numbers, stakeGNF }].
 */
function computeLotoSettlement({
  tickets = [],
  carryInGNF = 0,
  drawNumbers = [],
}) {
  const carryIn = Math.max(0, Math.trunc(Number(carryInGNF) || 0));
  const salesGNF = tickets.reduce(
    (sum, ticket) => sum + Math.max(0, Math.trunc(Number(ticket.stakeGNF) || 0)),
    0,
  );
  const prizePoolGNF =
    carryIn + Math.floor((salesGNF * PRIZE_POOL_BPS) / 10000);

  const evaluated = tickets.map((ticket) => ({
    id: ticket.id,
    matches: countMatches(ticket.numbers, drawNumbers),
  }));

  const prizeByTicketId = new Map();
  const tiers = [];
  let paidGNF = 0;
  for (const matches of WINNING_MATCHES) {
    const winners = evaluated.filter((entry) => entry.matches === matches);
    const shareGNF = Math.floor(
      (prizePoolGNF * TIER_SHARES_BPS[matches]) / 10000,
    );
    const prizePerTicketGNF =
      winners.length > 0 ? Math.floor(shareGNF / winners.length) : 0;
    const totalGNF = prizePerTicketGNF * winners.length;
    for (const winner of winners) {
      if (prizePerTicketGNF > 0) prizeByTicketId.set(winner.id, prizePerTicketGNF);
    }
    paidGNF += totalGNF;
    tiers.push({
      matches,
      winners: winners.length,
      prizePerTicketGNF,
      totalGNF,
    });
  }

  const carryOutGNF = Math.max(0, prizePoolGNF - paidGNF);
  const settledTickets = evaluated.map((entry) => {
    const prizeGNF = prizeByTicketId.get(entry.id) ?? 0;
    return {
      id: entry.id,
      matches: entry.matches,
      prizeGNF,
      won: prizeGNF > 0,
    };
  });

  return {
    salesGNF,
    prizePoolGNF,
    paidGNF,
    carryOutGNF,
    tiers,
    tickets: settledTickets,
  };
}

function publicConfig() {
  return {
    drawHoursUtc: [...DRAW_HOURS_UTC],
    numbersMin: NUMBERS_MIN,
    numbersMax: NUMBERS_MAX,
    pickCount: PICK_COUNT,
    minTicketGNF: MIN_STAKE_GNF,
    maxTicketGNF: MAX_STAKE_GNF,
    prizePoolPercent: PRIZE_POOL_BPS / 100,
    tiers: WINNING_MATCHES.map((matches) => ({
      matches,
      sharePercent: TIER_SHARES_BPS[matches] / 100,
    })),
    verification:
      'Empreinte SHA-256 de la graine publiée avant le tirage ; graine et numéros publiés après. Les numéros sont dérivés de la graine par SHA-256(graine:compteur).',
  };
}

/**
 * Moteur de calendrier Loto : engage le prochain tirage et rattrape tous les
 * tirages échus (même après un redémarrage). Aucune horloge réelle imposée.
 */
class LotoEngine {
  constructor({
    now = () => Date.now(),
    randomBytes = (size) => crypto.randomBytes(size),
  } = {}) {
    this.now = now;
    this.randomBytes = randomBytes;
  }

  async ensureUpcoming(store) {
    const slot = nextDrawSlot(this.now());
    let draw = await store.getLotoDraw(slot.id);
    if (!draw) {
      const seed = generateSeed(this.randomBytes);
      try {
        await store.createLotoDraw({
          id: slot.id,
          scheduledAt: slot.scheduledAt,
          seed,
          seedHash: hashSeed(seed),
        });
      } catch (error) {
        // Course bénigne entre deux instances : la ligne existe déjà.
        if (!error || error.code !== 'duplicate_draw') throw error;
      }
      draw = await store.getLotoDraw(slot.id);
    }
    return draw;
  }

  async processDue(store) {
    const now = new Date(this.now());
    const due = await store.listDueLotoDraws(now);
    const settled = [];
    for (const draw of due) {
      const numbers = numbersFromSeed(draw.seed);
      const result = await store.settleLotoDraw({
        drawId: draw.id,
        numbers,
        drawnAt: now,
      });
      settled.push(result);
    }
    return settled;
  }
}

/** Fait tourner le moteur Loto sans jamais exécuter deux ticks en parallèle. */
function createLotoRunner({
  engine,
  store,
  intervalMs = 15_000,
  logger = console,
}) {
  let timer = null;
  let busy = false;
  let disposed = false;
  let warned = false;

  function warn(error, context) {
    if (!warned) {
      warned = true;
      logger.error(`[loto] ${context} :`, error);
    }
  }

  async function tick() {
    if (busy || disposed) return;
    busy = true;
    try {
      try {
        await engine.processDue(store);
      } catch (error) {
        warn(error, 'règlement des tirages échus');
      }
      try {
        await engine.ensureUpcoming(store);
      } catch (error) {
        warn(error, 'programmation du prochain tirage');
      }
    } finally {
      busy = false;
    }
  }

  async function boot() {
    await tick();
  }

  function start() {
    if (timer || disposed) return;
    timer = setInterval(() => {
      tick().catch((error) => logger.error('[loto] tick :', error));
    }, intervalMs);
    if (typeof timer.unref === 'function') timer.unref();
  }

  function dispose() {
    disposed = true;
    if (timer) clearInterval(timer);
    timer = null;
  }

  return { boot, tick, start, dispose };
}

module.exports = {
  NUMBERS_MIN,
  NUMBERS_MAX,
  PICK_COUNT,
  MIN_STAKE_GNF,
  MAX_STAKE_GNF,
  PRIZE_POOL_BPS,
  DRAW_HOURS_UTC,
  TIER_SHARES_BPS,
  normalizeTicketNumbers,
  normalizeTicketStake,
  formatDrawId,
  nextDrawSlot,
  hashSeed,
  generateSeed,
  numbersFromSeed,
  verifyDraw,
  countMatches,
  computeLotoSettlement,
  publicConfig,
  LotoEngine,
  createLotoRunner,
};
