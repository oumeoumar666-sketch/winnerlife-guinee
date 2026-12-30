import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/screens/embedded_game_screen.dart';

void main() {
  testWidgets('la route du jeu embarqué (GDevelop) est branchée', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );

    final embedRoute = AppRouter.onGenerateRoute(
      const RouteSettings(
        name: AppRoutes.gdevelop,
        arguments: EmbeddedGameArgs(
          title: 'Jeu de test',
          url: 'https://exemple.test/jeu/index.html',
        ),
      ),
    );
    expect(embedRoute, isA<MaterialPageRoute<dynamic>>());
    final embedWidget = (embedRoute as MaterialPageRoute<dynamic>).builder(
      context,
    );
    expect(embedWidget, isA<EmbeddedGameScreen>());
    final embedded = embedWidget as EmbeddedGameScreen;
    expect(embedded.gameTitle, 'Jeu de test');
    expect(embedded.gameUrl, 'https://exemple.test/jeu/index.html');
  });
}
