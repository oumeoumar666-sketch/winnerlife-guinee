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
  required String id,
  required String homeTeam,
  required String awayTeam,
  String competition = 'Ligue 1 Guinée',
  Map<String, dynamic>? markets,
}) {
  return {
    'id': id,
    'homeTeam': homeTeam,
    'awayTeam': awayTeam,
    'competition': competition,
    'startsAt': _futureIso(),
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

Map<String, dynamic> _comboBet({
  String id = 'fbcombo_1',
  String status = 'pending',
  double odds = 3.5,
  int stakeGNF = 2000,
  int potentialPayoutGNF = 7000,
  int payoutGNF = 0,
  int netGNF = -2000,
  int balanceAfterGNF = 48000,
  List<Map<String, dynamic>>? legs,
}) {
  return {
    'id': id,
    'type': 'combo',
    'matchId': null,
    'userId': 'user_1',
    'market': 'combo',
    'selection': 'combo',
    'selectionLabel': 'Combiné 2 sélections',
    'odds': odds,
    'line': null,
    'stakeGNF': stakeGNF,
    'potentialPayoutGNF': potentialPayoutGNF,
    'status': status,
    'payoutGNF': payoutGNF,
    'netGNF': netGNF,
    'balanceAfterGNF': balanceAfterGNF,
    'createdAt': '2026-12-20T17:00:00.000Z',
    'settledAt': status == 'pending' ? null : '2026-12-20T21:00:00.000Z',
    'legs':
        legs ??
        [
          {
            'matchId': 'match_1',
            'position': 0,
            'market': 'matchResult',
            'selection': 'home',
            'selectionLabel': 'Victoire Horoya AC',
            'odds': 1.85,
            'line': null,
            'status': status == 'pending' ? 'pending' : 'won',
            'settledAt': null,
            'match': {
              'id': 'match_1',
              'homeTeam': 'Horoya AC',
              'awayTeam': 'Hafia FC',
              'competition': 'Ligue 1 Guinée',
              'startsAt': _futureIso(),
              'status': 'open',
              'score': null,
            },
          },
          {
            'matchId': 'match_2',
            'position': 1,
            'market': 'matchResult',
            'selection': 'home',
            'selectionLabel': 'Victoire Barcelona',
            'odds': 2.0,
            'line': null,
            'status': status == 'pending' ? 'pending' : 'won',
            'settledAt': null,
            'match': {
              'id': 'match_2',
              'homeTeam': 'Barcelona',
              'awayTeam': 'Real Madrid',
              'competition': 'LaLiga',
              'startsAt': _futureIso(),
              'status': 'open',
              'score': null,
            },
          },
        ],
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

  group('football — règles des paris combinés', () {
    test(
      'cote combinée : produit exact arrondi au millième comme le serveur',
      () {
        expect(footballComboMinLegs, 2);
        expect(footballComboMaxLegs, 8);
        expect(footballMaxComboOdds, 1000);
        expect(footballComboOddsMilli(const []), 1000);
        expect(footballComboOddsMilli(const [1.85, 2.0]), 3700);
        expect(footballComboOdds(const [1.85, 2.0]), 3.7);
        // 1,85 × 1,90 = 3,515 → arrondi unique au millième.
        expect(footballComboOdds(const [1.85, 1.9]), 3.515);
        // 1,25 × 1,90 × 1,70 = 4,0375 → 4,038.
        expect(footballComboOdds(const [1.25, 1.9, 1.7]), 4.038);
        expect(footballComboOddsMilli(const [1.0, 1.0, 1.0]), 1000);
        expect(footballComboOddsMilli(const [-1, 2.0]), 0);
        expect(footballComboOddsMilli(const [0, 2.0]), 0);
        expect(footballComboSelectionLabel(3), 'Combiné 3 sélections');
        expect(footballLegStatusLabel('void'), 'Annulé');
        expect(footballLegStatusLabel('won'), 'Gagné');
      },
    );

    test('lecture d’un pari combiné et de ses jambes', () {
      final combo = FootballBet.fromJson(_comboBet(status: 'won'));
      expect(combo, isNotNull);
      expect(combo!.isCombo, isTrue);
      expect(combo.type, 'combo');
      expect(combo.matchId, isEmpty);
      expect(combo.selectionLabel, 'Combiné 2 sélections');
      expect(combo.odds, 3.5);
      expect(combo.legs, hasLength(2));
      expect(combo.legs.first.position, 0);
      expect(combo.legs.first.selectionLabel, 'Victoire Horoya AC');
      expect(combo.legs.first.odds, 1.85);
      expect(combo.legs.first.status, 'won');
      expect(combo.legs.first.match?.homeTeam, 'Horoya AC');
      expect(combo.legs[1].match?.awayTeam, 'Real Madrid');
      expect(combo.match, isNull);

      final single = FootballBet.fromJson({
        'id': 'fbbet_1',
        'matchId': 'match_1',
        'market': 'matchResult',
        'selection': 'home',
        'selectionLabel': 'Victoire Horoya AC',
        'odds': 1.85,
        'line': null,
        'stakeGNF': 1000,
        'potentialPayoutGNF': 1850,
        'status': 'pending',
        'payoutGNF': 0,
        'netGNF': -1000,
        'balanceAfterGNF': 49000,
      });
      expect(single, isNotNull);
      expect(single!.isCombo, isFalse);
      expect(single.type, 'single');
      expect(single.legs, isEmpty);
      expect(single.matchId, 'match_1');

      // Un pari simple sans matchId et sans type reste refusé.
      expect(
        FootballBet.fromJson({
          'id': 'x',
          'matchId': null,
          'market': 'matchResult',
          'selection': 'home',
        }),
        isNull,
      );
    });

    test('sélection de combiné : conversion depuis une cote du match', () {
      final match = FootballMatch.fromJson(
        _match(id: 'match_1', homeTeam: 'Horoya AC', awayTeam: 'Hafia FC'),
      )!;
      final sections = footballMarketSections(match);
      final totals = sections.firstWhere((s) => s.market == 'totals');
      final option = totals.options.firstWhere((o) => o.selection == 'over');
      final selection = FootballComboSelection.fromMatch(match, option);
      expect(selection.matchId, 'match_1');
      expect(selection.matchTitle, 'Horoya AC – Hafia FC');
      expect(selection.market, 'totals');
      expect(selection.selection, 'over');
      expect(selection.label, 'Plus de 2,5 buts');
      expect(selection.odds, 1.9);
      expect(selection.line, 2.5);
      expect(selection.toApiSelection(), {
        'matchId': 'match_1',
        'market': 'totals',
        'selection': 'over',
      });
    });
  });

  testWidgets(
    'plusieurs matchs : ajout au combiné, cote combinée et validation unique',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final match1 = _match(
        id: 'match_1',
        homeTeam: 'Horoya AC',
        awayTeam: 'Hafia FC',
      );
      final match2 = _match(
        id: 'match_2',
        homeTeam: 'Barcelona',
        awayTeam: 'Real Madrid',
        competition: 'LaLiga',
        markets: _markets(home: 2.0, draw: 3.2, away: 3.5),
      );
      final comboRequests = <http.Request>[];
      var comboPlaced = false;
      final placedBet = _comboBet(odds: 3.7, potentialPayoutGNF: 7400);

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/wallet/user_1') {
          return _json({
            'success': true,
            'balanceGNF': comboPlaced ? 48000 : 50000,
          });
        }
        if (path == '/api/football/matches') {
          return _json({
            'success': true,
            'matches': [match1, match2],
          });
        }
        if (path == '/api/football/matches/match_1') {
          return _json({'success': true, 'match': match1});
        }
        if (path == '/api/football/matches/match_2') {
          return _json({'success': true, 'match': match2});
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': comboPlaced ? 48000 : 50000,
            'bets': comboPlaced ? [placedBet] : const [],
          });
        }
        if (request.method == 'POST' && path == '/api/football/combos') {
          comboRequests.add(request);
          comboPlaced = true;
          return _json({
            'success': true,
            'duplicated': false,
            'bet': placedBet,
            'newBalanceGNF': 48000,
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Horoya AC'), findsOneWidget);
        expect(find.text('Barcelona'), findsOneWidget);
        expect(find.byKey(const Key('football-combo-bar')), findsNothing);

        // Premier match : sans cote choisie, l'ajout au combiné est bloqué.
        await tester.tap(find.text('Horoya AC'));
        await tester.pumpAndSettle();
        final comboAdd = find.byKey(const Key('football-combo-add'));
        await tester.ensureVisible(comboAdd);
        await tester.pumpAndSettle();
        expect(tester.widget<OutlinedButton>(comboAdd).onPressed, isNull);

        await tester.ensureVisible(find.text('Victoire Horoya AC'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Victoire Horoya AC'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(comboAdd);
        await tester.pumpAndSettle();
        expect(tester.widget<OutlinedButton>(comboAdd).onPressed, isNotNull);
        await tester.tap(comboAdd);
        await tester.pumpAndSettle();

        expect(find.text('Combiné : 1 sélection'), findsOneWidget);
        expect(find.text('Ajoutez encore 1 match pour parier'), findsOneWidget);
        expect(
          find.text(
            'Sélection ajoutée au combiné (1). Ajoutez encore 1 match.',
          ),
          findsOneWidget,
        );
        expect(find.text('Retirer du combiné'), findsOneWidget);

        // Retour à la liste : le bandeau de combiné reste accessible.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('football-combo-bar')), findsOneWidget);
        expect(find.text('Ajoutez encore 1 match pour parier'), findsOneWidget);

        // Second match : ajout d'une deuxième sélection (cote 2,00).
        await tester.tap(find.text('Barcelona'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Victoire Barcelona'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Victoire Barcelona'));
        await tester.pumpAndSettle();
        final comboAdd2 = find.byKey(const Key('football-combo-add'));
        await tester.ensureVisible(comboAdd2);
        await tester.pumpAndSettle();
        await tester.tap(comboAdd2);
        await tester.pumpAndSettle();

        expect(find.text('Combiné : 2 sélections'), findsOneWidget);
        // 1,85 × 2,00 = 3,70.
        expect(find.textContaining('Cote estimée 3,70'), findsOneWidget);

        // Ouverture de la feuille « Mon combiné ».
        await tester.tap(find.byKey(const Key('football-combo-open')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('football-combo-sheet')), findsOneWidget);
        final sheet = find.byKey(const Key('football-combo-sheet'));
        Finder inSheet(String text) =>
            find.descendant(of: sheet, matching: find.text(text));
        expect(inSheet('Mon combiné'), findsOneWidget);
        expect(inSheet('Horoya AC – Hafia FC'), findsOneWidget);
        expect(inSheet('Barcelona – Real Madrid'), findsOneWidget);
        expect(inSheet('Victoire Horoya AC'), findsOneWidget);
        expect(inSheet('Victoire Barcelona'), findsOneWidget);
        expect(inSheet('3,70'), findsOneWidget);
        expect(inSheet('3 700 GNF'), findsOneWidget);

        // Retrait d'une sélection : impossible de valider sous 2 matchs.
        await tester.tap(
          find.byKey(const Key('football-combo-remove-match_2')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Ajoutez encore 1 sélection'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(
                  FilledButton,
                  'Valider le combiné · 1 000 GNF',
                ),
              )
              .onPressed,
          isNull,
        );

        // Remise de la sélection (la cote choisie sur la fiche reste active)
        // puis mise personnalisée de 2 000 GNF.
        await tester.tap(find.byKey(const Key('football-combo-close')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(comboAdd2);
        await tester.pumpAndSettle();
        expect(find.text('Ajouter au combiné'), findsOneWidget);
        await tester.tap(comboAdd2);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('football-combo-open')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(of: sheet, matching: find.byType(TextField)),
          '2000',
        );
        await tester.pumpAndSettle();
        expect(inSheet('7 400 GNF'), findsOneWidget);

        final submit = find.widgetWithText(
          FilledButton,
          'Valider le combiné · 2 000 GNF',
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
          'amountGNF': 2000,
        });

        expect(find.byKey(const Key('football-combo-sheet')), findsNothing);
        expect(find.textContaining('Combiné enregistré'), findsOneWidget);
        expect(find.textContaining('48 000 GNF'), findsWidgets);
        // Le panier est vidé après validation.
        expect(find.byKey(const Key('football-combo-bar')), findsNothing);

        // Retour à la liste puis onglet « Mes paris » : le combiné est visible.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mes paris'));
        await tester.pumpAndSettle();
        expect(find.text('Combiné 2 sélections'), findsOneWidget);
        expect(find.text('Gain potentiel : 7 400 GNF'), findsOneWidget);
        expect(find.text('Horoya AC – Hafia FC'), findsOneWidget);
        expect(find.text('Barcelona – Real Madrid'), findsOneWidget);
        expect(find.text('Victoire Horoya AC · cote 1,85'), findsOneWidget);
        expect(find.text('Victoire Barcelona · cote 2,00'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets('« Mes paris » détaille les combinés gagnés et remboursés', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final wonLegs =
        _comboBet(status: 'won')['legs'] as List<Map<String, dynamic>>;
    final wonCombo = _comboBet(
      id: 'fbcombo_won',
      status: 'won',
      odds: 3.7,
      stakeGNF: 2000,
      potentialPayoutGNF: 7400,
      payoutGNF: 7400,
      netGNF: 5400,
      balanceAfterGNF: 57400,
      legs: [
        {
          ...wonLegs[0],
          'status': 'won',
          'settledAt': '2026-12-20T19:00:00.000Z',
          'match': {
            ...(wonLegs[0]['match'] as Map<String, dynamic>),
            'status': 'settled',
            'score': {'homeGoals': 2, 'awayGoals': 1},
          },
        },
        {
          ...wonLegs[1],
          'status': 'won',
          'settledAt': '2026-12-20T21:00:00.000Z',
          'match': {
            ...(wonLegs[1]['match'] as Map<String, dynamic>),
            'status': 'settled',
            'score': {'homeGoals': 3, 'awayGoals': 1},
          },
        },
      ],
    );
    final voidLegs =
        _comboBet(status: 'refunded')['legs'] as List<Map<String, dynamic>>;
    final refundedCombo = _comboBet(
      id: 'fbcombo_refunded',
      status: 'refunded',
      odds: 1.0,
      stakeGNF: 1500,
      potentialPayoutGNF: 1500,
      payoutGNF: 1500,
      netGNF: 0,
      balanceAfterGNF: 100000,
      legs: [
        {
          ...voidLegs[0],
          'status': 'void',
          'settledAt': '2026-12-20T19:00:00.000Z',
          'match': {
            ...(voidLegs[0]['match'] as Map<String, dynamic>),
            'status': 'cancelled',
          },
        },
        {
          ...voidLegs[1],
          'market': 'totals',
          'selection': 'over',
          'selectionLabel': 'Plus de 2,5 buts',
          'odds': 1.9,
          'line': 2.5,
          'status': 'void',
          'settledAt': '2026-12-20T21:00:00.000Z',
          'match': {
            ...(voidLegs[1]['match'] as Map<String, dynamic>),
            'status': 'cancelled',
          },
        },
      ],
    );

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 100000});
      }
      if (path == '/api/football/matches') {
        return _json({'success': true, 'matches': const []});
      }
      if (path == '/api/football/bets/mine') {
        return _json({
          'success': true,
          'balanceGNF': 100000,
          'bets': [wonCombo, refundedCombo],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mes paris'));
      await tester.pumpAndSettle();

      expect(find.text('Combiné 2 sélections'), findsNWidgets(2));
      expect(find.text('Gagné'), findsNWidgets(3)); // pari + 2 jambes gagnées
      expect(find.text('Annulé'), findsNWidgets(2));
      expect(find.text('Remboursé'), findsOneWidget);
      expect(find.text('Gain crédité : +7 400 GNF'), findsOneWidget);
      expect(find.text('Mise remboursée : 1 500 GNF'), findsOneWidget);
      expect(find.text('Victoire Horoya AC · cote 1,85'), findsNWidgets(2));
      expect(find.text('Victoire Barcelona · cote 2,00'), findsOneWidget);
      expect(find.text('Plus de 2,5 buts · cote 1,90'), findsOneWidget);
      expect(find.text('Score final : 2 – 1'), findsOneWidget);
      expect(find.text('Score final : 3 – 1'), findsOneWidget);
      expect(
        find.text('Sélection annulée : cote 1,00 pour ce match.'),
        findsOneWidget,
      );
      expect(find.text('Cote 1,00'), findsOneWidget);
      expect(find.text('Cote 3,70'), findsOneWidget);
      // Pas de bouton « Voir le match » pour un combiné.
      expect(find.text('Voir le match'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });
}
