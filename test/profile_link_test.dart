import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/screens/profile_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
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

void _useTallView(WidgetTester tester, {double height = 3200}) {
  tester.view.physicalSize = Size(420, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = '';
    ApiService.phone = '';
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  testWidgets(
    'lier un e-mail depuis le profil : code demandé, erreurs affichées, '
    'adresse liée et session mise à jour',
    (tester) async {
      _useTallView(tester);
      const address = 'nouvelle.adresse@example.com';
      final me = <String, dynamic>{
        'success': true,
        'userId': 'user_1',
        'displayName': 'Amina Diallo',
        'email': null,
        // Téléphone collecté au KYC mais pas encore lié au compte.
        'phone': '620000000',
        'linkedPhone': null,
        'balanceGNF': 50000,
        'kycStatus': 'pending',
      };
      final requests = <http.Request>[];
      var meCalls = 0;
      var emailSends = 0;

      final client = MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == '/api/me') {
          meCalls += 1;
          return _json(me);
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': 50000,
            'bets': const [],
          });
        }
        if (path == '/api/auth/email/link/request-code') {
          emailSends += 1;
          if (emailSends == 1) {
            return _json({
              'success': false,
              'error': 'Envoi d’e-mail indisponible. Réessayez plus tard.',
              'code': 'email_unavailable',
            }, status: 503);
          }
          return _json({
            'success': true,
            'email': address,
            'message': 'Code envoyé par e-mail',
          });
        }
        if (path == '/api/auth/email/link/verify-code') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['email'] != address || body['code'] != '654321') {
            return _json({
              'success': false,
              'error': 'Code incorrect ou expiré',
              'code': 'invalid_code',
            }, status: 400);
          }
          me['email'] = address;
          return _json({
            'success': true,
            'userId': 'user_1',
            'email': address,
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.dark(), home: const ProfileScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.text('Identifiants de connexion'), findsOneWidget);
        expect(find.byKey(const Key('link-email-button')), findsOneWidget);
        expect(find.byKey(const Key('link-phone-button')), findsOneWidget);
        expect(find.text('Non lié'), findsNWidgets(2));
        expect(find.text('E-mail non renseigné'), findsOneWidget);
        expect(find.text('+224 620000000'), findsOneWidget);

        await _tapKey(tester, const Key('link-email-button'));
        expect(find.byKey(const Key('link-email-field')), findsOneWidget);
        expect(
          find.textContaining('servira à vous connecter'),
          findsOneWidget,
        );

        // Validation locale : aucun appel réseau sans adresse.
        await _tapKey(tester, const Key('link-email-send-button'));
        expect(
          _textOf(tester, const Key('link-email-error')),
          'Veuillez entrer votre adresse e-mail',
        );
        expect(emailSends, 0);

        await tester.enterText(
          find.byKey(const Key('link-email-field')),
          'Nouvelle.Adresse@Example.com',
        );
        // Premier envoi : fournisseur e-mail indisponible (503).
        await _tapKey(tester, const Key('link-email-send-button'));
        expect(
          _textOf(tester, const Key('link-email-error')),
          'Envoi d’e-mail indisponible. Réessayez plus tard.',
        );
        expect(find.byKey(const Key('link-email-code-field')), findsNothing);

        // Deuxième envoi : code expédié, adresse normalisée par le serveur.
        await _tapKey(tester, const Key('link-email-send-button'));
        expect(find.byKey(const Key('link-email-code-field')), findsOneWidget);
        expect(
          find.textContaining('Code envoyé à $address'),
          findsOneWidget,
        );

        // Code erroné : le serveur refuse, la feuille reste ouverte.
        await tester.enterText(
          find.byKey(const Key('link-email-code-field')),
          '000000',
        );
        await _tapKey(tester, const Key('link-email-verify-button'));
        expect(
          _textOf(tester, const Key('link-email-error')),
          'Code incorrect ou expiré',
        );
        expect(ApiService.email, '');

        // Bon code : l'adresse est liée et la session est mise à jour.
        await tester.enterText(
          find.byKey(const Key('link-email-code-field')),
          '654321',
        );
        await _tapKey(tester, const Key('link-email-verify-button'));

        expect(find.byKey(const Key('link-email-field')), findsNothing);
        expect(
          find.text('Adresse e-mail liée à votre compte.'),
          findsOneWidget,
        );
        expect(ApiService.email, address);
        expect(find.byKey(const Key('link-email-button')), findsNothing);
        expect(find.byKey(const Key('link-phone-button')), findsOneWidget);
        expect(find.text('Lié'), findsOneWidget);
        expect(find.text('Non lié'), findsOneWidget);
        // L'adresse figure dans « Informations personnelles » et dans la
        // section « Identifiants de connexion ».
        expect(find.text(address), findsWidgets);
        expect(meCalls, greaterThanOrEqualTo(2));

        // Toutes les requêtes de liaison portent le jeton de session.
        final linkRequests = requests.where(
          (request) => request.url.path.startsWith('/api/auth/email/link/'),
        );
        expect(linkRequests, isNotEmpty);
        for (final request in linkRequests) {
          expect(request.headers['authorization'], 'Bearer token_test');
        }
        final firstVerify = linkRequests.firstWhere(
          (request) => request.url.path.endsWith('/verify-code'),
        );
        expect(firstVerify.headers['content-type'], startsWith('application/json'));
      }, () => client);
    },
  );

  testWidgets(
    'lier un téléphone depuis le profil : conflit, code SMS, erreurs et '
    'numéro lié',
    (tester) async {
      _useTallView(tester);
      const linkedPhone = '+224620556677';
      final me = <String, dynamic>{
        'success': true,
        'userId': 'user_1',
        'displayName': 'Amina Diallo',
        'email': 'amina@example.com',
        'phone': '620000000',
        'linkedPhone': null,
        'balanceGNF': 50000,
        'kycStatus': 'pending',
      };
      final requests = <http.Request>[];
      var linkSends = 0;

      final client = MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == '/api/me') return _json(me);
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': 50000,
            'bets': const [],
          });
        }
        if (path == '/api/auth/phone/link/request-code') {
          linkSends += 1;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['phone'] == '620 00 00 99') {
            return _json({
              'success': false,
              'error': 'Ce numéro est déjà associé à un autre compte.',
              'code': 'phone_in_use',
            }, status: 409);
          }
          return _json({
            'success': true,
            'challengeId': 'potp_link',
            'phone': linkedPhone,
            'expiresIn': 600,
            'codeLength': 6,
            'maxAttempts': 5,
            'message': 'Code envoyé par SMS',
          });
        }
        if (path == '/api/auth/phone/link/verify-code') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (body['challengeId'] != 'potp_link') {
            return _json({
              'success': false,
              'error': 'Demande de code introuvable.',
              'code': 'challenge_not_found',
            }, status: 400);
          }
          if (body['code'] == '111111') {
            return _json({
              'success': false,
              'error': 'Code incorrect.',
              'code': 'invalid_code',
              'attemptsLeft': 3,
            }, status: 400);
          }
          if (body['code'] != '222333') {
            return _json({
              'success': false,
              'error': 'Code incorrect.',
              'code': 'invalid_code',
              'attemptsLeft': 2,
            }, status: 400);
          }
          me['linkedPhone'] = linkedPhone;
          me['phone'] = linkedPhone;
          return _json({
            'success': true,
            'userId': 'user_1',
            'phone': linkedPhone,
            'email': 'amina@example.com',
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.dark(), home: const ProfileScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('link-email-button')), findsNothing);
        expect(find.byKey(const Key('link-phone-button')), findsOneWidget);
        expect(find.text('Lié'), findsOneWidget);

        await _tapKey(tester, const Key('link-phone-button'));
        expect(find.byKey(const Key('link-phone-field')), findsOneWidget);
        // Le numéro KYC non lié est proposé en préremplissage.
        expect(
          tester.widget<TextField>(find.byKey(const Key('link-phone-field')))
              .controller!
              .text,
          '620000000',
        );

        // Numéro déjà pris par un autre compte.
        await tester.enterText(
          find.byKey(const Key('link-phone-field')),
          '620 00 00 99',
        );
        await _tapKey(tester, const Key('link-phone-send-button'));
        expect(
          _textOf(tester, const Key('link-phone-error')),
          'Ce numéro est déjà associé à un autre compte.',
        );
        expect(find.byKey(const Key('link-phone-code-field')), findsNothing);

        // Numéro libre : un code SMS est demandé.
        await tester.enterText(
          find.byKey(const Key('link-phone-field')),
          '620 55 66 77',
        );
        await _tapKey(tester, const Key('link-phone-send-button'));
        expect(find.byKey(const Key('link-phone-code-field')), findsOneWidget);
        expect(
          find.textContaining('Code envoyé par SMS au +224620556677'),
          findsOneWidget,
        );

        // Changer de numéro abandonne le défi en cours.
        await _tapKey(tester, const Key('link-phone-change-button'));
        expect(find.byKey(const Key('link-phone-code-field')), findsNothing);
        expect(find.byKey(const Key('link-phone-send-button')), findsOneWidget);
        await _tapKey(tester, const Key('link-phone-send-button'));
        expect(find.byKey(const Key('link-phone-code-field')), findsOneWidget);

        // Code erroné : essais restants indiqués, défi conservé.
        await tester.enterText(
          find.byKey(const Key('link-phone-code-field')),
          '111111',
        );
        await _tapKey(tester, const Key('link-phone-verify-button'));
        expect(
          _textOf(tester, const Key('link-phone-error')),
          'Code incorrect. Essais restants : 3.',
        );
        expect(find.byKey(const Key('link-phone-code-field')), findsOneWidget);

        // Bon code : le numéro est lié, la session et le profil sont à jour.
        await tester.enterText(
          find.byKey(const Key('link-phone-code-field')),
          '222333',
        );
        await _tapKey(tester, const Key('link-phone-verify-button'));

        expect(find.byKey(const Key('link-phone-field')), findsNothing);
        expect(
          find.text('Numéro de téléphone lié à votre compte.'),
          findsOneWidget,
        );
        expect(ApiService.phone, linkedPhone);
        expect(ApiService.email, 'amina@example.com');
        expect(find.byKey(const Key('link-phone-button')), findsNothing);
        expect(find.text('Lié'), findsNWidgets(2));
        expect(linkSends, 3);

        final linkRequests = requests.where(
          (request) => request.url.path.startsWith('/api/auth/phone/link/'),
        );
        expect(linkRequests, isNotEmpty);
        for (final request in linkRequests) {
          expect(request.headers['authorization'], 'Bearer token_test');
        }
      }, () => client);
    },
  );

  testWidgets('un compte avec e-mail et téléphone liés ne propose plus de liaison', (
    tester,
  ) async {
    _useTallView(tester, height: 2400);
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/me') {
        return _json({
          'success': true,
          'userId': 'user_1',
          'displayName': 'Amina Diallo',
          'email': 'amina@example.com',
          'phone': '+224620000000',
          'linkedPhone': '+224620000000',
          'balanceGNF': 50000,
          'kycStatus': 'verified',
        });
      }
      if (path == '/api/football/bets/mine') {
        return _json({
          'success': true,
          'balanceGNF': 50000,
          'bets': const [],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.dark(), home: const ProfileScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text('Identifiants de connexion'), findsOneWidget);
      expect(find.byKey(const Key('link-email-button')), findsNothing);
      expect(find.byKey(const Key('link-phone-button')), findsNothing);
      expect(find.text('Lié'), findsNWidgets(2));
      expect(find.text('amina@example.com'), findsNWidgets(2));
      expect(find.text('+224620000000'), findsWidgets);
    }, () => client);
  });
}
