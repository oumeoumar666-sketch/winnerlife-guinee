import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/screens/demo_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

Map<String, dynamic> _settings({
  bool maintenanceEnabled = false,
  String maintenanceMessage = 'Retour prévu à 18 h.',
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
  'updatedAt': '2026-12-25T10:00:00.000Z',
};

const _firebaseConfigResponse = {
  'success': true,
  'firebaseLoginEnabled': true,
  'firebase': {'projectId': 'winnerlife-test', 'apiKey': 'cle-publique'},
};

Map<String, dynamic> _match({
  required String id,
  String homeTeam = 'Horoya AC',
  String awayTeam = 'Hafia FC',
  String competition = 'Ligue 1 Guinée',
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

Widget _demoApp() {
  return MaterialApp(
    theme: AppTheme.dark(),
    onGenerateRoute: AppRouter.onGenerateRoute,
    home: const DemoScreen(),
  );
}

void _useTallView(WidgetTester tester, {double height = 2600}) {
  tester.view.physicalSize = Size(420, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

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

  testWidgets(
    'la page démo affiche Inscription et Connexion en haut, le portefeuille '
    'fictif et les matchs publics',
    (tester) async {
      _useTallView(tester);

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
      final upcomingMatch = _match(
        id: 'up_1',
        startsAt: now.add(const Duration(hours: 2)),
      );

      final requests = <String>[];
      final matchQueries = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        requests.add('${request.method} $path');
        if (path == '/api/settings/public') {
          return _json(_settings());
        }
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
              'matches': [upcomingMatch],
            });
          }
          return _json({'success': true, 'matches': const []});
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_demoApp());
        await tester.pumpAndSettle();

        // Boutons d'authentification en haut de la page.
        expect(find.byKey(const Key('demo-signin-button')), findsOneWidget);
        expect(find.byKey(const Key('demo-signup-button')), findsOneWidget);
        expect(find.text('Connexion'), findsOneWidget);
        expect(find.text('Inscription'), findsOneWidget);
        expect(find.text('MODE DÉMO · SANS COMPTE'), findsOneWidget);

        // Portefeuille de démonstration compact : solde fictif affiché.
        final wallet = find.byKey(const Key('demo-wallet-card'));
        expect(wallet, findsOneWidget);
        expect(find.text('PORTEFEUILLE DÉMO'), findsOneWidget);
        expect(find.text('SOLDE FICTIF'), findsOneWidget);
        expect(find.text('100 000'), findsOneWidget);
        expect(find.text('GNF'), findsOneWidget);
        expect(find.byKey(const Key('demo-deposit-button')), findsOneWidget);
        expect(find.byKey(const Key('demo-withdraw-button')), findsOneWidget);

        // Les boutons sont bien situés au-dessus du portefeuille.
        final headerTop = tester
            .getTopLeft(find.byKey(const Key('demo-signin-button')))
            .dy;
        final walletTop = tester.getTopLeft(wallet).dy;
        expect(headerTop, lessThan(walletTop));

        // Matchs publics : direct et à venir avec cotes en aperçu.
        expect(find.byKey(const Key('demo-match-live_1')), findsOneWidget);
        expect(find.text('2 – 1'), findsOneWidget);
        expect(find.byKey(const Key('demo-match-up_1')), findsOneWidget);
        expect(find.text('Horoya AC'), findsOneWidget);
        expect(find.text('Hafia FC'), findsOneWidget);
        expect(
          find.byKey(const Key('demo-quick-odd-up_1-home')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('demo-quick-odd-up_1-draw')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('demo-quick-odd-up_1-away')),
          findsOneWidget,
        );
        // Pas de cotes rapides sur le direct dont les paris sont fermés.
        expect(
          find.byKey(const Key('demo-quick-odd-live_1-home')),
          findsNothing,
        );

        // Univers de jeu et arguments pour créer un compte.
        expect(find.byKey(const Key('demo-game-roulette')), findsOneWidget);
        expect(find.byKey(const Key('demo-game-chess')), findsOneWidget);
        expect(find.text('Univers de jeu'), findsOneWidget);
        expect(find.text('Pourquoi créer un compte ?'), findsOneWidget);

        // Aucun appel authentifié n'est fait par la page publique.
        expect(requests, contains('GET /api/settings/public'));
        expect(requests, isNot(contains('GET /api/me')));
        expect(matchQueries, contains('limit=100&status=live'));
        expect(matchQueries, contains('limit=100&status=upcoming'));

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'Connexion ouvre la connexion et Inscription ouvre directement la '
    'création de compte',
    (tester) async {
      _useTallView(tester);

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') return _json(_settings());
        if (path == '/api/football/matches') {
          return _json({'success': true, 'matches': const []});
        }
        if (path == '/api/auth/config') {
          return _json(_firebaseConfigResponse);
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_demoApp());
        await tester.pumpAndSettle();

        // Bouton Connexion : formulaire de connexion Firebase.
        await tester.tap(find.byKey(const Key('demo-signin-button')));
        await tester.pumpAndSettle();

        expect(find.byType(AuthScreen), findsOneWidget);
        expect(
          tester.widget<AuthScreen>(find.byType(AuthScreen)).startInSignUp,
          isFalse,
        );
        expect(find.text('Bienvenue dans l’arène'), findsOneWidget);
        expect(find.text('Se connecter'), findsOneWidget);
        expect(find.text('Mot de passe oublié ?'), findsOneWidget);
        expect(find.byKey(const Key('auth-back')), findsOneWidget);

        // Retour à la page démo sans créer de compte.
        await tester.tap(find.byKey(const Key('auth-back')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthScreen), findsNothing);
        expect(find.byKey(const Key('demo-screen')), findsOneWidget);

        // Bouton Inscription : formulaire de création de compte direct.
        await tester.tap(find.byKey(const Key('demo-signup-button')));
        await tester.pumpAndSettle();

        expect(find.byType(AuthScreen), findsOneWidget);
        expect(
          tester.widget<AuthScreen>(find.byType(AuthScreen)).startInSignUp,
          isTrue,
        );
        expect(find.text('Crée ton compte'), findsOneWidget);
        expect(find.text('Créer mon compte'), findsOneWidget);
        expect(find.text('Confirmer le mot de passe'), findsOneWidget);
        expect(find.text('Déjà un compte ? Se connecter'), findsOneWidget);

        await tester.tap(find.byKey(const Key('auth-back')));
        await tester.pumpAndSettle();
        expect(find.byType(AuthScreen), findsNothing);
        expect(find.byKey(const Key('demo-screen')), findsOneWidget);
      }, () => client);
    },
  );

  testWidgets('les actions de la démo demandent un compte avant de continuer', (
    tester,
  ) async {
    _useTallView(tester);

    final now = DateTime.now().toUtc();
    final upcomingMatch = _match(
      id: 'up_1',
      startsAt: now.add(const Duration(hours: 2)),
    );
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/settings/public') return _json(_settings());
      if (path == '/api/football/matches') {
        final status = request.url.queryParameters['status'] ?? '';
        return _json({
          'success': true,
          'matches': status == 'upcoming' ? [upcomingMatch] : const [],
        });
      }
      if (path == '/api/auth/config') {
        return _json(_firebaseConfigResponse);
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_demoApp());
      await tester.pumpAndSettle();

      // Déposer : explication puis inscription directe.
      await tester.tap(find.byKey(const Key('demo-deposit-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('demo-account-sheet')), findsOneWidget);
      expect(find.text('Crée ton compte pour continuer'), findsOneWidget);
      expect(
        find.textContaining('déposer de l’argent Mobile Money'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('demo-sheet-signup')));
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(
        tester.widget<AuthScreen>(find.byType(AuthScreen)).startInSignUp,
        isTrue,
      );
      await tester.tap(find.byKey(const Key('auth-back')));
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsNothing);
      expect(find.byKey(const Key('demo-screen')), findsOneWidget);

      // Cote rapide : la feuille propose connexion ou inscription.
      final odd = find.byKey(const Key('demo-quick-odd-up_1-home'));
      await tester.ensureVisible(odd);
      await tester.pumpAndSettle();
      await tester.tap(odd);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('demo-account-sheet')), findsOneWidget);
      expect(
        find.textContaining('parier sur Horoya AC – Hafia FC'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('demo-sheet-signin')));
      await tester.pumpAndSettle();
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(
        tester.widget<AuthScreen>(find.byType(AuthScreen)).startInSignUp,
        isFalse,
      );
      await tester.tap(find.byKey(const Key('auth-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('demo-screen')), findsOneWidget);

      // Carte d'univers : « Continuer la visite » referme sans naviguer.
      final game = find.byKey(const Key('demo-game-roulette'));
      await tester.ensureVisible(game);
      await tester.pumpAndSettle();
      await tester.tap(game);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('demo-account-sheet')), findsOneWidget);
      expect(
        find.text('Crée un compte pour jouer à Roulette en mode réel.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('demo-sheet-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('demo-account-sheet')), findsNothing);
      expect(find.byType(AuthScreen), findsNothing);
      expect(find.byKey(const Key('demo-screen')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets('la maintenance masque la démo puis se lève au réessai', (
    tester,
  ) async {
    _useTallView(tester, height: 1800);

    var maintenance = true;
    var matchCalls = 0;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/settings/public') {
        return _json(
          _settings(
            maintenanceEnabled: maintenance,
            maintenanceMessage: 'Retour prévu à 18 h.',
          ),
        );
      }
      if (path == '/api/football/matches') {
        matchCalls += 1;
        return _json({'success': true, 'matches': const []});
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_demoApp());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('demo-maintenance')), findsOneWidget);
      expect(find.text('Maintenance en cours'), findsOneWidget);
      expect(find.text('Retour prévu à 18 h.'), findsOneWidget);
      expect(find.byKey(const Key('demo-wallet-card')), findsNothing);
      // Même en maintenance, les boutons d'entrée restent accessibles.
      expect(find.byKey(const Key('demo-signin-button')), findsOneWidget);
      expect(find.byKey(const Key('demo-signup-button')), findsOneWidget);
      expect(matchCalls, 0);

      maintenance = false;
      await tester.tap(find.text('Réessayer'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('demo-maintenance')), findsNothing);
      expect(find.byKey(const Key('demo-wallet-card')), findsOneWidget);
      expect(find.text('100 000'), findsOneWidget);
      expect(matchCalls, 2);
    }, () => client);
  });

  testWidgets('annonce, jeux désactivés et matchs indisponibles sont gérés', (
    tester,
  ) async {
    _useTallView(tester, height: 2000);

    var matchCalls = 0;
    final requests = <String>[];
    final client = MockClient((request) async {
      final path = request.url.path;
      requests.add('${request.method} $path');
      if (path == '/api/settings/public') {
        return _json(
          _settings(
            announcement: 'Tournoi spécial ce week-end.',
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
      if (path == '/api/football/matches') {
        matchCalls += 1;
        return _json({'success': true, 'matches': const []});
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(_demoApp());
      await tester.pumpAndSettle();

      expect(find.text('ANNONCE'), findsOneWidget);
      expect(find.text('Tournoi spécial ce week-end.'), findsOneWidget);
      expect(find.byKey(const Key('demo-games-empty')), findsOneWidget);
      expect(find.text('Roulette'), findsNothing);
      expect(find.text('Échecs'), findsNothing);
      // Football désactivé : aucun appel aux matchs, aucun bandeau match.
      expect(find.text('Matchs en direct & à venir'), findsNothing);
      expect(matchCalls, 0);
      expect(requests, isNot(contains('GET /api/football/matches')));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets(
    'les matchs indisponibles affichent un état d’erreur puis se rechargent',
    (tester) async {
      _useTallView(tester, height: 2200);

      var matchCalls = 0;
      final now = DateTime.now().toUtc();
      final upcomingMatch = _match(
        id: 'up_1',
        startsAt: now.add(const Duration(hours: 3)),
      );
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') return _json(_settings());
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
            'matches': status == 'upcoming' ? [upcomingMatch] : const [],
          });
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_demoApp());
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('demo-matches-error')), findsOneWidget);
        expect(
          find.text('Matchs indisponibles pour le moment'),
          findsOneWidget,
        );
        expect(find.text('Service matchs indisponible'), findsOneWidget);

        await tester.tap(find.text('Réessayer'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('demo-matches-error')), findsNothing);
        expect(find.byKey(const Key('demo-match-up_1')), findsOneWidget);
        expect(find.byKey(const Key('demo-match-live_1')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets(
    'les liens légaux sont visibles avant connexion et ouvrent les documents',
    (tester) async {
      _useTallView(tester, height: 3200);

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') return _json(_settings());
        if (path == '/api/football/matches') {
          return _json({'success': true, 'matches': const []});
        }
        return _json({
          'success': false,
          'error': 'Route inconnue',
        }, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(_demoApp());
        await tester.pumpAndSettle();

        // Les quatre liens légaux sont accessibles sans compte.
        expect(find.byKey(const Key('demo-legal-mentions')), findsOneWidget);
        expect(find.byKey(const Key('demo-legal-terms')), findsOneWidget);
        expect(find.byKey(const Key('demo-legal-privacy')), findsOneWidget);
        expect(find.byKey(const Key('demo-legal-gaming')), findsOneWidget);
        expect(
          find.text(
            'WinnerLife · Réservé aux +18 ans · Jouer comporte des risques : '
            'endettement, isolement, dépendance.',
          ),
          findsOneWidget,
        );

        final terms = find.byKey(const Key('demo-legal-terms'));
        await tester.ensureVisible(terms);
        await tester.pumpAndSettle();
        await tester.tap(terms);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('legal-screen')), findsOneWidget);
        expect(find.text('Conditions d’utilisation'), findsWidgets);
        expect(find.text('1. Objet et acceptation'), findsOneWidget);

        await tester.tap(find.byKey(const Key('legal-back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('legal-screen')), findsNothing);
        expect(find.byKey(const Key('demo-screen')), findsOneWidget);

        // Le jeu responsable s'ouvre aussi depuis la page publique.
        final gaming = find.byKey(const Key('demo-legal-gaming'));
        await tester.ensureVisible(gaming);
        await tester.pumpAndSettle();
        await tester.tap(gaming);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('legal-screen')), findsOneWidget);
        expect(find.text('18 ans et plus, sans exception'), findsOneWidget);

        await tester.tap(find.byKey(const Key('legal-back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('legal-screen')), findsNothing);
        expect(find.byKey(const Key('demo-screen')), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );
}
