/// Noms de routes et arguments typés de WinnerLife.
///
/// Ce fichier ne dépend d'aucun écran : il peut être importé partout sans
/// créer de cycle entre les pages et le générateur de routes.
class AppRoutes {
  static const String demo = '/demo';
  static const String auth = '/auth';
  static const String legal = '/legal';
  static const String kyc = '/kyc';
  static const String home = '/home';
  static const String wallet = '/wallet';
  static const String settings = '/settings';
  static const String history = '/history';
  static const String leaderboard = '/leaderboard';
  static const String tournaments = '/tournaments';
  static const String tournament = '/tournament';
  static const String gameRoom = '/game-room';
  static const String onlineChess = '/games/chess-online';
  static const String roulette = '/games/roulette';
  static const String slots = '/games/slots';
  static const String aviator = '/games/aviator';
  static const String mines = '/games/mines';
  static const String plinko = '/games/plinko';
  static const String wheel = '/games/wheel';
  static const String penalty = '/games/penalty';
  static const String virtual = '/games/virtual';
  static const String loto = '/games/loto';
  static const String jackpot = '/games/jackpot';
  static const String football = '/games/football';
  static const String challenges = '/games/challenges';
  static const String pronostics = '/games/pronostics';
  static const String pronostic = '/games/pronostics/contest';
  static const String gdevelop = '/games/gdevelop';
}

/// Arguments du salon de parties.
class GameRoomArgs {
  const GameRoomArgs({
    required this.gameId,
    required this.gameTitle,
    this.gameType = 'chess',
  });

  final String gameId;
  final String gameTitle;

  /// Type arbitré par le serveur : `chess`.
  final String gameType;
}

/// Arguments d'une partie d'échecs en ligne.
class OnlineChessArgs {
  const OnlineChessArgs({this.gameId, this.perMoveMs});

  /// Code d'une partie à rejoindre ; `null` pour en créer une.
  final String? gameId;

  /// Temps par coup demandé à la création (le serveur reste maître du délai).
  final int? perMoveMs;
}

/// Arguments d'un jeu HTML5 / WebGL embarqué (GDevelop).
class EmbeddedGameArgs {
  const EmbeddedGameArgs({required this.title, required this.url});

  final String title;
  final String url;
}
