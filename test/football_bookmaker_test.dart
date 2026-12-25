import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
import 'package:winnerlife/football/football_logic.dart';
import 'package:winnerlife/football/football_screen.dart';
import 'package:winnerlife/football/football_style.dart';

String _futureIso() =>
    DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String();

Map<String, dynamic> _markets({
  double home = 1.85,
  double draw = 3.4,
  double away = 4.2,
}) => {
  'matchResult': {
    'enabled': true,
    'odds': {'home': home, 'draw': draw, 'away': away},
  },
  'doubleChance': {
    'enabled': true,
    'odds': {'homeOrDraw': 1.25, 'homeOrAway': 1.45, 'drawOrAway': 1.7},
  },
  'totals': {
    'enabled': true,
    'line': 2.5,
    'odds': {'over': 1.9, 'under': 1.9},
  },
};

Map<String, dynamic> _match({
  String id = 'match_1',
  String homeTeam = 'Horoya AC',
  String awayTeam = 'Hafia FC',
  String competition = 'Ligue 1 Guinée',
  String? sport,
  String? homeTeamLogo,
  String? awayTeamLogo,
  String? startsAt,
  bool undated = false,
  Map<String, dynamic>? markets,
}) {
  return {
    'id': id,
    'homeTeam': homeTeam,
    'awayTeam': awayTeam,
    'homeTeamLogo': ?homeTeamLogo,
    'awayTeamLogo': ?awayTeamLogo,
    'competition': competition,
    'sport': ?sport,
    'startsAt': undated ? null : (startsAt ?? _futureIso()),
    'status': 'open',
    'bettingOpen': true,
    'markets': markets ?? _markets(),
    'score': null,
    'result': null,
    'createdAt': '2026-12-19T10:00:00.000Z',
    'updatedAt': '2026-12-19T10:00:00.000Z',
    'closedAt': null,
    'settledAt': null,
    'cancelledAt': null,
    'cancelReason': null,
  };
}

Map<String, dynamic> _bet({
  required String id,
  required String status,
  required String selectionLabel,
  double odds = 1.85,
  int potentialPayoutGNF = 1850,
  int payoutGNF = 0,
  int netGNF = 0,
  String? homeTeamLogo,
  String? awayTeamLogo,
}) {
  return {
    'id': id,
    'matchId': 'match_1',
    'userId': 'user_1',
    'market': 'matchResult',
    'selection': 'home',
    'selectionLabel': selectionLabel,
    'odds': odds,
    'line': null,
    'stakeGNF': 1000,
    'potentialPayoutGNF': potentialPayoutGNF,
    'status': status,
    'payoutGNF': payoutGNF,
    'netGNF': netGNF,
    'balanceAfterGNF': 49000,
    'createdAt': '2026-12-20T17:00:00.000Z',
    'settledAt': status == 'pending' ? null : '2026-12-20T20:00:00.000Z',
    'match': {
      'id': 'match_1',
      'homeTeam': 'Horoya AC',
      'awayTeam': 'Hafia FC',
      'homeTeamLogo': ?homeTeamLogo,
      'awayTeamLogo': ?awayTeamLogo,
      'competition': 'Ligue 1 Guinée',
      'startsAt': _futureIso(),
      'status': status == 'pending' ? 'open' : 'settled',
      'score': status == 'pending' ? null : {'homeGoals': 2, 'awayGoals': 1},
    },
  };
}

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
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

  group('football — règles du coupon et de l’accueil sportif', () {
    test('cotes rapides 1/N/2 : ordre, libellés et marchés désactivés', () {
      expect(footballQuickOddCode('home'), '1');
      expect(footballQuickOddCode('draw'), 'N');
      expect(footballQuickOddCode('away'), '2');
      expect(footballQuickOddCode('over'), '');

      final match = FootballMatch.fromJson(_match())!;
      final quick = footballQuick1x2(match);
      expect(quick.map((entry) => entry.code).toList(), ['1', 'N', '2']);
      expect(
        quick.map((entry) => entry.option.selection).toList(),
        ['home', 'draw', 'away'],
      );
      expect(
        quick.map((entry) => entry.option.odds).toList(),
        [1.85, 3.4, 4.2],
      );
      expect(quick.first.option.market, 'matchResult');
      expect(quick.first.option.label, 'Victoire Horoya AC');
      expect(quick[1].option.label, 'Match nul');
      expect(quick.last.option.label, 'Victoire Hafia FC');

      final disabled = FootballMatch.fromJson(
        _match(
          markets: {
            'matchResult': {
              'enabled': false,
              'odds': {'home': 1.85, 'draw': 3.4, 'away': 4.2},
            },
          },
        ),
      )!;
      expect(footballQuick1x2(disabled), isEmpty);

      final partial = FootballMatch.fromJson(
        _match(
          markets: {
            'matchResult': {
              'enabled': true,
              'odds': {'home': 1.9},
            },
          },
        ),
      )!;
      final partialQuick = footballQuick1x2(partial);
      expect(partialQuick, hasLength(1));
      expect(partialQuick.single.code, '1');
      expect(partialQuick.single.option.odds, 1.9);
    });

    test('libellés de jour et regroupement par date locale', () {
      final now = DateTime(2026, 12, 23, 15);
      expect(
        footballDayLabel(DateTime(2026, 12, 23, 20), now: now),
        'Aujourd’hui',
      );
      expect(
        footballDayLabel(DateTime(2026, 12, 24, 18), now: now),
        'Demain',
      );
      expect(
        footballDayLabel(DateTime(2026, 12, 22, 12), now: now),
        'Hier',
      );
      expect(
        footballDayLabel(DateTime(2026, 12, 25, 12), now: now),
        'Ven. 25 déc.',
      );
      expect(footballDayLabel(null), 'Date à confirmer');
      expect(
        isSameFootballDay(
          DateTime(2026, 12, 23, 0, 5),
          DateTime(2026, 12, 23, 23, 55),
        ),
        isTrue,
      );
      expect(
        isSameFootballDay(
          DateTime(2026, 12, 23, 23, 55),
          DateTime(2026, 12, 24, 0, 5),
        ),
        isFalse,
      );

      final matches = [
        FootballMatch.fromJson(
          _match(
            id: 'today_late',
            homeTeam: 'A',
            awayTeam: 'B',
            startsAt: DateTime(2026, 12, 23, 20).toIso8601String(),
          ),
        )!,
        FootballMatch.fromJson(
          _match(
            id: 'tomorrow',
            homeTeam: 'C',
            awayTeam: 'D',
            startsAt: DateTime(2026, 12, 24, 18).toIso8601String(),
          ),
        )!,
        FootballMatch.fromJson(
          _match(
            id: 'today_early',
            homeTeam: 'E',
            awayTeam: 'F',
            startsAt: DateTime(2026, 12, 23, 9).toIso8601String(),
          ),
        )!,
        FootballMatch.fromJson(
          _match(id: 'undated', homeTeam: 'G', awayTeam: 'H', undated: true),
        )!,
        FootballMatch.fromJson(
          _match(
            id: 'day_after',
            homeTeam: 'I',
            awayTeam: 'J',
            startsAt: DateTime(2026, 12, 25, 12).toIso8601String(),
          ),
        )!,
      ];

      final groups = footballGroupMatchesByDay(matches, now: now);
      expect(groups.map((group) => group.label).toList(), [
        'Aujourd’hui',
        'Demain',
        'Ven. 25 déc.',
        'Date à confirmer',
      ]);
      expect(groups.map((group) => group.key).toList(), [
        '2026-12-23',
        '2026-12-24',
        '2026-12-25',
        'unknown',
      ]);
      expect(groups.first.matches.map((match) => match.id).toList(), [
        'today_late',
        'today_early',
      ]);
      expect(groups[1].matches.single.id, 'tomorrow');
      expect(groups[2].matches.single.id, 'day_after');
      expect(groups.last.matches.single.id, 'undated');

      expect(
        footballMatchesOnDay(
          matches,
          DateTime(2026, 12, 23, 8),
        ).map((match) => match.id).toList(),
        ['today_late', 'today_early'],
      );
      expect(
        footballMatchesOnDay(matches, DateTime(2026, 12, 26)),
        isEmpty,
      );
    });

    test('filtres « Mes paris » : libellés, comptes et sélection', () {
      expect(footballBetStatusFilters, [
        'all',
        'pending',
        'won',
        'lost',
        'refunded',
      ]);
      expect(footballBetFilterLabel('all'), 'Tous');
      expect(footballBetFilterLabel('pending'), 'En attente');
      expect(footballBetFilterLabel('won'), 'Gagnés');
      expect(footballBetFilterLabel('lost'), 'Perdus');
      expect(footballBetFilterLabel('refunded'), 'Remboursés');

      final bets = [
        FootballBet.fromJson(
          _bet(id: 'b1', status: 'pending', selectionLabel: 'Victoire A'),
        )!,
        FootballBet.fromJson(
          _bet(id: 'b2', status: 'won', selectionLabel: 'Match nul'),
        )!,
        FootballBet.fromJson(
          _bet(id: 'b3', status: 'lost', selectionLabel: 'Victoire B'),
        )!,
        FootballBet.fromJson(
          _bet(id: 'b4', status: 'refunded', selectionLabel: 'Victoire C'),
        )!,
      ];

      expect(footballBetStatusCounts(bets), {
        'all': 4,
        'pending': 1,
        'won': 1,
        'lost': 1,
        'refunded': 1,
      });
      expect(filterFootballBets(bets, 'all'), hasLength(4));
      expect(filterFootballBets(bets, ''), hasLength(4));
      expect(filterFootballBets(bets, 'won').single.id, 'b2');
      expect(filterFootballBets(bets, 'lost').single.id, 'b3');
      expect(filterFootballBets(bets, 'refunded').single.id, 'b4');
      expect(filterFootballBets(bets, 'pending').single.id, 'b1');
      expect(filterFootballBets(bets, 'unknown'), isEmpty);
    });
  });

  testWidgets(
    'les cotes 1/N/2 de la liste remplissent, remplacent et vident le coupon',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final match1 = _match(id: 'match_1');
      final match2 = _match(
        id: 'match_2',
        homeTeam: 'Barcelona',
        awayTeam: 'Real Madrid',
        competition: 'LaLiga',
        markets: _markets(home: 2.0, draw: 3.2, away: 3.5),
      );
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
        }
        if (path == '/api/football/matches') {
          return _json({
            'success': true,
            'matches': [match1, match2],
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
        await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('football-combo-bar')), findsNothing);
        final home1 = find.byKey(
          const Key('football-quick-odd-match_1-home'),
        );
        final draw1 = find.byKey(
          const Key('football-quick-odd-match_1-draw'),
        );
        final home2 = find.byKey(
          const Key('football-quick-odd-match_2-home'),
        );
        expect(home1, findsOneWidget);
        expect(draw1, findsOneWidget);
        expect(home2, findsOneWidget);
        expect(find.text('1,85'), findsOneWidget);

        // Premier match : la cote 1 ajoute une sélection au coupon.
        await tester.ensureVisible(home1);
        await tester.pumpAndSettle();
        await tester.tap(home1);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('football-combo-bar')), findsOneWidget);
        expect(find.text('Combiné : 1 sélection'), findsOneWidget);
        expect(find.text('Ajoutez encore 1 match pour parier'), findsOneWidget);

        // Second match : la cote 1 forme un combiné à 3,70.
        await tester.ensureVisible(home2);
        await tester.pumpAndSettle();
        await tester.tap(home2);
        await tester.pumpAndSettle();
        expect(find.text('Combiné : 2 sélections'), findsOneWidget);
        expect(find.textContaining('Cote estimée 3,70'), findsOneWidget);

        // Remplacer la sélection du premier match par le nul (3,40 × 2,00).
        await tester.ensureVisible(draw1);
        await tester.pumpAndSettle();
        await tester.tap(draw1);
        await tester.pumpAndSettle();
        expect(find.text('Combiné : 2 sélections'), findsOneWidget);
        expect(find.textContaining('Cote estimée 6,80'), findsOneWidget);
        expect(
          find.text('Sélection remplacée dans le coupon : Match nul.'),
          findsOneWidget,
        );

        // Le bandeau ouvre la feuille en mode combiné avec les bonnes issues.
        await tester.tap(find.byKey(const Key('football-combo-bar')));
        await tester.pumpAndSettle();
        final sheet = find.byKey(const Key('football-combo-sheet'));
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('Mon combiné')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Match nul')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: sheet,
            matching: find.text('Victoire Barcelona'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('6,80')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('football-combo-close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('football-combo-sheet')), findsNothing);

        // Toucher à nouveau la cote déjà retenue la retire du coupon.
        await tester.ensureVisible(draw1);
        await tester.pumpAndSettle();
        await tester.tap(draw1);
        await tester.pumpAndSettle();
        expect(find.text('Combiné : 1 sélection'), findsOneWidget);
        expect(find.text('Ajoutez encore 1 match pour parier'), findsOneWidget);

        await tester.ensureVisible(home2);
        await tester.pumpAndSettle();
        await tester.tap(home2);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('football-combo-bar')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'le coupon règle un pari simple avec sa propre mise',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final match1 = _match(id: 'match_1');
      final betsRequests = <http.Request>[];
      var balance = 50000;
      var bets = <Map<String, dynamic>>[];

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': balance});
        }
        if (path == '/api/football/matches') {
          return _json({
            'success': true,
            'matches': [match1],
          });
        }
        if (request.method == 'POST' && path == '/api/football/bets') {
          betsRequests.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final amount = (body['amountGNF'] as num).toInt();
          final placed = _bet(
            id: 'fbbet_new',
            status: 'pending',
            selectionLabel: 'Victoire Horoya AC',
            potentialPayoutGNF:
                (amount * 1.85 + 0.0001).floor(),
          );
          balance = 48000;
          bets = [placed];
          return _json({
            'success': true,
            'duplicated': false,
            'bet': placed,
            'newBalanceGNF': 48000,
          });
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': balance,
            'bets': bets,
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
        await tester.pumpAndSettle();

        final home1 = find.byKey(
          const Key('football-quick-odd-match_1-home'),
        );
        await tester.ensureVisible(home1);
        await tester.pumpAndSettle();
        await tester.tap(home1);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('football-combo-bar')));
        await tester.pumpAndSettle();

        final sheet = find.byKey(const Key('football-combo-sheet'));
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('Mon coupon')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.byType(TextField)),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('football-single-amount-match_1')),
          '2000',
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: sheet,
            matching: find.text('Valider le pari simple · 2 000 GNF'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('3 700 GNF')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('football-single-submit-match_1')),
        );
        await tester.pumpAndSettle();

        expect(betsRequests, hasLength(1));
        final sent = betsRequests.single;
        expect(sent.headers['Authorization'], 'Bearer token_test');
        expect(sent.headers['Idempotency-Key'], startsWith('football-'));
        expect(jsonDecode(sent.body), {
          'matchId': 'match_1',
          'market': 'matchResult',
          'selection': 'home',
          'amountGNF': 2000,
        });

        expect(find.byKey(const Key('football-combo-sheet')), findsNothing);
        expect(find.byKey(const Key('football-combo-bar')), findsNothing);
        expect(
          find.textContaining('1 pari simple enregistré'),
          findsOneWidget,
        );
        expect(find.textContaining('48 000 GNF'), findsWidgets);

        await tester.tap(find.text('Mes paris'));
        await tester.pumpAndSettle();
        expect(find.text('Gain potentiel : 3 700 GNF'), findsOneWidget);
        expect(find.text('En attente'), findsOneWidget);
        expect(
          find.byKey(const Key('football-bets-filter-won')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets('« Mes paris » filtre les paris par statut', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/matches') {
        return _json({
          'success': true,
          'matches': [_match()],
        });
      }
      if (path == '/api/football/bets/mine') {
        return _json({
          'success': true,
          'balanceGNF': 50000,
          'bets': [
            _bet(
              id: 'b_pending',
              status: 'pending',
              selectionLabel: 'Victoire Horoya AC',
            ),
            _bet(
              id: 'b_won',
              status: 'won',
              selectionLabel: 'Match nul',
              payoutGNF: 1850,
              netGNF: 850,
            ),
            _bet(
              id: 'b_lost',
              status: 'lost',
              selectionLabel: 'Victoire Hafia FC',
              netGNF: -1000,
            ),
            _bet(
              id: 'b_refunded',
              status: 'refunded',
              selectionLabel: 'Victoire Étoile',
              payoutGNF: 1000,
            ),
          ],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Mes paris'));
      await tester.pumpAndSettle();

      expect(find.text('Tous (4)'), findsOneWidget);
      expect(find.text('En attente (1)'), findsOneWidget);
      expect(find.text('Gagnés (1)'), findsOneWidget);
      expect(find.text('Perdus (1)'), findsOneWidget);
      expect(find.text('Remboursés (1)'), findsOneWidget);

      const pendingText = 'Gain potentiel : 1 850 GNF';
      const wonText = 'Gain crédité : +1 850 GNF';
      const lostText = 'Mise perdue : -1 000 GNF';
      const refundedText = 'Mise remboursée : 1 000 GNF';
      expect(find.text(pendingText), findsOneWidget);
      expect(find.text(wonText), findsOneWidget);
      expect(find.text(lostText), findsOneWidget);
      expect(find.text(refundedText), findsOneWidget);

      await tester.tap(find.byKey(const Key('football-bets-filter-won')));
      await tester.pumpAndSettle();
      expect(find.text(wonText), findsOneWidget);
      expect(find.text(pendingText), findsNothing);
      expect(find.text(lostText), findsNothing);
      expect(find.text(refundedText), findsNothing);

      await tester.tap(find.byKey(const Key('football-bets-filter-pending')));
      await tester.pumpAndSettle();
      expect(find.text(pendingText), findsOneWidget);
      expect(find.text(wonText), findsNothing);

      await tester.tap(find.byKey(const Key('football-bets-filter-lost')));
      await tester.pumpAndSettle();
      expect(find.text(lostText), findsOneWidget);
      expect(find.text(pendingText), findsNothing);

      await tester.tap(find.byKey(const Key('football-bets-filter-refunded')));
      await tester.pumpAndSettle();
      expect(find.text(refundedText), findsOneWidget);
      expect(find.text(lostText), findsNothing);

      await tester.tap(find.byKey(const Key('football-bets-filter-all')));
      await tester.pumpAndSettle();
      expect(find.text(pendingText), findsOneWidget);
      expect(find.text(wonText), findsOneWidget);
      expect(find.text(lostText), findsOneWidget);
      expect(find.text(refundedText), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets(
    'multi-sports : filtres, cartes basket à deux issues et pari handicap',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final football = _match(
        id: 'match_f',
        markets: {
          ..._markets(),
          'handicap': {
            'enabled': true,
            'line': -1.5,
            'odds': {'home': 1.95, 'away': 1.87},
          },
          'drawNoBet': {
            'enabled': true,
            'odds': {'home': 1.37, 'away': 2.99},
          },
        },
      );
      final basket = _match(
        id: 'match_b',
        sport: 'basketball',
        homeTeam: 'Lakers',
        awayTeam: 'Celtics',
        competition: 'NBA',
        markets: {
          'matchResult': {
            'enabled': true,
            'odds': {'home': 1.67, 'away': 2.3},
          },
          'doubleChance': {'enabled': false},
          'totals': {
            'enabled': true,
            'line': 219.5,
            'odds': {'over': 1.91, 'under': 1.91},
          },
          'handicap': {
            'enabled': true,
            'line': -2.5,
            'odds': {'home': 1.91, 'away': 1.91},
          },
          'drawNoBet': {'enabled': false},
        },
      );
      final betRequests = <http.Request>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
        }
        if (path == '/api/football/matches') {
          return _json({
            'success': true,
            'matches': [football, basket],
          });
        }
        if (path == '/api/football/matches/match_f') {
          return _json({'success': true, 'match': football});
        }
        if (path == '/api/football/matches/match_b') {
          return _json({'success': true, 'match': basket});
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': 50000,
            'bets': const [],
          });
        }
        if (request.method == 'POST' && path == '/api/football/bets') {
          betRequests.add(request);
          return _json({
            'success': true,
            'duplicated': false,
            'match': basket,
            'bet': {
              'id': 'fbbet_b',
              'matchId': 'match_b',
              'userId': 'user_1',
              'market': 'handicap',
              'selection': 'away',
              'selectionLabel': 'Handicap Celtics (+2,5)',
              'odds': 1.91,
              'line': 2.5,
              'stakeGNF': 1000,
              'potentialPayoutGNF': 1910,
              'status': 'pending',
              'payoutGNF': 0,
              'netGNF': -1000,
              'balanceAfterGNF': 49000,
            },
            'newBalanceGNF': 49000,
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
        await tester.pumpAndSettle();

        // Deux sports présents : titre « Sports » et filtres par sport.
        expect(find.text('Sports'), findsOneWidget);
        expect(
          find.byKey(const Key('football-sport-filter-all')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-sport-filter-football')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-sport-filter-basketball')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-sport-filter-american_football')),
          findsNothing,
        );
        // Le libellé « Basketball » apparaît sur le filtre et sur la carte.
        expect(find.text('Basketball'), findsWidgets);
        expect(find.text('NBA'), findsOneWidget);

        // Cotes rapides : 1/N/2 au football, 1/2 au basket.
        expect(
          find.byKey(const Key('football-quick-odd-match_f-draw')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-quick-odd-match_b-away')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('football-quick-odd-match_b-draw')),
          findsNothing,
        );

        // Filtre basket : seul le match NBA reste affiché.
        await tester.tap(
          find.byKey(const Key('football-sport-filter-basketball')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Lakers'), findsOneWidget);
        expect(find.text('Horoya AC'), findsNothing);

        // Filtre football : seul le match de football reste affiché.
        await tester.tap(
          find.byKey(const Key('football-sport-filter-football')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Horoya AC'), findsOneWidget);
        expect(find.text('Lakers'), findsNothing);

        // Fiche football : les cinq marchés sont proposés.
        await tester.tap(find.text('Horoya AC'));
        await tester.pumpAndSettle();
        expect(find.text('Résultat 1X2'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Handicap Hafia FC (+1,5)'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Handicap'), findsOneWidget);
        expect(find.text('Handicap Horoya AC (-1,5)'), findsOneWidget);
        expect(find.text('Handicap Hafia FC (+1,5)'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Victoire Horoya AC (nul remboursé)'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Match nul remboursé'), findsOneWidget);
        expect(
          find.text('Victoire Horoya AC (nul remboursé)'),
          findsOneWidget,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Retour à tous les sports puis fiche basket.
        await tester.tap(find.byKey(const Key('football-sport-filter-all')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Lakers'));
        await tester.pumpAndSettle();
        expect(find.text('Résultat (2 issues)'), findsOneWidget);
        expect(find.text('Victoire Lakers'), findsOneWidget);
        expect(find.text('Victoire Celtics'), findsOneWidget);
        expect(find.text('Double chance'), findsNothing);
        expect(find.text('Match nul remboursé'), findsNothing);
        expect(find.text('Match nul'), findsNothing);

        await tester.scrollUntilVisible(
          find.text('Moins de 219,5 points'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Total de points'), findsOneWidget);
        expect(find.text('Plus de 219,5 points'), findsOneWidget);
        expect(find.text('Moins de 219,5 points'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Handicap Celtics (+2,5)'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Handicap'), findsOneWidget);
        expect(find.text('Handicap Lakers (-2,5)'), findsOneWidget);
        expect(find.text('Handicap Celtics (+2,5)'), findsOneWidget);

        await tester.tap(find.text('Handicap Celtics (+2,5)'));
        await tester.pumpAndSettle();
        final submit = find.widgetWithText(
          FilledButton,
          'Valider le pari · 1 000 GNF',
        );
        await tester.ensureVisible(submit);
        await tester.pumpAndSettle();
        await tester.tap(submit);
        await tester.pumpAndSettle();

        expect(betRequests, hasLength(1));
        expect(jsonDecode(betRequests.single.body), {
          'matchId': 'match_b',
          'market': 'handicap',
          'selection': 'away',
          'amountGNF': 1000,
        });
        expect(find.text('Pari enregistré'), findsOneWidget);
        expect(
          find.textContaining('Handicap Celtics (+2,5) · cote 1,91'),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'les logos d’équipe s’affichent sur la carte, la fiche, les paris et le combiné',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const homeLogo =
          'https://a.espncdn.com/i/teamlogos/soccer/500/358.png';
      const awayLogo =
          'https://a.espncdn.com/i/teamlogos/soccer/500/382.png';
      const homeLogo2 =
          'https://a.espncdn.com/i/teamlogos/soccer/500/83.png';
      const awayLogo2 =
          'https://a.espncdn.com/i/teamlogos/soccer/500/86.png';
      final match = _match(homeTeamLogo: homeLogo, awayTeamLogo: awayLogo);
      final match2 = _match(
        id: 'match_2',
        homeTeam: 'Barcelona',
        awayTeam: 'Real Madrid',
        competition: 'LaLiga',
        homeTeamLogo: homeLogo2,
        awayTeamLogo: awayLogo2,
      );
      final singleBet = _bet(
        id: 'b_single',
        status: 'pending',
        selectionLabel: 'Victoire Horoya AC',
        homeTeamLogo: homeLogo,
        awayTeamLogo: awayLogo,
      );
      final comboBet = {
        'id': 'b_combo',
        'type': 'combo',
        'matchId': '',
        'market': 'combo',
        'selection': 'combo',
        'selectionLabel': 'Combiné (2)',
        'odds': 3.2,
        'line': null,
        'stakeGNF': 1000,
        'potentialPayoutGNF': 3200,
        'status': 'pending',
        'payoutGNF': 0,
        'netGNF': 0,
        'balanceAfterGNF': 49000,
        'createdAt': '2026-12-20T17:00:00.000Z',
        'settledAt': null,
        'legs': [
          {
            'matchId': 'match_leg',
            'position': 0,
            'market': 'matchResult',
            'selection': 'home',
            'selectionLabel': 'Victoire Horoya AC',
            'odds': 1.85,
            'line': null,
            'status': 'pending',
            'settledAt': null,
            'match': {
              'id': 'match_leg',
              'homeTeam': 'Horoya AC',
              'awayTeam': 'Hafia FC',
              'homeTeamLogo': homeLogo,
              'awayTeamLogo': awayLogo,
              'competition': 'Ligue 1 Guinée',
              'sport': 'football',
              'status': 'open',
            },
          },
        ],
      };

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({'success': true, 'balanceGNF': 50000});
        }
        if (path == '/api/football/matches') {
          return _json({
            'success': true,
            'matches': [match, match2],
          });
        }
        if (path == '/api/football/matches/match_1') {
          return _json({'success': true, 'match': match});
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': 50000,
            'bets': [singleBet, comboBet],
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
        await tester.pumpAndSettle();

        FootballTeamLogo logoAt(String key) =>
            tester.widget<FootballTeamLogo>(find.byKey(Key(key)));

        // Cartes de match.
        expect(
          logoAt('football-card-home-logo-match_1').url,
          homeLogo,
        );
        expect(
          logoAt('football-card-away-logo-match_1').url,
          awayLogo,
        );
        expect(
          logoAt('football-card-home-logo-match_2').url,
          homeLogo2,
        );
        expect(
          logoAt('football-card-away-logo-match_2').url,
          awayLogo2,
        );

        // Coupon : deux cotes 1 pour ouvrir le mode combiné.
        for (final id in ['match_1', 'match_2']) {
          final quick = find.byKey(Key('football-quick-odd-$id-home'));
          await tester.ensureVisible(quick);
          await tester.pumpAndSettle();
          await tester.tap(quick);
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byKey(const Key('football-combo-bar')));
        await tester.pumpAndSettle();
        expect(
          logoAt('football-combo-home-logo-match_1').url,
          homeLogo,
        );
        expect(
          logoAt('football-combo-away-logo-match_1').url,
          awayLogo,
        );
        expect(
          logoAt('football-combo-home-logo-match_2').url,
          homeLogo2,
        );
        expect(
          logoAt('football-combo-away-logo-match_2').url,
          awayLogo2,
        );

        // Mode simple : chaque carte de pari simple garde ses logos.
        await tester.tap(find.byKey(const Key('football-slip-mode-single')));
        await tester.pumpAndSettle();
        expect(
          logoAt('football-single-home-logo-match_1').url,
          homeLogo,
        );
        expect(
          logoAt('football-single-away-logo-match_1').url,
          awayLogo,
        );
        expect(
          logoAt('football-single-home-logo-match_2').url,
          homeLogo2,
        );
        expect(
          logoAt('football-single-away-logo-match_2').url,
          awayLogo2,
        );
        await tester.tap(find.byKey(const Key('football-combo-close')));
        await tester.pumpAndSettle();

        // Fiche du match.
        await tester.tap(find.text('Horoya AC'));
        await tester.pumpAndSettle();
        expect(logoAt('football-match-home-logo').url, homeLogo);
        expect(logoAt('football-match-away-logo').url, awayLogo);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Mes paris : pari simple et jambe de combiné.
        await tester.tap(find.text('Mes paris'));
        await tester.pumpAndSettle();
        expect(
          logoAt('football-bet-home-logo-b_single').url,
          homeLogo,
        );
        expect(
          logoAt('football-bet-away-logo-b_single').url,
          awayLogo,
        );
        expect(
          logoAt('football-leg-home-logo-match_leg').url,
          homeLogo,
        );
        expect(
          logoAt('football-leg-away-logo-match_leg').url,
          awayLogo,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );
}
