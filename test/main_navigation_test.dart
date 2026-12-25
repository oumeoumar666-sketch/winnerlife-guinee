import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
import 'package:winnerlife/football/football_logic.dart';
import 'package:winnerlife/screens/main_navigation_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  setUp(() {
    footballCouponCart.clear();
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
  });

  tearDown(() {
    footballCouponCart.clear();
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
  });

  testWidgets(
    'la coque principale expose cinq onglets et ouvre le Coupon depuis l’accueil',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') {
          return _json({
            'success': true,
            'maintenanceEnabled': false,
            'maintenanceMessage': '',
            'announcement': '',
            'games': const {
              'football': true,
              'roulette': true,
              'slots': true,
              'aviator': true,
              'chess': true,
              'tournaments': true,
            },
          });
        }
        if (path == '/api/me') {
          return _json({
            'success': true,
            'userId': 'user_1',
            'displayName': 'Amina Diallo',
            'balanceGNF': 50000,
          });
        }
        if (path == '/api/football/matches') {
          return _json({'success': true, 'matches': const []});
        }
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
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
            home: const MainNavigationScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Accueil'), findsOneWidget);
        expect(find.text('Compétition'), findsOneWidget);
        expect(find.text('Coupon'), findsOneWidget);
        expect(find.text('Jeux'), findsOneWidget);
        expect(find.text('Profil'), findsOneWidget);
        expect(find.text('Mon coupon'), findsOneWidget);
        expect(find.byKey(const Key('nav-coupon-badge')), findsNothing);

        // Une sélection ajoutée depuis l'accueil apparaît dans le badge et le
        // bandeau du coupon, puis ouvre l'onglet Coupon dédié.
        footballCouponCart.add(
          const FootballComboSelection(
            matchId: 'match_1',
            homeTeam: 'Horoya AC',
            awayTeam: 'Hafia FC',
            competition: 'Ligue 1 Guinée',
            market: 'matchResult',
            selection: 'home',
            label: 'Victoire Horoya AC',
            odds: 1.85,
          ),
        );
        await tester.pumpAndSettle();

        final badge = find.byKey(const Key('nav-coupon-badge'));
        expect(badge, findsOneWidget);
        expect(
          find.descendant(of: badge, matching: find.text('1')),
          findsOneWidget,
        );

        final cartBar = find.byKey(const Key('football-combo-bar'));
        expect(cartBar, findsOneWidget);
        await tester.ensureVisible(cartBar);
        await tester.pumpAndSettle();
        await tester.tap(cartBar);
        await tester.pumpAndSettle();

        // Onglet Coupon : titre, panier partagé et solde disponibles.
        expect(find.text('Coupon'), findsNWidgets(2));
        expect(find.text('Mon coupon'), findsOneWidget);
        expect(find.text('Horoya AC – Hafia FC'), findsOneWidget);
        expect(find.text('Victoire Horoya AC'), findsOneWidget);
        expect(find.text('50 000 GNF'), findsWidgets);
        expect(footballCouponCart.count, 1);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );
}
