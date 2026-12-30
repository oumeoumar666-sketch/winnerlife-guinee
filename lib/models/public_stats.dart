/// Statistiques publiques réelles renvoyées par `GET /api/stats/public`.
///
/// Elles servent uniquement de preuve sociale : chiffres agrégés côté serveur
/// et derniers gains abrégés (prénom + initiale, jamais de contact). Aucune
/// valeur n'est inventée côté application : si l'API ne répond pas ou si la
/// communauté est vide, [PublicStats.fromResponse] renvoie `null`.
class PublicWinner {
  const PublicWinner({
    required this.name,
    required this.label,
    required this.category,
    required this.amountGNF,
    this.at,
  });

  /// Nom public abrégé (« Amina D. ») ou pseudo généré (« Joueur 1234 »).
  final String name;

  /// Libellé du pari ou du jeu (« Victoire A », « Roulette »…).
  final String label;

  /// `football`, `casino` ou `tournament`.
  final String category;

  /// Gain brut crédité par le serveur, en GNF.
  final int amountGNF;

  /// Date du gain (UTC côté serveur).
  final DateTime? at;

  static PublicWinner? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final name = '${raw['name'] ?? ''}'.trim();
    final label = '${raw['label'] ?? ''}'.trim();
    final category = '${raw['category'] ?? ''}'.trim();
    final amount = _readInt(raw['amountGNF']);
    if (name.isEmpty || amount <= 0) return null;
    final rawAt = raw['at'];
    final at = rawAt is String ? DateTime.tryParse(rawAt) : null;
    return PublicWinner(
      name: name,
      label: label.isEmpty ? 'Gain WinnerLife' : label,
      category: category.isEmpty ? 'football' : category,
      amountGNF: amount,
      at: at,
    );
  }
}

class PublicStats {
  const PublicStats({
    required this.playersCount,
    required this.betsCount,
    required this.totalWonGNF,
    required this.activeTournaments,
    required this.recentWinners,
  });

  final int playersCount;
  final int betsCount;
  final int totalWonGNF;
  final int activeTournaments;
  final List<PublicWinner> recentWinners;

  bool get hasCommunity => playersCount > 0;

  /// Vrai dès qu'un indicateur d'activité réelle existe (hors simples inscrits).
  bool get hasActivity =>
      hasCommunity &&
      (betsCount > 0 || totalWonGNF > 0 || recentWinners.isNotEmpty);

  /// Construit les statistiques depuis la réponse JSON du serveur.
  ///
  /// Renvoie `null` si la réponse n'est pas un succès : les écrans savent ainsi
  /// qu'ils ne doivent rien afficher plutôt que d'inventer des chiffres.
  static PublicStats? fromResponse(Map<String, dynamic> response) {
    if (response['success'] != true) return null;
    final rawWinners = response['recentWinners'];
    final winners = rawWinners is List
        ? rawWinners
              .map(PublicWinner.tryParse)
              .whereType<PublicWinner>()
              .take(8)
              .toList(growable: false)
        : const <PublicWinner>[];
    return PublicStats(
      playersCount: _readInt(response['playersCount']),
      betsCount: _readInt(response['betsCount']),
      totalWonGNF: _readInt(response['totalWonGNF']),
      activeTournaments: _readInt(response['activeTournaments']),
      recentWinners: winners,
    );
  }
}

int _readInt(Object? value) {
  if (value is num) return value.toInt();
  return int.tryParse('$value') ?? 0;
}
