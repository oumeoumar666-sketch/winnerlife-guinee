import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Configuration publique Firebase renvoyée par `/auth/config`.
///
/// La clé Web Firebase n'est pas un secret : elle identifie le projet dans
/// l'application. Aucune clé de service ni aucun secret OAuth ne doit être
/// embarqué dans l'APK.
class FirebasePublicConfig {
  const FirebasePublicConfig({
    required this.projectId,
    required this.apiKey,
    this.authDomain,
  });

  final String projectId;
  final String apiKey;
  final String? authDomain;

  /// Lit le bloc `firebase` de la configuration de connexion.
  ///
  /// Renvoie `null` tant que le backend n'a pas de projet Firebase : dans ce
  /// cas l'application continue d'utiliser le code OTP par e-mail.
  static FirebasePublicConfig? tryFromAuthConfig(Map<String, dynamic> config) {
    if (config['firebaseLoginEnabled'] != true) return null;
    return fromAuthConfig(config);
  }

  static FirebasePublicConfig fromAuthConfig(Map<String, dynamic> config) {
    final raw = config['firebase'];
    if (raw is! Map) {
      throw const FormatException('Configuration Firebase absente');
    }
    final projectId = _requiredString(raw['projectId'], 'projectId');
    final apiKey = _requiredString(raw['apiKey'], 'apiKey');
    final authDomain = _optionalString(raw['authDomain']);
    return FirebasePublicConfig(
      projectId: projectId,
      apiKey: apiKey,
      authDomain: authDomain,
    );
  }

  static String _requiredString(Object? value, String field) {
    final text = value is String ? value.trim() : '';
    if (text.isEmpty) {
      throw FormatException('Configuration Firebase incomplète : $field');
    }
    return text;
  }

  static String? _optionalString(Object? value) {
    final text = value is String ? value.trim() : '';
    return text.isEmpty ? null : text;
  }
}

/// Erreur Firebase traduisible par l'écran de connexion.
class FirebaseAuthException implements Exception {
  const FirebaseAuthException(this.code, this.message);

  /// Code stable (`EMAIL_EXISTS`, `INVALID_LOGIN_CREDENTIALS`…) pour choisir
  /// le message ou le champ à mettre en évidence.
  final String code;
  final String message;

  @override
  String toString() => message;
}

/// Réponse d'une connexion ou d'une inscription Firebase.
class FirebaseAuthResult {
  const FirebaseAuthResult({
    required this.idToken,
    required this.refreshToken,
    required this.localId,
    required this.email,
    required this.emailVerified,
    required this.displayName,
    required this.expiresInSeconds,
  });

  /// Jeton à envoyer au backend WinnerLife (`POST /auth/firebase`).
  final String idToken;

  /// Conservé pour renouveler le jeton sans redemander le mot de passe.
  final String refreshToken;
  final String localId;
  final String email;
  final bool emailVerified;
  final String displayName;
  final int expiresInSeconds;

  factory FirebaseAuthResult.fromJson(Map<String, dynamic> body) {
    final idToken = _string(body['idToken']);
    final refreshToken = _string(body['refreshToken']);
    final localId = _string(body['localId']);
    final email = _string(body['email']);
    if (idToken.isEmpty || localId.isEmpty || email.isEmpty) {
      throw const FirebaseAuthException(
        'invalid_response',
        'Réponse Firebase incomplète. Réessayez.',
      );
    }
    return FirebaseAuthResult(
      idToken: idToken,
      refreshToken: refreshToken,
      localId: localId,
      email: email,
      // `accounts:signInWithPassword` ne renvoie pas `emailVerified` : la
      // revendication du jeton est la source fiable. Le backend la vérifie de
      // toute façon avant d'ouvrir la session.
      emailVerified:
          _emailVerifiedFromIdToken(idToken) ?? body['emailVerified'] == true,
      displayName: _string(body['displayName']),
      expiresInSeconds: int.tryParse(_string(body['expiresIn'])) ?? 3600,
    );
  }

  static bool? _emailVerifiedFromIdToken(String idToken) {
    final parts = idToken.split('.');
    if (parts.length != 3) return null;
    try {
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic> &&
          decoded['email_verified'] is bool) {
        return decoded['email_verified'] as bool;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  static String _string(Object? value) => value is String ? value.trim() : '';
}

/// Client Firebase Authentication (e-mail + mot de passe) sans SDK natif.
///
/// Il parle aux API REST officielles de Firebase Identity Toolkit. Le backend
/// reste seul juge : il vérifie le jeton d'identité avant d'ouvrir une session
/// et de toucher au portefeuille. Cette classe ne stocke aucun mot de passe.
///
/// Tant que Firebase n'est pas configuré, l'écran de connexion utilise l'OTP ;
/// dès que `/auth/config` annonce un projet, il bascule sur ce client.
class FirebaseAuthClient {
  FirebaseAuthClient({
    required this.config,
    http.Client? httpClient,
    Uri? identityToolkitBaseUrl,
    Uri? secureTokenBaseUrl,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client(),
       _identityBase =
           identityToolkitBaseUrl ??
           Uri.parse('https://identitytoolkit.googleapis.com/v1'),
       _secureTokenBase =
           secureTokenBaseUrl ??
           Uri.parse('https://securetoken.googleapis.com/v1');

  final FirebasePublicConfig config;
  final Duration timeout;
  final http.Client _http;
  final Uri _identityBase;
  final Uri _secureTokenBase;

  void close() => _http.close();

  /// Connexion d'un compte Firebase existant.
  Future<FirebaseAuthResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final body = await _post(
      'accounts:signInWithPassword',
      {'email': email.trim(), 'password': password, 'returnSecureToken': true},
      base: _identityBase,
      withKey: true,
    );
    return FirebaseAuthResult.fromJson(body);
  }

  /// Création d'un compte. Firebase envoie ensuite un e-mail de vérification :
  /// le backend refuse une adresse non vérifiée.
  ///
  /// Le nom affiché est dérivé de l'adresse par le backend ; pour le
  /// personnaliser, appeler [updateDisplayName] après l'inscription.
  Future<FirebaseAuthResult> signUpWithPassword({
    required String email,
    required String password,
  }) async {
    final body = await _post(
      'accounts:signUp',
      {'email': email.trim(), 'password': password, 'returnSecureToken': true},
      base: _identityBase,
      withKey: true,
    );
    return FirebaseAuthResult.fromJson(body);
  }

  /// Met à jour le nom affiché dans Firebase après l'inscription.
  Future<void> updateDisplayName({
    required String idToken,
    required String displayName,
  }) async {
    final name = displayName.trim();
    if (name.isEmpty) return;
    await _post(
      'accounts:update',
      {'idToken': idToken, 'displayName': name, 'returnSecureToken': true},
      base: _identityBase,
      withKey: true,
    );
  }

  /// Envoie (ou renvoie) l'e-mail de vérification Firebase.
  Future<void> sendEmailVerification(String idToken) async {
    await _post(
      'accounts:sendOobCode',
      {'requestType': 'VERIFY_EMAIL', 'idToken': idToken},
      base: _identityBase,
      withKey: true,
    );
  }

  /// Envoie le lien « mot de passe oublié » géré par Firebase.
  Future<void> sendPasswordResetEmail(String email) async {
    await _post(
      'accounts:sendOobCode',
      {'requestType': 'PASSWORD_RESET', 'email': email.trim()},
      base: _identityBase,
      withKey: true,
    );
  }

  /// Renouvelle un jeton d'identité expiré sans redemander le mot de passe.
  Future<({String idToken, String refreshToken, int expiresInSeconds})> refresh(
    String refreshToken,
  ) async {
    final body = await _post(
      'token',
      {'grant_type': 'refresh_token', 'refresh_token': refreshToken},
      base: _secureTokenBase,
      withKey: true,
    );
    final idToken = FirebaseAuthResult._string(body['id_token']);
    final token = FirebaseAuthResult._string(body['refresh_token']);
    if (idToken.isEmpty || token.isEmpty) {
      throw const FirebaseAuthException(
        'invalid_response',
        'Impossible de renouveler la session Firebase.',
      );
    }
    return (
      idToken: idToken,
      refreshToken: token,
      expiresInSeconds:
          int.tryParse(FirebaseAuthResult._string(body['expires_in'])) ?? 3600,
    );
  }

  Future<Map<String, dynamic>> _post(
    String action,
    Map<String, dynamic> payload, {
    required Uri base,
    required bool withKey,
  }) async {
    final uri = _endpoint(base, action, withKey: withKey);
    http.Response response;
    try {
      response = await _http
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const FirebaseAuthException(
        'network_timeout',
        'Firebase ne répond pas. Vérifiez votre connexion.',
      );
    } on http.ClientException {
      throw const FirebaseAuthException(
        'network_error',
        'Connexion à Firebase impossible. Vérifiez votre réseau.',
      );
    }

    Map<String, dynamic> body = const {};
    if (response.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) body = decoded;
      } catch (_) {
        // Une réponse illisible est traitée comme une erreur réseau.
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return body;
    }

    final error = body['error'];
    final rawCode = error is Map ? error['message'] : null;
    final code = rawCode is String && rawCode.trim().isNotEmpty
        ? rawCode.trim()
        : 'firebase_error';
    throw FirebaseAuthException(code, _messageFor(code));
  }

  Uri _endpoint(Uri base, String action, {required bool withKey}) {
    final root = base.toString().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$root/$action');
    return withKey ? uri.replace(queryParameters: {'key': config.apiKey}) : uri;
  }

  static String _messageFor(String code) {
    switch (code) {
      case 'EMAIL_EXISTS':
        return 'Un compte existe déjà avec cette adresse.';
      case 'EMAIL_NOT_FOUND':
      case 'INVALID_PASSWORD':
      case 'INVALID_LOGIN_CREDENTIALS':
        return 'Adresse e-mail ou mot de passe incorrect.';
      case 'INVALID_EMAIL':
        return 'Adresse e-mail invalide.';
      case 'MISSING_PASSWORD':
        return 'Saisissez votre mot de passe.';
      case 'WEAK_PASSWORD':
        return 'Mot de passe trop court (6 caractères minimum).';
      case 'USER_DISABLED':
        return 'Ce compte Firebase a été désactivé.';
      case 'TOO_MANY_ATTEMPTS_TRY_LATER':
        return 'Trop de tentatives. Réessayez dans quelques minutes.';
      case 'OPERATION_NOT_ALLOWED':
        return 'La connexion e-mail / mot de passe n’est pas activée dans Firebase.';
      case 'PASSWORD_LOGIN_DISABLED':
        return 'La connexion par mot de passe est désactivée.';
      default:
        return 'Connexion Firebase impossible. Réessayez.';
    }
  }
}
