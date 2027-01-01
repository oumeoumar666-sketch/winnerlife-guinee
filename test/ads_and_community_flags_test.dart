import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:winnerlife/api_service.dart';
import 'package:winnerlife/models/ad.dart';
import 'package:winnerlife/models/public_app_config.dart';
import 'package:winnerlife/models/public_stats.dart';
import 'package:winnerlife/screens/auth_screen.dart';
import 'package:winnerlife/screens/demo_screen.dart';
import 'package:winnerlife/screens/home_screen.dart';
import 'package:winnerlife/services/firebase_auth_client.dart';
import 'package:winnerlife/theme/app_theme.dart';
import 'package:winnerlife/widgets/ad_banner.dart';
import 'package:winnerlife/widgets/community_proof.dart';

http.Response _json(Map<String, dynamic> body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

void _useTallView(WidgetTester tester, {double height = 2800}) {
  tester.view.physicalSize = Size(420, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Map<String, dynamic> _statsResponse({bool empty = false}) => {
  'success': true,
  'playersCount': empty ? 0 : 2,
  'betsCount': empty ? 0 : 12,
  'totalWonGNF': empty ? 0 : 1200000,
  'activeTournaments': empty ? 0 : 1,
  'recentWinners': empty
      ? <Map<String, dynamic>>[]
      : [
          {
            'name': 'Amina D.',
            'label': 'Victoire Horoya AC',
            'category': 'football',
            'amountGNF': 3700,
            'at': DateTime.now().toUtc().toIso8601String(),
          },
          {
            'name': 'Joueur 6901',
            'label': 'Roulette',
            'category': 'casino',
            'amountGNF': 25000,
            'at': DateTime.now()
                .toUtc()
                .subtract(const Duration(days: 1))
                .toIso8601String(),
          },
        ],
  'generatedAt': DateTime.now().toUtc().toIso8601String(),
};

Map<String, dynamic> _settings({
  bool communityEnabled = true,
  bool recentWinnersEnabled = true,
}) => {
  'success': true,
  'maintenanceEnabled': false,
  'maintenanceMessage': '',
  'announcement': '',
  'games': const <String, bool>{},
  'communityEnabled': communityEnabled,
  'recentWinnersEnabled': recentWinnersEnabled,
  'updatedAt': '2026-12-25T10:00:00.000Z',
};

Map<String, dynamic> _adsResponse() => {
  'success': true,
  'ads': [
    {
      'id': 'ad_1',
      'title': 'Dépôt instantané',
      'body': 'Recharge ton portefeuille en quelques secondes.',
      'sortOrder': 0,
      'hasImage': true,
      'imageUrl': '/ads/ad_1/image?v=3',
    },
  ],
};

Map<String, dynamic> _profile() => {
  'success': true,
  'userId': 'user_1',
  'displayName': 'Amina Diallo',
  'email': 'amina@example.com',
  'phone': '620000000',
  'balanceGNF': 50000,
};

Ad _ad(String id, {String? title, int sortOrder = 0, String? imagePath}) {
  return Ad(
    id: id,
    title: title ?? 'Publicité $id',
    body: 'Texte de la publicité $id',
    sortOrder: sortOrder,
    imagePath: imagePath,
  );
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

  group('modèle Ad', () {
    test('lit une publicité valide et nettoie les champs', () {
      final ad = Ad.tryParse({
        'id': ' ad_1 ',
        'title': '  Dépôt  ',
        'body': ' Texte utile ',
        'sortOrder': '4',
        'hasImage': true,
        'imageUrl': '/ads/ad_1/image?v=7',
      });
      expect(ad, isNotNull);
      expect(ad!.id, 'ad_1');
      expect(ad.title, 'Dépôt');
      expect(ad.body, 'Texte utile');
      expect(ad.sortOrder, 4);
      expect(ad.hasImage, isTrue);
      expect(ad.imagePath, '/ads/ad_1/image?v=7');
    });

    test('refuse les entrées sans identifiant, titre ou texte', () {
      expect(Ad.tryParse(null), isNull);
      expect(Ad.tryParse('texte'), isNull);
      expect(
        Ad.tryParse({'id': '', 'title': 'Titre', 'body': 'Texte'}),
        isNull,
      );
      expect(Ad.tryParse({'id': 'a', 'title': '  ', 'body': 'Texte'}), isNull);
      expect(Ad.tryParse({'id': 'a', 'title': 'Titre', 'body': ''}), isNull);
    });

    test('n’accepte que les images relatives servies par l’API', () {
      Ad? withImage(Object? imageUrl, {Object? hasImage}) => Ad.tryParse({
        'id': 'ad_1',
        'title': 'Titre',
        'body': 'Texte',
        'hasImage': hasImage,
        'imageUrl': imageUrl,
      });

      expect(withImage('/ads/ad_1/image?v=2')!.imagePath, '/ads/ad_1/image?v=2');
      // URL externes, schémas et traversées de chemin refusés.
      expect(withImage('https://example.com/pixel.png')!.imagePath, isNull);
      expect(withImage('//example.com/pixel.png')!.imagePath, isNull);
      expect(withImage('/admin/ads/ad_1/image')!.imagePath, isNull);
      expect(withImage('/ads/../admin/secret')!.imagePath, isNull);
      expect(withImage('/ads/ad_1/image?next=//evil.test')!.imagePath, isNull);
      expect(withImage(42)!.imagePath, isNull);
      // Une publicité sans image ou marquée sans image reste en texte seul.
      expect(withImage('/ads/ad_1/image', hasImage: false)!.imagePath, isNull);
    });

    test('liste : échec ou réponse invalide donne une liste vide', () {
      expect(Ad.listFromResponse({'success': false, 'ads': []}), isEmpty);
      expect(Ad.listFromResponse({'success': true}), isEmpty);
      expect(Ad.listFromResponse({'success': true, 'ads': 'non'}), isEmpty);
      expect(Ad.listFromResponse({'success': true, 'ads': []}), isEmpty);
    });

    test('liste : trie par ordre puis identifiant et plafonne à 20', () {
      final ads = Ad.listFromResponse({
        'success': true,
        'ads': [
          {'id': 'b', 'title': 'B', 'body': 'x', 'sortOrder': 2},
          {'id': 'a', 'title': 'A', 'body': 'x', 'sortOrder': 2},
          {'id': 'c', 'title': 'C', 'body': 'x', 'sortOrder': 0},
          for (var i = 0; i < 30; i++)
            {'id': 'z_$i', 'title': 'Z$i', 'body': 'x', 'sortOrder': 10},
          {'id': '', 'title': 'Invalide', 'body': 'x'},
        ],
      });
      expect(ads, hasLength(Ad.maxCount));
      expect(ads.first.id, 'c');
      expect(ads[1].id, 'a');
      expect(ads[2].id, 'b');
      expect(ads[3].id, 'z_0');
    });
  });

  group('PublicAppConfig : réglages de preuve sociale', () {
    test('actifs par défaut quand les clés sont absentes ou invalides', () {
      const defaults = PublicAppConfig();
      expect(defaults.communityEnabled, isTrue);
      expect(defaults.recentWinnersEnabled, isTrue);

      final missing = PublicAppConfig.fromResponse({'success': true});
      expect(missing.communityEnabled, isTrue);
      expect(missing.recentWinnersEnabled, isTrue);

      final failed = PublicAppConfig.fromResponse({
        'success': false,
        'communityEnabled': false,
        'recentWinnersEnabled': false,
      });
      expect(failed.communityEnabled, isTrue);
      expect(failed.recentWinnersEnabled, isTrue);
    });

    test('lit les booléens et les chaînes false/0', () {
      final off = PublicAppConfig.fromResponse({
        'success': true,
        'communityEnabled': false,
        'recentWinnersEnabled': 'false',
      });
      expect(off.communityEnabled, isFalse);
      expect(off.recentWinnersEnabled, isFalse);

      final numeric = PublicAppConfig.fromResponse({
        'success': true,
        'communityEnabled': '0',
        'recentWinnersEnabled': 'true',
      });
      expect(numeric.communityEnabled, isFalse);
      expect(numeric.recentWinnersEnabled, isTrue);
    });
  });

  group('AdBanner', () {
    testWidgets('ne rend rien quand la liste est vide', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: AdBanner(ads: <Ad>[])),
        ),
      );
      expect(find.byKey(const Key('ad-banner')), findsNothing);
      expect(find.textContaining('PUBLICITÉ'), findsNothing);
    });

    testWidgets('affiche une publicité texte seul sans image', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AdBanner(ads: [_ad('ad_1', title: 'Bonus bienvenue')]),
          ),
        ),
      );
      expect(find.byKey(const Key('ad-banner')), findsOneWidget);
      expect(find.byKey(const Key('ad-card-ad_1')), findsOneWidget);
      expect(find.byKey(const Key('ad-image-ad_1')), findsNothing);
      expect(find.text('Bonus bienvenue'), findsOneWidget);
      expect(find.text('Texte de la publicité ad_1'), findsOneWidget);
      expect(find.text('PUBLICITÉ'), findsOneWidget);
    });

    testWidgets('affiche l’image relative via le constructeur injecté', (
      tester,
    ) async {
      String? receivedUrl;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AdBanner(
              ads: [_ad('ad_1', imagePath: '/ads/ad_1/image?v=3')],
              imageBuilder: (context, ad, imageUrl) {
                receivedUrl = imageUrl;
                return Center(
                  child: Text('image-${ad.id}', key: Key('fake-${ad.id}')),
                );
              },
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('ad-image-ad_1')), findsOneWidget);
      expect(find.byKey(const Key('fake-ad_1')), findsOneWidget);
      expect(receivedUrl, isNotNull);
      expect(receivedUrl!, endsWith('/ads/ad_1/image?v=3'));
      expect(receivedUrl!, startsWith('http'));
      final parsed = Uri.parse(receivedUrl!);
      expect(parsed.path, endsWith('/ads/ad_1/image'));
      expect(parsed.query, 'v=3');
      expect(find.text('image-ad_1'), findsOneWidget);
    });

    testWidgets('bascule en texte seul si l’image échoue', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AdBanner(
              ads: [_ad('ad_1', imagePath: '/ads/ad_1/image?v=3')],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ad-card-ad_1')), findsOneWidget);
      expect(find.byKey(const Key('ad-image-ad_1')), findsNothing);
      expect(find.text('Publicité ad_1'), findsOneWidget);
      expect(find.text('Texte de la publicité ad_1'), findsOneWidget);
    });

    testWidgets('plusieurs publicités défilent horizontalement', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AdBanner(
              ads: [
                _ad('ad_1', title: 'Première pub'),
                _ad('ad_2', title: 'Deuxième pub', sortOrder: 1),
              ],
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('ad-banner')), findsOneWidget);
      expect(find.text('Première pub'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-600, 0));
      await tester.pumpAndSettle();

      expect(find.text('Deuxième pub'), findsOneWidget);
      expect(find.byType(PageView), findsOneWidget);
    });
  });

  group('preuve sociale : bannière de connexion', () {
    testWidgets('masque les visages quand les derniers gains sont coupés', (
      tester,
    ) async {
      final stats = PublicStats.fromResponse(_statsResponse())!;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Column(
              children: [
                SocialProofBanner(stats: stats, showWinners: false),
                SocialProofBanner(
                  key: const ValueKey('with-winners'),
                  stats: stats,
                ),
              ],
            ),
          ),
        ),
      );
      expect(find.byType(WinnerAvatar), findsNWidgets(2));
      expect(find.byIcon(Icons.groups_rounded), findsOneWidget);
    });

    testWidgets('la connexion masque le bandeau si la communauté est coupée', (
      tester,
    ) async {
      _useTallView(tester, height: 1600);
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/settings/public') {
          return _json(_settings(communityEnabled: false));
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: const AuthScreen(
              firebaseConfig: FirebasePublicConfig(
                projectId: 'winnerlife-test',
                apiKey: 'cle-publique',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('auth-social-proof')), findsNothing);
        expect(find.textContaining('nous font confiance'), findsNothing);
      }, () => client);
    });
  });

  group('accueil joueur : publicités et flags', () {
    void signIn() {
      ApiService.authToken = 'token_test';
      ApiService.userId = 'user_1';
      ApiService.displayName = 'Amina Diallo';
      ApiService.email = 'amina@example.com';
      ApiService.phone = '620000000';
    }

    testWidgets('affiche la publicité active et masque toute la communauté', (
      tester,
    ) async {
      _useTallView(tester);
      signIn();
      final requests = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        requests.add('${request.method} $path');
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/settings/public') {
          return _json(
            _settings(communityEnabled: false, recentWinnersEnabled: true),
          );
        }
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/ads') return _json(_adsResponse());
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: HomeScreen(onOpenCompetitions: () {}, onOpenGames: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(requests, contains('GET /api/ads'));
        expect(find.byKey(const Key('ad-banner')), findsOneWidget);
        expect(find.byKey(const Key('ad-card-ad_1')), findsOneWidget);
        expect(find.text('Dépôt instantané'), findsOneWidget);
        // Communauté coupée : ni compteurs ni derniers gains.
        expect(find.byKey(const Key('community-highlights')), findsNothing);
        expect(find.byKey(const Key('winners-feed')), findsNothing);
        expect(find.text('Amina D.'), findsNothing);
      }, () => client);
    });

    testWidgets('garde les compteurs mais masque les derniers gains', (
      tester,
    ) async {
      _useTallView(tester);
      signIn();
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/settings/public') {
          return _json(
            _settings(communityEnabled: true, recentWinnersEnabled: false),
          );
        }
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/ads') return _json({'success': true, 'ads': []});
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: HomeScreen(onOpenCompetitions: () {}, onOpenGames: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('community-highlights')), findsOneWidget);
        expect(find.byKey(const Key('winners-feed')), findsNothing);
        expect(find.text('Amina D.'), findsNothing);
        // Liste de publicités vide : aucun bloc publicitaire.
        expect(find.byKey(const Key('ad-banner')), findsNothing);
      }, () => client);
    });

    testWidgets('aucune publicité affichée si /ads est en erreur', (
      tester,
    ) async {
      _useTallView(tester);
      signIn();
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/me') return _json(_profile());
        if (path == '/api/settings/public') return _json(_settings());
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/ads') {
          return _json({'success': false, 'error': 'Panne'}, status: 500);
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: HomeScreen(onOpenCompetitions: () {}, onOpenGames: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('ad-banner')), findsNothing);
        expect(find.byKey(const Key('community-highlights')), findsOneWidget);
        expect(find.byKey(const Key('winners-feed')), findsOneWidget);
      }, () => client);
    });
  });

  group('page démo : publicités et flags', () {
    testWidgets('communauté coupée, derniers gains masqués, pub affichée', (
      tester,
    ) async {
      _useTallView(tester);
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') {
          return _json(
            _settings(communityEnabled: false, recentWinnersEnabled: false),
          );
        }
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/ads') return _json(_adsResponse());
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.light(), home: const DemoScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('community-highlights')), findsNothing);
        expect(find.byKey(const Key('winners-feed')), findsNothing);
        expect(find.byKey(const Key('ad-banner')), findsOneWidget);
        expect(find.text('Dépôt instantané'), findsOneWidget);
      }, () => client);
    });

    testWidgets('communauté active et derniers gains coupés', (tester) async {
      _useTallView(tester);
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/api/settings/public') {
          return _json(
            _settings(communityEnabled: true, recentWinnersEnabled: false),
          );
        }
        if (path == '/api/stats/public') return _json(_statsResponse());
        if (path == '/api/ads') {
          return _json({'success': false, 'error': 'Panne'}, status: 500);
        }
        return _json({'success': false, 'error': 'Route inconnue'}, status: 404);
      });

      await http.runWithClient(() async {
        await tester.pumpWidget(
          MaterialApp(theme: AppTheme.light(), home: const DemoScreen()),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('community-highlights')), findsOneWidget);
        expect(find.byKey(const Key('winners-feed')), findsNothing);
        expect(find.text('Amina D.'), findsNothing);
        expect(find.byKey(const Key('ad-banner')), findsNothing);
      }, () => client);
    });
  });
}
