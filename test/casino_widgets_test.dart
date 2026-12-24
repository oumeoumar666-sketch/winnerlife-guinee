import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/casino/casino_common.dart';

void main() {
  testWidgets(
    'le sélecteur de mise propose des montants et accepte un montant libre',
    (tester) async {
      int amount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CasinoBetPicker(onAmountChanged: (value) => amount = value),
          ),
        ),
      );

      expect(find.text('Votre mise'), findsOneWidget);
      expect(find.text('1 000'), findsWidgets);

      await tester.tap(find.widgetWithText(ChoiceChip, '5 000'));
      await tester.pump();
      expect(amount, 5000);

      await tester.enterText(find.byType(TextField), '7500');
      await tester.pump();
      expect(amount, 7500);
    },
  );

  test('les bornes de mise sont celles du serveur', () {
    expect(isValidCasinoBet(99), isFalse);
    expect(isValidCasinoBet(100), isTrue);
    expect(isValidCasinoBet(500000), isTrue);
    expect(isValidCasinoBet(500001), isFalse);
  });

  test('les couleurs hexadécimales du serveur sont converties', () {
    expect(casinoColor('#E53935'), const Color(0xFFE53935));
    expect(casinoColor('pas-une-couleur'), Colors.deepPurple);
    expect(casinoColor(null), Colors.deepPurple);
  });

  testWidgets('la carte de résultat affiche le gain et le nouveau solde', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CasinoResultCard(
            won: true,
            title: 'Gagné',
            message: 'Rouge',
            payoutGNF: 2000,
            netGNF: 1000,
            newBalanceGNF: 11000,
          ),
        ),
      ),
    );

    expect(find.text('Gagné'), findsOneWidget);
    expect(find.text('Gain : +2 000 GNF'), findsOneWidget);
    expect(find.text('Solde : 11 000 GNF'), findsOneWidget);
  });
}
