/// Chronomètre de partie : un temps fixe par coup.
///
/// Ce choix est volontaire pour un jeu mobile : un temps par coup est simple
/// à comprendre, il résiste aux déconnexions (on ne perd pas 8 minutes de
/// réflexion parce que le réseau a coupé) et il suffit à empêcher un joueur
/// de bloquer un tournoi.
///
/// La classe est du Dart pur : elle ne connaît ni Flutter ni `Timer`. C'est
/// l'interface qui fait avancer le temps, ce qui rend les tests déterministes
/// et permettra plus tard au serveur d'imposer sa propre horloge.
library;

class GameClock {
  GameClock({this.perMove = const Duration(seconds: 60)})
    : _remaining = perMove;

  /// Temps accordé pour chaque coup.
  final Duration perMove;

  Duration _remaining;
  bool _running = false;

  /// Temps restant pour le joueur au trait.
  Duration get remaining => _remaining;

  /// Vrai quand le temps est épuisé.
  bool get isExpired => _remaining <= Duration.zero;

  /// Vrai si l'horloge tourne.
  bool get isRunning => _running;

  /// Part du temps restant (1.0 au début du coup, 0.0 à l'expiration).
  double get fraction {
    if (perMove.inMicroseconds <= 0) return 0;
    final value = _remaining.inMicroseconds / perMove.inMicroseconds;
    return value.clamp(0.0, 1.0);
  }

  /// Démarre le coup d'un joueur : le temps est remis à plein.
  void startTurn() {
    _remaining = perMove;
    _running = true;
  }

  /// Arrête l'horloge (fin de partie, mise en pause).
  void stop() => _running = false;

  /// Fait avancer le temps. Renvoie true si le temps est désormais écoulé.
  bool advance(Duration delta) {
    if (!_running || isExpired) return isExpired;
    _remaining -= delta;
    if (_remaining <= Duration.zero) {
      _remaining = Duration.zero;
      _running = false;
    }
    return isExpired;
  }

  /// Impose un temps restant (synchronisation avec le serveur).
  void setRemaining(Duration value) {
    _remaining = value.isNegative ? Duration.zero : value;
    if (_remaining <= Duration.zero) {
      _running = false;
    }
  }

  /// Affichage mm:ss.
  String get label => format(_remaining);

  /// Formate une durée en mm:ss.
  static String format(Duration value) {
    final seconds = value.isNegative ? 0 : value.inSeconds;
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return '$minutes:${rest.toString().padLeft(2, '0')}';
  }

  /// Vrai sous les dix dernières secondes (affichage d'alerte).
  bool get isLowTime => !isExpired && _remaining <= const Duration(seconds: 10);
}
