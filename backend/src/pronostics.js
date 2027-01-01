'use strict';

// Concours de pronostics football (Lot 3).
//
// L'administrateur compose un concours avec des matchs football à venir
// (1 à 20). Les joueurs paient des frais d'entrée (éventuellement nuls) et
// pronostiquent le résultat 1/X/2 de chaque match avant la clôture. Une fois
// tous les matchs réglés ou annulés, le serveur classe les bulletins :
// 3 points par pronostic exact, départage par date de soumission la plus
// ancienne puis par identifiant joueur ; les matchs annulés sont ignorés.
// La dotation (frais d'entrée + dotation initiale de l'admin) est répartie :
// 1 joueur 100 %, 2 joueurs 60/40, 3 joueurs et plus 50/30/20.
//
// Module pur : validateurs, calcul des points, classement, répartition et
// sérialisation. Aucune écriture ici.

const { ApiError } = require('./errors');

const PRONOSTIC_MIN_MATCHES = 1;
const PRONOSTIC_MAX_MATCHES = 20;
const PRONOSTIC_MAX_ENTRY_FEE_GNF = 100000;
const PRONOSTIC_MAX_PRIZE_POOL_GNF = 100000000;
const PRONOSTIC_SELECTIONS = Object.freeze(['home', 'draw', 'away']);
const PRONOSTIC_POINTS_PER_EXACT = 3;
const PRONOSTIC_STATUSES = Object.freeze([
  'open',
  'closed',
  'settled',
  'cancelled',
]);

// Parts de la dotation en points de base (10000 = 100 %).
const PAYOUT_SHARES_BPS = Object.freeze({
  1: [10000],
  2: [6000, 4000],
  3: [5000, 3000, 2000],
});

function sharesFor(count) {
  const n = Math.max(0, Math.trunc(Number(count) || 0));
  if (n <= 0) return [];
  if (n === 1) return PAYOUT_SHARES_BPS[1];
  if (n === 2) return PAYOUT_SHARES_BPS[2];
  return PAYOUT_SHARES_BPS[3];
}

function normalizeText(raw, { min, max, label, code }) {
  const text = String(raw ?? '').replace(/\s+/g, ' ').trim();
  if (
    text.length < min ||
    text.length > max ||
    /[\u0000-\u001f\u007f]/.test(text)
  ) {
    throw new ApiError(code, `${label} (${min} à ${max} caractères)`);
  }
  return text;
}

function toIntegerInRange(value, { min, max, code, message }) {
  const number = Number(value);
  if (!Number.isInteger(number) || number < min || number > max) {
    throw new ApiError(code, message);
  }
  return number;
}

/**
 * Valide la saisie administrateur d'un concours. Les matchs sont fournis
 * via `matchIds` (tableau d'identifiants) ou `matches` (identifiants ou
 * objets `{ matchId }` / `{ id }`). L'existence et le statut des matchs sont
 * contrôlés par le store (qui seul connaît les matchs football).
 */
function validateContestInput(input, { now = Date.now() } = {}) {
  if (input === null || typeof input !== 'object' || Array.isArray(input)) {
    throw new ApiError('invalid_contest', 'Concours invalide');
  }
  const title = normalizeText(input.title, {
    min: 3,
    max: 80,
    label: 'Titre invalide',
    code: 'invalid_title',
  });

  let description = '';
  if (input.description !== undefined && input.description !== null) {
    const raw = String(input.description).replace(/\s+/g, ' ').trim();
    if (raw.length > 300 || /[\u0000-\u001f\u007f]/.test(raw)) {
      throw new ApiError(
        'invalid_description',
        'Description invalide (300 caractères maximum)',
      );
    }
    description = raw;
  }

  const entryFeeGnf = toIntegerInRange(input.entryFeeGnf ?? 0, {
    min: 0,
    max: PRONOSTIC_MAX_ENTRY_FEE_GNF,
    code: 'invalid_entry_fee',
    message: `Frais d’entrée invalides (0 à ${PRONOSTIC_MAX_ENTRY_FEE_GNF} GNF)`,
  });

  const prizePoolGnf = toIntegerInRange(input.prizePoolGnf ?? 0, {
    min: 0,
    max: PRONOSTIC_MAX_PRIZE_POOL_GNF,
    code: 'invalid_prize_pool',
    message: 'Dotation initiale invalide',
  });

  const closesAtDate = new Date(input.closesAt ?? '');
  if (Number.isNaN(closesAtDate.getTime())) {
    throw new ApiError(
      'invalid_closes_at',
      'Date de clôture invalide',
    );
  }
  if (closesAtDate.getTime() <= Number(now)) {
    throw new ApiError(
      'invalid_closes_at',
      'La clôture doit être dans le futur',
    );
  }

  const rawMatches = Array.isArray(input.matchIds)
    ? input.matchIds
    : Array.isArray(input.matches)
      ? input.matches
      : [];
  const matchIds = [];
  const seen = new Set();
  for (const item of rawMatches) {
    const id =
      typeof item === 'string'
        ? item.trim()
        : String(item?.matchId ?? item?.id ?? '').trim();
    if (!id || id.length > 120) {
      throw new ApiError('invalid_matches', 'Identifiant de match invalide');
    }
    if (seen.has(id)) {
      throw new ApiError(
        'duplicate_match',
        'Un même match ne peut figurer deux fois dans le concours',
      );
    }
    seen.add(id);
    matchIds.push(id);
  }
  if (
    matchIds.length < PRONOSTIC_MIN_MATCHES ||
    matchIds.length > PRONOSTIC_MAX_MATCHES
  ) {
    throw new ApiError(
      'invalid_matches',
      `Sélectionnez entre ${PRONOSTIC_MIN_MATCHES} et ${PRONOSTIC_MAX_MATCHES} matchs`,
    );
  }

  return {
    title,
    description,
    entryFeeGnf,
    prizePoolGnf,
    closesAt: closesAtDate,
    matchIds,
  };
}

/**
 * Vérifie qu'un bulletin couvre exactement les matchs du concours avec des
 * pronostics 1/X/2 valides. Renvoie une copie normalisée dans l'ordre des
 * matchs.
 */
function validatePredictions(predictions, matchIds) {
  if (
    predictions === null ||
    typeof predictions !== 'object' ||
    Array.isArray(predictions)
  ) {
    throw new ApiError(
      'invalid_predictions',
      'Pronostics manquants ou invalides',
    );
  }
  const expected = new Set(matchIds);
  const keys = Object.keys(predictions);
  if (
    keys.length !== expected.size ||
    keys.some((key) => !expected.has(key))
  ) {
    throw new ApiError(
      'invalid_predictions',
      'Pronostiquez chacun des matchs du concours',
    );
  }
  const normalized = {};
  for (const matchId of matchIds) {
    const choice = String(predictions[matchId] ?? '').trim();
    if (!PRONOSTIC_SELECTIONS.includes(choice)) {
      throw new ApiError(
        'invalid_predictions',
        'Choix de pronostic invalide (1, X ou 2)',
      );
    }
    normalized[matchId] = choice;
  }
  return normalized;
}

/** Résultat 1/X/2 d'un score final, ou null si le score est inexploitable. */
function matchOutcome(score) {
  if (!score) return null;
  const home = Number(score.homeGoals);
  const away = Number(score.awayGoals);
  if (!Number.isFinite(home) || !Number.isFinite(away)) return null;
  if (home > away) return 'home';
  if (home < away) return 'away';
  return 'draw';
}

/**
 * Note un bulletin. `results` : `[{ id, status, score }]`. Seuls les matchs
 * au statut `settled` avec un score comptent ; les matchs annulés (ou tout
 * autre statut) sont ignorés.
 */
function scoreEntry(predictions, results = []) {
  let correctCount = 0;
  for (const result of results) {
    if (!result || result.status !== 'settled') continue;
    const outcome = matchOutcome(result.score);
    if (!outcome) continue;
    if (predictions?.[result.id] === outcome) correctCount += 1;
  }
  return {
    correctCount,
    points: correctCount * PRONOSTIC_POINTS_PER_EXACT,
  };
}

/**
 * Classe les bulletins : points décroissants, puis date de soumission la plus
 * ancienne, puis identifiant joueur (départage déterministe). Renvoie une
 * copie de chaque bulletin enrichie de `points`, `correctCount` et `rank`.
 */
function rankEntries(entries = [], results = []) {
  const scored = entries.map((entry) => {
    const { points, correctCount } = scoreEntry(entry.predictions, results);
    return { ...entry, points, correctCount };
  });
  scored.sort((a, b) => {
    if (b.points !== a.points) return b.points - a.points;
    const at = new Date(a.createdAt ?? 0).getTime() || 0;
    const bt = new Date(b.createdAt ?? 0).getTime() || 0;
    if (at !== bt) return at - bt;
    return String(a.userId ?? '').localeCompare(String(b.userId ?? ''));
  });
  return scored.map((entry, index) => ({ ...entry, rank: index + 1 }));
}

/**
 * Répartit la dotation entre les premiers du classement. Les parts sont
 * arrondies à l'inférieur et le reste va au premier, de sorte que la somme
 * versée égale exactement la dotation (0 si dotation nulle ou aucun joueur).
 */
function computePayouts(prizePoolGNF, rankedEntries = []) {
  const pool = Math.max(0, Math.trunc(Number(prizePoolGNF) || 0));
  if (pool <= 0 || !Array.isArray(rankedEntries) || rankedEntries.length === 0) {
    return [];
  }
  const shares = sharesFor(rankedEntries.length);
  const winners = rankedEntries.slice(0, shares.length);
  const amounts = shares.map((share) => Math.floor((pool * share) / 10000));
  const distributed = amounts.reduce((sum, value) => sum + value, 0);
  amounts[0] += pool - distributed;
  return winners
    .map((entry, index) => ({
      userId: entry.userId,
      entryId: entry.id ?? null,
      rank: entry.rank ?? index + 1,
      amountGNF: amounts[index],
    }))
    .filter((payout) => payout.amountGNF > 0);
}

function publicConfig() {
  return {
    minMatches: PRONOSTIC_MIN_MATCHES,
    maxMatches: PRONOSTIC_MAX_MATCHES,
    maxEntryFeeGNF: PRONOSTIC_MAX_ENTRY_FEE_GNF,
    pointsPerExact: PRONOSTIC_POINTS_PER_EXACT,
    selections: [...PRONOSTIC_SELECTIONS],
    payoutSharesBps: {
      1: [...PAYOUT_SHARES_BPS[1]],
      2: [...PAYOUT_SHARES_BPS[2]],
      3: [...PAYOUT_SHARES_BPS[3]],
    },
    tieBreak: 'points_desc_then_earliest_entry',
    statuses: [...PRONOSTIC_STATUSES],
  };
}

function toIso(value) {
  if (!value) return null;
  if (value instanceof Date) return value.toISOString();
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

function serializeContest(contest, { serializeMatch = (match) => match } = {}) {
  if (!contest) return null;
  return {
    id: contest.id,
    title: contest.title,
    description: contest.description ?? '',
    entryFeeGnf: Number(contest.entryFeeGnf ?? 0),
    prizePoolGnf: Number(contest.prizePoolGnf ?? 0),
    status: contest.status,
    closesAt: toIso(contest.closesAt),
    createdAt: toIso(contest.createdAt),
    closedAt: toIso(contest.closedAt),
    settledAt: toIso(contest.settledAt),
    cancelledAt: toIso(contest.cancelledAt),
    entriesCount: Number(contest.entriesCount ?? 0),
    matches: (contest.matches ?? []).map((match) => serializeMatch(match)),
  };
}

function serializeEntry(entry, { admin = false } = {}) {
  if (!entry) return null;
  const payload = {
    id: entry.id,
    contestId: entry.contestId,
    userId: entry.userId,
    displayName: entry.displayName ?? 'Joueur',
    predictions: entry.predictions ?? {},
    points: Number(entry.points ?? 0),
    correctCount: Number(entry.correctCount ?? 0),
    rank: entry.rank ?? null,
    payoutGNF: Number(entry.payoutGNF ?? entry.payoutGnf ?? 0),
    createdAt: toIso(entry.createdAt),
  };
  if (admin) {
    payload.phone = entry.phone ?? null;
    payload.transactionId = entry.transactionId ?? null;
    payload.payoutTransactionId = entry.payoutTransactionId ?? null;
  }
  return payload;
}

module.exports = {
  PRONOSTIC_MIN_MATCHES,
  PRONOSTIC_MAX_MATCHES,
  PRONOSTIC_MAX_ENTRY_FEE_GNF,
  PRONOSTIC_MAX_PRIZE_POOL_GNF,
  PRONOSTIC_SELECTIONS,
  PRONOSTIC_POINTS_PER_EXACT,
  PRONOSTIC_STATUSES,
  PAYOUT_SHARES_BPS,
  sharesFor,
  validateContestInput,
  validatePredictions,
  matchOutcome,
  scoreEntry,
  rankEntries,
  computePayouts,
  publicConfig,
  serializeContest,
  serializeEntry,
};
