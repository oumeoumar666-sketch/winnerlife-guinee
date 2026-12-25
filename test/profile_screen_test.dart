import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/football/football_cart.dart';
import 'package:winnerlife/screens/profile_screen.dart';

String _futureIso() =>
    DateTime.now().toUtc().add(const Duration(hours: 3)).toIso8601String();

Map<String, dynamic> _match() => {
  'id': 'match_1',
  'homeTeam': 'Arsenal',
  'awayTeam': 'Chelsea',
  'competition': 'Premier League',
  'startsAt': _futureIso(),
  'status': 'open',
  'bettingOpen': true,
  'markets': {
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
  },
  'score': null,
  'result': null,
  'createdAt': '2026-12-20T10:00:00.000Z',
  'updatedAt': '2026-12-20T10:00:00.000Z',
};

Map<String, dynamic> _bet({
  required String id,
  required String status,
  required int payoutGNF,
  required int netGNF,
}) => {
  'id': id,
  'matchId': 'match_1',
  'userId': 'user_1',
  'market': 'matchResult',
  'selection': 'home',
  'selectionLabel': 'Victoire Arsenal',
  'odds': 1.85,
  'line': null,
  'stakeGNF': 1000,
  'potentialPayoutGNF': 1850,
  'status': status,
  'payoutGNF': payoutGNF,
  'netGNF': netGNF,
  'balanceAfterGNF': 50000,
  'createdAt': '2026-12-20T17:00:00.000Z',
  'settledAt': status == 'pending' ? null : '2026-12-20T20:00:00.000Z',
  'match': {
    'id': 'match_1',
    'homeTeam': 'Arsenal',
    'awayTeam': 'Chelsea',
    'competition': 'Premier League',
    'startsAt': _futureIso(),
    'status': status == 'pending' ? 'open' : 'settled',
    'score': status == 'pending' ? null : {'homeGoals': 2, 'awayGoals': 1},
  },
};

http.Response _json(Map<String, dynamic> body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

void main() {
  setUp(() {
    // L'écran football mémorise les résultats déjà consultés dans
    // SharedPreferences : on fournit un stockage vide en test.
    SharedPreferences.setMockInitialValues(<String, Object>{});
    footballCouponCart.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';
    ApiService.email = 'amina@example.com';
    ApiService.phone = '620000000';
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    footballCouponCart.clear();
    ApiService.authToken = null;
    ApiService.userId = null;
    ApiService.displayName = '';
    ApiService.email = '';
    ApiService.phone = '';
  });

  testWidgets('le profil affiche les informations, le solde et l’activité', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final bets = [
      _bet(id: 'bet_pending', status: 'pending', payoutGNF: 0, netGNF: 0),
      _bet(id: 'bet_won', status: 'won', payoutGNF: 1850, netGNF: 850),
      _bet(id: 'bet_lost', status: 'lost', payoutGNF: 0, netGNF: -1000),
    ];
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/me') {
        return _json({
          'success': true,
          'userId': 'user_1',
          'displayName': 'Amina Diallo',
          'email': 'amina@example.com',
          'phone': '620000000',
          'balanceGNF': 50000,
          'kycStatus': 'pending',
        });
      }
      if (path == '/api/wallet/user_1') {
        return _json({'success': true, 'balanceGNF': 50000});
      }
      if (path == '/api/football/bets/mine') {
        return _json({'success': true, 'balanceGNF': 50000, 'bets': bets});
      }
      if (path == '/api/football/matches') {
        return _json({
          'success': true,
          'matches': [_match()],
        });
      }
      return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Amina Diallo'), findsOneWidget);
      expect(find.text('amina@example.com'), findsOneWidget);
      expect(find.text('+224 620000000'), findsOneWidget);
      expect(find.text('50 000 GNF'), findsWidgets);
      expect(find.text('Vérification en attente'), findsOneWidget);
      expect(find.text('Vérification en cours'), findsOneWidget);
      expect(find.text('Activité football'), findsOneWidget);
      expect(find.text('Gagnés'), findsOneWidget);
      expect(find.text('Perdus'), findsOneWidget);
      expect(find.text('-150 GNF'), findsOneWidget);
      expect(find.text('Voir mes paris'), findsOneWidget);
      // Le classement d'échecs est dans le salon Échecs, plus dans le profil.
      expect(find.text('Classement'), findsNothing);

      // Copie d'une information personnelle.
      await tester.tap(find.byTooltip('Copier E-mail'));
      await tester.pump();
      expect(find.text('E-mail copié.'), findsOneWidget);

      // Le bouton « Voir mes paris » ouvre le football sur l'onglet dédié.
      // L'écran football rafraîchit périodiquement les cotes : on avance
      // manuellement (pump) au lieu d'attendre une stabilisation infinie.
      await tester.tap(find.text('Voir mes paris'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Mes paris'), findsWidgets);
      expect(find.text('Victoire Arsenal'), findsWidgets);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });

  testWidgets('le profil hors ligne propose de réessayer', (tester) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((request) async {
      return _json({
        'success': false,
        'error': 'Serveur indisponible',
      }, status: 503);
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Profil hors ligne'), findsOneWidget);
      expect(find.text('Serveur indisponible'), findsWidgets);
      expect(find.text('Réessayer'), findsWidgets);
    }, () => client);
  });
}
