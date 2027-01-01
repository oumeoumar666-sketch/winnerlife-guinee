import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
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

Map<String, dynamic> _match({
  required String id,
  String homeTeam = 'Horoya AC',
  String awayTeam = 'Hafia FC',
  String? competition = 'Ligue 1 Guinée',
  String sport = 'football',
  String status = 'open',
  bool bettingOpen = true,
  DateTime? startsAt,
  Map<String, dynamic>? live,
}) {
  final start =
      startsAt ?? DateTime.now().toUtc().add(const Duration(hours: 2));
  return {
    'id': id,
    'homeTeam': homeTeam,
    'awayTeam': awayTeam,
    'competition': competition,
    'sport': sport,
    'startsAt': start.toIso8601String(),
    'status': status,
    'bettingOpen': bettingOpen,
    'markets': {
      'matchResult': {
        'enabled': true,
        'odds': {'home': 1.85, 'draw': 3.4, 'away': 4.2},
      },
    },
    'score': null,
    'live': live,
    'result': null,
  };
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
  VoidCallback? onOpenCoupon,
}) {
  return MaterialApp(
    theme: AppTheme.dark(),
    home: HomeScreen(
      onOpenCompetitions: onOpenCompetitions,
      onOpenGames: onOpenGames,
      onOpenCoupon: onOpenCoupon,
    ),
  );
}

void main() {
  setUp(() {
    footballCouponCart.clear();
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = 'amina@example.com';
    ApiService.phone = '620000000';
  });

  tearDown(() {
    footballCouponCart.clear();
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
      expect(find.text('Tournois WinnerLife'), findsOneWidget);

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
              'mines': false,
              'plinko': false,
              'wheel': false,
              'penalty': false,
              'virtual': false,
              'loto': false,
              'jackpot': false,
              'chess': false,
              'tournaments': false,
              'challenges': false,
              'pronostics': false,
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
      expect(find.text('Tournois WinnerLife'), findsNothing);
      expect(find.text('Compétitions'), findsNothing);
      expect(find.text('Portefeuille'), findsOneWidget);
    }, () => client);
  });

  testWidgets(
    'l’accueil montre le direct, les matchs à venir sur 48 h et remplit le coupon',
    (tester) async {
      tester.view.physicalSize = const Size(420, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.now().toUtc();
      final liveMatch = _match(
        id: 'live_1',
        homeTeam: 'Arsenal',
        awayTeam: 'Chelsea',
        competition: 'Premier League',
        status: 'live',
        bettingOpen: false,
        startsAt: now.subtract(const Duration(hours: 1)),
        live: {
          'homeGoals': 2,
          'awayGoals': 1,
          'minute': 67,
          'period': '2e mi-temps',
        },
      );
      final upcoming = _match(
        id: 'up_1',
        startsAt: now.add(const Duration(hours: 2)),
      );
      final farMatch = _match(
        id: 'far_1',
        homeTeam: 'Barcelona',
        awayTeam: 'Real Madrid',
        competition: 'LaLiga',
        startsAt: now.add(const Duration(hours: 72)),
      );
      final pastMatch = _match(
        id: 'past_1',
        homeTeam: 'Bordeaux',
        awayTeam: 'Nantes',
        competition: 'Ligue 2',
        startsAt: now.subtract(const Duration(hours: 2)),
      );
      final duplicateSlot = _match(
        id: 'up_dup',
        startsAt: now.add(const Duration(hours: 2)),
      );
      final nbaMatch = _match(
        id: 'nba_1',
        homeTeam: 'Lakers',
        awayTeam: 'Celtics',
        competition: 'NBA',
        sport: 'basketball',
        startsAt: now.add(const Duration(hours: 5)),
      );

      final matchQueries = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') {
          return _json(_publicSettings());
        }
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/football/matches') {
          final query = request.url.query;
          matchQueries.add(query);
          final status = request.url.queryParameters['status'] ?? '';
          if (status == 'live') {
            return _json({
              'success': true,
              'matches': [liveMatch],
            });
          }
          if (status == 'upcoming') {
            return _json({
              'success': true,
              'matches': [
                farMatch,
                pastMatch,
                duplicateSlot,
                upcoming,
                nbaMatch,
                upcoming,
              ],
            });
          }
          return _json({'success': true, 'matches': const []});
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      var couponOpened = 0;

      await http.runWithClient(() async {
        await tester.pumpWidget(
          _app(
            onOpenCompetitions: () {},
            onOpenGames: () {},
            onOpenCoupon: () => couponOpened++,
          ),
        );
        await tester.pumpAndSettle();

        expect(matchQueries, contains('limit=100&status=live'));
        expect(matchQueries, contains('limit=100&status=upcoming'));

        // Direct : score, minute et statut serveur.
        expect(find.byKey(const Key('home-live-match-live_1')), findsOneWidget);
        expect(find.text("En direct · 67'"), findsOneWidget);
        expect(find.text('2 – 1'), findsOneWidget);
        expect(find.text('Arsenal'), findsOneWidget);
        expect(find.text('Chelsea'), findsOneWidget);
        // Pas de cotes rapides sur un match en direct sans paris ouverts.
        expect(
          find.byKey(const Key('home-quick-odd-live_1-home')),
          findsNothing,
        );

        // À venir : uniquement dans les 48 h, sans doublon d'identifiant ni
        // d'affiche horaire, et matchs passés / lointains exclus.
        expect(
          find.byKey(const Key('home-upcoming-match-up_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('home-upcoming-match-far_1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('home-upcoming-match-past_1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('home-upcoming-match-up_dup')),
          findsNothing,
        );

        // Basket : libellé de sport et deux issues seulement (pas de nul).
        expect(find.text('Basketball'), findsOneWidget);
        expect(
          find.byKey(const Key('home-quick-odd-nba_1-home')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('home-quick-odd-nba_1-away')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('home-quick-odd-nba_1-draw')),
          findsNothing,
        );

        // Le classement n'est plus sur l'accueil.
        expect(find.text('Classement'), findsNothing);
        expect(find.text('Mon coupon'), findsOneWidget);

        // Ajout d'une cote rapide au coupon partagé.
        final oddTile = find.byKey(const Key('home-quick-odd-up_1-home'));
        await tester.ensureVisible(oddTile);
        await tester.pumpAndSettle();
        await tester.tap(oddTile);
        await tester.pumpAndSettle();

        expect(footballCouponCart.count, 1);
        expect(footballCouponCart.selectionForMatch('up_1')?.selection, 'home');
        expect(find.textContaining('Ajouté au coupon'), findsOneWidget);
        expect(find.byKey(const Key('football-combo-bar')), findsOneWidget);
        expect(find.text('Combiné : 1 sélection'), findsOneWidget);

        // Second appui sur la même cote : la sélection est retirée.
        await tester.tap(oddTile);
        await tester.pumpAndSettle();
        expect(footballCouponCart.isEmpty, isTrue);
        expect(find.byKey(const Key('football-combo-bar')), findsNothing);

        // Réajout puis ouverture du coupon via le bandeau et le raccourci.
        await tester.tap(oddTile);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('football-combo-bar')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('football-combo-bar')));
        await tester.pump();
        expect(couponOpened, 1);

        await tester.ensureVisible(find.text('Mon coupon'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mon coupon'));
        await tester.pump();
        expect(couponOpened, 2);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'l’accueil signale les matchs indisponibles puis les recharge au réessai',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var matchCalls = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') {
          return _json(_publicSettings());
        }
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/football/matches') {
          matchCalls += 1;
          if (matchCalls <= 2) {
            return _json({
              'success': false,
              'error': 'Service matchs indisponible',
            }, status: 503);
          }
          final status = request.url.queryParameters['status'] ?? '';
          return _json({
            'success': true,
            'matches': status == 'upcoming'
                ? [
                    _match(
                      id: 'up_1',
                      startsAt: DateTime.now().toUtc().add(
                        const Duration(hours: 3),
                      ),
                    ),
                  ]
                : const [],
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          _app(onOpenCompetitions: () {}, onOpenGames: () {}),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('home-matches-error')), findsOneWidget);
        expect(
          find.text('Matchs indisponibles pour le moment'),
          findsOneWidget,
        );
        expect(find.text('Service matchs indisponible'), findsOneWidget);

        await tester.tap(find.text('Réessayer'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('home-matches-error')), findsNothing);
        expect(
          find.byKey(const Key('home-upcoming-match-up_1')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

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
