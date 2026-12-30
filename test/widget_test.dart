import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/main.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

http.Response _handle(http.Request request) {
  final path = request.url.path;
  if (path == '/api/settings/public') {
    return _json({
      'success': true,
      'maintenanceEnabled': false,
      'maintenanceMessage': '',
      'announcement': '',
      'games': const {
        'football': true,
        'roulette': true,
        'slots': true,
        'aviator': true,
        'chess': true,
        'tournaments': true,
      },
    });
  }
  if (path == '/api/football/matches') {
    return _json({'success': true, 'matches': const []});
  }
  if (path == '/api/me') {
    return _json({
      'success': true,
      'userId': 'user_1',
      'displayName': 'Amina Diallo',
      'balanceGNF': 50000,
    });
  }
  if (path == '/api/wallet/user_1') {
    return _json({'success': true, 'balanceGNF': 50000});
  }
  return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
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
    'un visiteur non connecté arrive sur la page démo avec Inscription et '
    'Connexion en haut',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final client = MockClient((request) async => _handle(request));

      await http.runWithClient(() async {
        await tester.pumpWidget(const WinnerLifeApp());
        await tester.pumpAndSettle();

        // La page démo publique remplace l'ancien écran de connexion direct.
        expect(find.byKey(const Key('demo-screen')), findsOneWidget);
        expect(find.byType(AuthScreen), findsNothing);
        expect(find.text('WINNERLIFE'), findsOneWidget);
        expect(find.byKey(const Key('demo-signin-button')), findsOneWidget);
        expect(find.byKey(const Key('demo-signup-button')), findsOneWidget);
        expect(find.text('Connexion'), findsOneWidget);
        expect(find.text('Inscription'), findsOneWidget);
        expect(find.text('PORTEFEUILLE DÉMO'), findsOneWidget);
        expect(find.text('100 000'), findsOneWidget);
        // L'ancien formulaire de code e-mail n'est plus proposé.
        expect(find.text('Recevoir mon code par e-mail'), findsNothing);
        expect(find.text('SMS · suspendu'), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }, () => client);
    },
  );

  testWidgets('un joueur déjà connecté arrive directement sur son accueil', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    ApiService.authToken = 'token_test';
    ApiService.userId = 'user_1';
    ApiService.displayName = 'Amina Diallo';

    final client = MockClient((request) async => _handle(request));

    await http.runWithClient(() async {
      await tester.pumpWidget(const WinnerLifeApp());
      await tester.pumpAndSettle();

      expect(find.byType(MainNavigationScreen), findsOneWidget);
      expect(find.byKey(const Key('demo-screen')), findsNothing);
      expect(find.text('SOLDE DISPONIBLE'), findsOneWidget);
      expect(find.text('50 000'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, () => client);
  });
}
