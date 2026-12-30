import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/screens/games_screen.dart';

void main() {
  testWidgets('le catalogue expose les jeux de casino et de stratégie', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: GamesScreen()));

    expect(find.text('Roulette'), findsOneWidget);
    expect(find.text('Machine à sous'), findsOneWidget);
    expect(find.text('Aviator'), findsOneWidget);
    expect(find.text('Échecs'), findsWidgets);
    expect(find.text('Football'), findsOneWidget);
    expect(find.text('Paris sportifs'), findsOneWidget);
    expect(find.text('Tournois'), findsOneWidget);
    expect(find.text('Tournois WinnerLife'), findsOneWidget);
    expect(find.byKey(const Key('games-tournaments')), findsOneWidget);
    expect(find.text('Jeu vidéo 3D'), findsNothing);
    expect(find.text('WinnerLife Football'), findsNothing);
    expect(find.byKey(const Key('games-winner-football')), findsNothing);
    expect(find.text('Course F1'), findsNothing);
    expect(find.text('MotoGP'), findsNothing);
    expect(find.text('Dames en ligne'), findsNothing);
  });
}
