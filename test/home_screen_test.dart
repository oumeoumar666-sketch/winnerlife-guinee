import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/models/public_app_config.dart';
import 'package:winnerlife/screens/home_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _profile({int balanceGNF = 50000}) => {
  'success': true,
  'userId': 'user_1',
  'displayName': 'Amina Diallo',
  'email': 'amina@example.com',
  'phone': '620000000',
  'balanceGNF': balanceGNF,
};

Map<String, dynamic> _publicSettings({
  bool maintenanceEnabled = false,
  String maintenanceMessage = 'L’application est momentanément en maintenance. Revenez dans quelques instants.',
  String announcement = '',
  Map<String, bool> games = const {
    'football': true,
    'roulette': true,
    'slots': true,
    'aviator': true,
    'chess': true,
    'tournaments': true,
  },
}) => {
  'success': true,
  'maintenanceEnabled': maintenanceEnabled,
  'maintenanceMessage': maintenanceMessage,
  'announcement': announcement,
  'games': games,
  'updatedAt': '2026-12-21T10:00:00.000Z',
};

Widget _app({
  required VoidCallback onOpenCompetitions,
  required VoidCallback onOpenGames,
}) {
  return MaterialApp(
    theme: AppTheme.dark(),
    home: HomeScreen(
      onOpenCompetitions: onOpenCompetitions,
      onOpenGames: onOpenGames,
    ),
  );
}

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = 'amina@example.com';
    ApiService.phone = '620000000';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  testWidgets('l’accueil affiche l’annonce et masque les jeux désactivés', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final requests = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      requests.add('${request.method} $path');
      if (path == '/api/settings/public') {
        return _json(
          _publicSettings(
            announcement: 'Grand tournoi d’échecs samedi à 18 h !',
            games: const {
              'football': true,
              'roulette': false,
              'slots': true,
              'aviator': true,
              'chess': true,
              'tournaments': true,
            },
          ),
        );
      }
      if (path == '/api/me') return _json(_profile());
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    var competitionsOpened = 0;
    var gamesOpened = 0;

    await http.runWithClient(() async {
      await tester.pumpWidget(
        _app(
          onOpenCompetitions: () => competitionsOpened++,
          onOpenGames: () => gamesOpened++,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('SOLDE DISPONIBLE'), findsOneWidget);
      expect(find.text('50 000'), findsOneWidget);
      expect(find.text('ANNONCE'), findsOneWidget);
      expect(
        find.text('Grand tournoi d’échecs samedi à 18 h !'),
        findsOneWidget,
      );

      // Roulette désactivée par l'administration : masquée de l'accueil.
      expect(find.text('Roulette'), findsNothing);
      expect(find.text('Échecs'), findsWidgets);
      expect(find.text('Aviator'), findsWidgets);
      expect(find.text('Machine à sous'), findsWidgets);
      expect(find.text('Football'), findsOneWidget);
      expect(find.text('Tournois d’échecs'), findsOneWidget);

      await tester.tap(find.text('Tout voir'));
      await tester.pump();
      expect(gamesOpened, 1);

      await tester.tap(find.text('Compétitions'));
      await tester.pump();
      expect(competitionsOpened, 1);

      expect(requests, contains('GET /api/settings/public'));
      expect(requests, contains('GET /api/me'));
    }, () => client);
  });

  testWidgets('la maintenance remplace l’accueil puis se lève au réessai', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var maintenance = true;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/settings/public') {
        return _json(
          _publicSettings(
            maintenanceEnabled: maintenance,
            maintenanceMessage: 'Retour prévu à 18 h.',
            announcement: 'Merci de votre patience.',
          ),
        );
      }
      if (path == '/api/me') {
        if (maintenance) {
          return _json({
            'success': false,
            'error': 'L’application est en maintenance.',
            'code': 'maintenance',
          }, status: 503);
        }
        return _json(_profile(balanceGNF: 75000));
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        _app(onOpenCompetitions: () {}, onOpenGames: () {}),
      );
      await tester.pumpAndSettle();

      expect(find.text('Maintenance en cours'), findsOneWidget);
      expect(find.text('Retour prévu à 18 h.'), findsOneWidget);
      expect(find.text('Merci de votre patience.'), findsOneWidget);
      expect(find.text('SOLDE DISPONIBLE'), findsNothing);
      expect(find.text('Univers de jeu'), findsNothing);

      maintenance = false;
      await tester.tap(find.text('Réessayer'));
      await tester.pumpAndSettle();

      expect(find.text('Maintenance en cours'), findsNothing);
      expect(find.text('SOLDE DISPONIBLE'), findsOneWidget);
      expect(find.text('75 000'), findsOneWidget);
      expect(find.text('Univers de jeu'), findsOneWidget);
    }, () => client);
  });

  testWidgets('tous les jeux désactivés affichent un état vide explicite', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/settings/public') {
        return _json(
          _publicSettings(
            games: const {
              'football': false,
              'roulette': false,
              'slots': false,
              'aviator': false,
              'chess': false,
              'tournaments': false,
            },
          ),
        );
      }
      if (path == '/api/me') return _json(_profile());
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        _app(onOpenCompetitions: () {}, onOpenGames: () {}),
      );
      await tester.pumpAndSettle();

      expect(find.text('Aucun jeu disponible pour le moment'), findsOneWidget);
      expect(
        find.text('Les jeux sont momentanément désactivés'),
        findsOneWidget,
      );
      expect(find.text('Tout voir'), findsNothing);
      expect(find.text('Football'), findsNothing);
      expect(find.text('Machine à sous'), findsNothing);
      expect(find.text('Tournois d’échecs'), findsNothing);
      expect(find.text('Compétitions'), findsNothing);
      expect(find.text('Portefeuille'), findsOneWidget);
    }, () => client);
  });

  test(
    'PublicAppConfig lit les réglages publics et retombe sur les défauts',
    () {
      const fallback = PublicAppConfig();
      expect(fallback.maintenanceEnabled, isFalse);
      expect(fallback.isGameEnabled('football'), isTrue);
      expect(fallback.hasAnnouncement, isFalse);
      expect(
        fallback.displayMaintenanceMessage,
        PublicAppConfig.defaultMaintenanceMessage,
      );

      final error = PublicAppConfig.fromResponse({
        'success': false,
        'error': 'Connexion impossible',
      });
      expect(error.maintenanceEnabled, isFalse);
      expect(error.isGameEnabled('chess'), isTrue);

      final parsed = PublicAppConfig.fromResponse({
        'success': true,
        'maintenanceEnabled': true,
        'maintenanceMessage': '  Retour à 20 h.  ',
        'announcement': '  Annonce importante  ',
        'games': {'football': false, 'chess': true, 'inconnu': false},
      });
      expect(parsed.maintenanceEnabled, isTrue);
      expect(parsed.maintenanceMessage, 'Retour à 20 h.');
      expect(parsed.announcement, 'Annonce importante');
      expect(parsed.hasAnnouncement, isTrue);
      expect(parsed.isGameEnabled('football'), isFalse);
      expect(parsed.isGameEnabled('chess'), isTrue);
      // Clé absente de la réponse : jeu considéré actif.
      expect(parsed.isGameEnabled('roulette'), isTrue);
      expect(parsed.games.containsKey('inconnu'), isFalse);

      final emptyMessage = PublicAppConfig.fromResponse({
        'success': true,
        'maintenanceEnabled': true,
        'maintenanceMessage': '   ',
        'games': null,
      });
      expect(
        emptyMessage.displayMaintenanceMessage,
        PublicAppConfig.defaultMaintenanceMessage,
      );
      expect(emptyMessage.allGamesDisabled, isFalse);
    },
  );
}
