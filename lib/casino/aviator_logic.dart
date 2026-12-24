/// Règles d'affichage et de saisie d'Aviator, sans dépendance Flutter.
///
/// Le serveur reste seul juge du crash, des gains et des soldes. Ces fonctions
/// se contentent d'interpréter l'état reçu pour interpoler le multiplicateur,
/// valider la saisie du joueur et détecter les transitions à signaler.
library;

import 'dart:math' as math;

/// Bornes d'encaissement automatique, identiques à `backend/src/aviator.js`.
const int aviatorMinAutoCashoutCents = 101; // 1,01×
const int aviatorMaxAutoCashoutCents = 1000000; // 10 000×
const double aviatorDefaultGrowth = 0.12;
const double aviatorMaxMultiplier = 10000;
const int aviatorMaxPayoutGNF = 100000000;

/// Marge de sécurité avant le décollage : au-delà, un clic arriverait après
/// la fermeture des paris.
const int aviatorBettingMarginMs = 700;

Map<String, dynamic>? aviatorMap(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

String aviatorPhaseOf(Map<String, dynamic>? state) {
  final value = state?['phase'];
  return value is String ? value : 'waiting';
}

double _positiveNumber(dynamic value, double fallback) =>
    value is num && value.isFinite && value > 0 ? value.toDouble() : fallback;

/// Croissance exponentielle par seconde annoncée par le serveur.
double aviatorGrowthOf(Map<String, dynamic>? state) =>
    _positiveNumber(state?['growthPerSecond'], aviatorDefaultGrowth);

/// Décalage entre l'horloge serveur et celle de l'appareil.
int aviatorServerOffsetMs(Map<String, dynamic>? state, int localNowMs) {
  final serverTime = state?['serverTime'];
  return serverTime is num ? serverTime.toInt() - localNowMs : 0;
}

/// Multiplicateur interpolé à partir de l'heure serveur. Il ne peut jamais
/// dépasser le crash : dès que le serveur annonce la chute, c'est sa valeur
/// exacte qui s'affiche.
double aviatorLiveMultiplier(
  Map<String, dynamic>? state, {
  required int serverNowMs,
}) {
  final phase = aviatorPhaseOf(state);
  if (phase == 'crashed') {
    final crashed = state?['crashMultiplier'];
    return crashed is num && crashed.isFinite
        ? crashed.toDouble().clamp(1.0, aviatorMaxMultiplier)
        : 1;
  }
  if (phase != 'flying') return 1;
  final started = state?['flightStartedAt'];
  if (started is! num) {
    final fallback = state?['multiplier'];
    return fallback is num && fallback.isFinite
        ? fallback.toDouble().clamp(1.0, aviatorMaxMultiplier)
        : 1;
  }
  final elapsed = serverNowMs - started.toInt();
  if (elapsed <= 0) return 1;
  final value = math.exp(aviatorGrowthOf(state) * elapsed / 1000);
  if (!value.isFinite) return aviatorMaxMultiplier;
  return value.clamp(1.0, aviatorMaxMultiplier).toDouble();
}

/// Temps restant avant le décollage, en millisecondes.
int aviatorCountdownMs(
  Map<String, dynamic>? state, {
  required int serverNowMs,
}) {
  if (aviatorPhaseOf(state) != 'waiting') return 0;
  final ends = state?['waitingEndsAt'];
  if (ends is! num) return 0;
  return math.max(0, ends.toInt() - serverNowMs);
}

Map<String, dynamic>? aviatorMyBetOf(Map<String, dynamic>? state) =>
    aviatorMap(state?['myBet']);

bool aviatorBetPending(Map<String, dynamic>? state) =>
    aviatorMyBetOf(state)?['status'] == 'pending';

List<Map<String, dynamic>> aviatorBetsOf(Map<String, dynamic>? state) {
  final raw = state?['bets'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((entry) => Map<String, dynamic>.from(entry))
      .toList(growable: false);
}

List<Map<String, dynamic>> aviatorHistoryOf(Map<String, dynamic>? state) {
  final raw = state?['history'];
  if (raw is! List) return const [];
  return raw
      .whereType<Map>()
      .map((entry) => Map<String, dynamic>.from(entry))
      .toList(growable: false);
}

/// Statistiques lisibles calculées sur l'historique publié des manches
/// (le serveur l'envoie de la plus récente à la plus ancienne).
class AviatorHistoryStats {
  const AviatorHistoryStats({
    required this.count,
    required this.average,
    required this.median,
    required this.best,
    required this.lowShare,
    required this.highCount,
  });

  /// Nombre de manches exploitables (multiplicateur de crash valide).
  final int count;

  /// Multiplicateur moyen des manches.
  final double average;

  /// Multiplicateur médian.
  final double median;

  /// Plus haut multiplicateur observé.
  final double best;

  /// Part des manches crashées sous 2× (entre 0 et 1).
  final double lowShare;

  /// Nombre de manches à 10× ou plus.
  final int highCount;

  static const AviatorHistoryStats empty = AviatorHistoryStats(
    count: 0,
    average: 0,
    median: 0,
    best: 0,
    lowShare: 0,
    highCount: 0,
  );
}

/// Calcule les statistiques de l'historique ; les entrées sans
/// multiplicateur valide sont ignorées.
AviatorHistoryStats aviatorHistoryStats(List<Map<String, dynamic>> history) {
  final values = <double>[];
  for (final entry in history) {
    final raw = entry['crashMultiplier'];
    if (raw is num && raw.isFinite && raw >= 1) {
      values.add(raw.toDouble());
    }
  }
  if (values.isEmpty) return AviatorHistoryStats.empty;
  final sorted = [...values]..sort();
  final total = values.fold<double>(0, (sum, value) => sum + value);
  final middle = sorted.length ~/ 2;
  final median = sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
  final lowCount = values.where((value) => value < 2).length;
  final highCount = values.where((value) => value >= 10).length;
  return AviatorHistoryStats(
    count: values.length,
    average: total / values.length,
    median: median,
    best: sorted.last,
    lowShare: lowCount / values.length,
    highCount: highCount,
  );
}

/// `0.55` → `55 %`.
String aviatorPercentLabel(double share) {
  if (!share.isFinite) return '0 %';
  final percent = (share.clamp(0.0, 1.0) * 100).round();
  return '$percent %';
}

/// Bilan local des mises du joueur sur la session Aviator ouverte.
///
/// Ce n'est pas une comptabilité officielle (le portefeuille serveur fait
/// foi) : il résume simplement l'activité de l'écran depuis son ouverture.
class AviatorSessionStats {
  const AviatorSessionStats({
    this.bets = 0,
    this.wins = 0,
    this.losses = 0,
    this.stakedGNF = 0,
    this.payoutGNF = 0,
    this.bestMultiplier = 0,
  });

  final int bets;
  final int wins;
  final int losses;
  final int stakedGNF;
  final int payoutGNF;
  final double bestMultiplier;

  int get netGNF => payoutGNF - stakedGNF;
  int get resolved => wins + losses;
  bool get isEmpty => bets == 0;

  AviatorSessionStats recordBet(int stakeGNF) => AviatorSessionStats(
    bets: bets + 1,
    wins: wins,
    losses: losses,
    stakedGNF: stakedGNF + stakeGNF,
    payoutGNF: payoutGNF,
    bestMultiplier: bestMultiplier,
  );

  AviatorSessionStats recordWin({required int payoutGNF, double? multiplier}) {
    final safe = multiplier != null && multiplier.isFinite && multiplier > 1
        ? multiplier
        : null;
    return AviatorSessionStats(
      bets: bets,
      wins: wins + 1,
      losses: losses,
      stakedGNF: stakedGNF,
      payoutGNF: this.payoutGNF + payoutGNF,
      bestMultiplier: safe != null && safe > bestMultiplier
          ? safe
          : bestMultiplier,
    );
  }

  AviatorSessionStats recordLoss() => AviatorSessionStats(
    bets: bets,
    wins: wins,
    losses: losses + 1,
    stakedGNF: stakedGNF,
    payoutGNF: payoutGNF,
    bestMultiplier: bestMultiplier,
  );
}

/// Un pari est possible si la manche attend, que le joueur n'a pas déjà parié
/// et qu'il reste assez de temps avant le décollage.
bool aviatorBettingOpen(
  Map<String, dynamic>? state, {
  required int serverNowMs,
  int marginMs = aviatorBettingMarginMs,
}) {
  if (aviatorPhaseOf(state) != 'waiting') return false;
  if (aviatorMyBetOf(state) != null) return false;
  return aviatorCountdownMs(state, serverNowMs: serverNowMs) > marginMs;
}

/// Convertit une cible saisie (« 1,5 », « 2.25 », « 10 000 ») en centièmes de
/// multiplicateur. Retourne `null` hors de l'intervalle 1,01× – 10 000×.
int? parseAviatorAutoCashoutCents(String raw) {
  final normalized = raw
      .trim()
      .replaceAll('\u00A0', '')
      .replaceAll(' ', '')
      .replaceAll(',', '.');
  if (normalized.isEmpty) return null;
  final value = double.tryParse(normalized);
  if (value == null || !value.isFinite) return null;
  final cents = (value * 100).round();
  if (cents < aviatorMinAutoCashoutCents ||
      cents > aviatorMaxAutoCashoutCents) {
    return null;
  }
  return cents;
}

/// Texte à placer dans le champ de cible pour des centièmes donnés.
String formatAviatorAutoInput(int cents) =>
    (cents / 100).toStringAsFixed(2).replaceAll('.', ',');

double aviatorAutoTarget(int cents) => cents / 100;

/// Gain potentiel affiché pendant le vol, plafonné comme côté serveur.
int aviatorPotentialPayout({
  required int stakeGNF,
  required double multiplier,
}) {
  if (stakeGNF <= 0 || multiplier <= 1) return 0;
  final payout = (stakeGNF * multiplier).round();
  if (payout < 0) return 0;
  return math.min(payout, aviatorMaxPayoutGNF);
}

String aviatorFormatMultiplier(double value) {
  final safe = value.isFinite ? value : 1.0;
  final text = safe >= 100 ? safe.toStringAsFixed(1) : safe.toStringAsFixed(2);
  return '${text.replaceAll('.', ',')}×';
}

String aviatorBetStatusLabel(String? status) {
  return switch (status) {
    'pending' => 'En vol',
    'settling' => 'Encaissement…',
    'won' => 'Encaissé',
    'lost' => 'Perdu',
    'refunded' => 'Remboursé',
    _ => '—',
  };
}

/// Transitions détectées entre deux états, pour les retours haptiques et les
/// cartes de résultat.
class AviatorTransition {
  const AviatorTransition({
    this.newRound = false,
    this.flightStarted = false,
    this.crashed = false,
    this.betWon = false,
    this.betLost = false,
  });

  final bool newRound;
  final bool flightStarted;
  final bool crashed;
  final bool betWon;
  final bool betLost;

  bool get hasAny => newRound || flightStarted || crashed || betWon || betLost;
}

AviatorTransition aviatorTransition(
  Map<String, dynamic>? previous,
  Map<String, dynamic>? next,
) {
  if (previous == null || next == null) return const AviatorTransition();
  final sameRound = previous['roundId'] == next['roundId'];
  final previousPhase = aviatorPhaseOf(previous);
  final nextPhase = aviatorPhaseOf(next);
  final previousBet = aviatorMyBetOf(previous)?['status'];
  final nextBet = aviatorMyBetOf(next)?['status'];
  return AviatorTransition(
    newRound: !sameRound,
    flightStarted:
        sameRound && previousPhase == 'waiting' && nextPhase == 'flying',
    crashed: sameRound && previousPhase != 'crashed' && nextPhase == 'crashed',
    betWon: sameRound && previousBet != 'won' && nextBet == 'won',
    betLost: sameRound && previousBet != 'lost' && nextBet == 'lost',
  );
}
