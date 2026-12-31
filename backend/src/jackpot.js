'use strict';

// Jackpot progressif WinnerLife.
//
// Une part fixe de chaque mise éligible alimente une cagnotte commune. Quand
// le tirage cryptographique décide qu'un joueur gagne, la totalité de la
// cagnotte lui est créditée dans la même transaction que sa mise, puis la
// cagnotte repart de sa dotation de départ. Aucun montant ne vient du client
// et aucune mise éligible n'est comptée deux fois (clé d'idempotence).

const crypto = require('node:crypto');

const CONTRIBUTION_BPS = 400; // 4 % de chaque mise
const SEED_GNF = 10_000;
const DEFAULT_PROD_CHANCE_ONE_IN = 2000;
const ELIGIBLE_GAMES = Object.freeze([
  'roulette',
  'slots',
  'plinko',
  'wheel',
  'penalty',
  'mines',
  'aviator',
  'virtual',
]);

function contributionFor(stakeGNF) {
  const stake = Number(stakeGNF);
  if (!Number.isFinite(stake) || stake <= 0) return 0;
  return Math.floor((Math.trunc(stake) * CONTRIBUTION_BPS) / 10000);
}

/**
 * Probabilité de déclenchement (1 sur N). En production : 1 sur 2000 par mise
 * éligible. Hors production, désactivée par défaut pour garder des tests
 * déterministes ; `JACKPOT_WIN_CHANCE_ONE_IN` permet de l'activer ou de la
 * régler explicitement.
 */
function winChanceOneIn(env = process.env) {
  const raw = env?.JACKPOT_WIN_CHANCE_ONE_IN;
  if (raw !== undefined && raw !== null && String(raw).trim() !== '') {
    const parsed = Number(raw);
    if (Number.isInteger(parsed) && parsed >= 1) return parsed;
    return 0;
  }
  return env?.NODE_ENV === 'production' ? DEFAULT_PROD_CHANCE_ONE_IN : 0;
}

function rollWin({ denominator = winChanceOneIn(), randomInt = crypto.randomInt } = {}) {
  if (!Number.isInteger(denominator) || denominator < 1) return false;
  return randomInt(denominator) === 0;
}

function publicConfig(env = process.env) {
  const chance = winChanceOneIn(env);
  return {
    contributionPercent: CONTRIBUTION_BPS / 100,
    seedGNF: SEED_GNF,
    chanceOneIn: chance > 0 ? chance : null,
    eligibleGames: [...ELIGIBLE_GAMES],
  };
}

module.exports = {
  CONTRIBUTION_BPS,
  SEED_GNF,
  DEFAULT_PROD_CHANCE_ONE_IN,
  ELIGIBLE_GAMES,
  contributionFor,
  winChanceOneIn,
  rollWin,
  publicConfig,
};
