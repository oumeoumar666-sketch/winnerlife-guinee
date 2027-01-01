/// Réglages publics de l'application, pilotés depuis Gestion WinnerLife.
///
/// Le serveur reste l'autorité : ces valeurs servent à informer le joueur
/// (maintenance, annonce) et à masquer les jeux désactivés sur l'accueil.
class PublicAppConfig {
  const PublicAppConfig({
    this.maintenanceEnabled = false,
    this.maintenanceMessage = '',
    this.announcement = '',
    this.games = const <String, bool>{},
    this.communityEnabled = true,
    this.recentWinnersEnabled = true,
  });

  static const String defaultMaintenanceMessage =
      'L’application est momentanément en maintenance. '
      'Revenez dans quelques instants.';

  /// Clés de jeux reconnues par le serveur.
  static const List<String> gameKeys = [
    'chess',
    'roulette',
    'slots',
    'aviator',
    'mines',
    'plinko',
    'wheel',
    'penalty',
    'virtual',
    'loto',
    'jackpot',
    'football',
    'tournaments',
    'challenges',
    'pronostics',
  ];

  final bool maintenanceEnabled;
  final String maintenanceMessage;
  final String announcement;

  /// Jeu activé ou non ; une clé absente est considérée active par défaut.
  final Map<String, bool> games;

  /// Preuve sociale globale (compteurs communauté) affichée ou non.
  final bool communityEnabled;

  /// Fil des derniers gains affiché ou non (indépendant des compteurs).
  final bool recentWinnersEnabled;

  bool isGameEnabled(String key) => games[key] ?? true;

  bool get allGamesDisabled => gameKeys.every((key) => !isGameEnabled(key));

  bool get hasAnnouncement => announcement.trim().isNotEmpty;

  String get displayMaintenanceMessage {
    final text = maintenanceMessage.trim();
    return text.isEmpty ? defaultMaintenanceMessage : text;
  }

  /// Construit la configuration depuis la réponse de `GET /settings/public`.
  ///
  /// Toute réponse invalide ou en erreur retombe sur les valeurs par défaut
  /// (service actif, aucun jeu masqué) : l'affichage ne bloque jamais le joueur
  /// à tort, le serveur refusant de toute façon les requêtes interdites.
  factory PublicAppConfig.fromResponse(Map<String, dynamic> response) {
    if (response['success'] != true) return const PublicAppConfig();
    final rawGames = response['games'];
    final games = <String, bool>{};
    if (rawGames is Map) {
      for (final key in gameKeys) {
        final value = rawGames[key];
        if (value is bool) {
          games[key] = value;
        } else if (value != null) {
          final text = value.toString().toLowerCase();
          games[key] = text == 'true' || text == '1';
        }
      }
    }
    return PublicAppConfig(
      maintenanceEnabled: response['maintenanceEnabled'] == true,
      maintenanceMessage: '${response['maintenanceMessage'] ?? ''}'.trim(),
      announcement: '${response['announcement'] ?? ''}'.trim(),
      games: Map<String, bool>.unmodifiable(games),
      communityEnabled: _readFlag(response['communityEnabled']),
      recentWinnersEnabled: _readFlag(response['recentWinnersEnabled']),
    );
  }

  /// Un réglage absent ou invalide reste actif : le serveur coupe de toute
  /// façon les données correspondantes dans `/stats/public`.
  static bool _readFlag(Object? value) {
    if (value is bool) return value;
    if (value == null) return true;
    final text = value.toString().trim().toLowerCase();
    if (text == 'false' || text == '0') return false;
    return true;
  }
}
