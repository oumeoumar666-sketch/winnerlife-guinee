import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

const _configRoute = '/api/auth/config';
const _requestRoute = '/api/auth/phone/request-code';
const _verifyRoute = '/api/auth/phone/verify-code';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _phoneConfig({bool firebase = true}) => {
  'success': true,
  'emailLoginEnabled': true,
  'firebaseLoginEnabled': firebase,
  if (firebase)
    'firebase': {'projectId': 'winnerlife-test', 'apiKey': 'cle-publique'},
  'phoneLoginEnabled': true,
  'phoneProvider': 'sakitoo',
  'phoneCodeLength': 6,
};

Widget _authApp({bool startInSignUp = false}) {
  return MaterialApp(
    theme: AppTheme.dark(),
    routes: {
      AppRoutes.kyc: (_) => const Scaffold(body: Text('ecran-kyc')),
      AppRoutes.home: (_) => const Scaffold(body: Text('ecran-accueil')),
    },
    home: AuthScreen(startInSignUp: startInSignUp),
  );
}

void _useTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tapKey(WidgetTester tester, Key key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

String _textOf(WidgetTester tester, Key key) {
  return tester.widget<Text>(find.byKey(key)).data ?? '';
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  testWidgets(
    'la connexion par téléphone Sakitoo est proposée en priorité, avec '
    'repli e-mail',
    (tester) async {
      _useTallView(tester);
      final client = MockClient((request) async {
        if (request.url.path == _configRoute) return _json(_phoneConfig());
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_authApp());
        await tester.pumpAndSettle();

        expect(find.text('Bienvenue dans l’arène'), findsOneWidget);
        expect(find.byKey(const Key('phone-number-field')), findsOneWidget);
        expect(find.text('Recevoir le code par SMS'), findsOneWidget);
        expect(find.text('Mot de passe oublié ?'), findsNothing);
        expect(
          find.textContaining('Un code SMS sécurisé te sera envoyé'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('auth-switch-email')), findsOneWidget);

        // Repli sur la connexion e-mail / mot de passe Firebase.
        await _tapKey(tester, const Key('auth-switch-email'));
        expect(find.text('Mot de passe oublié ?'), findsOneWidget);
        expect(find.text('Se connecter'), findsOneWidget);
        expect(find.byKey(const Key('phone-number-field')), findsNothing);
        expect(find.byKey(const Key('auth-switch-phone')), findsOneWidget);

        // Retour au formulaire téléphone.
        await _tapKey(tester, const Key('auth-switch-phone'));
        expect(find.byKey(const Key('phone-number-field')), findsOneWidget);
        expect(find.text('Mot de passe oublié ?'), findsNothing);
      }, () => client);
    },
  );

  testWidgets('l’inscription par téléphone ouvre directement le formulaire SMS', (
    tester,
  ) async {
    _useTallView(tester);
    final client = MockClient((request) async {
      if (request.url.path == _configRoute) {
        return _json(_phoneConfig(firebase: false));
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_authApp(startInSignUp: true));
      await tester.pumpAndSettle();

      expect(find.text('Crée ton compte'), findsOneWidget);
      expect(find.byKey(const Key('phone-number-field')), findsOneWidget);
      expect(find.text('Recevoir le code par SMS'), findsOneWidget);
      expect(find.text('Confirmer le mot de passe'), findsNothing);
      expect(find.byKey(const Key('auth-switch-email')), findsNothing);
    }, () => client);
  });

  testWidgets(
    'inscription par téléphone : code SMS vérifié, session ouverte et écran '
    'KYC pour un nouveau compte',
    (tester) async {
      _useTallView(tester);
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == _configRoute) {
          return _json(_phoneConfig(firebase: false));
        }
        if (path == _requestRoute) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['phone'], '620 10 00 01');
          expect(request.headers['authorization'], isNull);
          return _json({
            'success': true,
            'challengeId': 'potp_test',
            'phone': '+224620100001',
            'expiresIn': 600,
            'codeLength': 6,
            'maxAttempts': 5,
            'message': 'Code envoyé par SMS',
          });
        }
        if (path == _verifyRoute) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body, {'challengeId': 'potp_test', 'code': '124578'});
          return _json({
            'success': true,
            'provider': 'sakitoo',
            'userId': 'user_phone_1',
            'token': 'token_phone_test',
            'displayName': 'Joueur 0001',
            'phone': '+224620100001',
            'email': null,
            'balanceGNF': 0,
            'isNewAccount': true,
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_authApp(startInSignUp: true));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('phone-number-field')),
          '620 10 00 01',
        );
        await _tapKey(tester, const Key('phone-request-button'));

        expect(find.byKey(const Key('phone-code-field')), findsOneWidget);
        expect(find.byKey(const Key('phone-resend-button')), findsOneWidget);
        expect(find.byKey(const Key('phone-change-button')), findsOneWidget);
        expect(
          find.textContaining('Code envoyé par SMS au +224620100001'),
          findsOneWidget,
        );
        final lockedField = tester.widget<TextField>(
          find.byKey(const Key('phone-number-field')),
        );
        expect(lockedField.enabled, isFalse);

        // Code mal formé : refusé localement sans appel réseau.
        await tester.enterText(
          find.byKey(const Key('phone-code-field')),
          '12',
        );
        await _tapKey(tester, const Key('phone-verify-button'));
        expect(
          _textOf(tester, const Key('phone-error')),
          'Saisissez le code à 6 chiffres reçu par SMS.',
        );

        await tester.enterText(
          find.byKey(const Key('phone-code-field')),
          '124578',
        );
        await _tapKey(tester, const Key('phone-verify-button'));

        expect(find.text('ecran-kyc'), findsOneWidget);
        expect(ApiService.authToken, 'token_phone_test');
        expect(ApiService.userId, 'user_phone_1');
        expect(ApiService.displayName, 'Joueur 0001');
        expect(ApiService.phone, '+224620100001');
        expect(ApiService.email, '');
        expect(
          requests.where((request) => request.url.path == _verifyRoute).length,
          1,
        );
      }, () => client);
    },
  );

  testWidgets('connexion téléphone d’un compte existant : accueil direct', (
    tester,
  ) async {
    _useTallView(tester);
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == _configRoute) {
        return _json(_phoneConfig(firebase: false));
      }
      if (path == _requestRoute) {
        return _json({
          'success': true,
          'challengeId': 'potp_existing',
          'phone': '+224620100002',
          'expiresIn': 600,
          'codeLength': 6,
          'maxAttempts': 5,
        });
      }
      if (path == _verifyRoute) {
        return _json({
          'success': true,
          'provider': 'sakitoo',
          'userId': 'user_existing',
          'token': 'token_existing',
          'displayName': 'Amina Diallo',
          'phone': '+224620100002',
          'email': 'amina@example.com',
          'balanceGNF': 50000,
          'isNewAccount': false,
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_authApp());
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('phone-number-field')),
        '620100002',
      );
      await _tapKey(tester, const Key('phone-request-button'));
      await tester.enterText(
        find.byKey(const Key('phone-code-field')),
        '222333',
      );
      await _tapKey(tester, const Key('phone-verify-button'));

      expect(find.text('ecran-accueil'), findsOneWidget);
      expect(ApiService.authToken, 'token_existing');
      expect(ApiService.email, 'amina@example.com');
      expect(ApiService.phone, '+224620100002');
    }, () => client);
  });

  testWidgets(
    'code incorrect, renvoi trop rapide (429) et code expiré sont expliqués',
    (tester) async {
      _useTallView(tester);
      var sendCount = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == _configRoute) {
          return _json(_phoneConfig(firebase: false));
        }
        if (path == _requestRoute) {
          sendCount += 1;
          if (sendCount == 1) {
            return _json({
              'success': true,
              'challengeId': 'potp_flow',
              'phone': '+224620100003',
              'expiresIn': 600,
              'codeLength': 6,
              'maxAttempts': 5,
              'message': 'Code envoyé par SMS',
            });
          }
          return _json({
            'success': false,
            'error':
                'Un code vient d’être envoyé. Patientez quelques secondes '
                'avant de redemander.',
            'code': 'too_many_requests',
            'retryAfter': 27,
          }, status: 429);
        }
        if (path == _verifyRoute) {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['code'] == '000000') {
            return _json({
              'success': false,
              'error': 'Code incorrect.',
              'code': 'invalid_code',
              'attemptsLeft': 4,
            }, status: 400);
          }
          if (body['code'] == '111111') {
            return _json({
              'success': false,
              'error': 'Ce code a expiré. Demandez un nouveau code.',
              'code': 'code_expired',
            }, status: 400);
          }
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_authApp());
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('phone-number-field')),
          '620100003',
        );
        await _tapKey(tester, const Key('phone-request-button'));
        expect(find.byKey(const Key('phone-code-field')), findsOneWidget);

        // Code erroné : essais restants affichés, défi toujours actif.
        await tester.enterText(
          find.byKey(const Key('phone-code-field')),
          '000000',
        );
        await _tapKey(tester, const Key('phone-verify-button'));
        expect(
          _textOf(tester, const Key('phone-error')),
          'Code incorrect. Essais restants : 4.',
        );
        expect(find.byKey(const Key('phone-code-field')), findsOneWidget);

        // Renvoi immédiat : 429 avec délai Retry-After, défi conservé.
        await _tapKey(tester, const Key('phone-resend-button'));
        expect(
          _textOf(tester, const Key('phone-error')),
          contains('nouvelle tentative dans 27 s'),
        );
        expect(find.byKey(const Key('phone-code-field')), findsOneWidget);

        // Code expiré : le défi est consommé, il faut redemander un code.
        await tester.enterText(
          find.byKey(const Key('phone-code-field')),
          '111111',
        );
        await _tapKey(tester, const Key('phone-verify-button'));
        expect(
          _textOf(tester, const Key('phone-error')),
          'Ce code a expiré. Demandez un nouveau code.',
        );
        expect(find.byKey(const Key('phone-code-field')), findsNothing);
        expect(find.byKey(const Key('phone-request-button')), findsOneWidget);

        // Changer de numéro n’apparaît que pendant un défi ; le champ est
        // redevenu éditable.
        final editable = tester.widget<TextField>(
          find.byKey(const Key('phone-number-field')),
        );
        expect(editable.enabled, isTrue);
      }, () => client);
    },
  );

  testWidgets('numéro vide, numéro invalide et SMS indisponible', (
    tester,
  ) async {
    _useTallView(tester);
    var sendCalls = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == _configRoute) {
        return _json(_phoneConfig(firebase: false));
      }
      if (path == _requestRoute) {
        sendCalls += 1;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['phone'] == '123') {
          return _json({
            'success': false,
            'error': 'Numéro de téléphone invalide.',
            'code': 'invalid_phone',
          }, status: 400);
        }
        return _json({
          'success': false,
          'error':
              'Le service SMS est momentanément indisponible. Réessayez plus '
              'tard.',
          'code': 'sms_unavailable',
        }, status: 503);
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_authApp());
      await tester.pumpAndSettle();

      await _tapKey(tester, const Key('phone-request-button'));
      expect(
        _textOf(tester, const Key('phone-error')),
        'Veuillez entrer votre numéro de téléphone',
      );
      expect(sendCalls, 0);

      await tester.enterText(
        find.byKey(const Key('phone-number-field')),
        '123',
      );
      await _tapKey(tester, const Key('phone-request-button'));
      expect(
        _textOf(tester, const Key('phone-error')),
        'Numéro de téléphone invalide.',
      );
      expect(find.byKey(const Key('phone-code-field')), findsNothing);

      await tester.enterText(
        find.byKey(const Key('phone-number-field')),
        '620000009',
      );
      await _tapKey(tester, const Key('phone-request-button'));
      expect(
        _textOf(tester, const Key('phone-error')),
        'Le service SMS est momentanément indisponible. Réessayez plus tard.',
      );
      expect(find.byKey(const Key('phone-code-field')), findsNothing);
      expect(sendCalls, 2);
    }, () => client);
  });

  testWidgets('sans Sakitoo configuré, la connexion e-mail reste le repli', (
    tester,
  ) async {
    _useTallView(tester);
    final client = MockClient((request) async {
      if (request.url.path == _configRoute) {
        return _json({
          'success': true,
          'firebaseLoginEnabled': true,
          'firebase': {
            'projectId': 'winnerlife-test',
            'apiKey': 'cle-publique',
          },
          'phoneLoginEnabled': false,
          'phoneProvider': null,
          'phoneCodeLength': 6,
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_authApp());
      await tester.pumpAndSettle();

      expect(find.text('Se connecter'), findsOneWidget);
      expect(find.text('Mot de passe oublié ?'), findsOneWidget);
      expect(find.byKey(const Key('phone-number-field')), findsNothing);
      expect(find.byKey(const Key('auth-switch-phone')), findsNothing);
    }, () => client);
  });

  testWidgets('aucun moyen de connexion : message neutre', (tester) async {
    _useTallView(tester);
    final client = MockClient((request) async {
      if (request.url.path == _configRoute) {
        return _json({
          'success': true,
          'firebaseLoginEnabled': false,
          'phoneLoginEnabled': false,
          'phoneProvider': null,
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_authApp());
      await tester.pumpAndSettle();

      expect(
        find.textContaining('La connexion est indisponible pour le moment'),
        findsWidgets,
      );
      expect(find.byKey(const Key('phone-number-field')), findsNothing);
      expect(find.text('Se connecter'), findsNothing);
    }, () => client);
  });
}
