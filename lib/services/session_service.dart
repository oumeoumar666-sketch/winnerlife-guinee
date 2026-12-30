import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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

  Map<String, dynamic> toMap() => {
    'token': token,
    'userId': userId,
    'displayName': displayName,
    'phone': phone,
    'email': email,
  };

  static SessionData? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final token = raw['token'];
    final userId = raw['userId'];
    if (token is! String || token.isEmpty) return null;
    if (userId is! String || userId.isEmpty) return null;
    String text(Object? value) => value is String ? value : '';
    return SessionData(
      token: token,
      userId: userId,
      displayName: text(raw['displayName']),
      phone: text(raw['phone']),
      email: text(raw['email']),
    );
  }
}

/// Stockage sécurisé de la session (jeton + informations du joueur).
///
/// Le jeton et les données personnelles sont conservés dans le magasin
/// chiffré de la plateforme (`flutter_secure_storage` : KeyStore/stockage
/// chiffré sur Android, Keychain sur iOS, stockage chiffré du navigateur sur
/// le web), jamais en clair dans les préférences partagées. Les sessions
/// enregistrées par les anciennes versions dans `SharedPreferences` sont
/// migrées puis effacées au premier lancement.
///
/// Toutes les erreurs sont absorbées : un stockage indisponible ne doit
/// jamais empêcher l'application de démarrer. Dans ce cas la session reste
/// valide en mémoire pour l'exécution en cours, puis est perdue au prochain
/// lancement, comme avant.
class SessionService {
  static const String _secureKey = 'winnerlife.session.v2';

  // Anciennes clés en clair (versions précédentes) : lues une seule fois
  // pour migrer vers le stockage sécurisé, puis supprimées.
  static const String _legacyTokenKey = 'winnerlife.session.token';
  static const String _legacyUserIdKey = 'winnerlife.session.userId';
  static const String _legacyDisplayNameKey = 'winnerlife.session.displayName';
  static const String _legacyPhoneKey = 'winnerlife.session.phone';
  static const String _legacyEmailKey = 'winnerlife.session.email';

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  /// Un magasin chiffré bloqué (KeyStore corrompu, plugin indisponible en
  /// test) ne doit jamais bloquer la connexion : au-delà de ce délai on
  /// poursuit sans persistance, la session restant valide en mémoire.
  static const Duration _storageTimeout = Duration(seconds: 5);

  static Future<SessionData?> restore() async {
    try {
      final raw = await _storage.read(key: _secureKey).timeout(_storageTimeout);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        final session = SessionData.fromMap(decoded);
        if (session != null) return session;
      }
    } catch (_) {
      // Magasin sécurisé indisponible : on tente la migration ci-dessous.
    }
    return _migrateLegacy();
  }

  /// Récupère une session enregistrée en clair par une version antérieure et
  /// la déplace vers le stockage sécurisé. Les anciennes clés ne sont
  /// supprimées qu'une fois l'écriture chiffrée réussie.
  static Future<SessionData?> _migrateLegacy() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_legacyTokenKey);
      final userId = prefs.getString(_legacyUserIdKey);
      if (token == null || token.isEmpty || userId == null || userId.isEmpty) {
        return null;
      }
      final data = SessionData(
        token: token,
        userId: userId,
        displayName: prefs.getString(_legacyDisplayNameKey) ?? '',
        phone: prefs.getString(_legacyPhoneKey) ?? '',
        email: prefs.getString(_legacyEmailKey) ?? '',
      );
      try {
        await _storage
            .write(key: _secureKey, value: jsonEncode(data.toMap()))
            .timeout(_storageTimeout);
        await _removeLegacy(prefs);
      } catch (_) {
        // Le stockage sécurisé n'est pas disponible : on garde l'ancienne
        // copie pour ne pas déconnecter le joueur, sans en créer de nouvelle.
      }
      return data;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(SessionData data) async {
    try {
      await _storage
          .write(key: _secureKey, value: jsonEncode(data.toMap()))
          .timeout(_storageTimeout);
      // Une session chiffrée existe désormais : on efface toute ancienne
      // copie en clair qui aurait survécu à une migration incomplète.
      try {
        final prefs = await SharedPreferences.getInstance();
        await _removeLegacy(prefs);
      } catch (_) {
        // Les préférences sont facultatives ici.
      }
    } catch (_) {
      // La session reste valide en mémoire pour cette exécution.
    }
  }

  static Future<void> clear() async {
    try {
      await _storage.delete(key: _secureKey).timeout(_storageTimeout);
    } catch (_) {
      // Rien à faire de plus côté chiffré.
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await _removeLegacy(prefs);
    } catch (_) {
      // Rien à faire : la session mémoire est déjà effacée par ApiService.
    }
  }

  static Future<void> _removeLegacy(SharedPreferences prefs) async {
    await prefs.remove(_legacyTokenKey);
    await prefs.remove(_legacyUserIdKey);
    await prefs.remove(_legacyDisplayNameKey);
    await prefs.remove(_legacyPhoneKey);
    await prefs.remove(_legacyEmailKey);
  }
}
