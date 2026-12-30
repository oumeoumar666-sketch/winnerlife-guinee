import 'package:shared_preferences/shared_preferences.dart';

/// Adresse du serveur WinnerLife, modifiable depuis l'application.
///
/// L'adresse compilée (`--dart-define`) reste la valeur par défaut. Un joueur
/// qui change de réseau Wi-Fi peut la remplacer sans recompiler l'APK : le
/// réglage est conservé sur l'appareil. L'API et Socket.IO partagent toujours
/// le même hôte.
class ServerSettings {
  ServerSettings._();

  /// Adresse compilée par défaut de l'API HTTP.
  static const String defaultApiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://winnerlife-guin-e-2.onrender.com/api',
  );

  /// Adresse compilée par défaut de Socket.IO.
  static const String defaultSocketUrl = String.fromEnvironment(
    'SOCKET_URL',
    defaultValue: 'https://winnerlife-guin-e-2.onrender.com',
  );

  static const String _apiKey = 'winnerlife.server.apiBaseUrl';
  static const String _socketKey = 'winnerlife.server.socketUrl';

  static String? _apiBaseUrl;
  static String? _socketUrl;

  static String get apiBaseUrl => _apiBaseUrl ?? defaultApiBaseUrl;

  static String get socketUrl => _socketUrl ?? defaultSocketUrl;

  /// `true` si le joueur a saisi une adresse différente de celle du build.
  static bool get isCustom => _apiBaseUrl != null;

  static void restoreForTest() {
    _apiBaseUrl = null;
    _socketUrl = null;
  }

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final api = prefs.getString(_apiKey);
      final socket = prefs.getString(_socketKey);
      if (api != null && api.trim().isNotEmpty) {
        // Revalide l'adresse enregistrée : une ancienne version a pu accepter
        // du HTTP en clair vers un serveur public.
        final parsed = parse(api);
        if (parsed != null) {
          _apiBaseUrl = parsed.api;
          _socketUrl = parsed.socket;
        } else {
          await prefs.remove(_apiKey);
          await prefs.remove(_socketKey);
        }
      } else if (socket != null && socket.trim().isNotEmpty) {
        final parsed = parse(socket);
        if (parsed != null) {
          _apiBaseUrl = parsed.api;
          _socketUrl = parsed.socket;
        }
      }
    } catch (_) {
      // Un réglage local illisible ne doit pas empêcher le démarrage.
    }
  }

  /// Une adresse HTTP en clair n'est acceptée que vers la boucle locale, le
  /// réseau local ou un nom d'hôte local (serveur de test sur Wi-Fi). Vers
  /// Internet, HTTPS est obligatoire pour qu'un jeton ne circule jamais en
  /// clair et qu'un réglage modifié ne puisse pas détourner le trafic.
  static bool _allowsCleartext(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' ||
        lower == '127.0.0.1' ||
        lower == '::1' ||
        lower == '[::1]') {
      return true;
    }
    if (lower.endsWith('.local') || lower.endsWith('.localhost')) return true;
    // Nom d'hôte simple (sans point) : ordinateur du réseau local.
    if (!lower.contains('.') && !lower.contains(':')) return true;
    final parts = lower.split('.');
    if (parts.length == 4) {
      final octets = parts.map(int.tryParse).toList();
      if (octets.every((octet) => octet != null && octet >= 0 && octet <= 255)) {
        final a = octets[0]!;
        final b = octets[1]!;
        if (a == 10 || a == 127) return true;
        if (a == 192 && b == 168) return true;
        if (a == 172 && b >= 16 && b <= 31) return true;
        if (a == 169 && b == 254) return true;
      }
      // IPv4 encodée en entier par certains URIs (curl) : refuse le cas
      // exotique, seuls les formats pointés ci-dessus sont reconnus.
      return false;
    }
    return false;
  }

  /// Normalise une adresse saisie.
  ///
  /// Accepte `10.0.0.5:3000`, `http://10.0.0.5:3000` ou une URL complète.
  /// Le chemin est ignoré : l'API est toujours servie sous `/api` et
  /// Socket.IO sur la racine du même hôte. Une adresse HTTP publique (hors
  /// boucle locale et réseau local) est refusée : HTTPS est exigé.
  static ({String api, String socket})? parse(String input) {
    var raw = input.trim();
    if (raw.isEmpty) return null;
    if (!raw.contains('://')) raw = 'http://$raw';
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.userInfo.isNotEmpty) return null;
    if (uri.scheme == 'http' && !_allowsCleartext(uri.host)) return null;
    final origin = '${uri.scheme}://${uri.authority}';
    return (api: '$origin/api', socket: origin);
  }

  /// Enregistre une adresse. Lève [FormatException] si elle est invalide.
  static Future<void> save(String input) async {
    final parsed = parse(input);
    if (parsed == null) {
      throw const FormatException('Adresse serveur invalide');
    }
    _apiBaseUrl = parsed.api;
    _socketUrl = parsed.socket;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_apiKey, parsed.api);
      await prefs.setString(_socketKey, parsed.socket);
    } catch (_) {
      // L'adresse reste active pour cette exécution.
    }
  }

  /// Revient à l'adresse compilée dans l'APK.
  static Future<void> reset() async {
    _apiBaseUrl = null;
    _socketUrl = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_apiKey);
      await prefs.remove(_socketKey);
    } catch (_) {
      // Rien d'autre à faire : la valeur mémoire est déjà réinitialisée.
    }
  }

  /// Oublie les valeurs mémoire sans toucher aux préférences.
  ///
  /// Réservé aux tests qui simulent un redémarrage de l'application.
  static void forgetForTest() {
    _apiBaseUrl = null;
    _socketUrl = null;
  }
}
