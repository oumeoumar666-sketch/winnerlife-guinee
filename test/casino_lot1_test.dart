import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/casino/mines_screen.dart';
import 'package:winnerlife/casino/penalty_screen.dart';
import 'package:winnerlife/casino/plinko_screen.dart';
import 'package:winnerlife/casino/wheel_screen.dart';
import 'package:winnerlife/models/public_app_config.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/theme/app_theme.dart';
import 'package:winnerlife/utils/formatters.dart';
import 'package:winnerlife/widgets/game_art.dart';

/// Format téléphone courant (iPhone 13/14) : cible principale des joueurs.
const Size _phone = Size(390, 844);

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void _usePhoneView(WidgetTester tester) {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _expectFullyVisible(WidgetTester tester, Finder finder, String reason) {
  expect(finder, findsOneWidget, reason: reason);
  final rect = tester.getRect(finder);
  expect(rect.top, greaterThanOrEqualTo(0.0), reason: '$reason (haut)');
  expect(rect.left, greaterThanOrEqualTo(0.0), reason: '$reason (gauche)');
  expect(
    rect.bottom,
    lessThanOrEqualTo(_phone.height),
    reason: '$reason (bas)',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(_phone.width),
    reason: '$reason (droite)',
  );
}

Widget _app(Widget home) => MaterialApp(theme: AppTheme.dark(), home: home);

String? _idempotencyKey(http.Request request) =>
    request.headers['idempotency-key'] ?? request.headers['Idempotency-Key'];

const List<List<double>> _plinkoTables = [
  [3.0, 2.0, 1.5, 1.3, 1.0, 0.9, 0.8, 0.9, 1.0, 1.3, 1.5, 2.0, 3.0],
  [25, 10, 4, 2, 1.2, 0.5, 0.33, 0.5, 1.2, 2, 4, 10, 25],
  [160, 22, 8, 2, 0.7, 0.2, 0.2, 0.2, 0.7, 2, 8, 22, 160],
];

const List<double> _wheelSegments = [
  0,
  1.1,
  0,
  1.5,
  0,
  2,
  0,
  1.1,
  0,
  5,
  0,
  1.1,
  0,
  1.5,
  1.1,
  3,
  0,
  1.1,
  0,
  2,
  0,
  1.5,
  0,
  1.1,
];

const List<Map<String, dynamic>> _penaltyZones = [
  {
    'code': 'leftLow',
    'label': 'Bas gauche',
    'multiplier': 1.2,
    'keeperWeight': 20,
  },
  {
    'code': 'centerLow',
    'label': 'Bas centre',
    'multiplier': 1.26,
    'keeperWeight': 24,
  },
  {
    'code': 'rightLow',
    'label': 'Bas droit',
    'multiplier': 1.2,
    'keeperWeight': 20,
  },
  {
    'code': 'leftHigh',
    'label': 'Haut gauche',
    'multiplier': 1.09,
    'keeperWeight': 12,
  },
  {
    'code': 'centerHigh',
    'label': 'Haut centre',
    'multiplier': 1.09,
    'keeperWeight': 12,
  },
  {
    'code': 'rightHigh',
    'label': 'Haut droit',
    'multiplier': 1.09,
    'keeperWeight': 12,
  },
];

Map<String, dynamic> _casinoConfig() => {
  'success': true,
  'minBetGNF': 100,
  'maxBetGNF': 500000,
  'mines': {
    'gridSize': 25,
    'minMines': 1,
    'maxMines': 24,
    'rtpPercent': 97,
  },
  'plinko': {
    'rows': 12,
    'risks': {
      'low': _plinkoTables[0],
      'medium': _plinkoTables[1],
      'high': _plinkoTables[2],
    },
  },
  'wheel': {'segments': _wheelSegments},
  'penalty': {'zones': _penaltyZones},
};

Map<String, dynamic> _minesRound({
  String roundId = 'round_m1',
  required String status,
  int stakeGNF = 1000,
  int mines = 5,
  List<int> pickedCells = const [],
  Map<String, dynamic>? lastReveal,
  int? newBalanceGNF,
  List<int>? minePositions,
  int? payoutGNF,
  int? netGNF,
}) {
  final picks = pickedCells.length;
  const multipliers = [1.0, 1.1, 1.25, 1.44];
  final doubled = picks < multipliers.length ? multipliers[picks] : 1.44;
  final multiplier = status == 'lost' ? 1.0 : doubled;
  final next = status == 'active' && picks + 1 < multipliers.length
      ? multipliers[picks + 1]
      : null;
  final active = status == 'active';
  final won = status == 'won';
  final payout = payoutGNF ?? (won ? (stakeGNF * multiplier).round() : 0);
  final payload = <String, dynamic>{
    'success': true,
    'game': 'mines',
    'roundId': roundId,
    'status': status,
    'stakeGNF': stakeGNF,
    'mines': mines,
    'gridSize': 25,
    'pickedCells': pickedCells,
    'lastReveal': lastReveal,
    'multiplier': multiplier,
    'nextMultiplier': next,
    'currentPayoutGNF': active
        ? (stakeGNF * multiplier).round()
        : (won ? payout : 0),
    'nextPayoutGNF': next == null ? 0 : (stakeGNF * next).round(),
    'payoutGNF': won ? payout : 0,
    'netGNF': won ? payout - stakeGNF : (status == 'lost' ? -stakeGNF : 0),
    'won': won,
    'newBalanceGNF': newBalanceGNF ?? 50000,
    'duplicated': false,
    'transaction': null,
  };
  if (status == 'lost') {
    payload['minePositions'] = minePositions ?? const <int>[];
  }
  return payload;
}

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
  });

  test('config publique, libellés, routes et univers couvrent le lot 1', () {
    for (final key in ['mines', 'plinko', 'wheel', 'penalty']) {
      expect(PublicAppConfig.gameKeys, contains(key));
    }
    final parsed = PublicAppConfig.fromResponse({
      'success': true,
      'games': const {
        'chess': true,
        'roulette': true,
        'slots': true,
        'aviator': true,
        'mines': false,
        'plinko': true,
        'wheel': false,
        'penalty': true,
        'football': true,
        'tournaments': true,
      },
    });
    expect(parsed.isGameEnabled('mines'), isFalse);
    expect(parsed.isGameEnabled('plinko'), isTrue);
    expect(parsed.isGameEnabled('wheel'), isFalse);
    expect(parsed.isGameEnabled('penalty'), isTrue);
    expect(parsed.allGamesDisabled, isFalse);
    expect(
      PublicAppConfig.fromResponse({
        'success': true,
        'games': {for (final key in PublicAppConfig.gameKeys) key: false},
      }).allGamesDisabled,
      isTrue,
    );

    expect(gameLabel('mines'), 'Mines');
    expect(gameLabel('plinko'), 'Plinko');
    expect(gameLabel('wheel'), 'Roue de la fortune');
    expect(gameLabel('penalty'), 'Penalty Kick');

    final ids = gameUniverses.map((game) => game.id).toList();
    for (final id in ['mines', 'plinko', 'wheel', 'penalty']) {
      expect(ids, contains(id));
    }
    for (final route in [
      AppRoutes.mines,
      AppRoutes.plinko,
      AppRoutes.wheel,
      AppRoutes.penalty,
    ]) {
      final page = AppRouter.onGenerateRoute(RouteSettings(name: route));
      expect(page, isA<MaterialPageRoute<dynamic>>(), reason: route);
    }
  });

  group('Plinko sur téléphone', () {
    testWidgets(
      'planche et bouton Lancer visibles sans défilement, risque et tirage serveur',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/config') {
            return _json(_casinoConfig());
          }
          if (request.url.path == '/api/casino/plinko/drop' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final amount = (body['amountGNF'] as num).toInt();
            final risk = '${body['risk']}';
            if (risk == 'high') {
              return _json({
                'success': true,
                'game': 'plinko',
                'risk': risk,
                'rows': 12,
                'path': List<int>.filled(12, 0),
                'bucketIndex': 0,
                'multiplier': 160,
                'multipliers': _plinkoTables[2],
                'stakeGNF': amount,
                'payoutGNF': amount * 160,
                'netGNF': amount * 159,
                'won': true,
                'newBalanceGNF': 50000 - amount + amount * 160,
                'duplicated': false,
                'transaction': null,
              });
            }
            return _json({
              'success': true,
              'game': 'plinko',
              'risk': risk,
              'rows': 12,
              'path': const [1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0],
              'bucketIndex': 6,
              'multiplier': 0.33,
              'multipliers': _plinkoTables[1],
              'stakeGNF': amount,
              'payoutGNF': 330,
              'netGNF': 330 - amount,
              'won': false,
              'newBalanceGNF': 50000 - amount + 330,
              'duplicated': false,
              'transaction': null,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const PlinkoScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('plinko-board')),
            'planche Plinko',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('plinko-drop')),
            'bouton Lancer',
          );
          expect(find.text('Lancer · 1 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('plinko-risk-high')),
            'sélecteur de risque',
          );

          // Le panneau de réglages s'ouvre depuis le dock.
          await tester.tap(find.byKey(const Key('plinko-amount-button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('plinko-settings-sheet')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('plinko-settings-done')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('plinko-risk-high')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('plinko-drop')));
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {'amountGNF': 1000, 'risk': 'high'});
          expect(keys.single, isNotNull);
          expect(keys.single, isNotEmpty);
          expect(find.byKey(const Key('plinko-result')), findsOneWidget);
          expect(find.text('Gain ×160'), findsOneWidget);
          expect(find.text('Gain : +160 000 GNF'), findsOneWidget);
          expect(find.text('209 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('plinko-board')),
            'planche toujours visible après le lancer',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('plinko-drop')),
            'bouton Lancer réactivé',
          );
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );
  });

  group('Roue de la fortune sur téléphone', () {
    testWidgets(
      'roue et bouton Tourner visibles sans défilement, tour envoyé au tap',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/config') {
            return _json(_casinoConfig());
          }
          if (request.url.path == '/api/casino/wheel/spin' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final amount = (body['amountGNF'] as num).toInt();
            return _json({
              'success': true,
              'game': 'wheel',
              'index': 9,
              'segmentCount': 24,
              'multiplier': 5,
              'stakeGNF': amount,
              'payoutGNF': amount * 5,
              'netGNF': amount * 4,
              'won': true,
              'newBalanceGNF': 50000 + amount * 4,
              'duplicated': false,
              'transaction': null,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const WheelScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('wheel-board')),
            'roue de la fortune',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('wheel-spin')),
            'bouton Tourner',
          );
          expect(find.text('Tourner · 1 000 GNF'), findsOneWidget);

          await tester.tap(find.byKey(const Key('wheel-amount-button')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('wheel-settings-sheet')), findsOneWidget);
          await tester.tap(find.byKey(const Key('wheel-settings-done')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('wheel-quick-5000')));
          await tester.pump();
          expect(find.text('Tourner · 5 000 GNF'), findsOneWidget);

          await tester.tap(find.byKey(const Key('wheel-spin')));
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {'amountGNF': 5000});
          expect(keys.single, isNotNull);
          expect(find.byKey(const Key('wheel-result')), findsOneWidget);
          expect(find.text('Gain ×5'), findsOneWidget);
          expect(find.text('Gain : +25 000 GNF'), findsOneWidget);
          expect(find.text('70 000 GNF'), findsOneWidget);
          expect(find.text('×5'), findsWidgets);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('wheel-board')),
            'roue toujours visible après le tour',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('wheel-spin')),
            'bouton Tourner réactivé',
          );
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );
  });

  group('Penalty Kick sur téléphone', () {
    testWidgets(
      'but, zones et bouton Tirer visibles sans défilement, zone envoyée au serveur',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/config') {
            return _json(_casinoConfig());
          }
          if (request.url.path == '/api/casino/penalty/kick' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final amount = (body['amountGNF'] as num).toInt();
            final zone = '${body['zone']}';
            final scored = zone == 'leftHigh';
            return _json({
              'success': true,
              'game': 'penalty',
              'zone': zone,
              'zoneLabel': scored ? 'Haut gauche' : 'Bas centre',
              'keeperZone': scored ? 'rightLow' : 'centerLow',
              'keeperLabel': scored ? 'Bas droit' : 'Bas centre',
              'saved': !scored,
              'goal': scored,
              'multiplier': scored ? 1.09 : 0,
              'stakeGNF': amount,
              'payoutGNF': scored ? 1090 : 0,
              'netGNF': scored ? 90 : -amount,
              'won': scored,
              'newBalanceGNF': scored ? 50090 : 49000,
              'duplicated': false,
              'transaction': null,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const PenaltyScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('penalty-goal')),
            'but de Penalty Kick',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('penalty-kick')),
            'bouton Tirer',
          );
          expect(find.text('Tirer · 1 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('penalty-zone-leftHigh')),
            'zone Haut gauche',
          );

          await tester.tap(find.byKey(const Key('penalty-amount-button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('penalty-settings-sheet')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('penalty-settings-done')));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('penalty-zone-leftHigh')));
          await tester.pump();
          expect(
            find.text('Zone : Haut gauche • gain ×1,09'),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('penalty-kick')));
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {'amountGNF': 1000, 'zone': 'leftHigh'});
          expect(keys.single, isNotNull);
          expect(find.text('BUT !'), findsOneWidget);
          expect(find.byKey(const Key('penalty-result')), findsOneWidget);
          expect(find.text('But ! Gain ×1,09'), findsOneWidget);
          expect(find.text('50 090 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('penalty-goal')),
            'but toujours visible après le tir',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('penalty-kick')),
            'bouton Tirer réactivé',
          );
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );
  });

  group('Mines sur téléphone', () {
    testWidgets(
      'grille et bouton Jouer visibles sans défilement, manche complète start/révélation/encaissement puis perte',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];
        var startCount = 0;
        var activeRound = 'round_m1';

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/config') {
            return _json(_casinoConfig());
          }
          if (request.url.path == '/api/casino/mines/active') {
            return _json({
              'success': true,
              'round': null,
              'balanceGNF': 50000,
            });
          }
          if (request.url.path == '/api/casino/mines/start' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            startCount += 1;
            activeRound = startCount == 1 ? 'round_m1' : 'round_m2';
            final mines = (body['mines'] as num).toInt();
            final stake = (body['amountGNF'] as num).toInt();
            return _json(
              _minesRound(
                roundId: activeRound,
                status: 'active',
                stakeGNF: stake,
                mines: mines,
                newBalanceGNF: startCount == 1 ? 49000 : 49100,
              ),
            );
          }
          if (request.url.path == '/api/casino/mines/reveal' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final cell = (body['cell'] as num).toInt();
            if (activeRound == 'round_m1' && cell == 0) {
              return _json(
                _minesRound(
                  roundId: 'round_m1',
                  status: 'active',
                  mines: 5,
                  pickedCells: const [0],
                  lastReveal: const {'cell': 0, 'hitMine': false},
                  newBalanceGNF: 49000,
                ),
              );
            }
            return _json(
              _minesRound(
                roundId: activeRound,
                status: 'lost',
                mines: 5,
                pickedCells: const [],
                lastReveal: {'cell': cell, 'hitMine': true},
                minePositions: const [7, 9, 11, 13, 15],
                newBalanceGNF: 49100,
              ),
            );
          }
          if (request.url.path == '/api/casino/mines/cashout' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            return _json(
              _minesRound(
                roundId: 'round_m1',
                status: 'won',
                mines: 5,
                pickedCells: const [0],
                lastReveal: const {'cell': 0, 'hitMine': false},
                payoutGNF: 1100,
                netGNF: 100,
                newBalanceGNF: 50100,
              ),
            );
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const MinesScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-board')),
            'grille de Mines',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-start')),
            'bouton Jouer',
          );
          expect(find.text('Jouer · 1 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-cell-0')),
            'première case de la grille',
          );
          expect(find.byKey(const Key('mines-help')), findsOneWidget);

          // Réglages : nombre de mines et mise.
          await tester.tap(find.byKey(const Key('mines-amount-button')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('mines-settings-sheet')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('mines-preset-5')));
          await tester.pumpAndSettle();
          expect(find.text('5 mines • 20 cases sûres'), findsOneWidget);
          await tester.tap(find.byKey(const Key('mines-settings-done')));
          await tester.pumpAndSettle();

          // Ouverture de la manche.
          await tester.tap(find.byKey(const Key('mines-start')));
          await tester.pump();
          await tester.pumpAndSettle();
          expect(posted, hasLength(1));
          expect(posted.last, {'amountGNF': 1000, 'mines': 5});
          expect(keys.last, isNotNull);
          expect(find.text('×1 • 0 cases'), findsOneWidget);
          expect(find.text('Choisissez une case'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const Key('mines-cashout')),
                )
                .onPressed,
            isNull,
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-board')),
            'grille visible pendant la manche',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-cashout')),
            'bouton Encaisser visible sans défilement',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-cell-0')),
            'case à révéler visible',
          );

          // Révélation d'une case sûre décidée par le serveur.
          await tester.tap(find.byKey(const Key('mines-cell-0')));
          await tester.pump();
          await tester.pumpAndSettle();
          expect(posted.last, {'roundId': 'round_m1', 'cell': 0});
          expect(find.text('×1,1 • 1 case'), findsOneWidget);
          expect(find.text('Encaisser · +1 100 GNF'), findsOneWidget);
          expect(find.byKey(const Key('mines-progress')), findsOneWidget);

          // Encaissement du gain courant.
          await tester.tap(find.byKey(const Key('mines-cashout')));
          await tester.pump();
          await tester.pumpAndSettle();
          expect(posted.last, {'roundId': 'round_m1'});
          expect(find.byKey(const Key('mines-result')), findsOneWidget);
          expect(find.text('Gain encaissé ×1,1'), findsOneWidget);
          expect(find.text('Gain : +1 100 GNF'), findsOneWidget);
          expect(find.text('50 100 GNF'), findsOneWidget);
          expect(find.text('Jouer · 1 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-start')),
            'bouton Jouer de retour après encaissement',
          );

          // Deuxième manche : une mine est touchée, les mines sont révélées.
          await tester.tap(find.byKey(const Key('mines-start')));
          await tester.pump();
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('mines-cell-7')));
          await tester.pump();
          await tester.pumpAndSettle();
          expect(posted.last, {'roundId': 'round_m2', 'cell': 7});
          expect(find.text('Mine touchée'), findsOneWidget);
          expect(find.text('Mine touchée !'), findsOneWidget);
          expect(
            find.text(
              'La case 8 cachait une mine. Les 5 mines sont maintenant '
              'visibles.',
            ),
            findsOneWidget,
          );
          expect(find.text('Jouer · 1 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-board')),
            'grille avec les mines révélées',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-start')),
            'bouton Jouer après la perte',
          );
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );

    testWidgets(
      'une manche active est restaurée au démarrage puis encaissée',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 48000});
          }
          if (request.url.path == '/api/casino/config') {
            return _json(_casinoConfig());
          }
          if (request.url.path == '/api/casino/mines/active') {
            return _json({
              'success': true,
              'round': _minesRound(
                roundId: 'round_r',
                status: 'active',
                stakeGNF: 2000,
                mines: 3,
                pickedCells: const [2],
                lastReveal: const {'cell': 2, 'hitMine': false},
                newBalanceGNF: 48000,
              ),
              'balanceGNF': 48000,
            });
          }
          if (request.url.path == '/api/casino/mines/cashout' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            return _json(
              _minesRound(
                roundId: 'round_r',
                status: 'won',
                stakeGNF: 2000,
                mines: 3,
                pickedCells: const [2],
                lastReveal: const {'cell': 2, 'hitMine': false},
                payoutGNF: 2200,
                netGNF: 200,
                newBalanceGNF: 50200,
              ),
            );
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const MinesScreen()));
          await tester.pumpAndSettle();

          expect(find.text('×1,1 • 1 case'), findsOneWidget);
          expect(find.text('Encaisser · +2 200 GNF'), findsOneWidget);
          expect(find.byKey(const Key('mines-progress')), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-cashout')),
            'bouton Encaisser de la manche restaurée',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('mines-cell-2')),
            'case déjà révélée visible',
          );

          await tester.tap(find.byKey(const Key('mines-cashout')));
          await tester.pump();
          await tester.pumpAndSettle();
          expect(posted, hasLength(1));
          expect(posted.single, {'roundId': 'round_r'});
          expect(keys.single, isNotNull);
          expect(find.text('Gain encaissé ×1,1'), findsOneWidget);
          expect(find.text('Gain : +2 200 GNF'), findsOneWidget);
          expect(find.text('50 200 GNF'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }, () => client);
      },
    );
  });
}
