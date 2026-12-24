import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'gdevelop_game_view.dart';

/// Jeu HTML5 (GDevelop) embarqué.
///
/// La vue dépend de la plateforme (`gdevelop_game_view.dart`) : WebView
/// native sur Android/iOS, iframe dans le navigateur sur PC et iPhone. Dans
/// les deux cas, le serveur reste l'autorité sur les gains.
class GDevelopGameScreen extends StatelessWidget {
  final String gameTitle;
  final String gameUrl;

  const GDevelopGameScreen({
    super.key,
    required this.gameTitle,
    required this.gameUrl,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(gameTitle),
        actions: [
          if (kIsWeb)
            IconButton(
              tooltip: 'Ouvrir dans un nouvel onglet',
              icon: const Icon(Icons.open_in_new),
              onPressed: () => launchUrl(
                Uri.parse(gameUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
        ],
      ),
      body: GDevelopGameView(
        url: gameUrl,
        onBridgeMessage: (message) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Action jeu : $message')));
        },
      ),
    );
  }
}
