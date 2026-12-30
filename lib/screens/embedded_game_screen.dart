import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';
import 'embedded_game_view.dart';

/// Jeu HTML5 / WebGL embarqué (GDevelop).
///
/// La vue dépend de la plateforme (`embedded_game_view.dart`) : WebView
/// native sur Android/iOS, iframe dans le navigateur sur PC et iPhone. Dans
/// les deux cas, le serveur reste l'autorité sur les gains éventuels.
class EmbeddedGameScreen extends StatelessWidget {
  final String gameTitle;
  final String gameUrl;

  /// Mention affichée sous le jeu (facultative).
  final String? notice;

  const EmbeddedGameScreen({
    super.key,
    required this.gameTitle,
    required this.gameUrl,
    this.notice,
  });

  @override
  Widget build(BuildContext context) {
    final game = EmbeddedGameView(
      url: gameUrl,
      onBridgeMessage: (message) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Action jeu : $message')));
      },
    );
    final noticeText = notice?.trim() ?? '';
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
      body: noticeText.isEmpty
          ? game
          : Column(
              children: [
                Expanded(child: game),
                SafeArea(
                  top: false,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: const BoxDecoration(
                      color: AppColors.night,
                      border: Border(top: BorderSide(color: AppColors.border)),
                    ),
                    child: Text(
                      noticeText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
