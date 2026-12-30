import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/app_router.dart';
import 'package:winnerlife/routes.dart';
import 'package:winnerlife/screens/legal_screen.dart';
import 'package:winnerlife/screens/settings_screen.dart';
import 'package:winnerlife/theme/app_theme.dart';

String _allLegalText(LegalDocument document) {
  return legalSections(document)
      .expand(
        (section) => [
          if (section.heading != null) section.heading!,
          ...section.paragraphs,
          ...section.bullets,
        ],
      )
      .join(' ');
}

void main() {
  group('contenus légaux', () {
    test('chaque document a un titre, un sous-titre et des sections', () {
      for (final document in LegalDocument.values) {
        expect(document.title, isNotEmpty, reason: document.name);
        expect(document.subtitle, isNotEmpty, reason: document.name);
        expect(document.keyName, isNotEmpty, reason: document.name);
        final sections = legalSections(document);
        expect(sections, isNotEmpty, reason: document.name);
        for (final section in sections) {
          expect(
            section.heading != null ||
                section.paragraphs.isNotEmpty ||
                section.bullets.isNotEmpty,
            isTrue,
            reason: document.name,
          );
        }
      }
    });

    test('les mentions essentielles figurent dans les documents', () {
      final mentions = _allLegalText(LegalDocument.mentions);
      expect(mentions, contains('18 ans'));
      expect(mentions, contains('Conakry'));
      expect(mentions, contains('code secret Mobile Money'));

      final terms = _allLegalText(LegalDocument.terms);
      expect(terms, contains('code secret Mobile Money'));
      expect(terms, contains('GNF'));
      expect(terms, contains('18 ans'));
      expect(terms, contains('retraits'));

      final privacy = _allLegalText(LegalDocument.privacy);
      expect(privacy, contains('Firebase'));
      expect(privacy, contains('code secret Mobile Money'));
      expect(privacy, contains('Tes droits'));

      final responsible = _allLegalText(LegalDocument.responsibleGaming);
      expect(responsible, contains('18 ans'));
      expect(responsible, contains('endettement'));
      expect(responsible, contains('dépendance'));
    });
  });

  group('écran légal', () {
    testWidgets('la route /legal sans argument affiche les mentions légales', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          onGenerateRoute: AppRouter.onGenerateRoute,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open-legal-default'),
                  onPressed: () =>
                      Navigator.of(context).pushNamed(AppRoutes.legal),
                  child: const Text('Ouvrir'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open-legal-default')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('legal-screen')), findsOneWidget);
      expect(find.text('Mentions légales'), findsWidgets);
      expect(find.text('Éditeur de la plateforme'), findsOneWidget);
      expect(LegalInfo.country, 'République de Guinée');
      expect(find.textContaining(LegalInfo.lastUpdate), findsOneWidget);
    });

    testWidgets(
      'chaque document s’ouvre depuis la navigation et revient en arrière',
      (tester) async {
        tester.view.physicalSize = const Size(430, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const expectedHeadings = {
          LegalDocument.mentions: 'Éditeur de la plateforme',
          LegalDocument.terms: '1. Objet et acceptation',
          LegalDocument.privacy: '1. Données collectées',
          LegalDocument.responsibleGaming: '18 ans et plus, sans exception',
        };

        for (final document in LegalDocument.values) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey(document),
              theme: AppTheme.dark(),
              onGenerateRoute: AppRouter.onGenerateRoute,
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(document.title),
                        TextButton(
                          key: const Key('open-legal'),
                          onPressed: () => Navigator.of(context)
                              .pushNamed(AppRoutes.legal, arguments: document),
                          child: const Text('Ouvrir'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('open-legal')));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('legal-screen')), findsOneWidget);
          expect(find.text(document.title), findsWidgets);
          expect(find.text(document.subtitle), findsOneWidget);
          expect(find.text(expectedHeadings[document]!), findsOneWidget);

          final back = find.byKey(const Key('legal-back'));
          expect(back, findsOneWidget);
          await tester.tap(back);
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('legal-screen')), findsNothing);
          expect(find.byKey(const Key('open-legal')), findsOneWidget);
        }
      },
    );
  });

  testWidgets('les paramètres ouvrent aussi les documents légaux', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({'success': false, 'error': 'Session absente'}),
        401,
        headers: {'content-type': 'application/json'},
      );
    });

    await http.runWithClient(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          onGenerateRoute: AppRouter.onGenerateRoute,
          home: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Informations légales'), findsOneWidget);
      expect(find.byKey(const Key('settings-legal-mentions')), findsOneWidget);
      expect(find.byKey(const Key('settings-legal-terms')), findsOneWidget);
      expect(find.byKey(const Key('settings-legal-privacy')), findsOneWidget);
      expect(find.byKey(const Key('settings-legal-gaming')), findsOneWidget);

      final privacy = find.byKey(const Key('settings-legal-privacy'));
      await tester.ensureVisible(privacy);
      await tester.pumpAndSettle();
      await tester.tap(privacy);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('legal-screen')), findsOneWidget);
      expect(find.text('Politique de confidentialité'), findsWidgets);
      expect(find.text('1. Données collectées'), findsOneWidget);

      await tester.tap(find.byKey(const Key('legal-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('legal-screen')), findsNothing);
      expect(find.byType(SettingsScreen), findsOneWidget);
    }, () => client);
  });

  group('fichiers web statiques (SEO et pages légales)', () {
    test(
      'index.html expose description, Open Graph et repli sans JavaScript',
      () {
        final html = File('web/index.html').readAsStringSync();

        expect(html, contains('<html lang="fr" class="no-js">'));
        expect(html, contains('<meta name="description"'));
        expect(html, contains('property="og:title"'));
        expect(html, contains('property="og:description"'));
        expect(html, contains('property="og:image"'));
        expect(html, contains('og-image.png'));
        expect(html, contains('name="twitter:card"'));
        expect(html, contains('rel="canonical"'));
        expect(html, contains('<noscript>'));
        expect(html, contains('mentions-legales.html'));
        expect(html, contains('conditions-utilisation.html'));
        expect(html, contains('politique-confidentialite.html'));
        expect(html, contains('jeu-responsable.html'));
        expect(html, contains('Réservé aux personnes majeures (+18 ans)'));
        // L'ancien texte « Chargement de la plateforme… » ne doit plus être
        // la seule description lisible par les robots.
        expect(html, isNot(contains('Chargement de la plateforme')));
        expect(html, contains('flutter-first-frame'));
      },
    );

    test(
      'robots.txt et sitemap.xml référencent toutes les pages publiques',
      () {
        const legalPages = [
          'mentions-legales.html',
          'conditions-utilisation.html',
          'politique-confidentialite.html',
          'jeu-responsable.html',
        ];

        final robots = File('web/robots.txt').readAsStringSync();
        expect(robots, contains('User-agent: *'));
        expect(robots, contains('Allow: /'));
        expect(
          robots,
          contains('Sitemap: https://winnerlife-app.web.app/sitemap.xml'),
        );

        final sitemap = File('web/sitemap.xml').readAsStringSync();
        expect(sitemap, contains('<loc>https://winnerlife-app.web.app/</loc>'));
        for (final page in legalPages) {
          expect(
            sitemap,
            contains('<loc>https://winnerlife-app.web.app/$page</loc>'),
          );
        }
      },
    );

    test('les pages légales statiques existent et sont complètes', () {
      const expected = {
        'mentions-legales.html': [
          'Mentions légales',
          '18 ans',
          'Conakry',
          'code secret Mobile Money',
        ],
        'conditions-utilisation.html': [
          'Conditions d’utilisation',
          'code secret Mobile Money',
          'GNF',
          'KYC',
        ],
        'politique-confidentialite.html': [
          'Politique de confidentialité',
          'Firebase',
          'Tes droits',
        ],
        'jeu-responsable.html': ['Jeu responsable', '18 ans', 'endettement'],
      };

      for (final entry in expected.entries) {
        final file = File('web/${entry.key}');
        expect(file.existsSync(), isTrue, reason: entry.key);
        final html = file.readAsStringSync();
        final flatHtml = html.replaceAll(RegExp(r'\s+'), ' ');
        expect(html, contains('<html lang="fr">'), reason: entry.key);
        expect(html, contains('href="legal.css"'), reason: entry.key);
        expect(html, contains('href="/"'), reason: entry.key);
        for (final page in expected.keys) {
          expect(
            html,
            contains('href="$page"'),
            reason: '${entry.key} -> $page',
          );
        }
        for (final needle in entry.value) {
          expect(flatHtml, contains(needle), reason: '${entry.key} : $needle');
        }
      }

      final mentionsHtml = File('web/mentions-legales.html')
          .readAsStringSync()
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(mentionsHtml, contains(LegalInfo.address));
      expect(mentionsHtml, contains(LegalInfo.registration));
      expect(mentionsHtml, contains(LegalInfo.contact));
      expect(mentionsHtml, contains(LegalInfo.lastUpdate));
      for (final page in expected.keys) {
        final html = File('web/$page').readAsStringSync();
        expect(html, contains(LegalInfo.lastUpdate), reason: page);
      }

      expect(File('web/legal.css').existsSync(), isTrue);
    });

    test('og-image.png est un PNG 1200x630', () {
      final file = File('web/og-image.png');
      expect(file.existsSync(), isTrue);
      final bytes = file.readAsBytesSync();
      expect(bytes.length, greaterThan(1000));
      expect(bytes.sublist(0, 8), [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      int be32(int offset) =>
          (bytes[offset] << 24) |
          (bytes[offset + 1] << 16) |
          (bytes[offset + 2] << 8) |
          bytes[offset + 3];
      expect(be32(16), 1200);
      expect(be32(20), 630);
    });
  });
}
