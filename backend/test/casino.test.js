'use strict';

// Tests du moteur de casino : règles de paiement, tirages injectés et
// rendement théorique. Aucun réseau, aucune base : uniquement les fonctions
// pures de src/casino.js.

const { test } = require('node:test');
const assert = require('node:assert/strict');

const casino = require('../src/casino');

test('roulette : un numéro plein paie 36 fois la mise', () => {
  const result = casino.playRoulette(
    { betType: 'number', betValue: 17, amountGNF: 1000 },
    { draw: () => 17 },
  );
  assert.equal(result.number, 17);
  assert.equal(result.color, 'black');
  assert.equal(result.multiplier, 36);
  assert.equal(result.payoutGNF, 36000);
  assert.equal(result.netGNF, 35000);
  assert.equal(result.won, true);
});

test('roulette : le zéro fait perdre les paris extérieurs', () => {
  for (const betType of ['red', 'black', 'even', 'odd', 'low', 'high']) {
    const result = casino.playRoulette(
      { betType, amountGNF: 1000 },
      { draw: () => 0 },
    );
    assert.equal(result.number, 0);
    assert.equal(result.color, 'green');
    assert.equal(result.payoutGNF, 0, `${betType} doit perdre sur le zéro`);
  }
  assert.equal(
    casino.playRoulette(
      { betType: 'number', betValue: 0, amountGNF: 1000 },
      { draw: () => 0 },
    ).payoutGNF,
    36000,
  );
});

test('roulette : couleurs, pair/impair et douzaines', () => {
  assert.equal(
    casino.playRoulette({ betType: 'red', amountGNF: 500 }, { draw: () => 16 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette({ betType: 'black', amountGNF: 500 }, { draw: () => 17 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette({ betType: 'even', amountGNF: 500 }, { draw: () => 18 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette({ betType: 'odd', amountGNF: 500 }, { draw: () => 17 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette({ betType: 'low', amountGNF: 500 }, { draw: () => 18 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette({ betType: 'high', amountGNF: 500 }, { draw: () => 19 }).payoutGNF,
    1000,
  );
  assert.equal(
    casino.playRoulette(
      { betType: 'dozen', betValue: 2, amountGNF: 500 },
      { draw: () => 17 },
    ).payoutGNF,
    1500,
  );
  assert.equal(
    casino.playRoulette(
      { betType: 'column', betValue: 2, amountGNF: 500 },
      { draw: () => 17 },
    ).payoutGNF,
    1500,
  );
});

test('roulette : refuse les paris et les mises invalides', () => {
  assert.throws(
    () => casino.playRoulette({ betType: 'violet', amountGNF: 1000 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () => casino.playRoulette({ betType: 'number', betValue: 37, amountGNF: 1000 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () => casino.playRoulette({ betType: 'dozen', betValue: 4, amountGNF: 1000 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () => casino.playRoulette({ betType: 'red', amountGNF: 99 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () => casino.playRoulette({ betType: 'red', amountGNF: 1.5 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () => casino.playRoulette({ betType: 'red', amountGNF: 500001 }),
    (error) => error.code === 'invalid_bet',
  );
});

test('roulette : plusieurs paris sur le tapis partagent le même tirage', () => {
  const result = casino.playRoulette(
    {
      bets: [
        { betType: 'number', betValue: 17, amountGNF: 1000 },
        { betType: 'red', amountGNF: 500 },
        { betType: 'black', amountGNF: 500 },
        { betType: 'dozen', betValue: 2, amountGNF: 1000 },
        { betType: 'column', betValue: 2, amountGNF: 500 },
      ],
    },
    { draw: () => 17 },
  );
  assert.equal(result.number, 17);
  assert.equal(result.color, 'black');
  assert.equal(result.betType, 'multiple');
  assert.equal(result.betValue, null);
  assert.equal(result.multiplier, null);
  assert.equal(result.stakeGNF, 3500);
  assert.equal(result.bets.length, 5);
  // 17 est noir, dans la 2e douzaine et la 2e colonne ; rouge perd.
  assert.deepEqual(
    result.bets.map((bet) => bet.payoutGNF),
    [36000, 0, 1000, 3000, 1500],
  );
  assert.equal(result.bets[0].multiplier, 36);
  assert.equal(result.bets[1].won, false);
  assert.equal(result.payoutGNF, 41500);
  assert.equal(result.netGNF, 38000);
  assert.equal(result.won, true);
});

test('roulette : un tour multiple perdant ne rend rien', () => {
  const result = casino.playRoulette(
    {
      bets: [
        { betType: 'red', amountGNF: 1000 },
        { betType: 'even', amountGNF: 1000 },
        { betType: 'number', betValue: 17, amountGNF: 1000 },
      ],
    },
    { draw: () => 3 },
  );
  // 3 est rouge et impair : seul le pari rouge est payé.
  assert.equal(result.color, 'red');
  assert.equal(result.stakeGNF, 3000);
  assert.equal(result.payoutGNF, 2000);
  assert.equal(result.netGNF, -1000);
  assert.deepEqual(
    result.bets.map((bet) => bet.won),
    [true, false, false],
  );
});

test('roulette : fusionne deux mises sur le même emplacement', () => {
  const result = casino.playRoulette(
    {
      bets: [
        { betType: 'red', amountGNF: 1000 },
        { betType: 'red', amountGNF: 500 },
      ],
    },
    { draw: () => 1 },
  );
  assert.equal(result.bets.length, 1);
  assert.equal(result.betType, 'red');
  assert.equal(result.stakeGNF, 1500);
  assert.equal(result.payoutGNF, 3000);
});

test('roulette : refuse les tours multiples invalides', () => {
  assert.throws(
    () => casino.playRoulette({ bets: [] }, { draw: () => 1 }),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () =>
      casino.playRoulette(
        {
          bets: Array.from({ length: casino.MAX_ROULETTE_BETS + 1 }, () => ({
            betType: 'red',
            amountGNF: 100,
          })),
        },
        { draw: () => 1 },
      ),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () =>
      casino.playRoulette(
        {
          bets: [
            { betType: 'red', amountGNF: 300000 },
            { betType: 'black', amountGNF: 300000 },
          ],
        },
        { draw: () => 1 },
      ),
    (error) => error.code === 'invalid_bet',
  );
  assert.throws(
    () =>
      casino.playRoulette(
        {
          bets: [
            { betType: 'red', amountGNF: 1000 },
            { betType: 'number', betValue: 40, amountGNF: 1000 },
          ],
        },
        { draw: () => 1 },
      ),
    (error) => error.code === 'invalid_bet',
  );
});

test('machine à sous : trois symboles identiques', () => {
  const seven = casino.playSlots(
    { amountGNF: 1000 },
    { drawSymbol: () => 'sept' },
  );
  assert.equal(seven.multiplier, 25);
  assert.equal(seven.payoutGNF, 25000);

  const diamond = casino.playSlots(
    { amountGNF: 1000 },
    { drawSymbol: () => 'diamant' },
  );
  assert.equal(diamond.multiplier, 50);
  assert.equal(diamond.payoutGNF, 50000);
});

test('machine à sous : paires et absence de paire', () => {
  const symbols = ['cerise', 'cerise', 'citron'];
  assert.equal(casino.slotsMultiplier(symbols), 2);
  assert.equal(casino.slotsMultiplier(['citron', 'citron', 'cerise']), 1);
  assert.equal(casino.slotsMultiplier(['cerise', 'citron', 'cloche']), 0);
  assert.equal(casino.slotsMultiplier(['cerise', 'citron', 'cerise']), 2);
});

test('machine à sous : refuse un symbole inconnu', () => {
  assert.throws(() => casino.slotsMultiplier(['cerise', 'inconnu', 'citron']));
});

test('machine à sous : rendement théorique proche de 96 %', () => {
  const total = casino.SLOT_SYMBOLS.reduce(
    (sum, symbol) => sum + symbol.weight,
    0,
  );
  const probabilities = new Map(
    casino.SLOT_SYMBOLS.map((symbol) => [symbol.code, symbol.weight / total]),
  );
  const triple = casino.SLOT_SYMBOLS.reduce(
    (sum, symbol) =>
      sum + probabilities.get(symbol.code) ** 3 * symbol.tripleMultiplier,
    0,
  );
  const cherryPair = 3 * probabilities.get('cerise') ** 2 * (1 - probabilities.get('cerise')) * 2;
  const otherPair =
    3 *
    casino.SLOT_SYMBOLS.filter((symbol) => symbol.code !== 'cerise').reduce(
      (sum, symbol) => sum + probabilities.get(symbol.code) ** 2 * (1 - probabilities.get(symbol.code)),
      0,
    ) *
    1;
  const rtp = triple + cherryPair + otherPair;
  assert.ok(rtp > 0.9 && rtp < 1, `RTP inattendu : ${rtp}`);
});

test('la configuration publique ne propose plus de courses', () => {
  const config = casino.publicConfig();
  assert.equal(config.minBetGNF, 100);
  assert.equal(config.maxBetGNF, 500000);
  assert.equal(config.racing, undefined);
  assert.equal(casino.RACING_EVENTS, undefined);
  assert.equal(casino.playRace, undefined);
});

// ---------------------------------------------------------------------------
// Lot 1 : Mines, Plinko, Roue de la fortune, Penalty Kick
// ---------------------------------------------------------------------------

test('mines : le multiplicateur progresse avec les cases sûres (RTP ~97 %)', () => {
  assert.equal(casino.MINES_GRID_SIZE, 25);
  assert.equal(casino.minesRawMultiplier(3, 0), 1);
  // 3 mines : 22/25 = 0,88 de survie au premier choix.
  assert.equal(casino.minesRawMultiplier(3, 1), 1.10);
  assert.equal(casino.minesRawMultiplier(3, 2), 1.25);
  let previous = 1;
  for (let picks = 1; picks <= 22; picks += 1) {
    const multiplier = casino.minesRawMultiplier(3, picks);
    assert.ok(multiplier >= previous, `multiplicateur non croissant à ${picks}`);
    previous = multiplier;
    const probability = casino.minesSurvivalProbability(3, picks);
    const rtp = probability * multiplier;
    assert.ok(
      rtp > 0.96 && rtp <= 0.97,
      `RTP Mines inattendu à ${picks} cases : ${rtp}`,
    );
  }
});

test('mines : le plafond de gain borne les multiplicateurs extrêmes', () => {
  const stake = 500000;
  const picks = 12;
  const mines = 13;
  const raw = casino.minesRawMultiplier(mines, picks);
  assert.ok(raw > 1000000);
  assert.equal(casino.minesMaxMultiplier(stake), 200);
  assert.equal(casino.minesCurrentMultiplier(stake, mines, picks), 200);
  assert.equal(
    casino.minesPayoutFor(stake, mines, picks),
    casino.MAX_PAYOUT_GNF,
  );
});

test('mines : tirage, révélation sûre, mine et grille terminée', () => {
  const deterministic = casino.createMinesRound(
    { amountGNF: 1000, mines: 2 },
    { minePositions: [3, 17] },
  );
  assert.deepEqual(deterministic.minePositions, [3, 17]);
  assert.equal(deterministic.stakeGNF, 1000);

  const state = {
    stakeGNF: 1000,
    mines: 2,
    minePositions: [3, 17],
    pickedCells: [],
  };
  const safe = casino.minesRevealStep(state, 5);
  assert.equal(safe.hitMine, false);
  assert.deepEqual(safe.pickedCells, [5]);
  assert.equal(safe.completed, false);
  assert.equal(safe.multiplier, casino.minesCurrentMultiplier(1000, 2, 1));
  assert.equal(casino.minesCurrentMultiplier(1000, 2, 1), 1.05);

  const hit = casino.minesRevealStep(
    { ...state, pickedCells: [5] },
    17,
  );
  assert.equal(hit.hitMine, true);
  assert.equal(hit.completed, true);
  assert.equal(hit.won, false);
  assert.equal(hit.payoutGNF, 0);
  assert.deepEqual(hit.pickedCells, [5]);

  assert.throws(
    () => casino.minesRevealStep({ ...state, pickedCells: [5] }, 5),
    (error) => error.code === 'cell_already_picked',
  );
  assert.throws(
    () => casino.minesRevealStep(state, 25),
    (error) => error.code === 'invalid_cell',
  );
});

test('mines : révéler toutes les cases sûres encaisse automatiquement', () => {
  const minePositions = [];
  for (let cell = 0; cell < 25; cell += 1) {
    if (cell !== 12) minePositions.push(cell);
  }
  const round = casino.createMinesRound(
    { amountGNF: 1000, mines: 24 },
    { minePositions },
  );
  assert.equal(round.mines, 24);
  const step = casino.minesRevealStep(
    {
      stakeGNF: 1000,
      mines: 24,
      minePositions: round.minePositions,
      pickedCells: [],
    },
    12,
  );
  assert.equal(step.hitMine, false);
  assert.equal(step.completed, true);
  assert.equal(step.won, true);
  assert.equal(step.multiplier, 24.25);
  assert.equal(step.payoutGNF, 24250);
});

test('mines : le tirage cryptographique reste dans la grille et refuse les saisies invalides', () => {
  const positions = casino.drawMinePositions(4);
  assert.equal(positions.length, 4);
  assert.equal(new Set(positions).size, 4);
  for (const cell of positions) {
    assert.ok(Number.isInteger(cell) && cell >= 0 && cell < 25);
  }
  assert.deepEqual(
    casino.drawMinePositions(2, { drawInt: (span) => span - 1 }),
    [0, 24],
  );
  for (const mines of [0, 25, 2.5, 'trois']) {
    assert.throws(
      () => casino.createMinesRound({ amountGNF: 1000, mines }),
      (error) => error.code === 'invalid_mines',
    );
  }
  assert.throws(
    () => casino.createMinesRound({ amountGNF: 50, mines: 3 }),
    (error) => error.code === 'invalid_bet',
  );
});

test('plinko : la case dépend du nombre de déviations à droite', () => {
  const left = casino.playPlinko(
    { amountGNF: 1000, risk: 'low' },
    { draw: () => 0 },
  );
  assert.equal(left.game, 'plinko');
  assert.equal(left.path.length, 12);
  assert.equal(left.bucketIndex, 0);
  assert.equal(left.multiplier, 3.0);
  assert.equal(left.payoutGNF, 3000);
  assert.equal(left.won, true);

  const right = casino.playPlinko(
    { amountGNF: 1000, risk: 'high' },
    { draw: () => 1 },
  );
  assert.equal(right.bucketIndex, 12);
  assert.equal(right.multiplier, 160);
  assert.equal(right.payoutGNF, 160000);

  const steps = [1, 1, 1, 0, 1, 0, 1, 0, 0, 0, 0, 0];
  let cursor = 0;
  const mixed = casino.playPlinko(
    { amountGNF: 1000, risk: 'medium' },
    { draw: () => steps[cursor++] },
  );
  assert.equal(mixed.bucketIndex, 5);
  assert.equal(mixed.multiplier, 0.5);
  assert.equal(mixed.payoutGNF, 500);

  const center = casino.playPlinko(
    { amountGNF: 1000 },
    { draw: () => 0 },
  );
  assert.equal(center.risk, 'medium');

  assert.throws(
    () => casino.playPlinko({ amountGNF: 1000, risk: 'extreme' }),
    (error) => error.code === 'invalid_risk',
  );
  assert.throws(
    () => casino.playPlinko({ amountGNF: 1000 }, { draw: () => 2 }),
    /Tirage Plinko invalide/,
  );
});

test('plinko : les trois risques offrent un rendement proche de 97 %', () => {
  const combinations = [1, 12, 66, 220, 495, 792, 924, 792, 495, 220, 66, 12, 1];
  for (const risk of ['low', 'medium', 'high']) {
    const multipliers = casino.PLINKO_RISKS[risk];
    assert.equal(multipliers.length, 13);
    let expected = 0;
    for (let bucket = 0; bucket < multipliers.length; bucket += 1) {
      expected += (combinations[bucket] / 4096) * multipliers[bucket];
    }
    assert.ok(
      expected > 0.96 && expected < 0.98,
      `RTP Plinko ${risk} inattendu : ${expected}`,
    );
  }
});

test('roue de la fortune : 24 segments, multiplicateurs et rendement ~96,25 %', () => {
  assert.equal(casino.WHEEL_SEGMENTS.length, 24);
  assert.equal(casino.WHEEL_SEGMENTS.filter((value) => value === 0).length, 11);
  const rtp =
    casino.WHEEL_SEGMENTS.reduce((sum, value) => sum + value, 0) / 24;
  assert.ok(rtp > 0.95 && rtp < 0.97, `RTP roue inattendu : ${rtp}`);

  const jackpot = casino.playWheel(
    { amountGNF: 1000 },
    { draw: () => 9 },
  );
  assert.equal(jackpot.multiplier, 5);
  assert.equal(jackpot.payoutGNF, 5000);
  assert.equal(jackpot.netGNF, 4000);
  assert.equal(jackpot.won, true);
  assert.equal(jackpot.segmentCount, 24);

  const zero = casino.playWheel({ amountGNF: 1000 }, { draw: () => 0 });
  assert.equal(zero.multiplier, 0);
  assert.equal(zero.payoutGNF, 0);
  assert.equal(zero.won, false);
  assert.equal(zero.netGNF, -1000);

  const small = casino.playWheel({ amountGNF: 1000 }, { draw: () => 1 });
  assert.equal(small.multiplier, 1.1);
  assert.equal(small.payoutGNF, 1100);

  assert.throws(
    () => casino.playWheel({ amountGNF: 1000 }, { draw: () => 24 }),
    /Tirage roue de la fortune invalide/,
  );
});

test('penalty : but, arrêt du gardien et rendement ~96 %', () => {
  assert.equal(casino.PENALTY_ZONES.length, 6);
  const totalWeight = casino.PENALTY_ZONES.reduce(
    (sum, zone) => sum + zone.keeperWeight,
    0,
  );
  assert.equal(totalWeight, 100);
  for (const zone of casino.PENALTY_ZONES) {
    const expected = (1 - zone.keeperWeight / 100) * zone.multiplier;
    assert.ok(
      expected > 0.95 && expected < 0.97,
      `RTP Penalty ${zone.code} inattendu : ${expected}`,
    );
  }

  // Roll 0..19 : le gardien plonge bas gauche.
  const saved = casino.playPenalty(
    { amountGNF: 1000, zone: 'leftLow' },
    { draw: () => 10 },
  );
  assert.equal(saved.saved, true);
  assert.equal(saved.goal, false);
  assert.equal(saved.keeperZone, 'leftLow');
  assert.equal(saved.multiplier, 0);
  assert.equal(saved.payoutGNF, 0);
  assert.equal(saved.netGNF, -1000);
  assert.equal(saved.won, false);

  // Roll 20..43 : gardien au centre bas, le tir à gauche bas marque.
  const goal = casino.playPenalty(
    { amountGNF: 1000, zone: 'leftLow' },
    { draw: () => 20 },
  );
  assert.equal(goal.goal, true);
  assert.equal(goal.saved, false);
  assert.equal(goal.keeperZone, 'centerLow');
  assert.equal(goal.multiplier, 1.2);
  assert.equal(goal.payoutGNF, 1200);
  assert.equal(goal.won, true);

  const center = casino.playPenalty(
    { amountGNF: 1000, zone: 'centerLow' },
    { draw: () => 50 },
  );
  assert.equal(center.keeperZone, 'rightLow');
  assert.equal(center.multiplier, 1.26);
  assert.equal(center.payoutGNF, 1260);

  assert.throws(
    () => casino.playPenalty({ amountGNF: 1000, zone: 'poteau' }),
    (error) => error.code === 'invalid_zone',
  );
  assert.throws(
    () =>
      casino.playPenalty(
        { amountGNF: 1000, zone: 'leftLow' },
        { draw: () => 100 },
      ),
    /Tirage penalty invalide/,
  );
});

test('la configuration publique expose les nouveaux jeux du Lot 1', () => {
  const config = casino.publicConfig();
  assert.equal(config.mines.gridSize, 25);
  assert.equal(config.mines.minMines, 1);
  assert.equal(config.mines.maxMines, 24);
  assert.equal(config.plinko.rows, 12);
  assert.deepEqual(Object.keys(config.plinko.risks), ['low', 'medium', 'high']);
  assert.equal(config.wheel.segments.length, 24);
  assert.equal(config.penalty.zones.length, 6);
  assert.equal(config.mines.minePositions, undefined);
});
