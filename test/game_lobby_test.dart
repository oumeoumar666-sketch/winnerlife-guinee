import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/main.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
  });

  testWidgets('le lobby propose de créer, lister et rejoindre une partie', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const MaterialApp(
        home: GameRoomScreen(gameId: 'chess_online', gameTitle: 'Échecs'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Créer une partie'), findsOneWidget);
    expect(find.text('Parties ouvertes'), findsOneWidget);
    expect(find.text('Rejoindre par code'), findsOneWidget);
    expect(find.text('Cadence (temps par coup)'), findsOneWidget);
    expect(find.text('1 min'), findsOneWidget);
    expect(find.text('10 min'), findsOneWidget);

    // Le classement d'échecs vit dans le salon du jeu, avec les tournois.
    expect(find.byKey(const Key('chess-leaderboard-card')), findsOneWidget);
    expect(find.text('Classement des échecs'), findsOneWidget);
    expect(find.text('Victoire = 3 points · Nulle = 1 point'), findsOneWidget);

    // Sans session, le salon ne peut pas interroger le serveur : il doit le
    // dire clairement au lieu d'afficher une liste vide trompeuse.
    expect(
      find.text('Connectez-vous pour voir les parties en attente.'),
      findsOneWidget,
    );
  });

  testWidgets('le classement des échecs s’ouvre depuis le salon du jeu', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/games/open') {
        return _json({'success': true, 'games': const []});
      }
      if (path == '/api/tournaments') {
        return _json({'success': true, 'tournaments': const []});
      }
      if (path == '/api/games/leaderboard') {
        return _json({
          'success': true,
          'leaderboard': const [
            {
              'rank': 1,
              'userId': 'user_1',
              'displayName': 'Amina Diallo',
              'games': 3,
              'wins': 2,
              'draws': 1,
              'losses': 0,
              'points': 7,
            },
          ],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          routes: {AppRoutes.leaderboard: (_) => const LeaderboardScreen()},
          home: const GameRoomScreen(
            gameId: 'chess_online',
            gameTitle: 'Échecs',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byKey(const Key('chess-leaderboard-card'));
      expect(card, findsOneWidget);
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();

      expect(find.text('Classement des échecs'), findsOneWidget);
      expect(find.text('Amina Diallo (vous)'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(
        find.text(
          'Victoire = 3 points • Nulle = 1 point. '
          'Les parties sont arbitrées et archivées par le serveur.',
        ),
        findsOneWidget,
      );
      expect(find.text('3 parties • 2 V • 1 N • 0 D'), findsOneWidget);
    }, () => client);
  });
}
