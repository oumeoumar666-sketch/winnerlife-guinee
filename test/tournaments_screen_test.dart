import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/screens/tournament_detail_screen.dart';
import 'package:winnerlife/screens/tournaments_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _tournament({
  required String id,
  required String name,
  required String game,
  required String status,
  int entryFeeGNF = 10000,
  int maxPlayers = 32,
  int players = 0,
  int prizePoolGNF = 0,
  String format = 'swiss',
}) {
  return {
    'id': id,
    'name': name,
    'game': game,
    'format': format,
    'entryFeeGNF': entryFeeGNF,
    'maxPlayers': maxPlayers,
    'players': players,
    'rounds': 3,
    'moveTimeMs': 60000,
    'status': status,
    'prizePoolGNF': prizePoolGNF,
    'startsAt': '2026-12-30T18:00:00.000Z',
    'createdAt': '2026-12-20T09:00:00.000Z',
  };
}

void main() {
  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
  });

  testWidgets('la liste des tournois filtre par jeu et ouvre le détail', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => ApiService.authToken = null);

    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path == '/api/tournaments') {
        return _json({
          'success': true,
          'tournaments': [
            _tournament(
              id: 't_chess',
              name: 'Coupe de Conakry',
              game: 'chess',
              status: 'open',
              players: 3,
              prizePoolGNF: 30000,
            ),
            _tournament(
              id: 't_roulette',
              name: 'Roulette Express',
              game: 'roulette',
              status: 'running',
              entryFeeGNF: 5000,
              maxPlayers: 8,
              players: 8,
              format: 'knockout',
            ),
            _tournament(
              id: 't_slots',
              name: 'Slots Night',
              game: 'slots',
              status: 'finished',
              entryFeeGNF: 0,
              maxPlayers: 16,
              players: 10,
              prizePoolGNF: 50000,
            ),
          ],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    RouteSettings? pushed;
    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          onGenerateRoute: (settings) {
            if (settings.name == AppRoutes.tournament) {
              pushed = settings;
              return MaterialPageRoute<void>(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('Détail cible')),
              );
            }
            return MaterialPageRoute<void>(
              settings: settings,
              builder: (_) => const Scaffold(),
            );
          },
          home: const TournamentsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Tournois WinnerLife'), findsOneWidget);
      expect(find.text('Coupe de Conakry'), findsOneWidget);
      expect(find.text('Roulette Express'), findsOneWidget);
      expect(find.text('Slots Night'), findsOneWidget);
      expect(find.text('Inscriptions ouvertes'), findsOneWidget);
      expect(find.text('En cours'), findsOneWidget);
      expect(find.text('Terminé'), findsOneWidget);
      expect(find.text('10 000 GNF'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tournament-filter-roulette')));
      await tester.pumpAndSettle();
      expect(find.text('Roulette Express'), findsOneWidget);
      expect(find.text('Coupe de Conakry'), findsNothing);
      expect(find.text('Slots Night'), findsNothing);

      await tester.tap(find.byKey(const Key('tournament-card-t_roulette')));
      await tester.pumpAndSettle();
      expect(pushed?.name, AppRoutes.tournament);
      expect(pushed?.arguments, 't_roulette');
      expect(find.text('Détail cible'), findsOneWidget);
    }, () => client);
  });

  testWidgets('le détail d’un tournoi débite les frais en GNF via le serveur', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    ApiService.authToken = 'token-joueur';
    ApiService.userId = 'user_1';

    final joinRequests = <http.Request>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (request.method == 'GET' && path == '/api/tournaments/t_chess') {
        return _json({
          'success': true,
          'tournament': _tournament(
            id: 't_chess',
            name: 'Coupe de Conakry',
            game: 'chess',
            status: 'open',
            players: 5,
            prizePoolGNF: 50000,
          ),
        });
      }
      if (request.method == 'POST' && path == '/api/tournaments/t_chess/join') {
        joinRequests.add(request);
        return _json({
          'success': true,
          'duplicated': false,
          'newBalanceGNF': 40000,
          'transaction': {
            'id': 'tx_1',
            'kind': 'entry_fee',
            'amountGNF': -10000,
            'status': 'completed',
            'reference': 't_chess',
          },
          'tournament': _tournament(
            id: 't_chess',
            name: 'Coupe de Conakry',
            game: 'chess',
            status: 'open',
            players: 6,
            prizePoolGNF: 60000,
          ),
          'message': 'Inscription validée (6/32)',
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const TournamentDetailScreen(tournamentId: 't_chess'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Coupe de Conakry'), findsOneWidget);
      expect(find.text('5 / 32 joueurs inscrits'), findsOneWidget);
      expect(find.text("S'inscrire — 10 000 GNF"), findsOneWidget);

      await tester.tap(find.text("S'inscrire — 10 000 GNF"));
      await tester.pumpAndSettle();
      expect(find.text("Confirmer l'inscription"), findsOneWidget);
      expect(find.textContaining('10 000 GNF'), findsWidgets);

      await tester.tap(find.widgetWithText(FilledButton, "S'inscrire"));
      await tester.pumpAndSettle();

      expect(joinRequests, hasLength(1));
      final key = joinRequests.single.headers['idempotency-key'];
      expect(key, isNotNull);
      expect(key, isNotEmpty);
      expect(jsonDecode(joinRequests.single.body), isEmpty);
      expect(find.text('Inscription enregistrée'), findsOneWidget);
      expect(find.textContaining('solde : 40 000 GNF'), findsOneWidget);
    }, () => client);
  });
}
