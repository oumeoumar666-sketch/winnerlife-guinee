import 'package:shared_preferences/shared_preferences.dart';

import 'football_logic.dart';

/// Suivi local des résultats de paris football déjà consultés.
///
/// Le serveur reste la seule autorité sur les statuts et les gains. Ce fichier
/// mémorise seulement, par joueur et sur l'appareil, les identifiants des paris
/// déjà vus pour signaler les nouveaux résultats (gagné, perdu, remboursé)
/// dans l'onglet « Mes paris ».

const Set<String> _footballResultStatuses = {'won', 'lost', 'refunded'};

/// Un pari est un résultat définitif dès qu'il n'est plus en attente.
bool isFootballResultStatus(String status) =>
    _footballResultStatuses.contains(status);

/// Paris réglés ou remboursés que le joueur n'a pas encore consultés.
List<FootballBet> footballNewResults(
  Iterable<FootballBet> bets,
  Set<String> seenIds,
) {
  return bets
      .where(
        (bet) =>
            isFootballResultStatus(bet.status) && !seenIds.contains(bet.id),
      )
      .toList(growable: false);
}

/// Identifiants de tous les paris déjà réglés dans une liste.
Set<String> footballResultIds(Iterable<FootballBet> bets) {
  return bets
      .where((bet) => isFootballResultStatus(bet.status))
      .map((bet) => bet.id)
      .toSet();
}

/// Stockage des identifiants vus, borné pour ne pas croître indéfiniment.
class FootballResultsStore {
  const FootballResultsStore._();

  static const String _prefix = 'winnerlife.football.seenResults.';
  static const int maxRemembered = 100;

  static String _key(String userId) => '$_prefix$userId';

  /// Identifiants déjà consultés par ce joueur (vide si stockage indisponible).
  static Future<Set<String>> load(String? userId) async {
    if (userId == null || userId.isEmpty) return <String>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_key(userId)) ?? const <String>[]).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  /// Ajoute des identifiants vus et renvoie l'ensemble retenu (les plus
  /// récents sont conservés en cas de dépassement de [maxRemembered]).
  static Future<Set<String>> markSeen(
    String? userId,
    Iterable<String> ids,
  ) async {
    final incoming = ids.where((id) => id.isNotEmpty).toSet();
    if (userId == null || userId.isEmpty) return incoming;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = prefs.getStringList(_key(userId)) ?? const <String>[];
      final merged = <String>[...existing];
      for (final id in incoming) {
        if (!merged.contains(id)) merged.add(id);
      }
      final trimmed = merged.length > maxRemembered
          ? merged.sublist(merged.length - maxRemembered)
          : merged;
      await prefs.setStringList(_key(userId), trimmed);
      return trimmed.toSet();
    } catch (_) {
      return incoming;
    }
  }
}
