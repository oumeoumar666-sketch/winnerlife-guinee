import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
import 'package:winnerlife/football/football_logic.dart';
import 'package:winnerlife/football/football_match_screen.dart';
import 'package:winnerlife/football/football_screen.dart';

String _futureIso() =>
    DateTime.now().toUtc().add(const Duration(hours: 2)).toIso8601String();

Map<String, dynamic> _markets() => {
  'matchResult': {
    'enabled': true,
    'odds': {'home': 1.85, 'draw': 3.4, 'away': 4.2},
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
  String status = 'open',
  bool bettingOpen = true,
  dynamic score,
  dynamic live,
  Map<String, dynamic>? result,
}) {
  return {
    'id': id,
    'homeTeam': 'Horoya AC',
    'awayTeam': 'Hafia FC',
    'competition': 'Ligue 1 Guinée',
    'startsAt': _futureIso(),
    'status': status,
    'bettingOpen': bettingOpen,
    'markets': _markets(),
    'score': score,
    'live': live,
    'result': result,
    'createdAt': '2026-12-19T10:00:00.000Z',
    'updatedAt': '2026-12-19T10:00:00.000Z',
    'closedAt': null,
    'settledAt': null,
    'cancelledAt': null,
    'cancelReason': null,
  };
}

Map<String, dynamic> _bet({
  String id = 'fbbet_1',
  String status = 'pending',
  int payoutGNF = 0,
  int netGNF = 0,
  dynamic match,
}) {
  return {
    'id': id,
    'matchId': 'match_1',
    'userId': 'user_1',
    'market': 'matchResult',
    'selection': 'home',
    'selectionLabel': 'Victoire Horoya AC',
    'odds': 1.85,
    'line': null,
    'stakeGNF': 1000,
    'potentialPayoutGNF': 1850,
    'status': status,
    'payoutGNF': payoutGNF,
    'netGNF': netGNF,
    'balanceAfterGNF': 49000,
    'createdAt': '2026-12-20T17:00:00.000Z',
    'settledAt': status == 'pending' ? null : '2026-12-20T20:00:00.000Z',
    'match':
        match ??
        {
          'id': 'match_1',
          'homeTeam': 'Horoya AC',
          'awayTeam': 'Hafia FC',
          'competition': 'Ligue 1 Guinée',
          'startsAt': _futureIso(),
          'status': status == 'pending' ? 'open' : 'settled',
          'score': status == 'pending'
              ? null
              : {'homeGoals': 2, 'awayGoals': 1},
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
    // L'écran football mémorise les résultats déjà consultés dans
    // SharedPreferences : on fournit un stockage vide en test.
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

  testWidgets('la liste affiche les matchs, filtre et montre « Mes paris »', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final requests = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      requests.add(
        '${request.method} ${request.url.path}?${request.url.query}',
      );
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/matches') {
        final status = request.url.queryParameters['status'];
        if (status == 'settled') {
          return _json({
            'success': true,
            'matches': [
              _match(
                id: 'match_2',
                status: 'settled',
                bettingOpen: false,
                score: {'homeGoals': 2, 'awayGoals': 1},
                result: {'outcome': 'home'},
              ),
            ],
          });
        }
        if (status == 'cancelled') {
          return _json({'success': true, 'matches': const []});
        }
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
            _bet(),
            _bet(id: 'fbbet_2', status: 'won', payoutGNF: 1850, netGNF: 850),
            _bet(id: 'fbbet_3', status: 'lost', netGNF: -1000),
            _bet(
              id: 'fbbet_4',
              status: 'refunded',
              payoutGNF: 1000,
              netGNF: 0,
              match: {
                'id': 'match_9',
                'homeTeam': 'Étoile',
                'awayTeam': 'Kamsar',
                'competition': null,
                'startsAt': null,
                'status': 'cancelled',
                'score': null,
              },
            ),
          ],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: FootballScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Football'), findsOneWidget);
      expect(find.text('Paris sportifs'), findsWidgets);
      expect(find.text('50 000 GNF'), findsWidgets);
      expect(find.text('Horoya AC'), findsOneWidget);
      expect(find.text('Hafia FC'), findsOneWidget);
      expect(find.text('Ligue 1 Guinée'), findsOneWidget);
      expect(find.text('Paris ouverts'), findsOneWidget);
      expect(find.text('Voir les cotes'), findsOneWidget);

      // Filtre « Terminés » : un match réglé montre son score et son issue.
      await tester.tap(find.text('Terminés'));
      await tester.pumpAndSettle();
      expect(find.text('2 – 1'), findsOneWidget);
      expect(find.text('Terminé'), findsOneWidget);
      expect(find.text('Victoire à domicile'), findsOneWidget);

      // Filtre « Annulés » : état vide explicite.
      await tester.tap(find.text('Annulés'));
      await tester.pumpAndSettle();
      expect(find.text('Aucun match annulé.'), findsOneWidget);

      // Onglet « Mes paris » : les quatre statuts sont lisibles.
      await tester.tap(find.text('Mes paris'));
      await tester.pumpAndSettle();
      expect(find.text('En attente'), findsOneWidget);
      expect(find.text('Gagné'), findsOneWidget);
      expect(find.text('Perdu'), findsOneWidget);
      expect(find.text('Gain potentiel : 1 850 GNF'), findsOneWidget);
      expect(find.text('Gain crédité : +1 850 GNF'), findsOneWidget);
      expect(find.text('Mise perdue : -1 000 GNF'), findsOneWidget);

      // La 4e carte (remboursée) est plus bas dans la liste : on y défile.
      await tester.scrollUntilVisible(
        find.text('Remboursé'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Remboursé'), findsOneWidget);
      expect(find.text('Mise remboursée : 1 000 GNF'), findsOneWidget);
      expect(find.text('Étoile – Kamsar'), findsOneWidget);

      expect(
        requests.any(
          (r) =>
              r.contains('GET /api/football/matches') &&
              r.contains('status=settled'),
        ),
        isTrue,
      );
    }, () => client);
  });

  testWidgets('la fiche match permet de choisir une cote et de parier', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final betRequests = <http.Request>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/matches/match_1') {
        return _json({'success': true, 'match': _match()});
      }
      if (request.method == 'POST' && path == '/api/football/bets') {
        betRequests.add(request);
        return _json({
          'success': true,
          'duplicated': false,
          'match': _match(),
          'bet': _bet(),
          'newBalanceGNF': 49000,
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    final match = FootballMatch.fromJson(_match())!;

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(home: FootballMatchScreen(match: match)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Horoya AC'), findsOneWidget);
      expect(find.text('Hafia FC'), findsOneWidget);
      expect(find.text('Résultat 1X2'), findsOneWidget);
      expect(find.text('Double chance'), findsOneWidget);
      expect(find.text('Total de buts'), findsOneWidget);
      expect(find.text('1,85'), findsOneWidget);
      expect(find.text('Plus de 2,5 buts'), findsOneWidget);
      expect(find.text('Moins de 2,5 buts'), findsOneWidget);
      expect(find.text('Choisissez une cote'), findsOneWidget);

      // Aucune cote choisie : le bouton est désactivé.
      final FilledButton buttonBefore = tester.widget(
        find.widgetWithText(FilledButton, 'Choisissez une cote'),
      );
      expect(buttonBefore.onPressed, isNull);

      await tester.ensureVisible(find.text('Victoire Horoya AC'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Victoire Horoya AC'));
      await tester.pumpAndSettle();

      expect(find.text('Valider le pari · 1 000 GNF'), findsOneWidget);
      expect(find.text('1 850 GNF'), findsOneWidget);

      // Montant personnalisé hors bornes : bouton désactivé et message clair.
      await tester.ensureVisible(find.byType(TextField));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '50');
      await tester.pumpAndSettle();
      expect(find.text('Choisissez une cote'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Valider le pari · 50 GNF'),
            )
            .onPressed,
        isNull,
      );
      expect(find.textContaining('Mise invalide'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '2000');
      await tester.pumpAndSettle();
      expect(find.text('3 700 GNF'), findsOneWidget);

      final submit = find.widgetWithText(
        FilledButton,
        'Valider le pari · 2 000 GNF',
      );
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(betRequests, hasLength(1));
      final sent = betRequests.single;
      expect(sent.headers['Authorization'], 'Bearer token_test');
      expect(sent.headers['Idempotency-Key'], startsWith('football-'));
      expect(jsonDecode(sent.body), {
        'matchId': 'match_1',
        'market': 'matchResult',
        'selection': 'home',
        'amountGNF': 2000,
      });

      expect(find.text('Pari enregistré'), findsOneWidget);
      expect(find.textContaining('Gain potentiel 1 850 GNF'), findsOneWidget);
      expect(find.textContaining('Solde 49 000 GNF'), findsOneWidget);

      // Démonte la fiche pour arrêter le minuteur d'affichage.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets('un pari refusé par le serveur affiche son erreur sans débiter', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var refreshCount = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/matches/match_1') {
        refreshCount += 1;
        return _json({'success': true, 'match': _match()});
      }
      if (request.method == 'POST' && path == '/api/football/bets') {
        return _json({
          'success': false,
          'code': 'betting_closed',
          'error': 'Les paris sont fermés pour ce match.',
        }, status: 409);
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    final match = FootballMatch.fromJson(_match())!;

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(home: FootballMatchScreen(match: match)),
      );
      await tester.pumpAndSettle();
      final initialRefresh = refreshCount;

      await tester.ensureVisible(find.text('Match nul'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Match nul'));
      await tester.pumpAndSettle();

      final submit = find.widgetWithText(
        FilledButton,
        'Valider le pari · 1 000 GNF',
      );
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();

      expect(find.text('Les paris sont fermés pour ce match.'), findsOneWidget);
      expect(find.text('Pari enregistré'), findsNothing);
      // Le refus « betting_closed » déclenche un rechargement de la fiche.
      expect(refreshCount, greaterThan(initialRefresh));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets('l’onglet En direct affiche le score, la minute et ferme les paris', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/matches') {
        final status = request.url.queryParameters['status'];
        if (status == 'live') {
          return _json({
            'success': true,
            'matches': [
              _match(
                id: 'match_live',
                status: 'live',
                bettingOpen: false,
                live: {
                  'homeGoals': 2,
                  'awayGoals': 1,
                  'minute': 67,
                  'period': "67'",
                  'updatedAt': '2026-12-20T18:50:00.000Z',
                },
              ),
            ],
          });
        }
        return _json({'success': true, 'matches': const []});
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

      expect(find.text('En direct'), findsOneWidget);
      await tester.tap(find.text('En direct'));
      await tester.pumpAndSettle();

      expect(find.text('2 – 1'), findsOneWidget);
      expect(find.text("En direct · 67'"), findsWidgets);
      expect(find.text('Voir les cotes'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });
}
