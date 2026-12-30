import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/competition_identity.dart';
import 'package:winnerlife/screens/competition_screen.dart';

String _futureIso() =>
    DateTime.now().toUtc().add(const Duration(hours: 3)).toIso8601String();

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
  required String id,
  required String competition,
  required String homeTeam,
  required String awayTeam,
  String sport = 'football',
}) => {
  'id': id,
  'sport': sport,
  'homeTeam': homeTeam,
  'awayTeam': awayTeam,
  'competition': competition,
  'startsAt': _futureIso(),
  'status': 'open',
  'bettingOpen': true,
  'markets': _markets(),
  'score': null,
  'result': null,
  'createdAt': '2026-12-20T10:00:00.000Z',
  'updatedAt': '2026-12-20T10:00:00.000Z',
  'closedAt': null,
  'settledAt': null,
  'cancelledAt': null,
  'cancelReason': null,
};

http.Response _json(Map<String, dynamic> body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Test';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
  });

  testWidgets(
    'l’onglet Compétition liste les 25 compétitions de paris sportifs',
    (tester) async {
      tester.view.physicalSize = const Size(420, 4800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(const MaterialApp(home: CompetitionScreen()));
      await tester.pumpAndSettle();

      for (final name in [
        // Football (21).
        'Premier League',
        'Ligue 1',
        'Bundesliga',
        'LaLiga',
        'Serie A',
        'Ligue des champions',
        'Ligue Europa',
        'Ligue Conférence',
        'Championship',
        'FA Cup',
        'Serie B',
        'LaLiga 2',
        'Ligue 2',
        'Eredivisie',
        'Primeira Liga',
        'Süper Lig',
        'Belgian Pro League',
        'Scottish Premiership',
        'Liga MX',
        'Saudi Pro League',
        'CAF Champions League',
        // Basketball (2).
        'NBA',
        'NCAA Men’s Basketball',
        // Football américain (2).
        'NFL',
        'NCAA Football',
      ]) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      for (final identity in competitionIdentities) {
        final emblem = find.byKey(Key('competition-emblem-${identity.slug}'));
        expect(emblem, findsOneWidget, reason: identity.name);
        expect(
          find.descendant(of: emblem, matching: find.byType(Image)),
          findsOneWidget,
          reason: identity.name,
        );
      }
      expect(find.text('25 compétitions suivies'), findsOneWidget);
      expect(find.text('21 compétitions'), findsOneWidget);
      expect(find.text('2 compétitions'), findsNWidgets(2));
      expect(find.text('Compétitions d’échecs'), findsOneWidget);
      expect(find.text('Ouvrir le jeu Échecs'), findsOneWidget);
      expect(find.text('Tournoi d’échecs'), findsNothing);
    },
  );

  testWidgets('toucher une compétition ouvre les matchs filtrés', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 4800);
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
          'matches': [
            _match(
              id: 'match_eng',
              competition: 'Premier League',
              homeTeam: 'Arsenal',
              awayTeam: 'Chelsea',
            ),
            _match(
              id: 'match_fra',
              competition: 'Ligue 1',
              homeTeam: 'Paris SG',
              awayTeam: 'Marseille',
            ),
          ],
        });
      }
      if (path == '/api/football/bets/mine') {
        return _json({'success': true, 'balanceGNF': 50000, 'bets': const []});
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: CompetitionScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Premier League'));
      await tester.pumpAndSettle();

      expect(find.text('Tout afficher'), findsOneWidget);
      expect(find.text('Arsenal'), findsOneWidget);
      expect(find.text('Chelsea'), findsOneWidget);
      expect(find.text('Paris SG'), findsNothing);
      expect(
        find.byKey(const Key('football-competition-emblem')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('football-card-competition-emblem-match_eng')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('football-card-competition-emblem-match_fra')),
        findsNothing,
      );

      await tester.tap(find.text('Tout afficher'));
      await tester.pumpAndSettle();
      expect(find.text('Paris SG'), findsOneWidget);
      expect(find.text('Arsenal'), findsOneWidget);
      expect(
        find.byKey(const Key('football-competition-emblem')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('football-card-competition-emblem-match_eng')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('football-card-competition-emblem-match_fra')),
        findsOneWidget,
      );

      // Démonte l'écran pour annuler le rafraîchissement périodique.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets(
    'toucher NBA ouvre le basket filtré, Tout afficher retire le sport',
    (tester) async {
      tester.view.physicalSize = const Size(420, 4800);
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
            'matches': [
              _match(
                id: 'match_eng',
                competition: 'Premier League',
                homeTeam: 'Arsenal',
                awayTeam: 'Chelsea',
              ),
              _match(
                id: 'match_nba',
                competition: 'NBA',
                homeTeam: 'Lakers',
                awayTeam: 'Celtics',
                sport: 'basketball',
              ),
              _match(
                id: 'match_ncaab',
                competition: 'NCAA Men’s Basketball',
                homeTeam: 'Duke',
                awayTeam: 'Kansas',
                sport: 'basketball',
              ),
              _match(
                id: 'match_ncaaf',
                competition: 'NCAA Football',
                homeTeam: 'Alabama',
                awayTeam: 'Georgia',
                sport: 'american_football',
              ),
            ],
          });
        }
        if (path == '/api/football/bets/mine') {
          return _json({
            'success': true,
            'balanceGNF': 50000,
            'bets': const [],
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: CompetitionScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.text('NBA'));
        await tester.pumpAndSettle();

        expect(find.text('Tout afficher'), findsOneWidget);
        expect(find.text('Lakers'), findsOneWidget);
        expect(find.text('Celtics'), findsOneWidget);
        expect(find.text('Duke'), findsNothing);
        expect(find.text('Arsenal'), findsNothing);
        expect(find.text('Alabama'), findsNothing);

        await tester.tap(find.text('Tout afficher'));
        await tester.pumpAndSettle();
        expect(find.text('Arsenal'), findsOneWidget);
        expect(find.text('Duke'), findsOneWidget);
        expect(find.text('Alabama'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );
}
