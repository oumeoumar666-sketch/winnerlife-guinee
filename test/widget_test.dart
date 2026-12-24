import 'package:flutter_test/flutter_test.dart';
import 'package:winnerlife/main.dart';

void main() {
  testWidgets('WinnerLife AuthScreen smoke test', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(const WinnerLifeApp());

    // La marque est là et l'ancien formulaire de code e-mail ne l'est plus :
    // la connexion se fait uniquement par e-mail + mot de passe.
    expect(find.text('WINNERLIFE'), findsOneWidget);
    expect(find.text('Recevoir mon code par e-mail'), findsNothing);
    expect(find.text('SMS · suspendu'), findsNothing);
  });
}
