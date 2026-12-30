import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/screens/wallet_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';
import 'package:winnerlife/utils/formatters.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void _useTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(420, 1600);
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
    'inscription par téléphone : le code promo saisi est appliqué après le '
    'code SMS',
    (tester) async {
      _useTallView(tester);
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        final path = request.url.path;
        if (path == '/api/auth/config') {
          return _json({
            'success': true,
            'emailLoginEnabled': true,
            'firebaseLoginEnabled': false,
            'phoneLoginEnabled': true,
            'phoneProvider': 'sakitoo',
            'phoneCodeLength': 6,
          });
        }
        if (path == '/api/auth/phone/request-code') {
          return _json({
            'success': true,
            'challengeId': 'potp_promo',
            'phone': '+224620100009',
            'expiresIn': 600,
            'codeLength': 6,
            'maxAttempts': 5,
          });
        }
        if (path == '/api/auth/phone/verify-code') {
          return _json({
            'success': true,
            'provider': 'sakitoo',
            'userId': 'user_promo',
            'token': 'token_promo',
            'displayName': 'Joueur 0009',
            'phone': '+224620100009',
            'email': null,
            'balanceGNF': 0,
            'isNewAccount': true,
          });
        }
        if (path == '/api/promo/redeem') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['code'], 'WINNER2026');
          expect(request.headers['authorization'], isNotNull);
          return _json({
            'success': true,
            'amountGNF': 2500,
            'newBalanceGNF': 2500,
            'message': 'Code promo appliqué : +2500 GNF',
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            routes: {
              AppRoutes.kyc: (_) => const Scaffold(body: Text('ecran-kyc')),
              AppRoutes.home: (_) =>
                  const Scaffold(body: Text('ecran-accueil')),
            },
            home: const AuthScreen(startInSignUp: true),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('auth-promo-field')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('phone-number-field')),
          '620 10 00 09',
        );
        await tester.enterText(
          find.byKey(const Key('auth-promo-field')),
          'winner2026',
        );
        await _tapKey(tester, const Key('phone-request-button'));
        await tester.enterText(
          find.byKey(const Key('phone-code-field')),
          '124578',
        );
        await _tapKey(tester, const Key('phone-verify-button'));

        expect(find.text('ecran-kyc'), findsOneWidget);
        expect(
          requests.where((request) => request.url.path == '/api/promo/redeem'),
          hasLength(1),
        );
        expect(find.textContaining('Code promo appliqué'), findsOneWidget);
      }, () => client);
    },
  );

  testWidgets('portefeuille : le dialogue Code promo crédite le solde', (
    tester,
  ) async {
    _useTallView(tester);
    var balance = 1000;
    var redeemCalls = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'GET' && path == '/api/wallet/user_promo') {
        return _json({'success': true, 'balanceGNF': balance});
      }
      if (request.method == 'GET' &&
          path == '/api/wallet/user_promo/transactions') {
        return _json({
          'success': true,
          'transactions': [
            {
              'id': 't1',
              'kind': 'promo_code',
              'amountGNF': 2500,
              'status': 'completed',
              'createdAt': '2026-12-30T10:00:00.000Z',
            },
          ],
        });
      }
      if (request.method == 'POST' && path == '/api/promo/redeem') {
        redeemCalls += 1;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['code'], 'WINNER2026');
        balance += 2500;
        return _json({
          'success': true,
          'amountGNF': 2500,
          'newBalanceGNF': balance,
          'message': 'Code promo appliqué : +2500 GNF',
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    ApiService.authToken = 'token_promo';
    ApiService.userId = 'user_promo';

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.dark(), home: const WalletScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.text(formatGnf(1000)), findsWidgets);
      await _tapKey(tester, const Key('wallet-promo-button'));
      expect(find.byKey(const Key('promo-code-field')), findsOneWidget);

      // Code invalide : refusé localement, aucun appel réseau.
      await tester.enterText(find.byKey(const Key('promo-code-field')), '!');
      await _tapKey(tester, const Key('promo-code-submit'));
      expect(redeemCalls, 0);
      expect(find.textContaining('Code invalide'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('promo-code-field')),
        'winner2026',
      );
      await _tapKey(tester, const Key('promo-code-submit'));

      expect(redeemCalls, 1);
      expect(find.byKey(const Key('promo-code-field')), findsNothing);
      expect(find.text(formatGnf(3500)), findsWidgets);
      expect(find.textContaining('Code promo appliqué'), findsOneWidget);
    }, () => client);
  });
}
