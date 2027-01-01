'use strict';

// Défis 1v1 P2P sur échecs (Lot 3).
//
// Deux joueurs engagent la même mise. Le serveur encaisse les deux mises
// (journal `transactions`, kind `challenge_escrow`), arbitre la partie
// d'échecs dans GameManager, puis règle le défi : le vainqueur reçoit la
// cagnotte moins la commission serveur (`challenge_payout`), une nulle
// rembourse les deux joueurs (`challenge_refund`). Aucune règle ici ne touche
// au portefeuille : ce module ne contient que les règles pures et les
// validateurs, réutilisés par les deux implémentations du store.

const { ApiError } = require('./errors');

const CHALLENGE_MIN_STAKE_GNF = 100;
const CHALLENGE_MAX_STAKE_GNF = 500000;
const CHALLENGE_DEFAULT_COMMISSION_BPS = 500; // 5 % de la cagnotte
const CHALLENGE_MAX_COMMISSION_BPS = 2000; // plafond de sécurité : 20 %
const CHALLENGE_OPEN_TTL_MS = 24 * 60 * 60 * 1000; // 24 h pour trouver un adversaire
const CHALLENGE_DEFAULT_PER_MOVE_MS = 60_000;
const CHALLENGE_MIN_PER_MOVE_MS = 5_000;
const CHALLENGE_MAX_PER_MOVE_MS = 600_000;
const CHALLENGE_STATUSES = Object.freeze([
  'open',
  'playing',
  'finished',
  'cancelled',
  'expired',
]);

/**
 * Taux de commission serveur en points de base (500 = 5 %). Borné pour
 * qu'une variable d'environnement erronée ne puisse jamais prélever plus de
 * 20 % de la cagnotte.
 */
function resolveCommissionBps(raw = process.env.CHALLENGE_COMMISSION_BPS) {
  if (raw === undefined || raw === null || String(raw).trim() === '') {
    return CHALLENGE_DEFAULT_COMMISSION_BPS;
  }
  const value = Number(raw);
  if (
    !Number.isInteger(value) ||
    value < 0 ||
    value > CHALLENGE_MAX_COMMISSION_BPS
  ) {
    return CHALLENGE_DEFAULT_COMMISSION_BPS;
  }
  return value;
}

function validateStakeGNF(value) {
  const amount = Number(value);
  if (
    !Number.isInteger(amount) ||
    amount < CHALLENGE_MIN_STAKE_GNF ||
    amount > CHALLENGE_MAX_STAKE_GNF
  ) {
    throw new ApiError(
      'invalid_stake',
      `Mise invalide (${CHALLENGE_MIN_STAKE_GNF} à ${CHALLENGE_MAX_STAKE_GNF} GNF)`,
    );
  }
  return amount;
}

function validatePerMoveMs(value) {
  if (value === undefined || value === null || value === '') {
    return CHALLENGE_DEFAULT_PER_MOVE_MS;
  }
  const ms = Number(value);
  if (
    !Number.isInteger(ms) ||
    ms < CHALLENGE_MIN_PER_MOVE_MS ||
    ms > CHALLENGE_MAX_PER_MOVE_MS
  ) {
    throw new ApiError(
      'invalid_move_time',
      'Temps par coup invalide (5 secondes à 10 minutes)',
    );
  }
  return ms;
}

/** Cagnotte d'un défi : les deux mises réunies. */
function potGNF(stakeGNF) {
  const stake = Math.max(0, Math.trunc(Number(stakeGNF) || 0));
  return stake * 2;
}

function clampBps(bps) {
  const value = Math.trunc(Number(bps) || 0);
  return Math.max(0, Math.min(CHALLENGE_MAX_COMMISSION_BPS, value));
}

/** Commission prélevée sur la cagnotte (arrondie à l'inférieur, en GNF). */
function commissionGNF(stakeGNF, bps) {
  return Math.floor((potGNF(stakeGNF) * clampBps(bps)) / 10000);
}

/** Ce que touche le vainqueur : cagnotte moins commission. */
function winnerPayoutGNF(stakeGNF, bps) {
  return Math.max(0, potGNF(stakeGNF) - commissionGNF(stakeGNF, bps));
}

function openExpiresAt(nowMs) {
  return new Date(Number(nowMs) + CHALLENGE_OPEN_TTL_MS);
}

function isExpired(challenge, nowMs = Date.now()) {
  if (!challenge?.expiresAt) return false;
  const expiresAt = new Date(challenge.expiresAt).getTime();
  if (!Number.isFinite(expiresAt)) return false;
  return expiresAt <= Number(nowMs);
}

/**
 * Traduit le résultat d'une partie d'échecs (GameManager) en résultat de
 * défi. Le créateur joue toujours les blancs, l'adversaire les noirs.
 */
function resultForGame(gameResult, challenge) {
  const winner = gameResult?.winner ?? null;
  const status = gameResult?.status ?? null;
  if (winner === 'white' || status === 'whiteWins') {
    return { result: 'creator_win', winnerId: challenge.creatorId };
  }
  if (winner === 'black' || status === 'blackWins') {
    return { result: 'opponent_win', winnerId: challenge.opponentId };
  }
  return { result: 'draw', winnerId: null };
}

function toIso(value) {
  if (!value) return null;
  if (value instanceof Date) return value.toISOString();
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

function publicConfig({
  commissionBps = resolveCommissionBps(),
  now = Date.now(),
} = {}) {
  const bps = clampBps(commissionBps);
  const stake = 1000;
  return {
    minStakeGNF: CHALLENGE_MIN_STAKE_GNF,
    maxStakeGNF: CHALLENGE_MAX_STAKE_GNF,
    defaultPerMoveMs: CHALLENGE_DEFAULT_PER_MOVE_MS,
    minPerMoveMs: CHALLENGE_MIN_PER_MOVE_MS,
    maxPerMoveMs: CHALLENGE_MAX_PER_MOVE_MS,
    openTtlMs: CHALLENGE_OPEN_TTL_MS,
    commissionBps: bps,
    commissionPercent: bps / 100,
    example: {
      stakeGNF: stake,
      potGNF: potGNF(stake),
      commissionGNF: commissionGNF(stake, bps),
      winnerPayoutGNF: winnerPayoutGNF(stake, bps),
    },
    serverTime: new Date(Number(now)).toISOString(),
  };
}

function serializeChallenge(challenge) {
  if (!challenge) return null;
  const stake = Number(challenge.stakeGNF) || 0;
  const bps = Number.isInteger(Number(challenge.commissionBps))
    ? clampBps(challenge.commissionBps)
    : resolveCommissionBps();
  return {
    id: challenge.id,
    creatorId: challenge.creatorId,
    creatorName: challenge.creatorName ?? 'Joueur',
    opponentId: challenge.opponentId ?? null,
    opponentName: challenge.opponentName ?? null,
    winnerId: challenge.winnerId ?? null,
    winnerName: challenge.winnerName ?? null,
    stakeGNF: stake,
    potGNF: potGNF(stake),
    commissionBps: bps,
    commissionGNF: commissionGNF(stake, bps),
    winnerPayoutGNF: winnerPayoutGNF(stake, bps),
    perMoveMs: Number(challenge.perMoveMs) || CHALLENGE_DEFAULT_PER_MOVE_MS,
    status: challenge.status,
    gameId: challenge.gameId ?? null,
    result: challenge.result ?? null,
    payoutGNF: Number(challenge.payoutGNF ?? 0),
    commissionPaidGNF: Number(challenge.commissionGNF ?? 0),
    createdAt: toIso(challenge.createdAt),
    acceptedAt: toIso(challenge.acceptedAt),
    finishedAt: toIso(challenge.finishedAt),
    expiresAt: toIso(challenge.expiresAt),
  };
}

module.exports = {
  CHALLENGE_MIN_STAKE_GNF,
  CHALLENGE_MAX_STAKE_GNF,
  CHALLENGE_DEFAULT_COMMISSION_BPS,
  CHALLENGE_MAX_COMMISSION_BPS,
  CHALLENGE_OPEN_TTL_MS,
  CHALLENGE_DEFAULT_PER_MOVE_MS,
  CHALLENGE_MIN_PER_MOVE_MS,
  CHALLENGE_MAX_PER_MOVE_MS,
  CHALLENGE_STATUSES,
  resolveCommissionBps,
  validateStakeGNF,
  validatePerMoveMs,
  potGNF,
  commissionGNF,
  winnerPayoutGNF,
  openExpiresAt,
  isExpired,
  resultForGame,
  publicConfig,
  serializeChallenge,
};
