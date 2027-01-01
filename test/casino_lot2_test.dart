import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/casino/jackpot_screen.dart';
import 'package:winnerlife/casino/loto_screen.dart';
import 'package:winnerlife/casino/virtual_screen.dart';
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

Map<String, dynamic> _virtualConfig() => {
  'bettingSeconds': 120,
  'liveSeconds': 60,
  'roundSeconds': 180,
  'minBetGNF': 100,
  'maxBetGNF': 500000,
  'selections': ['home', 'draw', 'away'],
  'teams': const [
    {'id': 'conakry', 'name': 'Conakry FC', 'short': 'CON', 'strength': 82},
    {'id': 'labe', 'name': 'Labé United', 'short': 'LAB', 'strength': 76},
    {'id': 'kankan', 'name': 'Kankan SC', 'short': 'KAN', 'strength': 74},
    {'id': 'kindia', 'name': 'Kindia Athletic', 'short': 'KIN', 'strength': 71},
    {'id': 'nzerekore', 'name': 'Nzérékoré FC', 'short': 'NZE', 'strength': 68},
    {'id': 'boke', 'name': 'Boké Rangers', 'short': 'BOK', 'strength': 66},
    {'id': 'mamou', 'name': 'Mamou City', 'short': 'MAM', 'strength': 64},
    {'id': 'faranah', 'name': 'Faranah Stars', 'short': 'FAR', 'strength': 61},
  ],
};

Map<String, dynamic> _virtualState({
  String phase = 'open',
  int? balanceGNF,
  List<Map<String, dynamic>> bets = const [],
}) {
  final now = DateTime.now().toUtc();
  final live = phase != 'open';
  final finished = phase == 'finished';
  final minute = live ? (finished ? 90 : 34) : 0;
  final maxSeconds = live ? 60 : 120;
  final matches = <Map<String, dynamic>>[
    {
      'id': 'vm_7_1',
      'position': 0,
      'homeTeam': 'Conakry FC',
      'awayTeam': 'Labé United',
      'homeOddsMilli': 1850,
      'drawOddsMilli': 3400,
      'awayOddsMilli': 4100,
      'phase': phase,
      'minute': minute,
      'status': finished
          ? 'finished'
          : live
          ? 'live'
          : 'scheduled',
      'homeScore': live ? 1 : 0,
      'awayScore': 0,
      'events': live
          ? const [
              {'minute': 12, 'side': 'home'},
            ]
          : const [],
      'finalHomeGoals': finished ? 1 : null,
      'finalAwayGoals': finished ? 0 : null,
    },
    {
      'id': 'vm_7_2',
      'position': 1,
      'homeTeam': 'Kankan SC',
      'awayTeam': 'Kindia Athletic',
      'homeOddsMilli': 2100,
      'drawOddsMilli': 3150,
      'awayOddsMilli': 3300,
      'phase': phase,
      'minute': minute,
      'status': finished
          ? 'finished'
          : live
          ? 'live'
          : 'scheduled',
      'homeScore': 0,
      'awayScore': 0,
      'events': const [],
      'finalHomeGoals': finished ? 0 : null,
      'finalAwayGoals': finished ? 0 : null,
    },
  ];
  return {
    'success': true,
    'config': _virtualConfig(),
    'round': {
      'id': 'vr_7',
      'number': 7,
      'phase': phase,
      'createdAt': now
          .subtract(const Duration(seconds: 30))
          .toIso8601String(),
      'startsAt': now
          .add(Duration(seconds: live ? -24 : 90))
          .toIso8601String(),
      'endsAt': now
          .add(Duration(seconds: finished ? -50 : maxSeconds - (live ? 24 : 0)))
          .toIso8601String(),
      'minute': minute,
      'serverNow': now.toIso8601String(),
      'matches': matches,
    },
    'standings': const [
      {
        'team': 'Conakry FC',
        'played': 30,
        'won': 18,
        'drawn': 7,
        'lost': 5,
        'goalsFor': 52,
        'goalsAgainst': 28,
        'goalDifference': 24,
        'points': 61,
      },
      {
        'team': 'Labé United',
        'played': 30,
        'won': 15,
        'drawn': 8,
        'lost': 7,
        'goalsFor': 44,
        'goalsAgainst': 33,
        'goalDifference': 11,
        'points': 53,
      },
    ],
    'bets': bets,
    'balanceGNF': balanceGNF ?? 50000,
  };
}

Map<String, dynamic> _lotoConfig() => {
  'drawHoursUtc': [12, 20],
  'numbersMin': 1,
  'numbersMax': 36,
  'pickCount': 5,
  'minTicketGNF': 100,
  'maxTicketGNF': 500,
  'prizePoolPercent': 50,
  'tiers': const [
    {'matches': 5, 'sharePercent': 60},
    {'matches': 4, 'sharePercent': 25},
    {'matches': 3, 'sharePercent': 15},
  ],
  'verification':
      'Empreinte SHA-256 de la graine publiée avant le tirage ; graine et '
      'numéros publiés après.',
};

final String _hashA = List.filled(64, 'a').join();
final String _hashB = List.filled(64, 'b').join();
final String _seedC = List.filled(64, 'c').join();

Map<String, dynamic> _lotoUpcoming({
  int salesGNF = 20000,
  int ticketsCount = 40,
  int prizePoolGNF = 15000,
}) => {
  'id': 'ld_2',
  'scheduledAt': '2026-12-31T20:00:00.000Z',
  'status': 'open',
  'drawnAt': null,
  'seedHash': _hashA,
  'seed': null,
  'numbers': null,
  'carryInGNF': 5000,
  'salesGNF': salesGNF,
  'ticketsCount': ticketsCount,
  'prizePoolGNF': prizePoolGNF,
  'paidGNF': 0,
  'carryOutGNF': 0,
  'tiers': null,
};

Map<String, dynamic> _lotoDrawn() => {
  'id': 'ld_1',
  'scheduledAt': '2026-12-31T12:00:00.000Z',
  'status': 'drawn',
  'drawnAt': '2026-12-31T12:00:05.000Z',
  'seedHash': _hashB,
  'seed': _seedC,
  'numbers': [3, 9, 17, 24, 35],
  'carryInGNF': 0,
  'salesGNF': 50000,
  'ticketsCount': null,
  'prizePoolGNF': 25000,
  'paidGNF': 24000,
  'carryOutGNF': 1000,
  'tiers': const [
    {'matches': 5, 'winners': 0, 'prizePerTicketGNF': 0},
    {'matches': 4, 'winners': 1, 'prizePerTicketGNF': 6000},
    {'matches': 3, 'winners': 2, 'prizePerTicketGNF': 1800},
  ],
};

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
  });

  test('config publique, libellés, routes et univers couvrent le lot 2', () {
    for (final key in ['virtual', 'loto', 'jackpot']) {
      expect(PublicAppConfig.gameKeys, contains(key));
    }
    expect(PublicAppConfig.gameKeys, hasLength(15));

    final parsed = PublicAppConfig.fromResponse({
      'success': true,
      'games': const {
        'chess': true,
        'roulette': true,
        'slots': true,
        'aviator': true,
        'mines': true,
        'plinko': true,
        'wheel': true,
        'penalty': true,
        'virtual': false,
        'loto': true,
        'jackpot': false,
        'football': true,
        'tournaments': true,
        'challenges': false,
        'pronostics': true,
      },
    });
    expect(parsed.isGameEnabled('virtual'), isFalse);
    expect(parsed.isGameEnabled('loto'), isTrue);
    expect(parsed.isGameEnabled('jackpot'), isFalse);
    expect(parsed.isGameEnabled('football'), isTrue);
    expect(parsed.isGameEnabled('challenges'), isFalse);
    expect(parsed.isGameEnabled('pronostics'), isTrue);
    expect(parsed.allGamesDisabled, isFalse);
    expect(
      PublicAppConfig.fromResponse({
        'success': true,
        'games': {for (final key in PublicAppConfig.gameKeys) key: false},
      }).allGamesDisabled,
      isTrue,
    );

    expect(gameLabel('virtual'), 'Ligue WinnerLife');
    expect(gameLabel('loto'), 'Loto / Tombola');
    expect(gameLabel('jackpot'), 'Jackpot progressif');
    expect(transactionKindLabel('jackpot'), 'Gain jackpot');

    final ids = gameUniverses.map((game) => game.id).toList();
    for (final id in ['virtual', 'loto', 'jackpot']) {
      expect(ids, contains(id));
    }
    for (final route in [AppRoutes.virtual, AppRoutes.loto, AppRoutes.jackpot]) {
      final page = AppRouter.onGenerateRoute(RouteSettings(name: route));
      expect(page, isA<MaterialPageRoute<dynamic>>(), reason: route);
    }
  });

  group('Ligue WinnerLife sur téléphone', () {
    testWidgets(
      'journée, cotes et bouton Parier visibles sans défilement, pari et jackpot',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];
        var balance = 50000;

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': balance});
          }
          if (request.url.path == '/api/casino/virtual/state') {
            return _json(_virtualState(balanceGNF: balance));
          }
          if (request.url.path == '/api/casino/virtual/bet' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final amount = (body['amountGNF'] as num).toInt();
            final selection = '${body['selection']}';
            balance = 50000 - amount + 15000;
            return _json({
              'success': true,
              'duplicated': false,
              'bet': {
                'id': 'vb_1',
                'roundId': body['roundId'],
                'roundNumber': 7,
                'matchId': body['matchId'],
                'homeTeam': 'Conakry FC',
                'awayTeam': 'Labé United',
                'selection': selection,
                'selectionLabel': 'Domicile',
                'oddsMilli': 1850,
                'odds': 1.85,
                'stakeGNF': amount,
                'status': 'pending',
                'payoutGNF': 0,
                'netGNF': 0,
                'jackpot': {
                  'contributionGNF': (amount * 4) ~/ 100,
                  'won': true,
                  'prizeGNF': 15000,
                  'poolGNF': 10000,
                },
                'createdAt': DateTime.now().toUtc().toIso8601String(),
                'settledAt': null,
              },
              'newBalanceGNF': balance,
              'transaction': null,
              'jackpot': {
                'contributionGNF': (amount * 4) ~/ 100,
                'won': true,
                'prizeGNF': 15000,
                'poolGNF': 10000,
              },
              'jackpotTransaction': null,
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const VirtualScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('virtual-round-card')),
            'carte de la journée',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('virtual-match-vm_7_1')),
            'premier match virtuel',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('virtual-place-bet')),
            'bouton Parier',
          );
          expect(find.text('Journée 7 • Paris ouverts'), findsOneWidget);
          expect(find.text('Parier · 1 000 GNF'), findsOneWidget);
          expect(find.text('1,85'), findsWidgets);

          await tester.tap(find.byKey(const Key('virtual-pick-vm_7_1-home')));
          await tester.pump();
          expect(
            find.textContaining('Domicile (1) • Conakry FC – Labé United'),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('virtual-place-bet')));
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {
            'roundId': 'vr_7',
            'matchId': 'vm_7_1',
            'selection': 'home',
            'amountGNF': 1000,
          });
          expect(keys.single, isNotNull);
          expect(find.byKey(const Key('virtual-result')), findsOneWidget);
          expect(
            find.text('Pari enregistré • Domicile (1)'),
            findsOneWidget,
          );
          expect(
            find.text('🎉 Jackpot remporté : +15 000 GNF !'),
            findsOneWidget,
          );
          expect(find.text('64 000 GNF'), findsOneWidget);
          _expectFullyVisible(
            tester,
            find.byKey(const Key('virtual-place-bet')),
            'bouton Parier réactivé',
          );
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }, () => client);
      },
    );

    testWidgets('journée en direct : paris fermés et buts révélés', (
      tester,
    ) async {
      _usePhoneView(tester);
      final client = MockClient((request) async {
        if (request.url.path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
        }
        if (request.url.path == '/api/casino/virtual/state') {
          return _json(_virtualState(phase: 'live'));
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VirtualScreen()));
        await tester.pumpAndSettle();

        expect(find.textContaining('En direct'), findsOneWidget);
        expect(
          find.byKey(const Key('virtual-score-vm_7_1')),
          findsOneWidget,
        );
        expect(find.text('1 - 0'), findsOneWidget);
        expect(find.textContaining('⚽ 12’ Conakry FC'), findsOneWidget);
        expect(find.text('Paris fermés'), findsOneWidget);
        final button = tester.widget<FilledButton>(
          find.byKey(const Key('virtual-place-bet')),
        );
        expect(button.onPressed, isNull);
        expect(
          find.text('Paris fermés : matchs en direct.'),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    });
  });

  group('Loto / Tombola sur téléphone', () {
    testWidgets(
      'grille et bouton Jouer visibles sans défilement, achat idempotent et vérification',
      (tester) async {
        _usePhoneView(tester);
        final posted = <Map<String, dynamic>>[];
        final keys = <String?>[];
        final tickets = <Map<String, dynamic>>[];
        var balance = 50000;
        var verifyCalls = 0;

        final client = MockClient((request) async {
          if (request.url.path == '/api/wallet/user_1') {
            return _json({'success': true, 'balanceGNF': balance});
          }
          if (request.url.path == '/api/casino/loto/state') {
            return _json({
              'success': true,
              'config': _lotoConfig(),
              'upcoming': _lotoUpcoming(),
              'recent': [_lotoDrawn()],
            });
          }
          if (request.url.path == '/api/casino/loto/tickets/mine') {
            return _json({
              'success': true,
              'tickets': tickets,
              'balanceGNF': balance,
            });
          }
          if (request.url.path == '/api/casino/loto/tickets' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            posted.add(body);
            keys.add(_idempotencyKey(request));
            final amount = (body['amountGNF'] as num).toInt();
            final numbers = (body['numbers'] as List)
                .map((value) => (value as num).toInt())
                .toList();
            balance -= amount;
            final draw = _lotoUpcoming(
              salesGNF: 20000 + amount,
              ticketsCount: 41,
              prizePoolGNF: 15000 + amount ~/ 2,
            );
            final ticket = {
              'id': 'lt_1',
              'drawId': 'ld_2',
              'numbers': numbers,
              'stakeGNF': amount,
              'status': 'pending',
              'matches': 0,
              'prizeGNF': 0,
              'createdAt': DateTime.now().toUtc().toIso8601String(),
              'settledAt': null,
              'draw': draw,
            };
            tickets.insert(0, ticket);
            return _json({
              'success': true,
              'duplicated': false,
              'ticket': ticket,
              'draw': draw,
              'newBalanceGNF': balance,
              'transaction': null,
            });
          }
          if (request.url.path == '/api/casino/loto/draws/ld_1/verify') {
            verifyCalls += 1;
            return _json({
              'success': true,
              'drawId': 'ld_1',
              'drawnAt': '2026-12-31T12:00:05.000Z',
              'seed': _seedC,
              'seedHash': _hashB,
              'numbers': const [3, 9, 17, 24, 35],
              'valid': true,
              'draw': _lotoDrawn(),
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const LotoScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('loto-upcoming-card')),
            'prochain tirage',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('loto-number-1')),
            'première case de la grille',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('loto-buy')),
            'bouton Jouer',
          );
          expect(find.text('Prochain tirage'), findsOneWidget);
          expect(find.byKey(const Key('loto-seed-hash')), findsOneWidget);
          expect(find.text('5/5'), findsNothing);
          expect(find.text('0/5'), findsOneWidget);

          // Sans les 5 numéros, l'achat est refusé côté client.
          await tester.tap(find.byKey(const Key('loto-buy')));
          await tester.pump();
          expect(
            find.text('Choisissez 5 numéros : 0/5 sélectionnés.'),
            findsOneWidget,
          );
          // Laisse la collation disparaître (entrée, minuterie de 4 s, sortie).
          await tester.pump(const Duration(seconds: 5));
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('loto-stake-200')));
          await tester.pump();
          expect(find.text('Jouer · 200 GNF'), findsOneWidget);

          for (final value in [5, 1, 4, 2, 3]) {
            await tester.tap(find.byKey(Key('loto-number-$value')));
            await tester.pump();
          }
          expect(find.text('5/5'), findsOneWidget);
          expect(posted, isEmpty);

          await tester.tap(find.byKey(const Key('loto-buy')));
          await tester.pump();
          await tester.pumpAndSettle();

          expect(posted, hasLength(1));
          expect(posted.single, {
            'numbers': [1, 2, 3, 4, 5],
            'amountGNF': 200,
          });
          expect(keys.single, isNotNull);
          expect(find.byKey(const Key('loto-ticket-result')), findsOneWidget);
          expect(find.text('Ticket enregistré • 200 GNF'), findsOneWidget);
          expect(find.text('0/5'), findsOneWidget);

          // Le tirage passé se vérifie publiquement.
          final verifyButton = find.byKey(const Key('loto-verify-ld_1'));
          await tester.dragUntilVisible(
            verifyButton,
            find.byKey(const Key('loto-scroll')),
            const Offset(0, -160),
          );
          await tester.pumpAndSettle();
          await tester.tap(verifyButton);
          await tester.pump();
          await tester.pumpAndSettle();
          expect(verifyCalls, 1);
          final verifyResult = find.byKey(
            const Key('loto-verify-result-ld_1'),
          );
          await tester.dragUntilVisible(
            verifyResult,
            find.byKey(const Key('loto-scroll')),
            const Offset(0, -80),
          );
          expect(
            find.text(
              '✓ Tirage vérifié : les numéros découlent bien de la graine '
              'et de l’empreinte publiée.',
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }, () => client);
      },
    );
  });

  group('Jackpot progressif sur téléphone', () {
    testWidgets(
      'cagnotte, règles, jeux éligibles et gagnants récents affichés',
      (tester) async {
        _usePhoneView(tester);
        final client = MockClient((request) async {
          if (request.url.path == '/api/casino/jackpot') {
            return _json({
              'success': true,
              'contributionPercent': 4,
              'seedGNF': 10000,
              'chanceOneIn': 2000,
              'eligibleGames': const [
                'roulette',
                'slots',
                'plinko',
                'wheel',
                'penalty',
                'mines',
                'aviator',
                'virtual',
              ],
              'poolGNF': 125000,
              'updatedAt': '2026-12-31T10:15:00.000Z',
              'winners': const [
                {
                  'name': 'K. Diallo',
                  'game': 'mines',
                  'gameLabel': 'Mines',
                  'prizeGNF': 125000,
                  'createdAt': '2026-12-30T21:04:00.000Z',
                },
                {
                  'name': 'A. Camara',
                  'game': 'virtual',
                  'gameLabel': 'Ligue WinnerLife',
                  'prizeGNF': 84500,
                  'createdAt': '2026-12-29T18:42:00.000Z',
                },
              ],
            });
          }
          return _json({
            'success': false,
            'error': 'Route inconnue',
          }, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(_app(const JackpotScreen()));
          await tester.pumpAndSettle();

          _expectFullyVisible(
            tester,
            find.byKey(const Key('jackpot-hero')),
            'carte de la cagnotte',
          );
          _expectFullyVisible(
            tester,
            find.byKey(const Key('jackpot-pool')),
            'montant de la cagnotte',
          );
          expect(find.text('125 000 GNF'), findsOneWidget);
          expect(
            find.text('+4 % de chaque mise éligible'),
            findsOneWidget,
          );
          expect(
            find.text('Dotation de départ : 10 000 GNF'),
            findsOneWidget,
          );
          expect(
            find.text('1 chance sur 2 000 par mise'),
            findsOneWidget,
          );
          expect(find.byKey(const Key('jackpot-rules')), findsOneWidget);
          expect(find.byKey(const Key('jackpot-games')), findsOneWidget);
          expect(
            find.byKey(const Key('jackpot-game-virtual')),
            findsOneWidget,
          );

          final winner = find.byKey(const Key('jackpot-winner-0'));
          await tester.dragUntilVisible(
            winner,
            find.byKey(const Key('jackpot-scroll')),
            const Offset(0, -140),
          );
          await tester.pumpAndSettle();
          expect(find.text('K. Diallo'), findsOneWidget);
          expect(find.text('+125 000 GNF'), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }, () => client);
      },
    );

    testWidgets('état vide : aucun gagnant et API en échec', (tester) async {
      _usePhoneView(tester);
      var fail = false;
      final client = MockClient((request) async {
        if (request.url.path == '/api/casino/jackpot') {
          if (fail) {
            return _json({
              'success': false,
              'error': 'Jackpot indisponible pour le moment.',
            }, status: 503);
          }
          return _json({
            'success': true,
            'contributionPercent': 4,
            'seedGNF': 10000,
            'chanceOneIn': null,
            'eligibleGames': const ['roulette', 'mines'],
            'poolGNF': 10000,
            'updatedAt': '2026-12-31T10:15:00.000Z',
            'winners': const [],
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const JackpotScreen()));
        await tester.pumpAndSettle();

        expect(find.text('10 000 GNF'), findsWidgets);
        expect(find.byKey(const Key('jackpot-chance')), findsNothing);
        final empty = find.byKey(const Key('jackpot-winners'));
        await tester.dragUntilVisible(
          empty,
          find.byKey(const Key('jackpot-scroll')),
          const Offset(0, -140),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Aucun jackpot remporté pour le moment. La cagnotte continue de '
            'grossir.',
          ),
          findsOneWidget,
        );

        fail = true;
        await tester.tap(find.byKey(const Key('jackpot-refresh')));
        await tester.pump();
        await tester.pumpAndSettle();
        expect(
          find.text('Jackpot indisponible pour le moment.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('jackpot-retry')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }, () => client);
    });
  });
}
