'use strict';

// Jeux de casino : roulette, machine à sous, mines, plinko, roue de la
// fortune et penalty kick.
//
// Toute la décision est prise ici, côté serveur : le client envoie une mise et
// un choix, jamais un résultat. Les tirages utilisent le générateur
// cryptographique de Node (`crypto.randomInt`), pas `Math.random`.
//
// Les multiplicateurs renvoyés sont des gains TOTAUX (mise comprise) :
//   - roulette numéro plein : 36× (35:1 + mise)
//   - rouge/noir, pair/impair, bas/haut : 2× (1:1 + mise)
//   - douzaine/colonne : 3× (2:1 + mise)
//   - machine à sous : 4× à 50× selon trois symboles identiques
//   - mines : multiplicateur progressif (~97 % de retour), encaissable
//   - plinko : 13 cases, risque faible/moyen/élevé (~97 % de retour)
//   - roue de la fortune : 24 segments, ×0 à ×5 (~96,25 % de retour)
//   - penalty kick : 6 zones, ×1,09 à ×1,26 (~96 % de retour)

const crypto = require('node:crypto');
const { ApiError } = require('./store');

const MIN_BET_GNF = 100;
const MAX_BET_GNF = 500000;
const MAX_PAYOUT_GNF = 100000000;
// Un tapis européen compte 37 numéros pleins + 6 chances simples + 3 douzaines
// + 3 colonnes = 49 emplacements. La borne protège l'API des charges inutiles.
const MAX_ROULETTE_BETS = 49;

function randomInt(maxExclusive) {
  return crypto.randomInt(maxExclusive);
}

/** Valide une mise en GNF (entier, bornes du casino). */
function toBetAmount(value) {
  const amount = Number(value);
  if (
    !Number.isInteger(amount) ||
    amount < MIN_BET_GNF ||
    amount > MAX_BET_GNF
  ) {
    throw new ApiError(
      'invalid_bet',
      `Mise invalide : ${MIN_BET_GNF} à ${MAX_BET_GNF} GNF`,
    );
  }
  return amount;
}

function toPayout(stakeGNF, multiplier) {
  const payout = Math.round(stakeGNF * multiplier);
  if (!Number.isSafeInteger(payout) || payout < 0 || payout > MAX_PAYOUT_GNF) {
    throw new ApiError('invalid_payout', 'Gain calculé hors limites');
  }
  return payout;
}

// ---------------------------------------------------------------------------
// Roulette européenne (un seul zéro)
// ---------------------------------------------------------------------------

const RED_NUMBERS = Object.freeze([
  1, 3, 5, 7, 9, 12, 14, 16, 18, 19, 21, 23, 25, 27, 30, 32, 34, 36,
]);
const RED_SET = new Set(RED_NUMBERS);
const ROULETTE_BET_TYPES = Object.freeze([
  'number',
  'red',
  'black',
  'even',
  'odd',
  'low',
  'high',
  'dozen',
  'column',
]);

function rouletteColor(number) {
  if (number === 0) return 'green';
  return RED_SET.has(number) ? 'red' : 'black';
}

function normalizeRouletteBet(body) {
  const betType = String(body?.betType ?? '');
  if (!ROULETTE_BET_TYPES.includes(betType)) {
    throw new ApiError('invalid_bet', 'Type de pari roulette inconnu');
  }
  let betValue = null;
  if (betType === 'number') {
    const value = Number(body?.betValue);
    if (!Number.isInteger(value) || value < 0 || value > 36) {
      throw new ApiError('invalid_bet', 'Numéro de roulette invalide (0 à 36)');
    }
    betValue = value;
  } else if (betType === 'dozen' || betType === 'column') {
    const value = Number(body?.betValue);
    if (![1, 2, 3].includes(value)) {
      throw new ApiError('invalid_bet', 'Douzaine ou colonne invalide (1 à 3)');
    }
    betValue = value;
  }
  return { betType, betValue };
}

/** Multiplicateur total du pari pour le numéro sorti (0 = perdu). */
function rouletteMultiplier({ betType, betValue }, number) {
  switch (betType) {
    case 'number':
      return number === betValue ? 36 : 0;
    case 'red':
      return number !== 0 && RED_SET.has(number) ? 2 : 0;
    case 'black':
      return number !== 0 && !RED_SET.has(number) ? 2 : 0;
    case 'even':
      return number !== 0 && number % 2 === 0 ? 2 : 0;
    case 'odd':
      return number !== 0 && number % 2 === 1 ? 2 : 0;
    case 'low':
      return number >= 1 && number <= 18 ? 2 : 0;
    case 'high':
      return number >= 19 && number <= 36 ? 2 : 0;
    case 'dozen':
      return number !== 0 && Math.ceil(number / 12) === betValue ? 3 : 0;
    case 'column':
      return number !== 0 && ((number - 1) % 3) + 1 === betValue ? 3 : 0;
    default:
      return 0;
  }
}

/**
 * Normalise les paris d'un tour de roulette. Le client peut envoyer un pari
 * unique (`{ betType, betValue?, amountGNF }`, format historique) ou plusieurs
 * emplacements du tapis dans `bets: [...]`. Deux mises sur le même emplacement
 * sont fusionnées ; la mise totale reste plafonnée par `MAX_BET_GNF`.
 */
function normalizeRouletteBets(body) {
  const hasList = Array.isArray(body?.bets);
  const rawBets = hasList ? body.bets : [body];
  if (rawBets.length === 0) {
    throw new ApiError('invalid_bet', 'Aucun pari roulette');
  }
  if (rawBets.length > MAX_ROULETTE_BETS) {
    throw new ApiError(
      'invalid_bet',
      `Trop de paris sur un même tour (maximum ${MAX_ROULETTE_BETS})`,
    );
  }
  const merged = new Map();
  for (const raw of rawBets) {
    if (raw == null || typeof raw !== 'object') {
      throw new ApiError('invalid_bet', 'Pari roulette invalide');
    }
    const bet = normalizeRouletteBet(raw);
    const stakeGNF = toBetAmount(raw.amountGNF);
    const key = `${bet.betType}:${bet.betValue ?? ''}`;
    const existing = merged.get(key);
    if (existing) {
      existing.stakeGNF = toBetAmount(existing.stakeGNF + stakeGNF);
    } else {
      merged.set(key, { ...bet, stakeGNF });
    }
  }
  return [...merged.values()];
}

/**
 * Joue un tour de roulette : un seul tirage règle tous les paris du joueur.
 * `draw` est injectable pour les tests ; en production c'est
 * `crypto.randomInt(37)`. Les multiplicateurs restent des gains TOTAUX.
 */
function playRoulette(body, { draw = () => randomInt(37) } = {}) {
  const bets = normalizeRouletteBets(body);
  const stakeGNF = bets.reduce((sum, bet) => sum + bet.stakeGNF, 0);
  if (stakeGNF > MAX_BET_GNF) {
    throw new ApiError(
      'invalid_bet',
      `Mise totale invalide : ${MIN_BET_GNF} à ${MAX_BET_GNF} GNF`,
    );
  }
  const number = draw();
  if (!Number.isInteger(number) || number < 0 || number > 36) {
    throw new Error('Tirage roulette invalide');
  }
  const settled = bets.map((bet) => {
    const multiplier = rouletteMultiplier(bet, number);
    const payoutGNF = toPayout(bet.stakeGNF, multiplier);
    return {
      betType: bet.betType,
      betValue: bet.betValue,
      multiplier,
      stakeGNF: bet.stakeGNF,
      payoutGNF,
      netGNF: payoutGNF - bet.stakeGNF,
      won: payoutGNF > 0,
    };
  });
  const payoutGNF = settled.reduce((sum, bet) => sum + bet.payoutGNF, 0);
  if (!Number.isSafeInteger(payoutGNF) || payoutGNF > MAX_PAYOUT_GNF) {
    throw new ApiError('invalid_payout', 'Gain calculé hors limites');
  }
  const single = settled.length === 1 ? settled[0] : null;
  return {
    game: 'roulette',
    number,
    color: rouletteColor(number),
    betType: single ? single.betType : 'multiple',
    betValue: single ? single.betValue : null,
    multiplier: single ? single.multiplier : null,
    stakeGNF,
    payoutGNF,
    netGNF: payoutGNF - stakeGNF,
    won: payoutGNF > 0,
    bets: settled,
  };
}

// ---------------------------------------------------------------------------
// Machine à sous (3 rouleaux)
// ---------------------------------------------------------------------------

// Poids sur 100. Le rendement théorique est d'environ 96,7 % : la maison garde
// une marge, mais le joueur peut réellement gagner.
const SLOT_SYMBOLS = Object.freeze([
  { code: 'cerise', label: 'Cerise', emoji: '🍒', weight: 30, tripleMultiplier: 4 },
  { code: 'citron', label: 'Citron', emoji: '🍋', weight: 25, tripleMultiplier: 5 },
  { code: 'cloche', label: 'Cloche', emoji: '🔔', weight: 20, tripleMultiplier: 8 },
  { code: 'etoile', label: 'Étoile', emoji: '⭐', weight: 12, tripleMultiplier: 12 },
  { code: 'sept', label: 'Sept', emoji: '7️⃣', weight: 8, tripleMultiplier: 25 },
  { code: 'diamant', label: 'Diamant', emoji: '💎', weight: 5, tripleMultiplier: 50 },
]);

const SLOT_BY_CODE = new Map(SLOT_SYMBOLS.map((symbol) => [symbol.code, symbol]));
const SLOT_TOTAL_WEIGHT = SLOT_SYMBOLS.reduce(
  (total, symbol) => total + symbol.weight,
  0,
);

function drawSlotSymbol() {
  let roll = randomInt(SLOT_TOTAL_WEIGHT);
  for (const symbol of SLOT_SYMBOLS) {
    if (roll < symbol.weight) return symbol.code;
    roll -= symbol.weight;
  }
  return SLOT_SYMBOLS[SLOT_SYMBOLS.length - 1].code;
}

/** Multiplicateur total des trois rouleaux (0 = perdu). */
function slotsMultiplier(reels) {
  if (!Array.isArray(reels) || reels.length !== 3) {
    throw new Error('Rouleaux invalides');
  }
  for (const code of reels) {
    if (!SLOT_BY_CODE.has(code)) throw new Error(`Symbole inconnu : ${code}`);
  }

  if (reels[0] === reels[1] && reels[1] === reels[2]) {
    return SLOT_BY_CODE.get(reels[0]).tripleMultiplier;
  }

  let pairCode = null;
  if (reels[0] === reels[1]) pairCode = reels[0];
  else if (reels[1] === reels[2]) pairCode = reels[1];
  else if (reels[0] === reels[2]) pairCode = reels[0];

  if (pairCode == null) return 0;
  // Deux cerises rapportent 2× la mise ; n'importe quelle autre paire rend la
  // mise (1×), ce qui évite les séries trop décourageantes.
  return pairCode === 'cerise' ? 2 : 1;
}

/**
 * Tourne les rouleaux. `drawSymbol` est injectable pour les tests.
 */
function playSlots(body, { drawSymbol = drawSlotSymbol } = {}) {
  const stakeGNF = toBetAmount(body?.amountGNF);
  const reels = [drawSymbol(), drawSymbol(), drawSymbol()];
  const multiplier = slotsMultiplier(reels);
  const payoutGNF = toPayout(stakeGNF, multiplier);
  return {
    game: 'slots',
    reels,
    symbols: reels.map((code) => {
      const symbol = SLOT_BY_CODE.get(code);
      return { code, label: symbol.label, emoji: symbol.emoji };
    }),
    multiplier,
    stakeGNF,
    payoutGNF,
    netGNF: payoutGNF - stakeGNF,
    won: payoutGNF > stakeGNF,
  };
}

// ---------------------------------------------------------------------------
// Mines (grille 5×5, mines cachées côté serveur)
// ---------------------------------------------------------------------------

const MINES_GRID_SIZE = 25;
const MINES_MIN_MINES = 1;
const MINES_MAX_MINES = 24;
// Marge de la maison de 3 % : le multiplicateur suit la probabilité réelle de
// révéler k cases sûres, arrondi au centième inférieur.
const MINES_RTP = 0.97;

function validateMinesCount(value) {
  const mines = Number(value);
  if (
    !Number.isInteger(mines) ||
    mines < MINES_MIN_MINES ||
    mines > MINES_MAX_MINES
  ) {
    throw new ApiError(
      'invalid_mines',
      `Nombre de mines invalide : ${MINES_MIN_MINES} à ${MINES_MAX_MINES}`,
    );
  }
  return mines;
}

/** Probabilité de révéler `picks` cases sûres d'affilée. */
function minesSurvivalProbability(mines, picks) {
  let probability = 1;
  for (let index = 0; index < picks; index += 1) {
    probability *= (MINES_GRID_SIZE - mines - index) / (MINES_GRID_SIZE - index);
  }
  return probability;
}

/** Multiplicateur brut (avant plafond de gain) après `picks` cases sûres. */
function minesRawMultiplier(mines, picks) {
  if (picks <= 0) return 1;
  const raw = MINES_RTP / minesSurvivalProbability(mines, picks);
  return Math.max(1.01, Math.floor(raw * 100 + 1e-9) / 100);
}

/** Plafond de multiplicateur lié au gain maximal autorisé pour cette mise. */
function minesMaxMultiplier(stakeGNF) {
  return Math.max(
    1,
    Math.floor((MAX_PAYOUT_GNF / stakeGNF) * 100 + 1e-9) / 100,
  );
}

function minesEffectiveMultiplier(stakeGNF, mines, picks) {
  const multiplier = minesRawMultiplier(mines, picks);
  return Math.min(multiplier, minesMaxMultiplier(stakeGNF));
}

/** Multiplicateur courant : 1 tant qu'aucune case sûre n'a été révélée. */
function minesCurrentMultiplier(stakeGNF, mines, picks) {
  if (picks <= 0) return 1;
  return minesEffectiveMultiplier(stakeGNF, mines, picks);
}

/** Multiplicateur du prochain tirage sûr, ou null si la grille est finie. */
function minesNextMultiplier(stakeGNF, mines, picks) {
  if (picks >= MINES_GRID_SIZE - mines) return null;
  return minesEffectiveMultiplier(stakeGNF, mines, picks + 1);
}

function minesPayoutFor(stakeGNF, mines, picks) {
  if (picks <= 0) return 0;
  return toPayout(stakeGNF, minesCurrentMultiplier(stakeGNF, mines, picks));
}

function minesNextPayout(stakeGNF, mines, picks) {
  const next = minesNextMultiplier(stakeGNF, mines, picks);
  if (next == null) return 0;
  return toPayout(stakeGNF, next);
}

/** Tire `mines` positions distinctes parmi les 25 cases (Fisher-Yates partiel). */
function drawMinePositions(mines, { drawInt = randomInt } = {}) {
  const cells = Array.from({ length: MINES_GRID_SIZE }, (_, index) => index);
  for (let index = 0; index < mines; index += 1) {
    const span = MINES_GRID_SIZE - index;
    const offset = drawInt(span);
    if (!Number.isInteger(offset) || offset < 0 || offset >= span) {
      throw new Error('Tirage mines invalide');
    }
    const swap = index + offset;
    const current = cells[index];
    cells[index] = cells[swap];
    cells[swap] = current;
  }
  return cells.slice(0, mines).sort((a, b) => a - b);
}

function validateMinesCell(value) {
  const cell = Number(value);
  if (!Number.isInteger(cell) || cell < 0 || cell >= MINES_GRID_SIZE) {
    throw new ApiError('invalid_cell', 'Case invalide (0 à 24)');
  }
  return cell;
}

/** Prépare une manche : mise validée, nombre de mines et positions secrètes. */
function createMinesRound(body, { minePositions, drawInt } = {}) {
  const stakeGNF = toBetAmount(body?.amountGNF);
  const mines = validateMinesCount(body?.mines ?? 3);
  let positions = minePositions;
  if (positions == null) {
    positions = drawMinePositions(mines, { drawInt });
  }
  if (
    !Array.isArray(positions) ||
    positions.length !== mines ||
    new Set(positions).size !== mines ||
    positions.some(
      (cell) => !Number.isInteger(cell) || cell < 0 || cell >= MINES_GRID_SIZE,
    )
  ) {
    throw new Error('Positions de mines invalides');
  }
  return {
    stakeGNF,
    mines,
    minePositions: [...positions].sort((a, b) => a - b),
  };
}

/**
 * Révèle une case. Fonction pure : renvoie le nouvel état des cases sûres et,
 * si la grille est terminée, le gain dû (0 si une mine est touchée).
 */
function minesRevealStep(
  { stakeGNF, mines, minePositions, pickedCells },
  rawCell,
) {
  if (!Array.isArray(minePositions) || !Array.isArray(pickedCells)) {
    throw new Error('Manche Mines invalide');
  }
  const cell = validateMinesCell(rawCell);
  if (pickedCells.includes(cell)) {
    throw new ApiError(
      'cell_already_picked',
      'Cette case est déjà révélée',
      409,
    );
  }
  if (minePositions.includes(cell)) {
    return {
      hitMine: true,
      pickedCells: [...pickedCells],
      multiplier: minesCurrentMultiplier(stakeGNF, mines, pickedCells.length),
      payoutGNF: 0,
      completed: true,
      won: false,
    };
  }
  const nextPicked = [...pickedCells, cell];
  const completed = nextPicked.length >= MINES_GRID_SIZE - mines;
  const multiplier = minesEffectiveMultiplier(
    stakeGNF,
    mines,
    nextPicked.length,
  );
  return {
    hitMine: false,
    pickedCells: nextPicked,
    multiplier,
    payoutGNF: completed ? toPayout(stakeGNF, multiplier) : 0,
    completed,
    won: completed,
  };
}

// ---------------------------------------------------------------------------
// Plinko (12 rangées, 13 cases)
// ---------------------------------------------------------------------------

const PLINKO_ROWS = 12;
// Chaque table est symétrique et calibrée pour un rendement d'environ 97 %.
const PLINKO_RISKS = Object.freeze({
  low: Object.freeze([
    3.0, 2.0, 1.5, 1.3, 1.0, 0.9, 0.8, 0.9, 1.0, 1.3, 1.5, 2.0, 3.0,
  ]),
  medium: Object.freeze([
    25, 10, 4, 2, 1.2, 0.5, 0.33, 0.5, 1.2, 2, 4, 10, 25,
  ]),
  high: Object.freeze([
    160, 22, 8, 2, 0.7, 0.2, 0.2, 0.2, 0.7, 2, 8, 22, 160,
  ]),
});

function normalizePlinkoRisk(value) {
  const risk = value == null || value === '' ? 'medium' : String(value);
  if (!Object.prototype.hasOwnProperty.call(PLINKO_RISKS, risk)) {
    throw new ApiError(
      'invalid_risk',
      'Niveau de risque Plinko inconnu (low, medium, high)',
    );
  }
  return risk;
}

/** Lâche une bille : chaque rangée dévie à gauche (0) ou à droite (1). */
function playPlinko(body, { draw = () => randomInt(2) } = {}) {
  const stakeGNF = toBetAmount(body?.amountGNF);
  const risk = normalizePlinkoRisk(body?.risk);
  const multipliers = PLINKO_RISKS[risk];
  const path = [];
  let bucketIndex = 0;
  for (let row = 0; row < PLINKO_ROWS; row += 1) {
    const step = draw();
    if (step !== 0 && step !== 1) throw new Error('Tirage Plinko invalide');
    path.push(step);
    bucketIndex += step;
  }
  const multiplier = multipliers[bucketIndex];
  const payoutGNF = toPayout(stakeGNF, multiplier);
  return {
    game: 'plinko',
    risk,
    rows: PLINKO_ROWS,
    path,
    bucketIndex,
    multiplier,
    multipliers: [...multipliers],
    stakeGNF,
    payoutGNF,
    netGNF: payoutGNF - stakeGNF,
    won: payoutGNF > stakeGNF,
  };
}

// ---------------------------------------------------------------------------
// Roue de la fortune (24 segments)
// ---------------------------------------------------------------------------

// 11 segments perdants, 6 ×1,1, 3 ×1,5, 2 ×2, 1 ×3 et 1 ×5 : RTP ≈ 96,25 %.
const WHEEL_SEGMENTS = Object.freeze([
  0, 1.1, 0, 1.5, 0, 2, 0, 1.1, 0, 5, 0, 1.1, 0, 1.5, 1.1, 3, 0, 1.1,
  0, 2, 0, 1.5, 0, 1.1,
]);

function playWheel(body, { draw = () => randomInt(WHEEL_SEGMENTS.length) } = {}) {
  const stakeGNF = toBetAmount(body?.amountGNF);
  const index = draw();
  if (
    !Number.isInteger(index) ||
    index < 0 ||
    index >= WHEEL_SEGMENTS.length
  ) {
    throw new Error('Tirage roue de la fortune invalide');
  }
  const multiplier = WHEEL_SEGMENTS[index];
  const payoutGNF = toPayout(stakeGNF, multiplier);
  return {
    game: 'wheel',
    index,
    segmentCount: WHEEL_SEGMENTS.length,
    multiplier,
    stakeGNF,
    payoutGNF,
    netGNF: payoutGNF - stakeGNF,
    won: payoutGNF > stakeGNF,
  };
}

// ---------------------------------------------------------------------------
// Penalty Kick (6 zones de tir, 6 zones de plongeon du gardien)
// ---------------------------------------------------------------------------

// Le gardien plonge selon ces poids (somme = 100). Le multiplicateur de
// chaque zone vise un rendement d'environ 96 % face à cette distribution.
const PENALTY_ZONES = Object.freeze([
  { code: 'leftLow', label: 'Bas gauche', multiplier: 1.2, keeperWeight: 20 },
  { code: 'centerLow', label: 'Bas centre', multiplier: 1.26, keeperWeight: 24 },
  { code: 'rightLow', label: 'Bas droit', multiplier: 1.2, keeperWeight: 20 },
  { code: 'leftHigh', label: 'Haut gauche', multiplier: 1.09, keeperWeight: 12 },
  { code: 'centerHigh', label: 'Haut centre', multiplier: 1.09, keeperWeight: 12 },
  { code: 'rightHigh', label: 'Haut droit', multiplier: 1.09, keeperWeight: 12 },
]);

const PENALTY_BY_CODE = new Map(
  PENALTY_ZONES.map((zone) => [zone.code, zone]),
);
const PENALTY_TOTAL_WEIGHT = PENALTY_ZONES.reduce(
  (total, zone) => total + zone.keeperWeight,
  0,
);

function normalizePenaltyZone(value) {
  const zone = PENALTY_BY_CODE.get(String(value ?? ''));
  if (!zone) {
    throw new ApiError('invalid_zone', 'Zone de tir invalide');
  }
  return zone;
}

function drawKeeperZone(roll) {
  let remaining = roll;
  for (const zone of PENALTY_ZONES) {
    if (remaining < zone.keeperWeight) return zone;
    remaining -= zone.keeperWeight;
  }
  return PENALTY_ZONES[PENALTY_ZONES.length - 1];
}

/** Tire un penalty : but si le gardien ne plonge pas dans la même zone. */
function playPenalty(body, { draw = () => randomInt(PENALTY_TOTAL_WEIGHT) } = {}) {
  const stakeGNF = toBetAmount(body?.amountGNF);
  const target = normalizePenaltyZone(body?.zone);
  const roll = draw();
  if (
    !Number.isInteger(roll) ||
    roll < 0 ||
    roll >= PENALTY_TOTAL_WEIGHT
  ) {
    throw new Error('Tirage penalty invalide');
  }
  const keeper = drawKeeperZone(roll);
  const saved = keeper.code === target.code;
  const multiplier = saved ? 0 : target.multiplier;
  const payoutGNF = toPayout(stakeGNF, multiplier);
  return {
    game: 'penalty',
    zone: target.code,
    zoneLabel: target.label,
    keeperZone: keeper.code,
    keeperLabel: keeper.label,
    saved,
    goal: !saved,
    multiplier,
    stakeGNF,
    payoutGNF,
    netGNF: payoutGNF - stakeGNF,
    won: payoutGNF > stakeGNF,
  };
}

/** Configuration publique : bornes et payouts. */
function publicConfig() {
  return {
    minBetGNF: MIN_BET_GNF,
    maxBetGNF: MAX_BET_GNF,
    roulette: {
      redNumbers: RED_NUMBERS,
      payouts: {
        number: 36,
        red: 2,
        black: 2,
        even: 2,
        odd: 2,
        low: 2,
        high: 2,
        dozen: 3,
        column: 3,
      },
    },
    slots: {
      symbols: SLOT_SYMBOLS.map((symbol) => ({
        code: symbol.code,
        label: symbol.label,
        emoji: symbol.emoji,
        tripleMultiplier: symbol.tripleMultiplier,
      })),
      cherryPairMultiplier: 2,
      otherPairMultiplier: 1,
    },
    mines: {
      gridSize: MINES_GRID_SIZE,
      minMines: MINES_MIN_MINES,
      maxMines: MINES_MAX_MINES,
      rtpPercent: MINES_RTP * 100,
    },
    plinko: {
      rows: PLINKO_ROWS,
      risks: {
        low: [...PLINKO_RISKS.low],
        medium: [...PLINKO_RISKS.medium],
        high: [...PLINKO_RISKS.high],
      },
    },
    wheel: {
      segments: [...WHEEL_SEGMENTS],
    },
    penalty: {
      zones: PENALTY_ZONES.map((zone) => ({ ...zone })),
    },
  };
}

module.exports = {
  MIN_BET_GNF,
  MAX_BET_GNF,
  MAX_PAYOUT_GNF,
  MAX_ROULETTE_BETS,
  RED_NUMBERS,
  SLOT_SYMBOLS,
  MINES_GRID_SIZE,
  MINES_MIN_MINES,
  MINES_MAX_MINES,
  MINES_RTP,
  PLINKO_ROWS,
  PLINKO_RISKS,
  WHEEL_SEGMENTS,
  PENALTY_ZONES,
  toBetAmount,
  rouletteColor,
  rouletteMultiplier,
  normalizeRouletteBet,
  normalizeRouletteBets,
  playRoulette,
  slotsMultiplier,
  playSlots,
  minesSurvivalProbability,
  minesRawMultiplier,
  minesMaxMultiplier,
  minesCurrentMultiplier,
  minesNextMultiplier,
  minesPayoutFor,
  minesNextPayout,
  drawMinePositions,
  validateMinesCell,
  createMinesRound,
  minesRevealStep,
  normalizePlinkoRisk,
  playPlinko,
  playWheel,
  normalizePenaltyZone,
  playPenalty,
  publicConfig,
};
