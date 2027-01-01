import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/challenges/challenges_screen.dart';
import 'package:winnerlife/models/public_app_config.dart';
import 'package:winnerlife/pronostics/pronostic_detail_screen.dart';
import 'package:winnerlife/pronostics/pronostics_screen.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/theme/app_theme.dart';
import 'package:winnerlife/utils/formatters.dart';
import 'package:winnerlife/widgets/game_art.dart';

/// Format téléphone courant (iPhone 13/14) : cible principale des joueurs.
const Size _phone = Size(390, 844);

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void _usePhoneView(WidgetTester tester) {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _expectFullyVisible(WidgetTester tester, Finder finder, String reason) {
  expect(finder, findsOneWidget, reason: reason);
  final rect = tester.getRect(finder);
  expect(rect.top, greaterThanOrEqualTo(0.0), reason: '$reason (haut)');
  expect(rect.left, greaterThanOrEqualTo(0.0), reason: '$reason (gauche)');
  expect(
    rect.bottom,
    lessThanOrEqualTo(_phone.height),
    reason: '$reason (bas)',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(_phone.width),
    reason: '$reason (droite)',
  );
}

String? _idempotencyKey(http.Request request) =>
    request.headers['idempotency-key'] ?? request.headers['Idempotency-Key'];

String _futureIso({int hours = 1}) =>
    DateTime.now().add(Duration(hours: hours)).toUtc().toIso8601String();

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

/// Laisse disparaître le SnackBar de confirmation pour qu'il ne recouvre pas
/// les actions suivantes en bas de liste.
Future<void> _dismissSnack(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Map<String, dynamic> _challengeConfig() => {
  'minStakeGNF': 100,
  'maxStakeGNF': 500000,
  'defaultPerMoveMs': 60000,
  'minPerMoveMs': 5000,
  'maxPerMoveMs': 600000,
  'openTtlMs': 86400000,
  'commissionBps': 500,
  'commissionPercent': 5,
  'example': {
    'stakeGNF': 1000,
    'potGNF': 2000,
    'commissionGNF': 100,
    'winnerPayoutGNF': 1900,
  },
};

Map<String, dynamic> _challenge({
  required String id,
  required String creatorId,
  required String creatorName,
  required int stakeGNF,
  String status = 'open',
  String? opponentId,
  String? opponentName,
  String? winnerId,
  String? winnerName,
  String? result,
  String? gameId,
  int payoutGNF = 0,
  int perMoveMs = 60000,
}) {
  final pot = stakeGNF * 2;
  final commission = (pot * 500) ~/ 10000;
  return {
    'id': id,
    'creatorId': creatorId,
    'creatorName': creatorName,
    'opponentId': opponentId,
    'opponentName': opponentName,
    'winnerId': winnerId,
    'winnerName': winnerName,
    'stakeGNF': stakeGNF,
    'potGNF': pot,
    'commissionBps': 500,
    'commissionGNF': commission,
    'winnerPayoutGNF': pot - commission,
    'perMoveMs': perMoveMs,
    'status': status,
    'gameId': gameId,
    'result': result,
    'payoutGNF': payoutGNF,
    'commissionPaidGNF': 0,
    'createdAt': _futureIso(hours: -1),
    'acceptedAt': null,
    'finishedAt': null,
    'expiresAt': _futureIso(hours: 23),
  };
}

Map<String, dynamic> _match(
  String id,
  String home,
  String away, {
  String status = 'scheduled',
  Map<String, dynamic>? score,
}) => {
  'id': id,
  'sport': 'football',
  'homeTeam': home,
  'awayTeam': away,
  'competition': 'Ligue 1 Guinée',
  'startsAt': _futureIso(hours: 3),
  'status': status,
  'bettingOpen': status == 'scheduled',
  'score': score,
};

Map<String, dynamic> _contest({
  required String id,
  required String title,
  String status = 'open',
  int fee = 1000,
  int pool = 6000,
  int entries = 2,
  List<Map<String, dynamic>>? matches,
  String? closesAt,
}) => {
  'id': id,
  'title': title,
  'description': 'Deux matchs de la Ligue 1 guinéenne.',
  'entryFeeGnf': fee,
  'prizePoolGnf': pool,
  'status': status,
  'closesAt': closesAt ?? _futureIso(hours: 1),
  'createdAt': _futureIso(hours: -2),
  'closedAt': status == 'open' ? null : _futureIso(hours: 0),
  'settledAt': status == 'settled' ? _futureIso(hours: 0) : null,
  'cancelledAt': status == 'cancelled' ? _futureIso(hours: 0) : null,
  'entriesCount': entries,
  'matches':
      matches ??
      [
        _match('m1', 'Horoya AC', 'Hafia FC'),
        _match('m2', 'AS Kaloum', 'CIK'),
      ],
};

const Map<String, dynamic> _pronosticConfig = {
  'minMatches': 1,
  'maxMatches': 20,
  'maxEntryFeeGNF': 100000,
  'pointsPerExact': 3,
  'selections': ['home', 'draw', 'away'],
  'payoutSharesBps': {
    '1': [10000],
    '2': [6000, 4000],
    '3': [5000, 3000, 2000],
  },
  'tieBreak': 'points_desc_then_earliest_entry',
  'statuses': ['open', 'closed', 'settled', 'cancelled'],
};

void main() {
  setUp(() {
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
  });

  tearDown(() {
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
  });

  test('config publique, libellés, routes et univers couvrent le lot 3', () {
    for (final key in ['challenges', 'pronostics']) {
      expect(PublicAppConfig.gameKeys, contains(key));
    }
    expect(PublicAppConfig.gameKeys, hasLength(15));

    final parsed = PublicAppConfig.fromResponse({
      'success': true,
      'games': const {
        'challenges': false,
        'pronostics': true,
        'chess': true,
        'football': true,
      },
    });
    expect(parsed.isGameEnabled('challenges'), isFalse);
    expect(parsed.isGameEnabled('pronostics'), isTrue);
    expect(parsed.isGameEnabled('football'), isTrue);

    expect(gameLabel('challenges'), 'Défis 1v1');
    expect(gameLabel('pronostics'), 'Concours de pronostics');
    expect(transactionKindLabel('challenge_escrow'), 'Mise de défi');
    expect(transactionKindLabel('challenge_payout'), 'Gain de défi');
    expect(transactionKindLabel('challenge_refund'), 'Remboursement de défi');
    expect(transactionKindLabel('pronostic_entry'), 'Engagement pronostics');
    expect(transactionKindLabel('pronostic_prize'), 'Gain de pronostics');
    expect(
      transactionKindLabel('pronostic_refund'),
      'Remboursement pronostics',
    );

    expect(challengeStatusLabel('open'), 'En attente d’un adversaire');
    expect(challengeStatusLabel('playing'), 'Partie en cours');
    expect(challengeStatusLabel('finished'), 'Terminé');
    expect(challengeResultLabel('creator_win'), 'Victoire du créateur');
    expect(challengeResultLabel('opponent_win'), 'Victoire de l’adversaire');
    expect(challengeResultLabel('draw'), 'Match nul');
    expect(pronosticStatusLabel('open'), 'Pronostics ouverts');
    expect(pronosticStatusLabel('settled'), 'Réglé');
    expect(pronosticSelectionLabel('home'), '1 · Domicile');
    expect(pronosticSelectionLabel('draw'), 'X · Nul');
    expect(pronosticSelectionLabel('away'), '2 · Extérieur');
    expect(pronosticSelectionShort('home'), '1');
    expect(pronosticSelectionShort('draw'), 'X');
    expect(pronosticSelectionShort('away'), '2');

    final ids = gameUniverses.map((game) => game.id).toList();
    for (final id in ['challenges', 'pronostics']) {
      expect(ids, contains(id));
    }
    for (final route in [AppRoutes.challenges, AppRoutes.pronostics]) {
      final page = AppRouter.onGenerateRoute(RouteSettings(name: route));
      expect(page, isA<MaterialPageRoute<dynamic>>(), reason: route);
    }
    final detail = AppRouter.onGenerateRoute(
      const RouteSettings(name: AppRoutes.pronostic, arguments: 'p_1'),
    );
    expect(detail, isA<MaterialPageRoute<dynamic>>());
    final fallback = AppRouter.onGenerateRoute(
      const RouteSettings(name: AppRoutes.pronostic),
    );
    expect(fallback, isA<MaterialPageRoute<dynamic>>());
  });

  group('Défis 1v1 sur téléphone', () {
    testWidgets(
      'bouton Créer visible sans défilement, création idempotente, acceptation, partie et annulation',
      (tester) async {
        _usePhoneView(tester);
        var balance = 50000;
        var createCalls = 0;
        final createdBodies = <Map<String, dynamic>>[];
        final createdKeys = <String?>[];
        final acceptedKeys = <String?>[];
        var cancelCalls = 0;

        final openChallenge = _challenge(
          id: 'challenge_open1',
          creatorId: 'user_2',
          creatorName: 'Mamadou',
          stakeGNF: 2000,
        );
        final mineOpen = _challenge(
          id: 'challenge_mine1',
          creatorId: 'user_1',
          creatorName: 'Amina Diallo',
          stakeGNF: 1000,
        );
        final minePlaying = _challenge(
          id: 'challenge_play1',
          creatorId: 'user_1',
          creatorName: 'Amina Diallo',
          stakeGNF: 500,
          status: 'playing',
          opponentId: 'user_3',
          opponentName: 'Fatou',
          gameId: 'game_abc',
        );

        final client = MockClient((request) async {
          final path = request.url.path;
          if (path == '/api/challenges' && request.method == 'GET') {
            return _json({
              'success': true,
              'config': _challengeConfig(),
              'open': [openChallenge],
              'mine': [mineOpen, minePlaying],
              'balanceGNF': balance,
            });
          }
          if (path == '/api/challenges' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            createdBodies.add(body);
            createdKeys.add(_idempotencyKey(request));
            createCalls += 1;
            final stake = (body['stakeGNF'] as num).toInt();
            balance -= stake;
            return _json({
              'success': true,
              'duplicated': false,
              'challenge': _challenge(
                id: 'challenge_new',
                creatorId: 'user_1',
                creatorName: 'Amina Diallo',
                stakeGNF: stake,
                perMoveMs: (body['perMoveMs'] as num?)?.toInt() ?? 60000,
              ),
              'transaction': {
                'id': 'tx_ch',
                'kind': 'challenge_escrow',
                'amountGNF': -stake,
              },
              'newBalanceGNF': balance,
              'message': 'Défi créé : en attente d’un adversaire',
            }, status: 201);
          }
          if (path == '/api/challenges/challenge_open1/accept' &&
              request.method == 'POST') {
            acceptedKeys.add(_idempotencyKey(request));
            balance -= 2000;
            return _json({
              'success': true,
              'duplicated': false,
              'challenge': _challenge(
                id: 'challenge_open1',
                creatorId: 'user_2',
                creatorName: 'Mamadou',
                stakeGNF: 2000,
                status: 'playing',
                opponentId: 'user_1',
                opponentName: 'Amina Diallo',
                gameId: 'game_xyz',
              ),
              'gameId': 'game_xyz',
              'newBalanceGNF': balance,
              'message': 'Défi accepté : la partie commence',
            }, status: 201);
          }
          if (path == '/api/challenges/challenge_mine1/cancel' &&
              request.method == 'POST') {
            cancelCalls += 1;
            balance += 1000;
            return _json({
              'success': true,
              'challenge': _challenge(
                id: 'challenge_mine1',
                creatorId: 'user_1',
                creatorName: 'Amina Diallo',
                stakeGNF: 1000,
                status: 'cancelled',
                result: 'cancelled',
                payoutGNF: 1000,
              ),
              'transaction': {
                'id': 'tx_refund',
                'kind': 'challenge_refund',
                'amountGNF': 1000,
              },
              'refundedGNF': 1000,
              'newBalanceGNF': balance,
              'message': 'Défi annulé et mise remboursée',
            });
          }
          return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.dark(),
              home: const ChallengesScreen(),
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.onlineChess) {
                  final args = settings.arguments as OnlineChessArgs;
                  return MaterialPageRoute<void>(
                    settings: settings,
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('Partie')),
                      body: Text('chess:${args.gameId}'),
                    ),
                  );
                }
                return AppRouter.onGenerateRoute(settings);
              },
            ),
          );
          await tester.pumpAndSettle();

          // Le bouton principal du dock est visible sans défilement.
          _expectFullyVisible(
            tester,
            find.byKey(const Key('challenges-create')),
            'bouton Créer le défi',
          );
          expect(find.text('50 000 GNF'), findsOneWidget);
          expect(find.text('Vainqueur +1 900 GNF'), findsOneWidget);

          await tester.tap(find.byKey(const Key('challenge-stake-5000')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('challenge-time-180000')));
          await tester.pump();
          expect(find.text('Vainqueur +9 500 GNF'), findsOneWidget);
          expect(find.text('Créer le défi · 5 000 GNF'), findsOneWidget);

          await tester.tap(find.byKey(const Key('challenges-create')));
          await tester.pumpAndSettle();
          expect(createCalls, 1);
          expect(createdBodies.single['stakeGNF'], 5000);
          expect(createdBodies.single['perMoveMs'], 180000);
          expect(createdKeys.single, isNotNull);
          expect(createdKeys.single, isNotEmpty);
          expect(find.text('45 000 GNF'), findsOneWidget);
          await _dismissSnack(tester);

          // Accepter un défi adverse : idempotence puis ouverture de la partie.
          final acceptFinder = find.byKey(
            const Key('challenge-accept-challenge_open1'),
          );
          await tester.ensureVisible(acceptFinder);
          await tester.pumpAndSettle();
          await tester.tap(acceptFinder);
          await tester.pumpAndSettle();
          expect(acceptedKeys.single, isNotNull);
          expect(find.text('chess:game_xyz'), findsOneWidget);

          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.text('43 000 GNF'), findsOneWidget);
          await _dismissSnack(tester);

          // Annuler son propre défi ouvert rembourse la mise.
          final cancelFinder = find.byKey(
            const Key('challenge-cancel-challenge_mine1'),
          );
          await tester.ensureVisible(cancelFinder);
          await tester.pumpAndSettle();
          await tester.tap(cancelFinder);
          await tester.pumpAndSettle();
          expect(cancelCalls, 1);
          expect(find.text('44 000 GNF'), findsOneWidget);
          await _dismissSnack(tester);

          // Un défi en cours ouvre la partie existante.
          final playFinder = find.byKey(
            const Key('challenge-play-challenge_play1'),
          );
          await tester.ensureVisible(playFinder);
          await tester.pumpAndSettle();
          await tester.tap(playFinder);
          await tester.pumpAndSettle();
          expect(find.text('chess:game_abc'), findsOneWidget);

          await _unmount(tester);
        }, () => client);
      },
    );

    testWidgets('invite à se connecter sans session', (tester) async {
      _usePhoneView(tester);
      ApiService.authToken = null;
      ApiService.userId = null;
      var requests = 0;
      final client = MockClient((request) async {
        requests += 1;
        return _json({'success': false, 'error': 'Non connecté'}, status: 401);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.dark(), home: const ChallengesScreen()),
        );
        await tester.pumpAndSettle();
        expect(find.text('Défiez un adversaire aux échecs'), findsOneWidget);
        expect(find.byKey(const Key('challenges-login')), findsOneWidget);
        expect(requests, 0);
        await _unmount(tester);
      }, () => client);
    });
  });

  group('Concours de pronostics sur téléphone', () {
    testWidgets(
      'liste, bulletin 1/X/2 idempotent, classement après règlement et confidentialité',
      (tester) async {
        _usePhoneView(tester);
        final openContest = _contest(id: 'p_open', title: 'Pronostics du week-end');
        final settledContest = _contest(
          id: 'p_done',
          title: 'Pronostics du réveillon',
          status: 'settled',
          pool: 12000,
          entries: 2,
          matches: [
            _match(
              'm1',
              'Horoya AC',
              'Hafia FC',
              status: 'settled',
              score: {'homeGoals': 2, 'awayGoals': 1},
            ),
            _match(
              'm2',
              'AS Kaloum',
              'CIK',
              status: 'settled',
              score: {'homeGoals': 1, 'awayGoals': 1},
            ),
          ],
        );
        Map<String, dynamic>? myEntry;
        final postedBodies = <Map<String, dynamic>>[];
        final postedKeys = <String?>[];
        var balance = 25000;

        final settledEntry = {
          'id': 'entry_done',
          'contestId': 'p_done',
          'userId': 'user_1',
          'displayName': 'Amina Diallo',
          'predictions': {'m1': 'home', 'm2': 'draw'},
          'points': 6,
          'correctCount': 2,
          'rank': 1,
          'payoutGNF': 7200,
          'createdAt': _futureIso(hours: -3),
        };
        final secondEntry = {
          'id': 'entry_two',
          'contestId': 'p_done',
          'userId': 'user_2',
          'displayName': 'Mamadou Diallo',
          'predictions': {'m1': 'home', 'm2': 'away'},
          'points': 3,
          'correctCount': 1,
          'rank': 2,
          'payoutGNF': 4800,
          'createdAt': _futureIso(hours: -2),
        };

        final client = MockClient((request) async {
          final path = request.url.path;
          if (path == '/api/pronostics' && request.method == 'GET') {
            return _json({
              'success': true,
              'config': _pronosticConfig,
              'contests': [openContest, settledContest],
            });
          }
          if (path == '/api/pronostics/mine' && request.method == 'GET') {
            return _json({
              'success': true,
              'entries': [
                if (myEntry != null)
                  {
                    ...myEntry!,
                    'contestStatus': 'open',
                    'contestTitle': 'Pronostics du week-end',
                  },
                {
                  ...settledEntry,
                  'contestStatus': 'settled',
                  'contestTitle': 'Pronostics du réveillon',
                },
              ],
              'balanceGNF': balance,
            });
          }
          if (path == '/api/pronostics/p_open' && request.method == 'GET') {
            return _json({
              'success': true,
              'config': _pronosticConfig,
              'contest': {
                ...openContest,
                'entriesCount': myEntry == null ? 2 : 3,
                'prizePoolGnf': myEntry == null ? 6000 : 7000,
              },
              'myEntry': myEntry,
              'leaderboard': const [],
            });
          }
          if (path == '/api/pronostics/p_open/entries' &&
              request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            postedBodies.add(body);
            postedKeys.add(_idempotencyKey(request));
            balance -= 1000;
            myEntry = {
              'id': 'entry_1',
              'contestId': 'p_open',
              'userId': 'user_1',
              'displayName': 'Amina Diallo',
              'predictions': body['predictions'],
              'points': 0,
              'correctCount': 0,
              'rank': null,
              'payoutGNF': 0,
              'createdAt': _futureIso(hours: 0),
            };
            return _json({
              'success': true,
              'duplicated': false,
              'contest': {
                ...openContest,
                'entriesCount': 3,
                'prizePoolGnf': 7000,
              },
              'entry': myEntry,
              'transaction': {
                'id': 'tx_pr',
                'kind': 'pronostic_entry',
                'amountGNF': -1000,
              },
              'newBalanceGNF': balance,
              'message': 'Bulletin enregistré',
            }, status: 201);
          }
          if (path == '/api/pronostics/p_done' && request.method == 'GET') {
            return _json({
              'success': true,
              'config': _pronosticConfig,
              'contest': settledContest,
              'myEntry': {...settledEntry, 'rank': 1},
              'leaderboard': [settledEntry, secondEntry],
            });
          }
          return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
        });

        await http.runWithClient(() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.dark(),
              home: const PronosticsScreen(),
              onGenerateRoute: AppRouter.onGenerateRoute,
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('pronostics-hero')), findsOneWidget);
          expect(find.byKey(const Key('pronostic-card-p_open')), findsOneWidget);
          expect(
            find.byKey(const Key('pronostic-card-p_done')),
            findsOneWidget,
          );
          expect(find.text('Pronostics du week-end'), findsOneWidget);

          // Ouvre le concours ouvert.
          await tester.tap(find.byKey(const Key('pronostic-card-p_open')));
          await tester.pumpAndSettle();
          expect(find.text('Matchs du concours'), findsOneWidget);
          expect(find.byType(PronosticDetailScreen), findsOneWidget);
          expect(find.byKey(const Key('pronostic-leaderboard')), findsNothing);

          // Le bouton de validation est fixé dans le dock, visible sans scroll.
          final submitFinder = find.byKey(const Key('pronostic-submit'));
          _expectFullyVisible(tester, submitFinder, 'bouton Valider le bulletin');
          expect(find.text('Choisissez encore 2 matchs (0/2)'), findsOneWidget);

          await tester.tap(find.byKey(const Key('pronostic-pick-m1-home')));
          await tester.pump();
          final pickDraw = find.byKey(const Key('pronostic-pick-m2-draw'));
          await tester.ensureVisible(pickDraw);
          await tester.pumpAndSettle();
          await tester.tap(pickDraw);
          await tester.pump();
          _expectFullyVisible(tester, submitFinder, 'bouton Valider après saisie');
          expect(find.text('Valider mon bulletin · 1 000 GNF'), findsOneWidget);

          await tester.tap(submitFinder);
          await tester.pumpAndSettle();
          expect(postedBodies.single['predictions'], {
            'm1': 'home',
            'm2': 'draw',
          });
          expect(postedKeys.single, isNotNull);
          expect(postedKeys.single, isNotEmpty);
          expect(find.byKey(const Key('pronostic-my-entry')), findsOneWidget);
          expect(find.text('Votre bulletin'), findsOneWidget);
          expect(find.byKey(const Key('pronostic-submit')), findsNothing);
          // Avant règlement, aucun classement ni bulletin adverse n'est exposé.
          expect(find.byKey(const Key('pronostic-leaderboard')), findsNothing);

          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('pronostic-my-entry-entry_1')),
            findsOneWidget,
          );

          // Consulte un concours réglé : classement final et gains visibles.
          final settledCard = find.byKey(const Key('pronostic-card-p_done'));
          await tester.ensureVisible(settledCard);
          await tester.pumpAndSettle();
          await tester.tap(settledCard);
          await tester.pumpAndSettle();
          expect(find.text('Pronostics du réveillon'), findsOneWidget);
          expect(find.byKey(const Key('pronostic-submit')), findsNothing);
          final leaderboard = find.byKey(const Key('pronostic-leaderboard'));
          await tester.ensureVisible(leaderboard);
          await tester.pumpAndSettle();
          expect(find.text('Classement final'), findsOneWidget);
          expect(find.text('Amina Diallo (vous)'), findsOneWidget);
          expect(find.text('Mamadou Diallo'), findsOneWidget);
          expect(find.text('+7 200 GNF'), findsOneWidget);
          expect(find.text('+4 800 GNF'), findsOneWidget);
          expect(find.byKey(const Key('pronostic-outcome-m1')), findsOneWidget);
          expect(find.text('Exact +3 pts'), findsNWidgets(2));

          await _unmount(tester);
        }, () => client);
      },
    );

    testWidgets('liste publique accessible sans session et invitation à se connecter', (
      tester,
    ) async {
      _usePhoneView(tester);
      ApiService.authToken = null;
      ApiService.userId = null;
      final requested = <String>[];
      final openContest = _contest(id: 'p_public', title: 'Concours public');
      final client = MockClient((request) async {
        requested.add('${request.method} ${request.url.path}');
        if (request.url.path == '/api/pronostics') {
          return _json({
            'success': true,
            'config': _pronosticConfig,
            'contests': [openContest],
          });
        }
        if (request.url.path == '/api/pronostics/p_public') {
          return _json({
            'success': true,
            'config': _pronosticConfig,
            'contest': openContest,
            'myEntry': null,
            'leaderboard': const [],
          });
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark(),
            home: const PronosticsScreen(),
            onGenerateRoute: AppRouter.onGenerateRoute,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Concours public'), findsOneWidget);
        expect(requested, contains('GET /api/pronostics'));
        expect(requested, isNot(contains('GET /api/pronostics/mine')));

        await tester.tap(find.byKey(const Key('pronostic-card-p_public')));
        await tester.pumpAndSettle();
        expect(find.text('Concours public'), findsOneWidget);
        expect(find.text('Se connecter pour participer'), findsOneWidget);
        final submitFinder = find.byKey(const Key('pronostic-submit'));
        _expectFullyVisible(tester, submitFinder, 'bouton Se connecter');
        await _unmount(tester);
      }, () => client);
    });
  });
}
