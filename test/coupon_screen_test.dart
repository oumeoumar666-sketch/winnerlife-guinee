import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
import 'package:winnerlife/football/football_logic.dart';
import 'package:winnerlife/screens/coupon_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

FootballComboSelection _selection({
  required String matchId,
  required String homeTeam,
  required String awayTeam,
  required String label,
  double odds = 1.85,
  String competition = 'Ligue 1 Guinée',
}) {
  return FootballComboSelection(
    matchId: matchId,
    homeTeam: homeTeam,
    awayTeam: awayTeam,
    competition: competition,
    sport: 'football',
    market: 'matchResult',
    selection: 'home',
    label: label,
    odds: odds,
  );
}

Widget _app({VoidCallback? onBrowseMatches, VoidCallback? onOpenMyBets}) {
  return MaterialApp(
    theme: AppTheme.dark(),
    home: CouponScreen(
      onBrowseMatches: onBrowseMatches,
      onOpenMyBets: onOpenMyBets,
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    footballCouponCart.clear();
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Test';
  });

  tearDown(() {
    footballCouponCart.clear();
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
  });

  testWidgets(
    'l’onglet Coupon affiche le panier partagé et valide un pari simple',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final betRequests = <http.Request>[];
      var balance = 50000;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': balance});
        }
        if (request.method == 'POST' && path == '/api/football/bets') {
          betRequests.add(request);
          balance = 49000;
          return _json({
            'success': true,
            'duplicated': false,
            'newBalanceGNF': balance,
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      footballCouponCart.add(
        _selection(
          matchId: 'match_1',
          homeTeam: 'Horoya AC',
          awayTeam: 'Hafia FC',
          label: 'Victoire Horoya AC',
        ),
      );

      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pumpAndSettle();

        expect(find.text('Coupon'), findsOneWidget);
        expect(find.text('Mon coupon'), findsOneWidget);
        expect(find.text('Horoya AC – Hafia FC'), findsOneWidget);
        expect(find.text('Victoire Horoya AC'), findsOneWidget);
        expect(find.text('50 000 GNF'), findsWidgets);
        expect(
          find.textContaining('Solde disponible : 50 000 GNF'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-single-submit-match_1')),
          findsOneWidget,
        );
        expect(find.text('Ajouter des matchs'), findsOneWidget);
        expect(find.text('Voir mes paris'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('football-single-submit-match_1')),
        );
        await tester.pumpAndSettle();

        expect(betRequests, hasLength(1));
        final sent = betRequests.single;
        expect(sent.headers['Authorization'], 'Bearer token_test');
        expect(sent.headers['Idempotency-Key'], startsWith('football-'));
        expect(jsonDecode(sent.body), {
          'matchId': 'match_1',
          'market': 'matchResult',
          'selection': 'home',
          'amountGNF': 1000,
        });

        // Le panier est vidé, le solde serveur est repris et l'onglet reste
        // sur place avec l'état vide et les raccourcis.
        expect(footballCouponCart.isEmpty, isTrue);
        expect(find.textContaining('Votre coupon est vide'), findsOneWidget);
        expect(find.text('Choisir des matchs'), findsOneWidget);
        expect(
          find.text(
            '1 pari simple enregistré. Retrouvez-le dans « Mes paris ».',
          ),
          findsOneWidget,
        );
        expect(find.text('49 000 GNF'), findsWidgets);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'l’onglet Coupon valide un combiné de deux sélections et vide le panier',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final comboRequests = <http.Request>[];
      var balance = 50000;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': balance});
        }
        if (request.method == 'POST' && path == '/api/football/combos') {
          comboRequests.add(request);
          balance = 48000;
          return _json({
            'success': true,
            'duplicated': false,
            'newBalanceGNF': balance,
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      footballCouponCart.add(
        _selection(
          matchId: 'match_1',
          homeTeam: 'Horoya AC',
          awayTeam: 'Hafia FC',
          label: 'Victoire Horoya AC',
        ),
      );
      footballCouponCart.add(
        _selection(
          matchId: 'match_2',
          homeTeam: 'Barcelona',
          awayTeam: 'Real Madrid',
          label: 'Victoire Barcelona',
          odds: 2.0,
          competition: 'LaLiga',
        ),
      );

      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pumpAndSettle();

        // Deux sélections : le panneau s'ouvre directement en mode combiné.
        expect(find.text('Mon combiné'), findsOneWidget);
        expect(find.text('Cote combinée estimée'), findsOneWidget);
        expect(find.text('3,70'), findsOneWidget);
        expect(find.text('Victoire Horoya AC'), findsOneWidget);
        expect(find.text('Victoire Barcelona'), findsOneWidget);

        // Bascule en mode simple : un formulaire de mise par sélection.
        await tester.tap(find.byKey(const Key('football-slip-mode-single')));
        await tester.pumpAndSettle();
        expect(find.text('Mon coupon'), findsOneWidget);
        expect(
          find.byKey(const Key('football-single-submit-match_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-single-submit-match_2')),
          findsOneWidget,
        );

        // Retour au combiné et validation.
        await tester.tap(find.byKey(const Key('football-slip-mode-combo')));
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(
          FilledButton,
          'Valider le combiné · 1 000 GNF',
        );
        await tester.ensureVisible(submit);
        await tester.pumpAndSettle();
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(comboRequests, hasLength(1));
        final sent = comboRequests.single;
        expect(sent.headers['Authorization'], 'Bearer token_test');
        expect(sent.headers['Idempotency-Key'], startsWith('football-'));
        expect(jsonDecode(sent.body), {
          'selections': [
            {
              'matchId': 'match_1',
              'market': 'matchResult',
              'selection': 'home',
            },
            {
              'matchId': 'match_2',
              'market': 'matchResult',
              'selection': 'home',
            },
          ],
          'amountGNF': 1000,
        });

        expect(footballCouponCart.isEmpty, isTrue);
        expect(find.textContaining('Votre coupon est vide'), findsOneWidget);
        expect(
          find.text('Combiné enregistré. Retrouvez-le dans « Mes paris ».'),
          findsOneWidget,
        );
        expect(find.text('48 000 GNF'), findsWidgets);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'l’onglet Coupon vide propose les raccourcis et le bouton Vider',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final client = MockClient((request) async {
        if (request.url.path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      var browseTaps = 0;
      var myBetsTaps = 0;

      await http.runWithClient(() async {
        await tester.pumpWidget(
          _app(
            onBrowseMatches: () => browseTaps++,
            onOpenMyBets: () => myBetsTaps++,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Mon coupon'), findsOneWidget);
        expect(find.textContaining('Votre coupon est vide'), findsOneWidget);
        expect(find.text('Choisir des matchs'), findsOneWidget);
        expect(find.text('Voir mes paris'), findsOneWidget);
        expect(find.byKey(const Key('football-coupon-clear')), findsNothing);

        await tester.tap(find.byKey(const Key('football-coupon-browse')));
        await tester.pump();
        expect(browseTaps, 1);

        await tester.tap(find.byKey(const Key('football-coupon-my-bets')));
        await tester.pump();
        expect(myBetsTaps, 1);

        // Ajout de deux sélections puis vidage du coupon depuis l'en-tête.
        footballCouponCart.add(
          _selection(
            matchId: 'match_1',
            homeTeam: 'Horoya AC',
            awayTeam: 'Hafia FC',
            label: 'Victoire Horoya AC',
          ),
        );
        footballCouponCart.add(
          _selection(
            matchId: 'match_2',
            homeTeam: 'Barcelona',
            awayTeam: 'Real Madrid',
            label: 'Victoire Barcelona',
            odds: 2.0,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('football-coupon-clear')), findsOneWidget);
        expect(find.text('Ajouter des matchs'), findsOneWidget);
        expect(find.text('Choisir des matchs'), findsNothing);

        await tester.tap(find.byKey(const Key('football-coupon-clear')));
        await tester.pumpAndSettle();

        expect(footballCouponCart.isEmpty, isTrue);
        expect(find.textContaining('Votre coupon est vide'), findsOneWidget);
        expect(find.text('Choisir des matchs'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );
}
