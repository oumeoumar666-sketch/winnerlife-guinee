import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/services/firebase_auth_client.dart';
import 'package:winnerlife/theme/app_theme.dart';

const _config = FirebasePublicConfig(
  projectId: 'winnerlife-test',
  apiKey: 'cle-publique',
);

Future<void> pumpAuth(WidgetTester tester, {bool startInSignUp = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark(),
      home: AuthScreen(
        firebaseConfig: _config,
        startInSignUp: startInSignUp,
      ),
    ),
  );
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump();
}

void main() {
  testWidgets('affiche la connexion Firebase quand elle est configurée', (
    tester,
  ) async {
    await pumpAuth(tester);

    expect(find.text('Bienvenue dans l’arène'), findsOneWidget);
    expect(find.text('Se connecter'), findsOneWidget);
    expect(find.text('Mot de passe oublié ?'), findsOneWidget);
    expect(find.text('Recevoir mon code par e-mail'), findsNothing);
  });

  testWidgets('bascule entre connexion, inscription et mot de passe oublié', (
    tester,
  ) async {
    await pumpAuth(tester);

    await tapVisible(
      tester,
      find.text('Pas encore de compte ? Créer un compte'),
    );
    expect(find.text('Crée ton compte'), findsOneWidget);
    expect(find.text('Confirmer le mot de passe'), findsOneWidget);
    expect(find.text('Créer mon compte'), findsOneWidget);

    await tapVisible(tester, find.text('Déjà un compte ? Se connecter'));
    expect(find.text('Se connecter'), findsOneWidget);

    await tapVisible(tester, find.text('Mot de passe oublié ?'));
    expect(find.text('Mot de passe oublié'), findsWidgets);
    expect(find.text('Envoyer le lien'), findsOneWidget);

    await tapVisible(tester, find.text('Revenir à la connexion'));
    expect(find.text('Se connecter'), findsOneWidget);
  });

  testWidgets('startInSignUp ouvre directement le formulaire d’inscription', (
    tester,
  ) async {
    await pumpAuth(tester, startInSignUp: true);

    expect(find.text('Crée ton compte'), findsOneWidget);
    expect(find.text('Créer mon compte'), findsOneWidget);
    expect(find.text('Confirmer le mot de passe'), findsOneWidget);
    expect(find.text('Déjà un compte ? Se connecter'), findsOneWidget);
    expect(find.text('Mot de passe oublié ?'), findsNothing);
  });

  testWidgets('la connexion valide l’adresse avant tout appel réseau', (
    tester,
  ) async {
    await pumpAuth(tester);

    await tester.tap(find.text('Se connecter'));
    await tester.pump();
    expect(find.text('Veuillez entrer votre adresse e-mail'), findsOneWidget);
  });
}
