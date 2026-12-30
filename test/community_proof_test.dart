import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/models/public_stats.dart';
import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/screens/demo_screen.dart';
import 'package:winnerlife/screens/home_screen.dart';
import 'package:winnerlife/services/firebase_auth_client.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void _useTallView(WidgetTester tester, {double height = 2600}) {
  tester.view.physicalSize = Size(420, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Map<String, dynamic> _statsResponse({bool empty = false}) => {
  'success': true,
  'playersCount': empty ? 0 : 2,
  'betsCount': empty ? 0 : 12,
  'totalWonGNF': empty ? 0 : 1200000,
  'activeTournaments': empty ? 0 : 1,
  'recentWinners': empty
      ? <Map<String, dynamic>>[]
      : [
          {
            'name': 'Amina D.',
            'label': 'Victoire Horoya AC',
            'category': 'football',
            'amountGNF': 3700,
            'at': DateTime.now().toUtc().toIso8601String(),
          },
          {
            'name': 'Joueur 6901',
            'label': 'Roulette',
            'category': 'casino',
            'amountGNF': 25000,
            'at': DateTime.now()
                .toUtc()
                .subtract(const Duration(days: 1))
                .toIso8601String(),
          },
        ],
  'generatedAt': DateTime.now().toUtc().toIso8601String(),
};

Map<String, dynamic> _settings() => {
  'success': true,
  'maintenanceEnabled': false,
  'maintenanceMessage': 'Retour prévu à 18 h.',
  'announcement': '',
  'games': const {
    'football': false,
    'roulette': true,
    'slots': true,
    'aviator': true,
    'chess': true,
    'tournaments': true,
  },
  'updatedAt': '2026-12-25T10:00:00.000Z',
};

Map<String, dynamic> _profile() => {
  'success': true,
  'userId': 'user_1',
  'displayName': 'Amina Diallo',
  'email': 'amina@example.com',
  'phone': '620000000',
  'balanceGNF': 50000,
};

void main() {
  setUp(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  group('modèle PublicStats', () {
    test('lit les agrégats et les gagnants abrégés', () {
      final stats = PublicStats.fromResponse(_statsResponse());
      expect(stats, isNotNull);
      expect(stats!.playersCount, 2);
      expect(stats.betsCount, 12);
      expect(stats.totalWonGNF, 1200000);
      expect(stats.activeTournaments, 1);
      expect(stats.hasCommunity, isTrue);
      expect(stats.hasActivity, isTrue);
      expect(stats.recentWinners, hasLength(2));
      expect(stats.recentWinners.first.name, 'Amina D.');
      expect(stats.recentWinners.first.category, 'football');
      expect(stats.recentWinners.last.label, 'Roulette');
      expect(stats.recentWinners.last.at, isNotNull);
    });

    test('ignore les entrées invalides et les réponses en échec', () {
      expect(
        PublicStats.fromResponse({'success': false, 'playersCount': 99}),
        isNull,
      );
      final stats = PublicStats.fromResponse({
        'success': true,
        'playersCount': 1,
        'betsCount': 0,
        'totalWonGNF': 0,
        'recentWinners': [
          {'name': '', 'amountGNF': 500},
          {'name': 'Amina D.', 'amountGNF': 0},
          {'name': 'Amina D.', 'amountGNF': '1500', 'at': 'pas-une-date'},
        ],
      });
      expect(stats, isNotNull);
      expect(stats!.hasCommunity, isTrue);
      expect(stats.hasActivity, isTrue);
      expect(stats.recentWinners, hasLength(1));
      expect(stats.recentWinners.single.amountGNF, 1500);
      expect(stats.recentWinners.single.at, isNull);
      expect(stats.recentWinners.single.label, 'Gain WinnerLife');
      final idle = PublicStats.fromResponse({
        'success': true,
        'playersCount': 1,
        'betsCount': 0,
        'totalWonGNF': 0,
        'recentWinners': const [],
      });
      expect(idle!.hasCommunity, isTrue);
      expect(idle.hasActivity, isFalse);
    });
  });

  testWidgets(
    'la page démo affiche la communauté réelle et les derniers gains abrégés',
    (tester) async {
      _useTallView(tester);
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') return _json(_settings());
        if (path == '/api/stats/public') return _json(_statsResponse());
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.dark(), home: const DemoScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('community-highlights')), findsOneWidget);
        expect(find.text('2 joueurs nous font confiance'), findsOneWidget);
        expect(find.text('1,2 M GNF'), findsOneWidget);
        expect(find.byKey(const Key('winners-feed')), findsOneWidget);
        expect(find.text('Derniers gains sur WinnerLife'), findsOneWidget);
        expect(find.text('Amina D.'), findsOneWidget);
        expect(find.text('+3 700 GNF'), findsOneWidget);
        expect(find.text('Joueur 6901'), findsOneWidget);
        expect(find.text('+25 000 GNF'), findsOneWidget);
        // Jamais de nom complet ni de contact.
        expect(find.text('Amina Diallo'), findsNothing);
        // Badges de confiance factuels dans le hero.
        expect(find.text('Mobile Money'), findsOneWidget);
        expect(find.text('Validation serveur'), findsOneWidget);
        expect(find.text('Inscription gratuite'), findsOneWidget);
      }, () => client);
    },
  );

  testWidgets('la page démo n’invente aucune preuve sociale sans données', (
    tester,
  ) async {
    _useTallView(tester);
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/settings/public') return _json(_settings());
      if (path == '/api/stats/public') {
        return _json(_statsResponse(empty: true));
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.dark(), home: const DemoScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('demo-screen')), findsOneWidget);
      expect(find.byKey(const Key('community-highlights')), findsNothing);
      expect(find.byKey(const Key('winners-feed')), findsNothing);
      expect(find.textContaining('nous font confiance'), findsNothing);
      expect(find.text('Derniers gains sur WinnerLife'), findsNothing);
    }, () => client);
  });

  testWidgets(
    'la connexion affiche le bandeau de communauté quand elle existe',
    (tester) async {
      _useTallView(tester, height: 1600);
      final client = MockClient((request) async {
        if (request.url.path == '/api/stats/public') {
          return _json(_statsResponse());
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: const AuthScreen(
              firebaseConfig: FirebasePublicConfig(
                projectId: 'winnerlife-test',
                apiKey: 'cle-publique',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('auth-social-proof')), findsOneWidget);
        expect(find.text('2 joueurs nous font confiance'), findsOneWidget);
        expect(
          find.text('12 paris · 1,2 M GNF de gains versés'),
          findsOneWidget,
        );
      }, () => client);
    },
  );

  testWidgets(
    'l’accueil joueur montre la communauté réelle sans donner de contact',
    (tester) async {
      _useTallView(tester);
      ApiService.authToken = 'token_test';
      ApiService.userId = 'user_1';
      ApiService.displayName = 'Amina Diallo';
      ApiService.email = 'amina@example.com';
      ApiService.phone = '620000000';
      final requests = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        requests.add('${request.method} $path');
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/settings/public') return _json(_settings());
        if (path == '/api/stats/public') return _json(_statsResponse());
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: HomeScreen(onOpenCompetitions: () {}, onOpenGames: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(requests, contains('GET /api/stats/public'));
        expect(find.byKey(const Key('community-highlights')), findsOneWidget);
        expect(find.byKey(const Key('winners-feed')), findsOneWidget);
        expect(find.text('Amina D.'), findsOneWidget);
        // Le nom complet reste dans l'en-tête ; le fil des gains est abrégé
        // et aucun contact n'est affiché.
        expect(find.text('BONJOUR, Amina Diallo'), findsOneWidget);
        expect(find.textContaining('620000000'), findsNothing);
        expect(find.textContaining('amina@example.com'), findsNothing);
        expect(find.text('+3 700 GNF'), findsOneWidget);
      }, () => client);
    },
  );

  testWidgets('l’accueil masque la communauté si aucun chiffre réel n’existe', (
    tester,
  ) async {
    _useTallView(tester);
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = 'amina@example.com';
    ApiService.phone = '620000000';
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/me') return _json(_profile());
      if (path == '/api/settings/public') return _json(_settings());
      if (path == '/api/stats/public') {
        return _json(_statsResponse(empty: true));
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: HomeScreen(onOpenCompetitions: () {}, onOpenGames: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('SOLDE DISPONIBLE'), findsOneWidget);
      expect(find.byKey(const Key('community-highlights')), findsNothing);
      expect(find.byKey(const Key('winners-feed')), findsNothing);
    }, () => client);
  });
}
