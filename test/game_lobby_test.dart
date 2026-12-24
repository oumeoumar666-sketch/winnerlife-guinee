import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/main.dart';

void main() {
  testWidgets('le lobby propose de créer, lister et rejoindre une partie', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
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

    // Sans session, le salon ne peut pas interroger le serveur : il doit le
    // dire clairement au lieu d'afficher une liste vide trompeuse.
    expect(
      find.text('Connectez-vous pour voir les parties en attente.'),
      findsOneWidget,
    );
  });
}
