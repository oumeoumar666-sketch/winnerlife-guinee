import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:winnerlife/football/competition_identity.dart';

void main() {
  group('identité des compétitions', () {
    test('les 25 compétitions suivies sont décrites une seule fois', () {
      expect(competitionIdentities, hasLength(25));
      expect(
        competitionIdentities.where((item) => item.sport == 'football'),
        hasLength(21),
      );
      expect(
        competitionIdentities.where((item) => item.sport == 'basketball'),
        hasLength(2),
      );
      expect(
        competitionIdentities.where(
          (item) => item.sport == 'american_football',
        ),
        hasLength(2),
      );

      final names = competitionIdentities.map((item) => item.name).toSet();
      final slugs = competitionIdentities.map((item) => item.slug).toSet();
      expect(names, hasLength(competitionIdentities.length));
      expect(slugs, hasLength(competitionIdentities.length));
      for (final identity in competitionIdentities) {
        expect(identity.code.trim(), isNotEmpty, reason: identity.name);
        expect(identity.region.trim(), isNotEmpty, reason: identity.name);
        expect(
          competitionIdentityFor(identity.name),
          same(identity),
          reason: identity.name,
        );
      }
    });

    test('chaque compétition a un emblème PNG embarqué non vide', () {
      for (final identity in competitionIdentities) {
        final file = File(identity.emblemAsset);
        expect(file.existsSync(), isTrue, reason: identity.emblemAsset);
        final bytes = file.readAsBytesSync();
        expect(
          bytes.length,
          greaterThan(500),
          reason: '${identity.emblemAsset} trop petit',
        );
        // Signature PNG : 89 50 4E 47 0D 0A 1A 0A.
        expect(bytes.sublist(0, 8), [
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ], reason: identity.emblemAsset);
      }
    });

    test('la recherche tolère casse, accents et apostrophes', () {
      expect(
        competitionIdentityFor('  PREMIER   league ')?.name,
        'Premier League',
      );
      expect(competitionIdentityFor('SUPER LIG')?.name, 'Süper Lig');
      expect(competitionIdentityFor('Süper Lig')?.name, 'Süper Lig');
      expect(
        competitionIdentityFor("NCAA Men's Basketball")?.name,
        'NCAA Men’s Basketball',
      );
      expect(
        competitionIdentityFor('Ligue Conference')?.name,
        'Ligue Conférence',
      );
      expect(competitionIdentityFor('Serie A')?.name, 'Serie A');
      expect(competitionIdentityFor('Serie B')?.name, 'Serie B');
      expect(competitionIdentityFor(null), isNull);
      expect(competitionIdentityFor(''), isNull);
      expect(competitionIdentityFor('Compétition inconnue'), isNull);
    });
  });

  group('widget CompetitionEmblem', () {
    testWidgets('affiche l’emblème officiel sur une pastille claire', (
      tester,
    ) async {
      final identity = competitionIdentityFor('Premier League')!;
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: CompetitionEmblem(
              key: const Key('embleme-test'),
              identity: identity,
              size: 48,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('embleme-test')), findsOneWidget);
      final image = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const Key('embleme-test')),
          matching: find.byType(Image),
        ),
      );
      final provider = image.image;
      final asset = provider is ResizeImage ? provider.imageProvider : provider;
      expect(asset, isA<AssetImage>());
      expect(
        (asset as AssetImage).assetName,
        'assets/competitions/premier-league.png',
      );
      expect(find.bySemanticsLabel('Emblème Premier League'), findsOneWidget);
    });

    testWidgets('sans compétition connue, affiche un trophée de repli', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Center(child: CompetitionEmblem(identity: null, size: 40)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.emoji_events_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });
  });
}
