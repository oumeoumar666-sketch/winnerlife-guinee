import 'package:shared_preferences/shared_preferences.dart';

/// Session locale conservée entre deux lancements de l'application.
///
/// Le jeton reste la seule preuve d'identité côté serveur : il est donc
/// stocké tel quel, sans jamais reconstruire un identifiant côté client.
class SessionData {
  const SessionData({
    required this.token,
    required this.userId,
    this.displayName = '',
    this.phone = '',
    this.email = '',
  });

  final String token;
  final String userId;
  final String displayName;
  final String phone;
  final String email;
}

/// Petit wrapper autour de `SharedPreferences`.
///
/// Toutes les erreurs sont absorbées : une préférence locale indisponible ne
/// doit jamais empêcher l'application de démarrer. Dans ce cas la session est
/// simplement perdue au prochain lancement, comme avant.
class SessionService {
  static const String _tokenKey = 'winnerlife.session.token';
  static const String _userIdKey = 'winnerlife.session.userId';
  static const String _displayNameKey = 'winnerlife.session.displayName';
  static const String _phoneKey = 'winnerlife.session.phone';
  static const String _emailKey = 'winnerlife.session.email';

  static Future<SessionData?> restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_tokenKey);
      final userId = prefs.getString(_userIdKey);
      if (token == null || token.isEmpty || userId == null || userId.isEmpty) {
        return null;
      }
      return SessionData(
        token: token,
        userId: userId,
        displayName: prefs.getString(_displayNameKey) ?? '',
        phone: prefs.getString(_phoneKey) ?? '',
        email: prefs.getString(_emailKey) ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(SessionData data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tokenKey, data.token);
      await prefs.setString(_userIdKey, data.userId);
      await prefs.setString(_displayNameKey, data.displayName);
      await prefs.setString(_phoneKey, data.phone);
      await prefs.setString(_emailKey, data.email);
    } catch (_) {
      // La session reste valide en mémoire pour cette exécution.
    }
  }

  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_tokenKey);
      await prefs.remove(_userIdKey);
      await prefs.remove(_displayNameKey);
      await prefs.remove(_phoneKey);
      await prefs.remove(_emailKey);
    } catch (_) {
      // Rien à faire : la session mémoire est déjà effacée par ApiService.
    }
  }
}
