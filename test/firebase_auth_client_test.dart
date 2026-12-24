import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/services/firebase_auth_client.dart';

FirebasePublicConfig config() => const FirebasePublicConfig(
  projectId: 'winnerlife-test',
  apiKey: 'cle-publique',
);

String fakeIdToken(Map<String, dynamic> payload) {
  String encode(Map<String, dynamic> value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${encode({'alg': 'none', 'typ': 'JWT'})}.${encode(payload)}.signature';
}

void main() {
  group('FirebasePublicConfig', () {
    test('lit la configuration active du backend', () {
      final parsed = FirebasePublicConfig.tryFromAuthConfig({
        'firebaseLoginEnabled': true,
        'firebase': {
          'projectId': 'winnerlife-test',
          'apiKey': 'cle-publique',
          'authDomain': 'winnerlife-test.firebaseapp.com',
        },
      });
      expect(parsed, isNotNull);
      expect(parsed!.projectId, 'winnerlife-test');
      expect(parsed.apiKey, 'cle-publique');
      expect(parsed.authDomain, 'winnerlife-test.firebaseapp.com');
    });

    test('reste en OTP quand Firebase est désactivé', () {
      expect(
        FirebasePublicConfig.tryFromAuthConfig({
          'firebaseLoginEnabled': false,
          'firebase': null,
        }),
        isNull,
      );
    });

    test('refuse une configuration incomplète', () {
      expect(
        () => FirebasePublicConfig.fromAuthConfig({
          'firebase': {'projectId': 'winnerlife-test', 'apiKey': ''},
        }),
        throwsFormatException,
      );
    });
  });

  group('FirebaseAuthClient', () {
    test('la connexion renvoie le jeton et l’adresse vérifiée', () async {
      late http.Request captured;
      final client = FirebaseAuthClient(
        config: config(),
        identityToolkitBaseUrl: Uri.parse('https://firebase.test/v1'),
        httpClient: MockClient((request) async {
          captured = request;
          expect(request.url.queryParameters['key'], 'cle-publique');
          expect(request.url.path, '/v1/accounts:signInWithPassword');
          return http.Response(
            jsonEncode({
              'idToken': 'jeton-identite',
              'refreshToken': 'jeton-rafraichissement',
              'localId': 'uid-001',
              'email': 'awa@example.com',
              'emailVerified': true,
              'displayName': 'Awa',
              'expiresIn': '3600',
            }),
            200,
          );
        }),
      );

      final result = await client.signInWithPassword(
        email: 'Awa@Example.com',
        password: 'mot-de-passe',
      );
      expect(result.idToken, 'jeton-identite');
      expect(result.refreshToken, 'jeton-rafraichissement');
      expect(result.localId, 'uid-001');
      expect(result.emailVerified, isTrue);
      expect(result.expiresInSeconds, 3600);
      final sent = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(sent['email'], 'Awa@Example.com');
      expect(sent['returnSecureToken'], isTrue);
      client.close();
    });

    test('la revendication email_verified du jeton fait foi', () async {
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              // La connexion réelle ne renvoie pas `emailVerified`.
              'idToken': fakeIdToken({
                'email_verified': true,
                'email': 'awa@example.com',
              }),
              'refreshToken': 'jeton-rafraichissement',
              'localId': 'uid-004',
              'email': 'awa@example.com',
              'expiresIn': '3600',
            }),
            200,
          ),
        ),
      );

      final result = await client.signInWithPassword(
        email: 'awa@example.com',
        password: 'mot-de-passe',
      );
      expect(result.emailVerified, isTrue);
      client.close();
    });

    test('des identifiants refusés donnent un message français', () async {
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {'message': 'INVALID_LOGIN_CREDENTIALS'},
            }),
            400,
          ),
        ),
      );

      await expectLater(
        client.signInWithPassword(email: 'awa@example.com', password: 'faux'),
        throwsA(
          isA<FirebaseAuthException>()
              .having((e) => e.code, 'code', 'INVALID_LOGIN_CREDENTIALS')
              .having(
                (e) => e.message,
                'message',
                'Adresse e-mail ou mot de passe incorrect.',
              ),
        ),
      );
      client.close();
    });

    test('l’inscription indique une adresse non vérifiée', () async {
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'idToken': 'jeton-inscription',
              'refreshToken': 'rafraichissement',
              'localId': 'uid-002',
              'email': 'nouveau@example.com',
              'emailVerified': false,
              'expiresIn': '3600',
            }),
            200,
          ),
        ),
      );

      final result = await client.signUpWithPassword(
        email: 'nouveau@example.com',
        password: 'mot-de-passe',
      );
      expect(result.emailVerified, isFalse);
      expect(result.displayName, isEmpty);
      client.close();
    });

    test('le nom affiché se met à jour après l’inscription', () async {
      late Map<String, dynamic> body;
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient((request) async {
          expect(request.url.path, '/v1/accounts:update');
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{}', 200);
        }),
      );

      await client.updateDisplayName(
        idToken: 'jeton-inscription',
        displayName: '  Nouveau Joueur  ',
      );
      expect(body['idToken'], 'jeton-inscription');
      expect(body['displayName'], 'Nouveau Joueur');
      client.close();
    });

    test('la vérification d’adresse envoie le bon type de code', () async {
      late Map<String, dynamic> body;
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{}', 200);
        }),
      );

      await client.sendEmailVerification('jeton-inscription');
      expect(body['requestType'], 'VERIFY_EMAIL');
      expect(body['idToken'], 'jeton-inscription');
      client.close();
    });

    test('le mot de passe oublié passe par Firebase', () async {
      late Map<String, dynamic> body;
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{}', 200);
        }),
      );

      await client.sendPasswordResetEmail('Awa@Example.com');
      expect(body['requestType'], 'PASSWORD_RESET');
      expect(body['email'], 'Awa@Example.com');
      client.close();
    });

    test('le rafraîchissement récupère un nouveau jeton', () async {
      final client = FirebaseAuthClient(
        config: config(),
        secureTokenBaseUrl: Uri.parse('https://refresh.test/v1'),
        httpClient: MockClient((request) async {
          expect(request.url.path, '/v1/token');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['grant_type'], 'refresh_token');
          return http.Response(
            jsonEncode({
              'id_token': 'nouveau-jeton',
              'refresh_token': 'nouveau-rafraichissement',
              'expires_in': '3600',
            }),
            200,
          );
        }),
      );

      final refreshed = await client.refresh('ancien-rafraichissement');
      expect(refreshed.idToken, 'nouveau-jeton');
      expect(refreshed.refreshToken, 'nouveau-rafraichissement');
      expect(refreshed.expiresInSeconds, 3600);
      client.close();
    });

    test('une coupure réseau devient une erreur lisible', () async {
      final client = FirebaseAuthClient(
        config: config(),
        httpClient: MockClient((_) async {
          throw http.ClientException('réseau coupé');
        }),
      );

      await expectLater(
        client.signInWithPassword(email: 'awa@example.com', password: 'secret'),
        throwsA(
          isA<FirebaseAuthException>().having(
            (e) => e.code,
            'code',
            'network_error',
          ),
        ),
      );
      client.close();
    });
  });
}
