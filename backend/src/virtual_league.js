'use strict';

// Ligue virtuelle WinnerLife : quatre matchs de football simulés à chaque
// journée, toutes les trois minutes, 24 h/24. Le calendrier, les cotes fixes
// et le scénario des buts sont générés et conservés côté serveur avec le
// générateur cryptographique de Node. Le client ne reçoit que le score et les
// buts déjà survenus pendant la phase live ; il ne peut jamais parier après
// le coup d'envoi ni choisir une cote.

const crypto = require('node:crypto');

const DEFAULT_BETTING_MS = 120_000; // 2 minutes pour parier
const DEFAULT_LIVE_MS = 60_000; // 1 minute de match animé
const MIN_STAKE_GNF = 100;
const MAX_STAKE_GNF = 500_000;
const SELECTIONS = Object.freeze(['home', 'draw', 'away']);
const SELECTION_LABELS = Object.freeze({
  home: 'Domicile',
  draw: 'Match nul',
  away: 'Extérieur',
});

const TEAMS = Object.freeze([
  { id: 'conakry', name: 'Conakry FC', short: 'CON', strength: 82 },
  { id: 'labe', name: 'Labé United', short: 'LAB', strength: 76 },
  { id: 'kankan', name: 'Kankan SC', short: 'KAN', strength: 74 },
  { id: 'kindia', name: 'Kindia Athletic', short: 'KIN', strength: 71 },
  { id: 'nzerekore', name: 'Nzérékoré FC', short: 'NZE', strength: 68 },
  { id: 'boke', name: 'Boké Rangers', short: 'BOK', strength: 66 },
  { id: 'mamou', name: 'Mamou City', short: 'MAM', strength: 64 },
  { id: 'faranah', name: 'Faranah Stars', short: 'FAR', strength: 61 },
]);
const TEAM_BY_NAME = new Map(TEAMS.map((team) => [team.name, team]));

function envMs(name, fallback) {
  const value = Number(process.env[name]);
  return Number.isInteger(value) && value >= 1000 && value <= 3_600_000
    ? value
    : fallback;
}

function toMs(value) {
  if (value instanceof Date) return value.getTime();
  if (typeof value === 'number') return value;
  return new Date(value).getTime();
}

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

function teamStrength(name) {
  return TEAM_BY_NAME.get(name)?.strength ?? 68;
}

/**
 * Appariements d'une journée par la méthode du cercle : les 8 équipes jouent
 * exactement une fois, et chaque journée fait tourner les oppositions.
 */
function pairingsForRound(roundNumber) {
  const n = TEAMS.length;
  const fixed = TEAMS[n - 1];
  const rotating = TEAMS.slice(0, n - 1);
  const shift = (Math.max(1, Math.trunc(roundNumber)) - 1) % rotating.length;
  const arranged = [
    ...rotating.slice(shift),
    ...rotating.slice(0, shift),
  ];
  const pairs = [];
  const middle = arranged.length - 1 - Math.floor(arranged.length / 2);
  // fixed affronte l'équipe du milieu, les autres se rencontrent en miroir.
  for (let i = 0; i < Math.floor(arranged.length / 2); i += 1) {
    pairs.push([arranged[i], arranged[arranged.length - 1 - i]]);
  }
  pairs.splice(Math.floor(pairs.length / 2), 0, [fixed, arranged[middle]]);
  return pairs.map(([first, second], index) => {
    const flip = (shift + index) % 2 === 1;
    const home = flip ? second : first;
    const away = flip ? first : second;
    return { homeTeam: home.name, awayTeam: away.name };
  });
}

/** Cotes fixes en millièmes (1,85 → 1850) calculées depuis la force des équipes. */
function oddsForMatch(homeTeam, awayTeam) {
  const diff = teamStrength(homeTeam) + 6 - teamStrength(awayTeam);
  const logistic = 1 / (1 + Math.exp(-diff / 12));
  const pDraw = clamp(0.27 - Math.abs(diff) * 0.0035, 0.14, 0.27);
  const pHome = (1 - pDraw) * logistic;
  const pAway = (1 - pDraw) * (1 - logistic);
  const margin = 1.08;
  const toMilli = (probability) =>
    clamp(Math.round(1000 / (probability * margin)), 1100, 9500);
  return {
    home: toMilli(pHome),
    draw: toMilli(pDraw),
    away: toMilli(pAway),
  };
}

function poissonWeights(lambda) {
  const weights = [];
  let total = 0;
  let factorial = 1;
  for (let k = 0; k <= 5; k += 1) {
    if (k > 0) factorial *= k;
    const weight = Math.exp(-lambda) * lambda ** k / factorial;
    weights.push(weight);
    total += weight;
  }
  return weights.map((weight) => Math.round((weight / total) * 10000));
}

function sampleGoals(lambda, drawInt) {
  const weights = poissonWeights(lambda);
  const total = weights.reduce((sum, weight) => sum + weight, 0);
  let roll = drawInt(total);
  for (let k = 0; k < weights.length; k += 1) {
    if (roll < weights[k]) return k;
    roll -= weights[k];
  }
  return 0;
}

/**
 * Simule un match : score final et minutes des buts. Le scénario complet est
 * stocké côté serveur ; la API n'en dévoile que ce qui est déjà joué.
 */
function simulateMatch({ homeTeam, awayTeam, roundNumber, position, drawInt }) {
  const diff = teamStrength(homeTeam) + 6 - teamStrength(awayTeam);
  const homeLambda = clamp(1.35 + diff * 0.025, 0.35, 3.2);
  const awayLambda = clamp(1.05 - diff * 0.018, 0.25, 2.8);
  const homeGoals = sampleGoals(homeLambda, drawInt);
  const awayGoals = sampleGoals(awayLambda, drawInt);
  const sides = [
    ...Array.from({ length: homeGoals }, () => 'home'),
    ...Array.from({ length: awayGoals }, () => 'away'),
  ];
  // Mélange cryptographique de l'ordre des buts, puis minutes distinctes.
  for (let i = sides.length - 1; i > 0; i -= 1) {
    const j = drawInt(i + 1);
    [sides[i], sides[j]] = [sides[j], sides[i]];
  }
  const usedMinutes = new Set();
  const events = [];
  for (const side of sides) {
    let minute = 1 + drawInt(90);
    let guard = 0;
    while (usedMinutes.has(minute) && guard < 200) {
      minute = 1 + drawInt(90);
      guard += 1;
    }
    if (usedMinutes.has(minute)) {
      // Cas improbable où le tirage boucle : prendre la première minute libre.
      for (let candidate = 1; candidate <= 90; candidate += 1) {
        if (!usedMinutes.has(candidate)) {
          minute = candidate;
          break;
        }
      }
    }
    usedMinutes.add(minute);
    events.push({ minute, side });
  }
  events.sort((a, b) => a.minute - b.minute);
  const odds = oddsForMatch(homeTeam, awayTeam);
  return {
    id: `vm_${roundNumber}_${position + 1}`,
    position,
    homeTeam,
    awayTeam,
    homeOddsMilli: odds.home,
    drawOddsMilli: odds.draw,
    awayOddsMilli: odds.away,
    homeGoals,
    awayGoals,
    events,
    status: 'scheduled',
  };
}

function createRound({
  number,
  createdAtMs,
  bettingMs,
  liveMs,
  drawInt = (max) => crypto.randomInt(max),
}) {
  const createdAt = createdAtMs;
  const startsAt = createdAt + bettingMs;
  const endsAt = startsAt + liveMs;
  const matches = pairingsForRound(number).map((pair, position) =>
    simulateMatch({
      homeTeam: pair.homeTeam,
      awayTeam: pair.awayTeam,
      roundNumber: number,
      position,
      drawInt,
    }),
  );
  return {
    id: `vround_${createdAt}_${number}`,
    number,
    status: 'open',
    createdAt,
    startsAt,
    endsAt,
    settledAt: null,
    matches,
  };
}

function phaseAt(round, nowMs) {
  const startsAt = toMs(round.startsAt);
  const endsAt = toMs(round.endsAt);
  if (nowMs < startsAt) return 'open';
  if (nowMs < endsAt) return 'live';
  return 'finished';
}

function visibleEvents(match, phase, minute) {
  const events = Array.isArray(match.events) ? match.events : [];
  if (phase === 'open') return [];
  if (phase === 'finished') return events.map((event) => ({ ...event }));
  return events
    .filter((event) => event.minute <= minute)
    .map((event) => ({ ...event }));
}

/** Vue publique d'une journée : aucun résultat tant que le match n'a pas commencé. */
function serializeRound(round, nowMs = Date.now()) {
  if (!round) return null;
  const phase = round.status === 'finished' ? 'finished' : phaseAt(round, nowMs);
  const startsAt = toMs(round.startsAt);
  const endsAt = toMs(round.endsAt);
  const elapsed =
    phase === 'open' ? 0 : phase === 'finished' ? 1 : clamp((nowMs - startsAt) / Math.max(1, endsAt - startsAt), 0, 1);
  const minute =
    phase === 'open' ? 0 : phase === 'finished' ? 90 : clamp(Math.ceil(elapsed * 90), 1, 90);
  return {
    id: round.id,
    number: round.number,
    phase,
    createdAt: new Date(toMs(round.createdAt)).toISOString(),
    startsAt: new Date(startsAt).toISOString(),
    endsAt: new Date(endsAt).toISOString(),
    minute,
    serverNow: new Date(nowMs).toISOString(),
    matches: (round.matches ?? []).map((match) => {
      const events = visibleEvents(match, phase, minute);
      const homeScore = events.filter((event) => event.side === 'home').length;
      const awayScore = events.filter((event) => event.side === 'away').length;
      return {
        id: match.id,
        position: match.position,
        homeTeam: match.homeTeam,
        awayTeam: match.awayTeam,
        homeOddsMilli: Number(match.homeOddsMilli),
        drawOddsMilli: Number(match.drawOddsMilli),
        awayOddsMilli: Number(match.awayOddsMilli),
        phase,
        minute,
        status:
          phase === 'finished'
            ? 'finished'
            : phase === 'live'
              ? 'live'
              : 'scheduled',
        homeScore: phase === 'open' ? 0 : homeScore,
        awayScore: phase === 'open' ? 0 : awayScore,
        events,
        finalHomeGoals:
          phase === 'finished' ? Number(match.homeGoals ?? homeScore) : null,
        finalAwayGoals:
          phase === 'finished' ? Number(match.awayGoals ?? awayScore) : null,
      };
    }),
  };
}

function outcomeOf(match) {
  const home = Number(match.homeGoals ?? 0);
  const away = Number(match.awayGoals ?? 0);
  if (home > away) return 'home';
  if (home < away) return 'away';
  return 'draw';
}

/** Classement cumulé sur les matchs terminés fournis. */
function computeStandings(matches = []) {
  const table = new Map();
  const ensure = (team) => {
    if (!table.has(team)) {
      table.set(team, {
        team,
        short: TEAM_BY_NAME.get(team)?.short ?? team.slice(0, 3).toUpperCase(),
        played: 0,
        won: 0,
        drawn: 0,
        lost: 0,
        goalsFor: 0,
        goalsAgainst: 0,
        goalDifference: 0,
        points: 0,
      });
    }
    return table.get(team);
  };
  for (const team of TEAMS) ensure(team.name);
  for (const match of matches) {
    if (!match || match.homeGoals == null || match.awayGoals == null) continue;
    const home = ensure(match.homeTeam);
    const away = ensure(match.awayTeam);
    const homeGoals = Number(match.homeGoals);
    const awayGoals = Number(match.awayGoals);
    home.played += 1;
    away.played += 1;
    home.goalsFor += homeGoals;
    home.goalsAgainst += awayGoals;
    away.goalsFor += awayGoals;
    away.goalsAgainst += homeGoals;
    if (homeGoals > awayGoals) {
      home.won += 1;
      home.points += 3;
      away.lost += 1;
    } else if (homeGoals < awayGoals) {
      away.won += 1;
      away.points += 3;
      home.lost += 1;
    } else {
      home.drawn += 1;
      away.drawn += 1;
      home.points += 1;
      away.points += 1;
    }
  }
  for (const row of table.values()) {
    row.goalDifference = row.goalsFor - row.goalsAgainst;
  }
  return [...table.values()].sort(
    (a, b) =>
      b.points - a.points ||
      b.goalDifference - a.goalDifference ||
      b.goalsFor - a.goalsFor ||
      a.team.localeCompare(b.team),
  );
}

function publicConfig({ bettingMs = DEFAULT_BETTING_MS, liveMs = DEFAULT_LIVE_MS } = {}) {
  return {
    bettingSeconds: Math.round(bettingMs / 1000),
    liveSeconds: Math.round(liveMs / 1000),
    roundSeconds: Math.round((bettingMs + liveMs) / 1000),
    minBetGNF: MIN_STAKE_GNF,
    maxBetGNF: MAX_STAKE_GNF,
    selections: [...SELECTIONS],
    teams: TEAMS.map((team) => ({ ...team })),
  };
}

/**
 * Moteur de la Ligue virtuelle : garde la journée courante et son calendrier.
 * La persistance et le règlement des paris sont délégués au store par le
 * runner, jamais au client.
 */
class VirtualLeagueEngine {
  constructor({
    now = () => Date.now(),
    bettingMs = envMs('VIRTUAL_BETTING_MS', DEFAULT_BETTING_MS),
    liveMs = envMs('VIRTUAL_LIVE_MS', DEFAULT_LIVE_MS),
    drawInt = (max) => crypto.randomInt(max),
  } = {}) {
    this.now = now;
    this.bettingMs = bettingMs;
    this.liveMs = liveMs;
    this.drawInt = drawInt;
    this.currentRound = null;
    this.nextNumber = 1;
  }

  get config() {
    return publicConfig({
      bettingMs: this.bettingMs,
      liveMs: this.liveMs,
    });
  }

  createRound(nowMs = this.now()) {
    const round = createRound({
      number: this.nextNumber,
      createdAtMs: nowMs,
      bettingMs: this.bettingMs,
      liveMs: this.liveMs,
      drawInt: this.drawInt,
    });
    this.nextNumber += 1;
    this.currentRound = round;
    return round;
  }

  adoptRound(round) {
    this.currentRound = round;
    if (Number.isInteger(round?.number) && round.number >= this.nextNumber) {
      this.nextNumber = round.number + 1;
    }
  }

  phaseAt(nowMs = this.now()) {
    if (!this.currentRound) return 'closed';
    if (this.currentRound.status === 'finished') return 'finished';
    return phaseAt(this.currentRound, nowMs);
  }

  serializeCurrent(nowMs = this.now()) {
    return serializeRound(this.currentRound, nowMs);
  }

  isBettingOpen(nowMs = this.now()) {
    return Boolean(
      this.currentRound &&
        this.currentRound.status !== 'finished' &&
        nowMs < toMs(this.currentRound.startsAt),
    );
  }
}

function createVirtualLeagueRunner({
  engine,
  store,
  intervalMs = 1000,
  logger = console,
}) {
  let timer = null;
  let busy = false;
  let disposed = false;
  let warned = false;

  function warn(error, context) {
    if (!warned) {
      warned = true;
      logger.error(`[virtual] ${context} :`, error);
    }
  }

  async function createAndPersist(nowMs) {
    const round = engine.createRound(nowMs);
    await store.createVirtualRound(round);
    return round;
  }

  async function boot() {
    const nowMs = engine.now();
    try {
      const latest = await store.latestVirtualRound();
      if (latest) {
        if (latest.status !== 'finished') {
          if (nowMs >= toMs(latest.endsAt)) {
            await store.settleVirtualRound({
              roundId: latest.id,
              settledAt: new Date(nowMs),
            });
            engine.nextNumber = Math.max(engine.nextNumber, latest.number + 1);
            await createAndPersist(nowMs);
          } else {
            engine.adoptRound(latest);
          }
          return;
        }
        engine.nextNumber = Math.max(engine.nextNumber, latest.number + 1);
      }
      await createAndPersist(nowMs);
    } catch (error) {
      warn(error, 'démarrage');
    }
  }

  async function tick() {
    if (busy || disposed) return;
    busy = true;
    try {
      const nowMs = engine.now();
      const round = engine.currentRound;
      if (!round) {
        await createAndPersist(nowMs);
        return;
      }
      if (nowMs >= toMs(round.endsAt)) {
        await store.settleVirtualRound({
          roundId: round.id,
          settledAt: new Date(nowMs),
        });
        // La journée n'est libérée qu'une fois le règlement persisté : en cas
        // d'erreur, le tick suivant réessaie sans perdre les paris en attente.
        engine.currentRound = null;
        await createAndPersist(nowMs);
      }
    } catch (error) {
      warn(error, 'tick');
    } finally {
      busy = false;
    }
  }

  function start() {
    if (timer || disposed) return;
    timer = setInterval(() => {
      tick().catch((error) => logger.error('[virtual] tick :', error));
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
  DEFAULT_BETTING_MS,
  DEFAULT_LIVE_MS,
  MIN_STAKE_GNF,
  MAX_STAKE_GNF,
  SELECTIONS,
  SELECTION_LABELS,
  TEAMS,
  pairingsForRound,
  oddsForMatch,
  simulateMatch,
  createRound,
  phaseAt,
  serializeRound,
  outcomeOf,
  computeStandings,
  publicConfig,
  VirtualLeagueEngine,
  createVirtualLeagueRunner,
};
