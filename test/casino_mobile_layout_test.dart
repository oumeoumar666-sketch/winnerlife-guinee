import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/casino/aviator_flight_painter.dart';
import 'package:winnerlife/casino/aviator_screen.dart';
import 'package:winnerlife/casino/roulette_screen.dart';
import 'package:winnerlife/casino/slots_screen.dart';
import 'package:winnerlife/socket_service.dart';
import 'package:winnerlife/theme/app_theme.dart';

/// Format téléphone courant (iPhone 13/14) : c'est la cible principale des
/// joueurs. Les trois écrans de casino doivent y tenir sans défilement pour
/// l'animation et le bouton d'action principal.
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

Map<String, dynamic> _aviatorWaitingState({
  Map<String, dynamic>? myBet,
  int balanceGNF = 50000,
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return {
    'success': true,
    'phase': 'waiting',
    'roundId': 'round-123456',
    'serverTime': now,
    'waitingMs': 8000,
    'crashedMs': 4000,
    'growthPerSecond': 0.12,
    'waitingEndsAt': now + 8000,
    'countdownMs': 8000,
    'flightStartedAt': null,
    'crashedAt': null,
    'multiplierCents': 100,
    'multiplier': 1.0,
    'crashMultiplier': null,
    'seedHash': 'hash_public',
    'seed': null,
    'nextRoundInMs': 0,
    'history': <Map<String, dynamic>>[],
    'playersCount': 0,
    'totalStakedGNF': 0,
    'bets': <Map<String, dynamic>>[],
    'myBet': myBet,
    'balanceGNF': balanceGNF,
  };
}

Map<String, dynamic> _aviatorFlyingState({
  required Map<String, dynamic>? myBet,
  int balanceGNF = 49000,
}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return {
    ..._aviatorWaitingState(myBet: myBet, balanceGNF: balanceGNF),
    'phase': 'flying',
    'waitingEndsAt': null,
    'countdownMs': 0,
    // 4 secondes de vol : l'avion est déjà monté au-dessus de la piste.
    'flightStartedAt': now - 4000,
    'multiplier': 1.6,
    'multiplierCents': 160,
  };
}

void main() {
  setUp(() {
    // Jeton présent pour les en-têtes HTTP, mais userId laissé nul : l'écran
    // Aviator ne tente alors aucune connexion Socket.IO réelle pendant le test.
    ApiService.authToken = 'token_test';
    ApiService.userId = null;
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    SocketService().disconnect();
  });

  group('Aviator sur téléphone', () {
    testWidgets(
      'avion et bouton Décoller visibles sans défilement, pari envoyé au tap',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        Map<String, dynamic>? myBet;

        final client = MockClient((request) async {
          if (request.url.path == '/api/casino/aviator/state') {
            return _json(_aviatorWaitingState(myBet: myBet));
          }
          if (request.url.path == '/api/casino/aviator/bet' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            final amount = (body['amountGNF'] as num).toInt();
            myBet = {
              'id': 'bet_1',
              'userId': 'user_1',
              'roundId': 'round-123456',
              'name': 'Amina Diallo',
              'stakeGNF': amount,
              'status': 'pending',
              'autoCashout': body['autoCashout'],
              'payoutGNF': 0,
            };
            return _json({
              'success': true,
              'bet': myBet,
              'roundId': 'round-123456',
              'newBalanceGNF': 50000 - amount,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const AviatorScreen()));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));

          _expectFullyVisible(
            tester,
            find.byKey(const Key('aviator-flight-card')),
            'carte de vol',
          );
          final takeoff = find.byKey(const Key('aviator-takeoff'));
          _expectFullyVisible(tester, takeoff, 'bouton Décoller');
          _expectFullyVisible(
            tester,
            find.byKey(const Key('aviator-amount-button')),
            'bouton de mise',
          );
          expect(find.text('Décoller · 1 000 GNF'), findsOneWidget);

          // Aucun défilement : le tap part directement du dock fixe.
          await tester.tap(takeoff);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));
          await tester.pump(const Duration(milliseconds: 80));

          expect(posted, hasLength(1));
          expect(posted.single['amountGNF'], 1000);
          expect(posted.single.containsKey('autoCashout'), isFalse);
          expect(find.text('Mise engagée · 1 000 GNF'), findsOneWidget);

          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }, () => client);
      },
    );

    testWidgets('le panneau de réglages de mise s’ouvre depuis le dock', (
      tester,
    ) async {
      _usePhoneView(tester);
      final client = MockClient((request) async {
        if (request.url.path == '/api/casino/aviator/state') {
          return _json(_aviatorWaitingState());
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const AviatorScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        await tester.tap(find.byKey(const Key('aviator-amount-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final sheet = find.byKey(const Key('aviator-settings-sheet'));
        expect(sheet, findsOneWidget);
        expect(find.text('Réglages du vol'), findsOneWidget);
        expect(find.text('Encaissement automatique'), findsOneWidget);
        expect(find.text('Mise automatique à chaque manche'), findsOneWidget);

        final preset = find.descendant(
          of: sheet,
          matching: find.widgetWithText(ChoiceChip, '5 000'),
        );
        expect(preset, findsOneWidget);
        await tester.ensureVisible(preset);
        await tester.pump();
        await tester.tap(preset);
        await tester.pump();

        final done = find.byKey(const Key('aviator-settings-done'));
        await tester.ensureVisible(done);
        await tester.pump();
        await tester.tap(done);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('Décoller · 5 000 GNF'), findsOneWidget);
        _expectFullyVisible(
          tester,
          find.byKey(const Key('aviator-takeoff')),
          'bouton Décoller après réglage',
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    });

    testWidgets('en vol, le bouton du dock propose d’encaisser immédiatement', (
      tester,
    ) async {
      _usePhoneView(tester);
      final posted = <Map<String, dynamic>>[];
      var myBet = <String, dynamic>{
        'id': 'bet_2',
        'userId': 'user_1',
        'roundId': 'round-123456',
        'name': 'Amina Diallo',
        'stakeGNF': 1000,
        'status': 'pending',
        'payoutGNF': 0,
      };

      final client = MockClient((request) async {
        if (request.url.path == '/api/casino/aviator/state') {
          return _json(_aviatorFlyingState(myBet: myBet));
        }
        if (request.url.path == '/api/casino/aviator/cashout' &&
            request.method == 'POST') {
          posted.add({'path': request.url.path});
          myBet = {
            ...myBet,
            'status': 'won',
            'cashoutMultiplier': 1.5,
            'payoutGNF': 1500,
          };
          return _json({
            'success': true,
            'multiplier': 1.5,
            'stakeGNF': 1000,
            'payoutGNF': 1500,
            'newBalanceGNF': 50500,
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const AviatorScreen()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        _expectFullyVisible(
          tester,
          find.byKey(const Key('aviator-flight-card')),
          'carte de vol en plein vol',
        );
        final cashoutButton = find.byKey(const Key('aviator-takeoff'));
        _expectFullyVisible(tester, cashoutButton, 'bouton Encaisser');
        expect(find.textContaining('Encaisser · '), findsOneWidget);

        await tester.tap(cashoutButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));

        expect(posted, hasLength(1));
        expect(posted.single['path'], '/api/casino/aviator/cashout');
        expect(find.text('Gain encaissé'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    });

    test('le peintre de vol gère attente, montée et crash', () {
      final base = AviatorFlightPainter(
        progress: 0.2,
        crashed: false,
        color: AppColors.gold,
        active: true,
        animationMs: 100,
      );
      expect(
        AviatorFlightPainter(
          progress: 0.2,
          crashed: false,
          color: AppColors.gold,
          active: true,
          animationMs: 100,
        ).shouldRepaint(base),
        isFalse,
      );
      expect(
        AviatorFlightPainter(
          progress: 0.45,
          crashed: false,
          color: AppColors.gold,
          active: true,
          animationMs: 100,
        ).shouldRepaint(base),
        isTrue,
      );
    });

    testWidgets('le peintre de vol s’exécute sans erreur dans tous les états', (
      tester,
    ) async {
      Future<void> paint(AviatorFlightPainter painter) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: RepaintBoundary(
                  child: SizedBox(
                    width: 360,
                    height: 300,
                    child: CustomPaint(painter: painter),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await paint(
        AviatorFlightPainter(
          progress: 0,
          crashed: false,
          color: AppColors.gold,
          active: false,
          animationMs: 1000,
        ),
      );
      await paint(
        AviatorFlightPainter(
          progress: 0.1,
          crashed: false,
          color: AppColors.green,
          active: true,
          animationMs: 2400,
        ),
      );
      await paint(
        AviatorFlightPainter(
          progress: 0.6,
          crashed: false,
          color: AppColors.green,
          active: true,
          animationMs: 5200,
        ),
      );
      await paint(
        AviatorFlightPainter(
          progress: 1,
          crashed: true,
          color: AppColors.red,
          active: false,
          animationMs: 7000,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Roulette sur téléphone', () {
    testWidgets(
      'roue, jetons et bouton Lancer visibles sans défilement, tapis défilable',
      (tester) async {
        _usePhoneView(tester);
        ApiService.userId = 'user_1';
        final posted = <Map<String, dynamic>>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/roulette/bet' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            return _json({
              'success': true,
              'game': 'roulette',
              'number': 0,
              'color': 'green',
              'betType': 'number',
              'betValue': 0,
              'multiplier': 0,
              'stakeGNF': 1000,
              'payoutGNF': 0,
              'netGNF': -1000,
              'won': false,
              'bets': [
                {
                  'betType': 'number',
                  'betValue': 0,
                  'multiplier': 0,
                  'stakeGNF': 1000,
                  'payoutGNF': 0,
                  'netGNF': -1000,
                  'won': false,
                },
              ],
              'newBalanceGNF': 49000,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const RouletteScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('roulette-wheel')),
            'roue de la roulette',
          );
          final spin = find.byKey(const Key('roulette-spin'));
          _expectFullyVisible(tester, spin, 'bouton Lancer la roue');
          expect(find.text('Lancer la roue'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('roulette-chip-1000')),
            'jeton 1 000 GNF',
          );

          // Le tapis défile sous la roue ; le zéro est directement accessible.
          final zero = find.byKey(const Key('roulette-number-0'));
          _expectFullyVisible(tester, zero, 'case 0 du tapis');
          await tester.tap(zero);
          await tester.pump();
          expect(find.text('1 000 GNF'), findsOneWidget);

          // Même après un défilement du tapis, roue et bouton restent en place.
          await tester.drag(
            find.byKey(const Key('roulette-table-area')),
            const Offset(0, -260),
          );
          await tester.pumpAndSettle();
          _expectFullyVisible(
            tester,
            find.byKey(const Key('roulette-wheel')),
            'roue toujours visible après défilement',
          );
          _expectFullyVisible(
            tester,
            spin,
            'bouton Lancer toujours visible après défilement',
          );
          // On remonte le tapis pour revoir le résultat après le tour.
          await tester.drag(
            find.byKey(const Key('roulette-table-area')),
            const Offset(0, 400),
          );
          await tester.pumpAndSettle();

          await tester.tap(spin);
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {
            'bets': [
              {'betType': 'number', 'betValue': 0, 'amountGNF': 1000},
            ],
          });
          expect(find.text('Numéro 0 — perdu'), findsOneWidget);
          expect(
            find.byKey(const Key('roulette-winning-badge')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('roulette-history-item-0')),
            findsOneWidget,
          );
        }, () => client);
      },
    );
  });

  group('Machine à sous sur téléphone', () {
    testWidgets(
      'rouleaux et bouton Tourner visibles sans défilement, tour envoyé au tap',
      (tester) async {
        _usePhoneView(tester);
        ApiService.userId = 'user_1';
        final posted = <Map<String, dynamic>>[];

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': 50000});
          }
          if (request.url.path == '/api/casino/slots/spin' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            return _json({
              'success': true,
              'game': 'slots',
              'symbols': [
                {'code': 'sept'},
                {'code': 'sept'},
                {'code': 'sept'},
              ],
              'multiplier': 25,
              'stakeGNF': 5000,
              'payoutGNF': 125000,
              'netGNF': 120000,
              'won': true,
              'newBalanceGNF': 170000,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const SlotsScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('slots-reels')),
            'rouleaux de la machine à sous',
          );
          final spin = find.byKey(const Key('slots-spin'));
          _expectFullyVisible(tester, spin, 'bouton Tourner');
          expect(find.text('Tourner · 1 000 GNF'), findsOneWidget);

          // Le panneau de réglages s'ouvre depuis le dock.
          await tester.tap(find.byKey(const Key('slots-amount-button')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('slots-settings-sheet')), findsOneWidget);
          await tester.tap(find.byKey(const Key('slots-settings-done')));
          await tester.pumpAndSettle();

          // Mise rapide 5 000 GNF depuis le dock, sans défilement.
          final quick = find.byKey(const Key('slots-quick-5000'));
          await tester.tap(quick);
          await tester.pump();
          expect(find.text('Tourner · 5 000 GNF'), findsOneWidget);

          await tester.tap(spin);
          await tester.pump();
          for (var i = 0; i < 22; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single['amountGNF'], 5000);
          expect(find.text('Gagné ×25'), findsOneWidget);
          expect(find.text('Gain : +125 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('slots-reels')),
            'rouleaux toujours visibles après le tour',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('slots-spin')),
            'bouton Tourner réactivé',
          );
        }, () => client);
      },
    );
  });
}
