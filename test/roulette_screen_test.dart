import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/casino/roulette_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _settledBet({
  required String betType,
  int? betValue,
  required int stakeGNF,
  required int multiplier,
  required int payoutGNF,
}) {
  return {
    'betType': betType,
    'betValue': betValue,
    'multiplier': multiplier,
    'stakeGNF': stakeGNF,
    'payoutGNF': payoutGNF,
    'netGNF': payoutGNF - stakeGNF,
    'won': payoutGNF > 0,
  };
}

Map<String, dynamic> _rouletteResponse({
  required int number,
  required String color,
  required List<Map<String, dynamic>> bets,
  required int stakeGNF,
  required int payoutGNF,
  required int newBalanceGNF,
}) {
  final single = bets.length == 1 ? bets.first : null;
  return {
    'success': true,
    'game': 'roulette',
    'number': number,
    'color': color,
    'betType': single?['betType'] ?? 'multiple',
    'betValue': single?['betValue'],
    'multiplier': single?['multiplier'],
    'stakeGNF': stakeGNF,
    'payoutGNF': payoutGNF,
    'netGNF': payoutGNF - stakeGNF,
    'won': payoutGNF > 0,
    'bets': bets,
    'newBalanceGNF': newBalanceGNF,
  };
}

Widget _app() {
  return MaterialApp(theme: AppTheme.dark(), home: const RouletteScreen());
}

void _useTallView(WidgetTester tester) {
  tester.view.physicalSize = const Size(430, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

MockClient _client({
  required int balance,
  required List<Map<String, dynamic>> posted,
  Map<String, dynamic> Function(Map<String, dynamic> body)? onBet,
}) {
  return MockClient((request) async {
    if (request.url.path == '/api/wallet/user_1') {
      return _json({'success': true, 'balanceGNF': balance});
    }
    if (request.url.path == '/api/casino/roulette/bet' &&
        request.method == 'POST') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      posted.add(body);
      if (onBet != null) return _json(onBet(body));
      return _json({
        'success': false,
        'error': 'Réponse non simulée',
      }, status: 500);
    }
    return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
  });
}

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = 'amina@example.com';
    ApiService.phone = '620000000';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  testWidgets('tapis européen : 37 numéros, chances extérieures et jetons', (
    tester,
  ) async {
    _useTallView(tester);
    final posted = <Map<String, dynamic>>[];
    final client = _client(balance: 50000, posted: posted);

    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      // Les 37 numéros pleins sont sur le tapis.
      for (var number = 0; number <= 36; number++) {
        expect(
          find.byKey(Key('roulette-number-$number')),
          findsOneWidget,
          reason: 'numéro $number',
        );
      }
      // Chances simples, douzaines et colonnes.
      for (final key in [
        'roulette-bet-red',
        'roulette-bet-black',
        'roulette-bet-even',
        'roulette-bet-odd',
        'roulette-bet-low',
        'roulette-bet-high',
        'roulette-bet-dozen-1',
        'roulette-bet-dozen-2',
        'roulette-bet-dozen-3',
        'roulette-bet-column-1',
        'roulette-bet-column-2',
        'roulette-bet-column-3',
      ]) {
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
      // Les jetons sont proposés et le 1 000 GNF est sélectionné par défaut.
      for (final value in [100, 500, 1000, 2000, 5000, 10000, 25000]) {
        expect(find.byKey(Key('roulette-chip-$value')), findsOneWidget);
      }
      expect(find.text('Jeton sélectionné : 1 000 GNF'), findsOneWidget);
      expect(find.text('0 GNF'), findsOneWidget);

      // Sans jeton posé, aucun appel au serveur n'est fait.
      await tester.tap(find.byKey(const Key('roulette-spin')));
      await tester.pump();
      expect(posted, isEmpty);
      expect(
        find.text('Placez au moins un jeton sur le tapis.'),
        findsOneWidget,
      );
    }, () => client);
  });

  testWidgets('plusieurs jetons sur le tapis : un seul tour, un seul tirage', (
    tester,
  ) async {
    _useTallView(tester);
    final posted = <Map<String, dynamic>>[];
    final client = _client(
      balance: 50000,
      posted: posted,
      onBet: (body) => _rouletteResponse(
        number: 17,
        color: 'black',
        bets: [
          _settledBet(
            betType: 'black',
            stakeGNF: 500,
            multiplier: 2,
            payoutGNF: 1000,
          ),
          _settledBet(
            betType: 'number',
            betValue: 0,
            stakeGNF: 500,
            multiplier: 0,
            payoutGNF: 0,
          ),
          _settledBet(
            betType: 'red',
            stakeGNF: 1500,
            multiplier: 0,
            payoutGNF: 0,
          ),
        ],
        stakeGNF: 2500,
        payoutGNF: 1000,
        newBalanceGNF: 48500,
      ),
    );

    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      // 500 sur Noir, 500 sur le 0, puis 500 + 1 000 sur Rouge.
      await tester.tap(find.byKey(const Key('roulette-chip-500')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-bet-black')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-number-0')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-bet-red')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-chip-1000')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-bet-red')));
      await tester.pump();

      expect(find.text('2 500 GNF'), findsOneWidget);
      expect(find.byKey(const Key('roulette-stack-red')), findsOneWidget);
      expect(find.byKey(const Key('roulette-stack-black')), findsOneWidget);
      expect(find.byKey(const Key('roulette-stack-number:0')), findsOneWidget);
      expect(find.text('1,5k'), findsOneWidget);

      await tester.tap(find.byKey(const Key('roulette-spin')));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(posted, hasLength(1));
      expect(posted.single.containsKey('betType'), isFalse);
      expect(posted.single['bets'], [
        {'betType': 'black', 'amountGNF': 500},
        {'betType': 'number', 'betValue': 0, 'amountGNF': 500},
        {'betType': 'red', 'amountGNF': 1500},
      ]);

      expect(find.byKey(const Key('roulette-result')), findsOneWidget);
      expect(find.text('Numéro 17 — perdu'), findsOneWidget);
      expect(
        find.textContaining(
          'Vos paris : Noir 500 GNF (gagné) · Numéro 0 500 GNF · '
          'Rouge 1 500 GNF • Numéro 17 (noir)',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('roulette-winning-badge')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('roulette-winning-badge')),
          matching: find.text('17'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('roulette-history-item-0')), findsOneWidget);
      expect(find.textContaining('48 500 GNF'), findsWidgets);
      // Les mises du tour sont consommées : le tapis est vide.
      expect(find.byKey(const Key('roulette-stack-red')), findsNothing);
      expect(find.text('0 GNF'), findsOneWidget);
    }, () => client);
  });

  testWidgets('numéro plein : jeton 1 000 sur le 17, gain ×36', (tester) async {
    _useTallView(tester);
    final posted = <Map<String, dynamic>>[];
    final client = _client(
      balance: 50000,
      posted: posted,
      onBet: (body) => _rouletteResponse(
        number: 17,
        color: 'black',
        bets: [
          _settledBet(
            betType: 'number',
            betValue: 17,
            stakeGNF: 1000,
            multiplier: 36,
            payoutGNF: 36000,
          ),
        ],
        stakeGNF: 1000,
        payoutGNF: 36000,
        newBalanceGNF: 85000,
      ),
    );

    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('roulette-number-17')));
      await tester.pump();
      expect(find.text('1 000 GNF'), findsOneWidget);
      expect(find.byKey(const Key('roulette-stack-number:17')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('roulette-stack-number:17')),
          matching: find.text('1k'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('roulette-spin')));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(posted, hasLength(1));
      expect(posted.single, {
        'bets': [
          {'betType': 'number', 'betValue': 17, 'amountGNF': 1000},
        ],
      });
      expect(find.text('Numéro 17 — gagné'), findsOneWidget);
      expect(
        find.textContaining(
          'Votre pari : Numéro 17 1 000 GNF (gagné) • Numéro 17 (noir)',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('85 000 GNF'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('roulette-history-item-0')),
          matching: find.text('17'),
        ),
        findsOneWidget,
      );
    }, () => client);
  });

  testWidgets('Effacer, appui long et solde insuffisant', (tester) async {
    _useTallView(tester);
    final posted = <Map<String, dynamic>>[];
    final client = _client(balance: 1500, posted: posted);

    await http.runWithClient(() async {
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      // Le solde (1 500 GNF) ne permet qu'un seul jeton de 1 000.
      await tester.tap(find.byKey(const Key('roulette-bet-red')));
      await tester.pump();
      expect(find.text('1 000 GNF'), findsOneWidget);
      expect(find.text('1 500 GNF'), findsOneWidget);
      await tester.tap(find.byKey(const Key('roulette-bet-red')));
      await tester.pump();
      expect(
        find.textContaining('Solde insuffisant : 1 500 GNF disponibles'),
        findsOneWidget,
      );
      expect(find.text('1 000 GNF'), findsOneWidget);

      await tester.tap(find.byKey(const Key('roulette-clear')));
      await tester.pump();
      expect(find.text('0 GNF'), findsOneWidget);
      expect(find.byKey(const Key('roulette-stack-red')), findsNothing);

      // Jeton de 500 sur Pair, retiré par appui long.
      await tester.tap(find.byKey(const Key('roulette-chip-500')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('roulette-bet-even')));
      await tester.pump();
      expect(find.byKey(const Key('roulette-stack-even')), findsOneWidget);
      expect(find.text('500 GNF'), findsOneWidget);
      await tester.longPress(find.byKey(const Key('roulette-bet-even')));
      await tester.pump();
      expect(find.byKey(const Key('roulette-stack-even')), findsNothing);
      expect(find.text('0 GNF'), findsOneWidget);
      expect(posted, isEmpty);
    }, () => client);
  });

  testWidgets(
    'erreur serveur : la mise reste sur le tapis et un message s’affiche',
    (tester) async {
      _useTallView(tester);
      final posted = <Map<String, dynamic>>[];
      final client = _client(
        balance: 50000,
        posted: posted,
        onBet: (body) => {
          'success': false,
          'error': 'La roulette est momentanément désactivée',
          'code': 'game_disabled',
        },
      );

      await http.runWithClient(() async {
        await tester.pumpWidget(_app());
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('roulette-bet-red')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('roulette-spin')));
        await tester.pump();
        await tester.pumpAndSettle();

        expect(posted, hasLength(1));
        expect(
          find.text('La roulette est momentanément désactivée'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('roulette-result')), findsNothing);
        expect(find.byKey(const Key('roulette-stack-red')), findsOneWidget);
        expect(find.text('1 000 GNF'), findsOneWidget);
        // Le bouton est réactivé pour permettre de réessayer.
        final button = tester.widget<FilledButton>(
          find.byKey(const Key('roulette-spin')),
        );
        expect(button.onPressed, isNotNull);
      }, () => client);
    },
  );
}
